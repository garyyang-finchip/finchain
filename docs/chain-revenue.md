# Chain revenue and cost reconciliation (ECO-2)

Status: **built; first run on the mainnet on 2026-12-10, every figure read and nothing pending
(section 7).** Item ECO-2 of the node-economics round of 2026-12-10
(finchain-pouw `docs/decisions.md` section 43): before any "chain revenue" enters the Tokenomics,
read what Finchain 8454 itself says about money, at one finalized block of each layer, and write
it down beside the calls that produced it. `scripts/chain-revenue.sh` is the reader; this page
says what it reads, how the figures are kept apart, and what the deployment files lead one to
expect before the first run. Nothing here changes a recipient, a permission or a fee parameter;
no key file is opened; nothing is sent.

## 1. Where the money goes: the flow of funds

```
                 L2 users (and the chain's own deposits)
                              |
                 pay gas on each L2 transaction: execution gas x base fee + priority fee,
                 plus the L1 data fee, plus the operator fee (zero on this chain)
                              |
        +---------------------+----------------------+----------------------+
        |                     |                      |                      |
  BaseFeeVault         SequencerFeeVault        L1FeeVault          OperatorFeeVault
  0x4200..0019         0x4200..0011             0x4200..001a          0x4200..001b
  (the base fee:       (the priority fee)       (the L1 data fee)     (nothing: scalars 0)
   not burned)
        |                     |                      |                      |
        +---------------------+----------+-----------+----------------------+
                                         |
                   withdraw() by anyone, only once a vault holds minWithdrawalAmount;
                   pays the recipient on the withdrawal network
                                         |
                              the owner's account, on L2 (genesis configuration)

  Verifier nodes B, C, D ....... receive nothing from any of this: they are not in the flow

  The owner / the deployer ---- ETH on L1 (capital) ---> batcher   -- spent on L1 gas: batches to the inbox
                                                     ---> proposer  -- bonds locked per game, back as credit
                                                     ---> challenger - spent on L1 gas: resolve, claim, moves
```

Two things the chart makes plain. The L2's fee revenue, whatever it is, lands in four contracts
on L2 and goes nowhere until one of them holds the withdrawal minimum; it does not pay the
batcher, which spends the owner's ETH on L1. And no node but the sequencer's host is on either
path: a verifier node's cost is borne by whoever runs it.

## 2. What is read, and at which block

The script pins one block on each layer - the L2's `finalized` block and the L1's `finalized`
block - and reads everything at those two, so that a second run at the same blocks gives the same
figures. The record names both blocks by number, hash and time.

| Read | Where | Calls | What it gives |
| --- | --- | --- | --- |
| The four fee vaults | L2 | `recipient()`, `minWithdrawalAmount()`, `withdrawalNetwork()`, `totalProcessed()`, `eth_getBalance`, `version()` | collected = balance + paid out; who is paid, where, and from what balance; whether a withdrawal is possible now |
| The fee parameters in force | L2 `L1Block` | `baseFeeScalar()`, `blobBaseFeeScalar()`, `operatorFeeScalar()`, `operatorFeeConstant()`, `basefee()`, `blobBaseFee()`, `number()` | how the L1 data fee and the operator fee are computed; the L1 origin and L1 prices the L2 block saw |
| The same, as set | L1 `SystemConfig` | `owner()`, `batcherHash()`, `unsafeBlockSigner()`, `gasLimit()`, `basefeeScalar()`, `blobbasefeeScalar()`, `operatorFeeScalar()`, `operatorFeeConstant()` | who can change them, and that L1 and L2 agree |
| The L2 block itself | L2 | `eth_getBlockByNumber` | base fee, gas used, transactions: a quiet chain is one deposit transaction a block |
| The roles | L1 and L2 | `eth_getBalance`, `eth_getTransactionCount` | balances, and how many L1 transactions each role has sent - the batcher's count is its number of batches |
| The games and bonds | L1 | `respectedGameType()`, `gameCount()`, `initBonds()`, `gameAtIndex()`, `status()`, `credit(proposer)` | bonds in flight, credit on its way back, games by status |
| The funding ledger | L1 | `eth_getTransactionByHash`, `eth_getTransactionReceipt` for each listed hash | each transfer that funded a role, verified: to the role, succeeded, before the pinned block |

From these it computes, per role, spend = funding - balance - (for the proposer) bonds in flight
and unclaimed credit, and the batcher's average per transaction; and the reconciliation of the
L1 data fee collected on L2 against what the batcher paid on L1.

## 3. What is kept apart

