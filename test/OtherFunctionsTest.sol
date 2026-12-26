// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (c) 2025 Morpho Association
pragma solidity ^0.8.0;

import {IAwakening, Market, CollateralParams} from "../src/interfaces/IAwakening.sol";
import {
    IBuyCallback,
    ISellCallback,
    IRepayCallback,
    IFlashLoanCallback
} from "../src/interfaces/ICallbacks.sol";
import {Awakening} from "../src/core/Awakening.sol";
import {IdLib} from "../src/libraries/IdLib.sol";
import {EventsLib} from "../src/libraries/EventsLib.sol";

import {ERC20} from "./erc20s/ERC20.sol";
import {RevertingOracle} from "./helpers/RevertingOracle.sol";
import {BaseTest, MAX_TEST_AMOUNT} from "./BaseTest.sol";
import {MAX_CONTINUOUS_FEE, CALLBACK_SUCCESS} from "../src/libraries/ConstantsLib.sol";
import {UtilsLib} from "../src/libraries/UtilsLib.sol";

// Collateral = units / lltv (~1.33x). Some tests add additional collateral on top.
// To keep total collateral within uint128, we cap amounts at type(uint128).max / 3.
uint256 constant MAX_UNITS = MAX_TEST_AMOUNT / 3;

contract OtherFunctionsTest is BaseTest {
    using UtilsLib for uint256;

    Market internal market;
    bytes32 internal id;

    function setUp() public override {
        super.setUp();

        market.loanToken = address(loanToken);
        market.maturity = vm.getBlockTimestamp() + 100;
        market.maxStrike = type(uint256).max;
        market.penaltyPct = 5e16;
        market.collateralParams
            .push(
                CollateralParams({
                    token: address(collateralToken1),
                    
                    
                    oracle: address(oracle1)
                })
            );
                market.collateralParams = sortCollateralParams(market.collateralParams);

        vm.prank(borrower);

        awakening.setIsAuthorized(address(this), true, borrower);

        id = toId(market);
    }

    function testWithdrawCollateralWithDebtReverts(uint256 additionalCollateral, uint256 withdraw, uint256 units)
        public
    {
        units = bound(units, 1, MAX_UNITS);
        additionalCollateral = bound(additionalCollateral, 1, MAX_UNITS);
        address collateralToken = market.collateralParams[0].token;
        collateralize(market, borrower, units);
        setupMarket(market, units);
        deal(collateralToken, address(this), additionalCollateral);

        vm.expectEmit();
        emit EventsLib.SupplyCollateral(address(this), id, collateralToken, additionalCollateral, borrower);

        awakening.supplyCollateral(market, 0, additionalCollateral, borrower);
        withdraw = bound(withdraw, 1, additionalCollateral);

        // Non-liquidative: collateral cannot be withdrawn while the borrower has debt.
        vm.prank(borrower);
        vm.expectRevert(IAwakening.HasOutstandingDebt.selector);
        awakening.withdrawCollateral(market, 0, withdraw, borrower, borrower);
    }

    function testRepay(uint256 units, uint256 repaid) public {
        // Note that if this changes the values when the input is in the bounds, it will break withdraw tests.
        units = bound(units, 0, MAX_UNITS);
        repaid = bound(repaid, 0, units);
        collateralize(market, borrower, units);
        setupMarket(market, units);
        skip(99);
        deal(address(loanToken), address(borrower), repaid);

        vm.expectEmit();
        emit EventsLib.Repay(borrower, id, repaid, borrower, borrower);

        vm.prank(borrower);
        awakening.repay(market, repaid, borrower, address(0), hex"");

        assertEq(awakening.debtOf(id, borrower), units - repaid);
        assertEq(awakening.withdrawable(id), repaid);
        assertEq(loanToken.balanceOf(address(awakening)), repaid);
        assertEq(loanToken.balanceOf(borrower), 0);
    }

    function testRepayCallback(uint256 units, uint256 repaid, bytes memory data, address caller) public {
        units = bound(units, 1, MAX_UNITS);
        repaid = bound(repaid, 1, units);
        collateralize(market, borrower, units);
        setupMarket(market, units);
        skip(99);

        RepayCallback callback = new RepayCallback();
        deal(address(loanToken), address(callback), repaid);
        vm.prank(borrower);
        awakening.setIsAuthorized(caller, true, borrower);
        vm.prank(address(callback));
        loanToken.approve(address(awakening), repaid);

        vm.prank(caller);
        awakening.repay(market, repaid, borrower, address(callback), data);

        assertEq(awakening.debtOf(id, borrower), units - repaid);
        assertEq(callback.recordedId(), id, "id");
        assertEq(toId(callback.recordedMarket()), id, "market");
        assertEq(callback.recordedOnBehalf(), borrower, "onBehalf");
        assertEq(callback.recordedUnits(), repaid, "units");
        assertEq(callback.recordedData(), data, "data");
    }

    function testWithdraw(uint256 units, uint256 withdraw) public {
        units = bound(units, 1, MAX_UNITS);
        withdraw = bound(withdraw, 1, units);
        testRepay(units, withdraw);

        vm.prank(lender);
        awakening.withdraw(market, withdraw, lender, lender);

        assertEq(awakening.creditOf(id, lender), units - withdraw, "creditOf");
        assertEq(awakening.withdrawable(id), 0, "withdrawable");
        assertEq(awakening.totalUnits(id), units - withdraw, "totalUnits");
        assertEq(loanToken.balanceOf(address(awakening)), 0, "balance of awakening");
        assertEq(loanToken.balanceOf(lender), withdraw, "balance of lender");
    }

    function testWithdrawToReceiver(uint256 units, uint256 withdraw) public {
        units = bound(units, 1, MAX_UNITS);
        withdraw = bound(withdraw, 1, units);
        testRepay(units, withdraw);
        address receiver = makeAddr("receiver");

        vm.prank(lender);
        awakening.withdraw(market, withdraw, lender, receiver);

        assertEq(loanToken.balanceOf(lender), 0, "balance of lender");
        assertEq(loanToken.balanceOf(receiver), withdraw, "balance of receiver");
    }

    function testWithdrawCollateralToReceiver(uint256 supply, uint256 withdraw) public {
        supply = bound(supply, 1, MAX_UNITS);
        withdraw = bound(withdraw, 1, supply);
        address collateralToken = market.collateralParams[0].token;
        address receiver = makeAddr("receiver");
        deal(collateralToken, address(this), supply);
        awakening.supplyCollateral(market, 0, supply, address(this));

        awakening.withdrawCollateral(market, 0, withdraw, address(this), receiver);

        assertEq(ERC20(collateralToken).balanceOf(address(this)), 0, "balance of this");
        assertEq(ERC20(collateralToken).balanceOf(receiver), withdraw, "balance of receiver");
    }

    function testSetConsumed(address user, bytes32 group, uint256 amount) public {
        vm.expectEmit();
        emit EventsLib.SetConsumed(user, group, amount, user);

        vm.prank(user);
        awakening.setConsumed(group, amount, user);
        assertEq(awakening.consumed(user, group), amount, "consumed");
    }

    function testSetConsumedIncreasing(address user, bytes32 group, uint256 amount0, uint256 amount1) public {
        amount0 = bound(amount0, 0, type(uint256).max - 1);
        amount1 = bound(amount1, amount0, type(uint256).max);

        vm.prank(user);
        awakening.setConsumed(group, amount0, user);
        assertEq(awakening.consumed(user, group), amount0, "consumed 0");

        vm.prank(user);
        awakening.setConsumed(group, amount1, user);
        assertEq(awakening.consumed(user, group), amount1, "consumed 1");
    }

    function testSetConsumedDecreasingReverts(address user, bytes32 group, uint256 amount0, uint256 amount1) public {
        amount0 = bound(amount0, 1, type(uint256).max);
        amount1 = bound(amount1, 0, amount0 - 1);

        vm.prank(user);
        awakening.setConsumed(group, amount0, user);

        vm.prank(user);
        vm.expectRevert(IAwakening.AlreadyConsumed.selector);
        awakening.setConsumed(group, amount1, user);
    }

    function testTouchMarket(Market memory _market) public {
        vm.assume(_market.collateralParams.length > 0);
        _market = validMarket(_market);

        awakening.setDefaultContinuousFee(_market.loanToken, MAX_CONTINUOUS_FEE);
        for (uint256 i = 0; i < 7; i++) {
            awakening.setDefaultSettlementFee(_market.loanToken, i, maxSettlementFee(i));
        }

        bytes32 _id = toId(_market);
        vm.expectEmit();
        emit EventsLib.MarketCreated(_market, _id);

        assertEq(awakening.touchMarket(_market), _id, "id");
        assertEq(awakening.tickSpacing(_id) > 0, true, "market created");
        uint16[7] memory fees = awakening.settlementFeeCbps(_id);
        for (uint256 i = 0; i < 7; i++) {
            assertEq(fees[i], awakening.defaultSettlementFeeCbp(_market.loanToken, i), "fees");
            assertGt(fees[i], 0, "fee nonzero");
        }
        assertEq(awakening.continuousFee(_id), MAX_CONTINUOUS_FEE, "continuousFee");
    }

    function testToMarket(Market memory _market) public {
        vm.assume(_market.collateralParams.length > 0);
        _market = validMarket(_market);

        bytes32 _id = awakening.touchMarket(_market);
        Market memory marketFromId = awakening.toMarket(_id);
        assertEq(_market.loanToken, marketFromId.loanToken, "loanToken");
        assertEq(_market.maturity, marketFromId.maturity, "maturity");
        assertEq(_market.collateralParams.length, marketFromId.collateralParams.length, "collateralParams length");
        for (uint256 i = 0; i < marketFromId.collateralParams.length; i++) {
            assertEq(_market.collateralParams[i].token, marketFromId.collateralParams[i].token, "collateral token");
            assertEq(_market.collateralParams[i].oracle, marketFromId.collateralParams[i].oracle, "oracle");
        }
    }

    function testToId(Market memory _market) public view {
        _market = validMarket(_market);

        bytes32 expected = toId(_market);
        bytes32 actual = awakening.toId(_market);
        assertEq(actual, expected, "toId mismatch");
    }

    function testToIdStableAcrossHardfork(Market memory _market, Market memory otherMarket, uint64 newChainId) public {
        vm.assume(_market.collateralParams.length > 0);
        vm.assume(newChainId != block.chainid);
        _market = validMarket(_market);

        bytes32 idBefore = awakening.touchMarket(_market);
        uint256 capturedChainId = awakening.INITIAL_CHAIN_ID();

        vm.chainId(newChainId);

        assertEq(awakening.INITIAL_CHAIN_ID(), capturedChainId, "INITIAL_CHAIN_ID changed");
        assertEq(awakening.toId(_market), idBefore, "toId changed");
        Market memory roundTrip = awakening.toMarket(idBefore);
        assertEq(keccak256(abi.encode(roundTrip)), keccak256(abi.encode(_market)), "stored market lost");

        otherMarket = validMarket(otherMarket);
        bytes32 otherId = awakening.touchMarket(otherMarket);
        Market memory otherRoundTrip = awakening.toMarket(otherId);
        assertEq(keccak256(abi.encode(otherRoundTrip)), keccak256(abi.encode(otherMarket)), "stored market lost");
    }

    function testToMarketRevertsIfNotCreated(bytes32 _id) public {
        vm.expectRevert(IAwakening.MarketNotCreated.selector);
        awakening.toMarket(_id);
    }

    function testSstore2CodeStartsWithStop(Market memory _market) public {
        vm.assume(_market.collateralParams.length > 0);
        _market = validMarket(_market);

        bytes32 _id = awakening.touchMarket(_market);
        address sstore2Address = address(uint160(uint256(_id)));

        assertGt(sstore2Address.code.length, 0, "code should exist");
        assertEq(uint8(sstore2Address.code[0]), 0x00, "first byte should be STOP opcode");
    }

    function testSupplyCollateralDoesNotCallOracle(uint256 collateral) public {
        collateral = bound(collateral, 0, MAX_TEST_AMOUNT);
        RevertingOracle revertingOracle = new RevertingOracle();
        CollateralParams[] memory collateralParams = new CollateralParams[](1);
        collateralParams[0] = CollateralParams({
            token: address(collateralToken1),
            
            
            oracle: address(revertingOracle)
        });

        Market memory marketWithRevertingOracle;
        marketWithRevertingOracle.loanToken = address(loanToken);
        marketWithRevertingOracle.maturity = vm.getBlockTimestamp() + 100;
        marketWithRevertingOracle.maxStrike = type(uint256).max;
        marketWithRevertingOracle.penaltyPct = 5e16;
        marketWithRevertingOracle.collateralParams = collateralParams;

        // Make the oracle revert.
        revertingOracle.stopOracle();

        deal(address(collateralToken1), address(this), collateral);
        awakening.supplyCollateral(marketWithRevertingOracle, 0, collateral, borrower);
    }

    function testWithdrawCollateralToZeroDoesNotCallOracle(uint256 collateral) public {
        collateral = bound(collateral, 0, MAX_TEST_AMOUNT);

        RevertingOracle revertingOracle = new RevertingOracle();
        CollateralParams[] memory collateralParams = new CollateralParams[](1);
        collateralParams[0] = CollateralParams({
            token: address(collateralToken1),
            
            
            oracle: address(revertingOracle)
        });

        Market memory marketWithRevertingOracle;
        marketWithRevertingOracle.loanToken = address(loanToken);
        marketWithRevertingOracle.maturity = vm.getBlockTimestamp() + 100;
        marketWithRevertingOracle.maxStrike = type(uint256).max;
        marketWithRevertingOracle.penaltyPct = 5e16;
        marketWithRevertingOracle.collateralParams = collateralParams;

        deal(address(collateralToken1), address(this), collateral);
        awakening.supplyCollateral(marketWithRevertingOracle, 0, collateral, borrower);

        bytes32 _id = toId(marketWithRevertingOracle);
        assertEq(awakening.collateral(_id, borrower, 0), collateral, "collateral should be set");

        revertingOracle.stopOracle();

        vm.prank(borrower);
        awakening.withdrawCollateral(marketWithRevertingOracle, 0, collateral, borrower, borrower);
    }

    function testMaturityTooFar(uint256 maturity) public {
        maturity = bound(maturity, vm.getBlockTimestamp() + 100 * 365 days + 1, type(uint256).max);
        Market memory longMarket;
        longMarket.loanToken = address(loanToken);
        longMarket.maturity = maturity;
        longMarket.maxStrike = type(uint256).max;
        longMarket.penaltyPct = 5e16;
        longMarket.collateralParams = market.collateralParams;

        vm.expectRevert(IAwakening.MaturityTooFar.selector);
        awakening.touchMarket(longMarket);
    }

    function testMarketStateGetter(Market memory _market, uint256 _defaultContinuousFee) public {
        vm.assume(_market.collateralParams.length > 0);
        _market = validMarket(_market);
        _defaultContinuousFee = bound(_defaultContinuousFee, 0, MAX_CONTINUOUS_FEE);

        awakening.setDefaultContinuousFee(_market.loanToken, _defaultContinuousFee);
        for (uint256 i = 0; i < 7; i++) {
            awakening.setDefaultSettlementFee(_market.loanToken, i, maxSettlementFee(i));
        }

        bytes32 _id = awakening.touchMarket(_market);

        (
            uint128 totalUnits,
            uint128 _withdrawable,
            uint128 _continuousFeeCredit,
            uint16 settlementFeeCbp0,
            uint16 settlementFeeCbp1,
            uint16 settlementFeeCbp2,
            uint16 settlementFeeCbp3,
            uint16 settlementFeeCbp4,
            uint16 settlementFeeCbp5,
            uint16 settlementFeeCbp6,
            uint32 _continuousFee,
            uint8 tickSpacing
        ) = awakening.marketState(_id);

        uint8 expectedTickSpacing = 4;

        assertEq(totalUnits, 0, "totalUnits");
        assertEq(_withdrawable, 0, "withdrawable");
        assertEq(_continuousFeeCredit, 0, "continuousFeeCredit");
        assertEq(_continuousFee, _defaultContinuousFee, "continuousFee");
        assertEq(tickSpacing, expectedTickSpacing, "tickSpacing");
        assertEq(settlementFeeCbp0, awakening.defaultSettlementFeeCbp(_market.loanToken, 0), "settlementFeeCbp0");
        assertEq(settlementFeeCbp1, awakening.defaultSettlementFeeCbp(_market.loanToken, 1), "settlementFeeCbp1");
        assertEq(settlementFeeCbp2, awakening.defaultSettlementFeeCbp(_market.loanToken, 2), "settlementFeeCbp2");
        assertEq(settlementFeeCbp3, awakening.defaultSettlementFeeCbp(_market.loanToken, 3), "settlementFeeCbp3");
        assertEq(settlementFeeCbp4, awakening.defaultSettlementFeeCbp(_market.loanToken, 4), "settlementFeeCbp4");
        assertEq(settlementFeeCbp5, awakening.defaultSettlementFeeCbp(_market.loanToken, 5), "settlementFeeCbp5");
        assertEq(settlementFeeCbp6, awakening.defaultSettlementFeeCbp(_market.loanToken, 6), "settlementFeeCbp6");
    }

    function testMarketStateAfterTake() public {
        awakening.setDefaultContinuousFee(address(loanToken), MAX_CONTINUOUS_FEE);

        uint256 units = 1e18;
        collateralize(market, borrower, units);
        setupMarket(market, units);

        (uint128 totalUnits,,,,,,,,,, uint32 _continuousFee, uint8 tickSpacing) = awakening.marketState(id);

        assertEq(totalUnits, units, "totalUnits after take");
        assertEq(_continuousFee, MAX_CONTINUOUS_FEE, "continuousFee after take");
        assertEq(tickSpacing, 4, "tickSpacing after take");
    }

    function testAwakeningRevertsOnCallbacks(address msgSender, bytes calldata data) public {
        bytes4[4] memory selectors = [
            IBuyCallback.onBuy.selector,
            ISellCallback.onSell.selector,
            IRepayCallback.onRepay.selector,
            IFlashLoanCallback.onFlashLoan.selector
        ];
        for (uint256 i = 0; i < selectors.length; i++) {
            vm.prank(msgSender);
            (bool success,) = address(awakening).call(abi.encodePacked(selectors[i], data));
            assertFalse(success);
        }
    }
}

contract RepayCallback {
    bytes32 public recordedId;
    Market internal _recordedMarket;
    bytes public recordedData;
    uint256 public recordedUnits;
    address public recordedOnBehalf;

    function repay(Awakening awakening, Market memory market, uint256 units, address onBehalf, bytes memory data)
        external
    {
        ERC20(market.loanToken).approve(address(awakening), units);
        awakening.repay(market, units, onBehalf, address(this), data);
    }

    function onRepay(bytes32 marketId, Market memory market, uint256 units, address onBehalf, bytes memory data)
        external
        returns (bytes32)
    {
        require(marketId == IdLib.toId(market, block.chainid, msg.sender), "wrong marketId");
        recordedId = marketId;
        _recordedMarket = market;
        recordedData = data;
        recordedUnits = units;
        recordedOnBehalf = onBehalf;
        return CALLBACK_SUCCESS;
    }

    function recordedMarket() external view returns (Market memory) {
        return _recordedMarket;
    }
}
