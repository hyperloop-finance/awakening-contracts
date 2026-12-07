// SPDX-License-Identifier: MIT
pragma solidity 0.8.34;
import {Test} from "forge-std/Test.sol";
import {TestUSDG} from "../src/testnet/TestUSDG.sol";
contract TestUSDGTest is Test {
 function testFaucetTenMillionAndTransfer() public {vm.chainId(421614);TestUSDG t=new TestUSDG();t.faucet();assertEq(t.balanceOf(address(this)),10_000_000e6);assertEq(t.totalSupply(),10_000_000e6);assertEq(t.decimals(),6);t.approve(address(1),100e6);vm.prank(address(1));t.transferFrom(address(this),address(2),100e6);assertEq(t.balanceOf(address(2)),100e6);}
 function testNoMainnet() public {vm.chainId(42161);vm.expectRevert("Arbitrum testnet only");new TestUSDG();}
}
