#!/usr/bin/env bash
# One-screen status of a host: container state, L2 heads, L1 heads, where the safe head stands in the
# sequencing window, how old the latest block is, role balances and, on host A, how long the batcher's
# balance lasts at the cadence it runs with and the L1 price of the moment.
# Usage: scripts/status.sh <a|b> [profile]

# shellcheck source=scripts/common.sh
. "$(dirname "${BASH_SOURCE[0]}")/common.sh"
require_cmd docker jq curl
host="${1:?a|b}"; PROFILE="${2:-demo}"
load_standard_env
load_env "$(host_env "$host")"

if [ "$host" = a ]; then bind="${A_PUBLISH_IP:-$A_BIND_IP}"; rpc_port="${A_RPC_PORT:-8545}"; node_port="${A_NODE_RPC_PORT:-8547}"
else bind="${B_BIND_IP}"; rpc_port="${B_RPC_PORT:-8545}"; node_port="${B_NODE_RPC_PORT:-8547}"; fi
L2="http://${bind}:${rpc_port}"; NODE="http://${bind}:${node_port}"

compose_host() {
  docker compose -p "$STACK-$host" -f "$FINCHAIN_ROOT/node-$host/docker-compose.yml" \
    --env-file "$FINCHAIN_ROOT/versions.lock" --env-file "$FINCHAIN_ROOT/profiles/${PROFILE}.env" \
    --env-file "$(host_env "$host")" "$@"
}
# container_arg <service> <flag> -> the value the running container was started with, or nothing
container_arg() {
  local cid
  cid="$(compose_host ps -q "$1" 2>/dev/null | head -n 1 || true)"
  [ -n "$cid" ] || return 0
  docker inspect -f '{{range .Args}}{{println .}}{{end}}' "$cid" 2>/dev/null | awk -F= -v f="$2" '$1 == f { print $2 }' | tail -n 1 || true
}

echo "== containers ($STACK-$host)"
compose_host ps --format 'table {{.Service}}\t{{.State}}\t{{.Status}}'

echo "== L2 heads (op-node optimism_syncStatus)"
if s="$(rpc "$NODE" optimism_syncStatus 2>/dev/null)"; then
  echo "$s" | jq -r '.result | "unsafe     #\(.unsafe_l2.number)  \(.unsafe_l2.hash)\nsafe       #\(.safe_l2.number)  \(.safe_l2.hash)\nfinalized  #\(.finalized_l2.number)  \(.finalized_l2.hash)\nL1 head    #\(.head_l1.number)   L1 finalized #\(.finalized_l1.number)"'
  # The two numbers that say whether this node still follows L1: the age of the L1 head it holds, and the
  # distance between unsafe (p2p) and safe (derived from L1). Both grow without bound when the L1 endpoint
  # fails (quota, outage) while unsafe blocks keep arriving over p2p: the chain looks alive, finality stalls.
  l1_age=$(( $(date +%s) - $(echo "$s" | jq -r '.result.head_l1.timestamp // 0') ))
  gap=$(( $(echo "$s" | jq -r '.result.unsafe_l2.number // 0') - $(echo "$s" | jq -r '.result.safe_l2.number // 0') ))
  echo "L1 head age $((l1_age / 60)) min; unsafe-safe gap $gap blocks"
  # the gap a node sees at the end of a channel: the channel's duration in L2 blocks (12 s L1 blocks, 2 s L2
  # blocks) and ten minutes for the batch to land and be derived; never under an hour's worth
  gap_limit=$(( ${BATCHER_MAX_CHANNEL_DURATION:-15} * 6 + 300 )); [ "$gap_limit" -ge 1800 ] || gap_limit=1800
  if [ "$l1_age" -gt 600 ] || [ "$gap" -gt "$gap_limit" ]; then
    echo "WARNING: L1 tracking looks stalled (L1 head older than 10 min, or safe more than $gap_limit blocks behind unsafe,"
    echo "         more than a channel of profile $PROFILE explains). Check the op-node log for L1 RPC errors (quota, 429,"
    echo "         timeouts) and see docs/runbook.md, section 8; on host A also the batcher's log, balance and base-fee cap."
  fi
  if [ "$host" = a ]; then
    # the sequencer stops building at its max safe lag; the value is read from the running op-node
    msl="$(container_arg op-node --sequencer.max-safe-lag)"
    if [ -n "$msl" ]; then
      echo "sequencer max safe lag: $msl blocks; the gap is $(( gap * 100 / msl ))% of it"
      if [ "$gap" -ge $(( msl * 8 / 10 )) ]; then
        echo "WARNING: the unsafe head is close to the sequencer's max safe lag; at $msl blocks the sequencer stops building"
        echo "         until a batch lands. Read the batcher's log, balance and base-fee cap below (docs/runbook.md 10.1)."
      fi
      if [ -n "${SEQUENCER_MAX_SAFE_LAG:-}" ] && [ "$msl" != "$SEQUENCER_MAX_SAFE_LAG" ]; then
        echo "  profile $PROFILE names $SEQUENCER_MAX_SAFE_LAG; op-node takes it when it is recreated (make sequencer-a)"
      fi
    fi
  fi
  # Where the safe head stands in the sequencing window. The batch of an L2 block must land on L1 within
  # seq_window_size L1 blocks of the block's L1 origin. When the batcher stops, the safe head's origin falls
  # behind the L1 head until it sits at the edge of the window; from then on every node derives the chain
  # without the batcher - blocks that hold deposits only - and the chain runs that far behind the clock.
  window="$(jq -r '.seq_window_size // 3600' "$CHAIN_DIR/out/rollup.json" 2>/dev/null || echo 3600)"
  lag=$(( $(echo "$s" | jq -r '.result.head_l1.number // 0') - $(echo "$s" | jq -r '.result.safe_l2.l1origin.number // 0') ))
  echo "sequencing window: the safe head's L1 origin is $lag L1 blocks behind the L1 head; window $window, margin $((window - lag))"
  if [ "$((window - lag))" -lt 100 ]; then
    echo "WARNING: the safe head is at the edge of the sequencing window. On a node that is in sync this means the"
    echo "         chain is derived without its batcher. Follow docs/runbook.md, section 10.4, in its order: a batcher"
    echo "         that is funded before that sends batches which arrive too late, are dropped and still cost gas."
  elif [ "$((window - lag))" -lt 600 ]; then
    echo "WARNING: no batch has landed for hours: $((window - lag)) L1 blocks are left of the sequencing window, 5 a minute."
    echo "         Check the batcher's balance and log now and fund it while the margin lasts (docs/runbook.md 10.3)."
  fi
