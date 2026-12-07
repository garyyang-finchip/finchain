# Networking and hosts

## Hosts

| | Host A (sequencing) | Host B (verification) |
| --- | --- | --- |
| Machine | always-on operator machine (macOS, Apple Silicon expected) | AWS EC2, own instance for Finchain, 2 vCPU / 8 GiB minimum for M1-M3; scale to 8 vCPU / 32 GiB / 500 GB before dispute drills |
| Runtime | Colima from Homebrew (`node/README.md`), Compose v2 | Docker Engine, Compose v2 |
| Public exposure | none | 80/443 (Caddy), 9222 TCP/UDP (p2p), SSH restricted |
| Data | named Docker volumes (`finchain-a_*`); exclude from Time Machine | named volumes (`finchain-b_*`) on a gp3 volume |
| L1 provider | provider 1 | provider 2 (different from A) |

Host A sits behind a home router. No inbound port forwarding is required: B is dialled by A
over the private network, and transactions received on B are forwarded to A's execution
client over the same network.

## L1 providers and `L1_TRUST_RPC`

op-node verifies what the L1 provider returns unless `--l1.trustrpc` is set: header hashes,
transaction and receipt roots, and the SystemConfig storage it reads at start-up through
`eth_getProof`. Public endpoints do not all support that: the Tenderly gateway answers
`eth_getProof` at the head with "distance to target block exceeds maximum proof window",
which stops op-node after five attempts ("failed to fetch unsafe block signing address").
`L1_TRUST_RPC=true` (the default in the env examples, and what the OP Stack tutorial sets)
switches op-node to `eth_getStorageAt` and skips the root checks. The data source is then
trusted; the derivation itself is still re-executed locally. For host B as an independent
verifier, the stronger setting is `L1_TRUST_RPC=false` with a provider account that serves
`eth_getProof` at the head; record the setting in the manifest either way.

`L1_RPC_KIND` names the provider's receipt method (`alchemy`, `standard` for
`eth_getBlockReceipts`, `basic` for one `eth_getTransactionReceipt` per transaction). It must
match the endpoint in `L1_RPC_URL`; the per-transaction fallback multiplies the call count by
the number of transactions in an L1 block and eats a provider quota in days. A provider's
quota is the finality dependency of its host: when the endpoint stops answering (on
2026-11-13 host B's provider returned `429 Monthly capacity limit exceeded` for five hours),
that host keeps receiving unsafe blocks over p2p while its `safe` and `finalized` heads and
its L1 head stop. `make status-*` prints the L1 head age and the unsafe-safe gap and warns;
the recovery is in `docs/runbook.md`, section 8. The two hosts keep different providers so
that one quota never stops both.

## Private network between A and B

Use Tailscale (or WireGuard) on both hosts. In the env files:

- `node-a/.env`: `A_BIND_IP` = A's private IP (private RPC ports bind there),
  `P2P_ADVERTISE_IP` = A's private IP, `P2P_STATIC_PEERS` = B's multiaddr using B's
  private IP.
- `node-b/.env`: `B_BIND_IP` = B's private IP, `P2P_ADVERTISE_IP` = B's public IP,
  `P2P_STATIC_PEERS` = A's multiaddr using A's private IP,
  `SEQUENCER_HTTP = http://<A private IP>:8545`.

Checks: `make peers-a` / `make peers-b` show one connected peer; `make status-b` shows
the unsafe head following A.

## Execution-client peering

The two op-node instances exchange unsafe blocks over gossip; the two op-reth instances run with
`--disable-discovery` and, until a chain sets up the peering below, have no peer. That matters when
op-node misses blocks. op-node refuses a gossiped block that is more than 60 seconds older than its
own clock, and fills a hole in its chain of unsafe blocks only by handing the block after the hole to
its execution client, which fetches the missing blocks from its devp2p peers. Without a peer the hole
stays until the next batch brings the blocks from L1. On Finchain mainnet after the recovery of
2026-12-04 the sequencer built its catch-up blocks with past timestamps, host B refused blocks
695672 to 695900 for their age, and B's unsafe head stood at its safe head until the next hourly
batch (`docs/mainnet.md` section 5).

The peering is per chain and follows the direction of the op-node link: host A dials host B over the
private network. Host B publishes op-reth's devp2p port on its private address only; nothing on host
A is restarted.

| Step | On | Command | Effect |
| --- | --- | --- | --- |
| 1 | B | add `B_RETH_P2P_BIND_IP=<B's private address>` and `B_RETH_P2P_PORT=<port>` to `node-b/.env.<chain>` (mainnet: 30313, so that a later Sepolia peering can keep 30303) | from now on the Makefile adds `node-b/docker-compose.reth-p2p.yml` to that chain's host B stack |
| 2 | B | `make reth-p2p-b CHAIN=<chain> PROFILE=<profile>` | op-reth of host B recreated alone, with the port; the public RPC answers again when op-reth is back, a minute or two |
| 3 | B | `make reth-enode-b CHAIN=<chain>` | prints op-reth's enode at the private address and port; its public key is derived from the node key in op-reth's data directory, which is not printed |
| 4 | A | `make reth-peer-a CHAIN=<chain> ENODE=<the line>` | `admin_addTrustedPeer` on A's op-reth (its admin API listens on A's private port only); waits up to 60 s for the connection; records the enode in `node-a/secrets.<chain>/reth-peers.txt` |
| 5 | A, B | `make status-a`, `make status-b` | `op-reth (devp2p ...): 1` on both hosts |

