#!/usr/bin/env bash
# Read, at one L1 block and one L2 block, who holds each key with authority over the chain, and compare it
# with manifests/key-inventory.json and with the roles of the chain's deployment intent (docs/key-inventory.md;
# PQ-2 of the post-quantum round).
#
# Usage: scripts/key-inventory.sh [L1_BLOCK]     (default: the L1 endpoint's finalized block; L2 at its finalized block)
# Output: manifests/evidence/key-inventory-<chain>-<UTC time>.json, and one line per read on the terminal.
# Exit:   0 every holder as recorded and every role of the intent covered; 2 a difference or a gap; 1 an error.
#
# Read-only: eth_call and block reads on the L1 endpoint of .env<suffix> and on the chain's public RPC. No key
# file is opened and nothing is sent.

# shellcheck source=scripts/common.sh
. "$(dirname "${BASH_SOURCE[0]}")/common.sh"
require_cmd jq curl
[ -n "${CAST_BIN:-}" ] || require_cmd docker
load_standard_env

INV="$FINCHAIN_ROOT/manifests/key-inventory.json"
[ -f "$INV" ] || die "manifests/key-inventory.json is missing"
jq -e --arg c "$CHAIN" '.chains[$c]' "$INV" >/dev/null || die "manifests/key-inventory.json has no entry for CHAIN=$CHAIN"
ADDRS="$CHAIN_DIR/out/l1-addresses.json"; INTENT="$CHAIN_DIR/deployer/intent.toml"
[ -f "$ADDRS" ] || die "$CHAIN_REL/out/l1-addresses.json is missing"
[ -f "$INTENT" ] || die "$CHAIN_REL/deployer/intent.toml is missing"
L2_RPC="$(public_rpc)"

l2id=$(( $(rpc "$L2_RPC" eth_chainId | jq -r '.result // "0x0"') ))
[ "$l2id" = "${CHAIN_ID:-}" ] || die "the L2 endpoint $(rpc_label "$L2_RPC") answers chain id $l2id, not $CHAIN_ID"
if [ -n "${1:-}" ]; then L1_BLOCK="$1"; else
  L1_BLOCK=$(( $(rpc "$L1_RPC_URL" eth_getBlockByNumber '["finalized",false]' | jq -r '.result.number // "0x0"') ))
fi
L2_BLOCK=$(( $(rpc "$L2_RPC" eth_getBlockByNumber '["finalized",false]' | jq -r '.result.number // "0x0"') ))
[ "$L1_BLOCK" -gt 0 ] && [ "$L2_BLOCK" -gt 0 ] || die "no finalized block from the endpoints"
log "reading at L1 block $L1_BLOCK ($(rpc_label "$L1_RPC_URL")) and L2 block $L2_BLOCK ($(rpc_label "$L2_RPC"))"

# resolve <name|address> -> the L1 address a name stands for in l1-addresses.json, or the address itself
resolve() {
  case "$1" in
    0x*) echo "$1" ;;
    OpChainProxyAdmin) jq -r '.OpChainProxyAdminImpl // empty' "$ADDRS" ;;
    SuperchainConfig) jq -r '.SuperchainConfigProxy // empty' "$ADDRS" ;;
    *) jq -r --arg k "$1" '.[$k] // empty' "$ADDRS" ;;
  esac
}
# call_at <l1|l2> <address> <signature> [args...] -> the value, or "n/a"
call_at() {
  local layer="$1" a="$2" sig="$3" url block v
  shift 3
  if [ "$layer" = l1 ]; then url="$L1_RPC_URL"; block="$L1_BLOCK"; else url="$L2_RPC"; block="$L2_BLOCK"; fi
  [ -n "$a" ] || { echo "n/a"; return; }
  if v="$(cast call "$a" "$sig" "$@" --block "$block" --rpc-url "$url" 2>/dev/null)"; then echo "$v" | tr -d '\r' | head -n 1; else echo "n/a"; fi
}
lc() { printf '%s' "$1" | tr 'A-F' 'a-f'; }

