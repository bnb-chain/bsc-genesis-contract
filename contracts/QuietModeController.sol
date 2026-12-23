// SPDX-License-Identifier: LGPL-3.0-or-later
pragma solidity 0.8.28;

/// @notice A fixed 3-of-5 signing wallet for Emergency Quiet Mode approvals.
contract QuietModeMultisig {
    bytes4 private constant VALID_SIGNATURE = 0x1626ba7e;
    bytes4 private constant INVALID_SIGNATURE = 0xffffffff;
    uint256 private constant SECP256K1_HALF_N = 0x7fffffffffffffffffffffffffffffff5d576e7357a4501ddfe92f46681b20a0;

    address[5] public signers;

    error InvalidSigners();

    constructor(
        address[5] memory signers_
    ) {
        address previous;
        for (uint256 i; i < signers_.length; i++) {
            address signer = signers_[i];
            if (signer <= previous) revert InvalidSigners();
            previous = signer;
        }
        signers = signers_;
    }

    /// @notice ERC-1271. Concatenate any three 65-byte signatures in ascending signer address order.
    function isValidSignature(bytes32 digest, bytes calldata signatures) external view returns (bytes4) {
        if (signatures.length != 195) return INVALID_SIGNATURE;

        address previous;
        for (uint256 offset; offset < signatures.length; offset += 65) {
            bytes32 r;
            bytes32 s;
            uint8 v;
            assembly ("memory-safe") {
                let start := add(signatures.offset, offset)
                r := calldataload(start)
                s := calldataload(add(start, 32))
                v := byte(0, calldataload(add(start, 64)))
            }
            if (uint256(s) > SECP256K1_HALF_N || (v != 27 && v != 28)) return INVALID_SIGNATURE;
            address signer = ecrecover(digest, v, r, s);
            if (signer <= previous || !isSigner(signer)) return INVALID_SIGNATURE;
            previous = signer;
        }
        return VALID_SIGNATURE;
    }

    function isSigner(
        address signer
    ) private view returns (bool) {
        for (uint256 i; i < signers.length; i++) {
            if (signer == signers[i]) return true;
        }
        return false;
    }
}

