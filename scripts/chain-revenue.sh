#!/usr/bin/env bash
# ECO-2: the chain's revenue and cost reconciliation, read-only (docs/chain-revenue.md). At one finalized L2 block
# and one finalized L1 block it reads what the chain itself says about money: the four fee vaults of the L2 (what
# each has collected, what it holds, what it has paid out, to whom it pays and under what condition), the fee
# parameters in force (L1Block on L2, SystemConfig on L1), the L1 balances and transaction counts of the hot roles,
# the dispute games and the bonds they hold, and - when chain/<chain>/funding.json lists the transfers that funded
# the roles - each role's spend as funding minus balance, every transfer verified by its hash. It writes
# manifests/evidence/chain-revenue-<chainId>-<date>.json with every figure beside the call that produced it.
#
# What it never does: a balance is not income, a figure it cannot read is "pending audit" and never zero, and it
# sends nothing, changes no recipient, permission or parameter, and opens no key file.
#
# Usage: CHAIN=mainnet scripts/chain-revenue.sh [l2-rpc] [l1-rpc]
#   The L2 RPC: the argument, else PUBLIC_RPC_URL of .env<suffix>, else the chain's public endpoint.
#   The L1 RPC: the argument, else L1_RPC_URL in the environment, else node-b/.env<suffix>, else .env<suffix>; the
#   report names it by scheme and host only. GAMES=all|none|<n> (default all) bounds the game reads.
# Reads the chain only (curl + jq, and python3 for the wei arithmetic, which is exact to the wei where jq's numbers
# are not; no key, no docker, no cast). Exit 3 when a read that the reconciliation needs could not be made; the
# report still lists what was read.

# shellcheck source=scripts/common.sh
. "$(dirname "${BASH_SOURCE[0]}")/common.sh"
require_cmd jq curl awk python3

L2="${1:-$(public_rpc)}"
L1="${2:-${L1_RPC_URL:-}}"
if [ -z "$L1" ]; then
  for f in "$(host_env b)" "$FINCHAIN_ROOT/.env$ENV_SUFFIX"; do
    [ -f "$f" ] && L1="$(grep -E '^L1_RPC_URL=' "$f" | tail -1 | cut -d= -f2- | tr -d '"')" && [ -n "$L1" ] && break
  done
fi
[ -n "$L1" ] || die "no L1 RPC: pass it as the second argument or set L1_RPC_URL"
L2_LABEL="$(rpc_label "$L2")"; L1_LABEL="$(rpc_label "$L1")"
GAMES="${GAMES:-all}"

REC="$CHAIN_DIR/out/chain-record.json"; [ -f "$REC" ] || die "chain record not found: $REC (CHAIN=$CHAIN)"
ROLLUP="$CHAIN_DIR/out/rollup.json"; [ -f "$ROLLUP" ] || die "rollup config not found: $ROLLUP"
INV="$FINCHAIN_ROOT/manifests/key-inventory.json"; [ -f "$INV" ] || die "manifests/key-inventory.json is missing"
jq -e --arg c "$CHAIN" '.chains[$c]' "$INV" >/dev/null || die "manifests/key-inventory.json has no entry for CHAIN=$CHAIN"
FUNDING="$CHAIN_DIR/funding.json"
OUT_DIR="$FINCHAIN_ROOT/manifests/evidence"; mkdir -p "$OUT_DIR"

CHAIN_ID="$(jq -r '.chainId' "$REC")"
L1_CHAIN_ID="$(jq -r '.l1_chain_id' "$ROLLUP")"
DGF="$(jq -r '.l1.DisputeGameFactoryProxy' "$REC")"; PORTAL="$(jq -r '.l1.OptimismPortalProxy' "$REC")"
SYSCFG="$(jq -r '.l1.SystemConfigProxy' "$REC")"
BATCH_INBOX="$(jq -r '.batch_inbox_address' "$ROLLUP")"
L2_GENESIS_TIME="$(jq -r '.genesis.l2_time' "$ROLLUP")"
holder() { jq -r --arg c "$CHAIN" --arg id "$1" '.chains[$c].keys[] | select(.id == $id) | .holder' "$INV"; }
OWNER="$(holder owner)"; BATCHER="$(holder batcher)"; PROPOSER="$(holder proposer)"; CHALLENGER="$(holder challenger)"; DEPLOYER="$(holder deployer)"
for v in OWNER BATCHER PROPOSER CHALLENGER DEPLOYER; do [ -n "${!v}" ] || die "manifests/key-inventory.json names no $v for CHAIN=$CHAIN"; done

# the predeploys of an OP Stack L2 (op-contracts v7): the four fee vaults and the L1 attributes contract
SEQ_VAULT=0x4200000000000000000000000000000000000011
BASE_VAULT=0x4200000000000000000000000000000000000019
L1FEE_VAULT=0x420000000000000000000000000000000000001a
OPFEE_VAULT=0x420000000000000000000000000000000000001b
L1BLOCK=0x4200000000000000000000000000000000000015

