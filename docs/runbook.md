# Runbook: Finchain Sepolia, milestones M1 and M2

Commands run from the repository root. `make help` lists every target. Scripts are invoked through `bash`, so they work even when the execute bit was lost (for example after an upload through the GitHub web UI). Host A is the
sequencing host (macOS or Linux, Docker with Compose v2); host B is the AWS EC2
verification host (Linux, Docker with Compose v2). Steps marked **A** or **B** run on that
host; unmarked steps run on host A.

## 0. Prerequisites

- Docker with Compose v2 on both hosts. On macOS use Colima from Homebrew (`node/README.md`),
  open source and free for any use; keep the machine awake (`sudo pmset -a sleep 0 disablesleep 1`) and on a wired connection.
  Host A on Colima binds its private ports to `A_PUBLISH_IP=127.0.0.1` and publishes two of them
  on the tailnet with `make serve-a`; `scripts/move-volume.sh` copies its volumes from another
  runtime (`docs/networking.md`).
- Private network between A and B (Tailscale or WireGuard). Note A's and B's private IPs.
- Two L1 providers (one per host) with Sepolia execution RPC; one beacon API.
  `make l1-probe` shows which public endpoints answer from a host; a provider account
  (Alchemy, Infura, QuickNode) gives a dedicated endpoint with higher limits.
- DNS for `rpc.finchain.one` and `ws.finchain.one` pointing at host B's public IP; ports
  80/443 open on B; 9222 TCP/UDP open on B.
- Sepolia ETH plan from `docs/funding-model.md`.

## 1. Environment and preflight

```bash
git clone <repository> finchain && cd finchain
make init-env
# edit .env (CHAIN_ID, OWNER_ADDRESS, TREASURY_ADDRESS, L1 endpoints),
# node-a/.env (A_BIND_IP, P2P_ADVERTISE_IP = A's private IP, L1 endpoints),
# node-b/.env (B_BIND_IP, P2P_ADVERTISE_IP = B's public IP, SEQUENCER_HTTP = http://<A private IP>:8545, hostnames)
make preflight-a          # A
make preflight-b          # B (after copying the repository and node-b/.env there)
make chain-id-check
```

Preflight must pass on both hosts before anything is deployed. A failing image
architecture check on host A means the pinned image has no build for that CPU; see
`docs/networking.md` for the fallback (native binary or emulation) and record the choice.

## 2. Keys and secrets (A)

```bash
make op-deployer
make keys                 # keys/*.json, keys/addresses.env (addresses printed)
make secrets-a            # node-a/secrets/
make bundle-b             # keys/node-b-bundle.tar
scp keys/node-b-bundle.tar <host-b>:finchain/keys/   # over the private network
rm keys/node-b-bundle.tar
```

On **B**: `make install-bundle-b && rm keys/node-b-bundle.tar`.

Fund the hot roles on Sepolia per the funding table: deployer (deployment), batcher and
proposer (daily operations and initial bonds), challenger (resolution transactions).
After the deployment, what the deployer key still holds can be distributed from host A with
`make fund-roles ROLES="batcher=0.3 proposer=0.2 challenger=0.1"` (one transfer per role,
confirmed in turn).

## 3. Intent and funding table

```bash
make intent               # op-deployer init + overrides; review the printed roles
make funding-table PROFILE=demo
make funding-table PROFILE=lowcost
```

Check in `chain/deployer/intent.toml`: `fundDevAccounts = false`, the seven roles, the four
vault recipients, `opcmAddress`, and that the contracts locator matches `versions.lock`.
Optional testnet overrides (shorter dispute clock, shorter WETH delay) go through
`DEPLOY_OVERRIDES_JSON` only after the key names have been confirmed for the op-deployer
release (`docs/versions.md`).

## 4. L1 deployment and artifacts

```bash
make deploy-l1            # confirms, then deploys; writes chain/out/deployment.json
make export               # genesis.json, rollup.json, l1-addresses.json, chain-record.json
make verify-onchain       # manifests/onchain-<block>.json at the latest finalized L1 block
```

