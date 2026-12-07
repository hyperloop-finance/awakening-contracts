// SPDX-License-Identifier: MIT
pragma solidity ^0.8.0;

import {SignedCollateralTest} from "./SignedCollateralTest.sol";
import {HashLib} from "../src/ratifiers/libraries/HashLib.sol";
import {Signature, IEcrecoverRatifier} from "../src/ratifiers/interfaces/IEcrecoverRatifier.sol";
import {IAwakening} from "../src/interfaces/IAwakening.sol";

contract OfferMaxLtvTest is SignedCollateralTest {
    function testBorrowPriceDropRejectsWithoutMovingFunds() public {
        _fund(30_000e6, 1e8);
        offer.maxLtv = 5e17;
        oracle1.setPrice(500e36); // $50,000/BTC, BTC8 and USDC6.
        vm.expectRevert(IAwakening.MaxLtvExceeded.selector);
        _fill(30_000e6, 1e8);
        assertEq(loanToken.balanceOf(lender), 30_000e6 + 10);
        assertEq(collateralToken1.balanceOf(borrower), 1e8);
        assertEq(awakening.consumed(borrower, offer.group), 0);
        assertEq(awakening.pendingNonce(), 0);
    }

    function testBorrowAtBoundaryPassesAndStoresSignedLimit() public {
        _fund(30_000e6, 1e8);
        offer.maxLtv = 5e17;
        oracle1.setPrice(600e36);
        bytes32 pending = _fill(30_000e6, 1e8);
        assertEq(awakening.pendingTakes(pending).offer.maxLtv, 5e17);
        assertEq(awakening.consumed(borrower, offer.group), 30_000e6);
    }

    function testLendOfferUsesSameLimit() public {
        _fund(30_000e6, 1e8);
        offer.buy = true;
        offer.maker = lender;
        offer.maxCollateral = 0;
        offer.receiverIfMakerIsSeller = address(0);
        offer.maxLtv = 5e17;
        oracle1.setPrice(500e36);
        vm.expectRevert(IAwakening.MaxLtvExceeded.selector);
        vm.prank(borrower);
        awakening.takeInit(offer, "", 30_000e6, 1e8, borrower);
        oracle1.setPrice(600e36);
        vm.prank(borrower);
        awakening.takeInit(offer, "", 30_000e6, 1e8, borrower);
    }

    function testZeroLimitExplicitlyDisablesOracleCheck() public {
        _fund(10, 17);
        offer.maxLtv = 0;
        oracle1.setPrice(0);
        _fill(10, 17);
    }

    function testLimitAboveOneRejected() public {
        _fund(10, 17);
        offer.maxLtv = 1e18 + 1;
        vm.expectRevert(IAwakening.InvalidMaxLtv.selector);
        _fill(10, 17);
    }

    function testZeroPriceRejectedWhenLimitActive() public {
        _fund(10, 17);
        offer.maxLtv = 5e17;
        oracle1.setPrice(0);
        vm.expectRevert(IAwakening.InvalidOraclePrice.selector);
        _fill(10, 17);
    }

    function testRevertingOracleCannotBypassLimit() public {
        _fund(10, 17);
        offer.maxLtv = 5e17;
        vm.mockCallRevert(
            address(oracle1), abi.encodeWithSignature("price()"), abi.encodeWithSignature("Error(string)", "offline")
        );
        vm.expectRevert(bytes("offline"));
        _fill(10, 17);
    }

    function testPartialFillRechecksPriceAndCancelRestoresBudgets() public {
        _fund(30_000e6, 1e8);
        offer.maxLtv = 5e17;
        oracle1.setPrice(600e36);
        bytes32 first = _fill(15_000e6, 5e7);
        oracle1.setPrice(500e36);
        vm.expectRevert(IAwakening.MaxLtvExceeded.selector);
        _fill(15_000e6, 5e7);
        vm.prank(keeper);
        awakening.cancelTake(first);
        assertEq(awakening.consumed(borrower, offer.group), 0);
        assertEq(awakening.consumedCollateral(borrower, offer.group), 0);
        oracle1.setPrice(600e36);
        _fill(30_000e6, 1e8);
    }

    function testLegacyTakeRejectsConstrainedLendOffer() public {
        _fund(10, 17);
        offer.buy = true;
        offer.maker = lender;
        offer.maxCollateral = 0;
        offer.maxLtv = 5e17;
        vm.expectRevert(IAwakening.LtvRequiresTakeInit.selector);
        take(10, borrower, offer);
    }

    function testLtvUsesPrincipalNotMaturityDebt() public {
        _fund(100e6, 1e8);
        offer.tick = 2908; // Accessible price below 0.5: 100 debt units buy less than 50 principal.
        offer.maxLtv = 5e17;
        oracle1.setPrice(1e36); // collateral value = 100 USDC.
        _fill(100e6, 1e8);
    }

    function testLtvCannotRoundAboveSignedLimit() public {
        _fund(1, 3);
        offer.maxLtv = 333333333333333333;
        vm.expectRevert(IAwakening.MaxLtvExceeded.selector);
        _fill(1, 3); // allowed assets floor(3 * 0.333333333333333333) = 0.
    }

    function testFuzzMaxLtvBoundary(uint64 value, uint64 ratio) public {
        uint256 c = bound(value, 2, 1e18);
        uint256 ltv = bound(ratio, 1e16, 1e18);
        uint256 allowed = c * ltv / 1e18;
        vm.assume(allowed > 0);
        _fund(allowed + 1, c);
        offer.buy = true;
        offer.maker = lender;
        offer.maxCollateral = 0;
        offer.maxLtv = ltv;
        vm.expectRevert(IAwakening.MaxLtvExceeded.selector);
        vm.prank(borrower);
        awakening.takeInit(offer, "", allowed + 1, c, borrower);
        vm.prank(borrower);
        awakening.takeInit(offer, "", allowed, c, borrower);
    }

    function testSignedLtvCannotBeLoosenedOrDisabled() public {
        _fund(30_000e6, 1e8);
        offer.maxLtv = 5e17;
        oracle1.setPrice(600e36);
        offer.ratifier = address(ecrecoverRatifier);
        bytes32 root = HashLib.hashOffer(offer);
        Signature memory sig = signature(root, privateKey[borrower], address(ecrecoverRatifier), 0);
        bytes memory data = abi.encode(sig, root, uint256(0), new bytes32[](0));
        offer.maxLtv = 6e17;
        vm.expectRevert(IEcrecoverRatifier.InvalidProof.selector);
        vm.prank(lender);
        awakening.takeInit(offer, data, 30_000e6, 1e8, lender);
        offer.maxLtv = 0;
        vm.expectRevert(IEcrecoverRatifier.InvalidProof.selector);
        vm.prank(lender);
        awakening.takeInit(offer, data, 30_000e6, 1e8, lender);
        offer.maxLtv = 5e17;
        vm.prank(lender);
        awakening.takeInit(offer, data, 30_000e6, 1e8, lender);
    }

    function testPriceMoveAfterEscrowDoesNotBlockProtectionCompletion() public {
        _fund(30_000e6, 1e8);
        offer.maxLtv = 5e17;
        oracle1.setPrice(600e36);
        bytes32 pending = _fill(30_000e6, 1e8);
        oracle1.setPrice(400e36);
        bytes32 trade = _tradeId();
        bytes memory attestation = _attestation(30_000e6, 1e8, trade);
        vm.prank(keeper);
        awakening.completeTake(pending, 10e6, trade, attestation);
        assertEq(awakening.debtOf(id, borrower), 30_000e6);
        assertEq(loanToken.balanceOf(borrower), 29_990e6);
    }

    function testLendAssetsCapAlsoEnforcesLtv() public {
        _fund(30_000e6, 1e8);
        offer.buy = true;
        offer.maker = lender;
        offer.receiverIfMakerIsSeller = address(0);
        offer.maxUnits = 0;
        offer.maxAssets = 30_000e6;
        offer.maxCollateral = 0;
        offer.maxLtv = 5e17;
        oracle1.setPrice(500e36);
        vm.expectRevert(IAwakening.MaxLtvExceeded.selector);
        vm.prank(borrower);
        awakening.takeInit(offer, "", 30_000e6, 1e8, borrower);
        oracle1.setPrice(600e36);
        vm.prank(borrower);
        awakening.takeInit(offer, "", 30_000e6, 1e8, borrower);
        assertEq(awakening.consumed(lender, offer.group), 30_000e6);
    }

    function testLtvValuationSupportsOverflowingIntermediateProduct() public {
        uint256 cap = 1e40;
        _fund(100, cap);
        offer.maxLtv = 5e17;
        oracle1.setPrice(1e40); // product > uint256; divided result fits.
        bytes32 pending = _fill(100, cap);
        vm.prank(keeper);
        awakening.cancelTake(pending);
        assertEq(collateralToken1.balanceOf(borrower), cap);
    }
    function testSchemaVersionDistinguishesLegacyClients() public view {
        assertEq(awakening.BORROW_TERMS_VERSION(), 2);
    }
}
