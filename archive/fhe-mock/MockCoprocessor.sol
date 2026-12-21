// SPDX-License-Identifier: BSD-3-Clause-Clear
pragma solidity ^0.8.24;

import {IMockCoprocessor} from "./FHE.sol";

/// @title MockCoprocessor — local stand-in for the Zama coprocessor + ACL + KMS
/// @notice LOCAL TESTING ONLY. Stores a plaintext shadow per ciphertext
///         handle and enforces the same ACL rules the real fhEVM stack
///         enforces (coprocessor computes, ACL contract gates decryption,
///         KMS refuses non-allowed accounts). Never deploy this to a public
///         network: the plaintext shadows would defeat confidentiality.
/// @dev Mirrors the role of Zama's Hardhat FHEVM mock (mock coprocessor,
///      ACL and KMS verifier contracts) so Foundry tests exercise real
///      application logic — including decryption-permission negative cases.
contract MockCoprocessor is IMockCoprocessor {
    error UnknownHandle(bytes32 handle);
    error NotAllowed(bytes32 handle, address account);
    error InvalidProof();

    uint256 private _nonce;

    mapping(bytes32 => uint64) private _plaintext;
    mapping(bytes32 => bool) private _exists;
    mapping(bytes32 => bool) private _isBool;
    mapping(bytes32 => mapping(address => bool)) private _allowed;

    event HandleCreated(bytes32 indexed handle);
    event Allowed(bytes32 indexed handle, address indexed account);

    // ------------------------------------------------------------------
    // Handle creation
    // ------------------------------------------------------------------

    function _newHandle(uint64 value, bool isBool) internal returns (bytes32 handle) {
        handle = keccak256(abi.encodePacked(address(this), ++_nonce, value, block.timestamp));
        _plaintext[handle] = value;
        _exists[handle] = true;
        _isBool[handle] = isBool;
        emit HandleCreated(handle);
    }

    /// @notice Test helper simulating the relayer SDK encrypting a user
    ///         input off-chain. Returns an input handle to pass (with a
    ///         proof) into `FHE.fromExternal`.
    function createInput(uint64 plaintext) external returns (bytes32 handle) {
        return _newHandle(plaintext, false);
    }

    function fromExternal(bytes32 inputHandle, bytes calldata proof) external returns (bytes32 handle) {
        if (!_exists[inputHandle]) revert UnknownHandle(inputHandle);
        if (proof.length == 0) revert InvalidProof();
        // Real fhEVM verifies the ZK input proof here (coprocessor input
        // verification). The mock only checks presence; the handle is
        // re-issued so input handles and state handles stay distinct.
        handle = _newHandle(_plaintext[inputHandle], false);
        _allowed[handle][msg.sender] = true;
    }

    function asEuint64(uint64 value) external returns (bytes32 handle) {
        handle = _newHandle(value, false);
        _allowed[handle][msg.sender] = true;
    }

    // ------------------------------------------------------------------
    // Homomorphic ops (plaintext shadows, ciphertext handles out)
    // ------------------------------------------------------------------

    function _value(bytes32 handle) internal view returns (uint64) {
        if (!_exists[handle]) revert UnknownHandle(handle);
        return _plaintext[handle];
    }

    function add(bytes32 a, bytes32 b) external returns (bytes32 handle) {
        handle = _newHandle(_value(a) + _value(b), false);
        _allowed[handle][msg.sender] = true;
    }

    function sub(bytes32 a, bytes32 b) external returns (bytes32 handle) {
        uint64 va = _value(a);
        uint64 vb = _value(b);
        // fhEVM euint64 subtraction wraps; application contracts avoid
        // underflow with the select() pattern. Mirror wrapping semantics.
        uint64 result;
        unchecked {
            result = va - vb;
        }
        handle = _newHandle(result, false);
        _allowed[handle][msg.sender] = true;
    }

    function le(bytes32 a, bytes32 b) external returns (bytes32 handle) {
        handle = _newHandle(_value(a) <= _value(b) ? 1 : 0, true);
        _allowed[handle][msg.sender] = true;
    }

    function select(bytes32 cond, bytes32 a, bytes32 b) external returns (bytes32 handle) {
        handle = _newHandle(_value(cond) != 0 ? _value(a) : _value(b), false);
        _allowed[handle][msg.sender] = true;
    }

    // ------------------------------------------------------------------
    // ACL + decryption
    // ------------------------------------------------------------------

    function allow(bytes32 handle, address account) external {
        if (!_exists[handle]) revert UnknownHandle(handle);
        _allowed[handle][account] = true;
        emit Allowed(handle, account);
    }

    function isAllowed(bytes32 handle, address account) external view returns (bool) {
        return _allowed[handle][account];
    }

    /// @notice The KMS gate: decryption succeeds only for ACL-allowed
    ///         accounts. This is the check the negative tests target.
    function decrypt(bytes32 handle, address account) external view returns (uint64) {
        if (!_exists[handle]) revert UnknownHandle(handle);
        if (!_allowed[handle][account]) revert NotAllowed(handle, account);
        return _plaintext[handle];
    }
}
