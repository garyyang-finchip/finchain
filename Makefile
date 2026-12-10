SHELL := /bin/bash
.DEFAULT_GOAL := help

ROOT    := $(abspath $(dir $(lastword $(MAKEFILE_LIST))))
PROFILE ?= steady
DEPLOY_MODE ?= auto

# CHAIN selects the deployment (docs/runbook.md section 9). Finchain Sepolia keeps the original layout; a second
# chain lives in chain/<name>/ with .env.<name>, node-*/.env.<name>, keys/<name>/, node-*/secrets.<name>/ and the
# compose projects finchain-<name>-a / -b, so that one host runs both without sharing a file, a volume or a port.
CHAIN ?= sepolia
export CHAIN
ifeq ($(CHAIN),sepolia)
CHAIN_DIR := $(ROOT)/chain
SUFFIX    :=
KEYS_DIR  := $(ROOT)/keys
STACK     := finchain
else
CHAIN_DIR := $(ROOT)/chain/$(CHAIN)
SUFFIX    := .$(CHAIN)
KEYS_DIR  := $(ROOT)/keys/$(CHAIN)
STACK     := finchain-$(CHAIN)
endif

ENV_COMMON  := --env-file $(ROOT)/versions.lock --env-file $(ROOT)/profiles/$(PROFILE).env
# Caddy (80/443) runs once per host, in the first chain's stack; a second chain's host B stack starts without it.
B_SCALE     := $(if $(filter sepolia,$(CHAIN)),,--scale caddy=0)
COMPOSE_ENV := CHAIN_OUT=$(CHAIN_DIR)/out SECRETS_DIR=./secrets$(SUFFIX)
COMPOSE_A   := $(COMPOSE_ENV) docker compose -p $(STACK)-a -f $(ROOT)/node-a/docker-compose.yml $(ENV_COMMON) --env-file $(ROOT)/node-a/.env$(SUFFIX)
# KONA=1 adds the cannon-kona trace type to host B's challenger (node-b/docker-compose.kona.yml; M4 K4).
# A chain whose node-b/.env<suffix> sets B_RETH_P2P_BIND_IP also gets node-b/docker-compose.reth-p2p.yml: op-reth's
# devp2p port on host B's private address, for host A's op-reth to peer with (docs/networking.md). A chain that does
# not set it, Finchain Sepolia today, keeps the configuration it runs with.
RETH_P2P_B  := $(shell grep -sE '^B_RETH_P2P_BIND_IP=.+' $(ROOT)/node-b/.env$(SUFFIX))
COMPOSE_B   := $(COMPOSE_ENV) docker compose -p $(STACK)-b -f $(ROOT)/node-b/docker-compose.yml $(if $(KONA),-f $(ROOT)/node-b/docker-compose.kona.yml,) $(if $(RETH_P2P_B),-f $(ROOT)/node-b/docker-compose.reth-p2p.yml,) $(ENV_COMMON) --env-file $(ROOT)/node-b/.env$(SUFFIX)

.PHONY: help init-env preflight-a preflight-b op-deployer keys secrets-a secrets-b bundle-b install-bundle-b \
        chain-id-check l1-probe intent funding-table deploy-l1 deploy-l1-calldata export verify-onchain lock fund-roles \
        up-a down-a restart-a pull-a config-check-a serve-a logs-a up-b down-b restart-b logs-b status-a status-b peers-a peers-b \
        batcher-a batcher-stop-a proposer-a sequencer-a fee-tuning-a fee-tuning-b recover-mode-a \
        reth-p2p-b reth-enode-b reth-peer-a key-inventory \
        compare rebuild-b deposit set-init-bond deploy-8004 build-8004 l2-send verify-world \
        evm-acceptance verify-evm foga-isolation world-manifest fee-lines withdraw games k4-readiness k4-create-game kona-configs kona-check prestate kona-host run-trace l1-header devnet lint

