#!/bin/bash
# Finchain verifier node in one command, on a Mac (Colima, node/README.md) or on Linux (Docker Engine).
#
#   curl -fsSL https://raw.githubusercontent.com/garyyang-finchip/finchain/main/node/join.sh -o join.sh
#   bash join.sh docker             Mac only, once: Docker from open-source parts (Homebrew, Colima)
#   bash join.sh mainnet            install or upgrade, then start (sepolia for Finchain Sepolia)
#   bash join.sh mainnet status     where the node stands; says QUALIFIED once it matches the chain
#   bash join.sh mainnet logs | stop
#
# The node derives the chain from Ethereum on its own and follows the sequencer's blocks by gossip. It holds
# no role and no key of the chain; it produces no blocks. Everything lives in ~/finchain-node/<chain>/: the
# settings (node.env, edit and run again), the node's own identity (secrets/, made here, never sent) and the
# chain files. PEER_HOSTS="<ip> <ip>" names operator hosts on the same private network whose op-node is asked
# for its peer id (node/README.md). Running the same command again upgrades: it fetches the repository's
# current state and recreates only what changed; the data is kept.
set -eu
CHAIN="${1:-}"; ACTION="${2:-up}"

# Docker on a Mac, once: Homebrew, then Colima (a small Linux VM with the Docker Engine), the Docker command
# line and Compose; all open source and free for any use. Starts again at login (brew services). Asks for the
# account's password (Homebrew, pmset).
if [ "$CHAIN" = docker ]; then
  [ "$(uname)" = Darwin ] || { echo "macOS only. Linux: install Docker Engine with the compose plugin."; exit 1; }
  shellenv() { for b in /opt/homebrew/bin/brew /usr/local/bin/brew; do if [ -x "$b" ]; then eval "$("$b" shellenv)"; return 0; fi; done; return 1; }
  command -v brew >/dev/null 2>&1 || shellenv || true
  command -v brew >/dev/null 2>&1 || { /bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"; shellenv; }
  grep -q 'brew shellenv' ~/.zprofile 2>/dev/null || echo "eval \"\$($(brew --prefix)/bin/brew shellenv)\"" >> ~/.zprofile
  brew install colima docker docker-compose
  mkdir -p ~/.docker
  if [ ! -f ~/.docker/config.json ]; then
    printf '{"cliPluginsExtraDirs": ["%s/lib/docker/cli-plugins"]}\n' "$(brew --prefix)" > ~/.docker/config.json
  elif ! grep -q cliPluginsExtraDirs ~/.docker/config.json; then
    echo "$HOME/.docker/config.json was left by another Docker program. Uninstall that program, move the folder aside"
    echo "(mv ~/.docker ~/.docker.old), then run this again."; exit 1
  fi
  colima status >/dev/null 2>&1 || colima start --cpu 4 --memory 8 --disk 200 --vm-type vz
  brew services start colima
  # The Docker command reaches Colima through the context "colima". Colima makes it when it starts; when the
  # service starts Colima the context can be missing for a while, so it is made here if needed and selected.
  sock="$HOME/.colima/default/docker.sock"
  for _ in $(seq 1 24); do [ -S "$sock" ] && break; sleep 5; done
  docker context inspect colima >/dev/null 2>&1 || docker context create colima --docker "host=unix://$sock" >/dev/null
  docker context use colima >/dev/null
  sudo pmset -a sleep 0 disablesleep 1
  docker info >/dev/null 2>&1 || { echo "Docker does not answer yet: wait a minute, then run this again."; exit 1; }
  docker compose version && echo "Docker is ready. Next: bash join.sh mainnet"
  exit 0
fi
REPO_URL="${FINCHAIN_REPO:-https://github.com/garyyang-finchip/finchain}"   # FINCHAIN_REPO, FINCHAIN_PUBLIC_RPC: overrides
case "$CHAIN" in
  mainnet) ID=8454;  SRC=chain/mainnet/out; PUBLIC=https://rpc.mainnet.finchain.one
           RPC_PORT=18545; WS_PORT=18546; OPNODE_PORT=18547; P2P_PORT=9223
           L1=https://ethereum-rpc.publicnode.com; BEACON=https://ethereum-beacon-api.publicnode.com ;;
  sepolia) ID=85422; SRC=chain/out; PUBLIC=https://rpc.finchain.one
           RPC_PORT=8545; WS_PORT=8546; OPNODE_PORT=8547; P2P_PORT=9222
           L1=https://ethereum-sepolia-rpc.publicnode.com; BEACON=https://ethereum-sepolia-beacon-api.publicnode.com ;;
  *) echo "usage: bash join.sh docker (Mac, once) | bash join.sh <mainnet|sepolia> [up|status|logs|stop]"; exit 1 ;;