| Apart | Why |
| --- | --- |
| Collected and withdrawable | a vault's `collectedWei` is everything it ever received; `balanceWei` is what it holds; `withdrawable` is true only at the minimum, and nothing is income until withdrawn and received |
| Estimated and received | `docs/funding-model.md` estimates; this page records only what the chain holds at the pinned blocks |
| Fees consumed and bonds returned | the batcher's and the challenger's ETH is spent; the proposer's bonds come back as credit and are capital, listed under `heldAsBondsAndCreditWei`, never under spend |
| Capital and revenue | a transfer from the owner or the deployer to a role is capital; it appears in the ledger as funding, never as income of anything |
| Test network and customers | the mainnet's figures are the mainnet's; Finchain Sepolia's are read the same way under `CHAIN=sepolia` and compared to nothing here |
| Read and pending | a figure the endpoint did not give is listed under `pendingAudit` and is never taken as zero |

## 4. The funding ledger

The chain does not say who funded a role: a balance is the result of transfers in and gas out,
and a public endpoint has no index of an account's transfers. So `chain/mainnet/funding.json`
lists the transfers, by hash, that funded the batcher, the proposer and the challenger, and the
script verifies each on L1 - that it paid that role, succeeded, and is not after the pinned block
- before it counts it. A role's spend is computed only when every transfer listed for it is
valid; a role with none listed, or one listed wrongly, stays pending. A transfer's outcome comes
from its receipt when the endpoint serves one. Public endpoints prune old receipts and answer
null for them - on the first run, 2026-12-10, the L1 endpoint served none for the transfers of
2026-11-18 to 2026-11-21 - so with no receipt a mined transaction with no input to an account
with no code is counted as a plain transfer, which once mined cannot fail, and the record says the
outcome was inferred; a receipt that says failed, or a transaction that is not a plain transfer,
leaves the role pending. The file's shape is
`chain/funding.example.json`:

```
{ "transfers": [ { "role": "batcher", "tx": "0x...", "note": "deployer seed, 2026-11-18" } ] }
```

`chain/mainnet/funding.json` is filled in: on 2026-12-10 every top-level transfer to the three
roles on Ethereum mainnet was read from a public explorer's list of each role's incoming
transactions, up to L1 block 26596114 - ten transfers in all, each with its hash:

| Role | Transfers | Total |
| --- | --- | --- |
| batcher | 0.1 ETH from the deployer (2026-11-18); 0.2005 ETH from the owner (2026-11-19); 0.02 ETH from the deployer, 0.02 ETH from `0x0377...DC72` and 0.05 ETH from `0xb772...ADa7` (2026-12-04); two unsolicited transfers of dust from unknown addresses (0.000012 ETH on 2026-11-21, 0.0000082 ETH on 2026-12-10) | 0.390520172778284537 ETH |
| proposer | 0.15 ETH from the deployer (2026-11-18); 1.0505 ETH from the owner (2026-11-19) | 1.2005 ETH |
| challenger | 0.1005 ETH from the owner (2026-11-19) | 0.1005 ETH |

Two things the explorer showed that the records did not say. The two top-ups of 2026-12-04 that
`docs/mainnet.md` section 5 records as the owner's came from two other accounts, `0x0377...DC72`
and `0xb772...ADa7`; the ledger names the senders as the chain has them. And the batcher has
received dust twice from addresses that have nothing to do with the chain - the pattern of
address poisoning, which plants a look-alike address in an account's history in the hope that
someone copies it from there; no address is ever to be copied from a role's transaction history.
The dust is counted because it is an inflow; it is a few millionths of an ETH. The challenger was
not seeded by the deployer: its only funding is the owner's transfer.

A transfer left out makes that role's spend read too low; the ledger is complete when the sum of
its transfers to a role, less the role's balance and what it holds in bonds, is the role's spend
and nothing else. The owner reads the hashes from his wallet's history or an L1 explorer; the
script does not.

## 5. Running it

On host B (E05), whose `node-b/.env.mainnet` names an L1 endpoint, or anywhere with one:

```
cd ~/finchip/finch/finchain && git pull --ff-only
CHAIN=mainnet make chain-revenue
```

`make chain-revenue` takes `L2_RPC=...` and `L1_RPC_URL=...` to override the endpoints and
`GAMES=all|none|<n>` to bound the game reads; the proposer's spend needs `all`. About a hundred
calls go to each endpoint, with retries on a dropped answer; the record is
`manifests/evidence/chain-revenue-8454-<date>.json`, named on the last line, and comes back by
`cat`. Exit status 3 means something is pending audit, which the record lists; the figures that
were read are still in it. Run with `CHAIN=sepolia` it reads Finchain Sepolia the same way.

## 6. What the deployment files lead one to expect

