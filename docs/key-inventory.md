# Key inventory

Every key that can change the bridge or upgrade contracts, submit batches, sign unsafe blocks,
propose or challenge, or act as a PoUW steward, on Finchain Sepolia (85422) and Finchain mainnet
(8454): who holds it, where it lives, what it can do, how it is rotated and revoked, ranked by the
assets and parties its failure would reach. This is item PQ-2 of the post-quantum round that the
owner opened on 2026-12-05 (finchain-pouw `docs/decisions.md`, section 39): before any account can
move to another signature scheme, the keys that can change the rules have to be known.

It is built from addresses and configuration only; no key file was opened. The sources are the
deployment records (`chain/<chain>/deployer/intent.toml` and `state.json`, `chain/<chain>/out/`), the
on-chain snapshots (`manifests/onchain-12190350.json`, `manifests/onchain-mainnet-26443627.json`), the
ERC-8004 record of Finchain Sepolia (`chain/out/erc8004.json`) and finchain-pouw's deployment records.
The same list in machine form is `manifests/key-inventory.json`. `make key-inventory CHAIN=<name>`
reads every holder on chain at one L1 block and one L2 block, checks that each role of the chain's
deployment intent is held by a key of the list, and writes
`manifests/evidence/key-inventory-<chain>-<time>.json`; it exits 0 when everything is as recorded
and 2 on a difference.

## 1. Holders

| Rank | Key | Finchain mainnet (8454) | Finchain Sepolia (85422) | Custody |
| --- | --- | --- | --- | --- |
| 1 | owner: L1 ProxyAdmin, SystemConfig, DisputeGameFactory, L2 ProxyAdmin; on Sepolia also the ERC-8004 registries | `0xF8D8846e505E5478C60B57182D39f61b066cA8E2` | the same account | cold: the owner's own wallet, on neither host (`docs/mainnet.md`, decision 4) |
| 2 | proposer of game type 1 | `0x7c2b388303cEBAE84aD3448057e074f2b2A65bbB` | `0xde49748Ec95Ac4eAb9A12F3Bc7124A469b4073b6` | hot, host A: `node-a/secrets<suffix>/op-proposer.env` |
| 3 | challenger of game type 1 | `0xc666b76dAa39016bf4eeAa213deB58E612a92Dc7` | `0xD0236e0d768cC4456eeD2a5373FeB35413192e58` | hot, host B: `node-b/secrets<suffix>/op-challenger.env` |
| 4 | batcher | `0xaEBc426e48370992437956C3EFbA4A8572397968` | `0x7487f13d57e19D8CBEAC42fd1130b4311eB32157` | hot, host A: `node-a/secrets<suffix>/op-batcher.env` |
| 5 | unsafe-block signer | `0x4Ba4b8d96d4d2b27e8b76079Aa83bB992230E38D` | `0x6aa496d0B1E3fdbfd2083433F54eFEACbEa47c3f` | hot, host A: `node-a/secrets<suffix>/op-node.env` |
| 6 | PoUW steward | `0xb03a3e587c4122dFdBB04626cd91A12EA5499885`, policy `0xfFad3a00EA6848A297699334894BCD381be3a2c0` (phase 1, 2026-12-05) | `0xdC4f433282f00170610d80703b952A250B4cdF50`, policy `0x4706599ee07452A4d102139411dA5796D6D8940f` (R2b, R3, I1, I2); `0x6c3901B8865D97742166a88B953113D9418240AA`, policy `0x6681DC69737C434b774A89Bdcb6d5C0a6C900825` (R2, superseded) | hot, host E05: key files of finchain-pouw, outside its repository |
| 7 | deployer (no role) | `0xA562e36379c94880224D8005D003033e815FBe81` | `0xA199250F15DCE1399288F967f8652A882B1947e9` | hot, host A: `keys/<chain>/deployer.json` |
| 0 | guardian of the shared SuperchainConfig, not Finchain's | `0x09f7150D8c019BeF34450d6920f6B3608ceFdAf2` | `0x7a50f00e8D05b95F98fE38d8BeE366a7324dCf7E` | OP Stack governance |

`make keys` writes every role key of a chain to `keys/<chain>/` on host A (`keys/README.md`), and
`make secrets-a` and the host B bundle copy them into the services' files. On 2026-12-06 the file
names on host A (`ls keys/mainnet/ keys/`, no file opened) showed, for each chain: `batcher.json`,
`challenger.json`, `deployer.json`, `proposer.json` and `unsafe_block_signer.json`, host B's Engine
API secret and op-node identity beside host A's, and `addresses.env`; no `owner.json`, the owner's
key being outside both hosts. Every hot key has therefore a second copy on host A, the challenger's
included, which no service on host A reads. For Finchain mainnet `keys/mainnet/node-b-bundle.tar`
is still there as well: the bundle of host B's secrets, the challenger's key among them, which
`keys/README.md` says is deleted on both sides once it has been moved. Nothing in it is lost by
deleting it: `make bundle-b CHAIN=mainnet` writes it again from the files beside it.

## 2. What each key can do, and how it is changed

