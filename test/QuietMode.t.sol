// SPDX-License-Identifier: LGPL-3.0-or-later
pragma solidity 0.8.17;

import { Test } from "forge-std/Test.sol";

import { IERC1271 } from "@openzeppelin/contracts/interfaces/IERC1271.sol";
import { QuietModeController } from "../contracts/QuietModeController.sol";
import { SystemV2 } from "../contracts/SystemV2.sol";
import { GovHub } from "./utils/interface/IGovHub.sol";

contract QuietModeTest is Test {
    event CouncilAppointed(uint256 indexed epoch, address indexed wallet);
    event ApprovalsInvalidated(uint256 indexed epoch, address indexed wallet);
    event failReasonWithBytes(bytes message);

    address private constant TIMELOCK = address(0x2006);
    address private constant GOV_HUB = address(0x1007);
    address private constant SYSTEM = 0xffffFFFfFFffffffffffffffFfFFFfffFFFfFFfE;
    address private constant BURN = address(0xdEaD);
    uint256 private constant COST = 100_000 ether;
    uint256 private constant START = 1 days;
    uint256 private constant DEADLINE = START + 3 hours;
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
        uint256 deadline
    ) private returns (bytes memory) {
        bytes32 digest =
            controller.approvalDigest(controller.approvalEpoch(), session, operation, previousExpiry, deadline);
        bytes memory signatures = abi.encode(digest);
        vm.mockCall(
            controller.council(), abi.encodeCall(IERC1271.isValidSignature, (digest, signatures)), abi.encode(MAGIC)
        );
        return signatures;
    }

    function _activate() private {
        bytes memory signatures = _approval(1, ACTIVATE, 0, DEADLINE);
        vm.prank(SYSTEM);
        controller.activate(1, 1, DEADLINE, signatures);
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
        vm.stopPrank();
    }

    function testEOACouncilApprovalAndInvalidation() public {
        (address signer, uint256 key) = makeAddrAndKey("council");
        _appoint(signer);
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(key, controller.approvalDigest(2, 1, ACTIVATE, 0, DEADLINE));
        bytes memory stale = abi.encodePacked(r, s, v);

        vm.prank(WALLET);
        vm.expectRevert(QuietModeController.NotCouncil.selector);
        controller.invalidateApprovals();
        vm.expectEmit(true, true, false, true, address(controller));
        emit ApprovalsInvalidated(3, signer);
        vm.prank(signer);
        controller.invalidateApprovals();
        assertEq(controller.approvalEpoch(), 3);

        (v, r, s) = vm.sign(key, controller.approvalDigest(3, 1, ACTIVATE, 0, DEADLINE));
        bytes memory fresh = abi.encodePacked(r, s, v);
        vm.startPrank(SYSTEM);
        vm.expectRevert(QuietModeController.InvalidApproval.selector);
        controller.activate(2, 1, DEADLINE, stale);
        vm.expectRevert(QuietModeController.InvalidApproval.selector);
        controller.activate(3, 1, DEADLINE, stale);
        vm.expectRevert(QuietModeController.InvalidApproval.selector);
        controller.activate(3, 1, DEADLINE - 1, fresh);
        controller.activate(3, 1, DEADLINE, fresh);
        vm.stopPrank();
    }

    function testApprovalDigestUsesControllerDomain() public {
        vm.chainId(56);
        QuietModeController deployed = QuietModeController(payable(address(0x2009)));
        vm.etch(address(deployed), address(controller).code);
        // ethers.TypedDataEncoder.hash for QuietModeController v1 at 0x2009 on BSC.
        assertEq(
            deployed.approvalDigest(3, 4, RENEW, 93600, 93599),
            0x094827e7b6d6e799e09a5123596ea0321101530a5be2992d9da84831f809f18f
        );
    }

    function testOpaqueSignatureLengthBounds() public {
        vm.mockCall(WALLET, abi.encodePacked(MAGIC), abi.encode(MAGIC));
        vm.startPrank(SYSTEM);
        vm.expectRevert(QuietModeController.InvalidApproval.selector);
        controller.activate(1, 1, DEADLINE, "");
        vm.expectRevert(QuietModeController.InvalidApproval.selector);
        controller.activate(1, 1, DEADLINE, new bytes(4097));
        controller.activate(1, 1, DEADLINE, new bytes(4096));
        vm.stopPrank();
    }

    function testRejectedERC1271Approval() public {
        vm.startPrank(SYSTEM);
        vm.mockCall(WALLET, abi.encodePacked(MAGIC), abi.encode(bytes4(0xffffffff)));
        vm.expectRevert(QuietModeController.InvalidApproval.selector);
        controller.activate(1, 1, DEADLINE, hex"42");

        vm.mockCallRevert(WALLET, abi.encodePacked(MAGIC), abi.encode(MAGIC));
        vm.expectRevert(QuietModeController.InvalidApproval.selector);
        controller.activate(1, 1, DEADLINE, hex"42");
        vm.stopPrank();
    }

    function testActivationRequiresSystemCallerAndUnexpiredApproval() public {
        bytes memory signatures = _approval(1, ACTIVATE, 0, DEADLINE);
        vm.expectRevert(abi.encodeWithSelector(SystemV2.OnlySystemContract.selector, SYSTEM));
        controller.activate(1, 1, DEADLINE, signatures);

        vm.warp(DEADLINE);
        vm.prank(SYSTEM);
        vm.expectRevert(QuietModeController.InvalidApproval.selector);
        controller.activate(1, 1, DEADLINE, signatures);
    }

    function testActivationBurnsExactlyOnceAfterReserveIsFunded() public {
        vm.deal(address(controller), COST - 1);
        bytes memory signatures = _approval(1, ACTIVATE, 0, DEADLINE);
        vm.prank(SYSTEM);
        vm.expectRevert(QuietModeController.ReserveTooLow.selector);
        controller.activate(1, 1, DEADLINE, signatures);

        (bool funded,) = address(controller).call{ value: COST + 2 }("");
        assertTrue(funded);
        vm.prank(SYSTEM);
        controller.activate(1, 1, DEADLINE, signatures);
        assertEq(controller.sessionID(), 1);
        assertEq(controller.activationTime(), START);
        assertEq(controller.expiry(), START + 2 hours);
        assertEq(controller.renewalCount(), 0);

        // Replay after expiry with a live signature and enough reserve for another activation.
        vm.warp(controller.expiry());
        vm.prank(SYSTEM);
        vm.expectRevert(QuietModeController.InvalidActivation.selector);
        controller.activate(1, 1, DEADLINE, signatures);
        assertEq(address(controller).balance, COST + 1);
        assertEq(BURN.balance, COST);
    }

    function testRenewalRequiresSystemCallerAndFreshApproval() public {
        _activate();
        uint256 expiry = controller.expiry();
        bytes memory valid = _approval(1, RENEW, expiry, expiry);
        bytes memory wrongOperation = _approval(1, ACTIVATE, expiry, expiry);
        vm.expectRevert(abi.encodeWithSelector(SystemV2.OnlySystemContract.selector, SYSTEM));
        controller.renew(1, 1, expiry, expiry, valid);
        vm.startPrank(SYSTEM);
        vm.warp(expiry - 30 minutes - 1);
        vm.expectRevert(QuietModeController.InvalidRenewal.selector);
        controller.renew(1, 1, expiry, expiry, valid);
        vm.warp(expiry - 30 minutes);
        vm.expectRevert(QuietModeController.InvalidApproval.selector);
        controller.renew(1, 1, expiry, expiry, wrongOperation);
        controller.renew(1, 1, expiry, expiry, valid);
        vm.expectRevert(QuietModeController.InvalidRenewal.selector);
        controller.renew(1, 1, expiry, expiry, valid);

        expiry = controller.expiry();
        bytes memory late = _approval(1, RENEW, expiry, expiry + 1);
        vm.warp(expiry);
        vm.expectRevert(QuietModeController.InvalidRenewal.selector);
        controller.renew(1, 1, expiry, expiry + 1, late);
        vm.stopPrank();
    }

    function testRenewalLimitAndNextSession() public {
        _activate();
        uint256 expiry = controller.expiry();
        for (uint256 i = 1; i <= 3; ++i) {
            vm.warp(expiry - 30 minutes);
            bytes memory signatures = _approval(1, RENEW, expiry, expiry);
            vm.prank(SYSTEM);
            controller.renew(1, 1, expiry, expiry, signatures);
            expiry += 2 hours;
            assertEq(controller.expiry(), expiry);
            assertEq(controller.renewalCount(), i);
            assertEq(uint256(vm.load(address(controller), bytes32(uint256(5)))), i);
        }
        vm.warp(expiry - 30 minutes);
        bytes memory fourth = _approval(1, RENEW, expiry, expiry);
        vm.prank(SYSTEM);
        vm.expectRevert(QuietModeController.InvalidRenewal.selector);
        controller.renew(1, 1, expiry, expiry, fourth);
        assertEq(controller.activationTime(), START);
        assertEq(controller.expiry(), START + 8 hours);
        assertEq(BURN.balance, COST);

        vm.deal(address(controller), COST);
        uint256 deadline = expiry + 1 hours;
        bytes memory next = _approval(2, ACTIVATE, 0, deadline);
        vm.prank(SYSTEM);
        vm.expectRevert(QuietModeController.InvalidActivation.selector);
        controller.activate(1, 2, deadline, next);
        vm.warp(expiry + 1);
        vm.prank(SYSTEM);
        controller.activate(1, 2, deadline, next);
        assertEq(controller.sessionID(), 2);
        assertEq(controller.renewalCount(), 0);
        assertEq(BURN.balance, 2 * COST);
    }

    function testReappointingSameWalletInvalidatesOutstandingApprovals() public {
        _activate();
        uint256 expiry = controller.expiry();
        bytes memory stale = _approval(1, RENEW, expiry, expiry);
        _appoint(WALLET);
        assertEq(controller.approvalEpoch(), 2);
        bytes memory fresh = _approval(1, RENEW, expiry, expiry);
        vm.warp(expiry - 30 minutes);
        vm.startPrank(SYSTEM);
        vm.expectRevert(QuietModeController.InvalidApproval.selector);
        controller.renew(1, 1, expiry, expiry, stale);
        controller.renew(2, 1, expiry, expiry, fresh);
        vm.stopPrank();
        assertEq(controller.expiry(), expiry + 2 hours);
    }
}
