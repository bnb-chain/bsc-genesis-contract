// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import "@openzeppelin/contracts/token/ERC20/ERC20.sol";

interface IDilithium3Verifier {
    function verify(
        bytes calldata publicKey,
        bytes32 messageHash,
        bytes calldata signature
    ) external view returns (bool);
}

/**
 * @title QRM
 * @notice Experimental post-quantum authorization token for BNB Smart Chain.
 *
   test wallet: 0x5c71cf85614c16c29b8184909d817307f70b7e9d
 * QRM is the first token launched in collaboration with Flap to introduce
 * an actual post-quantum authorization feature.
 *
 *
 * Experimental: this is not a network-wide BNB Chain cryptographic upgrade
 * and does not provide protection against every quantum attack.
 */
contract QRM is ERC20 {
    error InvalidVerifier();
    error InvalidPublicKey();
    error InvalidSignature();
    error KeyAlreadyRegistered();
    error PQTransferRequired();

    IDilithium3Verifier public immutable pqVerifier;

    mapping(address => bytes32) public pqPublicKeyHashes;
    mapping(address => uint256) public nonces;

    event PQKeyRegistered(address indexed account, bytes32 publicKeyHash);
    event PQTransfer(
        address indexed from,
        address indexed to,
        uint256 amount,
        uint256 nonce
    );

    constructor(
        address verifier,
        uint256 initialSupply
    ) ERC20("Quantum Resistant Memecoin", "QRM") {
        if (verifier == address(0)) revert InvalidVerifier();

        pqVerifier = IDilithium3Verifier(verifier);
        _mint(msg.sender, initialSupply);
    }

    /**
     * @notice Register the Dilithium-3 public key used for PQ authorization.
     * @dev Initial key enrollment is EOA-authorized; subsequent transfers
     *      use the registered post-quantum key.
     */
    function registerPQKey(bytes calldata publicKey) external {
        if (pqPublicKeyHashes[msg.sender] != bytes32(0)) {
            revert KeyAlreadyRegistered();
        }

        bytes32 keyHash = keccak256(publicKey);
        if (keyHash == bytes32(0)) revert InvalidPublicKey();

        pqPublicKeyHashes[msg.sender] = keyHash;
        emit PQKeyRegistered(msg.sender, keyHash);
    }

    /**
     * @notice Transfer tokens with a Dilithium-3 authorization.
     * @dev The signature commits to chain, contract, sender, recipient,
     *      amount and nonce to prevent replay across transfers or chains.
     */
    function transferWithPQ(
        address to,
        uint256 amount,
        bytes calldata publicKey,
        bytes calldata signature
    ) external returns (bool) {
        _transferWithPQ(msg.sender, to, amount, publicKey, signature);
        return true;
    }

    /**
     * @notice Relayed PQ-authorized transfer.
     * @dev The caller may submit the transaction, but cannot alter its
     *      signed parameters or reuse the signature.
     */
    function transferWithPQFor(
        address from,
        address to,
        uint256 amount,
        bytes calldata publicKey,
        bytes calldata signature
    ) external returns (bool) {
        _transferWithPQ(from, to, amount, publicKey, signature);
        return true;
    }

    function _transferWithPQ(
        address from,
        address to,
        uint256 amount,
        bytes calldata publicKey,
        bytes calldata signature
    ) internal {
        bytes32 keyHash = pqPublicKeyHashes[from];

        if (keyHash == bytes32(0) || keccak256(publicKey) != keyHash) {
            revert InvalidPublicKey();
        }

        uint256 nonce = nonces[from];
        bytes32 messageHash = keccak256(
            abi.encode(
                block.chainid,
                address(this),
                from,
                to,
                amount,
                nonce
            )
        );

        if (!pqVerifier.verify(publicKey, messageHash, signature)) {
            revert InvalidSignature();
        }

        nonces[from] = nonce + 1;
        _transfer(from, to, amount);

        emit PQTransfer(from, to, amount, nonce);
    }

    // Prevent standard ERC-20 transfers from bypassing PQ authorization.
    function transfer(address, uint256) public pure override returns (bool) {
        revert PQTransferRequired();
    }

    function transferFrom(
        address,
        address,
        uint256
    ) public pure override returns (bool) {
        revert PQTransferRequired();
    }
}
