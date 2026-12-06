#!/usr/bin/env bash
# Switch the sequencer's recover mode on host A (op-node admin RPC, admin_setRecoverMode).
#
# Usage: scripts/recover-mode.sh <on|off>
#
# For one situation only: the batcher was away for longer than the sequencing window, and every node
# has derived the chain without it - blocks that hold deposits only (docs/runbook.md section 10.4).
# In recover mode the sequencer leaves its transaction pool aside and builds the blocks a verifier
# derives by itself, moving the L1 origin forward block by block, so that what it builds and what
# L1 implies are the same chain again. Users' transactions are not sequenced while it is on.
# The setting lives in the running op-node: a restart of op-node returns it to off.
#
# Nothing else is touched: no container is restarted and no L1 transaction is sent.

# shellcheck source=scripts/common.sh
. "$(dirname "${BASH_SOURCE[0]}")/common.sh"
require_cmd curl jq
mode="${1:?on|off}"
case "$mode" in on) value=true ;; off) value=false ;; *) die "usage: recover-mode.sh <on|off>" ;; esac
load_standard_env
load_env "$(host_env a)"
NODE="http://${A_PUBLISH_IP:-$A_BIND_IP}:${A_NODE_RPC_PORT:-8547}"

heads() {
  rpc "$NODE" optimism_syncStatus | jq -r '.result
    | "  unsafe #\(.unsafe_l2.number) (L1 origin #\(.unsafe_l2.l1origin.number))   safe #\(.safe_l2.number) (L1 origin #\(.safe_l2.l1origin.number))   L1 head #\(.head_l1.number)"'
}

echo "op-node of $STACK-a at $NODE, before:"
heads || die "op-node RPC not reachable at $NODE"
if [ "${YES:-0}" != "1" ]; then
  read -r -p "Set the sequencer's recover mode of CHAIN=$CHAIN to $mode now? [yes/NO] " answer
  [ "$answer" = "yes" ] || die "aborted; nothing was changed"
fi
out="$(rpc "$NODE" admin_setRecoverMode "[$value]")"
if [ "$(echo "$out" | jq -r 'has("error")')" = "true" ]; then
  die "admin_setRecoverMode answered an error: $(echo "$out" | jq -c .error)"
fi
echo "recover mode is $mode. After 20 seconds:"
sleep 20
heads
if [ "$mode" = on ]; then
  echo "The unsafe head now runs ahead of the safe head, up to the sequencer's max safe lag; switch it off again"
  echo "once the safe head's L1 origin is back near the L1 head (make status-a, the sequencing window line)."
fi
