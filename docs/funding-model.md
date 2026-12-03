# Funding model (Sepolia ETH)

Four separate needs. They are budgeted, funded and reported separately; "2-3 ETH for a
testnet" (the figure in the OP Stack tutorial) covers at most the first two and must not be
read as covering bonds. `make funding-table PROFILE=<steady|demo|lowcost>` prints the live
table from the parameters below and the current gas price. Section 5 is the one running cost
that is not paid in ETH: L1 RPC capacity for the resident challenger.

## 1. L1 contract deployment (one-off)

With a standard intent the deployment is one transaction to the OP Contracts Manager
(`deploy()`), which creates the chain's proxies, the per-chain dispute game implementation
and their storage. Cost = gas used x gas price at the time. On Sepolia under EIP-8037
(Glamsterdam, `docs/versions.md`) the live estimate is about 56M gas in total, of which
about 9M is execution gas and the rest state gas for the new contracts and slots; at 1 gwei
that is 0.056 ETH, at 20 gwei 1.1 ETH. `EST_DEPLOY_GAS` in `.env` holds the planning figure;
`chain/out/deployment.json` records the actual gas and `deployerSpentEth` after the run.
The deployer must hold gas limit x fee cap when the transaction is sent (the node refuses it
otherwise); the unused part of the gas limit is refunded. If a live-mode `apply` runs dry
midway, top the deployer up and re-run it: the tool resumes from `state.json`.

## 2. Daily operations

| Role | Transactions | Notes |
| --- | --- | --- |
| batcher | one per channel on a quiet chain: 86400 / (12 s x (`BATCHER_MAX_CHANNEL_DURATION` - 5)) per day | steady and demo (15 blocks): ~720/day; lowcost and mainnet (300 blocks): ~24/day. Busy periods add transactions. |
| proposer | 24 h / `PROPOSER_INTERVAL` game creations per day | steady and lowcost (6 h): 4/day; demo (1 h): 24/day |
| challenger | resolve + claim per game, plus any counter-moves | permissioned games with no adversary: a few transactions per game |

Gas per transaction is measured after M1 (`EST_*_GAS` placeholders in `.env`). Under
EIP-8037 every transaction that creates state pays the higher state-gas prices: a game
creation deploys a clone proxy (new account 183,600 plus code and slots) and is expected
around 1M gas rather than the pre-Glamsterdam 600K; batcher calldata pays the EIP-7976
floor cost (about 1.5x the previous floor). The placeholders are set on the high side until
measured.

Measured on mainnet, 2026-11-18 to 2026-11-30 (`docs/mainnet.md` section 5), and corrected
here on 2026-12-03. Until then this section counted one batcher transaction per
`BATCHER_MAX_CHANNEL_DURATION` L1 blocks, 480 a day at 15. The batcher counts a channel from
the L1 origin of the last channel it submitted, which trails the L1 head by the sequencer's
confirmation depth, so 15 blocks give a transaction every 10: about 8,890 in twelve days, 740
a day, and about one every two minutes on Finchain Sepolia too. On a quiet chain a batcher
transaction is 120 to 150 bytes of calldata and 25,400 to 26,200 gas, of which 21,000 is the
transaction itself: the
spend is the number of transactions, not the data. Its price was the base fee, 0.27 to 0.42
gwei on 2026-11-30, plus a priority fee of 1 gwei - the least the OP Stack's transaction
manager offers unless told otherwise, and three quarters of what was paid. That is 0.025 ETH
a day and 9 ETH a year for a chain without a user. The proposer's game creation is about
530,000 gas, 0.0006 to 0.0007 ETH a day at that price; the challenger used 0.0054 ETH in its
first fourteen days.

Three settings decide the batcher's spend, in this order (`docs/runbook.md` section 10):
the channel duration (the number of transactions), the priority-fee floor (`make fee-tuning-*`),
and the L1 base fee of the moment, which no setting controls and which moved between 0.3 and
7 gwei within the first days of December 2026. With mainnet's profile of 2026-12-03 - 300
blocks, a floor of 0.05 gwei - the estimate is 24 transactions of about 28,000 gas a day:
0.0003 ETH a day at a base fee of 0.35 gwei, 0.0007 at 1 gwei, 0.0045 at 6.5 gwei. These are
estimates until a week has been measured; `make status-a` prints the figure for the cadence
that runs and the price of the moment, and how many days the balance lasts. `make
funding-table` counts the transactions the same way since 2026-12-03 and takes the gas of one
from `EST_BATCHER_GAS_PER_TX` in `.env.<chain>`, a placeholder until it is set to the
measurement (28,000 covers a quiet chain).

