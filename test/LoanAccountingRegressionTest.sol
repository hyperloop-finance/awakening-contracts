// SPDX-License-Identifier: MIT
pragma solidity ^0.8.0;
import {SettlementTest} from "./SettlementTest.sol";
import {IAwakening} from "../src/interfaces/IAwakening.sol";

contract LoanAccountingRegressionTest is SettlementTest {
    function _newLoan(uint256 units, uint256 collateral) internal returns (bytes32 loanId) {
        deal(address(loanToken), lender, units);
        deal(address(collateralToken1), borrower, collateral);
        offer.group = bytes32(awakening.pendingNonce() + 1);
        offer.maxUnits = units;
        offer.maxCollateral = collateral;
        vm.prank(lender);
        loanId = awakening.takeInit(offer, "", units, collateral, lender);
        bytes32 tradeId = keccak256(abi.encode(loanId));
        bytes memory proof = _attestation(units, collateral, tradeId);
        vm.prank(keeper);
        awakening.completeTake(loanId, 0, tradeId, proof);
    }

    function testLegacyRepayCannotDesynchronizeTrackedLoan() public {
        bytes32 first = _newLoan(100, 200);
        vm.expectRevert(IAwakening.TrackedLoanRequiresSettlement.selector);
        vm.prank(borrower);
        awakening.repay(market, 100, borrower, address(0), "");
        assertEq(awakening.loans(first).lastRepaid, 0);
        assertEq(awakening.debtOf(id, borrower), 100);
    }

    function testReduceOnlyCannotCreateLoan() public {
        offer.reduceOnly = true;
        offer.maxUnits = 100;
        offer.maxCollateral = 200;
        deal(address(loanToken), lender, 100);
        deal(address(collateralToken1), borrower, 200);
        vm.expectRevert(IAwakening.MakerCreditOrDebtIncreased.selector);
        vm.prank(lender);
        awakening.takeInit(offer, "", 100, 200, lender);
    }

    function testTwoLoansSameBorrowerCanCompleteAndRepay() public {
        _newLoan(100, 200);
        _newLoan(150, 300);
        assertEq(awakening.debtOf(id, borrower), 250);
        assertEq(awakening.collateral(id, borrower, 0), 500);
        vm.prank(borrower);
        settlement.repay(id, 250);
        assertEq(awakening.debtOf(id, borrower), 0);
        assertEq(collateralToken1.balanceOf(borrower), 500);
    }

    function testReduceOnlyLendCannotCreateLoan() public {
        offer.buy = true;
        offer.maker = lender;
        offer.maxUnits = 100;
        offer.maxCollateral = 0;
        offer.reduceOnly = true;
        vm.expectRevert(IAwakening.MakerCreditOrDebtIncreased.selector);
        vm.prank(borrower);
        awakening.takeInit(offer, "", 100, 200, borrower);
        assertEq(awakening.pendingNonce(), 0);
    }

    function testTargetedPartialRepayDoesNotChangeOtherLoan() public {
        bytes32 first = _newLoan(100, 200);
        bytes32 second = _newLoan(150, 300);
        vm.prank(borrower);
        settlement.repayByLoan(id, second, 50);
        assertEq(awakening.loans(first).lastRepaid, 0);
        assertEq(awakening.loans(second).lastRepaid, 50);
        assertEq(awakening.debtOf(id, borrower), 200);
        assertEq(awakening.activeBorrowerLoanCount(id, borrower), 2);
        vm.prank(borrower);
        settlement.repayByLoan(id, second, 100);
        assertEq(awakening.borrowerLoan(id, borrower), first);
        assertEq(awakening.activeBorrowerLoanCount(id, borrower), 1);
        assertEq(awakening.collateral(id, borrower, 0), 200);
        assertEq(collateralToken1.balanceOf(borrower), 300);
    }

    function testRepayFirstMovesIndexAndPreservesOtherLoan() public {
        bytes32 first = _newLoan(100, 200);
        bytes32 second = _newLoan(150, 300);
        vm.prank(borrower);
        settlement.repayByLoan(id, first, 100);
        assertEq(awakening.borrowerLoan(id, borrower), second);
        assertEq(awakening.activeBorrowerLoanIds(id, borrower, 0), second);
        vm.prank(borrower);
        settlement.repayByLoan(id, second, 150);
        assertEq(awakening.activeBorrowerLoanCount(id, borrower), 0);
        assertEq(awakening.borrowerLoan(id, borrower), 0);
    }

    function testZeroRepayCannotReleaseCollateralTwice() public {
        bytes32 first = _newLoan(100, 200);
        _newLoan(150, 300);
        vm.prank(borrower);
        settlement.repayByLoan(id, first, 100);
        vm.expectRevert(IAwakening.ZeroUnits.selector);
        vm.prank(borrower);
        settlement.repayByLoan(id, first, 0);
        assertEq(awakening.collateral(id, borrower, 0), 300);
        vm.expectRevert(IAwakening.RepayExceedsRemaining.selector);
        vm.prank(borrower);
        settlement.repayByLoan(id, first, 1);
    }

    function testClaimRepaidLoanCannotClearAnotherActiveLoan() public {
        bytes32 first = _newLoan(100, 200);
        bytes32 second = _newLoan(150, 300);
        vm.prank(borrower);
        settlement.repayByLoan(id, first, 100);
        deal(address(loanToken), keeper, 20);
        vm.startPrank(keeper);
        loanToken.approve(address(settlement), 20);
        settlement.reportPutResale(id, first, 20);
        vm.stopPrank();
        vm.prank(borrower);
        awakening.claimPutProceeds(first, borrower);
        assertEq(awakening.borrowerLoan(id, borrower), second);
        assertEq(awakening.activeBorrowerLoanCount(id, borrower), 1);
        assertEq(awakening.debtOf(id, borrower), 150);
        vm.expectRevert(IAwakening.TrackedLoanRequiresSettlement.selector);
        vm.prank(borrower);
        awakening.repay(market, 150, borrower, address(0), "");
        vm.prank(borrower);
        settlement.repay(id, 150);
        assertEq(awakening.debtOf(id, borrower), 0);
    }

    function testMixedRepaymentAndDefaultSettlement() public {
        bytes32 first = _newLoan(100, 200);
        bytes32 second = _newLoan(150, 300);
        vm.prank(borrower);
        settlement.repayByLoan(id, first, 100);
        vm.prank(borrower);
        settlement.repayByLoan(id, second, 50);
        _mature();
        deal(address(loanToken), keeper, 100);
        vm.startPrank(keeper);
        settlement.redeemPATs(id);
        loanToken.approve(address(settlement), 100);
        settlement.settle(id, 100);
        vm.stopPrank();
        assertEq(awakening.debtOf(id, borrower), 0);
        assertEq(awakening.activeBorrowerLoanCount(id, borrower), 0);
        assertEq(awakening.collateral(id, borrower, 0), 0);
        assertEq(collateralToken1.balanceOf(keeper), 300);
        assertEq(collateralToken1.balanceOf(borrower), 200);
        assertEq(awakening.loans(first).borrower, borrower); // early-repaid put remains claimable
    }

    function testBothLoansDefaultSettleWithoutIndexCorruption() public {
        _newLoan(100, 200);
        _newLoan(150, 300);
        _mature();
        deal(address(loanToken), keeper, 250);
        vm.startPrank(keeper);
        settlement.redeemPATs(id);
        loanToken.approve(address(settlement), 250);
        settlement.settle(id, 250);
        vm.stopPrank();
        assertEq(awakening.debtOf(id, borrower), 0);
        assertEq(awakening.activeBorrowerLoanCount(id, borrower), 0);
        assertEq(collateralToken1.balanceOf(keeper), 500);
    }

    function testTargetedRepaymentChecksBorrowerMarketAndState() public {
        bytes32 first = _newLoan(100, 200);
        vm.expectRevert(IAwakening.OnlyBorrower.selector);
        vm.prank(lender);
        settlement.repayByLoan(id, first, 10);
        vm.expectRevert(IAwakening.LoanNotFound.selector);
        vm.prank(borrower);
        settlement.repayByLoan(bytes32(uint256(123)), first, 10);
        _mature();
        vm.prank(keeper);
        settlement.redeemPATs(id);
        vm.expectRevert(bytes4(keccak256("InvalidState()")));
        vm.prank(borrower);
        settlement.repayByLoan(id, first, 10);
    }

    function testOverpaymentRollsBackAllLoans() public {
        bytes32 first = _newLoan(100, 200);
        bytes32 second = _newLoan(150, 300);
        vm.expectRevert(IAwakening.RepayExceedsRemaining.selector);
        vm.prank(borrower);
        settlement.repay(id, 251);
        assertEq(awakening.loans(first).lastRepaid, 0);
        assertEq(awakening.loans(second).lastRepaid, 0);
    }

    function testLegacyTakeCannotNetTrackedDebt() public {
        _newLoan(100, 200);
        offer.buy = true;
        offer.maxCollateral = 0;
        offer.receiverIfMakerIsSeller = address(0);
        offer.group = bytes32(uint256(999)); // distinct live offer, not the already consumed origination
        vm.expectRevert(IAwakening.TrackedLoanRequiresSettlement.selector);
        take(50, lender, offer); // borrower-maker would buy units and net its debt.
        assertEq(awakening.debtOf(id, borrower), 100);
    }

    function testTwoPartialFillsOfSameOrderComplete() public {
        offer.maxUnits = 300;
        offer.maxCollateral = 600;
        deal(address(loanToken), lender, 300);
        deal(address(collateralToken1), borrower, 600);
        vm.prank(lender);
        bytes32 first = awakening.takeInit(offer, "", 100, 200, lender);
        vm.prank(lender);
        bytes32 second = awakening.takeInit(offer, "", 200, 400, lender);
        bytes memory a = _attestation(100, 200, first);
        bytes memory b = _attestation(200, 400, second);
        vm.prank(keeper);
        awakening.completeTake(second, 0, second, b);
        vm.prank(keeper);
        awakening.completeTake(first, 0, first, a);
        assertEq(awakening.activeBorrowerLoanCount(id, borrower), 2);
        assertEq(awakening.consumed(borrower, offer.group), 300);
        vm.prank(borrower);
        settlement.repay(id, 250);
        assertEq(awakening.debtOf(id, borrower), 50);
        vm.prank(borrower);
        settlement.repay(id, 50);
        assertEq(collateralToken1.balanceOf(borrower), 600);
    }

    function testProtectedDeploymentCannotOpenUntrackedDebtThroughLegacyTake() public {
        offer.buy = true;
        offer.maker = lender;
        offer.maxCollateral = 0;
        offer.maxUnits = 100;
        offer.receiverIfMakerIsSeller = address(0);
        deal(address(loanToken), lender, 100);
        vm.expectRevert(bytes4(keccak256("NewLoanRequiresTakeInit()")));
        take(100, borrower, offer);
    }

    function testThreeLoansRemoveMiddleThenMovedLoan() public {
        bytes32 first = _newLoan(100, 200);
        bytes32 middle = _newLoan(150, 300);
        bytes32 last = _newLoan(200, 400);
        vm.prank(borrower);
        settlement.repayByLoan(id, middle, 150);
        assertEq(awakening.activeBorrowerLoanIds(id, borrower, 1), last);
        vm.prank(borrower);
        settlement.repayByLoan(id, last, 200);
        assertEq(awakening.activeBorrowerLoanCount(id, borrower), 1);
        assertEq(awakening.borrowerLoan(id, borrower), first);
        vm.prank(borrower);
        settlement.repay(id, 100);
        assertEq(awakening.collateral(id, borrower, 0), 0);
        assertEq(collateralToken1.balanceOf(borrower), 900);
    }

    function testWrongMarketCannotReportResale() public {
        bytes32 first = _newLoan(100, 200);
        vm.prank(borrower);
        settlement.repayByLoan(id, first, 100);
        vm.expectRevert(IAwakening.LoanNotFound.selector);
        vm.prank(keeper);
        settlement.reportPutResale(bytes32(uint256(123)), first, 20);
        assertEq(awakening.loans(first).claimablePutProceeds, 0);
    }

    function testCancellingPendingFillPreservesCompletedLoan() public {
        bytes32 first = _newLoan(100, 200);
        offer.group = bytes32(uint256(222));
        offer.maxUnits = 150;
        offer.maxCollateral = 300;
        deal(address(loanToken), lender, 150);
        deal(address(collateralToken1), borrower, 300);
        vm.prank(lender);
        bytes32 pending = awakening.takeInit(offer, "", 150, 300, lender);
        vm.prank(keeper);
        awakening.cancelTake(pending);
        assertEq(awakening.borrowerLoan(id, borrower), first);
        assertEq(awakening.activeBorrowerLoanCount(id, borrower), 1);
        assertEq(awakening.debtOf(id, borrower), 100);
        assertEq(awakening.collateral(id, borrower, 0), 200);
        assertEq(collateralToken1.balanceOf(borrower), 300);
    }

    function testFuzzRepayAcrossTwoLoans(uint64 a, uint64 b, uint64 amount) public {
        uint256 firstAmount = bound(a, 1, 1e12);
        uint256 secondAmount = bound(b, 1, 1e12);
        uint256 payment = bound(amount, 1, firstAmount + secondAmount);
        _newLoan(firstAmount, firstAmount * 2);
        _newLoan(secondAmount, secondAmount * 2);
        vm.prank(borrower);
        settlement.repay(id, payment);
        assertEq(awakening.debtOf(id, borrower), firstAmount + secondAmount - payment);
        uint256 outstanding;
        uint256 count = awakening.activeBorrowerLoanCount(id, borrower);
        for (uint256 i; i < count; i++) {
            bytes32 loanId = awakening.activeBorrowerLoanIds(id, borrower, i);
            outstanding += awakening.loans(loanId).principal - awakening.loans(loanId).lastRepaid;
        }
        assertEq(outstanding, awakening.debtOf(id, borrower));
        if (outstanding > 0) {
            vm.prank(borrower);
            settlement.repay(id, outstanding);
        }
        assertEq(awakening.activeBorrowerLoanCount(id, borrower), 0);
        assertEq(collateralToken1.balanceOf(borrower), (firstAmount + secondAmount) * 2);
    }
}