op-reth writes its connected peers to `known-peers.json` in its data directory when it stops and dials
them when it starts. After a restart of host A's op-reth `make status-a` warns if the peer is gone, and
`make reth-peer-a CHAIN=<chain>` without `ENODE` adds the recorded one again. Finchain Sepolia's stacks
are not changed by any of this: their env files do not set `B_RETH_P2P_BIND_IP`.

## Ports

| Port | Service | A | B |
| --- | --- | --- | --- |
| 8545/8546 | op-reth HTTP/WS | private IP only | private IP only; public access via Caddy |
| 8551 | Engine API | container network only | container network only |
| 8547 | op-node RPC (admin, unauthenticated) | private IP only | private IP only |
| 9222 | op-node p2p TCP/UDP | all interfaces (reachable over the private network) | public |
| 30303 (container) | op-reth devp2p TCP | not published; dials B | private IP only, at `B_RETH_P2P_PORT`, on a chain that sets `B_RETH_P2P_BIND_IP` |
| 8548 / 8560 | batcher / proposer admin RPC | private IP only | - |
| 80 / 443 | Caddy | - | public |
| 7300 / 9001 | metrics | private IP only | private IP only |

Docker-published ports bypass host firewalls such as ufw; the compose files therefore bind
private services to `${A_BIND_IP}` / `${B_BIND_IP}` instead of relying on a firewall.

A Docker runtime in a virtual machine may be unable to bind a container port to the host's tailnet
address: Colima on macOS refuses it with "cannot assign requested address". Host A on such a runtime
sets `A_PUBLISH_IP=127.0.0.1` in `node-a/.env.<chain>`, so that its private ports bind the loopback
address, and `make serve-a` has tailscale serve publish the two ports others reach - the RPC port
host B forwards transactions to and the op-node RPC port - on the tailnet address, passing each
connection to the loopback address. The scripts reach A's ports at `A_PUBLISH_IP` when it is set.
The p2p port is published on every interface, as before. To move a running host A to such a runtime,
`make pull-a` fetches the images there, `make config-check-a` shows that `up-a` would start each
service as it runs now, `scripts/move-volume.sh` copies each volume of the stopped stack under its
own name and counts both sides, and `make up-a` with the runtime's Docker context starts the stack.

## DNS (finchain.one)

| Record | Target | Purpose |
| --- | --- | --- |
| `rpc.finchain.one` A | host B public IP | HTTPS JSON-RPC |
| `ws.finchain.one` A | host B public IP | WSS JSON-RPC |
| `explorer.finchain.one` A | host B public IP (M2, Blockscout) | explorer |
| `finchain.one` | static site (later) | documentation, manifests |

Caddy issues certificates automatically once the records resolve and ports 80/443 are
open. Set `ACME_EMAIL` in `node-b/.env`.

## CPU architecture on host A

The pinned images must provide a build for host A's CPU (`make preflight-a` checks the
manifests). If an image lacks one:

1. preferred: run that component as a native binary from the same release tag on host A,
   with the same flags (document the binary checksum in `versions.lock`);
2. fallback: run the amd64 image under emulation (Colima with Rosetta, `--vz-rosetta`); acceptable
   for the idle sequencer stack, not for proof work;
3. the decision is recorded in the manifest's software section.

## macOS specifics

- Disable sleep: `sudo pmset -a sleep 0 disablesleep 1`; keep the machine on mains power
  and wired Ethernet.
- Use named volumes, not bind mounts, for `op-reth` data (bind-mount I/O is slow on macOS).
- Give the Docker virtual machine enough memory and disk when it is created: host A runs
  `colima start --cpu 4 --memory 8 --disk 200 --vm-type vz` (two chains, more memory if the Mac
  has it); `node/join.sh docker` sizes a verifier's VM to the Mac (up to 4 cores and 8 GB, never
  more than half its memory) and uses QEMU on macOS before 13, on Apple silicon and Intel alike
  (`node/README.md`).
- Time synchronisation is on by default; verify in System Settings if blocks drift.

## Further verifiers

A third node, or anyone's, runs `node/join.sh` (`node/README.md`): op-reth and op-node from the
pinned images, the chain files of this repository, its own identity, and either the free public
Ethereum endpoints or its own. On the private network it names the operator hosts in
`PEER_HOSTS` and follows the sequencer's blocks by gossip; elsewhere it follows Ethereum alone.
A machine joins the private network only when the operator controls it: op-node's RPC on hosts A
and B, admin methods included, is reachable there.