help: ## List targets (every target takes CHAIN=<name>; the default is sepolia)
	@grep -E '^[a-zA-Z0-9_-]+:.*?## ' $(MAKEFILE_LIST) | awk 'BEGIN {FS = ":.*?## "}; {printf "  %-18s %s\n", $$1, $$2}'

init-env: ## Create the .env files of CHAIN from the examples (no overwrite)
	@for f in .env node-a/.env node-b/.env; do \
	  if [ ! -f $(ROOT)/$$f$(SUFFIX) ]; then cp $(ROOT)/$$f.example $(ROOT)/$$f$(SUFFIX) && echo "created $$f$(SUFFIX)"; else echo "exists  $$f$(SUFFIX)"; fi; done

preflight-a: ## Host A checks: tools, images for this CPU, L1 endpoints, flags
	@bash $(ROOT)/scripts/preflight.sh a
preflight-b: ## Host B checks
	@bash $(ROOT)/scripts/preflight.sh b

op-deployer: ## Download the op-deployer binary pinned in versions.lock
	@bash $(ROOT)/scripts/get-op-deployer.sh

keys: ## Generate role keys and node secrets into keys/ (keys/<chain>/ for a second chain; never committed)
	@bash $(ROOT)/scripts/gen-keys.sh
secrets-a: ## Assemble node-a/secrets from keys/
	@bash $(ROOT)/scripts/secrets.sh a
secrets-b: ## Assemble node-b/secrets from keys/ (when keys/ is on host B)
	@bash $(ROOT)/scripts/secrets.sh b
bundle-b: ## Pack host B secrets into keys/node-b-bundle.tar for a one-time move
	@bash $(ROOT)/scripts/secrets.sh bundle-b
install-bundle-b: ## On host B: unpack keys/node-b-bundle.tar into node-b/secrets
	@bash $(ROOT)/scripts/secrets.sh install-b $(KEYS_DIR)/node-b-bundle.tar

chain-id-check: ## Registry check for CHAIN_ID plus the manual check list
	@bash $(ROOT)/scripts/chain-id-check.sh

l1-probe: ## Test Sepolia RPC endpoints from this host (URLS="..." optional)
	@bash $(ROOT)/scripts/l1-probe.sh $(URLS)

intent: ## op-deployer init + Finchain overrides -> <chain dir>/deployer/intent.toml
	@bash $(ROOT)/scripts/render-intent.sh

funding-table: ## Itemised Sepolia ETH budget for PROFILE
	@PROFILE=$(PROFILE) bash $(ROOT)/scripts/funding-table.sh $(GAS_GWEI)

deploy-l1: ## Deploy the L1 contracts (spends ETH, asks for confirmation; DEPLOY_MODE=auto|live|calldata)
	@DEPLOY_MODE=$(DEPLOY_MODE) bash $(ROOT)/scripts/deploy-l1.sh
deploy-l1-calldata: ## op-deployer calldata + gas from the live node + cast send (EIP-8037 L1s)
	@bash $(ROOT)/scripts/deploy-l1-calldata.sh

fund-roles: ## Send ETH from the deployer key to the hot roles (ROLES="batcher=0.3 proposer=0.2 challenger=0.1")
	@bash $(ROOT)/scripts/fund-roles.sh $(ROLES)

export: ## Export genesis.json, rollup.json, L1 addresses, chain record
	@bash $(ROOT)/scripts/export-artifacts.sh

verify-onchain: ## Snapshot the live L1 configuration at a fixed block (BLOCK=... optional)
	@bash $(ROOT)/scripts/verify-onchain.sh $(BLOCK)

lock: ## Freeze versions.lock to image digests (after preflight on both hosts)
	@bash $(ROOT)/scripts/lock-images.sh

up-a: ## Start host A stack (PROFILE=steady|demo|lowcost, PROFILE=<chain> for a second chain; recreates only the services whose parameters changed)
	@: $(call need-profile)
	@$(COMPOSE_A) up -d
down-a: ## Stop host A stack (data kept)
	@$(COMPOSE_A) down
restart-a: ## Recreate host A containers with current env (e.g. after editing P2P_STATIC_PEERS)
	@: $(call need-profile)
	@$(COMPOSE_A) up -d --force-recreate