esac
PUBLIC="${FINCHAIN_PUBLIC_RPC:-$PUBLIC}"
BASE="${FINCHAIN_NODE_HOME:-$HOME/finchain-node}"; W="$BASE/$CHAIN"; PROJECT="finchain-node-$CHAIN"
say() { printf '%s\n' "$*"; }
die() { printf 'STOP: %s\n' "$*" >&2; exit 1; }
rpc() { curl -s -m 8 -H 'content-type: application/json' --data "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"$2\",\"params\":${3:-[]}}" "$1" 2>/dev/null || true; }
str() { sed -n "s/.*\"$1\":\"\([^\"]*\)\".*/\1/p" | head -n 1; }            # "key":"value"
num() { sed -n "s/.*\"$1\":\([0-9][0-9]*\).*/\1/p" | head -n 1; }             # "key":123
head_of() { sed -n "s/.*\"$1\":{\"hash\":\"[^\"]*\",\"number\":\([0-9]*\).*/\1/p"; }   # a head of optimism_syncStatus
block() { rpc "$1" eth_getBlockByNumber "[\"$2\",false]"; }
compose() { docker compose -p "$PROJECT" -f "$BASE/repo/node/docker-compose.yml" --env-file "$BASE/repo/versions.lock" \
            --env-file "$W/node.env" --env-file "$W/run.env" "$@"; }

status() {
  L2="http://127.0.0.1:$RPC_PORT"; ON="http://127.0.0.1:$OPNODE_PORT"
  compose ps --format 'table {{.Service}}\t{{.State}}\t{{.Status}}' 2>/dev/null || true
  s="$(rpc "$ON" optimism_syncStatus)"; [ -n "$s" ] || { say "op-node does not answer yet: wait a minute, or: bash join.sh $CHAIN logs"; return 1; }
  u="$(printf '%s' "$s" | head_of unsafe_l2)"; sf="$(printf '%s' "$s" | head_of safe_l2)"; f="$(printf '%s' "$s" | head_of finalized_l2)"
  pl=$(( $(block "$PUBLIC" latest | str number) )); ps=$(( $(block "$PUBLIC" safe | str number) ))
  peers="$(rpc "$ON" opp2p_peers '[true]' | num totalConnected)"
  say "this node: unsafe #$u  safe #$sf  finalized #$f   gossip peers ${peers:-0}"
  say "the chain ($PUBLIC): latest #$pl  safe #$ps"
  [ "${f:-0}" -gt 0 ] || { say "SYNCING: deriving from Ethereum, nothing final yet ($(( ${sf:-0} * 100 / (ps > 0 ? ps : 1) ))% of the safe chain)"; return 0; }
  pf=$(( $(block "$PUBLIC" finalized | str number) )); h=$(( f < pf ? f : pf ))
  hx="$(printf '0x%x' "$h")"; mine="$(block "$L2" "$hx")"; theirs="$(block "$PUBLIC" "$hx")"
  if [ "$(printf '%s' "$mine" | str hash)$(printf '%s' "$mine" | str stateRoot)" = "$(printf '%s' "$theirs" | str hash)$(printf '%s' "$theirs" | str stateRoot)" ] \
     && [ -n "$(printf '%s' "$mine" | str hash)" ]; then say "block #$h: same hash and state root as the chain (MATCH)"
  else say "block #$h: DIFFERENT from the chain - NOT QUALIFIED; stop and report this output"; return 2; fi
  if [ "${sf:-0}" -ge $(( ps - 300 )) ]; then
    say "QUALIFIED: this node verifies Finchain $CHAIN on its own and is level with it"
    [ "${peers:-0}" -gt 0 ] || say "note: no gossip peer - the node follows Ethereum only, up to an hour behind the latest block"
  else
    say "SYNCING: $(( ${sf:-0} * 100 / (ps > 0 ? ps : 1) ))% of the safe chain; run this again later"
  fi
}

