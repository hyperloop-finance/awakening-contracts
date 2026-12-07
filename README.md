# Awakening Contracts

Public Solidity source for Hyperloop Awakening: fixed-maturity lending with option-attributed protection.

## Build and test

Requires Foundry and Solidity 0.8.34 (Foundry installs the compiler).

```sh
git submodule update --init --recursive
FOUNDRY_PROFILE=multichain forge build
FOUNDRY_PROFILE=multichain forge test
```

The multichain profile targets Cancun for the current Arbitrum Sepolia and Robinhood Chain testnet deployments. Deployment records are in `deployments/`; reusable interfaces are in `abi/` and `abi-v2/`. Test tokens and synthetic protection do not represent real assets or purchased options.

## Deployment tooling

Install Node dependencies with `pnpm install --frozen-lockfile`. JavaScript scripts live in `script/`. Signing material is supplied through `AWAKENING_KEYSTORE_DIR` and `AWAKENING_KEYSTORE_PASSWORD_FILE`; never put it in this repository. Deployment scripts require an explicitly requested testnet broadcast and the exact pushed main commit. See each script's usage guard. `node script/export-abis.mjs --v2` exports interfaces locally after a multichain build. Consumer repositories explicitly sync interfaces and manifests in a reviewed commit.

## Repositories

- `hyperloop-finance/awakening-contracts`: public contracts (this repository)
- `hyperloop-finance/awakening-frontend`: private application
- `hyperloop-finance/awakening-backend`: private API and indexer
- `hyperloop-finance/awakening-core`: private original workspace and history

Existing licenses and upstream attribution are retained in `LICENSE` and `LICENSE-SECONDARY`. This repository does not include the private application's frontend/backend source or their Git history.
