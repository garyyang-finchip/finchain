#!/bin/bash
# Finchain verifier node in one command, on a Mac (Apple silicon or Intel), on Linux (x86_64 or arm64)
# or on Windows through WSL 2 (node/README.md).
#
#   curl -fsSL https://raw.githubusercontent.com/garyyang-finchip/finchain/main/node/join.sh -o join.sh
#   bash join.sh docker               once: Docker from open-source parts (Mac: Homebrew and Colima;
#                                     Linux and WSL 2: Docker Engine and its compose plugin)
#   bash join.sh mainnet              install or upgrade, then start (sepolia for Finchain Sepolia)
#   bash join.sh mainnet status       where the node stands; says QUALIFIED once it matches the chain
#   bash join.sh mainnet rpc          test the node's Ethereum endpoint: chain, history, receipts
#   bash join.sh mainnet rpc set      give the node another endpoint (tested first; asked for, hidden)
#   bash join.sh mainnet rpc limits <requests/s> <concurrent> <batch>   pace the node's L1 requests
#   bash join.sh mainnet logs | stop
#   bash join.sh machine              what this machine is and whether it is enough
#
# The node derives the chain from Ethereum on its own and follows the sequencer's blocks by gossip. It holds
# no role and no key of the chain; it produces no blocks. Everything lives in ~/finchain-node/<chain>/: the
# settings (node.env, edit and run again), the node's own identity (secrets/, made here, never sent) and the
# chain files. PEER_HOSTS="<ip> <ip>" names operator hosts on the same private network whose op-node is asked
# for its peer id (node/README.md). Running the same command again upgrades: it fetches the repository's
# current state and recreates only what changed; the data is kept.
set -eu
CHAIN="${1:-}"; ACTION="${2:-up}"; SUB="${3:-}"
say() { printf '%s\n' "$*"; }
die() { printf 'STOP: %s\n' "$*" >&2; exit 1; }

# ---- the machine ---------------------------------------------------------------------------------------
OS="$(uname -s)"; ARCH="$(uname -m)"
is_wsl() { [ "$OS" = Linux ] && grep -qi microsoft /proc/version 2>/dev/null; }
os_field() { sed -n "s/^$1=//p" /etc/os-release 2>/dev/null | tr -d '"' | head -n 1; }   # PRETTY_NAME, ID
cores() { if [ "$OS" = Darwin ]; then sysctl -n hw.ncpu; else nproc; fi; }
mem_gb() { if [ "$OS" = Darwin ]; then echo $(( $(sysctl -n hw.memsize) / 1073741824 )); else awk '/MemTotal/ {printf "%d", $2/1048576}' /proc/meminfo; fi; }
disk_gb() { df -Pk "$HOME" | awk 'NR==2 {printf "%d", $4/1048576}'; }
macos_major() { sw_vers -productVersion 2>/dev/null | cut -d. -f1; }
machine() {
  case "$OS" in
    Darwin) kind="macOS $(sw_vers -productVersion 2>/dev/null), $( [ "$ARCH" = arm64 ] && echo 'Apple silicon' || echo Intel )" ;;
    Linux) kind="$(os_field PRETTY_NAME)"; kind="${kind:-Linux}$(is_wsl && echo ', under WSL 2' || true)" ;;
    *) kind="$OS" ;;
  esac
  say "machine: $kind, $ARCH, $(cores) cores, $(mem_gb) GB memory, $(disk_gb) GB free disk"
  case "$ARCH" in arm64|aarch64|x86_64|amd64) ;; *) say "WARNING: the node's images are built for x86_64 and arm64 only, not $ARCH" ;; esac
  [ "$(mem_gb)" -ge 8 ] || say "WARNING: less than 8 GB of memory: one chain may run, slowly; 16 GB is the size to plan for"
  [ "$(disk_gb)" -ge 200 ] || say "WARNING: less than 200 GB free: one chain needs about 200 GB as it grows"
}

