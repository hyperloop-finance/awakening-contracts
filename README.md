# Awakening Contracts

**Fixed-maturity lending with a matching put for each loan.** Awakening lets a borrower keep collateral through price swings without an interim liquidation trigger. A lender can specify the maximum loan-to-value ratio at the time of a fill.

[Arbitrum Sepolia app](https://app.hyperloop-fi.xyz/markets) · [Robinhood Chain app](https://app.hyperloop-fi.xyz/robinhood/markets) · [Whitepaper](https://github.com/hyperloop-finance/awakening-whitepaper/blob/main/Whitepaper.pdf) · [Contract interface](src/interfaces/IAwakening.sol) · [Foundry CI](https://github.com/hyperloop-finance/awakening-contracts/actions/workflows/test.yml)

> **Testnet only.** Test tokens have no monetary value. The application simulates option protection using reference quotes or generated instruments. The simulation does not purchase a put or provide real-world coverage.

## Protocol architecture

Awakening extends Morpho Midnight’s offer-based markets with a two-step fill. The first step escrows funds. The second records the option terms and activates a loan. Each completed partial fill has its own loan ID and Put Attribution Token (PAT).

```mermaid
flowchart TD
    A["Borrower or lender signs an offer"] --> B["Taker calls takeInit"]
    B --> C["Awakening holds collateral"]
    B --> D["OptionVault holds loan tokens"]
    C --> E["Pending fill"]
    D --> E
    E -->|cancelTake| F["Refund both parties"]
    E -->|completeTake| G["Verify attestation and mint PAT"]
    G --> H["Activate loan and release net proceeds"]
    H --> I["Full repayment returns collateral"]
    H --> J["Unpaid debt at maturity"]
    J --> K["Settlement accounts for collateral and funded proceeds"]
```

## Loan lifecycle

| Step | What happens |
| --- | --- |
| 1. Sign an offer | A maker signs an EIP-712 offer root. Signing alone does not transfer collateral or fund a loan. The signed tick sets a price for a fixed maturity. The annualized rate depends on the fill date. |
| 2. Reserve a fill | The taker submits the offer, ratifier data, units, collateral and taker address to `takeInit`. The contracts check the terms, escrow both assets and return a `pendingId`. |
| 3. Attach protection | The designated option keeper calls `completeTake` with the pending ID, premium, trade ID and attestation. The PAT records the underlying, quote token, strike, notional and expiry. The borrower receives proceeds after the settlement fee and premium. |
| 4. Repay or settle | A borrower can repay early or during the repayment window. Full repayment releases the collateral. At maturity the settlement contract records the terminal price. The keeper closes the repayment window and submits the proceeds needed for settlement. |

**If protection cannot be matched**, the keeper can call `cancelTake` while the fill is pending. Anyone can call it once the [one-hour deadline](src/libraries/ConstantsLib.sol) is reached. Cancellation returns the escrowed tokens and restores the consumed offer capacity.

### Reading a quote

- **`units`** are the debt due at maturity, denominated in the loan token’s smallest unit. The price associated with the tick determines how much the lender pays at origination.
- **`maxCollateral`** is the borrower's signed collateral budget. Partial fills allocate a proportional share of the remaining budget.
- **`maxLtv`** caps gross borrower proceeds before the option premium, divided by the oracle value of the collateral at the fill. The field uses 18 decimals. Zero disables this particular cap. It does not set a liquidation threshold during the loan.
- **`maxStrike`** is a market limit. The keeper cannot choose an arbitrary strike for a completed fill. The contract derives it from the debt units and collateral, rounding up to the oracle scale.

## Core contracts

| Source | Responsibility |
| --- | --- |
| [Awakening](src/core/Awakening.sol) | Market state, authorizations and entry points for offers and loans |
| [AwakeningLoans](src/loans/AwakeningLoans.sol) | Fill limits, pending takes, loan balances and repayment accounting |
| [EcrecoverRatifier](src/orders/EcrecoverRatifier.sol) | Maker signature checks and cancellation of signed roots |
| [OptionVault](src/vaults/OptionVault.sol) | Custody and release of loan tokens during the pending fill |
| [AttestedPAT](src/options/AttestedPAT.sol) | Custodian attestation checks, unique trade IDs and option terms |
| [AwakeningSettlement](src/settlement/AwakeningSettlement.sol) | Terminal price, repayment window and allocation of settlement proceeds |

## Testnet deployments

Select the correct network before inspecting an address. Each address below links to that network’s explorer. The JSON manifests also list test assets, markets and deployment transactions.

### Arbitrum Sepolia · 421614

[Deployment manifest](deployments/arbitrum-sepolia-421614.json)

| Contract | Explorer address |
| --- | --- |
| Awakening | [`0xd6c39bbd5c95d3a7145d1f272794c451fab9bca7`](https://arbitrum-sepolia.blockscout.com/address/0xd6c39bbd5c95d3a7145d1f272794c451fab9bca7) |
| AwakeningLoans | [`0xEbA8F5949ADed327DDBF155b825A33dc08DEd41a`](https://arbitrum-sepolia.blockscout.com/address/0xEbA8F5949ADed327DDBF155b825A33dc08DEd41a) |
| OptionVault | [`0x9b9f59edd4fd31f1cea68eb99e9ae324704ffdaa`](https://arbitrum-sepolia.blockscout.com/address/0x9b9f59edd4fd31f1cea68eb99e9ae324704ffdaa) |
| AttestedPAT | [`0xf18d844a7b003961a8e6c370dfa1368f0b3a8729`](https://arbitrum-sepolia.blockscout.com/address/0xf18d844a7b003961a8e6c370dfa1368f0b3a8729) |
| AwakeningSettlement | [`0x07972f9ad381501f9545e211ad9dfa2492f4e56b`](https://arbitrum-sepolia.blockscout.com/address/0x07972f9ad381501f9545e211ad9dfa2492f4e56b) |
| EcrecoverRatifier | [`0x3e1332cf10e1b0844be048d3cb23ba2c4481507c`](https://arbitrum-sepolia.blockscout.com/address/0x3e1332cf10e1b0844be048d3cb23ba2c4481507c) |

### Robinhood Chain Testnet · 46630

[Deployment manifest](deployments/robinhood-testnet-46630.json)

| Contract | Explorer address |
| --- | --- |
| Awakening | [`0x00268d0d38e20b1c4c263d90b2141595f7108cab`](https://explorer.testnet.chain.robinhood.com/address/0x00268d0d38e20b1c4c263d90b2141595f7108cab) |
| AwakeningLoans | [`0x42B9840efe6Ea98b5b8453667f1E8c6525A9dfE4`](https://explorer.testnet.chain.robinhood.com/address/0x42B9840efe6Ea98b5b8453667f1E8c6525A9dfE4) |
| OptionVault | [`0x93c591dad274ab298b17985a30863fbdabe1e5aa`](https://explorer.testnet.chain.robinhood.com/address/0x93c591dad274ab298b17985a30863fbdabe1e5aa) |
| AttestedPAT | [`0xa8d05eb6fbd03808e2a601be833b69814d57e269`](https://explorer.testnet.chain.robinhood.com/address/0xa8d05eb6fbd03808e2a601be833b69814d57e269) |
| AwakeningSettlement | [`0xef00450b020809700e524e58fcea3480ea38eb7c`](https://explorer.testnet.chain.robinhood.com/address/0xef00450b020809700e524e58fcea3480ea38eb7c) |
| EcrecoverRatifier | [`0x7bfc4e37556db542cc909afc66bb8c8989c598ac`](https://explorer.testnet.chain.robinhood.com/address/0x7bfc4e37556db542cc909afc66bb8c8989c598ac) |

## Build and test

Requires Foundry and Solidity 0.8.34 (Foundry installs the compiler).

```sh
git submodule update --init --recursive
FOUNDRY_PROFILE=multichain forge build
FOUNDRY_PROFILE=multichain forge test
```

The multichain profile targets Cancun. Start with [two-step fills](test/TwoStepTakeTest.sol), [signed collateral](test/SignedCollateralTest.sol), [offer LTV limits](test/OfferMaxLtvTest.sol) and [settlement](test/SettlementTest.sol). The repository includes [current ABI exports](abi-v2/) and [earlier interfaces](abi/).

## Deployment tooling

Install Node dependencies with `pnpm install --frozen-lockfile`. JavaScript scripts live in `script/`. Signing material is supplied through `AWAKENING_KEYSTORE_DIR` and `AWAKENING_KEYSTORE_PASSWORD_FILE`; never put it in this repository. Deployment scripts require an explicitly requested testnet broadcast and the exact pushed main commit. See each script's usage guard. `node script/export-abis.mjs --v2` exports interfaces locally after a multichain build. Consumer repositories explicitly sync interfaces and manifests in a reviewed commit.

## Security and trust assumptions

The contracts have not been independently audited. A PAT records an attestation. Its economic value depends on the validity of that attestation, access to the hedge, reliable pricing and delivery of settlement funds. A public testnet transaction alone cannot establish these conditions.

Review the [coverage invariants](test/PutCoverageInvariantTest.sol) and [loan accounting regressions](test/LoanAccountingRegressionTest.sol) alongside the implementation. Keep private keys and exploit details out of public issues.

## License and provenance

Awakening derives from Morpho Midnight. The repository retains the upstream [Business Source License 1.1](LICENSE) and [secondary license](LICENSE-SECONDARY). Review the applicable source headers, additional use grants and change terms before production use. See [source history](SOURCE.md) for the original snapshot.
