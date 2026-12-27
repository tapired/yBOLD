// SPDX-License-Identifier: AGPL-3.0
pragma solidity 0.8.23;

import {Test} from "forge-std/Test.sol";
import {IERC4626} from "@openzeppelin/contracts/interfaces/IERC4626.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {IVault} from "@yearn-vaults/interfaces/IVault.sol";
import {ITokenizedStrategy} from "@tokenized-strategy/interfaces/ITokenizedStrategy.sol";
import {MigrateAccountant} from "../../script/MigrateAccountant.s.sol";
import {Accountant} from "../periphery/Accountant.sol";
import {YBoldAccountant} from "../periphery/YBoldAccountant.sol";

contract AccountantMigrationTest is Test {

    MigrateAccountant internal migration;
    IVault internal vault;
    Accountant internal legacy;
    ITokenizedStrategy internal staker;
    IERC4626 internal strategy;
    address internal constant USER = address(0xB01D);
    address internal constant REPORTER = 0x604e586F17cE106B64185A7a0d2c1Da5bAce711E;

    function setUp() public {
        vm.createSelectFork(vm.envString("ETH_RPC_URL"), 26_720_360);
        migration = new MigrateAccountant();
        vault = migration.VAULT();
        legacy = migration.LEGACY();
        staker = ITokenizedStrategy(migration.STAKER());
        strategy = IERC4626(vault.default_queue(0));
        assertEq(vault.totalAssets(), vault.totalSupply());
        assertGt(vault.strategies(address(strategy)).current_debt, 1_000 ether);
    }

    function _report(
        uint256 gain,
        uint256 loss
    ) internal {
        // Control only the valuation input. The deployed vault handles debt, fees, minting and the guard.
        uint256 debt = vault.strategies(address(strategy)).current_debt;
        uint256 shares = strategy.balanceOf(address(vault));
        vm.mockCall(
            address(strategy), abi.encodeCall(IERC4626.convertToAssets, (shares)), abi.encode(debt + gain - loss)
        );
        vm.prank(REPORTER);
        (uint256 reportedGain, uint256 reportedLoss) = vault.process_report(address(strategy));
        vm.clearMockedCalls();
        assertEq(reportedGain, gain);
        assertEq(reportedLoss, loss);
    }

    function _migrate() internal returns (YBoldAccountant next) {
        next = migration.run();
        assertEq(vault.accountant(), address(legacy));
        bytes memory data = migration.prepare(next);
        assertEq(data, abi.encodeCall(IVault.set_accountant, (address(next))));
        vm.prank(migration.GOVERNANCE());
        (bool success,) = address(vault).call(data);
        assertTrue(success);
        assertEq(vault.accountant(), address(next));
    }

    function test_legacyLeavesDepositsBlocked() public {
        uint256 beforeFees = vault.balanceOf(address(legacy));
        _report(0, 20 ether);
        _report(40 ether, 0);
        assertGt(vault.balanceOf(address(legacy)) - beforeFees, 20 ether);
        assertLt(vault.pricePerShare(), 1 ether);
        assertEq(vault.maxDeposit(USER), 0);
    }

    function test_migrateDuringLossAndCollectBothBalances() public {
        _report(3 ether, 0);
        uint256 pending = vault.balanceOf(address(legacy));
        assertGe(pending, 3 ether);
        _report(0, 20 ether);
        assertEq(vault.maxDeposit(USER), 0);
        YBoldAccountant next = _migrate();
        assertEq(vault.balanceOf(address(legacy)), pending);
        _report(40 ether, 0);
        uint256 fees = vault.balanceOf(address(next));
        assertEq(fees, 20 ether);
        assertEq(vault.balanceOf(address(vault)), 0);
        assertEq(vault.pricePerShare(), 1 ether);
        assertGt(vault.maxDeposit(USER), 0);
        IERC20 bold = IERC20(vault.asset());
        deal(address(bold), USER, 1 ether);
        vm.startPrank(USER);
        bold.approve(address(vault), 1 ether);
        assertEq(vault.deposit(1 ether, USER), 1 ether);
        vm.stopPrank();

        vm.startPrank(USER);
        next.forwardFees();
        next.forwardFees(); // Safe for a keeper to repeat.
        vm.stopPrank();
        assertEq(vault.balanceOf(address(next)), 0);
        assertEq(vault.balanceOf(address(legacy)), fees + pending);
        uint256 beforeBalance = vault.balanceOf(address(staker));
        vm.prank(staker.keeper());
        (uint256 profit, uint256 loss) = staker.report();
        assertEq(loss, 0);
        assertEq(profit, fees + pending);
        assertEq(vault.balanceOf(address(staker)), beforeBalance + fees + pending);
        assertEq(vault.balanceOf(address(legacy)), 0);
    }

    function test_partialThenExactRecovery() public {
        YBoldAccountant next = _migrate();
        _report(0, 20 ether);
        _report(20 ether - 1, 0);
        assertEq(vault.maxDeposit(USER), 0);
        assertEq(vault.balanceOf(address(next)), 0);
        _report(1, 0);
        assertEq(vault.balanceOf(address(next)), 0);
        assertEq(vault.pricePerShare(), 1 ether);
        assertGt(vault.maxDeposit(USER), 0);
    }

    function testFuzz_recoveryOnFork(
        uint96 loss,
        uint96 excess
    ) public {
        uint256 shortfall = bound(loss, 1, 1_000 ether);
        uint256 profit = bound(excess, 0, 1_000 ether);
        YBoldAccountant next = _migrate();
        _report(0, shortfall);
        assertEq(vault.maxDeposit(USER), 0);
        _report(shortfall + profit, 0);
        uint256 minted = vault.balanceOf(address(next));
        assertLe(minted, profit);
        assertLe(profit - minted, 1); // At this fork's near-par PPS, at most one share unit is lost to rounding.
        assertGe(vault.pricePerShare(), 1 ether);
        assertGt(vault.maxDeposit(USER), 0);
    }

    function test_fixedRouteAndPermissions() public {
        YBoldAccountant next = migration.run();
        vm.prank(next.SMS());
        vm.expectRevert("fixed recipient");
        next.setFeeRecipient(USER);
        vm.expectRevert("!recipient");
        next.distribute(address(vault));
        vm.expectRevert("vault not added");
        next.report(address(vault), 1 ether, 0);
        vm.expectRevert("not allowed");
        vm.prank(USER);
        vault.set_accountant(address(next));
    }

    function test_rejectStaleMigration() public {
        YBoldAccountant next = _migrate();
        vm.expectRevert("unexpected accountant");
        migration.prepare(next);
    }

    function test_rejectWrongBytecode() public {
        vm.expectRevert("unexpected code");
        migration.prepare(YBoldAccountant(address(legacy)));
    }

    function test_rollbackWithPendingFees() public {
        YBoldAccountant next = _migrate();
        uint256 pending = vault.balanceOf(address(legacy));
        _report(5 ether, 0);
        vm.prank(migration.GOVERNANCE());
        vault.set_accountant(address(legacy));
        next.forwardFees();
        _report(2 ether, 0);
        assertEq(vault.balanceOf(address(next)), 0);
        assertEq(vault.balanceOf(address(legacy)), pending + 7 ether);
    }

    function test_rejectConfigurationDrift() public {
        YBoldAccountant next = migration.run();
        vm.prank(next.SMS());
        next.setCustomConfig(address(vault), 100, 500);
        vm.expectRevert("health checks");
        migration.prepare(next);
    }

}