# ---- Docker, once ----------------------------------------------------------------------------------------
# All open source and free for any use, commercial use included: on a Mac Homebrew, Colima (a small Linux VM
# with the Docker Engine), the Docker command line and Compose; on Linux the Docker Engine with its compose
# plugin. No desktop app and nothing with a trial or a paid tier.
docker_mac() {
  shellenv() { for b in /opt/homebrew/bin/brew /usr/local/bin/brew; do if [ -x "$b" ]; then eval "$("$b" shellenv)"; return 0; fi; done; return 1; }
  command -v brew >/dev/null 2>&1 || shellenv || true
  command -v brew >/dev/null 2>&1 || { /bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"; shellenv; }
  # the login shell's profile: zsh since macOS 10.15, bash on Macs set up before it
  case "${SHELL:-}" in *bash) profile=~/.bash_profile ;; *) profile=~/.zprofile ;; esac
  grep -q 'brew shellenv' "$profile" 2>/dev/null || echo "eval \"\$($(brew --prefix)/bin/brew shellenv)\"" >> "$profile"
  # Apple's virtualization (vz) needs macOS 13 or later, on Apple silicon and Intel alike; before 13, QEMU.
  vm="${COLIMA_VM_TYPE:-}"; [ -n "$vm" ] || { [ "$(macos_major)" -ge 13 ] && vm=vz || vm=qemu; }
  pkgs="colima docker docker-compose"; [ "$vm" = qemu ] && pkgs="$pkgs qemu"
  # shellcheck disable=SC2086
  brew install $pkgs
  mkdir -p ~/.docker
  if [ ! -f ~/.docker/config.json ]; then
    printf '{"cliPluginsExtraDirs": ["%s/lib/docker/cli-plugins"]}\n' "$(brew --prefix)" > ~/.docker/config.json
  elif ! grep -q cliPluginsExtraDirs ~/.docker/config.json; then
    echo "$HOME/.docker/config.json was left by another Docker program. Uninstall that program, move the folder aside"
    echo "(mv ~/.docker ~/.docker.old), then run this again."; exit 1
  fi
  # the VM: up to 4 cores and 8 GB, never more than half of this Mac's memory; 200 GB of disk, used as it fills
  c=$(cores); [ "$c" -gt 4 ] && c=4; m=$(( $(mem_gb) / 2 )); [ "$m" -gt 8 ] && m=8; [ "$m" -lt 4 ] && m=4
  if colima status >/dev/null 2>&1; then :
  elif colima list 2>/dev/null | grep -q '^default'; then
    colima start   # a VM made before, with its data: started as it is, never remade
  else
    say "making the Colima VM: $vm, $c cores, $m GB memory, 200 GB disk"
    colima start --cpu "$c" --memory "$m" --disk 200 --vm-type "$vm" || {
      [ "$vm" = vz ] || exit 1
      # the VM just made, empty, did not start under vz: made again under QEMU
      say "Colima did not start with vz; trying QEMU"; brew install qemu; colima delete -f >/dev/null 2>&1 || true
      colima start --cpu "$c" --memory "$m" --disk 200 --vm-type qemu
    }
  fi
  brew services start colima
  # The Docker command reaches Colima through the context "colima". Colima makes it when it starts; when the
  # service starts Colima the context can be missing for a while, so it is made here if needed and selected.
  sock="$HOME/.colima/default/docker.sock"
  for _ in $(seq 1 24); do [ -S "$sock" ] && break; sleep 5; done
  docker context inspect colima >/dev/null 2>&1 || docker context create colima --docker "host=unix://$sock" >/dev/null
  docker context use colima >/dev/null
  sudo pmset -a sleep 0 disablesleep 1
}
docker_linux() {
  if is_wsl && [ "$(ps -p 1 -o comm= 2>/dev/null)" != systemd ]; then
    say "WSL 2 without systemd: Docker would not start by itself. In this Linux, once:"
    say "  printf '[boot]\nsystemd=true\n' | sudo tee /etc/wsl.conf"
    say "then in Windows PowerShell: wsl --shutdown; open the Linux terminal again and run this again."; exit 1
  fi
  if ! command -v docker >/dev/null 2>&1; then
    distro="$(os_field ID)"
    case "$distro" in
      amzn) sudo dnf install -y docker ;;
      ubuntu|debian|raspbian|fedora|centos|rhel|rocky|almalinux) curl -fsSL https://get.docker.com | sudo sh ;;
      *) die "this Linux ($distro) is not one the script installs Docker on: install the Docker Engine with its compose plugin, then: bash join.sh mainnet" ;;
    esac
  fi
  if ! docker compose version >/dev/null 2>&1 && ! sudo docker compose version >/dev/null 2>&1; then
    # the compose plugin from its release, checked against the checksum published beside it
    a="$ARCH"; [ "$a" = arm64 ] && a=aarch64; [ "$a" = amd64 ] && a=x86_64
    u="https://github.com/docker/compose/releases/latest/download/docker-compose-linux-$a"
    t="$(mktemp -d)"
    if ! curl -fsSL "$u" -o "$t/docker-compose" || ! curl -fsSL "$u.sha256" -o "$t/sum"; then die "could not download the compose plugin"; fi
    [ "$(sha256sum "$t/docker-compose" | cut -d' ' -f1)" = "$(cut -d' ' -f1 < "$t/sum")" ] || die "the compose plugin does not match its checksum"
    sudo install -D -m 0755 "$t/docker-compose" /usr/local/lib/docker/cli-plugins/docker-compose; rm -rf "$t"
  fi
  sudo systemctl enable --now docker
  id -nG | grep -qw docker || { sudo usermod -aG docker "$USER"; say "added $USER to the docker group: log out and in again (WSL: close the terminal), then: bash join.sh mainnet"; exit 0; }
}
if [ "$CHAIN" = machine ]; then machine; exit 0; fi
if [ "$CHAIN" = docker ]; then
  machine
  case "$OS" in Darwin) docker_mac ;; Linux) docker_linux ;; *) die "macOS, Linux or Windows with WSL 2 (node/README.md)" ;; esac
  docker info >/dev/null 2>&1 || { echo "Docker does not answer yet: wait a minute, then run this again."; exit 1; }
  docker compose version && echo "Docker is ready. Next: bash join.sh mainnet"
  exit 0
