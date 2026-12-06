#!/usr/bin/env bash
# Publish host A's RPC and op-node RPC ports on the tailnet with `tailscale serve`, for a Docker runtime that
# cannot bind a container port to the host's tailnet address (Colima on macOS; docs/networking.md).
#
# Usage: scripts/serve-a.sh <on|off|status>
#
# With A_PUBLISH_IP set in node-a/.env<suffix>, host A's private ports bind that address, 127.0.0.1 on such a
# runtime. Host B forwards transactions to A's RPC port, and other private hosts read A's op-node RPC port, at
# A_BIND_IP, the tailnet address: `on` has tailscale serve listen there on both ports and pass each connection
# to A_PUBLISH_IP. Only these two ports are published; the WebSocket, metrics, batcher and proposer ports stay on
# A_PUBLISH_IP. The p2p port is published on every interface by Docker itself and needs nothing here.
#
# The serve configuration is kept by tailscale across restarts (--bg). `off` removes the two ports and nothing
# else; `status` prints tailscale's serve status. TS names the tailscale command when it is not on PATH; on macOS
# the app's own command is found without it.

# shellcheck source=scripts/common.sh
. "$(dirname "${BASH_SOURCE[0]}")/common.sh"
require_cmd curl

mode="${1:?on|off|status}"
case "$mode" in on|off|status) ;; *) die "usage: serve-a.sh <on|off|status>" ;; esac

TS="${TS:-tailscale}"
if ! command -v "$TS" >/dev/null 2>&1; then
  app=/Applications/Tailscale.app/Contents/MacOS/Tailscale
  [ -x "$app" ] || die "no tailscale command: install Tailscale or give TS=<path to its command>"
  TS="$app"
fi

load_env "$(host_env a)"
tail_ip="${A_BIND_IP:?A_BIND_IP not set in node-a/.env$ENV_SUFFIX}"
pub="${A_PUBLISH_IP:-}"
ports=("${A_RPC_PORT:-8545}" "${A_NODE_RPC_PORT:-8547}")

if [ "$mode" = status ]; then "$TS" serve status; exit 0; fi

[ -n "$pub" ] || die "A_PUBLISH_IP is not set in node-a/.env$ENV_SUFFIX: the ports bind A_BIND_IP ($tail_ip) directly and need no tailscale serve"
[ "$pub" != "$tail_ip" ] || die "A_PUBLISH_IP equals A_BIND_IP ($tail_ip): nothing to publish"
own="$("$TS" ip -4 2>/dev/null | head -1)"
[ "$own" = "$tail_ip" ] || die "this machine's tailnet address is '${own:-none}', A_BIND_IP is $tail_ip: tailscale serve listens on this machine's address only"

if [ "$mode" = off ]; then
  for p in "${ports[@]}"; do
    "$TS" serve --tcp="$p" off && log "port $p: no longer published on $tail_ip"
  done
  exit 0
fi

for p in "${ports[@]}"; do
  curl -s -m 5 -o /dev/null "http://$pub:$p" || die "nothing answers at $pub:$p: start the stack first (make up-a CHAIN=$CHAIN ...)"
done
for p in "${ports[@]}"; do
  "$TS" serve --bg --tcp="$p" "tcp://$pub:$p" >/dev/null
  log "port $p: published on $tail_ip, passed to $pub:$p"
done
"$TS" serve status
log "check from host B: curl -s -X POST -H 'content-type: application/json' --data '{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"eth_chainId\",\"params\":[]}' http://$tail_ip:${ports[0]}"