`make deploy-l1` looks at the L1 head first. When it carries `blockAccessListHash`
(Amsterdam rules: Sepolia since 2026-10-06) the calldata path runs: op-deployer only
produces the transaction calldata and the predicted addresses, the gas limit is taken from
the live node's estimate (about 56M gas for one chain under EIP-8037; the 16.7M cap of
EIP-7825 applies to execution gas only), an `eth_call` dry run at that limit must succeed,
and cast sends the transaction from the deployer key. `L1_RPC_URL` must be an endpoint
whose `eth_estimateGas` and `eth_call` accept the block gas limit (the Tenderly gateway
does; endpoints that cap at 50M fail the estimate and the script falls back to the block
gas limit for the dry run). `DEPLOY_MODE=live` forces op-deployer's own broadcaster, which
fails on such an L1 with `DeploymentFailed()` before sending anything (`docs/versions.md`).
`TX_PRIORITY_GWEI` (default 2) sets the priority fee; a transaction of this size needs a
block with enough free state gas, so inclusion can take a few blocks. `SEND_RPC_URL` sends
through a different endpoint than the one used for the estimate and the dry run.

From the snapshot: set `PROPOSER_GAME_TYPE` in `node-a/.env` to the respected game type;
confirm `DISPUTE_GAME_FACTORY` was filled into both host env files (copy `chain/out/` and
`node-b/.env` to host B). Record `deployerSpentEth` and the transaction gas from `chain/out/deployment.json` as the
measured deployment cost and replace `EST_DEPLOY_GAS` accordingly.

If the initial bond is to be lowered for the testnet:
`make set-init-bond TYPE=<respected type> BOND=0` (sent by the owner address).

Commit `chain/deployer/intent.toml`, `chain/deployer/state.json`, `chain/out/*` and the
snapshot. Never commit anything from `keys/` or `node-*/secrets/`.

## 5. Host A up (M1)

```bash
make up-a PROFILE=demo
make logs-a SVC=op-node
make status-a
```

Expected within minutes: op-reth initialises from `genesis.json`; op-node reports the L1
anchor and starts sequencing (unsafe head advancing every 2 s); op-batcher submits the
first calldata transaction after the channel duration; op-proposer creates the first game
once the first L2 output is finalized relative to L1 (allow the L1 finality delay, around
15-20 minutes, plus the proposal interval).

M1 evidence (record paths in the manifest): `chain/out/chain-record.json`, first batcher
transaction hash, first game address and type (`make verify-onchain` shows `gameCount`),
`versions.lock` as used.

## 6. Host B up and p2p link (M2)

On **B**:

```bash
make up-b PROFILE=demo
make logs-b SVC=op-node
make peers-b              # prints B's peer id and multiaddr
```

On **A**: put B's multiaddr (with B's private IP) into `P2P_STATIC_PEERS` in `node-a/.env`,
then `make restart-a` and `make peers-a`. On **B**: put A's multiaddr into `node-b/.env`,
`make restart-b`. `make status-b` should show one connected peer and the unsafe head
following A within a block or two. Without the p2p link B still derives the chain from L1
(unsafe head lags by the batch interval); the link only shortens latency.

Checks:

```bash
make compare RPC_A=http://<A private IP>:8545 RPC_B=http://<B private IP>:8545 AT=finalized \
             NODE_A=http://<A private IP>:8547 NODE_B=http://<B private IP>:8547
make deposit AMOUNT=0.2 ROLE=deployer L2_RPC=http://<B private IP>:8545
```

Public RPC: `curl -X POST https://rpc.finchain.one -H 'content-type: application/json' --data '{"jsonrpc":"2.0","id":1,"method":"eth_chainId","params":[]}'` returns the chain id.

Rebuild from L1 only (acceptance, run on **B** once a few hundred blocks are finalized):

```bash
make rebuild-b TARGET=<finalized height> REF=http://<A private IP>:8545
```

The record lands in `manifests/evidence/`. The reference endpoint is used for the final
comparison only.

## 7. Switching profiles

The standing profile is `steady` (the Makefile default): batches as in `demo`, one output
proposal every 6 hours. `make up-a PROFILE=demo` / `make up-a PROFILE=lowcost` (and the same
with `-b`) recreates only the containers whose parameters changed - between `steady` and
`demo` that is op-proposer alone, since the batcher settings are identical; data is kept.
op-proposer counts the interval from the latest game on the factory, so the first proposal
after a switch comes when that interval has passed since the last one. State the active
profile and its expected `safe` delay in the public documentation and in acceptance records.

## 8. Operations notes

- Logs: `make logs-a SVC=op-batcher` etc. Containers restart automatically; data lives in
  named volumes `finchain-a_*` / `finchain-b_*`.
