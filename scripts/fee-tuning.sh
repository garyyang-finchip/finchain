#!/usr/bin/env bash
# Write the profile's fee tuning into the optional env files of a host's services.
#
# Usage: PROFILE=<name> scripts/fee-tuning.sh <a|b>
#   a: node-a/secrets<suffix>/op-batcher-extra.env and op-proposer-extra.env
#   b: node-b/secrets<suffix>/op-challenger-extra.env
#
# The OP Stack services send L1 transactions through one transaction manager, whose least priority
# fee is 1 gwei unless told otherwise. On an L1 whose base fee is a fraction of a gwei that floor is
# most of what a transaction costs: Finchain mainnet's batcher paid 1 gwei on top of a base fee of
# 0.27 to 0.42 gwei in November 2026 (docs/mainnet.md section 5). A profile names its own floor in
# <SERVICE>_MIN_TIP_CAP_GWEI; this script writes it as OP_<SERVICE>_TXMGR_MIN_TIP_CAP into the
# service's -extra.env file, which compose reads when the container is next created. The service
# still pays what the L1 endpoint suggests when that is more.
#
# Nothing is restarted here. A value takes effect when the one service is recreated:
#   make batcher-a, make proposer-a, make restart-b SVC=op-challenger   (with CHAIN and PROFILE)
# A profile that sets none of the variables changes nothing, and other lines of the files are kept.

# shellcheck source=scripts/common.sh
. "$(dirname "${BASH_SOURCE[0]}")/common.sh"
require_cmd awk
host="${1:?a|b}"
[ -n "${PROFILE:-}" ] || die "PROFILE is not set: PROFILE=<name> scripts/fee-tuning.sh <a|b>"
load_standard_env

case "$host" in
  a) pairs="op-batcher:OP_BATCHER_TXMGR_MIN_TIP_CAP:${BATCHER_MIN_TIP_CAP_GWEI:-} op-proposer:OP_PROPOSER_TXMGR_MIN_TIP_CAP:${PROPOSER_MIN_TIP_CAP_GWEI:-}" ;;
  b) pairs="op-challenger:OP_CHALLENGER_TXMGR_MIN_TIP_CAP:${CHALLENGER_MIN_TIP_CAP_GWEI:-}" ;;
  *) die "host must be a or b: $host" ;;
esac

dir="$(secrets_dir "$host")"
[ -d "$dir" ] || die "$dir does not exist: the secrets of host $host for CHAIN=$CHAIN are not on this machine"

# set_line <file> <KEY> <value>: one KEY=value line in the file, every other line kept as it is
set_line() {
  local file="$1" key="$2" value="$3" tmp
  tmp="$(mktemp "${file}.XXXXXX")"
  if [ -f "$file" ]; then awk -v k="$key" 'index($0, k "=") != 1' "$file" > "$tmp"; fi
  printf '%s=%s\n' "$key" "$value" >> "$tmp"
  chmod 600 "$tmp"
  mv "$tmp" "$file"
}

changed=0
for pair in $pairs; do
  svc="${pair%%:*}"; rest="${pair#*:}"; key="${rest%%:*}"; value="${rest#*:}"
  file="$dir/${svc}-extra.env"
  if [ -z "$value" ]; then
    echo "$svc: profile $PROFILE sets no priority-fee floor; $file is left as it is"
    continue
  fi
  # a positive decimal of at most 1: the transaction manager refuses a floor above its least base fee of 1 gwei
  case "$value" in
    ''|*[!0-9.]*|*.*.*) die "$svc: the floor must be a decimal number of gwei: $value" ;;
  esac
  awk -v v="$value" 'BEGIN { exit !(v > 0 && v <= 1) }' || die "$svc: the floor must be above 0 and at most 1 gwei: $value"
  before="$( { [ -f "$file" ] && awk -F= -v k="$key" '$1 == k { print $2 }' "$file" | tail -n 1; } || true)"
  if [ "$before" = "$value" ]; then
    echo "$svc: $key=$value already in $file"
    continue
  fi
  set_line "$file" "$key" "$value"
  echo "$svc: $key=${before:-<unset, upstream default 1>} -> $value in $file"
  changed=$((changed + 1))
done

if [ "$changed" -gt 0 ]; then
  echo "Written; nothing was restarted. The value is read when the service's container is created:"
  if [ "$host" = a ]; then
    echo "  make batcher-a CHAIN=$CHAIN PROFILE=$PROFILE     make proposer-a CHAIN=$CHAIN PROFILE=$PROFILE"
  else
    echo "  make restart-b CHAIN=$CHAIN PROFILE=$PROFILE SVC=op-challenger"
  fi
fi