else
  echo "op-node RPC not reachable at $NODE"
fi

echo "== execution client"
if b="$(rpc "$L2" eth_blockNumber 2>/dev/null | jq -r .result)"; then
  echo "latest block: $((b))  chain id: $(( $(rpc "$L2" eth_chainId | jq -r .result) ))"
  # how far the latest block is behind the clock: seconds on a chain that is sequenced, the length of the
  # sequencing window (12 hours) on one that is derived without its batcher
  ts="$(rpc "$L2" eth_getBlockByNumber '["latest",false]' 2>/dev/null | jq -r '.result.timestamp // empty' 2>/dev/null || true)"
  if [ -n "$ts" ]; then
    age=$(( $(date +%s) - ts ))
    echo "latest block age: $age s"
    if [ "$age" -gt 120 ]; then
      echo "WARNING: the latest block is $((age / 60)) min behind the clock. A node that is syncing catches up by itself;"
      echo "         a sequencer that stays behind is stopped, or the chain is being derived without its batcher."
    fi
  fi
fi

echo "== peers"
rpc "$NODE" opp2p_peers '[true]' 2>/dev/null | jq -r '"op-node (gossip of unsafe blocks): \(.result.totalConnected)"' || true
# op-reth's devp2p peers: the other host's execution client, from which a hole in the unsafe blocks is filled
# (docs/networking.md, "Execution-client peering"). Expected on host A when node-a/secrets<suffix>/reth-peers.txt
# names a peer, on host B when node-b/.env<suffix> sets B_RETH_P2P_BIND_IP.
el_peers="$(rpc "$L2" net_peerCount 2>/dev/null | jq -r '.result // empty' 2>/dev/null || true)"
if [ -n "$el_peers" ]; then
  el_peers=$((el_peers))
  echo "op-reth (devp2p, fills holes in the unsafe blocks): $el_peers"
  expect=""
  if [ "$host" = a ] && [ -s "$(secrets_dir a)/reth-peers.txt" ]; then expect="make reth-peer-a CHAIN=$CHAIN"; fi
  if [ "$host" = b ] && [ -n "${B_RETH_P2P_BIND_IP:-}" ]; then expect="make reth-peer-a CHAIN=$CHAIN on host A"; fi
  if [ -n "$expect" ] && [ "$el_peers" -eq 0 ]; then
    echo "WARNING: op-reth has no peer although the two hosts' execution clients are set up to peer. A hole in the"
    echo "         unsafe blocks then waits for the next batch. Run $expect (docs/networking.md)."
  fi
fi

