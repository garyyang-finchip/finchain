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
| Docker | Colima with the Docker command line, from Homebrew (below) | Docker Engine with the compose plugin, usable by your user |
| Size | 4 CPU cores, 16 GB memory, 200 GB free disk for one chain | the same |
| Always on | `sudo pmset -a sleep 0 disablesleep 1` once; the script warns while the Mac may sleep | - |
| Network | outbound only; nothing needs to reach the node | the same |

Everything here is open source and free for any use, commercial use included: Homebrew, Colima,
the Docker command line, Docker Compose and the Docker Engine Colima runs. Docker Desktop and other
desktop apps with commercial licence terms are not needed. Nothing else is: no git, make or jq;
the script uses curl, tar, openssl and sed, which both systems have.

Docker on a Mac, once, in a terminal or over SSH (Homebrew asks for the account's password):

```bash
/bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"
eval "$(/opt/homebrew/bin/brew shellenv 2>/dev/null || /usr/local/bin/brew shellenv)"
echo 'eval "$('"$(brew --prefix)"'/bin/brew shellenv)"' >> ~/.zprofile
brew install colima docker docker-compose
mkdir -p ~/.docker && printf '{"cliPluginsExtraDirs": ["%s/lib/docker/cli-plugins"]}\n' "$(brew --prefix)" > ~/.docker/config.json
colima start --cpu 4 --memory 8 --disk 200 --vm-type vz
brew services start colima
docker compose version
```

`colima start` runs a small Linux virtual machine with the Docker Engine in it; `brew services`
starts it again when the account logs in, so a Mac that logs in by itself after a restart brings
the node back.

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

The node first derives the whole chain from Ethereum, which takes hours. `status` prints the node's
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
| Upgrade | `bash join.sh mainnet` again: it fetches the repository's current state and recreates only what changed (image versions are pinned in `versions.lock`) |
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
