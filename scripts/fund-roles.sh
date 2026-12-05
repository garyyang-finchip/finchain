#!/usr/bin/env bash
# Send ETH from the deployer key to the hot role addresses (keys/addresses.env).
#
# Usage: scripts/fund-roles.sh <role>=<eth> [<role>=<eth> ...]
#   roles: batcher | proposer | challenger | unsafe_block_signer   (lower case)
#   e.g.   scripts/fund-roles.sh batcher=0.3 proposer=0.2 challenger=0.1
#
# One plain transfer per role; each transfer is confirmed before the next one is sent. Balances
# are printed before and after. The deployer key is read from keys/deployer.json, so this runs on
# the host that holds keys/.
#
# Fees. The priority fee is the larger of what the L1 endpoint suggests and FUND_MIN_TIP_GWEI
# (0.05 by default), and the fee cap is twice the latest base fee plus that. Until 2026-12-06 the
# transfer took the endpoint's own estimate: on 2026-12-04 a public mainnet endpoint suggested a
# priority fee of 100,000 wei, the transfer to the batcher waited without a receipt, and it was
# replaced by hand at the same nonce with 0.05 gwei (docs/mainnet.md section 5).
#
# Replacing a transfer that waits: NONCE=<n> with one role sends at that nonce, which replaces the
# pending transaction when both its fees are at least 10% higher (FUND_MIN_TIP_GWEI=<gwei> for the
# priority fee, FUND_MAX_FEE_GWEI=<gwei> as the least fee cap). When no receipt comes within 600 s the
# script prints the nonce and that command, with twice the priority fee and 1.25 times the fee cap.

# shellcheck source=scripts/common.sh
. "$(dirname "${BASH_SOURCE[0]}")/common.sh"
require_cmd jq curl
load_standard_env
load_env "$KEYS_DIR/addresses.env"
[ -n "${CAST_BIN:-}" ] || require_cmd docker
[ "$#" -ge 1 ] || die "usage: fund-roles.sh <role>=<eth> ...   (roles: batcher proposer challenger unsafe_block_signer)"

deployer_addr="$(key_field deployer address)"
deployer_pk="$(key_field deployer private_key)"
min_tip_gwei="${FUND_MIN_TIP_GWEI:-0.05}"
case "$min_tip_gwei" in ''|*[!0-9.]*|*.*.*) die "FUND_MIN_TIP_GWEI must be a decimal number of gwei: $min_tip_gwei" ;; esac
min_cap_gwei="${FUND_MAX_FEE_GWEI:-0}"
case "$min_cap_gwei" in ''|*[!0-9.]*|*.*.*) die "FUND_MAX_FEE_GWEI must be a decimal number of gwei: $min_cap_gwei" ;; esac
nonce="${NONCE:-}"
if [ -n "$nonce" ]; then
  case "$nonce" in *[!0-9]*) die "NONCE must be a whole number: $nonce" ;; esac
  [ "$#" -eq 1 ] || die "NONCE replaces one pending transfer: give one role with it"
fi

# fees_wei -> "<priority fee> <fee cap>" in wei, from the latest block and the endpoint's suggestion
fees_wei() {
  local base sugg floor tip
  base="$(rpc "$L1_RPC_URL" eth_getBlockByNumber '["latest",false]' | jq -r '.result.baseFeePerGas // empty')"
  [ -n "$base" ] || die "the L1 endpoint gave no base fee"
  sugg="$(rpc "$L1_RPC_URL" eth_maxPriorityFeePerGas 2>/dev/null | jq -r '.result // "0x0"' 2>/dev/null || echo 0x0)"
  floor="$(awk -v g="$min_tip_gwei" 'BEGIN { printf "%.0f", g * 1e9 }')"
  tip=$(( sugg )); [ "$tip" -ge "$floor" ] || tip="$floor"
  cap=$(( 2 * base + tip )); least="$(awk -v g="$min_cap_gwei" 'BEGIN { printf "%.0f", g * 1e9 }')"
  [ "$cap" -ge "$least" ] || cap="$least"
  echo "$tip $cap"
}

balance_eth() { hex_to_eth "$(rpc "$L1_RPC_URL" eth_getBalance "[\"$1\",\"latest\"]" | jq -r '.result // "0x0"')"; }

role_addr() { # role -> address from keys/addresses.env
  case "$1" in
    batcher) echo "${BATCHER_ADDRESS:-}" ;;
    proposer) echo "${PROPOSER_ADDRESS:-}" ;;
    challenger) echo "${CHALLENGER_ADDRESS:-}" ;;
    unsafe_block_signer) echo "${UNSAFE_BLOCK_SIGNER_ADDRESS:-}" ;;
    *) echo "" ;;
  esac
}

