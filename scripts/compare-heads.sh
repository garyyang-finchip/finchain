#!/usr/bin/env bash
# Compare block hash and state root between two Finchain execution endpoints at the same
# height, and show each op-node's unsafe/safe/finalized heads.
#
# Usage: scripts/compare-heads.sh <rpc-a> <rpc-b> [height|safe|finalized] [opnode-rpc-a] [opnode-rpc-b]
#        RPC_A=... RPC_B=... [AT=...] [NODE_A=...] [NODE_B=...] scripts/compare-heads.sh   (what `make compare` does)
# Example: scripts/compare-heads.sh http://100.64.0.1:8545 http://127.0.0.1:8545 finalized \
#                                   http://100.64.0.1:8547 http://127.0.0.1:8547
#
# `make compare` passes its five settings by name. Until 2026-12-06 it passed them by position, so a setting
# left out moved the next one up: `make compare ... NODE_B=<B's op-node>` without NODE_A printed host B's
# heads under the label "op-node A".

# shellcheck source=scripts/common.sh
. "$(dirname "${BASH_SOURCE[0]}")/common.sh"
require_cmd jq curl

if [ "$#" -gt 0 ]; then
  A="${1:-}"; B="${2:-}"; TAG="${3:-}"; NA="${4:-}"; NB="${5:-}"
else
  A="${RPC_A:-}"; B="${RPC_B:-}"; TAG="${AT:-}"; NA="${NODE_A:-}"; NB="${NODE_B:-}"
fi
TAG="${TAG:-finalized}"
[ -n "$A" ] && [ -n "$B" ] || die "give both execution endpoints: make compare RPC_A=<host A's L2 RPC> RPC_B=<host B's L2 RPC> [AT=safe|finalized|<height>] [NODE_A=<A's op-node RPC>] [NODE_B=<B's op-node RPC>]"

sync_status() { # <op-node rpc>
  rpc "$1" optimism_syncStatus | jq -r '.result | "unsafe=\(.unsafe_l2.number) safe=\(.safe_l2.number) finalized=\(.finalized_l2.number) l1_head=\(.head_l1.number) l1_finalized=\(.finalized_l1.number)"'
}

if [ -n "$NA" ]; then echo "op-node A: $(sync_status "$NA")"; fi
if [ -n "$NB" ]; then echo "op-node B: $(sync_status "$NB")"; fi

# Resolve the height: a number, or a tag resolved on B (the verifier), then fetched on both.
case "$TAG" in
  safe|finalized|latest)
    height_hex="$(rpc "$B" eth_getBlockByNumber "[\"$TAG\",false]" | jq -r .result.number)"
    ;;
  *) height_hex="$(printf '0x%x' "$TAG")" ;;
esac

blk_a="$(rpc "$A" eth_getBlockByNumber "[\"$height_hex\",false]" | jq -c '.result | {number, hash, stateRoot, timestamp}')"
blk_b="$(rpc "$B" eth_getBlockByNumber "[\"$height_hex\",false]" | jq -c '.result | {number, hash, stateRoot, timestamp}')"

echo "height $((height_hex)) ($TAG on B)"
echo "A: $blk_a"
echo "B: $blk_b"
if [ "$(echo "$blk_a" | jq -r .hash)" = "$(echo "$blk_b" | jq -r .hash)" ] && [ "$(echo "$blk_a" | jq -r .stateRoot)" = "$(echo "$blk_b" | jq -r .stateRoot)" ]; then
  echo "RESULT: MATCH (block hash and state root identical)"
else
  echo "RESULT: MISMATCH"
  exit 2
fi