The batcher's ETH is spent. It is the one hot role whose balance does not come back, and the
one whose emptiness stops the chain: without batches the safe head stands still, and after one
sequencing window (3600 L1 blocks, 12 hours) every node derives the chain without the batcher
(`docs/runbook.md` 10.4). It is funded in small amounts against the runway, not held as a float.

## 3. Bonds

### 3a. Initial bonds in flight

Each game creation pays `initBonds[gameType]` (standard configuration: 0.08 ETH). On the
uncontested path the bond returns to the proposer after three waits: the game resolves after its
max clock duration (3.5 days); `claimCredit` can close it and unlock the credit in DelayedWETH
only once the game is past the dispute game finality delay (3.5 days); a second `claimCredit`
pays it after the DelayedWETH delay (3.5 days). On both Finchain deployments the three are 302400
s each (`manifests/onchain-mainnet-26443627.json`; `DelayedWETH.delay()` read again in
`manifests/evidence/games-20261126T131704Z.json`), so the cycle is about 10.5 days plus the time
the services take to act; mainnet's game 0 took 10.50 days from creation to payability and was
paid 36 s after that by host B's challenger
(`manifests/evidence/games-20261129T082015Z.json`). Until 2026-11-28 this section named a 7-day
DelayedWETH delay and no finality delay, and on that day a 7-day cycle; the total of 10.5 days was
right, the parts were not, and the 7-day figure is withdrawn.

Rolling occupancy = proposals per day x recovery days x initial bond. Examples at 0.08 ETH
and 10.5 days recovery: hourly proposals -> 252 games x 0.08 = 20.16 ETH; 6-hourly -> 42 games
x 0.08 = 3.36 ETH; daily -> 10.5 games x 0.08 = 0.84 ETH on average (10 or 11 games, 0.80 or
0.88 ETH, at any one time).
These are liquidity requirements, not consumption, but they must exist.

Testnet options, each recorded in the manifest when used: lower `PROPOSER_INTERVAL`
frequency (lowcost profile), set the initial bond lower or to zero through the DGF owner
(`make set-init-bond`), shorten the game clock or WETH delay via deploy overrides at
deployment. Setting the initial bond to zero changes only game creation; the per-move
bonds below are unaffected.

#Mainnet (chain id 8454, since 2026-11-18): the respected type's initial bond is the standard
0.08 ETH, the bond cycle about 10.5 days, the proposal cadence one a day
(`profiles/mainnet.env`), so about 10.5 games and 0.84 ETH are in flight at steady state; the
proposer's standing float is 1.2 ETH and the challenger's 0.1 ETH (`docs/mainnet.md`,
decisions 2 and 7). The batcher's 0.3 ETH, named beside them as a float until 2026-12-03, was
a budget, and at the cadence of the time one of twelve days (section 2; decision 10). On
2026-12-03 the proposer held 0.31 ETH with eleven games in flight, 0.88 ETH: the float as
planned, in balance, each day one bond out and one back. A bond comes back only when someone calls
`claimCredit(proposer)` on the resolved game after the delay; op-proposer never does, and
op-challenger's bond claimer claims only for its own account unless told otherwise. On host B's
mainnet stack the claimer is given the proposer as an additional claimant
(`OP_CHALLENGER_ADDITIONAL_BOND_CLAIMANTS` in
`node-b/secrets.mainnet/op-challenger-extra.env`), so the float revolves on its own; without it
the bonds sit in DelayedWETH as credit until claimed by hand. The bond float is operating
capital, not spend: what the chain consumes is gas (deployment 0.012 ETH; the three services
0.026 ETH a day as measured until 2026-11-30, nearly all of it the batcher, against the
0.015-0.02 this line gave before; section 2 has the measurement and the estimate after the
revision), and the float returns in full once
the chain stops proposing and its last game has resolved and matured.

### 3b. Full dispute path

