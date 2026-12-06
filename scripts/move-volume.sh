#!/usr/bin/env bash
# Copy one Docker volume from one Docker context to another, for moving host A's stack to another Docker runtime
# on the same machine (docs/networking.md).
#
# Usage: scripts/move-volume.sh <from-context> <to-context> <volume>
#
# The volume keeps its name and its compose labels, so that `make up-a` in the target context takes it as its
# own. The copy is refused while a running container of the source context uses the volume, and when the volume
# exists in the target context with anything in it. The source is mounted read-only and is left as it was. After
# the copy both sides are counted - files, directories, links and the bytes of the files - and the counts must be
# the same. MOVE_IMAGE names the small image that reads and writes the volumes (default alpine:3.20); it is
# pulled in both contexts.

# shellcheck source=scripts/common.sh
. "$(dirname "${BASH_SOURCE[0]}")/common.sh"
require_cmd docker

from="${1:?usage: move-volume.sh <from-context> <to-context> <volume>}"
to="${2:?usage: move-volume.sh <from-context> <to-context> <volume>}"
vol="${3:?usage: move-volume.sh <from-context> <to-context> <volume>}"
img="${MOVE_IMAGE:-alpine:3.20}"
[ "$from" != "$to" ] || die "the two contexts are the same"

src() { docker --context "$from" "$@"; }
dst() { docker --context "$to" "$@"; }

src volume inspect "$vol" >/dev/null 2>&1 || die "no volume $vol in context $from"
using="$(src ps -q --filter "volume=$vol")"
[ -z "$using" ] || die "a running container of $from uses $vol ($using): stop it first"

label() { src volume inspect -f "{{if .Labels}}{{index .Labels \"$1\"}}{{end}}" "$vol"; }
project="$(label com.docker.compose.project)"; name="$(label com.docker.compose.volume)"; version="$(label com.docker.compose.version)"

if dst volume inspect "$vol" >/dev/null 2>&1; then
  first="$(dst run --rm -v "$vol":/to "$img" sh -c 'ls -A /to | head -1')"
  [ -z "$first" ] || die "$vol exists in $to and is not empty: nothing was copied"
  log "$vol exists in $to and is empty"
else
  args=()
  [ -n "$project" ] && args+=(--label "com.docker.compose.project=$project")
  [ -n "$name" ] && args+=(--label "com.docker.compose.volume=$name")
  [ -n "$version" ] && args+=(--label "com.docker.compose.version=$version")
  dst volume create "${args[@]}" "$vol" >/dev/null
  log "created $vol in $to${project:+ (compose project $project, volume $name)}"
fi

# The counting runs inside the image, in sh -c; it must not expand here.
# shellcheck disable=SC2016
count='cd "$1" && printf "%s files, %s directories, %s links, %s bytes\n" "$(find . -type f | wc -l)" "$(find . -type d | wc -l)" "$(find . -type l | wc -l)" "$(find . -type f -exec stat -c %s {} + | awk "{s+=\$1} END {print s+0}")"'

log "copying $vol from $from to $to"
start=$(date +%s)
src run --rm -v "$vol":/from:ro "$img" tar -C /from -cf - . | dst run --rm -i -v "$vol":/to "$img" tar -C /to -xf -
log "copied in $(( $(date +%s) - start )) s"

a="$(src run --rm -v "$vol":/from:ro "$img" sh -c "$count" sh /from)"
b="$(dst run --rm -v "$vol":/to:ro "$img" sh -c "$count" sh /to)"
echo "  $from: $a"
echo "  $to:   $b"
[ "$a" = "$b" ] || die "$vol: the counts differ; do not start the stack on $to"
log "$vol: the same on both sides"