fi

# ---- the chain -------------------------------------------------------------------------------------------
REPO_URL="${FINCHAIN_REPO:-https://github.com/garyyang-finchip/finchain}"   # FINCHAIN_REPO, FINCHAIN_PUBLIC_RPC: overrides
# Default Ethereum endpoints: public ones, paced (node/README.md, "Ethereum endpoints"); the check below decides.
case "$CHAIN" in
  mainnet) ID=8454;  L1_ID=1;        SRC=chain/mainnet/out; PUBLIC=https://rpc.mainnet.finchain.one
           RPC_PORT=18545; WS_PORT=18546; OPNODE_PORT=18547; P2P_PORT=9223
           L1=https://ethereum.public.blockpi.network/v1/rpc/public; BEACON=https://ethereum-beacon-api.publicnode.com
           PACE="3 2 5" ;;
  sepolia) ID=85422; L1_ID=11155111; SRC=chain/out; PUBLIC=https://rpc.finchain.one
           RPC_PORT=8545; WS_PORT=8546; OPNODE_PORT=8547; P2P_PORT=9222
           L1=https://ethereum-sepolia.public.blockpi.network/v1/rpc/public; BEACON=https://ethereum-sepolia-beacon-api.publicnode.com
           PACE="2 1 3" ;;
  *) echo "usage: bash join.sh docker | machine | bash join.sh <mainnet|sepolia> [up|status|rpc [set|limits]|logs|stop]"; exit 1 ;;
esac
PUBLIC="${FINCHAIN_PUBLIC_RPC:-$PUBLIC}"
BASE="${FINCHAIN_NODE_HOME:-$HOME/finchain-node}"; W="$BASE/$CHAIN"; PROJECT="finchain-node-$CHAIN"
rpc() { curl -s -m "${RPC_TIMEOUT:-8}" -H 'content-type: application/json' --data "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"$2\",\"params\":${3:-[]}}" "$1" 2>/dev/null || true; }
str() { sed -n "s/.*\"$1\": *\"\([^\"]*\)\".*/\1/p" | head -n 1; }          # "key":"value"
num() { sed -n "s/.*\"$1\": *\([0-9][0-9]*\).*/\1/p" | head -n 1; }           # "key":123
head_of() { sed -n "s/.*\"$1\": *{ *\"hash\": *\"[^\"]*\", *\"number\": *\([0-9]*\).*/\1/p"; }   # a head of optimism_syncStatus
block() { rpc "$1" eth_getBlockByNumber "[\"$2\",false]"; }
compose() { docker compose -p "$PROJECT" -f "$BASE/repo/node/docker-compose.yml" --env-file "$BASE/repo/versions.lock" \
            --env-file "$W/node.env" --env-file "$W/run.env" "$@"; }
env_get() { sed -n "s/^$1=//p" "$W/node.env" 2>/dev/null | tail -n 1; }
host_of() { printf '%s' "$1" | sed -E 's#^([a-z]+://[^/?]*).*#\1#'; }        # scheme and host only: keys stay unprinted

