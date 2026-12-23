// SPDX-License-Identifier: LGPL-3.0-or-later
pragma solidity 0.8.28;

import { Test } from "forge-std/Test.sol";

import { QuietModeController, QuietModeMultisig } from "../contracts/QuietModeController.sol";
import { GovHub } from "./utils/interface/IGovHub.sol";

contract QuietModeTest is Test {
    event CouncilAppointed(uint256 indexed appointment, address indexed wallet, address[5] signers);
    event failReasonWithBytes(bytes message);

    address private constant TIMELOCK = address(0x2006);
    address private constant GOV_HUB = address(0x1007);
    address private constant SYSTEM = 0xffffFFFfFFffffffffffffffFfFFFfffFFFfFFfE;
    address private constant BURN = address(0xdEaD);
    uint256 private constant COST = 100_000 ether;
    uint256 private constant START = 1 days;
    uint256 private constant DEADLINE = 2 days;
    uint8 private constant ACTIVATE = 1;
    uint8 private constant RENEW = 2;

    QuietModeController private constant controller = QuietModeController(payable(address(0x2009)));
    QuietModeMultisig private wallet;
    address[5] private signers;
    // Test keys in ascending order of the corresponding addresses.
    uint256[5] private keys = [uint256(4), 2, 3, 1, 5];

    function setUp() public {
        vm.warp(START);
        vm.deal(BURN, 0);
        vm.etch(address(controller), type(QuietModeController).runtimeCode);
        for (uint256 i; i < keys.length; ++i) {
            signers[i] = vm.addr(keys[i]);
        }
        wallet = new QuietModeMultisig(signers);
        _appoint();
        vm.deal(address(controller), COST);
    }

    function _appoint() private {
        vm.prank(GOV_HUB);
        controller.updateParam("quietModeCouncil", abi.encode(wallet, signers));
    }

    function _sign(uint256 key, bytes32 digest) private pure returns (bytes memory) {
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(key, digest);
        return abi.encodePacked(r, s, v);
    }

    function _approval(uint256 session, uint8 operation, uint256 previousExpiry) private view returns (bytes memory) {
        bytes32 digest =
            controller.approvalDigest(controller.appointmentID(), session, operation, previousExpiry, DEADLINE);
        return bytes.concat(_sign(keys[0], digest), _sign(keys[2], digest), _sign(keys[4], digest));
    }

    function _activate() private {
        bytes memory signatures = _approval(1, ACTIVATE, 0);
        vm.prank(SYSTEM);
        controller.activate(1, 1, DEADLINE, signatures);
    }

    function testGovHubRoutesAppointmentsAndReportsFailures() public {
        vm.etch(GOV_HUB, vm.getDeployedCode("GovHub.sol:GovHub"));
        QuietModeMultisig replacement = new QuietModeMultisig(signers);
        vm.startPrank(TIMELOCK);
        vm.expectEmit(true, true, false, true, address(controller));
        emit CouncilAppointed(2, address(replacement), signers);
        GovHub(GOV_HUB).updateParam("quietModeCouncil", abi.encode(replacement, signers), address(controller));
        assertEq(address(controller.council()), address(replacement));
        assertEq(controller.appointmentID(), 2);

        // GovHub catches target reverts and emits the revert data.
        vm.expectEmit(false, false, false, true, GOV_HUB);
        emit failReasonWithBytes(abi.encodeWithSelector(QuietModeController.InvalidCouncil.selector));
        GovHub(GOV_HUB).updateParam("quietModeCouncil", abi.encode(wallet), address(controller));
        vm.stopPrank();
        assertEq(controller.appointmentID(), 2);
        assertEq(address(controller.council()), address(replacement));
    }

    function testParliaStorageLayout() public {
        address validator = address(0xA11CE);
        vm.prank(validator);
        controller.setAuthorization(true);
        _activate();
        _appoint(); // Keep the appointment ID distinct from the session ID.
        address target = address(controller);
        assertEq(vm.load(target, keccak256(abi.encode(validator, uint256(1)))), bytes32(uint256(1)));
        assertEq(uint256(vm.load(target, bytes32(uint256(2)))), controller.sessionID());
        assertEq(uint256(vm.load(target, bytes32(uint256(3)))), controller.expiry());
        assertEq(uint256(vm.load(target, bytes32(uint256(6)))), controller.appointmentID());
    }

    function testValidatorCanGrantAndRevokeOnlyItsOwnAuthorization() public {
        address validator = address(0xA11CE);
        assertFalse(controller.standingAuthorizations(validator));
        vm.prank(validator);
        controller.setAuthorization(true);
        assertTrue(controller.standingAuthorizations(validator));

        controller.setAuthorization(true);
        vm.prank(validator);
        controller.setAuthorization(false);
        assertFalse(controller.standingAuthorizations(validator));
        assertTrue(controller.standingAuthorizations(address(this)));
    }

    function testOnlyGovHubCanAppointMatchingCouncil() public {
        assertEq(address(controller.council()), address(wallet));
        vm.expectRevert(QuietModeController.NotGovHub.selector);
        controller.updateParam("quietModeCouncil", abi.encode(wallet, signers));

        vm.startPrank(GOV_HUB);
        vm.expectRevert(QuietModeController.InvalidCouncil.selector);
        controller.updateParam("wrongKey", abi.encode(wallet, signers));
        vm.expectRevert(QuietModeController.InvalidCouncil.selector);
        controller.updateParam("quietModeCouncil", abi.encode(wallet));
        vm.expectRevert(QuietModeController.InvalidCouncil.selector);
        controller.updateParam("quietModeCouncil", abi.encode(address(this), signers));
        address[5] memory mismatch = signers;
        mismatch[0] = address(1);
        vm.expectRevert(QuietModeController.InvalidCouncil.selector);
        controller.updateParam("quietModeCouncil", abi.encode(wallet, mismatch));
        vm.stopPrank();

        assertEq(controller.appointmentID(), 1);
        assertEq(address(controller.council()), address(wallet));
    }

    function testWalletRequiresFiveDistinctOrderedNonzeroSigners() public {
        address[5] memory invalid = signers;
        invalid[0] = address(0);
        vm.expectRevert(QuietModeMultisig.InvalidSigners.selector);
        new QuietModeMultisig(invalid);
        invalid[0] = signers[1];
        vm.expectRevert(QuietModeMultisig.InvalidSigners.selector);
        new QuietModeMultisig(invalid);
        invalid[1] = signers[0];
        vm.expectRevert(QuietModeMultisig.InvalidSigners.selector);
        new QuietModeMultisig(invalid);
    }

    function testApprovalRequiresThreeDistinctOrderedCouncilSignatures() public {
        bytes32 digest = controller.approvalDigest(1, 1, ACTIVATE, 0, DEADLINE);
        bytes memory first = _sign(keys[0], digest);
        bytes memory middle = _sign(keys[2], digest);
        bytes memory last = _sign(keys[4], digest);
        bytes memory outsider = _sign(6, digest);

        vm.startPrank(SYSTEM);
        vm.expectRevert(QuietModeController.InvalidApproval.selector);
        controller.activate(1, 1, DEADLINE, bytes.concat(first, last));
        vm.expectRevert(QuietModeController.InvalidApproval.selector);
        controller.activate(1, 1, DEADLINE, bytes.concat(first, first, last));
        vm.expectRevert(QuietModeController.InvalidApproval.selector);
        controller.activate(1, 1, DEADLINE, bytes.concat(first, last, middle));
        vm.expectRevert(QuietModeController.InvalidApproval.selector);
        controller.activate(1, 1, DEADLINE, bytes.concat(first, outsider, last));
        controller.activate(1, 1, DEADLINE, bytes.concat(first, middle, last));
        vm.stopPrank();
    }

    function testActivationRequiresSystemCallerAndUnexpiredApproval() public {
        bytes memory signatures = _approval(1, ACTIVATE, 0);
        vm.expectRevert(QuietModeController.NotSystemCaller.selector);
        controller.activate(1, 1, DEADLINE, signatures);

        vm.warp(DEADLINE);
        vm.prank(SYSTEM);
        vm.expectRevert(QuietModeController.InvalidApproval.selector);
        controller.activate(1, 1, DEADLINE, signatures);
        assertEq(controller.sessionID(), 0);
        assertEq(address(controller).balance, COST);
    }

    function testActivationBurnsExactlyOnceAfterReserveIsFunded() public {
        vm.deal(address(controller), COST - 1);
        bytes memory signatures = _approval(1, ACTIVATE, 0);
        vm.prank(SYSTEM);
        vm.expectRevert(QuietModeController.ReserveTooLow.selector);
        controller.activate(1, 1, DEADLINE, signatures);
        assertEq(controller.sessionID(), 0);
        assertEq(BURN.balance, 0);

        (bool funded,) = address(controller).call{ value: 2 }("");
        assertTrue(funded);
        vm.prank(SYSTEM);
        controller.activate(1, 1, DEADLINE, signatures);
        assertEq(controller.sessionID(), 1);
        assertEq(controller.activationTime(), START);
        assertEq(controller.expiry(), START + 2 hours);
        assertEq(controller.renewalCount(), 0);

        vm.prank(SYSTEM);
        vm.expectRevert(QuietModeController.InvalidActivation.selector);
        controller.activate(1, 1, DEADLINE, signatures);
        assertEq(address(controller).balance, 1);
        assertEq(BURN.balance, COST);
    }

    function testRenewalRequiresSystemCallerAndFreshApproval() public {
        _activate();
        uint256 expiry = controller.expiry();
        vm.warp(expiry - 30 minutes);
        bytes memory signatures = _approval(1, RENEW, expiry);
        vm.expectRevert(QuietModeController.NotSystemCaller.selector);
        controller.renew(1, 1, expiry, DEADLINE, signatures);
        bytes memory activation = _approval(1, ACTIVATE, 0);
        vm.prank(SYSTEM);
        vm.expectRevert(QuietModeController.InvalidApproval.selector);
        controller.renew(1, 1, expiry, DEADLINE, activation);
        assertEq(controller.expiry(), expiry);
        assertEq(controller.renewalCount(), 0);
    }

    function testRenewalWindowAndReplay() public {
        _activate();
        uint256 expiry = controller.expiry();
        bytes memory signatures = _approval(1, RENEW, expiry);
        vm.startPrank(SYSTEM);
        vm.warp(expiry - 30 minutes - 1);
        vm.expectRevert(QuietModeController.RenewalWindowNotOpen.selector);
        controller.renew(1, 1, expiry, DEADLINE, signatures);
        vm.warp(expiry - 30 minutes);
        controller.renew(1, 1, expiry, DEADLINE, signatures);
        vm.expectRevert(QuietModeController.InvalidRenewal.selector);
        controller.renew(1, 1, expiry, DEADLINE, signatures);
        vm.stopPrank();
        assertEq(controller.expiry(), expiry + 2 hours);
        assertEq(controller.renewalCount(), 1);
    }

    function testRenewalLimitAndNextSession() public {
        _activate();
        uint256 expiry = controller.expiry();
        for (uint256 i = 1; i <= 3; ++i) {
            vm.warp(expiry - 30 minutes);
            bytes memory signatures = _approval(1, RENEW, expiry);
            vm.prank(SYSTEM);
            controller.renew(1, 1, expiry, DEADLINE, signatures);
            expiry += 2 hours;
            assertEq(controller.expiry(), expiry);
            assertEq(controller.renewalCount(), i);
        }
        vm.warp(expiry - 30 minutes);
        bytes memory fourth = _approval(1, RENEW, expiry);
        vm.prank(SYSTEM);
        vm.expectRevert(QuietModeController.InvalidRenewal.selector);
        controller.renew(1, 1, expiry, DEADLINE, fourth);
        assertEq(controller.activationTime(), START);
        assertEq(controller.expiry(), START + 8 hours);
        assertEq(BURN.balance, COST);

        vm.deal(address(controller), COST);
        bytes memory next = _approval(2, ACTIVATE, 0);
        vm.prank(SYSTEM);
        vm.expectRevert(QuietModeController.InvalidActivation.selector);
        controller.activate(1, 2, DEADLINE, next);
        vm.warp(expiry + 1);
        vm.prank(SYSTEM);
        controller.activate(1, 2, DEADLINE, next);
        assertEq(controller.sessionID(), 2);
        assertEq(controller.renewalCount(), 0);
        assertEq(BURN.balance, 2 * COST);
    }

    function testCannotRenewAtExpiryEvenWithLiveApproval() public {
        _activate();
        uint256 expiry = controller.expiry();
        bytes memory signatures = _approval(1, RENEW, expiry);
        vm.warp(expiry);
        vm.prank(SYSTEM);
        vm.expectRevert(QuietModeController.InvalidRenewal.selector);
        controller.renew(1, 1, expiry, DEADLINE, signatures);
    }

    function testReappointingSameWalletInvalidatesOutstandingApprovals() public {
        _activate();
        uint256 expiry = controller.expiry();
        bytes memory stale = _approval(1, RENEW, expiry);
        _appoint();
        assertEq(controller.appointmentID(), 2);
        bytes memory fresh = _approval(1, RENEW, expiry);
        vm.warp(expiry - 30 minutes);
        vm.startPrank(SYSTEM);
        vm.expectRevert(QuietModeController.InvalidApproval.selector);
        controller.renew(1, 1, expiry, DEADLINE, stale);
        vm.expectRevert(QuietModeController.InvalidApproval.selector);
        controller.renew(2, 1, expiry, DEADLINE, stale);
        controller.renew(2, 1, expiry, DEADLINE, fresh);
        vm.stopPrank();
        assertEq(controller.expiry(), expiry + 2 hours);
    }
}