- Upgrades: change `versions.lock`, run `make preflight-*` and `scripts/check-flags.sh`,
  then `make restart-*`. Record the new digests with `make lock`.
- Stopping the sequencer stops block production; B keeps serving the last derived state.
  op-conductor HA is out of scope for v0.1.
- Balances: `make status-a` prints the hot-role balances on L1 and, for the batcher, the
  cadence that runs, the L1 price of the moment and how many days the balance lasts, with a
  warning under 0.01 ETH or 14 days. The batcher is the role to watch: section 10.
- L1 endpoint failure on a host (seen on B on 2026-11-13: the provider's monthly quota ran
  out and every L1 call answered `429 Monthly capacity limit exceeded`): `make status-*`
  shows the unsafe head current (blocks keep arriving over p2p) while `safe`, `finalized`
  and the L1 head stop, and now prints the L1 head age and the unsafe-safe gap with a
  warning. The chain itself is unaffected as long as the sequencer's host is fine (check
  the batch inbox on an L1 explorer: a new batch every couple of minutes). Fix: put a
  different provider in `L1_RPC_URL` of that host's `.env` (`make l1-probe` lists public
  endpoints that answer from the host; with `L1_RPC_KIND=standard` the endpoint must serve
  `eth_getBlockReceipts`), then recreate only the containers that read L1 there, so the
  execution client and the public RPC stay up:
  `docker compose -f node-b/docker-compose.yml --env-file versions.lock --env-file profiles/<profile>.env --env-file node-b/.env up -d --force-recreate --no-deps op-node op-challenger`.
  op-node resumes derivation from its last safe head and catches up on the backlog in
  minutes; `finalized` follows once the corresponding L1 blocks are final. A verification
  that must run at `finalized` (`make verify-world`, `make verify-evm`) waits for that:
  both scripts stop with `NOT YET` when the checked block is below the completing block
  (`verify-world` exits 2 and writes no report) instead of reporting code that is not
  there yet as a mismatch.

## 9. Two chains on one host

The same two hosts can run a second chain (the mainnet deployment) beside Finchain Sepolia.
Every `make` target takes `CHAIN=<name>`; the default `sepolia` is the first chain and keeps
the original layout. A second chain never shares a file, a volume or a port with it:

| | `sepolia` (default) | `CHAIN=<name>` |
| --- | --- | --- |
| Chain artifacts and deployer state | `chain/out/`, `chain/deployer/` | `chain/<name>/out/`, `chain/<name>/deployer/` |
| Parameters | `.env`, `node-a/.env`, `node-b/.env` | `.env.<name>`, `node-a/.env.<name>`, `node-b/.env.<name>` (`make init-env CHAIN=<name>` creates them from the examples) |
| Keys and secrets | `keys/`, `node-a/secrets/`, `node-b/secrets/` | `keys/<name>/`, `node-a/secrets.<name>/`, `node-b/secrets.<name>/` |
| Compose projects and volumes | `finchain-a`, `finchain-b` | `finchain-<name>-a`, `finchain-<name>-b` |
| Host ports | the defaults (8545, 8546, 8547, 9001, 7300, 8548, 8560, p2p 9222) | the `A_*_PORT` / `B_*_PORT` variables of the host env files, which the compose files also advertise (p2p) |
| Public endpoint used by the scripts | `PUBLIC_RPC_URL` of `.env` (`https://rpc.finchain.one`) | `PUBLIC_RPC_URL` of `.env.<name>` |
| On-chain snapshot | `manifests/onchain-<block>.json` | `manifests/onchain-<name>-<block>.json` |
| Caddy (80/443) | in this stack | not started (`--scale caddy=0`); the first chain's Caddy serves the second chain's hostnames from a site file in `node-b/caddy-sites/` whose upstream is the second stack's op-reth as bound on this host (`node-b/caddy-sites/README.md`; `caddy reload`, no restart) |