# selectors (keccak of the signature, first four bytes): the calls this script makes
SEL_RECIPIENT=0x66d003ac        # recipient()
SEL_MIN_WITHDRAWAL=0x8312f149   # minWithdrawalAmount()
SEL_WITHDRAWAL_NET=0x82356d8a   # withdrawalNetwork() -> 0 L1, 1 L2
SEL_TOTAL_PROCESSED=0x84411d65  # totalProcessed()
SEL_VERSION=0x54fd4d50          # version()
SEL_BASEFEE_SCALAR=0xc5985918   # baseFeeScalar() (L1Block)
SEL_BLOB_SCALAR=0x68d5dca6      # blobBaseFeeScalar() (L1Block)
SEL_OPFEE_SCALAR=0x4d5d9a2a     # operatorFeeScalar() (L1Block and SystemConfig)
SEL_OPFEE_CONST=0x16d3bc7f      # operatorFeeConstant() (L1Block and SystemConfig)
SEL_L1_BASEFEE=0x5cf24969       # basefee() (L1Block)
SEL_L1_BLOBFEE=0xf8206140       # blobBaseFee() (L1Block)
SEL_L1_NUMBER=0x8381f58a        # number() (L1Block): the L1 origin of the L2 block
SEL_BATCHER_HASH=0xe81b2c6d     # batcherHash() (SystemConfig)
SEL_SC_BASEFEE_SCALAR=0xbfb14fb7 # basefeeScalar() (SystemConfig)
SEL_SC_BLOB_SCALAR=0xec707517   # blobbasefeeScalar() (SystemConfig)
SEL_GAS_LIMIT=0xf68016b7        # gasLimit() (SystemConfig)
SEL_OWNER=0x8da5cb5b            # owner()
SEL_UNSAFE_SIGNER=0x1fd19ee1    # unsafeBlockSigner() (SystemConfig)
SEL_GAME_COUNT=0x4d1975b4       # gameCount() (factory)
SEL_GAME_AT=0xbb8aa1fc          # gameAtIndex(uint256) -> (GameType, Timestamp, IDisputeGame)
SEL_INIT_BONDS=0x6593dc6e       # initBonds(uint32) (factory)
SEL_RESPECTED=0x3c9f397c        # respectedGameType() (portal)
SEL_STATUS=0x200d2ed2           # status() (game) -> 0 IN_PROGRESS, 1 CHALLENGER_WINS, 2 DEFENDER_WINS
SEL_CREDIT=0xd5d44d80           # credit(address) (game)

PENDING=()   # what could not be read, and so stays "pending audit"
FAILED=0

