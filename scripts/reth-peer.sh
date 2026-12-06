#!/usr/bin/env bash
# Execution-client peering between host A and host B of one chain (docs/networking.md, "Execution-client
# peering").
#
# Usage: scripts/reth-peer.sh enode-b           on host B: this chain's op-reth as an enode at
#                                               B_RETH_P2P_BIND_IP:B_RETH_P2P_PORT (node-b/.env<suffix>)
#        scripts/reth-peer.sh peer-a [enode]    on host A: add the enode as a trusted peer of A's op-reth and wait
#                                               for the connection; without an enode, the ones recorded before
#
# Both execution clients run with --disable-discovery. op-node fills a hole in its chain of unsafe blocks by
# handing the block after the hole to the execution client, which fetches the missing blocks from its devp2p
# peers; without a peer the hole stays until the next batch brings the blocks from L1. Host B publishes
# op-reth's devp2p port on its private address (node-b/docker-compose.reth-p2p.yml, `make reth-p2p-b`); host A
# dials it through the admin API of its own op-reth, which listens on A's private port only. Nothing on host A
# is restarted: the sequencer and its execution client keep running.
#
# The peer is added to the running op-reth. op-reth writes its connected peers to known-peers.json in its data
# directory when it stops and dials them when it starts again; the enode is also kept in
# node-a/secrets<suffix>/reth-peers.txt, so that `make reth-peer-a CHAIN=<name>` without ENODE adds it again,
# and `make status-a` warns when the file names a peer and op-reth has none.
#
# enode-b reads op-reth's node key from its data directory (discovery-secret, written by op-reth at its first
# start) to derive the public key. The key goes from `docker cp` to openssl through a pipe and a shell
# variable; neither it nor anything derived from it but the public key is printed or written.

# shellcheck source=scripts/common.sh
. "$(dirname "${BASH_SOURCE[0]}")/common.sh"
require_cmd docker jq curl
mode="${1:?enode-b|peer-a}"
load_standard_env

# compose_cid <a|b> <service> -> the id of the running container of this chain's stack, or nothing
compose_cid() {
  docker ps -q --filter "label=com.docker.compose.project=$STACK-$1" --filter "label=com.docker.compose.service=$2" | head -n 1
}

case "$mode" in
  enode-b)
    require_cmd openssl od tar sed
    load_env "$(host_env b)"
    ip="${B_RETH_P2P_BIND_IP:-}"; port="${B_RETH_P2P_PORT:-30303}"
    [ -n "$ip" ] || die "B_RETH_P2P_BIND_IP is not set in node-b/.env$ENV_SUFFIX: set host B's private (tailnet) address and B_RETH_P2P_PORT, then make reth-p2p-b CHAIN=$CHAIN PROFILE=<name>"
    cid="$(compose_cid b op-reth)"
    [ -n "$cid" ] || die "op-reth of $STACK-b is not running on this host"
    docker port "$cid" 30303/tcp 2>/dev/null | grep -qx "$ip:$port" \
      || die "op-reth of $STACK-b does not publish its devp2p port on $ip:$port yet: make reth-p2p-b CHAIN=$CHAIN PROFILE=<name>"
    key=""
    for f in /data/discovery-secret "/data/${CHAIN_ID:-0}/discovery-secret"; do
      key="$(docker cp "$cid:$f" - 2>/dev/null | tar -xO 2>/dev/null | tr -d '[:space:]' || true)"
      [ -n "$key" ] && break
    done
    key="${key#0x}"
    printf '%s' "$key" | grep -qE '^[0-9a-fA-F]{64}$' || { key=""; die "op-reth's node key was not found in its data directory (discovery-secret)"; }
    # SEC1 DER of the key on secp256k1, then the uncompressed public key: 04 | X | Y
    der="$(printf '302e0201010420%sa00706052b8104000a' "$key" | sed 's/../\\x&/g')"
    key=""
    pub="$(printf '%b' "$der" | openssl ec -inform DER -pubout -outform DER 2>/dev/null | tail -c 65 | od -An -v -tx1 | tr -d ' \n')"
    der=""
    [ "${#pub}" -eq 130 ] && [ "${pub:0:2}" = 04 ] || die "openssl could not derive the public key from op-reth's node key"
    echo "enode://${pub:2}@${ip}:${port}"
    echo "On host A: make reth-peer-a CHAIN=$CHAIN ENODE=enode://${pub:2}@${ip}:${port}" >&2
    ;;

  peer-a)
    load_env "$(host_env a)"
    url="http://${A_PUBLISH_IP:-${A_BIND_IP:?A_BIND_IP not set in node-a/.env$ENV_SUFFIX}}:${A_RPC_PORT:-8545}"
    dir="$(secrets_dir a)"
    [ -d "$dir" ] || die "$dir does not exist: the secrets of host A for CHAIN=$CHAIN are not on this machine"
    file="$dir/reth-peers.txt"
    if [ -n "${2:-}" ]; then
      enodes="$2"
    else
      [ -f "$file" ] || die "no enode given and none recorded in $file: on host B run make reth-enode-b CHAIN=$CHAIN, then make reth-peer-a CHAIN=$CHAIN ENODE=<the line it printed>"
      enodes="$(grep -E '^enode://' "$file" || true)"
      [ -n "$enodes" ] || die "$file names no enode"
    fi
    for e in $enodes; do
      printf '%s' "$e" | grep -qE '^enode://[0-9a-f]{128}@[0-9.]+:[0-9]+$' \
        || die "not an enode with an IPv4 address and a port: $e"
      r="$(rpc "$url" admin_addTrustedPeer "[\"$e\"]" 2>/dev/null || true)"
      [ "$(printf '%s' "$r" | jq -r '.result // empty' 2>/dev/null)" = true ] \
        || die "A's op-reth at $(rpc_label "$url") refused admin_addTrustedPeer: $(printf '%s' "$r" | jq -r '.error.message // "no answer"' 2>/dev/null)"
      if ! { [ -f "$file" ] && grep -qxF "$e" "$file"; }; then
        printf '%s\n' "$e" >> "$file"; chmod 600 "$file"
      fi
      pub="${e#enode://}"; pub="${pub%%@*}"
      log "added as a trusted peer of A's op-reth: ${e%%@*}@...${e##*@}; waiting up to 60 s for the connection"
      connected=""
      for _ in $(seq 1 12); do
        peers="$(rpc "$url" admin_peers 2>/dev/null || true)"
        connected="$(printf '%s' "$peers" | jq -r --arg p "$pub" '[.result[]? | select((.enode // "") | contains($p))] | length' 2>/dev/null || echo 0)"
        [ "${connected:-0}" -gt 0 ] && break
        sleep 5
      done
      if [ "${connected:-0}" -gt 0 ]; then
        echo "connected: A's op-reth has host B's op-reth as a peer ($(( $(rpc "$url" net_peerCount | jq -r '.result // "0x0"') )) peer(s) in all)"
      else
        hp="${e##*@}"
        echo "NOT CONNECTED after 60 s. The peer stays in A's op-reth's trusted set and is dialled again. Check from host A"
        echo "that host B answers there (nc -vz ${hp%:*} ${hp##*:}: the address, the port, host B's firewall), and on host B"
        echo "that make reth-enode-b CHAIN=$CHAIN prints this same line."
        exit 2
      fi
    done
    ;;

  *) die "usage: reth-peer.sh enode-b | peer-a [enode]" ;;
esac
