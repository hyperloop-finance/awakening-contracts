# Signed collateral testnet release

Contract source: `c640570` (full SHA recorded in each manifest). Recompiled in a clean checkout after verifying GitHub main before broadcasting.

| Network | Chain ID | Awakening core |
| --- | --- | --- |
| Arbitrum Sepolia | 421614 | `0xe04a6bd961236b31e80fde20b8914adbed121434` |
| Robinhood Testnet | 46630 | `0xe04a6bd961236b31e80fde20b8914adbed121434` |

Both cores expose `BORROW_TERMS_VERSION = 1`. Existing test assets and oracle were reused; previous deployment manifests are archived here. Existing loans remain on their old contracts. Old order signatures are not valid for the new core/ratifier/schema and must be recreated.

Borrow makers sign `maxCollateral`. A fill locks `floor(fillUnits * remainingCollateral / remainingUnits)`; cancellations restore both budgets. This remaining-budget allocation was selected to avoid rounding exhaustion after out-of-order cancellation. Very small fills can still be rejected for zero collateral or the market's maximum strike.

Validation: 443 Solidity tests; 146 frontend tests per network; 75 backend tests (5 optional database tests skipped). Each network completed 45 real testnet transactions and 68 checks, including faucets, both maker directions, cap tampering rejection, proportional fills, cancellation refunds, repayment, residual proceeds and maturity settlement. Receipt-level evidence is in the adjacent acceptance JSON files.

Local frontend/backends were switched to these addresses. No cloud application release is included in this deployment. PAT protection in these acceptance runs is simulated and operator-completed; no external Deribit/Derive trade was executed. Explorer source verification is not recorded as complete.
