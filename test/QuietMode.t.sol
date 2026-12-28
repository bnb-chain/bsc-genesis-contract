// SPDX-License-Identifier: LGPL-3.0-or-later
pragma solidity 0.8.17;

import { Test } from "forge-std/Test.sol";

import { QuietModeController, IERC1271 } from "../contracts/QuietModeController.sol";
import { GovHub } from "./utils/interface/IGovHub.sol";

contract StateWritingCouncil {
    uint256 public count;

    function isValidSignature(bytes32, bytes calldata) external returns (bytes4) {
        count++;
        return IERC1271.isValidSignature.selector;
    }
}

contract QuietModeTest is Test {
    event CouncilAppointed(uint256 indexed appointment, address indexed wallet);
    event ApprovalsInvalidated(uint256 indexed appointment, address indexed wallet);
    event failReasonWithBytes(bytes message);

    address private constant TIMELOCK = address(0x2006);
    address private constant GOV_HUB = address(0x1007);
    address private constant SYSTEM = 0xffffFFFfFFffffffffffffffFfFFFfffFFFfFFfE;
    address private constant BURN = address(0xdEaD);
    uint256 private constant COST = 100_000 ether;
    uint256 private constant START = 1 days;
    uint256 private constant WINDOW = 30 minutes;
    uint256 private constant DEADLINE = START + WINDOW;
    address private constant WALLET = address(0xA600);
    address private constant REPLACEMENT = address(0xA601);
    bytes4 private constant MAGIC = IERC1271.isValidSignature.selector;
    uint8 private constant ACTIVATE = 1;
    uint8 private constant RENEW = 2;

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

    function _approval(
        uint256 session,
        uint8 operation,
        uint256 previousExpiry,
        uint256 validAfter,
        uint256 deadline
    ) private returns (bytes memory) {
        bytes32 digest = controller.approvalDigest(
            controller.appointmentID(), session, operation, previousExpiry, validAfter, deadline
        );
        bytes memory signatures = abi.encode(digest);
        vm.mockCall(
            controller.council(), abi.encodeCall(IERC1271.isValidSignature, (digest, signatures)), abi.encode(MAGIC)
        );
        return signatures;
    }

    function _activate() private {
        bytes memory signatures = _approval(1, ACTIVATE, 0, START, DEADLINE);
        vm.prank(SYSTEM);
        controller.activate(1, 1, START, DEADLINE, signatures);
    }

    function testGovHubRoutesAppointmentsAndReportsFailures() public {
        vm.etch(GOV_HUB, vm.getDeployedCode("GovHub.sol:GovHub"));
        vm.startPrank(TIMELOCK);
        vm.expectEmit(true, true, false, true, address(controller));
        emit CouncilAppointed(2, REPLACEMENT);
        GovHub(GOV_HUB).updateParam("quietModeCouncil", abi.encode(REPLACEMENT), address(controller));
        assertEq(controller.council(), REPLACEMENT);
        assertEq(controller.appointmentID(), 2);

        // GovHub catches target reverts and emits the revert data.
        vm.expectEmit(false, false, false, true, GOV_HUB);
        emit failReasonWithBytes(abi.encodeWithSelector(QuietModeController.InvalidCouncil.selector));
        GovHub(GOV_HUB).updateParam("quietModeCouncil", abi.encode(address(0)), address(controller));
        vm.expectEmit(false, false, false, true, GOV_HUB);
        emit failReasonWithBytes(abi.encodeWithSelector(QuietModeController.InvalidCouncil.selector));
        bytes memory malformed = abi.encode((uint256(1) << 160) | uint160(WALLET));
        GovHub(GOV_HUB).updateParam("quietModeCouncil", malformed, address(controller));
        vm.stopPrank();
        assertEq(controller.appointmentID(), 2);
        assertEq(controller.council(), REPLACEMENT);
    }

    function testParliaStorageLayout() public {
        address validator = address(0xA11CE);
        vm.prank(validator);
        controller.setAuthorization(true);
        _activate();
        _appoint(REPLACEMENT); // Keep the appointment ID distinct from the session ID.
        address target = address(controller);
        assertEq(uint256(vm.load(target, bytes32(0))), uint256(uint160(REPLACEMENT)));
        assertEq(vm.load(target, keccak256(abi.encode(validator, uint256(1)))), bytes32(uint256(1)));
        assertEq(uint256(vm.load(target, bytes32(uint256(2)))), controller.sessionID());
        assertEq(uint256(vm.load(target, bytes32(uint256(3)))), controller.expiry());
        assertEq(uint256(vm.load(target, bytes32(uint256(4)))), controller.activationTime());
        assertEq(uint256(vm.load(target, bytes32(uint256(5)))), controller.renewalCount());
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

    function testConsensusAddressGrantsAreIndependentAcrossRotation() public {
        address operator = address(0xA001);
        address previous = address(0xA002);
        address next = address(0xA003);
        vm.prank(operator);
        controller.setAuthorization(true);
        assertFalse(controller.standingAuthorizations(previous));

        vm.prank(previous);
        controller.setAuthorization(true);
        assertFalse(controller.standingAuthorizations(next));
        vm.prank(next);
        controller.setAuthorization(true);
        vm.prank(previous);
        controller.setAuthorization(false);
        assertFalse(controller.standingAuthorizations(previous));
        assertTrue(controller.standingAuthorizations(next));
    }

    function testOnlyGovHubCanAppointCouncilContract() public {
        vm.expectRevert(QuietModeController.NotGovHub.selector);
        controller.updateParam("quietModeCouncil", abi.encode(REPLACEMENT));

        vm.startPrank(GOV_HUB);
        vm.expectRevert(QuietModeController.InvalidCouncil.selector);
        controller.updateParam("wrongKey", abi.encode(REPLACEMENT));
        vm.expectRevert(QuietModeController.InvalidCouncil.selector);
        controller.updateParam("quietModeCouncil", abi.encodePacked(REPLACEMENT));
        vm.expectRevert(QuietModeController.InvalidCouncil.selector);
        controller.updateParam("quietModeCouncil", abi.encode((uint256(1) << 160) | uint160(REPLACEMENT)));
        vm.expectRevert(QuietModeController.InvalidCouncil.selector);
        controller.updateParam("quietModeCouncil", abi.encode(REPLACEMENT, WALLET));
        vm.expectRevert(QuietModeController.InvalidCouncil.selector);
        controller.updateParam("quietModeCouncil", abi.encode(address(0)));
        vm.expectRevert(QuietModeController.InvalidCouncil.selector);
        controller.updateParam("quietModeCouncil", abi.encode(address(0xA11CE)));
        vm.expectRevert(QuietModeController.InvalidCouncil.selector);
        controller.updateParam("quietModeCouncil", abi.encode(address(controller)));
        vm.stopPrank();

        assertEq(controller.appointmentID(), 1);
        assertEq(controller.council(), WALLET);
    }

    function testApprovalDigestUsesControllerDomain() public {
        vm.chainId(56);
        QuietModeController deployed = QuietModeController(payable(address(0x2009)));
        vm.etch(address(deployed), address(controller).code);
        // ethers.TypedDataEncoder.hash for QuietModeController v2 at 0x2009 on BSC.
        assertEq(
            deployed.approvalDigest(3, 4, RENEW, 93600, 91800, 93600),
            0xa9a9b15b7ae9ca3a8589fa88c0ad143cad1e05f0e3aa03df0ed8679bbb25cd67
        );
    }

    function testOnlyCurrentWalletCanApproveDigestAndSignature() public {
        bytes memory stale = _approval(1, ACTIVATE, 0, START, DEADLINE);
        _appoint(REPLACEMENT);
        bytes memory fresh = _approval(1, ACTIVATE, 0, START, DEADLINE);
        vm.startPrank(SYSTEM);
        vm.expectRevert(QuietModeController.InvalidApproval.selector);
        controller.activate(1, 1, START, DEADLINE, stale);
        vm.expectRevert(QuietModeController.InvalidApproval.selector);
        controller.activate(2, 1, START, DEADLINE, stale);
        vm.expectRevert(QuietModeController.InvalidApproval.selector);
        controller.activate(2, 1, START, DEADLINE - 1, fresh);
        vm.expectRevert(QuietModeController.InvalidApproval.selector);
        controller.activate(2, 1, START + 1, DEADLINE, fresh);
        controller.activate(2, 1, START, DEADLINE, fresh);
        vm.stopPrank();
    }

    function testOpaqueSignatureLengthBounds() public {
        vm.mockCall(WALLET, abi.encodePacked(MAGIC), abi.encode(MAGIC));
        vm.startPrank(SYSTEM);
        vm.expectRevert(QuietModeController.InvalidApproval.selector);
        controller.activate(1, 1, START, DEADLINE, "");
        vm.expectRevert(QuietModeController.InvalidApproval.selector);
        controller.activate(1, 1, START, DEADLINE, new bytes(4097));
        controller.activate(1, 1, START, DEADLINE, new bytes(4096));
        vm.stopPrank();
    }

    function _rejectResponse(
        bytes memory response
    ) private {
        vm.mockCall(WALLET, abi.encodePacked(MAGIC), response);
        vm.prank(SYSTEM);
        vm.expectRevert(QuietModeController.InvalidApproval.selector);
        controller.activate(1, 1, START, DEADLINE, hex"42");
    }

    function testInvalidMalformedAndRevertingWalletResponses() public {
        _rejectResponse(abi.encode(bytes4(0xffffffff)));
        _rejectResponse("");
        _rejectResponse(abi.encodePacked(MAGIC));
        _rejectResponse(abi.encode(bytes32(MAGIC) | bytes32(uint256(1))));
        _rejectResponse(abi.encode(MAGIC, uint256(0)));
        _rejectResponse(bytes.concat(abi.encode(MAGIC), new bytes(8192)));
        vm.mockCallRevert(WALLET, abi.encodePacked(MAGIC), abi.encode(MAGIC));
        vm.prank(SYSTEM);
        vm.expectRevert(QuietModeController.InvalidApproval.selector);
        controller.activate(1, 1, START, DEADLINE, hex"42");
        assertEq(controller.sessionID(), 0);
        assertEq(address(controller).balance, COST);
    }

    function testWalletValidationIsStatic() public {
        _appoint(address(new StateWritingCouncil()));
        vm.prank(SYSTEM);
        vm.expectRevert(QuietModeController.InvalidApproval.selector);
        controller.activate{ gas: 300_000 }(2, 1, START, DEADLINE, hex"42");
    }

    function testOnlyCurrentSafeCanInvalidateApprovals() public {
        _appoint(REPLACEMENT);
        controller.setAuthorization(true);
        bytes memory stale = _approval(1, ACTIVATE, 0, START, DEADLINE);
        vm.prank(WALLET);
        vm.expectRevert(QuietModeController.NotCouncil.selector);
        controller.invalidateApprovals();
        vm.prank(REPLACEMENT);
        vm.expectEmit(true, true, false, true, address(controller));
        emit ApprovalsInvalidated(3, REPLACEMENT);
        controller.invalidateApprovals();
        assertEq(controller.appointmentID(), 3);
        assertEq(controller.council(), REPLACEMENT);
        assertTrue(controller.standingAuthorizations(address(this)));
        assertEq(address(controller).balance, COST);
        vm.prank(SYSTEM);
        vm.expectRevert(QuietModeController.InvalidApproval.selector);
        controller.activate(2, 1, START, DEADLINE, stale);
        bytes memory fresh = _approval(1, ACTIVATE, 0, START, DEADLINE);
        vm.prank(SYSTEM);
        controller.activate(3, 1, START, DEADLINE, fresh);
    }

    function testBoundedApprovalWindowAndPendingSignatureValidation() public {
        bytes memory signatures = _approval(1, ACTIVATE, 0, START, DEADLINE);
        vm.warp(START - 1);
        vm.startPrank(SYSTEM);
        vm.expectRevert(QuietModeController.InvalidApproval.selector);
        controller.activate(1, 1, START, DEADLINE, hex"42");
        vm.expectRevert(QuietModeController.ApprovalNotYetValid.selector);
        controller.activate(1, 1, START, DEADLINE, signatures);
        vm.stopPrank();

        vm.mockCall(WALLET, abi.encodePacked(MAGIC), abi.encode(MAGIC));
        vm.startPrank(SYSTEM);
        vm.expectRevert(QuietModeController.InvalidApproval.selector);
        controller.activate(1, 1, START, START, signatures);
        vm.expectRevert(QuietModeController.InvalidApproval.selector);
        controller.activate(1, 1, START + 1, START, signatures);
        vm.warp(START);
        vm.expectRevert(QuietModeController.InvalidApproval.selector);
        controller.activate(1, 1, START, DEADLINE + 1, signatures);
        controller.activate(1, 1, START, DEADLINE, signatures);
        vm.stopPrank();
    }

    function testActivationRequiresSystemCallerAndUnexpiredApproval() public {
        bytes memory signatures = _approval(1, ACTIVATE, 0, START, DEADLINE);
        vm.expectRevert(QuietModeController.NotSystemCaller.selector);
        controller.activate(1, 1, START, DEADLINE, signatures);

        vm.warp(DEADLINE);
        vm.prank(SYSTEM);
        vm.expectRevert(QuietModeController.InvalidApproval.selector);
        controller.activate(1, 1, START, DEADLINE, signatures);
        assertEq(controller.sessionID(), 0);
        assertEq(address(controller).balance, COST);
    }

    function testActivationBurnsExactlyOnceAfterReserveIsFunded() public {
        vm.deal(address(controller), COST - 1);
        bytes memory signatures = _approval(1, ACTIVATE, 0, START, DEADLINE);
        vm.prank(SYSTEM);
        vm.expectRevert(QuietModeController.ReserveTooLow.selector);
        controller.activate(1, 1, START, DEADLINE, signatures);
        assertEq(controller.sessionID(), 0);
        assertEq(BURN.balance, 0);

        (bool funded,) = address(controller).call{ value: 2 }("");
        assertTrue(funded);
        vm.prank(SYSTEM);
        controller.activate(1, 1, START, DEADLINE, signatures);
        assertEq(controller.sessionID(), 1);
        assertEq(controller.activationTime(), START);
        assertEq(controller.expiry(), START + 2 hours);
        assertEq(controller.renewalCount(), 0);

        vm.prank(SYSTEM);
        vm.expectRevert(QuietModeController.InvalidActivation.selector);
        controller.activate(1, 1, START, DEADLINE, signatures);
        assertEq(address(controller).balance, 1);
        assertEq(BURN.balance, COST);
    }

    function testRenewalRequiresSystemCallerAndFreshApproval() public {
        _activate();
        uint256 expiry = controller.expiry();
        vm.warp(expiry - WINDOW);
        bytes memory valid = _approval(1, RENEW, expiry, expiry - WINDOW, expiry);
        bytes memory wrongOperation = _approval(1, ACTIVATE, 0, expiry - WINDOW, expiry);
        vm.expectRevert(QuietModeController.NotSystemCaller.selector);
        controller.renew(1, 1, expiry, expiry - WINDOW, expiry, valid);
        vm.startPrank(SYSTEM);
        vm.expectRevert(QuietModeController.InvalidApproval.selector);
        controller.renew(1, 1, expiry, expiry - WINDOW, expiry, wrongOperation);
        controller.renew(1, 1, expiry, expiry - WINDOW, expiry, valid);
        vm.expectRevert(QuietModeController.InvalidRenewal.selector);
        controller.renew(1, 1, expiry, expiry - WINDOW, expiry, valid);
        vm.stopPrank();
    }

    function testRenewalApprovalMustOverlapWindow() public {
        _activate();
        uint256 expiry = controller.expiry();
        uint256 opening = expiry - WINDOW;
        uint256 from = opening - 1;
        bytes memory valid = _approval(1, RENEW, expiry, from, opening + 1);
        vm.warp(from);
        vm.startPrank(SYSTEM);
        vm.expectRevert(QuietModeController.InvalidRenewal.selector);
        controller.renew(1, 1, expiry, from, opening, valid);
        vm.expectRevert(QuietModeController.InvalidRenewal.selector);
        controller.renew(1, 1, expiry, expiry, expiry + 1, valid);
        vm.expectRevert(QuietModeController.RenewalWindowNotOpen.selector);
        controller.renew(1, 1, expiry, from, opening + 1, valid);
        vm.warp(opening);
        controller.renew(1, 1, expiry, from, opening + 1, valid);
        vm.stopPrank();
    }

    function testRenewalLimitAndNextSession() public {
        _activate();
        uint256 expiry = controller.expiry();
        for (uint256 i = 1; i <= 3; ++i) {
            vm.warp(expiry - 30 minutes);
            bytes memory signatures = _approval(1, RENEW, expiry, expiry - WINDOW, expiry);
            vm.prank(SYSTEM);
            controller.renew(1, 1, expiry, expiry - WINDOW, expiry, signatures);
            expiry += 2 hours;
            assertEq(controller.expiry(), expiry);
            assertEq(controller.renewalCount(), i);
        }
        vm.warp(expiry - 30 minutes);
        bytes memory fourth = _approval(1, RENEW, expiry, expiry - WINDOW, expiry);
        vm.prank(SYSTEM);
        vm.expectRevert(QuietModeController.InvalidRenewal.selector);
        controller.renew(1, 1, expiry, expiry - WINDOW, expiry, fourth);
        assertEq(controller.activationTime(), START);
        assertEq(controller.expiry(), START + 8 hours);
        assertEq(BURN.balance, COST);

        vm.deal(address(controller), COST);
        bytes memory next = _approval(2, ACTIVATE, 0, expiry, expiry + WINDOW);
        vm.prank(SYSTEM);
        vm.expectRevert(QuietModeController.InvalidActivation.selector);
        controller.activate(1, 2, expiry, expiry + WINDOW, next);
        vm.warp(expiry + 1);
        vm.prank(SYSTEM);
        controller.activate(1, 2, expiry, expiry + WINDOW, next);
        assertEq(controller.sessionID(), 2);
        assertEq(controller.renewalCount(), 0);
        assertEq(BURN.balance, 2 * COST);
    }

    function testCannotRenewAtExpiryEvenWithLiveApproval() public {
        _activate();
        uint256 expiry = controller.expiry();
        bytes memory signatures = _approval(1, RENEW, expiry, expiry - 1, expiry + 1);
        vm.warp(expiry);
        vm.prank(SYSTEM);
        vm.expectRevert(QuietModeController.InvalidRenewal.selector);
        controller.renew(1, 1, expiry, expiry - 1, expiry + 1, signatures);
    }

    function testReappointingSameWalletInvalidatesOutstandingApprovals() public {
        _activate();
        uint256 expiry = controller.expiry();
        bytes memory stale = _approval(1, RENEW, expiry, expiry - WINDOW, expiry);
        _appoint(WALLET);
        assertEq(controller.appointmentID(), 2);
        bytes memory fresh = _approval(1, RENEW, expiry, expiry - WINDOW, expiry);
        vm.warp(expiry - 30 minutes);
        vm.startPrank(SYSTEM);
        vm.expectRevert(QuietModeController.InvalidApproval.selector);
        controller.renew(1, 1, expiry, expiry - WINDOW, expiry, stale);
        vm.expectRevert(QuietModeController.InvalidApproval.selector);
        controller.renew(2, 1, expiry, expiry - WINDOW, expiry, stale);
        controller.renew(2, 1, expiry, expiry - WINDOW, expiry, fresh);
        vm.stopPrank();
        assertEq(controller.expiry(), expiry + 2 hours);
    }
}