# call <url> <method> <params> -> the result as JSON, asked again on an error or an empty answer (a public endpoint
# drops or rate-limits a burst); an empty result after the last attempt (six unless RPC_TRIES says) is reported by the caller, never taken as zero
call() {
  local url="$1" method="$2" params="$3" attempt raw r
  for ((attempt = 1; attempt <= ${RPC_TRIES:-6}; attempt++)); do
    raw="$(rpc "$url" "$method" "$params" 2>/dev/null || true)"
    r="$(jq -c 'if .error then empty else .result end' <<<"$raw" 2>/dev/null || true)"
    if [ -n "$r" ] && [ "$r" != "null" ]; then echo "$r"; return 0; fi
    sleep $((attempt * 2))
  done
  return 1
}
# ecall <url> <to> <data> <block-tag> -> the raw hex of an eth_call, or nothing (a revert, or no answer)
ecall() {
  local r
  r="$(call "$1" eth_call "[{\"to\":\"$2\",\"data\":\"$3\"},\"$4\"]" || true)"
  r="$(jq -r '. // empty' <<<"$r" 2>/dev/null || true)"
  [ -n "$r" ] && [ "$r" != "0x" ] && echo "$r"
}
# num <op> <values...>: exact integer arithmetic on hex (0x...) or decimal strings - dec, add, sub (first minus the rest),
# ge (1 when the first is at least the second), pct (first as a percentage of the second, to four significant figures,
# so that a small share is not floored to 0; -1 on a zero divisor).
# jq's numbers are doubles and lose wei above 2^53; every wei figure here goes through this instead
num() {
  python3 -c '
import sys
def n(s):
    s = s.strip()
    return int(s, 16) if s.startswith("0x") else int(s or "0")
op, a = sys.argv[1], [n(x) for x in sys.argv[2:]]
from decimal import Decimal, getcontext
getcontext().prec = 40
def pct(x, y):
    if not y: return -1
    q = Decimal(x) * 100 / Decimal(y)
    return "0" if q == 0 else format(q.quantize(Decimal(1).scaleb(q.adjusted() - 3)).normalize(), "f")
print({"dec": lambda: a[0], "add": lambda: sum(a), "sub": lambda: a[0] - sum(a[1:]), "ge": lambda: int(a[0] >= a[1]),
       "pct": lambda: pct(a[0], a[1])}[op]())' "$@"
}
word_n() { printf '%d' "0x$(printf '%s' "$1" | cut -c$((3 + 64 * $2))-$((2 + 64 * ($2 + 1))))"; }   # fits 64 bits
word_dec() { num dec "0x$(printf '%s' "$1" | cut -c$((3 + 64 * $2))-$((2 + 64 * ($2 + 1))))"; }   # a wei amount, exact, as a decimal string
word_addr() { echo "0x$(printf '%s' "$1" | cut -c$((27 + 64 * $2))-$((2 + 64 * ($2 + 1))))"; }
word_hex() { echo "0x$(printf '%s' "$1" | cut -c$((3 + 64 * $2))-$((2 + 64 * ($2 + 1))))"; }
pad_u() { printf '%064x' "$1"; }
pad_a() { printf '%064s' "$(printf '%s' "$1" | sed 's/^0x//')" | tr ' ' 0; }
hex_dec() { num dec "$1"; }
# abi_string <hex>: the string an eth_call returned (offset, length, bytes), decoded exactly
abi_string() { python3 -c 'import sys; h = sys.argv[1][2:]; n = int(h[64:128], 16); print(bytes.fromhex(h[128:128 + 2 * n]).decode("utf-8", "replace"))' "$1" 2>/dev/null || true; }
iso_of() { date -u -d "@$1" +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || date -u -r "$1" +%Y-%m-%dT%H:%M:%SZ; }
lower() { tr '[:upper:]' '[:lower:]'; }
pending() { PENDING+=("$1"); warn "pending audit: $1"; FAILED=1; }

# ---- the two pinned blocks -------------------------------------------------------------------------------------------
l2_chain="$(call "$L2" eth_chainId '[]' | jq -r .)" || die "$L2_LABEL did not answer eth_chainId"
[ "$((l2_chain))" = "$CHAIN_ID" ] || die "$L2_LABEL is chain $((l2_chain)), not $CHAIN_ID (CHAIN=$CHAIN)"
l1_chain="$(call "$L1" eth_chainId '[]' | jq -r .)" || die "$L1_LABEL did not answer eth_chainId"
[ "$((l1_chain))" = "$L1_CHAIN_ID" ] || die "$L1_LABEL is L1 chain $((l1_chain)), but $CHAIN settles on L1 chain $L1_CHAIN_ID"
l2_block="$(call "$L2" eth_getBlockByNumber '["finalized",false]')" || die "could not read the finalized L2 block"
L2_N=$(( $(jq -r .number <<<"$l2_block") )); L2_TS=$(( $(jq -r .timestamp <<<"$l2_block") )); L2_TAG="$(printf '0x%x' "$L2_N")"
L2_HASH="$(jq -r .hash <<<"$l2_block")"
l1_block="$(call "$L1" eth_getBlockByNumber '["finalized",false]')" || die "could not read the finalized L1 block"
L1_N=$(( $(jq -r .number <<<"$l1_block") )); L1_TS=$(( $(jq -r .timestamp <<<"$l1_block") )); L1_TAG="$(printf '0x%x' "$L1_N")"
L1_HASH="$(jq -r .hash <<<"$l1_block")"
L1_BASEFEE_NOW="$(hex_dec "$(jq -r '.baseFeePerGas // "0x0"' <<<"$l1_block")")"
echo "chain $CHAIN_ID via $L2_LABEL: finalized #$L2_N ($(iso_of "$L2_TS")); L1 $L1_CHAIN_ID via $L1_LABEL: finalized #$L1_N ($(iso_of "$L1_TS"))"

# ---- the fee vaults on L2 --------------------------------------------------------------------------------------------
# vault <name> <address> -> one JSON object: configuration, balance, total paid out, and collected = balance + paid out
vault() {
  local name="$1" addr="$2" code recipient minw net total bal ver collected
  code="$(call "$L2" eth_getCode "[\"$addr\",\"$L2_TAG\"]" | jq -r .)" || code=""
  if [ -z "$code" ] || [ "$code" = "0x" ]; then
    pending "$name at $addr has no code at L2 block $L2_N"
    jq -cn --arg n "$name" --arg a "$addr" '{name: $n, address: $a, code: false}'; return
  fi
  recipient="$(ecall "$L2" "$addr" "$SEL_RECIPIENT" "$L2_TAG")"; minw="$(ecall "$L2" "$addr" "$SEL_MIN_WITHDRAWAL" "$L2_TAG")"
  net="$(ecall "$L2" "$addr" "$SEL_WITHDRAWAL_NET" "$L2_TAG")"; total="$(ecall "$L2" "$addr" "$SEL_TOTAL_PROCESSED" "$L2_TAG")"
  ver="$(ecall "$L2" "$addr" "$SEL_VERSION" "$L2_TAG")"
  bal="$(call "$L2" eth_getBalance "[\"$addr\",\"$L2_TAG\"]" | jq -r .)" || bal=""
  if [ -z "$recipient" ] || [ -z "$minw" ] || [ -z "$net" ] || [ -z "$total" ] || [ -z "$bal" ]; then
    pending "$name: a getter did not answer (recipient/minWithdrawalAmount/withdrawalNetwork/totalProcessed/balance)"
    jq -cn --arg n "$name" --arg a "$addr" '{name: $n, address: $a, code: true, read: false}'; return
  fi
  local bal_dec mw_dec tp_dec
  bal_dec="$(hex_dec "$bal")"; mw_dec="$(word_dec "$minw" 0)"; tp_dec="$(word_dec "$total" 0)"
  collected="$(num add "$bal_dec" "$tp_dec")"
  jq -cn --arg n "$name" --arg a "$addr" --arg r "$(word_addr "$recipient" 0)" --arg mw "$mw_dec" \
    --argjson net "$(word_n "$net" 0)" --arg tp "$tp_dec" --arg bal "$bal_dec" --arg balhex "$bal" \
    --arg col "$collected" --argjson wd "$(num ge "$bal_dec" "$mw_dec")" --arg ver "$( [ -n "$ver" ] && abi_string "$ver" )" '
    {name: $n, address: $a, code: true, read: true,
     recipient: $r, minWithdrawalAmountWei: $mw, withdrawalNetwork: (if $net == 0 then "L1" elif $net == 1 then "L2" else ($net | tostring) end),
     version: $ver, balanceWei: $bal, balanceHex: $balhex, totalProcessedWei: $tp, collectedWei: $col,
     withdrawable: ($wd == 1),
     reads: {recipient: "recipient()", minWithdrawalAmount: "minWithdrawalAmount()", withdrawalNetwork: "withdrawalNetwork()", totalProcessed: "totalProcessed()", balance: "eth_getBalance"},
     meaning: "collected = balance + totalProcessed: everything this vault ever received; balance is what it holds now; totalProcessed what withdraw() has sent to the recipient; a withdrawal is possible only when the balance reaches minWithdrawalAmount, and goes to the recipient on the network named"}'
}
echo "== fee vaults at L2 block $L2_N"
VAULTS="$(jq -cn \
  --argjson s "$(vault SequencerFeeVault "$SEQ_VAULT")" --argjson b "$(vault BaseFeeVault "$BASE_VAULT")" \
  --argjson l "$(vault L1FeeVault "$L1FEE_VAULT")" --argjson o "$(vault OperatorFeeVault "$OPFEE_VAULT")" '[$s, $b, $l, $o]')"
jq -r '.[] | if .read then "  \(.name): collected \(.collectedWei) wei, holds \(.balanceWei), paid out \(.totalProcessedWei); recipient \(.recipient) on \(.withdrawalNetwork), min withdrawal \(.minWithdrawalAmountWei) wei" else "  \(.name): not read" end' <<<"$VAULTS"

# ---- the fee parameters in force -------------------------------------------------------------------------------------
l1block() { local r; r="$(ecall "$L2" "$L1BLOCK" "$1" "$L2_TAG")"; [ -n "$r" ] && word_dec "$r" 0; }
L1B_BASEFEE_SCALAR="$(l1block "$SEL_BASEFEE_SCALAR")"; L1B_BLOB_SCALAR="$(l1block "$SEL_BLOB_SCALAR")"
L1B_OPFEE_SCALAR="$(l1block "$SEL_OPFEE_SCALAR")"; L1B_OPFEE_CONST="$(l1block "$SEL_OPFEE_CONST")"
L1B_BASEFEE="$(l1block "$SEL_L1_BASEFEE")"; L1B_BLOBFEE="$(l1block "$SEL_L1_BLOBFEE")"; L1B_NUMBER="$(l1block "$SEL_L1_NUMBER")"
[ -n "$L1B_BASEFEE_SCALAR" ] && [ -n "$L1B_BLOB_SCALAR" ] || pending "L1Block scalars not read at L2 block $L2_N"
syscfg() { local r; r="$(ecall "$L1" "$SYSCFG" "$1" "$L1_TAG")"; [ -n "$r" ] && echo "$r"; }
SC_OWNER="$(syscfg "$SEL_OWNER")"; SC_BATCHER="$(syscfg "$SEL_BATCHER_HASH")"; SC_SIGNER="$(syscfg "$SEL_UNSAFE_SIGNER")"
SC_GAS="$(syscfg "$SEL_GAS_LIMIT")"; SC_BF="$(syscfg "$SEL_SC_BASEFEE_SCALAR")"; SC_BLOB="$(syscfg "$SEL_SC_BLOB_SCALAR")"
SC_OPS="$(syscfg "$SEL_OPFEE_SCALAR")"; SC_OPC="$(syscfg "$SEL_OPFEE_CONST")"
[ -n "$SC_OWNER" ] && [ -n "$SC_BATCHER" ] || pending "SystemConfig not read at L1 block $L1_N"
L2_BASEFEE="$(hex_dec "$(jq -r '.baseFeePerGas // "0x0"' <<<"$l2_block")")"; L2_GAS_USED="$(hex_dec "$(jq -r .gasUsed <<<"$l2_block")")"
L2_GAS_LIMIT="$(hex_dec "$(jq -r .gasLimit <<<"$l2_block")")"; L2_TXS="$(jq -r '.transactions | length' <<<"$l2_block")"
PARAMS="$(jq -cn --arg bfs "${L1B_BASEFEE_SCALAR:-}" --arg bbs "${L1B_BLOB_SCALAR:-}" --arg ops "${L1B_OPFEE_SCALAR:-}" --arg opc "${L1B_OPFEE_CONST:-}" \
  --arg l1bf "${L1B_BASEFEE:-}" --arg l1blob "${L1B_BLOBFEE:-}" --arg l1n "${L1B_NUMBER:-}" \
  --arg sco "$( [ -n "$SC_OWNER" ] && word_addr "$SC_OWNER" 0 )" --arg scb "$( [ -n "$SC_BATCHER" ] && word_hex "$SC_BATCHER" 0 )" \
  --arg scs "$( [ -n "$SC_SIGNER" ] && word_addr "$SC_SIGNER" 0 )" --arg scg "$( [ -n "$SC_GAS" ] && word_dec "$SC_GAS" 0 )" \
  --arg scbf "$( [ -n "$SC_BF" ] && word_dec "$SC_BF" 0 )" --arg scblob "$( [ -n "$SC_BLOB" ] && word_dec "$SC_BLOB" 0 )" \
  --arg scops "$( [ -n "$SC_OPS" ] && word_dec "$SC_OPS" 0 )" --arg scopc "$( [ -n "$SC_OPC" ] && word_dec "$SC_OPC" 0 )" \
  --arg l2bf "$L2_BASEFEE" --arg l2gu "$L2_GAS_USED" --arg l2gl "$L2_GAS_LIMIT" --argjson l2tx "$L2_TXS" --arg l1now "$L1_BASEFEE_NOW" '
  {l1BlockOnL2: {address: "0x4200000000000000000000000000000000000015", baseFeeScalar: $bfs, blobBaseFeeScalar: $bbs, operatorFeeScalar: $ops, operatorFeeConstant: $opc,
                 l1BaseFeeWei: $l1bf, l1BlobBaseFeeWei: $l1blob, l1Origin: $l1n,
                 meaning: "the L1 data fee of an L2 transaction is computed from these: (baseFeeScalar x l1BaseFee x 16 + blobBaseFeeScalar x l1BlobBaseFee) x estimated size / 16e6; the operator fee is operatorFeeScalar x gasUsed / 1e6 + operatorFeeConstant; both scalars zero means no operator fee and nothing for the OperatorFeeVault"},
   systemConfigOnL1: {owner: $sco, batcherHash: $scb, unsafeBlockSigner: $scs, gasLimit: $scg, basefeeScalar: $scbf, blobbasefeeScalar: $scblob, operatorFeeScalar: $scops, operatorFeeConstant: $scopc,
                 meaning: "the owner sets these; the L2 reads them through deposits into L1Block"},
   l2FinalizedBlock: {baseFeePerGasWei: $l2bf, gasUsed: $l2gu, gasLimit: $l2gl, transactions: $l2tx, meaning: "one block; the chain is quiet when gasUsed is the deposit transaction alone"},
   l1FinalizedBlock: {baseFeePerGasWei: $l1now}}')"
echo "== parameters: L1Block baseFeeScalar ${L1B_BASEFEE_SCALAR:-?}, blobBaseFeeScalar ${L1B_BLOB_SCALAR:-?}, operator fee scalar ${L1B_OPFEE_SCALAR:-?} constant ${L1B_OPFEE_CONST:-?}; L1 base fee now $L1_BASEFEE_NOW wei"

# ---- the roles on L1 and L2 ------------------------------------------------------------------------------------------
# role <name> <address> -> balances on both layers and the L1 transaction count (the number of transactions it sent)
role() {
  local name="$1" addr="$2" b1 b2 n1
  b1="$(call "$L1" eth_getBalance "[\"$addr\",\"$L1_TAG\"]" | jq -r .)" || b1=""
  n1="$(call "$L1" eth_getTransactionCount "[\"$addr\",\"$L1_TAG\"]" | jq -r .)" || n1=""
  b2="$(call "$L2" eth_getBalance "[\"$addr\",\"$L2_TAG\"]" | jq -r .)" || b2=""
  [ -n "$b1" ] && [ -n "$n1" ] && [ -n "$b2" ] || pending "$name ($addr): a balance or transaction count was not read"
  jq -cn --arg n "$name" --arg a "$addr" --arg b1 "$( [ -n "$b1" ] && hex_dec "$b1" )" --arg n1 "$( [ -n "$n1" ] && hex_dec "$n1" )" --arg b2 "$( [ -n "$b2" ] && hex_dec "$b2" )" \
    '{role: $n, address: $a, l1BalanceWei: (if $b1 == "" then null else $b1 end), l1TransactionsSent: (if $n1 == "" then null else ($n1 | tonumber) end), l2BalanceWei: (if $b2 == "" then null else $b2 end)}'
}
echo "== roles at L1 block $L1_N and L2 block $L2_N"
ROLES="$(jq -cn --argjson o "$(role owner "$OWNER")" --argjson d "$(role deployer "$DEPLOYER")" --argjson b "$(role batcher "$BATCHER")" \
  --argjson p "$(role proposer "$PROPOSER")" --argjson c "$(role challenger "$CHALLENGER")" '[$o, $d, $b, $p, $c]')"
jq -r '.[] | "  \(.role) \(.address): L1 \(.l1BalanceWei // "?") wei, \(.l1TransactionsSent // "?") L1 transactions sent; L2 \(.l2BalanceWei // "?") wei"' <<<"$ROLES"

# ---- the dispute games and their bonds on L1 -------------------------------------------------------------------------
respected="$(ecall "$L1" "$PORTAL" "$SEL_RESPECTED" "$L1_TAG")"; RESPECTED="$( [ -n "$respected" ] && word_n "$respected" 0 )"
count="$(ecall "$L1" "$DGF" "$SEL_GAME_COUNT" "$L1_TAG")"; GAME_COUNT="$( [ -n "$count" ] && word_n "$count" 0 )"
[ -n "$RESPECTED" ] && [ -n "$GAME_COUNT" ] || pending "the portal's respected game type or the factory's game count was not read"
bond_of() { local r; r="$(ecall "$L1" "$DGF" "${SEL_INIT_BONDS}$(pad_u "$1")" "$L1_TAG")"; [ -n "$r" ] && word_dec "$r" 0; }
BOND_RESPECTED="$( [ -n "$RESPECTED" ] && bond_of "$RESPECTED" )"
GAMES_JSON="[]"; in_progress=0; defender=0; challenger_wins=0; credit_sum=0; bonds_in_flight=0
if [ "$GAMES" != none ] && [ -n "$GAME_COUNT" ]; then
  first=0; [ "$GAMES" != all ] && [ "$GAMES" -lt "$GAME_COUNT" ] && first=$((GAME_COUNT - GAMES))
  for ((i = first; i < GAME_COUNT; i++)); do
    g="$(ecall "$L1" "$DGF" "${SEL_GAME_AT}$(pad_u "$i")" "$L1_TAG")"
    if [ -z "$g" ]; then pending "game $i was not read"; continue; fi
    gtype="$(word_n "$g" 0)"; gts="$(word_n "$g" 1)"; proxy="$(word_addr "$g" 2)"
    st="$(ecall "$L1" "$proxy" "$SEL_STATUS" "$L1_TAG")"; status="$( [ -n "$st" ] && word_n "$st" 0 )"
    cr="$(ecall "$L1" "$proxy" "${SEL_CREDIT}$(pad_a "$PROPOSER")" "$L1_TAG")"; credit="$( [ -n "$cr" ] && word_dec "$cr" 0 || echo 0 )"
    bond="$(bond_of "$gtype")"
    case "${status:-}" in
      0) in_progress=$((in_progress + 1)); bonds_in_flight="$(num add "$bonds_in_flight" "${bond:-0}")" ;;
      1) challenger_wins=$((challenger_wins + 1)) ;;
      2) defender=$((defender + 1)) ;;
      *) pending "game $i ($proxy): status not read" ;;
    esac
    credit_sum="$(num add "$credit_sum" "$credit")"
    GAMES_JSON="$(jq -cn --argjson gs "$GAMES_JSON" --argjson i "$i" --argjson t "$gtype" --arg ts "$(iso_of "$gts")" --arg p "$proxy" \
      --arg s "$( case "${status:-}" in 0) echo IN_PROGRESS ;; 1) echo CHALLENGER_WINS ;; 2) echo DEFENDER_WINS ;; *) echo "not read" ;; esac )" \
      --arg c "$credit" --arg b "${bond:-}" '$gs + [{index: $i, gameType: $t, createdAt: $ts, proxy: $p, status: $s, proposerCreditWei: $c, initBondWei: $b}]')"
  done