Read from `chain/mainnet/deployer/intent.toml`, `chain/mainnet/out/rollup.json` and the genesis
allocation, before any run; each is an expectation the run confirms or corrects, not a finding.

- Every vault's recipient is the owner's account `0xF8D8846e505E5478C60B57182D39f61b066cA8E2`,
  the withdrawal network is L2, and the minimum withdrawal is 10 ETH (genesis storage of each
  vault proxy). Nothing is withdrawable until a vault holds 10 ETH.
- The operator fee scalar and constant are zero (`operatorFeeParams` all zero): the
  OperatorFeeVault collects nothing, and the fourth vault exists only because every fork up to
  Jovian is active from genesis.
- The L1 data fee uses the Ecotone form with `baseFeeScalar` 1368 and `blobBaseFeeScalar`
  801,949 (the `scalar` of the rollup config, version 1), so every L2 transaction pays an L1 data
  fee into the L1FeeVault even while the batcher posts calldata rather than blobs.
- A quiet chain's L2 base fee decays toward the minimum, which is 0; with one deposit
  transaction a block and a priority fee of nothing, the base and sequencer vaults collect
  little. The chain's fee revenue is expected small against the batcher's spend, which
  `docs/mainnet.md` section 5 puts at about 0.3 ETH to 2026-11-30 and `docs/funding-model.md`
  at 0.0003 to 0.0045 ETH a day since the profile of 2026-12-03.
- The proposer holds about ten games' bonds of 0.08 ETH in flight at any time
  (`profiles/mainnet.env`); its balance alone understates what it has.

## 7. The first run, 2026-12-10

Run by the owner on host B at 06:08Z:
`manifests/evidence/chain-revenue-8454-20261210T060812Z.json`, SHA-256
`25356fbdd2a966874646ce8804214735ac1bc6c024720edd925cdb758e1b387d`, pinned at L2 block 928345
(05:04:25Z) and L1 block 26597808 (05:49:11Z), 21.5 days after the L2's genesis; nothing pending,
the ten funding transfers verified - four by their receipts, six by inference, the endpoint
serving no receipt older than about two weeks. Section 6's expectations hold, each one.

| What | Read or computed | ETH |
| --- | --- | --- |
| SequencerFeeVault, collected (priority fees) | 30,356,406,097,286 wei | 0.0000304 |
| BaseFeeVault, collected (base fees; the L2 base fee was 251 wei) | 7,643,876,692 wei | 0.0000000076 |
| L1FeeVault, collected (L1 data fees) | 8,302,733,460,761 wei | 0.0000083 |
| OperatorFeeVault, collected | 0 | 0 |
| **The chain's fee revenue, collected, none withdrawable** | 38,666,783,434,739 wei | **0.0000387** |
| Batcher, spent on L1: funding 0.390520 less balance 0.039860 | 9,271 transactions, 0.0000378 ETH each on average | 0.350660 |
| Proposer, spent on L1: funding 1.2005 less balance 0.307234 less 0.88 held (four bonds in flight, seven credits unclaimed) | 23 transactions, one game each | 0.013266 |
| Challenger, spent on L1: funding 0.1005 less balance 0.093489 | 66 transactions | 0.007011 |
| **The chain's L1 operating spend** | | **0.370937** |

The chain's fee revenue is about 0.0104 percent of its L1 operating spend: the chain runs on the
owner's capital. The L1 data fee its users paid covers 0.002368 percent of what the batcher paid to
publish their data - at an L1 base fee near 0.06 gwei and the scalars of section 6, an L2
transaction's data fee is a fraction of what one batch costs, and most batches carry the chain's
own deposit-only blocks. Every vault pays the owner on L2 at 10 ETH, which this revenue would take
thousands of years to reach. The record writes the coverage as "0 percent", the floor of 0.002368;
`scripts/chain-revenue.sh` now gives four significant figures. The deployment's own cost, 0.012082
ETH, and the hosts' costs are outside these figures.

What one run cannot give is the rate since the batch cadence of 2026-12-03: the batcher's spend
here includes the twelve days at the old cadence. A second run some days later gives the
difference of two records, which is the measured daily cost; `docs/funding-model.md` keeps its
estimates until then.

## 8. What this page does not do

It does not change the vault recipients, the withdrawal minimum, the fee scalars or any
permission; it recommends none of those changes, which are the owner's and are listed in
`docs/key-inventory.md` as his key's powers. It does not count the hosts' own costs - the Mac
mini, E05's instance, the endpoints' quotas - which are operating costs outside the chain and go
into the economic reports of finchain-pouw. It does not say what the fee revenue should be used
for. And it is not an income statement: it is the chain's side of one, read at two blocks.