| Rank | Key | Can | Rotation | Revocation | Reaches |
| --- | --- | --- | --- | --- | --- |
| 1 | owner | upgrade every L1 proxy of the chain (OptimismPortal, the bridges, SystemConfig, DisputeGameFactory, AnchorStateRegistry, DelayedWETH); upgrade every L2 predeploy through the L2 ProxyAdmin, whose owner is this account itself on L2 (genesis), not an alias; set SystemConfig (the batcher, the unsafe-block signer, gas and fees); set the game implementations, their arguments and bonds; on Sepolia, upgrade the ERC-8004 registries | `transferOwnership` on each owned contract; one left out keeps the old owner | none below it: it is the root. Once its key is lost or forged, only a transfer signed by that key moves the roles; the shared guardian can pause the portal | every asset bridged to the chain and every rule of the chain |
| 2 | proposer | create games of type 1, each proposing an output root, against its bond | the owner sets new arguments for type 1 (`setImplementation(1, implementation, args)`); games already created keep theirs (`docs/governance.md`) | the same; until then the challenger answers a false proposal within its clock | withdrawals: a false output root left unchallenged can prove withdrawals of assets never deposited |
| 3 | challenger | counter claims in games of type 1; resolve games and claim bonds | as the proposer | as the proposer | the defence of withdrawals: down or forged, it lets a false proposal stand or contests true ones and delays withdrawals; it holds the bonds it wins |
| 4 | batcher | post the batches every node derives the chain from: the order and content of L2 blocks within the derivation rules | the owner sets the new batcher (`setBatcherHash`); from that L1 block only its batches count | the same | content and liveness: censor, reorder, halt the safe head; it cannot forge a user's signature; its own ETH is spent |
| 5 | unsafe-block signer | sign the blocks the sequencer gossips; every op-node accepts the signer SystemConfig names | the owner sets the new signer (`setUnsafeBlockSigner`) and host A's op-node gets its key | the same | users who act on the unsafe head; forged blocks are replaced once batches arrive |
| 6 | PoUW steward | admit an address or withdraw its admission, declare an operator, register a parameter version or a profile, bind a guard, each from a later epoch; pause and unpause recording at once | `transferStewardship(new)`, then `acceptStewardship()` by the new key | only through the steward itself: no owner above it; with the steward gone the versions in force keep running | who is admitted and the rules of later epochs of that ledger; it cannot edit a receipt, a status, a total or an allocation, and the ledger holds no funds |
| 7 | deployer | nothing on the chain's contracts; it pays `make fund-roles` and on Sepolia deployed the ERC-8004 registries before their ownership moved to the owner | not needed | not needed | the ETH it holds |
| 0 | shared guardian | pause the portals of the chains attached to its SuperchainConfig; set the respected game type of Finchain's AnchorStateRegistry (`docs/mainnet.md`, decision 6) | not Finchain's | not Finchain's; a standalone deployment would remove the dependency (`docs/governance.md`) | withdrawals of every bridged asset, by pause; not the chain's state |

Outside this list: FOGA's keys (the World deployer, the drill roles, the cells on E05 and E06), which
the FOGA repository inventories; node identities and local secrets (op-node p2p keys, op-reth node
keys, Engine API secrets), which carry no authority on chain; and the keys of parties to PoUW rounds,
each acting for itself, whose move to another scheme is the rehearsal PQ-3.

## 3. Which keys can change scheme without the OP Stack

All the keys above are secp256k1 keys today. Whether a role can be moved to an account with another
scheme depends on how the contract or the node checks it:

| Key | Checked as | Can move to a contract account, and so to another scheme, by this project alone |
| --- | --- | --- |
| owner | `msg.sender` against an `owner()` | yes: the owner can be a Safe or another contract account (decision 4 plans the Safe); its signers' scheme is then the account's |
| challenger | `msg.sender` against the game's challenger | yes, with new arguments for type 1 |
| PoUW steward | `msg.sender` against `steward()` | yes, through `transferStewardship` |
| proposer | the transaction's origin (`tx.origin`) when the game is created | no: it has to be an externally owned account, whose scheme is Ethereum's |
| batcher | the sender of the L1 transaction that carries the batch | no: the derivation rules of the OP Stack decide |
| unsafe-block signer | a secp256k1 signature over the gossiped block, verified by every op-node | no: a network upgrade of the OP Stack decides |

A contract account on Ethereum is still driven by transactions that Ethereum authorizes; the end of
that dependency is Ethereum's (finchain-pouw `docs/decisions.md` 39.2).

## 4. Status

Read back on both chains on 2026-12-05 at 16:56 UTC, from host B, with `make key-inventory`:

| Chain | L1 block | L2 block | Reads | Roles of `intent.toml` | Record |
| --- | --- | --- | --- | --- | --- |
| mainnet (8454) | 26565238 | 732924 | 11, all as recorded | 7 of 7 covered, same holders | `manifests/evidence/key-inventory-mainnet-20261205T165634Z.json` |
| Sepolia (85422) | 12277018 | 1036819 | 14, all as recorded | 7 of 7 covered, same holders | `manifests/evidence/key-inventory-sepolia-20261205T165641Z.json` |

Both records name the inventory file by its SHA-256 (`111ae18b...36e0`) and each chain's intent by
its own. The copies in `keys/<chain>/` were confirmed on host A by file name the same night
(section 1). The condition of PQ-2 - the list complete against the deployment records of both
chains - is met; the acceptance is the owner's.