# The Ethereum endpoint test (node/README.md): the chain id; then, for blocks where this chain's derivation
# starts and for recent ones, every transaction's receipt, by eth_getBlockReceipts, the method op-node uses.
# A public endpoint that answers the latest block but has no receipts for old ones passes the first test and
# fails this one, and a node on it stalls at the first block it cannot read.
l1_check() {
  url="$1"; RPC_TIMEOUT=30; fails=0; txs_seen=0
  got="$(rpc "$url" eth_chainId | str result)"
  [ -n "$got" ] || { say "Ethereum endpoint $(host_of "$url"): no answer to eth_chainId"; return 1; }
  [ $(( got )) -eq "$L1_ID" ] || { say "Ethereum endpoint $(host_of "$url"): chain $(( got )), not $L1_ID"; return 1; }
  g="$(sed -n '/"l1"/,/}/s/.*"number": *\([0-9]*\).*/\1/p' "$W/chain/rollup.json" | head -n 1)"
  latest=$(( $(rpc "$url" eth_blockNumber | str result) ))
  [ "$latest" -gt 200 ] || { say "Ethereum endpoint $(host_of "$url"): no latest block"; return 1; }
  for n in $(( g + 1 )) $(( g + 2 )) $(( g + 3 )) $(( latest - 100 )) $(( latest - 99 )); do
    hx="$(printf '0x%x' "$n")"
    b="$(block "$url" "$hx")"; r="$(rpc "$url" eth_getBlockReceipts "[\"$hx\"]")"
    want="$(printf '%s' "$b" | sed -n 's/.*"transactions": *\[\([^]]*\)\].*/\1/p' | grep -o '0x[0-9a-fA-F]\{64\}' | tr 'A-F' 'a-f' | sort -u)"
    have="$(printf '%s' "$r" | grep -o '"transactionHash": *"0x[0-9a-fA-F]\{64\}"' | grep -o '0x[0-9a-fA-F]\{64\}' | tr 'A-F' 'a-f' | sort -u)"
    w=$(printf '%s' "$want" | grep -c . || true); h=$(printf '%s' "$have" | grep -c . || true)
    if [ -z "$b" ] || ! printf '%s' "$b" | grep -q '"hash" *:'; then say "  block #$n: no block"; fails=$(( fails + 1 ))
    elif printf '%s' "$r" | grep -q '"error" *:'; then say "  block #$n: receipts refused: $(printf '%s' "$r" | str message)"; fails=$(( fails + 1 ))
    elif [ "$want" != "$have" ]; then say "  block #$n: $h of $w receipts"; fails=$(( fails + 1 ))
    else say "  block #$n: $h of $w receipts"; txs_seen=$(( txs_seen + w )); fi
    sleep 1
  done
  if [ "$fails" -eq 0 ] && [ "$txs_seen" -gt 0 ]; then
    say "Ethereum endpoint $(host_of "$url"): chain $L1_ID, receipts complete from this chain's start (#$(( g + 1 ))) to the latest: PASS"; return 0
  fi
  say "Ethereum endpoint $(host_of "$url"): FAIL - this node cannot derive the chain from it (node/README.md, \"Ethereum endpoints\")"; return 1
}