if [ -f "$KEYS_DIR/addresses.env" ]; then
  echo "== L1 balances of hot roles"
  load_env "$KEYS_DIR/addresses.env"
  batcher_wei=0
  for pair in "batcher:$BATCHER_ADDRESS" "proposer:$PROPOSER_ADDRESS" "challenger:$CHALLENGER_ADDRESS" "deployer:$DEPLOYER_ADDRESS"; do
    name="${pair%%:*}"; a="${pair##*:}"
    w="$(( $(rpc "$L1_RPC_URL" eth_getBalance "[\"$a\",\"latest\"]" | jq -r .result) ))"
    [ "$name" = batcher ] && batcher_wei="$w"
    printf '  %-10s %s  %s ETH\n' "$name" "$a" "$(awk -v w="$w" 'BEGIN { printf "%.4f", w / 1e18 }')"
  done

  # How long the batcher's balance lasts. The batcher is the one role whose ETH is spent, not held: on a
  # quiet chain one transaction per channel, about EST_BATCHER_GAS_IDLE gas each (measured on mainnet: 25,400
  # to 26,200 with 15-block channels), at the L1 base fee plus the priority fee the service offers. The
  # cadence, the batch type and the priority-fee floor are read from the running container, so the line
  # tells what is running, whatever PROFILE this command was given.
  if [ "$host" = a ]; then
    echo "== batcher: what runs, and how long its balance lasts"
    cid="$(compose_host ps -q op-batcher 2>/dev/null | head -n 1 || true)"
    duration=""; batch_type=""; floor_gwei=""; cap_gwei=""
    if [ -n "$cid" ]; then
      args="$(docker inspect -f '{{range .Args}}{{println .}}{{end}}' "$cid" 2>/dev/null || true)"
      duration="$(printf '%s\n' "$args" | awk -F= '$1 == "--max-channel-duration" { print $2 }' | tail -n 1)"
      batch_type="$(printf '%s\n' "$args" | awk -F= '$1 == "--batch-type" { print $2 }' | tail -n 1)"
      # two variables are picked out of the container's environment; the rest of it, the key included, is never printed
      envs="$(docker inspect -f '{{range .Config.Env}}{{println .}}{{end}}' "$cid" 2>/dev/null | awk -F= '$1 == "OP_BATCHER_TXMGR_MIN_TIP_CAP" || $1 == "OP_BATCHER_TXMGR_MAX_BASEFEE"' || true)"
      floor_gwei="$(printf '%s\n' "$envs" | awk -F= '$1 == "OP_BATCHER_TXMGR_MIN_TIP_CAP" { print $2 }' | tail -n 1)"
      cap_gwei="$(printf '%s\n' "$envs" | awk -F= '$1 == "OP_BATCHER_TXMGR_MAX_BASEFEE" { print $2 }' | tail -n 1)"
      envs=""
    fi
    base_hex="$(rpc "$L1_RPC_URL" eth_getBlockByNumber '["latest",false]' 2>/dev/null | jq -r '.result.baseFeePerGas // empty' 2>/dev/null || true)"
    tip_hex="$(rpc "$L1_RPC_URL" eth_maxPriorityFeePerGas 2>/dev/null | jq -r '.result // empty' 2>/dev/null || true)"
    if [ -z "$duration" ] || [ -z "$base_hex" ]; then
      echo "  not available: op-batcher is not running here, or the L1 endpoint gave no base fee"
    else
      awk -v d="$duration" -v bt="${batch_type:-1}" -v floor="${floor_gwei:-1}" -v cap="${cap_gwei:-0}" -v base="$((base_hex))" -v tip="$(( ${tip_hex:-0x0} ))" \
          -v bal="$batcher_wei" -v gas="${EST_BATCHER_GAS_IDLE:-28000}" -v low="${BATCHER_LOW_ETH:-0.01}" 'BEGIN {
        # the batcher counts the duration of a channel from the L1 origin of the last channel it submitted,
        # which trails the L1 head by the sequencer confirmation depth: 15 blocks gave one transaction every 10
        eff = d - 5; if (eff < 1) eff = 1;
        per_day = 86400 / (12 * eff);
        tip_gwei = tip / 1e9; if (tip_gwei < floor) tip_gwei = floor;
        # above the cap nothing is sent at this price; the batches wait and go at the cap or under it
        price = ((cap > 0 && base / 1e9 > cap) ? cap : base / 1e9) + tip_gwei;
        spend = per_day * gas * price / 1e9;
        bal_eth = bal / 1e18;
        printf "  running: a channel every %d L1 blocks, about %.0f transactions a day on a quiet chain; batch type %s; priority-fee floor %s gwei\n", d, per_day, bt, floor;
        printf "  L1 now: base fee %.3f gwei, priority fee %.3f gwei; %s\n", base / 1e9, tip_gwei, (cap > 0 ? sprintf("base-fee cap %s gwei", cap) : "no base-fee cap");
        if (cap > 0 && base / 1e9 > cap)
          printf "WARNING: the L1 base fee is above the batcher'"'"'s cap: batches wait until it falls (docs/runbook.md 10.1). Mind the\n         margin in the sequencing window above; under 600, lift the cap: make fee-tuning-a CAP=0, then make batcher-a\n";
        printf "  at this price about %.6f ETH a day; the balance of %.4f ETH lasts about %.0f days\n", spend, bal_eth, (spend > 0 ? bal_eth / spend : 0);
        if (bt == "0") printf "WARNING: singular batches are the recovery setting (docs/runbook.md 10.4): return to span batches with make batcher-a\n";
        if (bal_eth < low || (spend > 0 && bal_eth / spend < 14))
          printf "WARNING: top the batcher up - under %s ETH or under 14 days at this price. An empty batcher stops the safe head,\n         and after one sequencing window the chain is derived without it (docs/runbook.md 10.3)\n", low;
      }'
    fi
  fi
fi