Every move inside a dispute posts `getRequiredBond(position)`, which grows with depth. The
OP Stack documentation gives, for standard parameters, a worst-case liquidity need of about
315.6 ETH for one side walking a maximum-depth path. Measured on the isolated devnet during
the M4 drill (K3, 2026-11-16, `manifests/evidence/devnet-dispute-854220-20261116T161502Z.json`;
the schedule depends on the max game depth, 73 on the devnet as on Finchain Sepolia): 0.088 ETH
at depth 1, 1.33 ETH at depth 31, 60 ETH at depth 73; the honest side of one full-depth game
posted 36 claims and had 329.9 ETH locked until resolution, the attacker 37 claims and 361.3
ETH; at resolution every bond of the game, 691.15 ETH, was credited to the honest challenger.
The full path is not budgeted on public Sepolia in v0.1.

## 4. ETH deposited into L2

The public testnet mints nothing at genesis. ETH for the deployer of the covenant World,
the treasury, the faucet and users enters through `OptimismPortal`
(`make deposit AMOUNT=...`). This line is sized by what the World deployment, FOGA cells
and the faucet need on L2 (`PLANNED_L2_DEPOSIT_ETH`).

## 5. L1 RPC capacity (not ETH)

The resident challenger on host B runs an update cycle on every L1 head it sees (one per L1
block, 12 s, at the upstream defaults). A cycle re-reads the whole game list inside its window
(`--game-window`, 28 days upstream) and, for every game in it, the bond claimer's reads - credit
and status, whether the game is closed, and a `closeGame()` simulation until it is closed,
about five `eth_call` per game whether the game is resolved or not - plus about ten per game in
progress (claims, status, credit, the challenged-block flag). With 48 hourly games on
2026-11-13 that was roughly 50 requests per second against the free public endpoint host B
shared with op-node; the endpoint answered a steady 1,400-1,600 `429 Too Many Requests` per
hour through the day, and even the L1 head poll was hit. On 2026-11-18, with 72 games in the
window and four a day being added, 66 cycles an hour still failed on the same endpoint. Every
failure is retried on the next cycle, so the service kept tracking all games, but the volume
grows with the games in the window. Four measures follow. The `steady` profile creates four
games a day instead of 24, which cuts the games in flight (and the proposer's gas) to a sixth.
`--min-update-interval` (`CHALLENGER_MIN_UPDATE_INTERVAL`, node-b/.env, 60s since
v0.3.0-alpha.24) runs one cycle per minute of L1 time instead of one per block, a fifth of the
reads; a move, a resolution or a claim is at most a minute later than it could be, against
clocks of 3.5 days and a 3-hour clock extension. `--game-window` (`CHALLENGER_GAME_WINDOW`,
336h since the same version) tracks 14 days instead of 28. An uncontested game needs 10.5 days
of it (the 3.5-day clock, the 3.5-day finality delay, the 3.5-day DelayedWETH delay), which
leaves 3.5 days of margin; a game played out to both full chess clocks (7 days) needs the whole
14 days with the two delays and leaves no margin for the services' own delay. At four games a day
that is 56 games in the window at steady state instead of 112, and any older game's bond stays
claimable by hand. `CHALLENGER_L1_RPC_URL` gives the challenger an endpoint with a known
quota, separate from op-node's endpoint and from the ad hoc reads of `make games`; a metered
provider counts each call inside a batch, so size the plan from the figures above - the free
tiers of the metered providers checked on 2026-11-18 allow on the order of a million calls a
month (Alchemy: 30M compute units, 26 per `eth_call`), less than the challenger read in a day
at the upstream defaults, and a tier that is used up stops answering, which is worse than a
public endpoint that rate-limits; such a tier fits only after the two settings above and with
the usage watched. An operator's own L1 node removes the quota question and is the planning
assumption for mainnet (M5, `docs/mainnet.md` decision 3).

## Sources of Sepolia ETH

Priority: existing balances held by the operator; developer quotas from L1 providers;
public faucets (the Superchain faucet gives 0.05 ETH per claim). A purchase of testnet ETH
through a bridge service is not decided in v0.1; if it is considered later, availability,
rate and the actual requirement are checked at that time.

## Reporting

The funding table for the chosen profile, the measured deployment cost and the hot-role
balances (`make status-a`) are part of the M1 record.