fi
GAMES_SUMMARY="$(jq -cn --arg r "${RESPECTED:-}" --arg n "${GAME_COUNT:-}" --arg b "${BOND_RESPECTED:-}" --argjson ip "$in_progress" --argjson dw "$defender" --argjson cw "$challenger_wins" \
  --arg cs "$credit_sum" --arg bf "$bonds_in_flight" --argjson games "$GAMES_JSON" --arg read "$GAMES" '
  {factory: "'"$DGF"'", portal: "'"$PORTAL"'", respectedGameType: $r, gameCount: $n, initBondOfRespectedTypeWei: $b,
   inProgress: $ip, defenderWins: $dw, challengerWins: $cw, bondsInFlightWei: $bf, proposerCreditUnclaimedWei: $cs, gamesRead: $read, games: $games,
   meaning: "a game creation locks the proposer`s bond; when the game resolves for the defender the bond returns as credit, claimable after the DelayedWETH delay; bonds in flight are capital, not cost; a credit is money on its way back"}')"
echo "== games: $GAME_COUNT in all (respected type ${RESPECTED:-?}, bond ${BOND_RESPECTED:-?} wei); in progress $in_progress, defender wins $defender, challenger wins $challenger_wins; bonds in flight $bonds_in_flight wei, proposer credit unclaimed $credit_sum wei"