wait_receipt() { # <txhash> -> receipt JSON, fails after 600 s
  local h="$1" waited=0 r
  while :; do
    r="$(rpc "$L1_RPC_URL" eth_getTransactionReceipt "[\"$h\"]" 2>/dev/null | jq -c '.result // empty' 2>/dev/null || true)"
    if [ -n "$r" ]; then printf '%s' "$r"; return 0; fi
    [ "$waited" -lt 600 ] || return 1
    sleep 12; waited=$((waited + 12))
  done
}

echo "Deployer $deployer_addr: $(balance_eth "$deployer_addr") ETH"
total=0
for spec in "$@"; do
  role="${spec%%=*}"; amount="${spec#*=}"
  addr="$(role_addr "$role")"
  [ -n "$addr" ] || die "unknown role or address missing in $KEYS_REL/addresses.env: $role"
  awk -v a="$amount" 'BEGIN { exit !(a > 0 && a < 10) }' || die "amount for $role must be between 0 and 10 ETH: $amount"
  echo "  $role $addr: $(balance_eth "$addr") ETH  ->  +$amount ETH"
  total="$(awk -v t="$total" -v a="$amount" 'BEGIN { printf "%.6f", t + a }')"
done
echo "Total to send: $total ETH"
read -r tip_wei cap_wei <<< "$(fees_wei)"
echo "Fees: priority fee $(awk -v w="$tip_wei" 'BEGIN { printf "%.3f", w / 1e9 }') gwei, fee cap $(awk -v w="$cap_wei" 'BEGIN { printf "%.3f", w / 1e9 }') gwei$([ -z "$nonce" ] || printf '; nonce %s, replacing what waits there' "$nonce")"
if [ "${YES:-0}" != "1" ]; then
  read -r -p "Send these transfers from the deployer now? [yes/NO] " answer
  [ "$answer" = "yes" ] || die "aborted; nothing was sent"
fi

for spec in "$@"; do
  role="${spec%%=*}"; amount="${spec#*=}"
  addr="$(role_addr "$role")"
  read -r tip_wei cap_wei <<< "$(fees_wei)"
  tx="$(cast send --rpc-url "$L1_RPC_URL" --private-key "$deployer_pk" --value "${amount}ether" \
        --priority-gas-price "$tip_wei" --gas-price "$cap_wei" ${nonce:+--nonce "$nonce"} --async "$addr" | tr -d '[:space:]')"
  case "$tx" in 0x*) ;; *) die "cast send failed for $role: $tx" ;; esac
  log "$role: sent $amount ETH, tx $tx"
  if ! receipt="$(wait_receipt "$tx")"; then
    sent="$(rpc "$L1_RPC_URL" eth_getTransactionByHash "[\"$tx\"]" 2>/dev/null | jq -c '.result // empty' 2>/dev/null || true)"
    echo "No receipt for $tx after 600 s. It may still be mined: look it up before anything else."
    if [ -n "$sent" ]; then
      sn=$(( $(printf '%s' "$sent" | jq -r .nonce) )); st=$(( $(printf '%s' "$sent" | jq -r '.maxPriorityFeePerGas // "0x0"') ))
      sc=$(( $(printf '%s' "$sent" | jq -r '.maxFeePerGas // "0x0"') ))
      echo "To replace it at its nonce $sn, with both fees higher than its $(awk -v w="$st" 'BEGIN { printf "%.3f", w / 1e9 }') and $(awk -v w="$sc" 'BEGIN { printf "%.3f", w / 1e9 }') gwei:"
      echo "  make fund-roles CHAIN=$CHAIN ROLES=\"$role=$amount\" NONCE=$sn FUND_MIN_TIP_GWEI=$(awk -v w="$st" 'BEGIN { g = w / 1e9 * 2; if (g < 0.1) g = 0.1; printf "%.3f", g }') FUND_MAX_FEE_GWEI=$(awk -v w="$sc" 'BEGIN { printf "%.3f", w / 1e9 * 1.25 + 0.001 }')"
    fi
    exit 1
  fi
  [ "$(( $(printf '%s' "$receipt" | jq -r .status) ))" = "1" ] || die "transfer to $role failed on chain: $tx"
  echo "  $role now $(balance_eth "$addr") ETH (block $(( $(printf '%s' "$receipt" | jq -r .blockNumber) )))"
done
echo "Deployer $deployer_addr: $(balance_eth "$deployer_addr") ETH"
