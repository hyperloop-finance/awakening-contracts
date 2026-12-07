// SPDX-License-Identifier: MIT
pragma solidity ^0.8.0;

import {TwoStepTakeTest} from "./TwoStepTakeTest.sol";
import {IAwakening, Offer} from "../src/interfaces/IAwakening.sol";
import {HashLib} from "../src/ratifiers/libraries/HashLib.sol";
import {IEcrecoverRatifier, Signature} from "../src/ratifiers/interfaces/IEcrecoverRatifier.sol";
import {EventsLib} from "../src/libraries/EventsLib.sol";
import {FullMath} from "../src/libraries/FullMath.sol";

contract SignedCollateralTest is TwoStepTakeTest {
    function _fund(uint256 maxUnits, uint256 cap) internal {
        offer.maxUnits = maxUnits;
        offer.maxCollateral = cap;
        deal(address(loanToken), lender, _buyerAssets(maxUnits) + 10);
        deal(address(collateralToken1), borrower, cap);
    }

    function _fill(uint256 units, uint256 collateral) internal returns (bytes32) {
        vm.prank(lender);
        return awakening.takeInit(offer, "", units, collateral, lender);
    }

    function testSignedCapTamperingRejected() public {
        _fund(10, 17);
        offer.ratifier = address(ecrecoverRatifier);
        bytes32 root = HashLib.hashOffer(offer);
        Signature memory sig = signature(root, privateKey[borrower], address(ecrecoverRatifier), 0);
        bytes memory data = abi.encode(sig, root, uint256(0), new bytes32[](0));
        offer.maxCollateral = 18;
        vm.expectRevert(IEcrecoverRatifier.InvalidProof.selector);
        vm.prank(lender);
        awakening.takeInit(offer, data, 10, 18, lender);
        offer.maxCollateral = 17;
        vm.prank(lender);
        awakening.takeInit(offer, data, 10, 17, lender);
        assertEq(awakening.consumedCollateral(borrower, offer.group), 17);
    }

    function testOverAndUnderCollateralRejected() public {
        _fund(10, 17);
        vm.expectRevert(IAwakening.InvalidCollateral.selector);
        _fill(5, 9);
        vm.expectRevert(IAwakening.InvalidCollateral.selector);
        _fill(5, 7);
        _fill(5, 8);
        assertEq(awakening.consumed(borrower, offer.group), 5);
        assertEq(awakening.consumedCollateral(borrower, offer.group), 8);
    }

    function testFuzzSplitFillsExactlyRespectBothCaps(uint128 units, uint128 cap, uint128 first) public {
        units = uint128(bound(units, 2, 1e24));
        cap = uint128(bound(cap, units, 1e24));
        first = uint128(bound(first, 1, units - 1));
        _fund(units, cap);
        uint256 firstCollateral = uint256(first) * cap / units;
        _fill(first, firstCollateral);
        _fill(units - first, cap - firstCollateral);
        assertEq(awakening.consumed(borrower, offer.group), units);
        assertEq(awakening.consumedCollateral(borrower, offer.group), cap);
        assertEq(collateralToken1.balanceOf(borrower), 0);
        vm.expectRevert(IAwakening.ConsumedUnits.selector);
        _fill(1, 1);
    }

    function testCancelEarlierFillCanRefillAllRemainingUnits() public {
        _fund(3, 5);
        bytes32 first = _fill(1, 1);
        _fill(1, 2);
        vm.prank(keeper);
        awakening.cancelTake(first);
        assertEq(awakening.consumed(borrower, offer.group), 1);
        assertEq(awakening.consumedCollateral(borrower, offer.group), 2);
        assertEq(collateralToken1.balanceOf(borrower), 3);
        vm.expectRevert(IAwakening.InvalidCollateral.selector);
        _fill(1, 2); // The old cumulative formula would charge two here.
        _fill(1, 1);
        _fill(1, 2);
        assertEq(awakening.consumed(borrower, offer.group), 3);
        assertEq(awakening.consumedCollateral(borrower, offer.group), 5);
        assertEq(collateralToken1.balanceOf(borrower), 0);
    }

    function testFuzzNonLifoCancellationLeavesExactlyFillableRemainder(uint128 units, uint128 cap) public {
        units = uint128(bound(units, 3, 1e24));
        cap = uint128(bound(cap, units, 1e24));
        _fund(units, cap);
        uint256 firstCollateral = uint256(cap) / units;
        bytes32 first = _fill(1, firstCollateral);
        uint256 secondCollateral = (uint256(cap) - firstCollateral) / (units - 1);
        _fill(1, secondCollateral);
        vm.prank(keeper);
        awakening.cancelTake(first);
        _fill(units - 1, cap - secondCollateral);
        assertEq(awakening.consumed(borrower, offer.group), units);
        assertEq(awakening.consumedCollateral(borrower, offer.group), cap);
        assertEq(collateralToken1.balanceOf(borrower), 0);
    }

    function testSharedGroupCannotResetCollateralBudgetWithDifferentTerms() public {
        _fund(3, 5);
        _fill(2, 3);
        offer.maxCollateral = 2;
        vm.expectRevert(IAwakening.ConsumedCollateral.selector);
        _fill(1, 1);
        assertEq(awakening.consumedCollateral(borrower, offer.group), 3);
    }

    function testCompletedTakeStillConsumesCollateralBudget() public {
        _fund(3, 5);
        bytes32 pendingId = _fill(3, 5);
        bytes32 tradeId = _tradeId();
        bytes memory attestation = _attestation(3, 5, tradeId);
        vm.prank(keeper);
        awakening.completeTake(pendingId, 0, tradeId, attestation);
        assertEq(awakening.consumedCollateral(borrower, offer.group), 5);
        vm.prank(keeper);
        vm.expectRevert(IAwakening.PendingTakeNotFound.selector);
        awakening.cancelTake(pendingId);
    }

    function testCancelLastFillRestoresExactBudgetAndCanRefill() public {
        _fund(3, 5);
        _fill(1, 1);
        bytes32 last = _fill(2, 4);
        vm.prank(keeper);
        awakening.cancelTake(last);
        assertEq(awakening.consumed(borrower, offer.group), 1);
        assertEq(awakening.consumedCollateral(borrower, offer.group), 1);
        assertEq(collateralToken1.balanceOf(borrower), 4);
        _fill(2, 4);
        assertEq(awakening.consumedCollateral(borrower, offer.group), 5);
    }

    function testLegacyTakeCannotBypassSignedCollateral() public {
        _fund(10, 17);
        vm.expectRevert(IAwakening.InvalidOfferCaps.selector);
        take(10, lender, offer);
    }

    function testBorrowMakerRequiresPositiveUnitAndCollateralCaps() public {
        _fund(10, 0);
        vm.expectRevert(IAwakening.InvalidOfferCaps.selector);
        _fill(1, 1);
        offer.maxAssets = 10;
        offer.maxUnits = 0;
        offer.maxCollateral = 17;
        vm.expectRevert(IAwakening.InvalidOfferCaps.selector);
        _fill(1, 1);
    }

    function testLendOfferRejectsCollateralCap() public {
        _fund(10, 17);
        offer.buy = true;
        offer.maker = lender;
        vm.expectRevert(IAwakening.InvalidOfferCaps.selector);
        vm.prank(borrower);
        awakening.takeInit(offer, "", 1, 1, borrower);
    }

    function testZeroUnitsCannotLockCollateral() public {
        _fund(10, 17);
        vm.expectRevert(IAwakening.ZeroUnits.selector);
        _fill(0, 1);
    }

    function testCollateralCalculationSupportsOverflowingIntermediateProduct() public {
        uint256 units = type(uint128).max;
        uint256 cap = type(uint256).max;
        _fund(units, cap);
        bytes32 pendingId = _fill(units, cap);
        assertEq(awakening.consumedCollateral(borrower, offer.group), cap);
        assertEq(collateralToken1.balanceOf(borrower), 0);
        vm.prank(keeper);
        awakening.cancelTake(pendingId);
        assertEq(collateralToken1.balanceOf(borrower), cap);
        assertEq(awakening.consumedCollateral(borrower, offer.group), 0);
    }

    function testBudgetEventsReconstructInitAndCancellation() public {
        _fund(3, 5);
        vm.expectEmit(true, true, false, true, address(awakening));
        emit EventsLib.CollateralBudgetUpdated(borrower, offer.group, 1);
        bytes32 first = _fill(1, 1);
        vm.expectEmit(true, true, false, true, address(awakening));
        emit EventsLib.CollateralBudgetUpdated(borrower, offer.group, 5);
        _fill(2, 4);
        vm.expectEmit(true, true, false, true, address(awakening));
        emit EventsLib.CollateralBudgetUpdated(borrower, offer.group, 4);
        vm.prank(keeper);
        awakening.cancelTake(first);
    }

    function testFullPrecisionStrikeRoundUp() public pure {
        assertEq(FullMath.mulDivUp(type(uint128).max, 1e36, type(uint256).max), 1);
        assertEq(FullMath.mulDivUp(6, 7, 3), 14);
        assertEq(FullMath.mulDivUp(6, 7, 4), 11);
        assertEq(
            FullMath.mulDivUp(type(uint256).max - 1, type(uint256).max - 1, type(uint256).max), type(uint256).max - 1
        );
    }

    function testFullPrecisionCollateralMath() public pure {
        assertEq(
            FullMath.mulDivDown(type(uint256).max - 1, type(uint256).max, type(uint256).max), type(uint256).max - 1
        );
    }
}