# ---- the funding ledger: the transfers that funded the roles, each verified by its hash --------------------------------
# chain/<chain>/funding.json: {"transfers": [{"role": "batcher", "tx": "0x...", "note": "..."}]} - the owner lists the hashes of
# the transfers from his wallet or the deployer to a role; this reads each, checks that it paid the role, and sums them.
# Spend = funding - balance - (for the proposer) bonds in flight and unclaimed credit. Without the ledger a role's spend
# is pending audit: a balance alone says nothing about what was spent.
FUNDING_JSON='{"present": false}'
if [ -f "$FUNDING" ]; then
  rows="[]"; ok=1
  while IFS=$'\t' read -r role tx note; do
    [ -n "$tx" ] || continue
    want="$(holder "$role")"
    t="$(call "$L1" eth_getTransactionByHash "[\"$tx\"]")" || t=""
    if [ -z "$t" ] || [ "$t" = null ]; then pending "funding transfer $tx ($role) was not found on L1"; ok=0; continue; fi
    to="$(jq -r '.to // ""' <<<"$t" | lower)"; from="$(jq -r .from <<<"$t")"; value="$(hex_dec "$(jq -r '.value // "0x0"' <<<"$t")")"
    blk="$(hex_dec "$(jq -r '.blockNumber // "0x0"' <<<"$t")")"; input="$(jq -r '.input // "0x"' <<<"$t")"
    # The outcome. A receipt says it, when the endpoint serves one; public endpoints prune old receipts and answer
    # null for them (on 2026-12-10 one served none older than about two weeks). A receipt that says failed is
    # failed. With no receipt, a mined transaction with no input to an account with no code is a plain transfer,
    # and a plain transfer once mined cannot fail - its gas is the intrinsic 21000 and a sender short of the value
    # is never included - so it is counted, and the record says it was inferred and why.
    rc="$(RPC_TRIES=2 call "$L1" eth_getTransactionReceipt "[\"$tx\"]")" || rc=""
    outcome=""
    if [ -n "$rc" ] && [ "$rc" != null ]; then
      [ "$(hex_dec "$(jq -r '.status // "0x0"' <<<"$rc")")" = 1 ] && outcome="succeeded (receipt status 1)" || outcome="failed (receipt status 0)"
    else
      code="$(call "$L1" eth_getCode "[\"$to\",\"$L1_TAG\"]" | jq -r . 2>/dev/null || true)"
      if [ "$blk" -gt 0 ] && [ "$input" = 0x ] && [ "$code" = 0x ]; then
        outcome="succeeded (inferred: no receipt served; a mined plain transfer, no input, to an account with no code at the pinned block)"
      else
        outcome="unknown (no receipt served, and not a plain transfer to an account without code)"
      fi
    fi
    valid=true
    if [ "$to" != "$(printf '%s' "$want" | lower)" ]; then valid=false; pending "funding transfer $tx is to $to, not the $role $want"; ok=0; fi
    case "$outcome" in
      succeeded*) ;;
      *) valid=false; pending "funding transfer $tx: $outcome"; ok=0 ;;
    esac
    if [ "$blk" -gt "$L1_N" ] 2>/dev/null; then valid=false; pending "funding transfer $tx is after the pinned L1 block $L1_N"; ok=0; fi
    rows="$(jq -cn --argjson rows "$rows" --arg role "$role" --arg tx "$tx" --arg from "$from" --arg to "$to" --arg v "$value" --arg b "$blk" --arg note "$note" --arg out "$outcome" --argjson valid "$valid" \
      '$rows + [{role: $role, tx: $tx, from: $from, to: $to, valueWei: $v, block: ($b | tonumber), outcome: $out, note: $note, valid: $valid}]')"
  done < <(jq -r '.transfers[] | [.role, .tx, (.note // "")] | @tsv' "$FUNDING")
  FUNDING_JSON="$(jq -cn --argjson rows "$rows" --argjson ok "$( [ "$ok" = 1 ] && echo true || echo false )" --arg f "$(sha256_of "$FUNDING")" '{present: true, file: "'"$CHAIN_REL"'/funding.json", sha256: $f, complete: $ok, transfers: $rows}')"
