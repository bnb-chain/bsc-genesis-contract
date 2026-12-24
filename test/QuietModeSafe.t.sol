// SPDX-License-Identifier: LGPL-3.0-or-later
pragma solidity 0.8.28;

import { Test } from "forge-std/Test.sol";
import { QuietModeController } from "../contracts/QuietModeController.sol";

interface ISafe {
    function setup(address[] calldata, uint256, address, bytes calldata, address, address, uint256, address) external;
    function getMessageHash(
        bytes calldata
    ) external view returns (bytes32);
    function getThreshold() external view returns (uint256);
    function changeThreshold(
        uint256
    ) external;
    function swapOwner(address previous, address oldOwner, address newOwner) external;
    function nonce() external view returns (uint256);
    function getTransactionHash(
        address,
        uint256,
        bytes calldata,
        uint8,
        uint256,
        uint256,
        uint256,
        address,
        address,
        uint256
    ) external view returns (bytes32);
    function execTransaction(
        address,
        uint256,
        bytes calldata,
        uint8,
        uint256,
        uint256,
        uint256,
        address,
        address,
        bytes calldata
    ) external returns (bool);
}

/// @dev Run with bash scripts/test-quiet-mode-safe.sh. Only the test harness needs the Safe artifacts.
contract QuietModeSafeTest is Test {
    QuietModeController private constant controller = QuietModeController(payable(address(0x2009)));
    address private constant SYSTEM = 0xffffFFFfFFffffffffffffffFfFFFfffFFFfFFfE;
    uint256 private constant START = 1 days;
    uint256 private constant DEADLINE = START + 30 minutes;

    ISafe private safe;
    // Test keys in ascending owner address order.
    uint256[5] private keys = [uint256(4), 2, 3, 1, 5];

    function _deploy(string memory name, bytes memory args) private returns (address instance) {
        string memory artifact = vm.readFile(string.concat("out/quiet-mode-safe/", name, ".json"));
        bytes memory code = bytes.concat(vm.parseJsonBytes(artifact, ".bytecode"), args);
        assembly ("memory-safe") {
            instance := create(0, add(code, 32), mload(code))
        }
        assertGt(instance.code.length, 0);
    }

    function setUp() public {
        vm.skip(!vm.envOr("QUIET_MODE_SAFE_TEST", false));
        vm.warp(START);
        vm.etch(address(controller), type(QuietModeController).runtimeCode);
        vm.deal(address(controller), 100_000 ether);
        safe = ISafe(_deploy("SafeProxy", abi.encode(_deploy("Safe", ""))));
        address[] memory owners = new address[](keys.length);
        for (uint256 i; i < owners.length; i++) {
            owners[i] = vm.addr(keys[i]);
        }
        address handler = _deploy("CompatibilityFallbackHandler", "");
        safe.setup(owners, 3, address(0), "", handler, address(0), 0, address(0));
        vm.prank(address(0x1007));
        controller.updateParam("quietModeCouncil", abi.encode(address(safe)));
    }

    function _sign(bytes32 digest, uint256 count) private view returns (bytes memory signatures) {
        for (uint256 i; i < count; i++) {
            (uint8 v, bytes32 r, bytes32 s) = vm.sign(keys[i], digest);
            signatures = bytes.concat(signatures, abi.encodePacked(r, s, v));
        }
    }

    function _approve(bytes32 digest, uint256 count) private view returns (bytes memory) {
        return _sign(safe.getMessageHash(abi.encode(digest)), count);
    }

    function _exec(address to, bytes memory data) private {
        bytes32 txHash = safe.getTransactionHash(to, 0, data, 0, 0, 0, 0, address(0), address(0), safe.nonce());
        bytes memory signatures = _sign(txHash, safe.getThreshold());
        assertTrue(safe.execTransaction(to, 0, data, 0, 0, 0, 0, address(0), address(0), signatures));
    }

    function _activationDigest() private view returns (bytes32) {
        return controller.approvalDigest(controller.appointmentID(), 1, 1, 0, START, DEADLINE);
    }

    function _reject(
        bytes memory signatures
    ) private {
        vm.prank(SYSTEM);
        vm.expectRevert(QuietModeController.InvalidApproval.selector);
        controller.activate{ gas: 1_000_000 }(1, 1, START, DEADLINE, signatures);
        assertEq(address(controller).balance, 100_000 ether);
        assertEq(controller.sessionID(), 0);
    }

    function testOfflineSignaturesActivateAndRenewThreeTimes() public {
        bytes32 digest = _activationDigest();
        _reject(_approve(digest, 2));
        _reject(_sign(digest, 3));
        bytes memory signatures = _approve(digest, 3);
        vm.prank(SYSTEM);
        controller.activate{ gas: 1_000_000 }(1, 1, START, DEADLINE, signatures);
        assertEq(address(controller).balance, 0);

        for (uint256 i; i < 3; ++i) {
            uint256 expiry = controller.expiry();
            uint256 from = expiry - 30 minutes;
            vm.warp(from);
            digest = controller.approvalDigest(1, 1, 2, expiry, from, expiry);
            signatures = _approve(digest, 3);
            vm.prank(SYSTEM);
            controller.renew{ gas: 1_000_000 }(1, 1, expiry, from, expiry, signatures);
        }
        assertEq(controller.expiry(), START + 8 hours);
        assertEq(safe.nonce(), 0);
    }

    function testFourOfFivePolicyUsesTheWalletThreshold() public {
        _exec(address(safe), abi.encodeCall(ISafe.changeThreshold, (4)));
        bytes32 digest = _activationDigest();
        _reject(_approve(digest, 3));
        bytes memory signatures = _approve(digest, 4);
        vm.prank(SYSTEM);
        controller.activate{ gas: 1_000_000 }(1, 1, START, DEADLINE, signatures);
    }

    function testThresholdChangesAloneDoNotRevokeAnApproval() public {
        bytes memory approval = _approve(_activationDigest(), 3);
        _exec(address(safe), abi.encodeCall(ISafe.changeThreshold, (4)));
        _reject(approval);
        _exec(address(safe), abi.encodeCall(ISafe.changeThreshold, (3)));
        vm.prank(SYSTEM);
        controller.activate(1, 1, START, DEADLINE, approval);
    }

    function testSignedInvalidationSurvivesThresholdChanges() public {
        bytes memory stale = _approve(_activationDigest(), 3);
        _exec(address(safe), abi.encodeCall(ISafe.changeThreshold, (4)));
        _exec(address(controller), abi.encodeCall(QuietModeController.invalidateApprovals, ()));
        _exec(address(safe), abi.encodeCall(ISafe.changeThreshold, (3)));
        _reject(stale);
        assertEq(controller.appointmentID(), 2);
        vm.prank(SYSTEM);
        vm.expectRevert(QuietModeController.InvalidApproval.selector);
        controller.activate(2, 1, START, DEADLINE, stale);
        bytes memory fresh = _approve(_activationDigest(), 3);
        vm.prank(SYSTEM);
        controller.activate(2, 1, START, DEADLINE, fresh);
    }

    function testCurrentOwnerSetEnforcedBySafe() public {
        bytes memory stale = _approve(_activationDigest(), 3);
        _exec(address(safe), abi.encodeCall(ISafe.swapOwner, (address(1), vm.addr(keys[0]), vm.addr(6))));
        _reject(stale);
    }
}
