// SPDX-License-Identifier: BSD-3-Clause-Clear
pragma solidity ^0.8.24;

import {FHE, euint64, ebool, externalEuint64} from "./fhe/FHE.sol";
import {TestUSDT} from "./TestUSDT.sol";

/// @title PayrollVault — confidential payroll on Zama fhEVM (VeilPay Confidential Payroll)
/// @notice Employers wrap test USDT into a confidential balance, pay salaries
///         as FHE-encrypted amounts, and grant auditors ACL access to
///         individual payment receipts. Chain observers see only ciphertext
///         handles: amounts and balances never appear in plaintext.
///
///         Confidentiality design (what stays encrypted / who can decrypt):
///           - Salary amounts and all balances: encrypted (euint64).
///           - Employee: can decrypt own balance and own receipts.
///           - Employer: can decrypt own balance and receipts it issued.
///           - Auditor: can decrypt ONLY receipts the employer explicitly
///             grants via {grantAuditor} — no balance access, no other
///             receipts (least-privilege selective disclosure).
///           - Public: sees addresses, timing, contract calls and ciphertext
///             handles. This is confidentiality, not anonymity.
///
/// @dev Written against the Zama fhEVM Solidity API (`@fhevm/solidity`).
///      Locally it runs against a mock coprocessor (see fhe/FHE.sol);
///      on BNB Smart Chain testnet the same source compiles against the
///      official library + ZamaConfig. Amounts use 6-decimal USDT base
///      units, which fit comfortably in euint64.
contract PayrollVault {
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

    uint256 private _receiptNonce;

    // ------------------------------------------------------------------
    // Events (handles only — never plaintext amounts)
    // ------------------------------------------------------------------

    event Wrapped(address indexed employer, bytes32 balanceHandle);
    event SalaryPaid(bytes32 indexed receiptId, address indexed employer, address indexed employee, bytes32 amountHandle);
    event AuditorGranted(bytes32 indexed receiptId, address indexed auditor);
    event Unwrapped(address indexed account, uint256 amount);

    // ------------------------------------------------------------------
    // Errors
    // ------------------------------------------------------------------

    error ZeroAmount();
    error ZeroAddress();
    error ReceiptNotFound(bytes32 receiptId);
    error NotReceiptEmployer(bytes32 receiptId, address caller);
    error DecryptionNotAllowed(bytes32 handle, address account);
    error LengthMismatch();
    error EmptyBatch();

    constructor(TestUSDT usdt_, address coprocessor) {
        usdt = usdt_;
        FHE.setCoprocessor(coprocessor);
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

    /// @notice Unwrap confidential balance back to plaintext USDT.
    /// @dev On a real fhEVM network this is a two-step flow (public-decrypt
    ///      request → KMS proof → finalize). Locally the mock performs the
    ///      ACL-checked decryption synchronously. Only the balance owner
    ///      can unwrap, and only up to their encrypted balance: requesting
    ///      more than the balance unwraps 0 (select pattern, no revert).
    function unwrap(uint256 amount) external {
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

        uint64 plain = FHE.decrypt(actual, address(this));
        if (plain > 0) {
            usdt.transfer(msg.sender, plain);
        }
        emit Unwrapped(msg.sender, plain);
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
    ///         encrypted individually; observers learn the headcount and
    ///         timing (public metadata) but no individual salary.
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
        euint64 receiptAmount = FHE.add(moved, FHE.asEuint64(0));
        FHE.allowThis(receiptAmount);
        FHE.allow(receiptAmount, employer);
        FHE.allow(receiptAmount, employee);

        receiptId = keccak256(abi.encodePacked(address(this), ++_receiptNonce, employer, employee, block.timestamp));
        _receipts[receiptId] = Receipt({
            employer: employer,
            employee: employee,
            amount: receiptAmount,
            timestamp: uint64(block.timestamp),
            exists: true
        });
        _receiptsOfEmployee[employee].push(receiptId);
        _receiptsOfEmployer[employer].push(receiptId);

        emit SalaryPaid(receiptId, employer, employee, euint64.unwrap(receiptAmount));
    }

    // ------------------------------------------------------------------
    // Auditor selective disclosure (ACL)
    // ------------------------------------------------------------------

    /// @notice Grant an auditor decryption rights over ONE receipt.
    /// @dev Only the employer who issued the receipt may grant. The grant
    ///      covers the receipt amount handle only — the auditor gains no
    ///      access to balances or to any other receipt.
    function grantAuditor(address auditor, bytes32 receiptId) external {
        if (auditor == address(0)) revert ZeroAddress();
        Receipt storage receipt = _receipts[receiptId];
        if (!receipt.exists) revert ReceiptNotFound(receiptId);
        if (receipt.employer != msg.sender) revert NotReceiptEmployer(receiptId, msg.sender);
        FHE.allow(receipt.amount, auditor);
        emit AuditorGranted(receiptId, auditor);
    }

    // ------------------------------------------------------------------
    // Decryption surface (ACL-gated)
    // ------------------------------------------------------------------

    /// @notice Decrypt a receipt amount. Succeeds only for the employer,
    ///         the employee, or an auditor granted via {grantAuditor};
    ///         every other account reverts.
    /// @dev On fhEVM this decryption happens off-chain via the relayer's
    ///      `userDecrypt` (EIP-712 signed); the KMS enforces the same ACL
    ///      check performed here. This on-chain view exists so tests (and
    ///      the demo's "try to decrypt as a stranger" moment) can assert
    ///      the negative case directly.
    function decryptReceipt(bytes32 receiptId) external view returns (uint64) {
        Receipt storage receipt = _receipts[receiptId];
        if (!receipt.exists) revert ReceiptNotFound(receiptId);
        if (!FHE.isAllowed(receipt.amount, msg.sender)) {
            revert DecryptionNotAllowed(euint64.unwrap(receipt.amount), msg.sender);
        }
        return FHE.decrypt(receipt.amount, msg.sender);
    }

    /// @notice Decrypt the caller's own confidential balance.
    function decryptMyBalance() external view returns (uint64) {
        if (!_hasBalance[msg.sender]) return 0;
        if (!FHE.isAllowed(_balances[msg.sender], msg.sender)) {
            revert DecryptionNotAllowed(euint64.unwrap(_balances[msg.sender]), msg.sender);
        }
        return FHE.decrypt(_balances[msg.sender], msg.sender);
    }

    /// @notice Whether `account` may decrypt the given receipt.
    function canDecryptReceipt(bytes32 receiptId, address account) external view returns (bool) {
        Receipt storage receipt = _receipts[receiptId];
        if (!receipt.exists) return false;
        return FHE.isAllowed(receipt.amount, account);
    }

    // ------------------------------------------------------------------
    // Public (observer) views — handles & metadata only
    // ------------------------------------------------------------------

    /// @notice The ciphertext handle of an account's balance. Public by
    ///         design: a handle reveals nothing without ACL decryption.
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