else
  pending "no $CHAIN_REL/funding.json: the roles' spend cannot be computed (funding minus balance); list the transfers that funded each role, by hash"
fi
# spend per role: funding - L1 balance (- bonds in flight and credit for the proposer), when every transfer of the role is valid
spend() {
  local role="$1" sum bal extra="${2:-0}"
  local values
  values="$(jq -r --arg r "$role" '[.transfers[]? | select(.role == $r and .valid) | .valueWei] | join(" ")' <<<"$FUNDING_JSON")"
  bal="$(jq -r --arg r "$role" '.[] | select(.role == $r) | .l1BalanceWei // empty' <<<"$ROLES")"
  local invalid
  invalid="$(jq -r --arg r "$role" '[.transfers[]? | select(.role == $r and (.valid | not))] | length' <<<"$FUNDING_JSON")"
  # a role's spend is computed only when the ledger names at least one valid transfer to it and none that failed its checks
  if [ -z "$values" ] || [ -z "$bal" ] || [ "${invalid:-1}" != 0 ]; then echo null; return; fi
  # shellcheck disable=SC2086
  sum="$(num add $values)"
  jq -n --arg s "$sum" --arg b "$bal" --arg e "$extra" --arg sp "$(num sub "$sum" "$bal" "$extra")" '{fundingWei: $s, l1BalanceWei: $b, heldAsBondsAndCreditWei: $e, spentWei: $sp, basis: "funding - balance - bonds and credit held, at the pinned L1 block; exact when the ledger lists every transfer to this role"}'
}
PROPOSER_HELD="$(num add "$bonds_in_flight" "$credit_sum")"
# the proposer's spend needs every game read: what its bonds and credit hold is part of the balance it does not have
PROPOSER_SPEND=null; [ "$GAMES" = all ] && PROPOSER_SPEND="$(spend proposer "$PROPOSER_HELD")"
[ "$GAMES" = all ] || pending "the proposer's spend needs every game read (GAMES=all): its bonds in flight and credit are part of what it holds"
SPEND="$(jq -cn --argjson b "$(spend batcher)" --argjson p "$PROPOSER_SPEND" --argjson c "$(spend challenger)" '{batcher: $b, proposer: $p, challenger: $c}')"

