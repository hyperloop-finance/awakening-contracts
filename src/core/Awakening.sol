// SPDX-License-Identifier: BUSL-1.1
// Copyright (c) 2025 Morpho Association
pragma solidity 0.8.34;

import {UtilsLib} from "../libraries/UtilsLib.sol";
import {IdLib} from "../libraries/IdLib.sol";
import {TickLib} from "../libraries/TickLib.sol";
import {SafeTransferLib} from "../libraries/SafeTransferLib.sol";
import {AwakeningLoans} from "../loans/AwakeningLoans.sol";
import {EventsLib} from "../libraries/EventsLib.sol";
import "../libraries/ConstantsLib.sol"; // forge-lint: disable-line(unaliased-plain-import)
import "../interfaces/ICallbacks.sol"; // forge-lint: disable-line(unaliased-plain-import)
import {IRatifier} from "../interfaces/IRatifier.sol";
import {IEnterGate} from "../interfaces/IGate.sol";
import {IAwakening, Market, Offer, MarketState, Position, PendingTake, Loan} from "../interfaces/IAwakening.sol";

/// MARKETS
/// @dev The maximum time to maturity is 100 years.
/// @dev A market has exactly one collateral (BTC), and the collateral token must be non-zero.
/// @dev To check if a market has been touched, check if tickSpacing(marketId) > 0.
/// @dev When some assets become withdrawable before maturity (after a repayment), there
/// is an incentive to take resting sell offers with price < 1 (more precisely price < 1 - settlementFee) and withdraw
/// instantly. Lenders (and the fee claimer) might also race to withdraw first.
///
/// SETTLEMENT FEES
/// @dev A default settlement fee (per loan token) is set on new markets. Then, the fee setter can override it.
/// @dev The settlement fee is a piecewise linear function on the TTM (time to maturity). It is computed with linear
/// approximation between breakpoints.
/// @dev Settlement fee breakpoint indices: 0=0d, 1=1d, 2=7d, 3=30d, 4=90d, 5=180d, 6=360d.
/// @dev For TTM > 360d, the settlement fee is the fee at the 360d breakpoint.
/// @dev Post-maturity, the settlement fee is the fee at the 0d breakpoint.
/// @dev Settlement fees are stored in cbp (centi-basis-points): settlementFee / CBP.
/// @dev One cbp is 1e-6 WAD, i.e. 0.01 bps. This fits each breakpoint in 16 bits.
/// @dev Max settlement fee is defined per index: 50 bps for ttm=360 days, scaled linearly (except for 0d, 0.14 bps).
///
/// CONTINUOUS FEES
/// @dev A default continuous fee (per loan token) is set on new markets. Then, the fee setter can override it.
/// @dev The fee is tracked per lender via pendingFee in each position. If the market's continuous fee changes, the
/// pending fee of existing lenders is not updated (=> their fee is fixed).
/// @dev In the absence of bad debt realizations, the face value of a lender's position is credit - pendingFee.
///
/// GROUPS
/// @dev Groups are useful to have a global offered amount shared across multiple offers ("One cancels the other").
/// @dev To work as expected, all offers in the same group should have the same direction (offer.buy), max values and
/// loan token.
///
/// OFFER CAPS
/// @dev Exactly one of maxAssets or maxUnits must be nonzero per offer (take reverts otherwise).
/// @dev maxAssets caps max buyer assets if offer.buy is true, and caps max seller assets otherwise.
/// @dev If maxAssets > 0, assets are capped to maxAssets, otherwise units are capped to maxUnits.
/// @dev Awakening can call the callback of offers through a no-op take, even if those offers have consumed==max.
/// @dev It is possible to give units to a fully consumed assets-based buy offer with price < 1.
/// @dev consumed can be increased manually by the maker or authorized accounts.
///
/// TICK SPACING
/// @dev Offers can only be placed at ticks that are multiples of the market's spacing.
/// @dev Newly created markets start at the global DEFAULT_TICK_SPACING.
/// @dev The tickSpacingSetter can decrease the spacing to a divisor of the current spacing, unlocking new ticks only.
///
/// AUTHORIZATIONS
/// @dev All functions that change the position, consumed and authorization are accessible to the user and to
/// any account that has been authorized. Thus, to scope authorizations one should authorize a smart-contract with
/// scoped behavior.
/// @dev When authorizing a smart-contract, one should consider:
/// - The targets/functions that the account can call. At least Awakening's functions should be considered, but other
/// contracts might re-use Awakening's authorization mapping too (e.g ratifiers and authorizers). In particular,
/// authorized accounts can authorize other accounts on behalf of the user.
/// - Under which conditions the account can return CALLBACK_SUCCESS when its isRatified function is called.
/// @dev updatePosition also impacts the position and is permissionless.
///
/// ROUNDINGS
/// @dev assets are rounded against the taker and in favor of the maker in take (in particular a take with non-zero
/// units could end up with buyerAssets or sellerAssets equal to zero). Therefore, the settlement fee has no defined
/// rounding direction, which could lead to fees manipulations on chains with very cheap gas.
/// @dev pendingFee updates are rounded in favor of the user. It could lead to fees manipulations too.
///
/// GATES
/// @dev Gates are optional (address(0) = unrestricted).
/// @dev The entry gate can prevent increasing credit or debt in the market.
/// @dev In particular, it does not prevent the user from exiting the market even when the entry gate is reverting.
///
/// TOKEN SAFETY REQUIREMENTS
/// @dev List of assumptions on tokens that guarantee that Awakening behaves as expected:
/// - It should be ERC-20 compliant, except that it can omit return values on transfer and transferFrom. In particular,
/// it should not revert because a transfer is no-op.
/// - Awakening's balance of the token should only decrease on transfer and transferFrom.
/// - It should not re-enter Awakening on transfer nor transferFrom.
/// - Awakening must send/receive exactly the requested amount on transfers.
/// @dev See LIVENESS for liveness guarantees.
///
/// LIVENESS
/// @dev If enterGate.canIncreaseCredit reverts or returns false, take reverts if the buyer's credit increases.
/// @dev If enterGate.canIncreaseDebt reverts or returns false, take reverts if the seller's debt increases.
/// @dev If a token pulled by Awakening reverts or returns false on transferFrom, take, repay, supplyCollateral,
/// and flashLoan repayment revert when they need to pull that token.
/// @dev If a token sent by Awakening reverts or returns false on transfer, withdraw, withdrawCollateral, fee claims,
/// and flashLoan revert when they need to send that token.
/// @dev If a callback reverts or returns something other than CALLBACK_SUCCESS, take, repay, and flashLoan
/// revert.
///
/// ROLES
/// @dev The role setter can set the role setter, fee setter, fee claimer, tick spacing setter, and option keeper.
/// @dev The fee setter can set the default and per-market settlement fee and continuous fee.
/// @dev The fee claimer can claim the settlement fee and continuous fee.
/// @dev When the claimer is set, the old claimer loses the unclaimed fees.
/// @dev The tick spacing setter can decrease the tick spacing of a market.
/// @dev The option keeper executes the off-chain put purchase/sale and reports the outcome on-chain.
///
/// MISC
/// @dev No-ops are allowed.
/// @dev Zero checks are not systematically performed.
/// @dev NatSpec comments are included only when they bring clarity.
/// @dev creditOf and pendingFee are not up to date. Use updatePositionView to get the up-to-date values.
/// @dev The max amount of totalUnits, collateral, credit, continuousFeeCredit and debt is type(uint128).max (~1e38).
/// @dev INITIAL_CHAIN_ID is captured at construction and used in place of block.chainid when computing market ids,
/// so a hard fork that changes block.chainid does not strand existing accounting. But as a result, after a hard-fork
/// there can be some market id clashes.
/// @dev When selecting offers ("routing"), one should take into consideration the gas associated with their callbacks.
/// @dev Relies on the clz opcode (Osaka), on the mcopy, tload, and tstore opcodes (Cancun), and on the push0 opcode
/// (Shanghai).
///
contract Awakening is IAwakening {
    using UtilsLib for uint256;
    using UtilsLib for uint128;

    /// IMMUTABLES ///

    uint256 public immutable INITIAL_CHAIN_ID;
    address public immutable AWAKENING_LOANS;

    /// STORAGE ///

    mapping(bytes32 id => mapping(address user => Position)) public position;
    mapping(bytes32 id => MarketState) public marketState;
    mapping(address user => mapping(bytes32 group => uint256)) public consumed;
    mapping(address authorizer => mapping(address authorized => bool)) public isAuthorized;
    mapping(address loanToken => uint16[7]) public defaultSettlementFeeCbp;
    mapping(address loanToken => uint32) public defaultContinuousFee;
    mapping(address token => uint256) public claimableSettlementFee;
    address public roleSetter;
    address public feeSetter;
    address public feeClaimer;
    address public tickSpacingSetter;
    address public optionKeeper;
    address public optionVault;
    address public pat;
    address public settlement;
    mapping(bytes32 pendingId => PendingTake) internal _pendingTakes;
    mapping(bytes32 loanId => Loan) internal _loans;
    mapping(bytes32 id => mapping(address borrower => bytes32 loanId)) internal _borrowerLoan;
    mapping(bytes32 id => bytes32[]) internal _marketLoanIds;
    uint256 public constant BORROW_TERMS_VERSION = 2;
    uint256 public pendingNonce;
    /// @dev Aggregate pending/completed borrower-maker allocation; only cancelled takes restore this budget.
    mapping(address maker => mapping(bytes32 group => uint256)) public consumedCollateral;
    // Append only: mirrored by AwakeningLoans.LoanStorage for delegatecall.
    mapping(bytes32 id => mapping(address borrower => bytes32[])) internal _activeBorrowerLoans;
    mapping(bytes32 loanId => uint256) internal _activeLoanIndexPlusOne;

    /// CONSTRUCTOR ///

    constructor() {
        AWAKENING_LOANS = address(new AwakeningLoans());
        roleSetter = msg.sender;
        INITIAL_CHAIN_ID = block.chainid;
        emit EventsLib.Constructor(msg.sender, INITIAL_CHAIN_ID);
    }

    /// MULTICALL ///

    function multicall(bytes[] calldata calls) external {
        for (uint256 i = 0; i < calls.length; i++) {
            (bool success, bytes memory returnData) = address(this).delegatecall(calls[i]);
            if (!success) {
                assembly ("memory-safe") {
                    revert(add(returnData, 0x20), mload(returnData))
                }
            }
        }
    }

    /// ADMIN FUNCTIONS ///

    function setRoleSetter(address newRoleSetter) external {
        require(msg.sender == roleSetter, OnlyRoleSetter());
        roleSetter = newRoleSetter;
        emit EventsLib.SetRoleSetter(newRoleSetter);
    }

    function setFeeSetter(address newFeeSetter) external {
        require(msg.sender == roleSetter, OnlyRoleSetter());
        feeSetter = newFeeSetter;
        emit EventsLib.SetFeeSetter(newFeeSetter);
    }

    function setFeeClaimer(address newFeeClaimer) external {
        require(msg.sender == roleSetter, OnlyRoleSetter());
        feeClaimer = newFeeClaimer;
        emit EventsLib.SetFeeClaimer(newFeeClaimer);
    }

    function setTickSpacingSetter(address newTickSpacingSetter) external {
        require(msg.sender == roleSetter, OnlyRoleSetter());
        tickSpacingSetter = newTickSpacingSetter;
        emit EventsLib.SetTickSpacingSetter(newTickSpacingSetter);
    }

    function setOptionKeeper(address newOptionKeeper) external {
        require(msg.sender == roleSetter, OnlyRoleSetter());
        optionKeeper = newOptionKeeper;
        emit EventsLib.SetOptionKeeper(newOptionKeeper);
    }

    function setOptionVault(address newOptionVault) external {
        require(msg.sender == roleSetter, OnlyRoleSetter());
        optionVault = newOptionVault;
        emit EventsLib.SetOptionVault(newOptionVault);
    }

    function setPat(address newPat) external {
        require(msg.sender == roleSetter, OnlyRoleSetter());
        pat = newPat;
        emit EventsLib.SetPat(newPat);
    }

    function setSettlement(address newSettlement) external {
        require(msg.sender == roleSetter, OnlyRoleSetter());
        settlement = newSettlement;
        emit EventsLib.SetSettlement(newSettlement);
    }

    /// @dev Refines the tick spacing of a market. Can not increase (more ticks become accessible).
    function setMarketTickSpacing(bytes32 id, uint256 newTickSpacing) external {
        require(msg.sender == tickSpacingSetter, OnlyTickSpacingSetter());
        require(marketState[id].tickSpacing > 0, MarketNotCreated());
        require(newTickSpacing > 0 && marketState[id].tickSpacing % newTickSpacing == 0, InvalidTickSpacing());
        // forge-lint: disable-next-line(unsafe-typecast) as newTickSpacing <= DEFAULT_TICK_SPACING < type(uint8).max
        marketState[id].tickSpacing = uint8(newTickSpacing);
        emit EventsLib.SetMarketTickSpacing(id, newTickSpacing);
    }

    function setMarketSettlementFee(bytes32 id, uint256 index, uint256 newSettlementFee) external {
        MarketState storage _marketState = marketState[id];
        require(msg.sender == feeSetter, OnlyFeeSetter());
        require(index <= 6, InvalidFeeIndex());
        require(newSettlementFee <= maxSettlementFee(index), SettlementFeeTooHigh());
        require(newSettlementFee % CBP == 0, FeeNotMultipleOfFeeCbp());
        require(_marketState.tickSpacing > 0, MarketNotCreated());
        // forge-lint: disable-next-item(unsafe-typecast) as newSettlementFee <= maxSettlementFee <= uint16.max * CBP
        uint16 newSettlementFeeCbp = uint16(newSettlementFee / CBP);
        if (index == 0) _marketState.settlementFeeCbp0 = newSettlementFeeCbp;
        else if (index == 1) _marketState.settlementFeeCbp1 = newSettlementFeeCbp;
        else if (index == 2) _marketState.settlementFeeCbp2 = newSettlementFeeCbp;
        else if (index == 3) _marketState.settlementFeeCbp3 = newSettlementFeeCbp;
        else if (index == 4) _marketState.settlementFeeCbp4 = newSettlementFeeCbp;
        else if (index == 5) _marketState.settlementFeeCbp5 = newSettlementFeeCbp;
        else if (index == 6) _marketState.settlementFeeCbp6 = newSettlementFeeCbp;
        emit EventsLib.SetMarketSettlementFee(id, index, newSettlementFee);
    }

    function setDefaultSettlementFee(address loanToken, uint256 index, uint256 newSettlementFee) external {
        require(msg.sender == feeSetter, OnlyFeeSetter());
        require(index <= 6, InvalidFeeIndex());
        require(newSettlementFee <= maxSettlementFee(index), SettlementFeeTooHigh());
        require(newSettlementFee % CBP == 0, FeeNotMultipleOfFeeCbp());
        // forge-lint: disable-next-item(unsafe-typecast) as newSettlementFee <= maxSettlementFee <= uint16.max * CBP
        defaultSettlementFeeCbp[loanToken][index] = uint16(newSettlementFee / CBP);
        emit EventsLib.SetDefaultSettlementFee(loanToken, index, newSettlementFee);
    }

    function setMarketContinuousFee(bytes32 id, uint256 newContinuousFee) external {
        MarketState storage _marketState = marketState[id];
        require(msg.sender == feeSetter, OnlyFeeSetter());
        require(newContinuousFee <= MAX_CONTINUOUS_FEE, ContinuousFeeTooHigh());
        require(_marketState.tickSpacing > 0, MarketNotCreated());
        // forge-lint: disable-next-line(unsafe-typecast) as newContinuousFee <= MAX_CONTINUOUS_FEE < type(uint32).max
        _marketState.continuousFee = uint32(newContinuousFee);
        emit EventsLib.SetMarketContinuousFee(id, newContinuousFee);
    }

    function setDefaultContinuousFee(address loanToken, uint256 newContinuousFee) external {
        require(msg.sender == feeSetter, OnlyFeeSetter());
        require(newContinuousFee <= MAX_CONTINUOUS_FEE, ContinuousFeeTooHigh());
        // forge-lint: disable-next-line(unsafe-typecast) as newContinuousFee <= MAX_CONTINUOUS_FEE < type(uint32).max
        defaultContinuousFee[loanToken] = uint32(newContinuousFee);
        emit EventsLib.SetDefaultContinuousFee(loanToken, newContinuousFee);
    }

    function claimSettlementFee(address token, uint256 amount, address receiver) external {
        require(msg.sender == feeClaimer, OnlyFeeClaimer());
        claimableSettlementFee[token] -= amount;
        emit EventsLib.ClaimSettlementFee(msg.sender, token, amount, receiver);
        SafeTransferLib.safeTransfer(token, receiver, amount);
    }

    function claimContinuousFee(Market memory market, uint256 amount, address receiver) external {
        bytes32 id = toId(market);
        MarketState storage _marketState = marketState[id];
        require(msg.sender == feeClaimer, OnlyFeeClaimer());
        require(_marketState.tickSpacing > 0, MarketNotCreated());

        _marketState.continuousFeeCredit -= UtilsLib.toUint128(amount);
        _marketState.totalUnits -= UtilsLib.toUint128(amount);
        _marketState.withdrawable -= UtilsLib.toUint128(amount);

        emit EventsLib.ClaimContinuousFee(msg.sender, id, amount, receiver);

        SafeTransferLib.safeTransfer(market.loanToken, receiver, amount);
    }

    /// ENTRY-POINTS ///

    /// @dev The taker might not get the price they expected if the settlement fee was just changed. A smart-contract
    /// can be used to perform atomic price checks.
    /// @dev Taking buy offers with price < settlement fee will revert.
    /// @dev In particular, if the settlement fee gets increased, it might implicitly cancel offers with very low price.
    /// @dev All sellerAssets are reachable with the units input, and all buyerAssets are reachable only if buyerPrice
    /// <= WAD.
    /// @dev Returns buyerAssets and sellerAssets.
    function take(
        Offer memory offer,
        bytes memory ratifierData,
        uint256 units,
        address taker,
        address receiverIfTakerIsSeller,
        address takerCallback,
        bytes memory takerCallbackData
    ) external returns (uint256, uint256) {
        require(taker == msg.sender || isAuthorized[taker][msg.sender], TakerUnauthorized());
        require(offer.maxLtv == 0, LtvRequiresTakeInit());
        require(offer.maxCollateral == 0, InvalidOfferCaps());
        bytes32 id = touchMarket(offer.market);
        MarketState storage _marketState = marketState[id];
        require((offer.maxAssets == 0) != (offer.maxUnits == 0), InvalidOfferCaps());
        require(offer.tick % _marketState.tickSpacing == 0, TickNotAccessible());
        require(block.timestamp >= offer.start, OfferNotStarted());
        require(block.timestamp <= offer.expiry, OfferExpired());
        require(offer.maker != taker, SelfTake());
        require(
            offer.buy ? offer.receiverIfMakerIsSeller == address(0) : receiverIfTakerIsSeller == address(0),
            UnusedReceiverMustBeZero()
        );
        require(isAuthorized[offer.maker][offer.ratifier], RatifierUnauthorized());
        require(IRatifier(offer.ratifier).isRatified(offer, ratifierData) == CALLBACK_SUCCESS, RatifierFail());

        uint256 offerPrice = TickLib.tickToPrice(offer.tick);
        uint256 timeToMaturity = UtilsLib.zeroFloorSub(offer.market.maturity, block.timestamp);
        uint256 _settlementFee = settlementFee(id, timeToMaturity);
        uint256 sellerPrice = offer.buy ? offerPrice - _settlementFee : offerPrice;
        uint256 buyerPrice = sellerPrice + _settlementFee;
        uint256 buyerAssets = offer.buy ? units.mulDivDown(buyerPrice, WAD) : units.mulDivUp(buyerPrice, WAD);
        uint256 sellerAssets = offer.buy ? units.mulDivDown(sellerPrice, WAD) : units.mulDivUp(sellerPrice, WAD);

        uint256 newConsumed;
        if (offer.maxAssets > 0) {
            newConsumed = consumed[offer.maker][offer.group] + (offer.buy ? buyerAssets : sellerAssets);
            require(newConsumed <= offer.maxAssets, ConsumedAssets());
        } else {
            newConsumed = consumed[offer.maker][offer.group] + units;
            require(newConsumed <= offer.maxUnits, ConsumedUnits());
        }

        (address buyer, address seller) = offer.buy ? (offer.maker, taker) : (taker, offer.maker);
        // Legacy netting must not mutate debt accounted for by individual protected loans.
        require(_borrowerLoan[id][buyer] == 0 && _borrowerLoan[id][seller] == 0, TrackedLoanRequiresSettlement());
        Position storage buyerPos = position[id][buyer];
        Position storage sellerPos = position[id][seller];

        if (hasCredit(id, buyer) || units > buyerPos.debt) _updatePosition(offer.market, id, buyer);
        if (hasCredit(id, seller)) _updatePosition(offer.market, id, seller);

        uint256 buyerCreditIncrease = UtilsLib.zeroFloorSub(units, buyerPos.debt);
        uint256 sellerCreditDecrease = UtilsLib.min(units, sellerPos.credit);
        uint256 sellerDebtIncrease = units - sellerCreditDecrease;
        // In protected-loan deployments, every new debt must have its own escrow and PAT.
        // Bare legacy deployments retain their historical trade semantics.
        require(
            sellerDebtIncrease == 0 || (optionVault == address(0) && pat == address(0) && settlement == address(0)),
            NewLoanRequiresTakeInit()
        );
        uint128 buyerPendingFeeIncrease =
            UtilsLib.toUint128(buyerCreditIncrease.mulDivDown(_marketState.continuousFee * timeToMaturity, WAD));
        uint128 sellerPendingFeeDecrease = sellerPos.credit > 0
            ? UtilsLib.toUint128(sellerPos.pendingFee.mulDivUp(sellerCreditDecrease, sellerPos.credit))
            : 0;

        require(block.timestamp <= offer.market.maturity || sellerDebtIncrease == 0, CannotIncreaseDebtPostMaturity());
        require(
            !offer.reduceOnly || (offer.buy ? buyerCreditIncrease == 0 : sellerDebtIncrease == 0),
            MakerCreditOrDebtIncreased()
        );
        require(
            offer.market.enterGate == address(0) || buyerCreditIncrease == 0
                || IEnterGate(offer.market.enterGate).canIncreaseCredit(buyer),
            BuyerGatedFromIncreasingCredit()
        );
        require(
            offer.market.enterGate == address(0) || sellerDebtIncrease == 0
                || IEnterGate(offer.market.enterGate).canIncreaseDebt(seller),
            SellerGatedFromIncreasingDebt()
        );

        buyerPos.debt -= UtilsLib.toUint128(units - buyerCreditIncrease);
        buyerPos.pendingFee += buyerPendingFeeIncrease;
        buyerPos.credit += UtilsLib.toUint128(buyerCreditIncrease);

        sellerPos.pendingFee -= sellerPendingFeeDecrease;
        sellerPos.credit -= UtilsLib.toUint128(sellerCreditDecrease);
        sellerPos.debt += UtilsLib.toUint128(sellerDebtIncrease);

        _marketState.totalUnits =
            UtilsLib.toUint128(_marketState.totalUnits + buyerCreditIncrease - sellerCreditDecrease);
        claimableSettlementFee[offer.market.loanToken] += buyerAssets - sellerAssets;

        consumed[offer.maker][offer.group] = newConsumed;

        address buyerCallback = offer.buy ? offer.callback : takerCallback;
        address sellerCallback = offer.buy ? takerCallback : offer.callback;
        address payer = buyerCallback != address(0) ? buyerCallback : (offer.buy ? buyer : msg.sender);
        address receiver = offer.buy ? receiverIfTakerIsSeller : offer.receiverIfMakerIsSeller;

        emit EventsLib.Take(
            msg.sender,
            id,
            units,
            taker,
            offer.maker,
            offer.buy,
            offer.group,
            buyerAssets,
            sellerAssets,
            newConsumed,
            buyerPendingFeeIncrease,
            sellerPendingFeeDecrease,
            buyerCreditIncrease,
            sellerCreditDecrease,
            receiver,
            payer
        );

        if (buyerCallback != address(0)) {
            bytes memory buyerCallbackData = offer.buy ? offer.callbackData : takerCallbackData;
            require(
                IBuyCallback(buyerCallback)
                    .onBuy(id, offer.market, buyerAssets, units, buyerPendingFeeIncrease, buyer, buyerCallbackData)
                == CALLBACK_SUCCESS,
                WrongBuyCallbackReturnValue()
            );
        }

        SafeTransferLib.safeTransferFrom(offer.market.loanToken, payer, address(this), buyerAssets - sellerAssets);
        SafeTransferLib.safeTransferFrom(offer.market.loanToken, payer, receiver, sellerAssets);

        if (sellerCallback != address(0)) {
            bytes memory sellerCallbackData = offer.buy ? takerCallbackData : offer.callbackData;
            require(
                ISellCallback(sellerCallback)
                    .onSell(
                        id,
                        offer.market,
                        sellerAssets,
                        units,
                        sellerPendingFeeDecrease,
                        seller,
                        receiver,
                        sellerCallbackData
                    ) == CALLBACK_SUCCESS,
                WrongSellCallbackReturnValue()
            );
        }
        return (buyerAssets, sellerAssets);
    }

    /// TWO-STEP TAKE ///
    /// @dev A two-step take is used for any take that increases the seller's debt (i.e. a new borrow). Phase 1 locks
    /// the borrower's collateral and the lender's loan tokens in escrow (the loan tokens in the option vault) without
    /// writing credit/debt. Phase 2 is either completeTake (the option keeper reports the put it bought off-chain) or
    /// cancelTake (rollback on failure / timeout). The loan lifecycle logic lives in AwakeningLoans (delegatecall).

    /// @dev Phase 1: escrow the collateral and loan tokens, reserve the offer, and return a pending id.
    function takeInit(Offer memory offer, bytes memory ratifierData, uint256 units, uint256 collateral, address taker)
        external
        returns (bytes32 pendingId)
    {
        (bool success, bytes memory data) = AWAKENING_LOANS.delegatecall(
            abi.encodeCall(AwakeningLoans.takeInit, (offer, ratifierData, units, collateral, taker))
        );
        if (!success) _revert(data);
        pendingId = abi.decode(data, (bytes32));
    }

    /// @dev Phase 2 success: the option keeper reports the premium it paid and the custodian's attestation for the put.
    function completeTake(bytes32 pendingId, uint256 premium, bytes32 tradeId, bytes memory attestation) external {
        (bool success, bytes memory data) = AWAKENING_LOANS.delegatecall(
            abi.encodeCall(AwakeningLoans.completeTake, (pendingId, premium, tradeId, attestation))
        );
        if (!success) _revert(data);
    }

    /// @dev Phase 2 rollback: refunds the lender's loan tokens and the borrower's collateral, restoring the offer.
    function cancelTake(bytes32 pendingId) external {
        (bool success, bytes memory data) =
            AWAKENING_LOANS.delegatecall(abi.encodeCall(AwakeningLoans.cancelTake, (pendingId)));
        if (!success) _revert(data);
    }

    /// SETTLEMENT ///
    /// @dev The following functions are only callable by the settlement contract (set via setSettlement). Their logic
    /// lives in AwakeningLoans (delegatecall).

    function repayLoan(bytes32 loanId, uint256 units, address payer) external {
        (bool success, bytes memory data) =
            AWAKENING_LOANS.delegatecall(abi.encodeCall(AwakeningLoans.repayLoan, (loanId, units, payer)));
        if (!success) _revert(data);
    }

    function settleLoan(bytes32 loanId, address collateralReceiver) external {
        (bool success, bytes memory data) =
            AWAKENING_LOANS.delegatecall(abi.encodeCall(AwakeningLoans.settleLoan, (loanId, collateralReceiver)));
        if (!success) _revert(data);
    }

    function accrueSettlementFee(address loanToken, uint256 amount) external {
        (bool success, bytes memory data) =
            AWAKENING_LOANS.delegatecall(abi.encodeCall(AwakeningLoans.accrueSettlementFee, (loanToken, amount)));
        if (!success) _revert(data);
    }

    function reportPutResale(bytes32 loanId, uint256 proceeds) external {
        (bool success, bytes memory data) =
            AWAKENING_LOANS.delegatecall(abi.encodeCall(AwakeningLoans.reportPutResale, (loanId, proceeds)));
        if (!success) _revert(data);
    }

    function claimPutProceeds(bytes32 loanId, address receiver) external {
        (bool success, bytes memory data) =
            AWAKENING_LOANS.delegatecall(abi.encodeCall(AwakeningLoans.claimPutProceeds, (loanId, receiver)));
        if (!success) _revert(data);
    }

    /// @dev Bubbles up the delegatecall revert reason.
    function _revert(bytes memory data) private pure {
        if (data.length == 0) revert();
        assembly ("memory-safe") {
            revert(add(data, 0x20), mload(data))
        }
    }

    function withdraw(Market memory market, uint256 units, address onBehalf, address receiver) external {
        require(onBehalf == msg.sender || isAuthorized[onBehalf][msg.sender], Unauthorized());
        bytes32 id = touchMarket(market);
        MarketState storage _marketState = marketState[id];
        _updatePosition(market, id, onBehalf);

        Position storage _position = position[id][onBehalf];
        uint128 pendingFeeDecrease;
        if (_position.credit > 0) {
            pendingFeeDecrease = UtilsLib.toUint128(_position.pendingFee.mulDivUp(units, _position.credit));
            _position.pendingFee -= pendingFeeDecrease;
        }
        _position.credit -= UtilsLib.toUint128(units);
        _marketState.withdrawable -= UtilsLib.toUint128(units);
        _marketState.totalUnits -= UtilsLib.toUint128(units);

        emit EventsLib.Withdraw(msg.sender, id, units, onBehalf, receiver, pendingFeeDecrease);

        SafeTransferLib.safeTransfer(market.loanToken, receiver, units);
    }

    function repay(Market memory market, uint256 units, address onBehalf, address callback, bytes calldata data)
        external
    {
        require(onBehalf == msg.sender || isAuthorized[onBehalf][msg.sender], Unauthorized());
        bytes32 id = touchMarket(market);

        require(_borrowerLoan[id][onBehalf] == 0, TrackedLoanRequiresSettlement());
        position[id][onBehalf].debt -= UtilsLib.toUint128(units);
        marketState[id].withdrawable += UtilsLib.toUint128(units);

        address payer = callback != address(0) ? callback : msg.sender;
        emit EventsLib.Repay(msg.sender, id, units, onBehalf, payer);

        if (callback != address(0)) {
            require(
                IRepayCallback(callback).onRepay(id, market, units, onBehalf, data) == CALLBACK_SUCCESS,
                WrongRepayCallbackReturnValue()
            );
        }
        SafeTransferLib.safeTransferFrom(market.loanToken, payer, address(this), units);
    }

    /// @dev This function checks authorization to prevent activated collateral poisoning.
    function supplyCollateral(Market memory market, uint256 collateralIndex, uint256 assets, address onBehalf)
        external
    {
        require(onBehalf == msg.sender || isAuthorized[onBehalf][msg.sender], Unauthorized());
        bytes32 id = touchMarket(market);
        address collateralToken = market.collateralParams[collateralIndex].token;

        Position storage _position = position[id][onBehalf];
        uint256 oldCollateral = _position.collateral[collateralIndex];
        _position.collateral[collateralIndex] = UtilsLib.toUint128(oldCollateral + assets);

        if (oldCollateral == 0 && assets > 0) {
            uint128 newCollateralBitmap = _position.collateralBitmap.setBit(collateralIndex);
            _position.collateralBitmap = newCollateralBitmap;
            require(
                UtilsLib.countBits(newCollateralBitmap) <= MAX_COLLATERALS_PER_BORROWER, TooManyActivatedCollaterals()
            );
        }

        emit EventsLib.SupplyCollateral(msg.sender, id, collateralToken, assets, onBehalf);

        SafeTransferLib.safeTransferFrom(collateralToken, msg.sender, address(this), assets);
    }

    /// @dev This function does not call any oracle if the borrower has no debt.
    function withdrawCollateral(
        Market memory market,
        uint256 collateralIndex,
        uint256 assets,
        address onBehalf,
        address receiver
    ) external {
        require(onBehalf == msg.sender || isAuthorized[onBehalf][msg.sender], Unauthorized());
        bytes32 id = touchMarket(market);
        address collateralToken = market.collateralParams[collateralIndex].token;

        Position storage _position = position[id][onBehalf];
        require(assets == 0 || _position.debt == 0, HasOutstandingDebt());
        uint256 newCollateral = _position.collateral[collateralIndex] - assets;
        _position.collateral[collateralIndex] = UtilsLib.toUint128(newCollateral);

        if (newCollateral == 0 && assets > 0) {
            _position.collateralBitmap = _position.collateralBitmap.clearBit(collateralIndex);
        }

        emit EventsLib.WithdrawCollateral(msg.sender, id, collateralToken, assets, onBehalf, receiver);

        SafeTransferLib.safeTransfer(collateralToken, receiver, assets);
    }

    /// @dev Passing type(uint256).max cancels all offers in the group (and never reverts).
    function setConsumed(bytes32 group, uint256 amount, address onBehalf) external {
        require(onBehalf == msg.sender || isAuthorized[onBehalf][msg.sender], Unauthorized());
        require(amount >= consumed[onBehalf][group], AlreadyConsumed());
        consumed[onBehalf][group] = amount;
        emit EventsLib.SetConsumed(msg.sender, group, amount, onBehalf);
    }

    /// @dev See AUTHORIZATIONS section above.
    function setIsAuthorized(address authorized, bool newIsAuthorized, address onBehalf) external {
        require(onBehalf == msg.sender || isAuthorized[onBehalf][msg.sender], Unauthorized());
        isAuthorized[onBehalf][authorized] = newIsAuthorized;
        emit EventsLib.SetIsAuthorized(msg.sender, authorized, newIsAuthorized, onBehalf);
    }

    function flashLoan(address[] calldata tokens, uint256[] calldata assets, address callback, bytes calldata data)
        external
    {
        require(tokens.length == assets.length, InconsistentInput());
        emit EventsLib.FlashLoan(msg.sender, tokens, assets, callback);
        for (uint256 i = 0; i < tokens.length; i++) {
            SafeTransferLib.safeTransfer(tokens[i], callback, assets[i]);
        }
        require(
            IFlashLoanCallback(callback).onFlashLoan(msg.sender, tokens, assets, data) == CALLBACK_SUCCESS,
            WrongFlashLoanCallbackReturnValue()
        );
        for (uint256 i = 0; i < tokens.length; i++) {
            SafeTransferLib.safeTransferFrom(tokens[i], callback, address(this), assets[i]);
        }
    }

    /// @dev Returns the market id and creates the market if it doesn't exist yet.
    function touchMarket(Market memory market) public returns (bytes32) {
        bytes32 id = toId(market);
        if (marketState[id].tickSpacing == 0) {
            require(market.maturity <= block.timestamp + 100 * 365 days, MaturityTooFar());
            require(market.collateralParams.length == 1, InvalidCollateralParams());
            require(market.collateralParams[0].token != address(0), InvalidCollateralParams());
            require(market.maxStrike > 0, InvalidMaxStrike());
            require(market.penaltyPct <= WAD, InvalidPenaltyPct());

            MarketState storage _marketState = marketState[id];
            _marketState.tickSpacing = DEFAULT_TICK_SPACING;
            uint16[7] memory _defaultSettlementFeeCbp = defaultSettlementFeeCbp[market.loanToken];
            _marketState.settlementFeeCbp0 = _defaultSettlementFeeCbp[0];
            _marketState.settlementFeeCbp1 = _defaultSettlementFeeCbp[1];
            _marketState.settlementFeeCbp2 = _defaultSettlementFeeCbp[2];
            _marketState.settlementFeeCbp3 = _defaultSettlementFeeCbp[3];
            _marketState.settlementFeeCbp4 = _defaultSettlementFeeCbp[4];
            _marketState.settlementFeeCbp5 = _defaultSettlementFeeCbp[5];
            _marketState.settlementFeeCbp6 = _defaultSettlementFeeCbp[6];
            _marketState.continuousFee = defaultContinuousFee[market.loanToken];
            IdLib.storeInCode(market, INITIAL_CHAIN_ID);

            emit EventsLib.MarketCreated(market, id);
        }
        return id;
    }

    /// SLASHING AND CONTINUOUS FEE ACCRUAL ///

    /// @dev Expects the id to correspond to the market's id.
    /// @dev Returns the new credit, new pending fee, and accrued fee after having updated the position.
    function updatePositionView(Market memory market, bytes32 id, address user)
        public
        view
        returns (uint128, uint128, uint128)
    {
        Position storage _position = position[id][user];
        uint128 credit = _position.credit;
        uint128 _pendingFee = _position.pendingFee;
        uint256 accrualEnd = UtilsLib.min(block.timestamp, market.maturity);
        uint128 _lastAccrual = _position.lastAccrual;
        // forge-lint: disable-next-item(unsafe-typecast) as fee <= pending <= credit which are uint128 position fields
        uint128 fee = _lastAccrual < market.maturity
            ? uint128(_pendingFee.mulDivDown(accrualEnd - _lastAccrual, market.maturity - _lastAccrual))
            : 0;
        // forge-lint: disable-next-item(unsafe-typecast) as credit and pending are <= uint128 position fields
        return (credit - fee, _pendingFee - fee, fee);
    }

    /// @dev Slashes the position and accrues the continuous fee.
    /// @dev Returns the new credit, new pending fee, and accrued fee after having updated the position.
    function updatePosition(Market memory market, address user) external returns (uint128, uint128, uint128) {
        bytes32 id = toId(market);
        require(marketState[id].tickSpacing > 0, MarketNotCreated());
        return _updatePosition(market, id, user);
    }

    /// @dev Expects the market to be touched.
    /// @dev Expects the id to correspond to the market's id.
    /// @dev Returns the new credit, new pending fee, and accrued fee after having updated the position.
    function _updatePosition(Market memory market, bytes32 id, address user)
        internal
        returns (uint128, uint128, uint128)
    {
        Position storage _position = position[id][user];
        (uint128 newCredit, uint128 newPendingFee, uint128 accruedFee) = updatePositionView(market, id, user);

        uint128 creditDecrease = _position.credit - newCredit;
        uint128 pendingFeeDecrease = _position.pendingFee - newPendingFee;

        _position.credit = newCredit;
        _position.pendingFee = newPendingFee;
        _position.lastAccrual = uint128(block.timestamp);
        marketState[id].continuousFeeCredit += UtilsLib.toUint128(accruedFee);

        emit EventsLib.UpdatePosition(id, user, creditDecrease, pendingFeeDecrease, accruedFee);

        return (newCredit, newPendingFee, accruedFee);
    }

    function hasCredit(bytes32 id, address user) internal view returns (bool) {
        return position[id][user].credit > 0;
    }

    /// OTHER VIEW FUNCTIONS ///

    function collateralBitmap(bytes32 id, address user) external view returns (uint128) {
        return position[id][user].collateralBitmap;
    }

    function collateral(bytes32 id, address user, uint256 index) external view returns (uint128) {
        return position[id][user].collateral[index];
    }

    function pendingTakes(bytes32 pendingId) external view returns (PendingTake memory) {
        return _pendingTakes[pendingId];
    }

    function loans(bytes32 loanId) external view returns (Loan memory) {
        return _loans[loanId];
    }

    function borrowerLoan(bytes32 id, address borrower) external view returns (bytes32) {
        return _borrowerLoan[id][borrower];
    }

    function activeBorrowerLoanCount(bytes32 id, address borrower) external view returns (uint256) {
        return _activeBorrowerLoans[id][borrower].length;
    }

    function activeBorrowerLoanIds(bytes32 id, address borrower, uint256 index) external view returns (bytes32) {
        return _activeBorrowerLoans[id][borrower][index];
    }

    function marketLoanCount(bytes32 id) external view returns (uint256) {
        return _marketLoanIds[id].length;
    }

    function marketLoanIds(bytes32 id, uint256 index) external view returns (bytes32) {
        return _marketLoanIds[id][index];
    }

    function toId(Market memory market) public view returns (bytes32) {
        return IdLib.toId(market, INITIAL_CHAIN_ID, address(this));
    }

    /// @dev Reverts if the id is not a valid id of a touched market.
    /// @dev Returns the market corresponding to the given id.
    function toMarket(bytes32 id) public view returns (Market memory) {
        require(marketState[id].tickSpacing > 0, MarketNotCreated());
        address create2Address = address(uint160(uint256(id)));
        return abi.decode(create2Address.code, (Market));
    }

    function creditOf(bytes32 id, address user) external view returns (uint128) {
        return position[id][user].credit;
    }

    function debtOf(bytes32 id, address user) external view returns (uint128) {
        return position[id][user].debt;
    }

    function totalUnits(bytes32 id) external view returns (uint128) {
        return marketState[id].totalUnits;
    }

    function tickSpacing(bytes32 id) external view returns (uint8) {
        return marketState[id].tickSpacing;
    }

    function withdrawable(bytes32 id) external view returns (uint128) {
        return marketState[id].withdrawable;
    }

    /// @dev The settlement fee cbp values are 0 until the market is created, then set to the default value.
    function settlementFeeCbps(bytes32 id) external view returns (uint16[7] memory) {
        return [
            marketState[id].settlementFeeCbp0,
            marketState[id].settlementFeeCbp1,
            marketState[id].settlementFeeCbp2,
            marketState[id].settlementFeeCbp3,
            marketState[id].settlementFeeCbp4,
            marketState[id].settlementFeeCbp5,
            marketState[id].settlementFeeCbp6
        ];
    }

    /// @dev The continuous fee is 0 until the market is created, then set to the default value.
    function continuousFee(bytes32 id) external view returns (uint32) {
        return marketState[id].continuousFee;
    }

    function continuousFeeCredit(bytes32 id) external view returns (uint128) {
        return marketState[id].continuousFeeCredit;
    }

    function pendingFee(bytes32 id, address user) external view returns (uint128) {
        return position[id][user].pendingFee;
    }

    function lastAccrual(bytes32 id, address user) external view returns (uint128) {
        return position[id][user].lastAccrual;
    }

    /// @dev Returns the settlement fee using piecewise linear interpolation between breakpoints.
    function settlementFee(bytes32 id, uint256 timeToMaturity) public view returns (uint256) {
        MarketState storage _marketState = marketState[id];
        require(_marketState.tickSpacing > 0, MarketNotCreated());

        if (timeToMaturity >= 360 days) return _marketState.settlementFeeCbp6 * CBP;

        // forgefmt: disable-start
        (uint256 start, uint256 end, uint256 feeLower, uint256 feeUpper) =
            timeToMaturity < 1 days   ? (  0 days,   1 days, _marketState.settlementFeeCbp0 * CBP, _marketState.settlementFeeCbp1 * CBP) :
            timeToMaturity < 7 days   ? (  1 days,   7 days, _marketState.settlementFeeCbp1 * CBP, _marketState.settlementFeeCbp2 * CBP) :
            timeToMaturity < 30 days  ? (  7 days,  30 days, _marketState.settlementFeeCbp2 * CBP, _marketState.settlementFeeCbp3 * CBP) :
            timeToMaturity < 90 days  ? ( 30 days,  90 days, _marketState.settlementFeeCbp3 * CBP, _marketState.settlementFeeCbp4 * CBP) :
            timeToMaturity < 180 days ? ( 90 days, 180 days, _marketState.settlementFeeCbp4 * CBP, _marketState.settlementFeeCbp5 * CBP) :
                                        (180 days, 360 days, _marketState.settlementFeeCbp5 * CBP, _marketState.settlementFeeCbp6 * CBP);
        // forgefmt: disable-end

        return (feeLower * (end - timeToMaturity) + feeUpper * (timeToMaturity - start)) / (end - start);
    }
}
