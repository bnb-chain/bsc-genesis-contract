// SPDX-License-Identifier: LGPL-3.0-or-later
pragma solidity 0.8.17;

import { Test } from "forge-std/Test.sol";

import { QuietModeController } from "../contracts/QuietModeController.sol";
import { SystemV2 } from "../contracts/SystemV2.sol";
import { GovHub } from "./utils/interface/IGovHub.sol";

contract QuietModeTest is Test {
    event CouncilAppointed(uint256 indexed epoch, address indexed wallet);
    event ApprovalsInvalidated(uint256 indexed epoch, address indexed wallet);
    event failReasonWithBytes(bytes message);

    address private constant TIMELOCK = address(0x2006);
    address private constant GOV_HUB = address(0x1007);
    address private constant BURN = address(0xdEaD);
    uint256 private constant COST = 100_000 ether;
    uint256 private constant START = 1 days;
    address private constant WALLET = address(0xA600);
    address private constant REPLACEMENT = address(0xA601);

    QuietModeController private controller;

    function setUp() public {
        vm.warp(START);
        vm.deal(BURN, 0);
        // A fresh deployment keeps forked state at 0x2009 out of these tests.
        controller = new QuietModeController();
        vm.etch(WALLET, hex"00");
        vm.etch(REPLACEMENT, hex"00");
        _appoint(WALLET);
        vm.deal(address(controller), COST);
    }

    function _appoint(
        address wallet
    ) private {
        vm.prank(GOV_HUB);
        controller.updateParam("quietModeCouncil", abi.encode(wallet));
    }

    function _activate() private {
        vm.prank(WALLET);
        controller.activate(1, 1);
    }

    function testGovHubRoutesAppointmentsAndReportsFailures() public {
        vm.etch(GOV_HUB, vm.getDeployedCode("GovHub.sol:GovHub"));
        vm.startPrank(TIMELOCK);
        vm.expectEmit(true, true, false, true, address(controller));
        emit CouncilAppointed(2, REPLACEMENT);
        GovHub(GOV_HUB).updateParam("quietModeCouncil", abi.encode(REPLACEMENT), address(controller));

        vm.expectEmit(false, false, false, true, GOV_HUB);
        emit failReasonWithBytes(abi.encodeWithSelector(QuietModeController.InvalidCouncil.selector));
        GovHub(GOV_HUB).updateParam("quietModeCouncil", abi.encode(address(0)), address(controller));
        vm.stopPrank();
        assertEq(controller.approvalEpoch(), 2);
        assertEq(controller.council(), REPLACEMENT);
    }

    function testParliaStorageLayout() public {
        address validator = address(0xA11CE);
        vm.prank(validator);
        controller.setAuthorization(true);
        _activate();
        _appoint(REPLACEMENT); // Keep the approval epoch distinct from the session ID.
        address target = address(controller);
        assertEq(uint256(vm.load(target, bytes32(0))), uint256(uint160(REPLACEMENT)));
        assertEq(vm.load(target, keccak256(abi.encode(validator, uint256(1)))), bytes32(uint256(1)));
        assertEq(uint256(vm.load(target, bytes32(uint256(2)))), controller.sessionID());
        assertEq(uint256(vm.load(target, bytes32(uint256(3)))), controller.expiry());
        assertEq(uint256(vm.load(target, bytes32(uint256(4)))), controller.activationTime());
        assertEq(uint256(vm.load(target, bytes32(uint256(6)))), controller.approvalEpoch());
    }

    function testAuthorizationIsPerCaller() public {
        address other = address(0xA001);
        controller.setAuthorization(true);
        assertTrue(controller.standingAuthorizations(address(this)));
        assertFalse(controller.standingAuthorizations(other));

        vm.prank(other);
        controller.setAuthorization(true);
        controller.setAuthorization(false);
        assertFalse(controller.standingAuthorizations(address(this)));
        assertTrue(controller.standingAuthorizations(other));
    }

    function testOnlyGovHubCanAppointCouncil() public {
        vm.expectRevert(abi.encodeWithSelector(SystemV2.OnlySystemContract.selector, GOV_HUB));
        controller.updateParam("quietModeCouncil", abi.encode(REPLACEMENT));

        vm.startPrank(GOV_HUB);
        vm.expectRevert(QuietModeController.InvalidCouncil.selector);
        controller.updateParam("wrongKey", abi.encode(REPLACEMENT));
        vm.expectRevert(QuietModeController.InvalidCouncil.selector);
        controller.updateParam("quietModeCouncil", abi.encodePacked(REPLACEMENT));
        vm.expectRevert(QuietModeController.InvalidCouncil.selector);
        controller.updateParam("quietModeCouncil", abi.encode((uint256(1) << 160) | uint160(REPLACEMENT)));
        vm.expectRevert(QuietModeController.InvalidCouncil.selector);
        controller.updateParam("quietModeCouncil", abi.encode(address(controller)));
        vm.expectRevert(QuietModeController.InvalidCouncil.selector);
        controller.updateParam("quietModeCouncil", abi.encode(address(0)));
        vm.expectRevert(QuietModeController.InvalidCouncil.selector);
        controller.updateParam("quietModeCouncil", abi.encode(address(0xC0DE1E55)));
        address delegated = address(0x7702);
        vm.etch(delegated, abi.encodePacked(hex"ef0100", WALLET));
        vm.expectRevert(QuietModeController.InvalidCouncil.selector);
        controller.updateParam("quietModeCouncil", abi.encode(delegated));
        vm.stopPrank();
        assertEq(controller.council(), WALLET);
        assertEq(controller.approvalEpoch(), 1);
    }

    function testCouncilInvalidationRejectsOutstandingApproval() public {
        vm.prank(REPLACEMENT);
        vm.expectRevert(QuietModeController.NotCouncil.selector);
        controller.invalidateApprovals();
        vm.expectEmit(true, true, false, true, address(controller));
        emit ApprovalsInvalidated(2, WALLET);
        vm.prank(WALLET);
        controller.invalidateApprovals();
        assertEq(controller.approvalEpoch(), 2);

        vm.startPrank(WALLET);
        vm.expectRevert(QuietModeController.InvalidApproval.selector);
        controller.activate(1, 1);
        assertEq(controller.sessionID(), 0);
        assertEq(address(controller).balance, COST);

        controller.activate(2, 1);
        vm.stopPrank();
        assertEq(controller.sessionID(), 1);
    }

    function testOnlyCurrentCouncilCanActivateAndRenew() public {
        _appoint(REPLACEMENT);
        vm.prank(WALLET);
        vm.expectRevert(QuietModeController.NotCouncil.selector);
        controller.activate(2, 1);

        vm.deal(REPLACEMENT, 1);
        vm.prank(REPLACEMENT);
        (bool ok,) = address(controller).call{ value: 1 }(abi.encodeCall(QuietModeController.activate, (2, 1)));
        assertFalse(ok);
        assertEq(controller.sessionID(), 0);
        assertEq(address(controller).balance, COST);

        vm.prank(REPLACEMENT);
        controller.activate(2, 1);
        uint256 expiry = controller.expiry();
        vm.warp(expiry - 30 minutes);
        vm.prank(WALLET);
        vm.expectRevert(QuietModeController.NotCouncil.selector);
        controller.renew(2, 1, expiry);
        vm.prank(REPLACEMENT);
        controller.renew(2, 1, expiry);
        assertEq(controller.expiry(), expiry + 2 hours);
    }

    function testActivationBurnsExactlyOnceAfterReserveIsFunded() public {
        vm.deal(address(controller), COST - 1);
        vm.prank(WALLET);
        vm.expectRevert(QuietModeController.ReserveTooLow.selector);
        controller.activate(1, 1);
        assertEq(controller.sessionID(), 0);
        assertEq(controller.expiry(), 0);
        assertEq(address(controller).balance, COST - 1);
        assertEq(BURN.balance, 0);

        (bool funded,) = address(controller).call{ value: COST + 2 }("");
        assertTrue(funded);
        _activate();
        assertEq(controller.sessionID(), 1);
        assertEq(controller.activationTime(), START);
        assertEq(controller.expiry(), START + 2 hours);
        assertEq(controller.renewalCount(), 0);

        // The approval was consumed. Replay fails after expiry with enough reserve for another activation.
        vm.warp(controller.expiry());
        vm.prank(WALLET);
        vm.expectRevert(QuietModeController.InvalidActivation.selector);
        controller.activate(1, 1);
        assertEq(address(controller).balance, COST + 1);
        assertEq(BURN.balance, COST);
    }

    function testRenewalRequiresWindowAndMatchingSessionAndExpiry() public {
        _activate();
        uint256 expiry = controller.expiry();
        vm.startPrank(WALLET);
        vm.warp(expiry - 30 minutes - 1);
        vm.expectRevert(QuietModeController.InvalidRenewal.selector);
        controller.renew(1, 1, expiry);
        vm.warp(expiry - 30 minutes);
        vm.expectRevert(QuietModeController.InvalidRenewal.selector);
        controller.renew(1, 2, expiry);
        vm.expectRevert(QuietModeController.InvalidRenewal.selector);
        controller.renew(1, 1, expiry + 1);
        assertEq(controller.expiry(), expiry);
        assertEq(controller.renewalCount(), 0);

        controller.renew(1, 1, expiry);
        vm.expectRevert(QuietModeController.InvalidRenewal.selector);
        controller.renew(1, 1, expiry);

        expiry = controller.expiry();
        vm.warp(expiry);
        vm.expectRevert(QuietModeController.InvalidRenewal.selector);
        controller.renew(1, 1, expiry);
        vm.stopPrank();
        assertEq(controller.renewalCount(), 1);
    }

    function testRenewalLimitAndNextSession() public {
        _activate();
        uint256 expiry = controller.expiry();
        for (uint256 i = 1; i <= 3; ++i) {
            vm.warp(expiry - 30 minutes);
            vm.prank(WALLET);
            controller.renew(1, 1, expiry);
            expiry += 2 hours;
            assertEq(controller.expiry(), expiry);
            assertEq(controller.renewalCount(), i);
            assertEq(uint256(vm.load(address(controller), bytes32(uint256(5)))), i);
        }
        vm.warp(expiry - 30 minutes);
        vm.prank(WALLET);
        vm.expectRevert(QuietModeController.InvalidRenewal.selector);
        controller.renew(1, 1, expiry);
        assertEq(controller.activationTime(), START);
        assertEq(controller.expiry(), START + 8 hours);
        assertEq(BURN.balance, COST);

        vm.deal(address(controller), COST);
        vm.prank(WALLET);
        vm.expectRevert(QuietModeController.InvalidActivation.selector);
        controller.activate(1, 2);
        vm.warp(expiry + 1);
        vm.prank(WALLET);
        controller.activate(1, 2);
        assertEq(controller.sessionID(), 2);
        assertEq(controller.renewalCount(), 0);
        assertEq(BURN.balance, 2 * COST);
    }

    function testReappointingSameWalletInvalidatesOutstandingApprovals() public {
        _activate();
        uint256 expiry = controller.expiry();
        _appoint(WALLET);
        assertEq(controller.approvalEpoch(), 2);
        vm.warp(expiry - 30 minutes);
        vm.startPrank(WALLET);
        vm.expectRevert(QuietModeController.InvalidApproval.selector);
        controller.renew(1, 1, expiry);
        controller.renew(2, 1, expiry);
        vm.stopPrank();
        assertEq(controller.expiry(), expiry + 2 hours);
        assertEq(controller.renewalCount(), 1);
    }
}