# ---- the reconciliation ----------------------------------------------------------------------------------------------
l1fee_collected="$(jq -r '.[] | select(.name == "L1FeeVault") | .collectedWei // empty' <<<"$VAULTS")"
batcher_spent="$(jq -r '.batcher.spentWei // empty' <<<"$SPEND")"
coverage="pending audit"
if [ -n "$l1fee_collected" ] && [ -n "$batcher_spent" ]; then
  pct="$(num pct "$l1fee_collected" "$batcher_spent")"; [ "$pct" = -1 ] && coverage="no spend read" || coverage="$pct percent"
fi
batcher_txs="$(jq -r '.[] | select(.role == "batcher") | .l1TransactionsSent // empty' <<<"$ROLES")"
per_tx=""; [ -n "$batcher_spent" ] && [ -n "$batcher_txs" ] && [ "$batcher_txs" != 0 ] && per_tx="$(python3 -c 'import sys; print(int(sys.argv[1]) // int(sys.argv[2]))' "$batcher_spent" "$batcher_txs")"
RECON="$(jq -cn --arg c "${l1fee_collected:-}" --arg s "${batcher_spent:-}" --arg cov "$coverage" --arg n "${batcher_txs:-}" --arg per "$per_tx" '
  {l1DataFeeCollectedWei: (if $c == "" then null else $c end), batcherL1SpendWei: (if $s == "" then null else $s end),
   batcherL1Transactions: (if $n == "" then null else ($n | tonumber) end), batcherAverageWeiPerTransaction: (if $per == "" then null else $per end),
   coverage: $cov,
   meaning: "what L2 users paid for L1 data (the L1FeeVault) against what the batcher paid on L1 to publish it; the sequencer and base fee vaults are the chain`s own fee revenue, the bonds are capital, and no figure here is income until it is withdrawn and received"}')"
