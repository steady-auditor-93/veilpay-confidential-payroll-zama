// SPDX-License-Identifier: BSD-3-Clause-Clear
pragma solidity ^0.8.24;

import {FHE, euint64, ebool, externalEuint64} from "@fhevm/solidity/lib/FHE.sol";
import {ZamaBscConfig} from "@fhevm/solidity/config/ZamaConfig.sol";
import {TestUSDT} from "./TestUSDT.sol";

/// @title PayrollVault — confidential payroll on Zama fhEVM (VeilPay Confidential Payroll)
/// @notice Employers wrap test USDT into a confidential balance, pay salaries
///         as FHE-encrypted amounts, and grant auditors ACL access to
///         individual payment receipts. Chain observers see only ciphertext
///         handles: amounts and balances never appear in plaintext.
///
///         Confidentiality design (what stays encrypted / who can decrypt):
///           - Salary amounts and all balances: encrypted (euint64).
///           - Employee: can decrypt own balance and own receipts
///             (off-chain `userDecrypt` through the Zama relayer; the KMS
///             enforces the same ACL this contract maintains).
///           - Employer: can decrypt own balance and receipts it issued.
///           - Auditor: can decrypt ONLY receipts the employer explicitly
///             grants via {grantAuditor} — no balance access, no other
///             receipts (least-privilege selective disclosure).
///           - Public: sees addresses, timing, contract calls and ciphertext
///             handles. This is confidentiality, not anonymity.
///
/// @dev Built on the official Zama fhEVM Solidity library
///      (fhevm-solidity 0.14.9) with `ZamaBscConfig`, which routes to the
///      Zama coprocessor/ACL/KMS contracts on BNB Smart Chain testnet
///      (chain 97) and to the cleartext stack on the local chain (31337)
///      used by the fhevm-forge test suite. Amounts use 6-decimal USDT
///      base units, which fit comfortably in euint64.
contract PayrollVault is ZamaBscConfig {
    // ------------------------------------------------------------------
    // Types & storage
    // ------------------------------------------------------------------

    struct Receipt {
        address employer;
        address employee;
        euint64 amount; // encrypted salary amount (handle)
        uint64 timestamp;
        bool exists;
    }

    TestUSDT public immutable usdt;

    mapping(address => euint64) private _balances;
    mapping(address => bool) private _hasBalance;
    mapping(bytes32 => Receipt) private _receipts;
    mapping(address => bytes32[]) private _receiptsOfEmployee;
    mapping(address => bytes32[]) private _receiptsOfEmployer;

    /// @dev Pending public-decryption unwraps: handle → account to pay out.
    mapping(bytes32 => address) private _pendingUnwraps;

    uint256 private _receiptNonce;

    // ------------------------------------------------------------------
    // Events (handles only — never plaintext amounts, except the public
    // unwrap boundary where the amount is revealed by design)
    // ------------------------------------------------------------------

    event Wrapped(address indexed employer, bytes32 balanceHandle);
    event SalaryPaid(bytes32 indexed receiptId, address indexed employer, address indexed employee, bytes32 amountHandle);
    event AuditorGranted(bytes32 indexed receiptId, address indexed auditor);
    event UnwrapRequested(address indexed account, bytes32 handle);
    event Unwrapped(address indexed account, uint256 amount);

    // ------------------------------------------------------------------
    // Errors
    // ------------------------------------------------------------------

    error ZeroAmount();
    error ZeroAddress();
    error ReceiptNotFound(bytes32 receiptId);
    error NotReceiptEmployer(bytes32 receiptId, address caller);
    error LengthMismatch();
    error EmptyBatch();
    error UnwrapNotPending(bytes32 handle);

    constructor(TestUSDT usdt_) {
        usdt = usdt_;
    }

    // ------------------------------------------------------------------
    // Wrap / unwrap (public boundary — amount visible, like cUSDT shield)
    // ------------------------------------------------------------------

    /// @notice Wrap plaintext test USDT into a confidential balance.
    /// @dev The wrap amount is public at this boundary (same as shielding
    ///      into cUSDT); confidentiality applies to everything after.
    ///      Caller must approve this contract on the USDT token first.
    function wrap(uint256 amount) external {
        if (amount == 0) revert ZeroAmount();
        if (amount > type(uint64).max) revert ZeroAmount();
        usdt.transferFrom(msg.sender, address(this), amount);

        euint64 credit = FHE.asEuint64(uint64(amount));
        euint64 newBalance = _hasBalance[msg.sender] ? FHE.add(_balances[msg.sender], credit) : credit;
        _balances[msg.sender] = newBalance;
        _hasBalance[msg.sender] = true;
        FHE.allowThis(newBalance);
        FHE.allow(newBalance, msg.sender);

        emit Wrapped(msg.sender, euint64.unwrap(newBalance));
    }

    /// @notice Step 1 of unwrap: deduct the (encrypted) amount from the
    ///         caller's confidential balance and mark it publicly
    ///         decryptable. Requesting more than the balance deducts an
    ///         encrypted 0 instead of reverting (select pattern), so the
    ///         request itself leaks nothing about the balance.
    /// @return handle The publicly-decryptable handle to finalize with.
    function requestUnwrap(uint256 amount) external returns (bytes32 handle) {
        if (amount == 0) revert ZeroAmount();
        if (amount > type(uint64).max) revert ZeroAmount();
        if (!_hasBalance[msg.sender]) revert ZeroAmount();

        euint64 requested = FHE.asEuint64(uint64(amount));
        ebool sufficient = FHE.le(requested, _balances[msg.sender]);
        euint64 actual = FHE.select(sufficient, requested, FHE.asEuint64(0));
        euint64 newBalance = FHE.sub(_balances[msg.sender], actual);
        _balances[msg.sender] = newBalance;
        FHE.allowThis(newBalance);
        FHE.allow(newBalance, msg.sender);

        // The unwrap amount becomes public at this boundary (like
        // unshielding cUSDT); the remaining balance stays encrypted.
        FHE.allowThis(actual);
        FHE.makePubliclyDecryptable(actual);

        handle = euint64.unwrap(actual);
        _pendingUnwraps[handle] = msg.sender;
        emit UnwrapRequested(msg.sender, handle);
    }

    /// @notice Step 2 of unwrap: present the KMS public-decryption result
    ///         for a pending handle; the contract verifies the KMS
    ///         signatures on-chain and releases the plaintext USDT.
    /// @param handle Handle returned by {requestUnwrap}.
    /// @param abiEncodedCleartexts ABI-encoded decrypted value(s) from the
    ///        relayer's public decryption (single uint64 here).
    /// @param decryptionProof KMS signatures over the cleartexts.
    function finalizeUnwrap(bytes32 handle, bytes calldata abiEncodedCleartexts, bytes calldata decryptionProof)
        external
    {
        address account = _pendingUnwraps[handle];
        if (account == address(0)) revert UnwrapNotPending(handle);
        delete _pendingUnwraps[handle];

        bytes32[] memory handles = new bytes32[](1);
        handles[0] = handle;
        FHE.checkSignatures(handles, abiEncodedCleartexts, decryptionProof);

        uint64 plain = abi.decode(abiEncodedCleartexts, (uint64));
        if (plain > 0) {
            usdt.transfer(account, plain);
        }
        emit Unwrapped(account, plain);
    }

    // ------------------------------------------------------------------
    // Confidential salary payments
    // ------------------------------------------------------------------

    /// @notice Pay one employee an encrypted salary.
    /// @param employee Recipient address (public; the amount is not).
    /// @param encAmount Salary amount encrypted with the Zama relayer SDK
    ///        (`createEncryptedInput(vault, employer).add64(amount)`).
    /// @param proof Input proof produced by the SDK encryption.
    /// @return receiptId Identifier of the payment receipt (for auditing).
    /// @dev Insufficient balance does NOT revert: the transfer moves an
    ///      encrypted 0 instead (Zama's recommended pattern), so observers
    ///      cannot distinguish success from insufficient funds.
    function paySalary(address employee, externalEuint64 encAmount, bytes calldata proof)
        external
        returns (bytes32 receiptId)
    {
        return _paySalary(msg.sender, employee, encAmount, proof);
    }

    /// @notice Pay many employees in one payroll run. Each amount is
    ///         encrypted individually under one input proof; observers
    ///         learn the headcount and timing (public metadata) but no
    ///         individual salary.
    function batchPayroll(address[] calldata employees, externalEuint64[] calldata encAmounts, bytes calldata proof)
        external
        returns (bytes32[] memory receiptIds)
    {
        if (employees.length == 0) revert EmptyBatch();
        if (employees.length != encAmounts.length) revert LengthMismatch();
        receiptIds = new bytes32[](employees.length);
        for (uint256 i = 0; i < employees.length; i++) {
            receiptIds[i] = _paySalary(msg.sender, employees[i], encAmounts[i], proof);
        }
    }

    function _paySalary(address employer, address employee, externalEuint64 encAmount, bytes calldata proof)
        internal
        returns (bytes32 receiptId)
    {
        if (employee == address(0)) revert ZeroAddress();
        if (!_hasBalance[employer]) {
            // Still issue a receipt for an encrypted 0 so behaviour is
            // uniform; initialise an encrypted zero balance first.
            _balances[employer] = FHE.asEuint64(0);
            _hasBalance[employer] = true;
            FHE.allowThis(_balances[employer]);
            FHE.allow(_balances[employer], employer);
        }

        euint64 amount = FHE.fromExternal(encAmount, proof);

        // Confidential transfer with the no-revert select pattern.
        ebool sufficient = FHE.le(amount, _balances[employer]);
        euint64 moved = FHE.select(sufficient, amount, FHE.asEuint64(0));

        euint64 employerBalance = FHE.sub(_balances[employer], moved);
        _balances[employer] = employerBalance;
        FHE.allowThis(employerBalance);
        FHE.allow(employerBalance, employer);

        euint64 employeeBalance = _hasBalance[employee] ? FHE.add(_balances[employee], moved) : moved;
        _balances[employee] = employeeBalance;
        _hasBalance[employee] = true;
        FHE.allowThis(employeeBalance);
        FHE.allow(employeeBalance, employee);

        // Receipt: the moved amount as its own handle so an auditor can be
        // granted this payment only — never the underlying balances.
        euint64 receiptAmt = FHE.add(moved, FHE.asEuint64(0));
        FHE.allowThis(receiptAmt);
        FHE.allow(receiptAmt, employer);
        FHE.allow(receiptAmt, employee);

        receiptId = keccak256(abi.encodePacked(address(this), ++_receiptNonce, employer, employee, block.timestamp));
        _receipts[receiptId] = Receipt({
            employer: employer,
            employee: employee,
            amount: receiptAmt,
            timestamp: uint64(block.timestamp),
            exists: true
        });
        _receiptsOfEmployee[employee].push(receiptId);
        _receiptsOfEmployer[employer].push(receiptId);

        emit SalaryPaid(receiptId, employer, employee, euint64.unwrap(receiptAmt));
    }

    // ------------------------------------------------------------------
    // Auditor selective disclosure (ACL)
    // ------------------------------------------------------------------

    /// @notice Grant an auditor decryption rights over ONE receipt.
    /// @dev Only the employer who issued the receipt may grant. The grant
    ///      covers the receipt amount handle only — the auditor gains no
    ///      access to balances or to any other receipt. The auditor then
    ///      decrypts off-chain via the relayer's `userDecrypt`; the KMS
    ///      refuses anyone without this ACL entry.
    function grantAuditor(address auditor, bytes32 receiptId) external {
        if (auditor == address(0)) revert ZeroAddress();
        Receipt storage receipt = _receipts[receiptId];
        if (!receipt.exists) revert ReceiptNotFound(receiptId);
        if (receipt.employer != msg.sender) revert NotReceiptEmployer(receiptId, msg.sender);
        FHE.allow(receipt.amount, auditor);
        emit AuditorGranted(receiptId, auditor);
    }

    // ------------------------------------------------------------------
    // Decryption surface (handles + ACL checks)
    //
    // Decryption itself happens off-chain: the owner (or a granted
    // auditor) calls the Zama relayer's `userDecrypt` with an EIP-712
    // permit, and the KMS enforces the ACL maintained here. These views
    // expose the handles to decrypt and let any UI pre-check permission —
    // including the "try to decrypt as a stranger" negative case.
    // ------------------------------------------------------------------

    /// @notice The encrypted balance handle of an account (typed, for SDK
    ///         `userDecrypt` calls). Zero handle if never wrapped.
    function balanceOf(address account) external view returns (euint64) {
        return _balances[account];
    }

    /// @notice The encrypted amount handle of a receipt (typed).
    function receiptAmount(bytes32 receiptId) external view returns (euint64) {
        Receipt storage receipt = _receipts[receiptId];
        if (!receipt.exists) revert ReceiptNotFound(receiptId);
        return receipt.amount;
    }

    /// @notice Whether `account` may decrypt the given receipt.
    function canDecryptReceipt(bytes32 receiptId, address account) external view returns (bool) {
        Receipt storage receipt = _receipts[receiptId];
        if (!receipt.exists) return false;
        return FHE.isAllowed(receipt.amount, account);
    }

    /// @notice Whether `account` may decrypt its own balance handle.
    function canDecryptBalance(address account) external view returns (bool) {
        if (!_hasBalance[account]) return false;
        return FHE.isAllowed(_balances[account], account);
    }

    // ------------------------------------------------------------------
    // Public (observer) views — handles & metadata only
    // ------------------------------------------------------------------

    /// @notice The ciphertext handle of an account's balance as bytes32.
    ///         Public by design: a handle reveals nothing without ACL
    ///         decryption rights.
    function balanceHandle(address account) external view returns (bytes32) {
        return euint64.unwrap(_balances[account]);
    }

    function getReceipt(bytes32 receiptId)
        external
        view
        returns (address employer, address employee, bytes32 amountHandle, uint64 timestamp)
    {
        Receipt storage receipt = _receipts[receiptId];
        if (!receipt.exists) revert ReceiptNotFound(receiptId);
        return (receipt.employer, receipt.employee, euint64.unwrap(receipt.amount), receipt.timestamp);
    }

    function receiptsOfEmployee(address employee) external view returns (bytes32[] memory) {
        return _receiptsOfEmployee[employee];
    }

    function receiptsOfEmployer(address employer) external view returns (bytes32[] memory) {
        return _receiptsOfEmployer[employer];
    }
}
