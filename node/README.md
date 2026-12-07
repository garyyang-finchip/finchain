# Run a Finchain node

One script turns a machine with Docker into a verifier of Finchain mainnet (8454) or Finchain
Sepolia (85422). A verifier derives the chain from Ethereum on its own database, follows the
sequencer's blocks by gossip, and answers JSON-RPC on the machine. It holds no role and no key of
the chain and produces no blocks; what it adds is an independent check of the chain and a node of
your own to read it from. Host B of `docs/networking.md` is a verifier with the same images and
flags (`node-b/docker-compose.yml`), plus the challenger, which is a role of the chain.

## What the machine needs

| Machine | Docker, once: `bash join.sh docker` | Notes |
| --- | --- | --- |
| Mac, Apple silicon | Homebrew, Colima (Apple's virtualization), the Docker command line, Compose | |
| Mac, Intel | the same; macOS 12 or older runs Colima under QEMU, also from Homebrew | the node's images are built for both processors |
| Linux, x86_64 or arm64 | the Docker Engine and its compose plugin: Ubuntu, Debian, Fedora, CentOS, RHEL, Rocky, AlmaLinux and Raspberry Pi OS by Docker's install script, Amazon Linux by `dnf` | other distributions: install the Docker Engine with its compose plugin yourself |
| Windows 10 or 11 | inside WSL 2 (Ubuntu), as on Linux | below, "Windows" |

| Size | One chain | Both chains |
| --- | --- | --- |
| Processor | 4 cores | 4 cores |
| Memory | 8 GB, 16 GB to plan for | 16 GB |
| Free disk | 200 GB | 400 GB |

`bash join.sh machine` prints what the machine is (system, processor, cores, memory, free disk)
and warns where it falls short. The machine stays on and online; the node needs outbound access
only, and nothing needs to reach it.

Everything here is open source and free for any use, commercial use included: Homebrew, Colima,
QEMU, the Docker command line, Docker Compose and the Docker Engine. No desktop app and no software
with a paid tier or a trial is needed. Nothing else is: no git, make or jq; the script uses curl,
tar, openssl, sed, grep and sort, which every one of these systems has.

Docker, once, in a terminal or over SSH (it asks for the account's password):

```bash
curl -fsSL https://raw.githubusercontent.com/garyyang-finchip/finchain/main/node/join.sh -o join.sh
bash join.sh docker
```

On a Mac it installs Homebrew if missing, then Colima, the Docker command line and Compose
(`brew install colima docker docker-compose`), and makes Colima's small Linux virtual machine with
the Docker Engine in it: Apple's virtualization (`--vm-type vz`) on macOS 13 or later, Apple
silicon or Intel, QEMU before that or when `vz` does not start; up to 4 cores and 8 GB, never more
than half the Mac's memory; 200 GB of disk, used as it fills. A virtual machine made before is
started as it is and never remade. It registers Colima to start again at login
(`brew services start colima`), selects the Docker context `colima`, keeps the Mac awake (`pmset`)
and ends with `docker compose version`. A Mac that logs in by itself after a restart brings the
node back. A Mac that had another Docker program keeps that program's `~/.docker/config.json`; the
script stops then and asks for the program to be uninstalled and the folder moved aside
(`mv ~/.docker ~/.docker.old`). `COLIMA_VM_TYPE=qemu bash join.sh docker` forces QEMU.

On Linux it installs the Docker Engine (Docker's install script, or `dnf install docker` on Amazon
Linux), adds the compose plugin from its release if missing, checked against the checksum
published beside it, starts Docker at boot and adds your user to the `docker` group: log out and
in again once, then go on.

### Windows

In PowerShell as administrator, once: `wsl --install -d Ubuntu`, then restart. In the Ubuntu
terminal, systemd must be on for Docker to start by itself; the script says so if it is not:

```bash
printf '[boot]\nsystemd=true\n' | sudo tee /etc/wsl.conf
```

then `wsl --shutdown` in PowerShell, and the Ubuntu terminal again. From there everything is as on
Linux, inside Ubuntu: `bash join.sh docker`, then `bash join.sh mainnet`. Windows sleeps and closes
WSL with its last terminal by default: keep the PC awake, and a terminal open or WSL kept running.

## Install and start

```bash
curl -fsSL https://raw.githubusercontent.com/garyyang-finchip/finchain/main/node/join.sh -o join.sh
bash join.sh mainnet
```

`sepolia` instead of `mainnet` runs Finchain Sepolia; both can run on one machine, each with its
own ports (mainnet 18545, 18546, 18547 and gossip 9223; Sepolia 8545, 8546, 8547 and 9222).

The first run asks for an Ethereum endpoint of your own, the input hidden, or Enter for the public
default ("Ethereum endpoints", below; `L1_RPC_URL=<url> bash join.sh mainnet` gives it without
asking). It then fetches this repository's current state into `~/finchain-node/repo`, writes the
node's settings to `~/finchain-node/<chain>/node.env` and its identity (the Engine API secret and
the gossip key, made on the machine and never sent anywhere) to `~/finchain-node/<chain>/secrets/`,
copies the chain's `genesis.json` and `rollup.json`, tests the endpoint, and starts op-reth and
op-node as the compose project `finchain-node-<chain>`. A new node whose endpoint fails the test
does not start.

An operator machine on the same private network as the chain's hosts can name them, so that the
node follows the sequencer's blocks as they are made:

```bash
PEER_HOSTS="<host A's private address> <host B's private address>" bash join.sh mainnet
```

The script asks each host's op-node for its peer id and adds it as a gossip peer; a host that does
not answer is skipped. Without peers the node follows Ethereum alone: everything it holds is
verified, but its latest block trails the chain by up to the batch interval (an hour on mainnet).
Machines outside the private network leave `PEER_HOSTS` out.

## Ethereum endpoints

The node reads Ethereum through one endpoint (`L1_RPC_URL` in `node.env`), and its first sync reads
the whole of Ethereum's history from the block where the chain starts: every block's receipts, by
`eth_getBlockReceipts`. An endpoint that answers the latest block may still have no receipts for
old ones; a node on it stalls at the first block it cannot read, with no clear error. Two things
decide whether an endpoint will do:

| What | Why | How to tell |
| --- | --- | --- |
| History | receipts back to the chain's first Ethereum block (mainnet #26443400, Sepolia #12112920) | `bash join.sh <chain> rpc` |
| Allowance | requests per second (a short window) and a total per day or month (bytes, requests or compute units) | the provider's page; `429` in the node's log |

`bash join.sh mainnet rpc` tests the endpoint the node has: the chain id, then every receipt of
blocks where the chain starts and of recent ones, compared with each block's transactions. `PASS`
means the node can derive from it; `FAIL` names the blocks it cannot read. `bash join.sh mainnet
rpc set` asks for another endpoint (input hidden), tests it, and only on `PASS` writes it to
`node.env`, keeps the old file as `node.env.<time>.backup` and recreates op-node alone; op-reth and
the data are untouched.

The pace of the node's requests is a setting of its own, kept in `node.env` across every later run:

```bash
bash join.sh sepolia rpc limits 2 1 3     # requests per second, concurrent requests, batch size
```

A public or free endpoint needs a pace: without one the first sync asks as fast as it can and is
refused with `429`. The defaults a new node gets on the public endpoint are mainnet `3 2 5` and
Sepolia `2 1 3`; an endpoint of your own may go faster, or without (`0 10 20`, op-node's defaults).
`status` counts the `429` refusals and the missing-data warnings of the last 15 minutes and says
which command helps.

Two kinds of refusal look alike. A short window (requests per second) clears in seconds, and a
slower pace avoids it. A total for the day or month does not clear by going slower: it comes back
at the provider's reset time, or the node moves to another endpoint. Several nodes behind one
address may share one allowance.

### What operators found (2026-12-06 and 07)

From the first independent node's field report (Node-D, a MacBook Pro with Intel processor, both
chains). Providers change their history, allowances and terms; test before relying on any of them.

| Endpoint | Mainnet | Sepolia |
| --- | --- | --- |
| publicnode (the defaults until 2026-12-08) | no receipts for #26443401 | no receipts for #12113075 and later old blocks |
| BlockPI public | receipts from the start; refused at high load, fine paced (`3 2 5`) | not tested |
| dRPC public | receipts; repeated `429` during the sync | - |
| Tenderly public gateway | `429` after a while | daily transfer total (1 GB) used up; refused until its reset |
| Pocket | - | no result for two old blocks |
| BlockReq, BlockVectra | - | history range refused |
| Alchemy, with a free account key | - | receipts complete for five consecutive old blocks; synced overnight, paced (`2 1 3`) |

The defaults of a new node are BlockPI's public endpoints, paced; the install test decides. An
endpoint of your own (a free account with a provider, or an Ethereum node you run) is better for a
first sync. Do not share a URL that carries a key, and do not paste one into a message.

## Acceptance

```bash
bash join.sh mainnet status
```

The node first derives the whole chain from Ethereum: hours with an endpoint of your own, a day or
more on a public one. `status` prints the node's unsafe, safe and finalized heads and the Ethereum
block it has reached, beside the public chain's heads, then one verdict:

| Verdict | Meaning |
| --- | --- |
| `SYNCING` | still deriving; run `status` again later. `MATCH` beside it: what the node holds equals the chain |
| `QUALIFIED` | the block at the node's finalized height has the same hash and state root as the public chain's, and the node's safe head is level with the chain's |
| `NOT QUALIFIED` | the same height differs from the public chain: stop and report the output |

A node that says `QUALIFIED` after a restart (`bash join.sh mainnet stop`, then `bash join.sh
mainnet`) is accepted. Restart it only then, not during the first sync. The comparison uses the
public RPC (`https://rpc.mainnet.finchain.one`, `https://rpc.finchain.one`), which host B serves.

## Daily use

| Task | Command |
| --- | --- |
| Where it stands | `bash join.sh mainnet status` |
| Follow op-node's log | `bash join.sh mainnet logs` |
| Test the Ethereum endpoint | `bash join.sh mainnet rpc` |
| Another Ethereum endpoint | `bash join.sh mainnet rpc set` |
| Pace the Ethereum requests | `bash join.sh mainnet rpc limits 3 2 5` |
| Upgrade | the two install lines again: the `curl` line fetches the current `join.sh`, then `bash join.sh mainnet` fetches the repository's current state and recreates only what changed (image versions are pinned in `versions.lock`); the data is kept |
| Stop, data kept | `bash join.sh mainnet stop` |

A node that ran with its own compose override for the pace (before 2026-12-08) sets the same values
once with `rpc limits`, then runs the plain command; the override is no longer needed.

Nothing needs a backup: the data is derived again from Ethereum, and a lost identity is made again
(the gossip peer id changes; nothing depends on it). When asking for help, send the command and
its output; never `node.env` with a provider key in it, and never `secrets/`.

A Finchain AI node adds a FOGA cell and the PoUW client beside this verifier; they are installed
from their own repositories, and neither this script nor the node depends on them.