status() {
  L2="http://127.0.0.1:$RPC_PORT"; ON="http://127.0.0.1:$OPNODE_PORT"
  compose ps --format 'table {{.Service}}\t{{.State}}\t{{.Status}}' 2>/dev/null || true
  s="$(rpc "$ON" optimism_syncStatus)"; [ -n "$s" ] || { say "op-node does not answer yet: wait a minute, or: bash join.sh $CHAIN logs"; return 1; }
  u="$(printf '%s' "$s" | head_of unsafe_l2)"; sf="$(printf '%s' "$s" | head_of safe_l2)"; f="$(printf '%s' "$s" | head_of finalized_l2)"
  o="$(printf '%s' "$s" | head_of current_l1)"
  pl=$(( $(block "$PUBLIC" latest | str number) )); ps=$(( $(block "$PUBLIC" safe | str number) ))
  peers="$(rpc "$ON" opp2p_peers '[true]' | num totalConnected)"
  say "this node: unsafe #$u  safe #$sf  finalized #$f   Ethereum origin #${o:-?}   gossip peers ${peers:-0}"
  say "the chain ($PUBLIC): latest #$pl  safe #$ps"
  # what the node's Ethereum endpoint did in the last 15 minutes
  lg="$(compose logs --since 15m op-node 2>/dev/null || true)"
  limited=$(printf '%s' "$lg" | grep -ciE '429|rate limit|too many requests' || true)
  missing=$(printf '%s' "$lg" | grep -iE '"lvl":"(warn|error|crit)"|level=(warn|error|crit)' | grep -ciE 'receipt|not found|header' || true)
  [ "${limited:-0}" -eq 0 ] || say "the Ethereum endpoint refused $limited requests as too many (429) in 15 minutes: slow down with 'bash join.sh $CHAIN rpc limits 2 1 3', or another endpoint: 'bash join.sh $CHAIN rpc set'"
  [ "${missing:-0}" -eq 0 ] || say "$missing warnings about missing Ethereum data in 15 minutes: test the endpoint with 'bash join.sh $CHAIN rpc'"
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

# node.env: settings replaced in place (KEY=value ...), once each; the file before the change is kept beside it
env_set() {
  cp -p "$W/node.env" "$W/node.env.$(date +%Y%m%d-%H%M%S).backup"; chmod 600 "$W"/node.env.*.backup
  t="$(mktemp "$W/.node.env.XXXXXX")"; cp "$W/node.env" "$t"
  for kv in "$@"; do
    k="${kv%%=*}"; { grep -v "^$k=" "$t" || true; printf '%s\n' "$kv"; } > "$t.new"; mv "$t.new" "$t"
  done
  chmod 600 "$t"; mv "$t" "$W/node.env"
}
recreate_op_node() {
  if compose ps --status running --services 2>/dev/null | grep -qx op-node; then
    compose up -d --no-deps op-node; say "op-node recreated with the new setting; op-reth and the data untouched"
  else say "the node is not running: 'bash join.sh $CHAIN' starts it with the new setting"; fi
}
rpc_action() {
  [ -f "$W/node.env" ] || die "no node here yet: bash join.sh $CHAIN"
  L1_RATE="$(env_get L1_RPC_RATE_LIMIT)"; L1_CONC="$(env_get L1_MAX_CONCURRENCY)"; L1_BATCH="$(env_get L1_RPC_MAX_BATCH_SIZE)"
  case "$SUB" in
    "")
      l1_check "$(env_get L1_RPC_URL)" || true
      if [ -n "$L1_RATE$L1_CONC$L1_BATCH" ]; then say "pace (node.env): ${L1_RATE:-0} requests/s, ${L1_CONC:-10} concurrent, batches of ${L1_BATCH:-20}"
      else say "pace: not set, op-node's defaults (no rate limit, 10 concurrent, batches of 20)"; fi ;;
    set)
      url="${NEW_L1_RPC_URL:-}"
      if [ -z "$url" ]; then printf 'Ethereum %s RPC URL (input hidden): ' "$CHAIN"; read -rs url; echo; fi
      printf '%s' "$url" | grep -Eq '^https?://[^[:space:]"$\\]+$' || die "not an http(s) URL without spaces, quotes, \$ or \\"
      l1_check "$url" || die "the endpoint failed the test; node.env is unchanged"
      env_set "L1_RPC_URL=$url"; say "node.env: L1_RPC_URL set to $(host_of "$url")/... (the old file kept as node.env.<time>.backup)"
      recreate_op_node ;;
    limits)
      rate="${4:-}"; conc="${5:-}"; batch="${6:-}"
      for v in "$rate" "$conc" "$batch"; do printf '%s' "$v" | grep -Eq '^[0-9]+$' || die "usage: bash join.sh $CHAIN rpc limits <requests per second> <concurrent requests> <batch size>"; done
      env_set "L1_RPC_RATE_LIMIT=$rate" "L1_MAX_CONCURRENCY=$conc" "L1_RPC_MAX_BATCH_SIZE=$batch"
      say "node.env: $rate requests/s, $conc concurrent, batches of $batch"; recreate_op_node ;;
    *) die "usage: bash join.sh $CHAIN rpc [set | limits <requests/s> <concurrent> <batch>]" ;;
  esac
}

case "$ACTION" in
  status) status; exit $? ;;
  logs) compose logs -f --tail 100 op-node; exit 0 ;;
  stop) compose down; say "stopped; the data is kept: bash join.sh $CHAIN starts it again"; exit 0 ;;
  rpc) rpc_action "$@"; exit 0 ;;
  up) ;;
  *) die "unknown action: $ACTION" ;;
esac

# 1. the machine
for c in curl tar openssl sed grep sort; do command -v "$c" >/dev/null || die "the command $c is missing"; done
machine
if ! command -v docker >/dev/null || ! docker compose version >/dev/null 2>&1; then
  die "Docker is missing: bash join.sh docker"