The sequence for a second chain is the one of `docs/handbook.md` section 4 with `CHAIN=<name>`
on every command: `make init-env CHAIN=<name>`, edit the three env files (chain id, L1
endpoints, ports, `PUBLIC_RPC_URL`, `SEQUENCER_HTTP` and `P2P_STATIC_PEERS` pointing at the
second chain's ports), `make keys CHAIN=<name>`, `make intent CHAIN=<name>`,
`make deploy-l1 CHAIN=<name>`, `make export CHAIN=<name>`, `make secrets-a CHAIN=<name>`,
`make up-a CHAIN=<name>`, and on host B `make install-bundle-b CHAIN=<name>` and
`make up-b CHAIN=<name>`. Nothing in the first chain's stack is touched by any of these.
The example env files carry Finchain Sepolia's identity, so every `CHAIN=<name>` command
refuses to run while `.env.<name>` still has `CHAIN_ID=85422` or `CHAIN_SLUG=finchain-sepolia`
(`scripts/common.sh`); `docs/mainnet.md` section 3 lists the isolation rules the second
stack is checked against before it starts.

## 10. Batch cost, the batcher's balance and the sequencing window

### 10.1 What decides the cost

One batcher runs per chain, beside the sequencer on host A. It is the chain's running cost on
L1; a node that joins the chain reads L1 and sends nothing to it, so the cost does not grow
with the number of nodes. On a quiet chain a batch is one transaction of about 26,000 gas, of
which 21,000 is the transaction itself, so the spend is the number of transactions times the
L1 price (`docs/funding-model.md` section 2).

| Setting | Where | Effect |
| --- | --- | --- |
| `BATCHER_MAX_CHANNEL_DURATION`, in L1 blocks | the profile | one transaction every (duration - 5) L1 blocks: 15 gives about 720 a day, 300 about 24 |
| the priority-fee floor, in gwei | the profile's `*_MIN_TIP_CAP_GWEI`, written by `make fee-tuning-a` and `-b` | the service pays the larger of the floor and what the L1 endpoint suggests; without the setting the floor is 1 gwei |
| the L1 base fee | nobody's | it moves by an order of magnitude within days; `make status-a` prints it |
| the batcher's base-fee cap, in gwei | the profile's `BATCHER_MAX_BASEFEE_GWEI`, written by `make fee-tuning-a` | above it the batcher sends nothing and the batch waits; without the setting there is no cap |

The duration is also how far the safe head trails the unsafe head, and `finalized` follows
about 13 minutes after `safe`. Two limits bound it. The sequencer stops building when the
unsafe head is its max safe lag ahead of the safe head (`--sequencer.max-safe-lag` in
`node-a/docker-compose.yml`, the profile's `SEQUENCER_MAX_SAFE_LAG`; 3600 L2 blocks, two hours,
when the profile sets none). op-node reads it when it is created, so a new value takes
`make sequencer-a` (section 10.2), which pauses block production while op-node restarts; the
status of host A prints the running value and the gap as a share of it. And a batch must land
within the sequencing window, 3600 L1 blocks or 12 hours (`seq_window_size` in `rollup.json`),
fixed for the chain's life. Upstream's guidance for a low-throughput chain is between one and
six hours, 1500 blocks for the least cost.

The base-fee cap. While the L1 base fee is above `BATCHER_MAX_BASEFEE_GWEI`, the batcher's
transaction manager builds no transaction and raises no fee ("baseFee is too high" in its log);
the batch waits, nothing is lost, and the batcher sends when the fee falls. Meanwhile the
unsafe head runs ahead of the safe head, so the cap and the max safe lag go together: with
hourly channels and six hours of lag the sequencer builds on through about five hours of high
fees, and the sequencing window ends any wait after twelve. `make status-a` warns when the base
fee is above the cap; when the margin in the window falls under 600 while it is, lift the cap for
the moment (`make fee-tuning-a ... CAP=0`, then `make batcher-a ...`) and set it again
afterwards. The proposer and the challenger have no cap: the challenger answers against a clock.

Mainnet runs `profiles/mainnet.env`: 300 blocks and a floor of 0.05 gwei for the three
services (`docs/mainnet.md`, decision 10), a base-fee cap of 20 gwei for the batcher and a max
safe lag of 10800 L2 blocks, six hours (decision 11). Finchain Sepolia keeps `steady`; its ETH is a
faucet's, and none of what follows changes a service of its stack.

### 10.2 Applying a change of cadence or fees

Each command recreates one service; the sequencer, its execution client and the other chain's
stack keep running. On a second chain every one of these targets wants `PROFILE` given and
stops without it: the Makefile's default is Finchain Sepolia's profile, whose batcher sends
thirty times as often. `make restart-a` is not for this: it recreates the sequencer as well.

Host A:

```
git pull --ff-only
make fee-tuning-a CHAIN=mainnet PROFILE=mainnet
make proposer-a CHAIN=mainnet PROFILE=mainnet
make batcher-a CHAIN=mainnet PROFILE=mainnet
make status-a CHAIN=mainnet PROFILE=mainnet
```

Host B:

```
git pull --ff-only
make fee-tuning-b CHAIN=mainnet PROFILE=mainnet
make restart-b CHAIN=mainnet PROFILE=mainnet SVC=op-challenger
```

`fee-tuning` writes `OP_<SERVICE>_TXMGR_MIN_TIP_CAP` into the service's `-extra.env` file in
the chain's secrets directory, and on host A the batcher's `OP_BATCHER_TXMGR_MAX_BASEFEE`; it
keeps every other line of the files and restarts nothing; the files hold no key. `CAP=<gwei>`
takes the place of the profile's cap for one run, and `CAP=0` removes the line.

The max safe lag is the one setting of the profile that op-node reads, and op-node is the
sequencer. It is applied by itself, at a quiet moment, never while recover mode is on (a
restart of op-node ends recover mode):

```
make sequencer-a CHAIN=mainnet PROFILE=mainnet
make status-a CHAIN=mainnet PROFILE=mainnet
```

The command asks before it recreates op-node; blocks pause for the seconds the restart takes
and the sequencer continues from its unsafe head. `make up-a` and `make restart-a` would apply
the value as well, with every other service of host A, and are not used for it. op-proposer counts its interval from the latest game, so recreating it creates no
game. The status of host A then names what runs: the channel duration, the batch type, the
floor, the spend a day at the price of the moment and the days the balance lasts.

When the safe head is at the edge of the sequencing window, `make batcher-a` is not run by
itself: section 10.4 has the order.

### 10.3 The batcher's balance

The batcher's ETH is spent, and an empty batcher stops the chain in two stages. First the
safe head stands still while the unsafe head runs on, until the sequencer stops at its max
safe lag. Then, one sequencing window after the last batch, every node derives the chain
without the batcher: blocks that hold deposits only, twelve hours behind the clock, and what
the sequencer had built since the last batch is not part of the chain.

`make status-a` prints the line to read: `sequencing window: ... margin N`. With batches
landing the margin stays between the window minus the channel duration and the window, about
3300 to 3600.

| Margin | Meaning | Do |
| --- | --- | --- |
| above 600 | batches land | nothing; top the batcher up when the runway warning shows |
| 100 to 600 | no batch for hours | fund the batcher now (`make fund-roles CHAIN=<name> ROLES="batcher=<eth>"`, or from the owner's wallet); it resumes by itself and the margin recovers within minutes |
| under 100 | the window has expired or is about to | section 10.4, in its order; the batcher is not funded first |

To stop spending at once, whatever the reason: `make batcher-stop-a CHAIN=<name> PROFILE=<name>`.
Nothing is sent until `make batcher-a` starts it again; the margin above keeps falling
meanwhile, 5 L1 blocks a minute.

### 10.4 After a sequencing window has expired

The state, as `make status-a` and `make status-b` show it: a margin near zero or below, the
latest block twelve hours old, on host B the unsafe head equal to the safe head.

Funding the batcher as it stands does not help and costs. Its next span batch starts at the
block after the safe head, whose L1 origin sits at the edge of the window; by the time the
batch is on L1 that origin is past the window, and a span batch whose first block is too late
is dropped whole (`op-node/rollup/derive/batches.go` of the pinned release: "batch was
included too late, sequence window expired"). The batcher then starts again from the new safe
head, with the same result: a transaction each time, and no progress.

The upstream procedure is the "Sequencer Window Expiry" section of op-node's README at the
release pinned in `versions.lock`: put the sequencer in recover mode, in which it leaves its
transaction pool aside and builds the blocks a verifier derives by itself; give the batcher
singular batches, which are judged one by one, so that the ones that are too late are skipped
and the rest count; and switch recover mode off when the safe head's L1 origin is near the L1
head again. Steps 2, 3 and 7 below are that procedure. Step 6 is this repository's: once the
safe head is off the edge, span batches are valid again and carry two hours of empty blocks
in about 26,000 gas. A singular batch carries its block's parent hash, which does not
compress: by estimate 47 bytes a block, so 120 kB and 4.8 million gas for 85 minutes of chain.
Staying with singular batches to the end is upstream's way and works; by the same estimate it
costs about 40 million gas instead of 5 to 10. These were estimates; what Finchain mainnet
measured on 2026-12-04 follows the table.

The first batch of the recovery is the large one, so the moment matters: at a base fee of
0.4 gwei it is about 0.002 ETH, at 6.5 gwei 0.03. The batcher is given a small amount, which
also bounds what a mistake can cost, but not less than its first transaction asks: the
transaction manager sends only when the account holds the gas limit times the fee cap, and
the first singular batch of 2026-12-04 had a gas limit of 6,433,880 and a fee cap of 3.14 gwei
at a base fee of 1.65 gwei, 0.0202 ETH, where the batcher held 0.020066.

| Step | On | Command | Expect | Stop when |
| --- | --- | --- | --- | --- |
| 0 | A, B | `make status-a`, `make status-b` (with `CHAIN` and `PROFILE`), twice, a minute apart | the state above on both; the safe heads advance about 30 blocks a minute, the same on A and B; the L1 base fee printed by A at or under 1 gwei | a safe head that does not move, or A and B a long way apart: read `make logs-a SVC=op-node` first. A base fee above 1 gwei: wait for a cheaper hour |
| 1 | A, B | section 10.2 without its `make batcher-a` line | the proposer and the challenger recreated with the floor; the batcher's file written | - |
| 2 | A | `make batcher-a CHAIN=<name> PROFILE=<name> BATCH_TYPE=0` | the status names batch type 0 and the profile's duration; the batcher has no funds and sends nothing | the batcher holds more than dust: `make batcher-stop-a` first, then this step |
| 3 | A | `make recover-mode-a CHAIN=<name> ON=true` | the unsafe head runs ahead of the safe head, to a gap of about 3600 | an RPC error: nothing was changed; the admin API is on op-node's private port |
| 4 | A | `make fund-roles CHAIN=<name> ROLES="batcher=0.03"`, or the same amount from the owner's wallet | within minutes batcher transactions of up to 120 kB at the batch inbox | the batcher's log says "unable to publish transaction": its balance is under the transaction's gas limit times its fee cap (below); send the difference |
| 5 | A | `make status-a` every minute | the safe head jumps by about 2,500 blocks a transaction; the margin grows from zero | ten minutes without a change while the batcher's balance falls: `make batcher-stop-a`, and read `make logs-a SVC=op-batcher` and `SVC=op-node` |
| 6 | A | the moment the margin reaches 300: `make batcher-a CHAIN=<name> PROFILE=<name>` | batch type 1; small transactions one after another, the safe head two hours further with each, until the latest block is seconds old | the margin not growing for ten minutes: back to step 2's command and stay with singular batches until step 7 |
| 7 | A | when the latest block is seconds old and the margin above 3000: `make recover-mode-a CHAIN=<name> ON=false` | the sequencer takes transactions again; a batch about every hour | - |
| 8 | A, B | `make status-a`, `make status-b`, `make compare` at `safe` | the same block at `safe`, the public RPC's latest block seconds old; B's unsafe head with A's, or, on a chain without execution-client peering, at B's safe head until the next batch (below) | - |

What the run on Finchain mainnet showed (2026-12-03 to 2026-12-05, `docs/mainnet.md` section 5):

- While the chain was derived without its batcher, host A's op-reth was killed 25 times in a
  day (exit 137) on deep reorganisations; from the hour recover mode was switched on it did not
  restart again. Step 3 is therefore not to be postponed once the state above is seen.
- The transfer of step 4 from the deployer waited without a receipt: the L1 endpoint had
  suggested a priority fee of 100,000 wei. It was replaced at the same nonce with 0.05 gwei.
  `make fund-roles` now pays at least 0.05 gwei and prints the replacement command when no
  receipt comes.
- Singular batches cost about 0.0006 ETH a minute. The switch of step 6 came at a margin of 365
  instead of 300, and the minutes between cost about 0.008 ETH. The whole recovery cost about
  0.034 ETH.
- The blocks the sequencer built while catching up carried past timestamps, and op-node refuses
  gossiped blocks more than 60 seconds old: host B did not receive blocks 695672 to 695900 and
  its unsafe head stood at its safe head until the next batch brought them from L1. With the
  execution-client peering of `docs/networking.md` B's op-reth fetches such blocks from A's.

While the recovery runs the status prints its warnings about the unsafe-safe gap and the age
of the latest block; they describe the state being repaired. Recover mode lives in the
running op-node and a restart of op-node switches it off; nothing in the steps restarts
op-node or the execution client. Transactions that users sent between the last batch and the
recovery were never part of the chain and are sent again.
