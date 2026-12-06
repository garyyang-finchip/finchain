# Run a Finchain node

One script turns a machine with Docker into a verifier of Finchain mainnet (8454) or Finchain
Sepolia (85422). A verifier derives the chain from Ethereum on its own database, follows the
sequencer's blocks by gossip, and answers JSON-RPC on the machine. It holds no role and no key of
the chain and produces no blocks; what it adds is an independent check of the chain and a node of
your own to read it from. Host B of `docs/networking.md` is a verifier with the same images and
flags (`node-b/docker-compose.yml`), plus the challenger, which is a role of the chain.

## What the machine needs

| Item | Mac | Linux |
| --- | --- | --- |
| Docker | `bash join.sh docker` (below): Colima and the Docker command line from Homebrew | Docker Engine with the compose plugin, usable by your user |
| Size | 4 CPU cores, 16 GB memory, 200 GB free disk for one chain | the same |
| Always on | set by `bash join.sh docker`; the script warns while the Mac may sleep | - |
| Network | outbound only; nothing needs to reach the node | the same |

Everything here is open source and free for any use, commercial use included: Homebrew, Colima,
the Docker command line, Docker Compose and the Docker Engine Colima runs. No desktop app and no
software with a paid tier or a trial is needed. Nothing else is: no git, make or jq;
the script uses curl, tar, openssl and sed, which both systems have.

Docker on a Mac, once, in a terminal or over SSH (it asks for the account's password):

```bash
curl -fsSL https://raw.githubusercontent.com/garyyang-finchip/finchain/main/node/join.sh -o join.sh
bash join.sh docker
```

It installs Homebrew if missing, then Colima, the Docker command line and Compose
(`brew install colima docker docker-compose`), starts Colima, a small Linux virtual machine with the
Docker Engine in it (`colima start --cpu 4 --memory 8 --disk 200 --vm-type vz`), registers it to start
again at login (`brew services start colima`), selects the Docker context `colima`, making it if
Colima has not yet, keeps the Mac awake (`pmset`) and ends with `docker compose version`. A Mac
that logs in by itself after a restart brings the node back. A Mac that had another Docker program
keeps that program's `~/.docker/config.json`; the script stops then and asks for the program to be
uninstalled and the folder moved aside (`mv ~/.docker ~/.docker.old`).

## Install and start

```bash
curl -fsSL https://raw.githubusercontent.com/garyyang-finchip/finchain/main/node/join.sh -o join.sh
bash join.sh mainnet
```

`sepolia` instead of `mainnet` runs Finchain Sepolia; both can run on one machine, each with its
own ports (mainnet 18545, 18546, 18547 and gossip 9223; Sepolia 8545, 8546, 8547 and 9222).

The script fetches this repository's current state into `~/finchain-node/repo`, writes the node's
settings to `~/finchain-node/<chain>/node.env` and its identity (the Engine API secret and the
gossip key, made on the machine and never sent anywhere) to `~/finchain-node/<chain>/secrets/`,
copies the chain's `genesis.json` and `rollup.json`, and starts op-reth and op-node as the compose
project `finchain-node-<chain>`.

An operator machine on the same private network as the chain's hosts can name them, so that the
node follows the sequencer's blocks as they are made:

```bash
PEER_HOSTS="<host A's private address> <host B's private address>" bash join.sh mainnet
```

The script asks each host's op-node for its peer id and adds it as a gossip peer; a host that does
not answer is skipped. Without peers the node follows Ethereum alone: everything it holds is
verified, but its latest block trails the chain by up to the batch interval (an hour on mainnet).
Machines outside the private network leave `PEER_HOSTS` out.

## Acceptance

```bash
bash join.sh mainnet status
```

The node first derives the whole chain from Ethereum: hours with an endpoint of your own, a day or
two on the free public endpoints, which answer a node in a hurry with `429` and slow it down. `status` prints the node's
unsafe, safe and finalized heads beside the public chain's, and then one verdict:

| Verdict | Meaning |
| --- | --- |
| `SYNCING` | still deriving; run `status` again later |
| `QUALIFIED` | the block at the node's finalized height has the same hash and state root as the public chain's, and the node's safe head is level with the chain's |
| `NOT QUALIFIED` | the same height differs from the public chain: stop and report the output |

A node that says `QUALIFIED` after a restart (`bash join.sh mainnet stop`, then `bash join.sh
mainnet`) is accepted. The comparison uses the public RPC (`https://rpc.mainnet.finchain.one`,
`https://rpc.finchain.one`), which host B serves.

## Daily use

| Task | Command |
| --- | --- |
| Where it stands | `bash join.sh mainnet status` |
| Follow op-node's log | `bash join.sh mainnet logs` |
| Upgrade | the two install lines again: the `curl` line fetches the current `join.sh`, then `bash join.sh mainnet` fetches the repository's current state and recreates only what changed (image versions are pinned in `versions.lock`); the data is kept |
| Other Ethereum endpoints | edit `~/finchain-node/mainnet/node.env`, then `bash join.sh mainnet` |
| Stop, data kept | `bash join.sh mainnet stop` |

The defaults are the free public endpoints of publicnode. A node that sees `429` or `rate limit`
in its log needs an endpoint of its own (an Ethereum mainnet or Sepolia execution RPC and beacon
API) in `node.env`.

Nothing needs a backup: the data is derived again from Ethereum, and a lost identity is made again
(the gossip peer id changes; nothing depends on it). When asking for help, send the command and
its output; never `node.env` with a provider key in it, and never `secrets/`.

A Finchain AI node adds a FOGA cell and the PoUW client beside this verifier; they are installed
from their own repositories, and neither this script nor the node depends on them.