fi
docker info >/dev/null 2>&1 || die "Docker does not answer. Mac: colima start. Linux: start docker, and let this user use it (sudo usermod -aG docker \$USER, log in again)"
if [ "$OS" = Darwin ] && pmset -g 2>/dev/null | grep -Eq '^ *sleep +[1-9]'; then
  say "WARNING: this Mac goes to sleep and a sleeping node falls behind. Once: sudo pmset -a sleep 0 disablesleep 1"
fi

# 2. the repository's current state (versions, compose file, chain files)
mkdir -p "$W/secrets" "$W/chain"; tmp="$(mktemp -d)"
curl -fsSL "$REPO_URL/archive/refs/heads/main.tar.gz" | tar -xz -C "$tmp" || die "could not download $REPO_URL"
rm -rf "$BASE/repo"; mv "$tmp"/* "$BASE/repo"; rm -rf "$tmp"
cp "$BASE/repo/$SRC/genesis.json" "$BASE/repo/$SRC/rollup.json" "$W/chain/"
grep -q "\"l2_chain_id\": *$ID" "$W/chain/rollup.json" || die "rollup.json is not chain $ID"

# 3. settings and identity: made once, kept on every later run. A first install takes L1_RPC_URL from the
# environment, or asks for it (Enter keeps the default).
if [ ! -f "$W/node.env" ]; then
  first="${L1_RPC_URL:-}"
  if [ -z "$first" ] && [ -t 0 ]; then
    printf 'Ethereum %s RPC URL of your own, or Enter for the public default %s (input hidden): ' "$CHAIN" "$(host_of "$L1")"
    read -rs first || true; echo
  fi
  # shellcheck disable=SC2086
  set -- $PACE
  if [ -n "$first" ]; then L1="$first"; pace="# L1_RPC_RATE_LIMIT=$1
# L1_MAX_CONCURRENCY=$2
# L1_RPC_MAX_BATCH_SIZE=$3"
  else pace="L1_RPC_RATE_LIMIT=$1
L1_MAX_CONCURRENCY=$2
L1_RPC_MAX_BATCH_SIZE=$3"; fi
  umask 077
  cat > "$W/node.env" <<EOF
# Finchain $CHAIN verifier settings. Edit and run "bash join.sh $CHAIN" again, or use
# "bash join.sh $CHAIN rpc set" and "bash join.sh $CHAIN rpc limits ..." (node/README.md).
# The Ethereum endpoint this node derives the chain from must hold receipts back to this chain's start.
L1_RPC_URL=$L1
L1_BEACON_URL=$BEACON
L1_RPC_KIND=standard
L1_TRUST_RPC=true
# Pace of the requests to that endpoint: requests per second, concurrent requests, batch size. A public
# or free endpoint needs them; an endpoint of your own may go without (comment them out).
$pace
# 127.0.0.1: this node's RPC answers on this machine only.
NODE_BIND_IP=127.0.0.1
EOF
  umask 022
fi
[ -s "$W/secrets/jwt.txt" ] || openssl rand -hex 32 > "$W/secrets/jwt.txt"
[ -s "$W/secrets/p2p-node-key.txt" ] || openssl rand -hex 32 > "$W/secrets/p2p-node-key.txt"
chmod 700 "$W/secrets"; chmod 600 "$W/secrets/"* "$W/node.env"

# 4. the Ethereum endpoint, tested before the node depends on it: a new node stops on a failure, a node that
# already runs is warned and upgraded (FINCHAIN_SKIP_RPC_CHECK=1 skips the test)
if [ "${FINCHAIN_SKIP_RPC_CHECK:-}" != 1 ] && ! l1_check "$(env_get L1_RPC_URL)"; then
  if [ -z "$(compose ps -a -q op-node 2>/dev/null)" ]; then
    die "give the node an endpoint that passes: bash join.sh $CHAIN rpc set (node/README.md, \"Ethereum endpoints\")"
  fi
  say "WARNING: the endpoint failed the test; the running node is upgraded anyway. Another endpoint: bash join.sh $CHAIN rpc set"
fi

# 5. gossip peers: the operator hosts named in PEER_HOSTS, then the repository's public list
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

# 6. start, or recreate what changed
compose up -d
say "Finchain $CHAIN verifier started (project $PROJECT; RPC http://127.0.0.1:$RPC_PORT)."
say "It derives the chain from Ethereum first: hours, or a day or more on a public endpoint. Check with: bash join.sh $CHAIN status"