echo "== L1 data fee collected on L2: ${l1fee_collected:-pending} wei; batcher spent on L1: ${batcher_spent:-pending audit} wei over ${batcher_txs:-?} transactions${per_tx:+ (average $per_tx wei each)}"

STAMP="$(date -u +%Y%m%dT%H%M%SZ)"; OUT="$OUT_DIR/chain-revenue-$CHAIN_ID-$STAMP.json"
jq -n --arg stamp "$(date -u +%Y-%m-%dT%H:%M:%SZ)" --arg env "$ENVIRONMENT" --argjson cid "$CHAIN_ID" --argjson l1cid "$L1_CHAIN_ID" \
  --arg l2rpc "$L2_LABEL" --arg l1rpc "$L1_LABEL" --argjson l2n "$L2_N" --arg l2h "$L2_HASH" --arg l2t "$(iso_of "$L2_TS")" \
  --argjson l1n "$L1_N" --arg l1h "$L1_HASH" --arg l1t "$(iso_of "$L1_TS")" --arg gen "$(iso_of "$L2_GENESIS_TIME")" \
  --arg inbox "$BATCH_INBOX" --argjson vaults "$VAULTS" --argjson params "$PARAMS" --argjson roles "$ROLES" --argjson games "$GAMES_SUMMARY" \
  --argjson funding "$FUNDING_JSON" --argjson spend "$SPEND" --argjson recon "$RECON" --argjson pending "$(printf '%s\n' "${PENDING[@]:-}" | jq -R . | jq -s 'map(select(. != ""))')" '
  {schema: "finchain.chain-revenue/1", item: "ECO-2: chain revenue and cost reconciliation (docs/chain-revenue.md)", recordedAt: $stamp, environment: $env,
   chainId: $cid, l1ChainId: $l1cid, endpoints: {l2: $l2rpc, l1: $l1rpc},
   pinned: {l2: {block: $l2n, hash: $l2h, time: $l2t, tag: "finalized"}, l1: {block: $l1n, hash: $l1h, time: $l1t, tag: "finalized"}, l2GenesisTime: $gen},
   batchInbox: $inbox, feeVaults: $vaults, parameters: $params, roles: $roles, disputeGames: $games, funding: $funding, spend: $spend, reconciliation: $recon,
   pendingAudit: $pending,
   rules: ["read-only: nothing sent, no recipient, permission or parameter changed, no key file opened",
           "a balance is not income: a vault`s balance is what it holds, its totalProcessed what was paid out, and nothing is income until withdrawn and received",
           "a figure that could not be read is listed under pendingAudit and is never taken as zero",
           "bonds in flight and unclaimed credit are capital on its way back, not cost; the batcher`s ETH is spent",
           "the figures are those of the pinned blocks; a later run reads later blocks and is a new record"]}' > "$OUT"
echo "written: ${OUT#"$FINCHAIN_ROOT"/}"
[ ${#PENDING[@]} -eq 0 ] || { echo "pending audit (${#PENDING[@]}):"; printf '  - %s\n' "${PENDING[@]}"; }
[ "$FAILED" = 0 ] || exit 3
