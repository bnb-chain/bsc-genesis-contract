// SPDX-License-Identifier: LGPL-3.0-or-later
pragma solidity 0.8.17;

import { SystemV2 } from "./SystemV2.sol";

/// @notice Emergency Quiet Mode state and reserve at 0x0000000000000000000000000000000000002009.
/// @dev Parlia checks the transaction format, parent validator majority and gap between sessions.
contract QuietModeController is SystemV2 {
    address payable private constant BURN_ADDRESS = payable(address(0xdEaD));
    uint256 private constant BURN_AMOUNT = 100_000 ether;
    uint256 private constant QUIET_PERIOD = 2 hours;
    uint256 private constant RENEWAL_WINDOW = 30 minutes;
    uint256 private constant MAX_RENEWALS = 3;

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

    event AuthorizationChanged(address indexed validator, bool authorized);
    event CouncilAppointed(uint256 indexed epoch, address indexed wallet);
    event ApprovalsInvalidated(uint256 indexed epoch, address indexed wallet);
    event QuietModeActivated(uint256 indexed session, uint256 activationTime, uint256 expiry, uint256 burnedBNB);
    event QuietModeRenewed(uint256 indexed session, uint256 expiry, uint256 renewals);

    modifier onlyCouncil() {
        if (msg.sender != council) revert NotCouncil();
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

    /// @notice Appoint the Guardian Council Safe. Governance verifies the dedicated 3-of-5 Safe,
    /// its fixed signer set and the absence of modules and guards.
    /// @param key Must be "quietModeCouncil".
    /// @param value ABI-encoded wallet address. The address must have code.
    function updateParam(string calldata key, bytes calldata value) external onlyGov {
        if (keccak256(bytes(key)) != keccak256("quietModeCouncil") || value.length != 32) revert InvalidCouncil();

        uint256 encoded = abi.decode(value, (uint256));
        if (encoded > type(uint160).max) revert InvalidCouncil();
        address wallet = address(uint160(encoded));
        if (wallet == address(0) || wallet == address(this) || wallet.code.length == 0) revert InvalidCouncil();
        // A delegated EOA can replace its code with a single key.
        if (wallet.code.length == 23 && bytes3(wallet.code) == 0xef0100) revert InvalidCouncil();

        council = wallet;
        ++approvalEpoch;
        emit CouncilAppointed(approvalEpoch, wallet);
    }

    /// @notice The current council can invalidate outstanding approvals by ordinary transaction.
    function invalidateApprovals() external onlyCouncil {
        ++approvalEpoch;
        emit ApprovalsInvalidated(approvalEpoch, council);
    }

    /// @notice Starts a session after Parlia checks the parent state and effective validator set.
    function activate(uint256 epoch, uint256 session) external onlyCouncil {
        if (block.timestamp < expiry || session != sessionID + 1) revert InvalidActivation();
        if (epoch != approvalEpoch) revert InvalidApproval();
        if (address(this).balance < BURN_AMOUNT) revert ReserveTooLow();

        sessionID = session;
        activationTime = block.timestamp;
        expiry = block.timestamp + QUIET_PERIOD;
        renewalCount = 0;
        BURN_ADDRESS.transfer(BURN_AMOUNT);
        emit QuietModeActivated(session, block.timestamp, expiry, BURN_AMOUNT);
    }

    /// @notice In the final 30 minutes, extend the current expiry by two hours.
    function renew(uint256 epoch, uint256 session, uint256 previousExpiry) external onlyCouncil {
        if (
            session != sessionID || previousExpiry != expiry || block.timestamp >= previousExpiry
                || previousExpiry - block.timestamp > RENEWAL_WINDOW || renewalCount >= MAX_RENEWALS
        ) revert InvalidRenewal();
        if (epoch != approvalEpoch) revert InvalidApproval();

        expiry = previousExpiry + QUIET_PERIOD;
        ++renewalCount;
        emit QuietModeRenewed(session, expiry, renewalCount);
    }
}
