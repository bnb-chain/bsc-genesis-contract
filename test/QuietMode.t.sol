// SPDX-License-Identifier: LGPL-3.0-or-later
pragma solidity 0.8.17;

import { Test } from "forge-std/Test.sol";

import { IERC1271 } from "@openzeppelin/contracts/interfaces/IERC1271.sol";
import { SignatureChecker } from "@openzeppelin/contracts/utils/cryptography/SignatureChecker.sol";
import { QuietModeController } from "../contracts/QuietModeController.sol";
import { SystemV2 } from "../contracts/SystemV2.sol";
import { GovHub } from "./utils/interface/IGovHub.sol";

/// @dev Approves everything, but writes state while doing so. A STATICCALL makes it fail.
contract StatefulWallet {
    uint256 public calls;

    function isValidSignature(bytes32, bytes calldata) external returns (bytes4) {
        ++calls;
        return IERC1271.isValidSignature.selector;
    }
}

contract QuietModeTest is Test {
    event CouncilAppointed(uint256 indexed epoch, address indexed wallet);
    event ApprovalsInvalidated(uint256 indexed epoch, address indexed wallet);
    event failReasonWithBytes(bytes message);

    address private constant TIMELOCK = address(0x2006);
    address private constant GOV_HUB = address(0x1007);
    address private constant CALLER = address(0xC0FFEE);
    address private constant BURN = address(0xdEaD);
    uint256 private constant COST = 100_000 ether;
    uint256 private constant START = 1 days;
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

    function _approval(uint256 session, uint8 operation, uint256 previousExpiry) private returns (bytes memory) {
        bytes32 digest = controller.approvalDigest(controller.approvalEpoch(), session, operation, previousExpiry);
        bytes memory signatures = abi.encode(digest);
        vm.mockCall(
            controller.council(), abi.encodeCall(IERC1271.isValidSignature, (digest, signatures)), abi.encode(MAGIC)
        );
        return signatures;
    }

    function _activate() private {
        bytes memory signatures = _approval(1, ACTIVATE, 0);
        vm.prank(CALLER, CALLER);
        controller.activate(1, 1, signatures);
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
        vm.stopPrank();
        assertEq(controller.council(), WALLET);
        assertEq(controller.approvalEpoch(), 1);
    }

    function testCouncilInvalidationRejectsOutstandingApproval() public {
        bytes memory stale = _approval(1, ACTIVATE, 0);

        vm.prank(REPLACEMENT);
        vm.expectRevert(QuietModeController.NotCouncil.selector);
        controller.invalidateApprovals();
        vm.expectEmit(true, true, false, true, address(controller));
        emit ApprovalsInvalidated(2, WALLET);
        vm.prank(WALLET);
        controller.invalidateApprovals();
        assertEq(controller.approvalEpoch(), 2);

        vm.startPrank(CALLER, CALLER);
        vm.expectRevert(QuietModeController.InvalidApproval.selector);
        controller.activate(1, 1, stale);
        vm.expectRevert(QuietModeController.InvalidApproval.selector);
        controller.activate(2, 1, stale);
        vm.stopPrank();
        assertEq(controller.sessionID(), 0);
        assertEq(address(controller).balance, COST);

        bytes memory fresh = _approval(1, ACTIVATE, 0);
        vm.prank(CALLER, CALLER);
        controller.activate(2, 1, fresh);
        assertEq(controller.sessionID(), 1);
    }

    function testCouncilKeyAloneCannotApprove() public {
        (address signer, uint256 key) = makeAddrAndKey("council");
        vm.prank(GOV_HUB);
        vm.expectRevert(QuietModeController.InvalidCouncil.selector);
        controller.updateParam("quietModeCouncil", abi.encode(signer));

        // Code at a key-controlled address passes appointment, as with an EIP-7702 delegation.
        vm.etch(signer, hex"00");
        _appoint(signer);
        bytes32 digest = controller.approvalDigest(2, 1, ACTIVATE, 0);
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(key, digest);
        bytes memory signature = abi.encodePacked(r, s, v);
        // The generic checker would accept the single key through its ECDSA path.
        assertTrue(SignatureChecker.isValidSignatureNow(signer, digest, signature));

        vm.prank(CALLER, CALLER);
        vm.expectRevert(QuietModeController.InvalidApproval.selector);
        controller.activate(2, 1, signature);
        assertEq(controller.sessionID(), 0);
        assertEq(address(controller).balance, COST);
    }

    function testCouncilWalletIsCheckedWithStaticCall() public {
        StatefulWallet wallet = new StatefulWallet();
        _appoint(address(wallet));

        vm.prank(CALLER, CALLER);
        vm.expectRevert(QuietModeController.InvalidApproval.selector);
        controller.activate(2, 1, hex"42");
        assertEq(controller.sessionID(), 0);
        assertEq(address(controller).balance, COST);

        // An ordinary CALL would have approved.
        assertEq(wallet.isValidSignature(controller.approvalDigest(2, 1, ACTIVATE, 0), hex"42"), MAGIC);
        assertEq(wallet.calls(), 1);
    }

    function testApprovalDigestUsesControllerDomain() public {
        vm.chainId(56);
        QuietModeController deployed = QuietModeController(payable(address(0x2009)));
        vm.etch(address(deployed), address(controller).code);
        // ethers v6 TypedDataEncoder.hash for QuietModeController v1 at 0x2009 on BSC.
        assertEq(
            deployed.approvalDigest(3, 4, RENEW, 93600),
            0xb60a8aac4660157038ea2d2b58463a2a0805f38c23d9a3ecee2f4e822e61cca3
        );
    }

    function testOpaqueSignatureLengthBounds() public {
        vm.mockCall(WALLET, abi.encodePacked(MAGIC), abi.encode(MAGIC));
        vm.startPrank(CALLER, CALLER);
        vm.expectRevert(QuietModeController.InvalidApproval.selector);
        controller.activate(1, 1, "");
        vm.expectRevert(QuietModeController.InvalidApproval.selector);
        controller.activate(1, 1, new bytes(4097));
        controller.activate(1, 1, new bytes(4096));
        vm.stopPrank();
    }

    function testRejectedERC1271Approval() public {
        vm.startPrank(CALLER, CALLER);
        vm.mockCall(WALLET, abi.encodePacked(MAGIC), abi.encode(bytes4(0xffffffff)));
        vm.expectRevert(QuietModeController.InvalidApproval.selector);
        controller.activate(1, 1, hex"42");

        vm.mockCallRevert(WALLET, abi.encodePacked(MAGIC), abi.encode(MAGIC));
        vm.expectRevert(QuietModeController.InvalidApproval.selector);
        controller.activate(1, 1, hex"42");
        vm.stopPrank();
        assertEq(controller.sessionID(), 0);
        assertEq(address(controller).balance, COST);
    }

    function testActivationRequiresDirectNonpayableCall() public {
        bytes memory signatures = _approval(1, ACTIVATE, 0);
        vm.expectRevert(QuietModeController.NotDirectCall.selector);
        controller.activate(1, 1, signatures);

        vm.deal(CALLER, 1);
        vm.prank(CALLER, CALLER);
        (bool ok,) =
            address(controller).call{ value: 1 }(abi.encodeCall(QuietModeController.activate, (1, 1, signatures)));
        assertFalse(ok);
        assertEq(controller.sessionID(), 0);
        assertEq(address(controller).balance, COST);

        vm.prank(CALLER, CALLER);
        controller.activate(1, 1, signatures);
        assertEq(controller.sessionID(), 1);
    }

    function testActivationBurnsExactlyOnceAfterReserveIsFunded() public {
        vm.deal(address(controller), COST - 1);
        bytes memory signatures = _approval(1, ACTIVATE, 0);
        vm.prank(CALLER, CALLER);
        vm.expectRevert(QuietModeController.ReserveTooLow.selector);
        controller.activate(1, 1, signatures);
        assertEq(controller.sessionID(), 0);
        assertEq(controller.expiry(), 0);
        assertEq(address(controller).balance, COST - 1);
        assertEq(BURN.balance, 0);

        (bool funded,) = address(controller).call{ value: COST + 2 }("");
        assertTrue(funded);
        vm.prank(CALLER, CALLER);
        controller.activate(1, 1, signatures);
        assertEq(controller.sessionID(), 1);
        assertEq(controller.activationTime(), START);
        assertEq(controller.expiry(), START + 2 hours);
        assertEq(controller.renewalCount(), 0);

        // The approval was consumed. Replay fails after expiry with enough reserve for another activation.
        vm.warp(controller.expiry());
        vm.prank(CALLER, CALLER);
        vm.expectRevert(QuietModeController.InvalidActivation.selector);
        controller.activate(1, 1, signatures);
        assertEq(address(controller).balance, COST + 1);
        assertEq(BURN.balance, COST);
    }

    function testRenewalRequiresDirectCallWindowAndMatchingApproval() public {
        _activate();
        uint256 expiry = controller.expiry();
        bytes memory valid = _approval(1, RENEW, expiry);
        bytes memory wrongOperation = _approval(1, ACTIVATE, expiry);
        vm.warp(expiry - 30 minutes);
        vm.expectRevert(QuietModeController.NotDirectCall.selector);
        controller.renew(1, 1, expiry, valid);

        vm.startPrank(CALLER, CALLER);
        vm.warp(expiry - 30 minutes - 1);
        vm.expectRevert(QuietModeController.InvalidRenewal.selector);
        controller.renew(1, 1, expiry, valid);
        vm.warp(expiry - 30 minutes);
        vm.expectRevert(QuietModeController.InvalidApproval.selector);
        controller.renew(1, 1, expiry, wrongOperation);
        vm.expectRevert(QuietModeController.InvalidRenewal.selector);
        controller.renew(1, 2, expiry, valid);
        vm.expectRevert(QuietModeController.InvalidRenewal.selector);
        controller.renew(1, 1, expiry + 1, valid);
        assertEq(controller.expiry(), expiry);
        assertEq(controller.renewalCount(), 0);

        controller.renew(1, 1, expiry, valid);
        vm.expectRevert(QuietModeController.InvalidRenewal.selector);
        controller.renew(1, 1, expiry, valid);

        expiry = controller.expiry();
        bytes memory late = _approval(1, RENEW, expiry);
        vm.warp(expiry);
        vm.expectRevert(QuietModeController.InvalidRenewal.selector);
        controller.renew(1, 1, expiry, late);
        vm.stopPrank();
        assertEq(controller.renewalCount(), 1);
    }

    function testRenewalLimitAndNextSession() public {
        _activate();
        uint256 expiry = controller.expiry();
        for (uint256 i = 1; i <= 3; ++i) {
            vm.warp(expiry - 30 minutes);
            bytes memory signatures = _approval(1, RENEW, expiry);
            vm.prank(CALLER, CALLER);
            controller.renew(1, 1, expiry, signatures);
            expiry += 2 hours;
            assertEq(controller.expiry(), expiry);
            assertEq(controller.renewalCount(), i);
            assertEq(uint256(vm.load(address(controller), bytes32(uint256(5)))), i);
        }
        vm.warp(expiry - 30 minutes);
        bytes memory fourth = _approval(1, RENEW, expiry);
        vm.prank(CALLER, CALLER);
        vm.expectRevert(QuietModeController.InvalidRenewal.selector);
        controller.renew(1, 1, expiry, fourth);
        assertEq(controller.activationTime(), START);
        assertEq(controller.expiry(), START + 8 hours);
        assertEq(BURN.balance, COST);

        vm.deal(address(controller), COST);
        bytes memory next = _approval(2, ACTIVATE, 0);
        vm.prank(CALLER, CALLER);
        vm.expectRevert(QuietModeController.InvalidActivation.selector);
        controller.activate(1, 2, next);
        vm.warp(expiry + 1);
        vm.prank(CALLER, CALLER);
        controller.activate(1, 2, next);
        assertEq(controller.sessionID(), 2);
        assertEq(controller.renewalCount(), 0);
        assertEq(BURN.balance, 2 * COST);
    }

    function testReappointingSameWalletInvalidatesOutstandingApprovals() public {
        _activate();
        uint256 expiry = controller.expiry();
        bytes memory stale = _approval(1, RENEW, expiry);
        _appoint(WALLET);
        assertEq(controller.approvalEpoch(), 2);
        bytes memory fresh = _approval(1, RENEW, expiry);
        vm.warp(expiry - 30 minutes);
        vm.startPrank(CALLER, CALLER);
        vm.expectRevert(QuietModeController.InvalidApproval.selector);
        controller.renew(1, 1, expiry, stale);
        vm.expectRevert(QuietModeController.InvalidApproval.selector);
        controller.renew(2, 1, expiry, stale);
        controller.renew(2, 1, expiry, fresh);
        vm.stopPrank();
        assertEq(controller.expiry(), expiry + 2 hours);
        assertEq(controller.renewalCount(), 1);
    }
}
