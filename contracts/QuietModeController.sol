// SPDX-License-Identifier: LGPL-3.0-or-later
pragma solidity 0.8.17;

import { ECDSA } from "@openzeppelin/contracts/utils/cryptography/ECDSA.sol";
import { SignatureChecker } from "@openzeppelin/contracts/utils/cryptography/SignatureChecker.sol";
import { SystemV2 } from "./SystemV2.sol";

/// @notice Emergency Quiet Mode state and reserve at 0x0000000000000000000000000000000000002009.
/// @dev Parlia checks the transaction format, parent validator majority and gap between sessions.
contract QuietModeController is SystemV2 {
    address payable private constant BURN_ADDRESS = payable(address(0xdEaD));
    uint256 private constant BURN_AMOUNT = 100_000 ether;
    uint256 private constant QUIET_PERIOD = 2 hours;
    uint256 private constant RENEWAL_WINDOW = 30 minutes;
    uint256 private constant MAX_RENEWALS = 3;
    uint256 private constant MAX_SIGNATURE_BYTES = 4096;
    uint8 private constant ACTIVATE = 1;
    uint8 private constant RENEW = 2;

    bytes32 private constant DOMAIN_TYPEHASH =
        keccak256("EIP712Domain(string name,string version,uint256 chainId,address verifyingContract)");
    bytes32 private constant NAME_HASH = keccak256("QuietModeController");
    bytes32 private constant VERSION_HASH = keccak256("1");
    bytes32 private constant APPROVAL_TYPEHASH =
        keccak256("QuietModeApproval(uint256 approvalEpoch,uint256 sessionID,uint8 operation,uint256 previousExpiry)");

    // The slot order and encoding below are part of the Parlia protocol.
    address public council; // 0
    mapping(address => bool) public standingAuthorizations; // 1
    uint256 public sessionID; // 2
    uint256 public expiry; // 3
    uint256 public activationTime; // 4
    uint256 public renewalCount; // 5
    uint256 public approvalEpoch; // 6

    error NotCouncil();
    error InvalidCouncil();
    error InvalidApproval();
    error InvalidActivation();
    error ReserveTooLow();
    error InvalidRenewal();
    error NotDirectCall();

    event AuthorizationChanged(address indexed validator, bool authorized);
    event CouncilAppointed(uint256 indexed epoch, address indexed wallet);
    event ApprovalsInvalidated(uint256 indexed epoch, address indexed wallet);
    event QuietModeActivated(uint256 indexed session, uint256 activationTime, uint256 expiry, uint256 burnedBNB);
    event QuietModeRenewed(uint256 indexed session, uint256 expiry, uint256 renewals);

    /// @dev Defense in depth only. This rejects ordinary nested calls from contracts. Parlia remains authoritative
    /// for the direct transaction shape, including senders with EIP-7702 delegations.
    modifier onlyDirectCall() {
        if (msg.sender != tx.origin) revert NotDirectCall();
        _;
    }

    /// @notice Fund the burn reserve. No withdrawals are available. Unspent BNB stays for future activations.
    receive() external payable { }

    /// @notice Grant or revoke standing authorization for the caller's consensus address.
    /// @dev Parlia reads slot 1 by effective consensus address, not by StakeHub operator.
    /// StakeHub.editConsensusAddress does not migrate grants. Authorize the new address
    /// before rotation and revoke the old grant when retiring the old key.
    function setAuthorization(
        bool authorized
    ) external {
        standingAuthorizations[msg.sender] = authorized;
        emit AuthorizationChanged(msg.sender, authorized);
    }

    /// @notice Appoint the Guardian Council wallet. Governance vets it as a 3-of-5 ERC-1271 wallet
    /// with a fixed signer set.
    /// @param key Must be "quietModeCouncil".
    /// @param value ABI-encoded wallet address. The address must have code.
    function updateParam(string calldata key, bytes calldata value) external onlyGov {
        if (keccak256(bytes(key)) != keccak256("quietModeCouncil") || value.length != 32) revert InvalidCouncil();

        uint256 encoded = abi.decode(value, (uint256));
        if (encoded > type(uint160).max) revert InvalidCouncil();
        address wallet = address(uint160(encoded));
        if (wallet == address(0) || wallet == address(this) || wallet.code.length == 0) revert InvalidCouncil();

        council = wallet;
        ++approvalEpoch;
        emit CouncilAppointed(approvalEpoch, wallet);
    }

    /// @notice The current council can invalidate outstanding approvals by ordinary transaction.
    function invalidateApprovals() external {
        if (msg.sender != council) revert NotCouncil();
        ++approvalEpoch;
        emit ApprovalsInvalidated(approvalEpoch, council);
    }

    /// @notice EIP-712 digest for the appointed wallet.
    /// @dev The epoch permits revocation. A renewal also binds the current expiry.
    /// @param operation Use 1 to activate or 2 to renew.
    /// @param previousExpiry Use zero for activation or the current expiry for renewal.
    function approvalDigest(
        uint256 epoch,
        uint256 session,
        uint8 operation,
        uint256 previousExpiry
    ) public view returns (bytes32) {
        bytes32 domain = keccak256(abi.encode(DOMAIN_TYPEHASH, NAME_HASH, VERSION_HASH, block.chainid, address(this)));
        bytes32 approval = keccak256(abi.encode(APPROVAL_TYPEHASH, epoch, session, operation, previousExpiry));
        return ECDSA.toTypedDataHash(domain, approval);
    }

    /// @notice Starts a session after Parlia checks the parent state and effective validator set.
    function activate(uint256 epoch, uint256 session, bytes calldata signatures) external onlyDirectCall {
        if (block.timestamp < expiry || session != sessionID + 1) revert InvalidActivation();
        requireApproval(epoch, session, ACTIVATE, 0, signatures);
        if (address(this).balance < BURN_AMOUNT) revert ReserveTooLow();

        sessionID = session;
        activationTime = block.timestamp;
        expiry = block.timestamp + QUIET_PERIOD;
        renewalCount = 0;
        BURN_ADDRESS.transfer(BURN_AMOUNT);
        emit QuietModeActivated(session, block.timestamp, expiry, BURN_AMOUNT);
    }

    /// @notice In the final 30 minutes, extend the current expiry by two hours.
    function renew(
        uint256 epoch,
        uint256 session,
        uint256 previousExpiry,
        bytes calldata signatures
    ) external onlyDirectCall {
        if (
            session != sessionID || previousExpiry != expiry || block.timestamp >= previousExpiry
                || previousExpiry - block.timestamp > RENEWAL_WINDOW || renewalCount >= MAX_RENEWALS
        ) revert InvalidRenewal();
        requireApproval(epoch, session, RENEW, previousExpiry, signatures);

        expiry = previousExpiry + QUIET_PERIOD;
        ++renewalCount;
        emit QuietModeRenewed(session, expiry, renewalCount);
    }

    /// @dev Only the appointed wallet's ERC-1271 answer counts. The check uses STATICCALL. It has no ECDSA
    /// fallback, so a key that controls the wallet address cannot approve alone.
    function requireApproval(
        uint256 epoch,
        uint256 session,
        uint8 operation,
        uint256 previousExpiry,
        bytes calldata signatures
    ) private view {
        address wallet = council;
        if (
            wallet == address(0) || epoch != approvalEpoch || signatures.length == 0
                || signatures.length > MAX_SIGNATURE_BYTES
        ) revert InvalidApproval();

        bytes32 digest = approvalDigest(epoch, session, operation, previousExpiry);
        if (!SignatureChecker.isValidERC1271SignatureNow(wallet, digest, signatures)) revert InvalidApproval();
    }
}
