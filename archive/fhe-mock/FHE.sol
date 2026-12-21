// SPDX-License-Identifier: BSD-3-Clause-Clear
pragma solidity ^0.8.24;

/// @title FHE — Zama fhEVM API-shaped library (LOCAL MOCK BACKEND)
/// @notice This file mirrors the public API surface of Zama's
///         `@fhevm/solidity/lib/FHE.sol` (euint64 handles, FHE.add/sub/select,
///         FHE.fromExternal, FHE.allow / allowThis / isAllowed) so that
///         application contracts written against it compile and behave the
///         same way locally and on a real fhEVM network.
///
///         LOCAL TESTING ONLY: the arithmetic and ACL bookkeeping are
///         delegated to a {MockCoprocessor} that stores plaintext shadows.
///         This is the same approach Zama's own Hardhat mock plugin uses
///         (mock coprocessor + ACL contract) to make FHE contracts testable
///         without a live coprocessor/KMS network.
///
///         PRODUCTION SWAP (BSC testnet deployment, D4+): delete this file,
///         import `@fhevm/solidity/lib/FHE.sol` and
///         `@fhevm/solidity/config/ZamaConfig.sol`, inherit the network
///         config, and point the relayer SDK at the BNB Chain testnet
///         coprocessor. No application-contract code changes are required:
///         every call below uses the real Zama signatures.
///
/// @dev Handles are `bytes32` ciphertext identifiers, exactly as in fhEVM.
///      A handle reveals nothing about the plaintext; decryption rights are
///      governed exclusively by the ACL (FHE.allow / FHE.isAllowed).

type euint64 is bytes32;
type ebool is bytes32;
type externalEuint64 is bytes32;

/// @notice Interface of the (mock) coprocessor + ACL backend.
interface IMockCoprocessor {
    function createInput(uint64 plaintext) external returns (bytes32 handle);
    function fromExternal(bytes32 inputHandle, bytes calldata proof) external returns (bytes32 handle);
    function asEuint64(uint64 value) external returns (bytes32 handle);
    function add(bytes32 a, bytes32 b) external returns (bytes32 handle);
    function sub(bytes32 a, bytes32 b) external returns (bytes32 handle);
    function le(bytes32 a, bytes32 b) external returns (bytes32 handle);
    function select(bytes32 cond, bytes32 a, bytes32 b) external returns (bytes32 handle);
    function allow(bytes32 handle, address account) external;
    function isAllowed(bytes32 handle, address account) external view returns (bool);
    function decrypt(bytes32 handle, address account) external view returns (uint64);
}

library FHE {
    /// @dev Storage slot (in the *calling* contract) holding the coprocessor
    ///      address. Library code executes in the caller's context, so each
    ///      application contract wires its own backend once in its constructor.
    bytes32 internal constant COPROCESSOR_SLOT = keccak256("veilpay.fhe.coprocessor");

    error CoprocessorNotSet();

    function setCoprocessor(address coprocessor_) internal {
        bytes32 slot = COPROCESSOR_SLOT;
        assembly {
            sstore(slot, coprocessor_)
        }
    }

    function coprocessor() internal view returns (IMockCoprocessor) {
        bytes32 slot = COPROCESSOR_SLOT;
        address addr;
        assembly {
            addr := sload(slot)
        }
        if (addr == address(0)) revert CoprocessorNotSet();
        return IMockCoprocessor(addr);
    }

    // ------------------------------------------------------------------
    // Input handling
    // ------------------------------------------------------------------

    /// @notice Convert an encrypted user input (created off-chain with the
    ///         Zama relayer SDK: `createEncryptedInput(contract, user)`)
    ///         into an on-chain handle, verifying the input proof.
    function fromExternal(externalEuint64 inputHandle, bytes memory proof) internal returns (euint64) {
        return euint64.wrap(coprocessor().fromExternal(externalEuint64.unwrap(inputHandle), proof));
    }

    /// @notice Encrypt a plaintext constant (e.g. zero) into a handle.
    function asEuint64(uint64 value) internal returns (euint64) {
        return euint64.wrap(coprocessor().asEuint64(value));
    }

    // ------------------------------------------------------------------
    // Homomorphic arithmetic (ciphertext in, ciphertext out)
    // ------------------------------------------------------------------

    function add(euint64 a, euint64 b) internal returns (euint64) {
        return euint64.wrap(coprocessor().add(euint64.unwrap(a), euint64.unwrap(b)));
    }

    function sub(euint64 a, euint64 b) internal returns (euint64) {
        return euint64.wrap(coprocessor().sub(euint64.unwrap(a), euint64.unwrap(b)));
    }

    /// @notice Encrypted `a <= b` comparison, result is an encrypted bool.
    function le(euint64 a, euint64 b) internal returns (ebool) {
        return ebool.wrap(coprocessor().le(euint64.unwrap(a), euint64.unwrap(b)));
    }

    /// @notice Encrypted if-then-else: returns `a` if `cond` is true else `b`.
    ///         Used for the no-revert transfer pattern (paying more than the
    ///         balance moves 0 instead of reverting, so failures leak nothing).
    function select(ebool cond, euint64 a, euint64 b) internal returns (euint64) {
        return euint64.wrap(coprocessor().select(ebool.unwrap(cond), euint64.unwrap(a), euint64.unwrap(b)));
    }

    // ------------------------------------------------------------------
    // ACL — who may decrypt a handle
    // ------------------------------------------------------------------

    /// @notice Grant `account` decryption rights over `handle`.
    function allow(euint64 handle, address account) internal {
        coprocessor().allow(euint64.unwrap(handle), account);
    }

    /// @notice Grant the calling contract itself persistent rights over
    ///         `handle` (required so the contract can keep computing on it
    ///         in later transactions).
    function allowThis(euint64 handle) internal {
        coprocessor().allow(euint64.unwrap(handle), address(this));
    }

    /// @notice Whether `account` may decrypt `handle`.
    function isAllowed(euint64 handle, address account) internal view returns (bool) {
        return coprocessor().isAllowed(euint64.unwrap(handle), account);
    }

    /// @notice Mock-only decryption hook used by tests to assert ACL
    ///         behaviour on-chain. On a real fhEVM network decryption happens
    ///         off-chain through the relayer (`userDecrypt` with an EIP-712
    ///         signature) and the KMS refuses accounts the ACL does not
    ///         allow — the same check enforced here.
    function decrypt(euint64 handle, address account) internal view returns (uint64) {
        return coprocessor().decrypt(euint64.unwrap(handle), account);
    }
}