results="[]"; differences=0
nkeys="$(jq --arg c "$CHAIN" '.chains[$c].keys | length' "$INV")"
for i in $(seq 0 $((nkeys - 1))); do
  key="$(jq -c --arg c "$CHAIN" --argjson i "$i" '.chains[$c].keys[$i]' "$INV")"
  id="$(printf '%s' "$key" | jq -r .id)"; holder="$(printf '%s' "$key" | jq -r '.holder // empty')"
  nreads="$(printf '%s' "$key" | jq '.reads | length')"
  for j in $(seq 0 $((nreads - 1))); do
    [ "$nreads" -gt 0 ] || break
    r="$(printf '%s' "$key" | jq -c --argjson j "$j" '.reads[$j]')"
    layer="$(printf '%s' "$r" | jq -r .layer)"; to="$(printf '%s' "$r" | jq -r .to)"; addr="$(resolve "$to")"
    if [ "$(printf '%s' "$r" | jq -r '.gameArgs // empty')" != "" ]; then
      gt="$(printf '%s' "$r" | jq -r .gameArgs)"; field="$(printf '%s' "$r" | jq -r .field)"
      what="$to.gameArgs($gt).$field"
      args="$(call_at "$layer" "$addr" 'gameArgs(uint32)(bytes)' "$gt")"
      hex="${args#0x}"; value="n/a"
      # absolutePrestate(32) | vm(20) | anchorStateRegistry(20) | delayedWETH(20) | l2ChainId(32) | proposer(20) | challenger(20)
      if [ "${#hex}" -ge 328 ]; then
        case "$field" in proposer) value="0x${hex:248:40}" ;; challenger) value="0x${hex:288:40}" ;; esac
      fi
    else
      sig="$(printf '%s' "$r" | jq -r .call)"; what="$to.${sig%%(*}()"
      value="$(call_at "$layer" "$addr" "$sig")"
      if [ "$(printf '%s' "$r" | jq -r '.match // "address"')" = bytes32-address ] && [ "$value" != n/a ]; then
        value="0x${value: -40}"
      fi
    fi
    if [ "$value" = n/a ]; then status="UNREAD"; differences=$((differences + 1))
    elif [ -z "$holder" ]; then status="READ"
    elif [ "$(lc "$value")" = "$(lc "$holder")" ]; then status="MATCH"
    else status="DIFFERENT"; differences=$((differences + 1)); fi
    printf '  %-9s %-22s %-3s %-58s %s\n' "$status" "$id" "$layer" "$what" "$value"
    results="$(jq -c --arg id "$id" --arg layer "$layer" --arg what "$what" --arg addr "$addr" --arg value "$value" \
      --arg holder "$holder" --arg status "$status" \
      '. + [{key: $id, layer: $layer, read: $what, contract: $addr, value: $value, recorded: $holder, status: $status}]' <<< "$results")"
  done
done

# every role of the deployment intent must be held by a key of the inventory, with the same holder
coverage="[]"
while IFS='=' read -r name val; do
  name="$(printf '%s' "$name" | tr -d ' ')"; val="$(printf '%s' "$val" | tr -d ' "')"
  [ -n "$name" ] || continue
  row="$(jq -c --arg c "$CHAIN" --arg r "$name" '[.chains[$c].keys[] | select(.intentRoles | index($r))][0] // empty' "$INV")"
  if [ -z "$row" ]; then status="MISSING"; rid=""; rh=""; differences=$((differences + 1))
  else
    rid="$(printf '%s' "$row" | jq -r .id)"; rh="$(printf '%s' "$row" | jq -r '.holder // empty')"
    if [ "$(lc "$rh")" = "$(lc "$val")" ]; then status="COVERED"; else status="DIFFERENT"; differences=$((differences + 1)); fi
  fi
  printf '  %-9s intent role %-20s %s -> %s\n' "$status" "$name" "$val" "${rid:-no key of the inventory}"
  coverage="$(jq -c --arg role "$name" --arg intent "$val" --arg key "$rid" --arg status "$status" \
    '. + [{intentRole: $role, holder: $intent, key: $key, status: $status}]' <<< "$coverage")"
done < <(awk '/^[ \t]*\[chains\.roles\]/ { on = 1; next } /^[ \t]*\[/ { on = 0 } on && /=/' "$INTENT")

mkdir -p "$FINCHAIN_ROOT/manifests/evidence"
at="$(date -u +%Y%m%dT%H%M%SZ)"
OUT="$FINCHAIN_ROOT/manifests/evidence/key-inventory-$CHAIN-$at.json"
jq -n --arg chain "$CHAIN" --argjson chainId "$CHAIN_ID" --arg env "$ENVIRONMENT" \
  --argjson l1Block "$L1_BLOCK" --argjson l2Block "$L2_BLOCK" --arg l1 "$(rpc_label "$L1_RPC_URL")" --arg l2 "$(rpc_label "$L2_RPC")" \
  --arg at "$at" --arg invSha "$(sha256_of "$INV")" --arg intentSha "$(sha256_of "$INTENT")" \
  --argjson results "$results" --argjson coverage "$coverage" --argjson differences "$differences" \
  '{schema: "finchain.key-inventory-reading/1", chain: $chain, chainId: $chainId, environment: $env, takenAt: $at,
    l1: {block: $l1Block, endpoint: $l1}, l2: {block: $l2Block, endpoint: $l2},
    inventory: {file: "manifests/key-inventory.json", sha256: $invSha}, intent: {sha256: $intentSha},
    reads: $results, intentCoverage: $coverage, differences: $differences,
    ok: ($differences == 0)}' > "$OUT"
echo "written: ${OUT#"$FINCHAIN_ROOT"/}"
if [ "$differences" -eq 0 ]; then echo "RESULT: every holder as recorded; every role of the intent covered"; else echo "RESULT: $differences difference(s): read the lines above"; exit 2; fi