case "$ACTION" in
  status) status; exit $? ;;
  logs) compose logs -f --tail 100 op-node; exit 0 ;;
  stop) compose down; say "stopped; the data is kept: bash join.sh $CHAIN starts it again"; exit 0 ;;
  up) ;;
  *) die "unknown action: $ACTION" ;;
esac

# 1. the machine
for c in curl tar openssl sed; do command -v "$c" >/dev/null || die "the command $c is missing"; done
if ! command -v docker >/dev/null || ! docker compose version >/dev/null 2>&1; then
  die "Docker is missing. Mac: bash join.sh docker. Linux: Docker Engine with the compose plugin."
fi
docker info >/dev/null 2>&1 || die "Docker does not answer. Mac: colima start. Linux: start docker, and let this user use it (sudo usermod -aG docker \$USER, log in again)"
if [ "$(uname)" = Darwin ] && pmset -g 2>/dev/null | grep -Eq '^ *sleep +[1-9]'; then
  say "WARNING: this Mac goes to sleep and a sleeping node falls behind. Once: sudo pmset -a sleep 0 disablesleep 1"
fi

# 2. the repository's current state (versions, compose file, chain files)
mkdir -p "$W/secrets" "$W/chain"; tmp="$(mktemp -d)"
curl -fsSL "$REPO_URL/archive/refs/heads/main.tar.gz" | tar -xz -C "$tmp" || die "could not download $REPO_URL"
rm -rf "$BASE/repo"; mv "$tmp"/* "$BASE/repo"; rm -rf "$tmp"
cp "$BASE/repo/$SRC/genesis.json" "$BASE/repo/$SRC/rollup.json" "$W/chain/"
grep -q "\"l2_chain_id\": *$ID" "$W/chain/rollup.json" || die "rollup.json is not chain $ID"

# 3. settings and identity: made once, kept on every later run
[ -f "$W/node.env" ] || cat > "$W/node.env" <<EOF
# Finchain $CHAIN verifier settings. Edit and run "bash join.sh $CHAIN" again.
# Ethereum endpoints this node derives the chain from (a provider of your own is better than a public one).
L1_RPC_URL=$L1
L1_BEACON_URL=$BEACON
L1_RPC_KIND=standard
L1_TRUST_RPC=true
# 127.0.0.1: this node's RPC answers on this machine only.
NODE_BIND_IP=127.0.0.1
EOF
[ -s "$W/secrets/jwt.txt" ] || openssl rand -hex 32 > "$W/secrets/jwt.txt"
[ -s "$W/secrets/p2p-node-key.txt" ] || openssl rand -hex 32 > "$W/secrets/p2p-node-key.txt"
chmod 700 "$W/secrets"; chmod 600 "$W/secrets/"*

# 4. gossip peers: the operator hosts named in PEER_HOSTS, then the repository's public list
peers=""
for h in ${PEER_HOSTS:-}; do
  id="$(rpc "http://$h:$OPNODE_PORT" opp2p_self | str peerID)"
  if [ -n "$id" ]; then peers="$peers,/ip4/$h/tcp/$P2P_PORT/p2p/$id"; say "peer: $h"; else say "no answer from $h:$OPNODE_PORT (skipped)"; fi
done
if [ -f "$BASE/repo/node/peers-$CHAIN.txt" ]; then
  while read -r m; do case "$m" in /ip4/*) peers="$peers,$m" ;; esac; done < "$BASE/repo/node/peers-$CHAIN.txt"
fi
peers="${peers#,}"; [ -n "$peers" ] || [ ! -f "$W/run.env" ] || peers="$(sed -n 's/^P2P_STATIC_PEERS=//p' "$W/run.env")"
cat > "$W/run.env" <<EOF
NODE_DIR=$W
NODE_RPC_PORT=$RPC_PORT
NODE_WS_PORT=$WS_PORT
NODE_OPNODE_PORT=$OPNODE_PORT
NODE_P2P_PORT=$P2P_PORT
SEQUENCER_HTTP=$PUBLIC
P2P_STATIC_PEERS=$peers
EOF

# 5. start, or recreate what changed
compose up -d
say "Finchain $CHAIN verifier started (project $PROJECT; RPC http://127.0.0.1:$RPC_PORT)."
say "It derives the chain from Ethereum first: hours, or a day or two on the free public endpoints. Check with: bash join.sh $CHAIN status"