pull-a: ## Pull host A's images for CHAIN into the current Docker context; no container is touched
	@$(COMPOSE_A) pull
config-check-a: ## For each host A service: would up-a with this PROFILE start it as it runs now (same) or recreate it (DIFFERS)? Nothing is touched
	@$(COMPOSE_A) config --hash='*' | while read -r svc hash; do \
	  run=$$(docker inspect -f '{{index .Config.Labels "com.docker.compose.config-hash"}}' $(STACK)-a-$$svc-1 2>/dev/null || true); \
	  if [ -z "$$run" ]; then echo "  $$svc: no such container in this Docker context"; \
	  elif [ "$$run" = "$$hash" ]; then echo "  $$svc: same"; \
	  else echo "  $$svc: DIFFERS - up-a would recreate it"; fi; done
serve-a: ## With A_PUBLISH_IP set: publish host A's RPC and op-node RPC ports on its tailnet address with tailscale serve (OFF=1 removes them; docs/networking.md)
	@bash $(ROOT)/scripts/serve-a.sh $(if $(OFF),off,on)
# The targets below recreate one service or change the sequencer's mode. On a second chain they refuse to run
# with the Makefile's default profile: `make batcher-a CHAIN=mainnet` without PROFILE=mainnet would start the
# batcher with the steady profile's 15-block channels, thirty times the L1 spend (docs/runbook.md section 10).
need-profile = $(if $(filter sepolia,$(CHAIN)),,$(if $(filter command environment,$(firstword $(origin PROFILE))),,$(error CHAIN=$(CHAIN): give PROFILE=<name> with this target; the default, $(PROFILE), is Finchain Sepolia's)))
batcher-a: ## Recreate host A's op-batcher alone with PROFILE and its -extra.env; every other service keeps running (BATCH_TYPE=0: singular batches, only for the recovery of docs/runbook.md 10.4)
	@: $(call need-profile)
	@BATCHER_BATCH_TYPE=$(if $(BATCH_TYPE),$(BATCH_TYPE),1) $(COMPOSE_A) up -d --force-recreate --no-deps op-batcher
batcher-stop-a: ## Stop host A's op-batcher alone: no batch is sent and nothing is spent until make batcher-a starts it again (the safe head waits; mind the sequencing window)
	@$(COMPOSE_A) stop op-batcher
proposer-a: ## Recreate host A's op-proposer alone with PROFILE and its -extra.env; every other service keeps running
	@: $(call need-profile)
	@$(COMPOSE_A) up -d --force-recreate --no-deps op-proposer
sequencer-a: ## Recreate host A's op-node, the sequencer, alone with PROFILE (e.g. its SEQUENCER_MAX_SAFE_LAG); blocks pause while it restarts and recover mode ends; asks for confirmation (YES=1 skips)
	@: $(call need-profile)
	@if [ "$${YES:-0}" != 1 ]; then read -r -p "Recreate host A's op-node, the sequencer of CHAIN=$(CHAIN), with profile $(PROFILE)? Blocks pause while it restarts. [yes/NO] " a; [ "$$a" = yes ] || { echo "aborted; nothing was changed"; exit 1; }; fi
	@$(COMPOSE_A) up -d --force-recreate --no-deps op-node
fee-tuning-a: ## Write PROFILE's priority-fee floors into host A's op-batcher-extra.env and op-proposer-extra.env, and the batcher's base-fee cap (CAP=<gwei> for this run, CAP=0 lifts it; nothing is restarted)
	@: $(call need-profile)
	@PROFILE=$(PROFILE) BATCHER_CAP="$(CAP)" bash $(ROOT)/scripts/fee-tuning.sh a
fee-tuning-b: ## Write PROFILE's priority-fee floor into host B's op-challenger-extra.env (nothing is restarted)
	@: $(call need-profile)
	@PROFILE=$(PROFILE) bash $(ROOT)/scripts/fee-tuning.sh b
recover-mode-a: ## Sequencer recover mode on host A after an expired sequencing window: ON=true|false (docs/runbook.md 10.4; asks for confirmation)
	@bash $(ROOT)/scripts/recover-mode.sh $(if $(filter true,$(ON)),on,$(if $(filter false,$(ON)),off,$(error ON=true or ON=false)))
logs-a: ## Follow host A logs (SVC=op-node optional)
	@$(COMPOSE_A) logs -f --tail=200 $(SVC)

up-b: ## Start host B stack (a second chain starts without Caddy)
	@$(COMPOSE_B) up -d $(B_SCALE)
down-b: ## Stop host B stack (data kept)
	@$(COMPOSE_B) down
restart-b: ## Recreate host B containers with current env (SVC=op-challenger: that service alone, the others keep running)
	@$(COMPOSE_B) up -d --force-recreate $(if $(SVC),--no-deps $(SVC),$(B_SCALE))
reth-p2p-b: ## Recreate host B's op-reth alone with its devp2p port on B_RETH_P2P_BIND_IP (node-b/.env<suffix>); the public RPC pauses while it restarts (docs/networking.md)
	@: $(call need-profile)
	@$(if $(RETH_P2P_B),,$(error CHAIN=$(CHAIN): set B_RETH_P2P_BIND_IP (host B's private address) and B_RETH_P2P_PORT in node-b/.env$(SUFFIX) first))
	@$(COMPOSE_B) up -d --force-recreate --no-deps op-reth
reth-enode-b: ## On host B: print the enode of this chain's op-reth at B_RETH_P2P_BIND_IP:B_RETH_P2P_PORT, for make reth-peer-a (no key is printed)
	@bash $(ROOT)/scripts/reth-peer.sh enode-b
reth-peer-a: ## On host A: add host B's op-reth as a trusted peer of A's op-reth (ENODE=enode://...; without ENODE, the enodes recorded before) and wait for the connection
	@bash $(ROOT)/scripts/reth-peer.sh peer-a $(ENODE)
logs-b: ## Follow host B logs (SVC=op-challenger optional)
	@$(COMPOSE_B) logs -f --tail=200 $(SVC)

status-a: ## Heads, peers, balances on host A
	@bash $(ROOT)/scripts/status.sh a $(PROFILE)
status-b: ## Heads, peers, balances on host B
	@bash $(ROOT)/scripts/status.sh b $(PROFILE)
peers-a: ## Print host A peer id / multiaddr (PEER=... to connect)
	@bash $(ROOT)/scripts/peers.sh a $(PEER)
peers-b: ## Print host B peer id / multiaddr (PEER=... to connect)
	@bash $(ROOT)/scripts/peers.sh b $(PEER)

compare: ## Compare A and B at a height/tag: RPC_A=... RPC_B=... AT=finalized (NODE_A=... NODE_B=... op-node RPCs, each optional)
	@RPC_A="$(RPC_A)" RPC_B="$(RPC_B)" AT="$(AT)" NODE_A="$(NODE_A)" NODE_B="$(NODE_B)" bash $(ROOT)/scripts/compare-heads.sh
key-inventory: ## Read who holds each key with authority over CHAIN, on L1 and L2, against the deployment record and manifests/key-inventory.json (read-only; BLOCK=... optional)
	@bash $(ROOT)/scripts/key-inventory.sh $(BLOCK)
rebuild-b: ## On host B: wipe and rebuild from L1 only, then compare (TARGET=height REF=rpc)
	@bash $(ROOT)/scripts/rebuild-from-l1.sh $(TARGET) $(REF) $(PROFILE)
deposit: ## Bridge ETH into L2 via OptimismPortal: AMOUNT=0.5 ROLE=deployer L2_RPC=http://...
	@bash $(ROOT)/scripts/deposit.sh "$(AMOUNT)" "$(ROLE)" "$(L2_RPC)"
set-init-bond: ## DGF owner: set initial bond for a game type: TYPE=1 BOND=0
	@bash $(ROOT)/scripts/set-init-bond.sh $(TYPE) $(BOND)

evm-acceptance: ## M3-A: transfer, deploy, write, read through the public RPC (L2_RPC=https://rpc.finchain.one AMOUNT=0.05; RECEIPTS="tx tx tx" records sent transactions)
	@bash $(ROOT)/scripts/evm-acceptance.sh "$(L2_RPC)" "$(AMOUNT)"
verify-evm: ## M3-A on host B: re-read chain/out/evm-acceptance.json at a finalized block (RECORD=... L2_RPC=... AT=finalized)
	@bash $(ROOT)/scripts/verify-evm.sh "$(RECORD)" "$(L2_RPC)" "$(AT)"
foga-isolation: ## M3-B: run a FOGA package from the registry with finchain.one blocked (VERSION=1.0.7 FOGA_FOUNDRY_DIR=... SEPOLIA_RPC_URL=...)
	@bash $(ROOT)/scripts/foga-isolation-check.sh "$(VERSION)"
deploy-8004: ## Deploy the ERC-8004 identity root on L2 from the deployer key (L2_RPC=https://rpc.finchain.one)
	@bash $(ROOT)/scripts/deploy-8004.sh $(L2_RPC)
build-8004: ## Rebuild chain/contracts/erc8004 with solc 0.8.24 and compare the bytecode hashes
	@bash $(ROOT)/scripts/build-8004.sh
l2-send: ## Plain L2 transfer from a repository key: TO=0x... AMOUNT=0.3 ROLE=deployer L2_RPC=https://...
	@bash $(ROOT)/scripts/l2-send.sh "$(TO)" "$(AMOUNT)" "$(ROLE)" "$(L2_RPC)"
world-manifest: ## M3-C: covenantWorld section from a FOGA address book: BOOK=chain/world/<name>.json L2_RPC=... BUNDLE=<pkg>/artifacts/bundle.json REPORT=<verify report>
	@bash $(ROOT)/scripts/world-manifest.sh "$(BOOK)" "$(L2_RPC)" "$(BUNDLE)" "$(REPORT)"
verify-world: ## M3-C: check a covenantWorld section against chain code at a block: SECTION=path L2_RPC=... AT=finalized
	@bash $(ROOT)/scripts/verify-world.sh "$(SECTION)" "$(L2_RPC)" "$(AT)"
fee-lines: ## M3: the four funding lines from receipts (three fee components) and the business loop re-read at finalized: L2_RPC=... LOOP=manifests/evidence/business-loop-<date>.json
	@bash $(ROOT)/scripts/fee-lines.sh "$(L2_RPC)" "$(LOOP)"
withdraw: ## M4: ETH withdrawal through the fault-proof path, step by step: ARGS="initiate 0.01" | "status <record>" | "prove <record>" | "finalize <record>" (L2_RPC, YES=1, DEPOSIT_TX=0x... in the environment)
	@bash $(ROOT)/scripts/withdraw.sh $(ARGS)
k4-readiness: ## M4 K4: what a Type 8 implementation needs on Sepolia, read from the chain and this host; the install calldata (manifests/evidence/k4-readiness-<date>.json)
	@bash $(ROOT)/scripts/k4-readiness.sh $(L1_RPC_URL)
k4-create-game: ## M4 K4 (host A, after the installation): one Type 8 game with an honest root from op-node, created with the proposer key; GAME_TYPE=8
	@bash $(ROOT)/scripts/k4-create-game.sh
games: ## M4: the dispute games on L1 and what the resident challenger did with them: L1_RPC_URL=... (default node-b/.env) LAST=all EXTRA_TYPES=8
	@bash $(ROOT)/scripts/games.sh "$(L1_RPC_URL)" "$(LAST)"
chain-revenue: ## ECO-2: the chain's fee vaults, parameters, role balances, bonds and funding ledger at one finalized block of each layer, read-only (docs/chain-revenue.md): L2_RPC=... L1_RPC_URL=... GAMES=all|none|<n>
	@GAMES=$(GAMES) bash $(ROOT)/scripts/chain-revenue.sh "$(L2_RPC)" "$(L1_RPC_URL)"
kona-configs: ## M4 K1 (scratch host): Finchain's configuration in the kona-client registry format (drill/work/kona-configs-<chainId>/)
	@bash $(ROOT)/drill/kona-configs.sh "$(ROLLUP)" "$(GENESIS)"
kona-check: ## M4 K1 (scratch host): merge the configuration into the kona-registry crate and compare the derived rollup config with rollup.json (needs cargo or docker)
	@bash $(ROOT)/drill/kona-check.sh "$(ROLLUP)" "$(GENESIS)"
prestate: ## M4 K2 (scratch host): reproducible kona-client prestate with Finchain embedded: PROVER=kona TAG=kona-client/v1.9.0 UPSTREAM_CHECK=1 KONA_BUILD_JOBS=1 (drill/README.md)
	@bash $(ROOT)/drill/prestate.sh "$(TAG)" "$(ROLLUP)" "$(GENESIS)"
kona-host: ## M4 K2 (scratch host): kona-host with Finchain in its registry, the host side of the cannon-kona path (drill/out/bin/, needs docker; 20-40 min)
	@bash $(ROOT)/drill/kona-host-build.sh
run-trace: ## M4 K2: op-challenger run-trace (TRACE=cannon-kona) with the Finchain prestate and the embedded kona-host against a recent block: PRESTATE=<file> HOST=b (drill/README.md)
	@bash $(ROOT)/drill/run-trace.sh "$(PRESTATE)" "$(or $(HOST),b)"
l1-header: ## M4: record the raw L1 header the op-program route failed on (drill/out/logs/l1-header-*.json -> manifests/evidence)
	@bash $(ROOT)/drill/l1-header-evidence.sh "$(BLOCK_HASH)"
devnet: ## M4 K3 (scratch host): the isolated devnet, one step at a time - make devnet-keys, devnet-l1, devnet-intent, devnet-deploy, devnet-build, devnet-install-game, devnet-l2, devnet-proof, devnet-anchor, devnet-run-trace, devnet-dispute, devnet-resolve, devnet-status, devnet-down (drill/devnet/README.md)
	@bash $(ROOT)/drill/devnet/devnet.sh
devnet-%:
	@bash $(ROOT)/drill/devnet/devnet.sh $*

lint: ## Static checks: shellcheck, compose config, JSON/YAML validity
	@shellcheck -x $(ROOT)/scripts/*.sh $(ROOT)/drill/*.sh $(ROOT)/drill/devnet/*.sh
	@cd $(ROOT)/node-a && docker compose $(ENV_COMMON) --env-file .env.example config -q
	@cd $(ROOT)/node-a && A_PUBLISH_IP=127.0.0.1 docker compose $(ENV_COMMON) --env-file .env.example config -q
	@cd $(ROOT)/node-b && docker compose $(ENV_COMMON) --env-file .env.example config -q
	@cd $(ROOT)/node-b && docker compose -f docker-compose.yml -f docker-compose.kona.yml $(ENV_COMMON) --env-file .env.example config -q
	@cd $(ROOT)/node-b && B_RETH_P2P_BIND_IP=127.0.0.1 docker compose -f docker-compose.yml -f docker-compose.reth-p2p.yml $(ENV_COMMON) --env-file .env.example config -q
	@shellcheck -s bash $(ROOT)/node/join.sh
	@cd $(ROOT)/node && NODE_DIR=/tmp NODE_RPC_PORT=1 NODE_WS_PORT=2 NODE_OPNODE_PORT=3 NODE_P2P_PORT=4 SEQUENCER_HTTP=x L1_RPC_URL=x L1_BEACON_URL=x docker compose --env-file $(ROOT)/versions.lock config -q
	@cd $(ROOT)/drill/devnet && docker compose --env-file $(ROOT)/versions.lock --env-file devnet.env config -q
	@for f in $(ROOT)/manifests/*.json $(ROOT)/registry/*.json; do jq empty $$f || exit 1; done
	@echo "lint passed"