/// @notice Emergency Quiet Mode state and reserve at 0x0000000000000000000000000000000000002009.
/// @dev Parlia checks that more than half of the active validators have authorized activation.
/// It also enforces the pause on ordinary transactions and the gap between sessions.
contract QuietModeController {
    address private constant GOV_HUB = 0x0000000000000000000000000000000000001007;
    address private constant SYSTEM_ADDRESS = 0xffffFFFfFFffffffffffffffFfFFFfffFFFfFFfE;
    address payable private constant BURN_ADDRESS = payable(address(0xdEaD));
    uint256 private constant BURN_AMOUNT = 100_000 ether;
    uint256 private constant QUIET_PERIOD = 2 hours;
    uint256 private constant RENEWAL_WINDOW = 30 minutes;
    uint256 private constant MAX_RENEWALS = 3;
    uint8 private constant ACTIVATE = 1;
    uint8 private constant RENEW = 2;

    bytes32 private constant DOMAIN_TYPEHASH =
        keccak256("EIP712Domain(string name,string version,uint256 chainId,address verifyingContract)");
    bytes32 private constant NAME_HASH = keccak256("QuietModeMultisig");
    bytes32 private constant VERSION_HASH = keccak256("1");
    bytes32 private constant APPROVAL_TYPEHASH = keccak256(
        "QuietModeApproval(uint256 appointmentID,uint256 sessionID,uint8 operation,uint256 previousExpiry,uint256 deadline)"
    );

    // The slot order and encoding below are part of the Parlia protocol.
    QuietModeMultisig public council; // 0
    mapping(address => bool) public standingAuthorizations; // 1
    uint256 public sessionID; // 2
    uint256 public expiry; // 3
    uint256 public activationTime; // 4
    uint256 public renewalCount; // 5
    uint256 public appointmentID; // 6

    error NotGovHub();
    error NotSystemCaller();
    error InvalidCouncil();
    error InvalidApproval();
    error InvalidActivation();
    error ReserveTooLow();
    error InvalidRenewal();
    error RenewalWindowNotOpen();

    event AuthorizationChanged(address indexed validator, bool authorized);
    event CouncilAppointed(uint256 indexed appointment, address indexed wallet, address[5] signers);
    event QuietModeActivated(uint256 indexed session, uint256 activationTime, uint256 expiry, uint256 burnedBNB);
    event QuietModeRenewed(uint256 indexed session, uint256 expiry, uint256 renewals);

    modifier onlySystemCaller() {
        if (msg.sender != SYSTEM_ADDRESS) revert NotSystemCaller();
        _;
    }

    receive() external payable { }

    /// @notice Grant or revoke standing authorization for the caller's validator address.
    function setAuthorization(
        bool authorized
    ) external {
        standingAuthorizations[msg.sender] = authorized;
        emit AuthorizationChanged(msg.sender, authorized);
    }

    /// @notice Appoints the canonical wallet through BSC governance.
    /// @param key Must be "quietModeCouncil".
    /// @param value abi.encode(wallet, signers), with the same address order used at wallet deployment.
    function updateParam(string calldata key, bytes calldata value) external {
        if (msg.sender != GOV_HUB) revert NotGovHub();
        if (keccak256(bytes(key)) != keccak256("quietModeCouncil") || value.length != 192) revert InvalidCouncil();

        (address wallet, address[5] memory signers) = abi.decode(value, (address, address[5]));
        if (wallet.codehash != keccak256(type(QuietModeMultisig).runtimeCode)) revert InvalidCouncil();

        QuietModeMultisig newCouncil = QuietModeMultisig(wallet);
        address previous;
        for (uint256 i; i < signers.length; i++) {
            address signer = signers[i];
            if (signer <= previous || signer != newCouncil.signers(i)) revert InvalidCouncil();
            previous = signer;
        }
        council = newCouncil;
        ++appointmentID;
        emit CouncilAppointed(appointmentID, wallet, signers);
    }

    /// @notice EIP-712 digest for the appointed wallet. The deadline is exclusive.
    /// @param operation Use 1 to activate or 2 to renew.
    /// @param previousExpiry Use zero for activation or the current expiry for renewal.
    function approvalDigest(
        uint256 appointment,
        uint256 session,
        uint8 operation,
        uint256 previousExpiry,
        uint256 deadline
    ) public view returns (bytes32) {
        bytes32 domain =
            keccak256(abi.encode(DOMAIN_TYPEHASH, NAME_HASH, VERSION_HASH, block.chainid, address(council)));
        bytes32 approval =
            keccak256(abi.encode(APPROVAL_TYPEHASH, appointment, session, operation, previousExpiry, deadline));
        return keccak256(abi.encodePacked(hex"1901", domain, approval));
    }

    /// @notice Starts a session after Parlia checks the parent state and effective validator set.
    function activate(
        uint256 appointment,
        uint256 session,
        uint256 deadline,
        bytes calldata signatures
    ) external onlySystemCaller {
        if (block.timestamp < expiry || session != sessionID + 1) revert InvalidActivation();
        requireApproval(appointment, session, ACTIVATE, 0, deadline, signatures);
        if (address(this).balance < BURN_AMOUNT) revert ReserveTooLow();

        sessionID = session;
        activationTime = block.timestamp;
        expiry = block.timestamp + QUIET_PERIOD;
        renewalCount = 0;
        BURN_ADDRESS.transfer(BURN_AMOUNT);
        emit QuietModeActivated(session, block.timestamp, expiry, BURN_AMOUNT);
    }

    /// @notice Extends the active session by two hours from its current expiry.
    function renew(
        uint256 appointment,
        uint256 session,
        uint256 previousExpiry,
        uint256 deadline,
        bytes calldata signatures
    ) external onlySystemCaller {
        if (
            session != sessionID || previousExpiry != expiry || block.timestamp >= previousExpiry
                || renewalCount >= MAX_RENEWALS
        ) revert InvalidRenewal();
        requireApproval(appointment, session, RENEW, previousExpiry, deadline, signatures);
        if (previousExpiry - block.timestamp > RENEWAL_WINDOW) {
            if (deadline <= previousExpiry - RENEWAL_WINDOW) revert InvalidRenewal();
            revert RenewalWindowNotOpen();
        }

        expiry = previousExpiry + QUIET_PERIOD;
        ++renewalCount;
        emit QuietModeRenewed(session, expiry, renewalCount);
    }

    function requireApproval(
        uint256 appointment,
        uint256 session,
        uint8 operation,
        uint256 previousExpiry,
        uint256 deadline,
        bytes calldata signatures
    ) private view {
        QuietModeMultisig appointed = council;
        if (address(appointed) == address(0) || appointment != appointmentID || block.timestamp >= deadline) {
            revert InvalidApproval();
        }
        bytes32 digest = approvalDigest(appointment, session, operation, previousExpiry, deadline);
        if (appointed.isValidSignature(digest, signatures) != QuietModeMultisig.isValidSignature.selector) {
            revert InvalidApproval();
        }
    }
}
