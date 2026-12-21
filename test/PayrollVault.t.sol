// SPDX-License-Identifier: BSD-3-Clause-Clear
pragma solidity ^0.8.24;

import {TestFhevm} from "@fhevm/forge/TestFhevm.sol";
import {LibEncryptedInput, EncryptedInput} from "@fhevm/forge/LibEncryptedInput.sol";
import {euint64, externalEuint64} from "encrypted-types/EncryptedTypes.sol";
import {PayrollVault} from "../contracts/PayrollVault.sol";
import {TestUSDT} from "../contracts/TestUSDT.sol";

/// @title PayrollVault tests on the official Zama cleartext stack
///        (fhevm-forge) — wrap / pay / batch / ACL auditor disclosure,
///        including the decryption-permission negative cases the Zama
///        track judging asks for ("who can decrypt it?").
///
///        Decryption in these tests goes through the same ACL checks the
///        production KMS enforces: `decrypt(handle, vault, key)` reverts
///        for accounts the vault never allowed, exactly like a relayer
///        `userDecrypt` refusal on BSC testnet.
contract PayrollVaultTest is TestFhevm {
    using LibEncryptedInput for EncryptedInput;

    TestUSDT internal usdt;
    PayrollVault internal vault;

    address internal employer;
    uint256 internal employerKey;
    address internal bob;
    uint256 internal bobKey;
    address internal carol;
    uint256 internal carolKey;
    address internal dave;
    uint256 internal daveKey;
    address internal auditor;
    uint256 internal auditorKey;
    address internal stranger;
    uint256 internal strangerKey;

    uint256 internal constant ONE = 1_000_000; // 1 USDT (6 decimals)

    function setUp() public override {
        super.setUp();
        (employer, employerKey) = makeAddrAndKey("employer");
        (bob, bobKey) = makeAddrAndKey("bob");
        (carol, carolKey) = makeAddrAndKey("carol");
        (dave, daveKey) = makeAddrAndKey("dave");
        (auditor, auditorKey) = makeAddrAndKey("auditor");
        (stranger, strangerKey) = makeAddrAndKey("stranger");

        usdt = new TestUSDT();
        vault = new PayrollVault(usdt);

        usdt.mint(employer, 1_000 * ONE);
        vm.prank(employer);
        usdt.approve(address(vault), type(uint256).max);
    }

    // ------------------------------------------------------------------
    // Helpers
    // ------------------------------------------------------------------

    function _keyOf(address account) internal view returns (uint256) {
        if (account == employer) return employerKey;
        if (account == bob) return bobKey;
        if (account == carol) return carolKey;
        if (account == dave) return daveKey;
        if (account == auditor) return auditorKey;
        return strangerKey;
    }

    /// @dev Encrypt `amount` for the vault as the employer (relayer-SDK
    ///      equivalent), returning the input handle + proof.
    function _enc(uint64 amount) internal returns (externalEuint64 handle, bytes memory proof) {
        return encryptUint64(amount, address(vault), employer);
    }

    function _wrap(uint256 amount) internal {
        vm.prank(employer);
        vault.wrap(amount);
    }

    function _pay(address employee, uint64 amount) internal returns (bytes32 receiptId) {
        (externalEuint64 enc, bytes memory proof) = _enc(amount);
        vm.prank(employer);
        return vault.paySalary(employee, enc, proof);
    }

    /// @dev ACL-checked balance decryption as the account owner.
    function _balanceOf(address account) internal returns (uint64) {
        if (vault.balanceHandle(account) == bytes32(0)) return 0;
        return decrypt(vault.balanceOf(account), address(vault), _keyOf(account));
    }

    /// @dev ACL-checked receipt decryption as `account`.
    function _decryptReceiptAs(bytes32 receiptId, address account) internal returns (uint64) {
        return decrypt(vault.receiptAmount(receiptId), address(vault), _keyOf(account));
    }

    /// @dev External wrapper so negative cases can use vm.expectRevert.
    function tryDecryptReceiptAs(bytes32 receiptId, address account) external returns (uint64) {
        return _decryptReceiptAs(receiptId, account);
    }

    /// @dev Full two-step unwrap: request → KMS public decryption → finalize.
    function _unwrap(address account, uint256 amount) internal {
        vm.prank(account);
        bytes32 handle = vault.requestUnwrap(amount);
        (uint64 clear, bytes memory proof) = decryptPublicWithSignatures(euint64.wrap(handle));
        vault.finalizeUnwrap(handle, abi.encode(clear), proof);
    }

    // ------------------------------------------------------------------
    // Wrap
    // ------------------------------------------------------------------

    function test_WrapCreditsConfidentialBalance() public {
        _wrap(100 * ONE);
        assertEq(_balanceOf(employer), 100 * ONE, "employer balance should be 100 USDT");
        assertEq(usdt.balanceOf(address(vault)), 100 * ONE, "vault should custody wrapped USDT");
        assertEq(usdt.balanceOf(employer), 900 * ONE, "employer plaintext balance should drop by 100");
    }

    function test_WrapAccumulates() public {
        _wrap(40 * ONE);
        _wrap(60 * ONE);
        assertEq(_balanceOf(employer), 100 * ONE, "two wraps should accumulate to 100 USDT");
    }

    function test_WrapZeroReverts() public {
        vm.prank(employer);
        vm.expectRevert(PayrollVault.ZeroAmount.selector);
        vault.wrap(0);
    }

    function test_WrapWithoutAllowanceReverts() public {
        (address noApproval,) = makeAddrAndKey("noApproval");
        usdt.mint(noApproval, 10 * ONE);
        vm.prank(noApproval);
        vm.expectRevert(TestUSDT.InsufficientAllowance.selector);
        vault.wrap(10 * ONE);
    }

    // ------------------------------------------------------------------
    // Pay salary
    // ------------------------------------------------------------------

    function test_PaySalaryMovesEncryptedAmount() public {
        _wrap(100 * ONE);
        bytes32 receiptId = _pay(bob, uint64(30 * ONE));

        assertEq(_balanceOf(employer), 70 * ONE, "employer should keep 70 USDT");
        assertEq(_balanceOf(bob), 30 * ONE, "bob should receive 30 USDT");
        assertEq(_decryptReceiptAs(receiptId, bob), 30 * ONE, "bob decrypts own receipt: 30 USDT");
        assertEq(_decryptReceiptAs(receiptId, employer), 30 * ONE, "employer decrypts issued receipt: 30 USDT");
    }

    function test_PaySalaryInsufficientBalanceMovesZeroWithoutRevert() public {
        _wrap(10 * ONE);
        // Paying 30 with only 10 wrapped must NOT revert (a revert would
        // leak the failure to observers); it moves an encrypted 0.
        bytes32 receiptId = _pay(bob, uint64(30 * ONE));
        assertEq(_balanceOf(employer), 10 * ONE, "employer balance unchanged");
        assertEq(_balanceOf(bob), 0, "bob receives 0");
        assertEq(_decryptReceiptAs(receiptId, bob), 0, "receipt records encrypted 0");
    }

    function test_PaySalaryFromEmptyVaultMovesZero() public {
        bytes32 receiptId = _pay(bob, uint64(30 * ONE));
        assertEq(_balanceOf(bob), 0, "bob receives 0 from empty vault");
        assertEq(_decryptReceiptAs(receiptId, bob), 0, "receipt records encrypted 0");
    }

    function test_BatchPayrollPaysEveryoneAndConserves() public {
        _wrap(100 * ONE);
        address[] memory employees = new address[](3);
        employees[0] = bob;
        employees[1] = carol;
        employees[2] = dave;

        EncryptedInput memory input = encryptValues(
            tvUint64(uint64(30 * ONE)), tvUint64(uint64(25 * ONE)), tvUint64(uint64(20 * ONE)), address(vault), employer
        );
        externalEuint64[] memory amounts = new externalEuint64[](3);
        amounts[0] = input.externalEuint64At(0);
        amounts[1] = input.externalEuint64At(1);
        amounts[2] = input.externalEuint64At(2);

        vm.prank(employer);
        bytes32[] memory receipts = vault.batchPayroll(employees, amounts, input.inputProof());

        assertEq(receipts.length, 3, "three receipts expected");
        assertEq(_balanceOf(bob), 30 * ONE, "bob 30");
        assertEq(_balanceOf(carol), 25 * ONE, "carol 25");
        assertEq(_balanceOf(dave), 20 * ONE, "dave 20");
        assertEq(_balanceOf(employer), 25 * ONE, "employer keeps 25 (100-75)");
        assertEq(_decryptReceiptAs(receipts[1], carol), 25 * ONE, "carol decrypts own receipt");
    }

    function test_BatchPayrollLengthMismatchReverts() public {
        _wrap(100 * ONE);
        address[] memory employees = new address[](2);
        employees[0] = bob;
        employees[1] = carol;
        (externalEuint64 enc, bytes memory proof) = _enc(uint64(30 * ONE));
        externalEuint64[] memory amounts = new externalEuint64[](1);
        amounts[0] = enc;
        vm.prank(employer);
        vm.expectRevert(PayrollVault.LengthMismatch.selector);
        vault.batchPayroll(employees, amounts, proof);
    }

    // ------------------------------------------------------------------
    // ACL auditor disclosure + decryption negative cases
    // ------------------------------------------------------------------

    function test_StrangerCannotDecryptReceipt() public {
        _wrap(100 * ONE);
        bytes32 receiptId = _pay(bob, uint64(30 * ONE));
        assertFalse(vault.canDecryptReceipt(receiptId, stranger), "stranger has no ACL entry");
        vm.expectRevert();
        this.tryDecryptReceiptAs(receiptId, stranger);
    }

    function test_EmployeeCannotDecryptAnotherEmployeesReceipt() public {
        _wrap(100 * ONE);
        bytes32 bobReceipt = _pay(bob, uint64(30 * ONE));
        _pay(carol, uint64(25 * ONE));
        assertFalse(vault.canDecryptReceipt(bobReceipt, carol), "carol has no ACL entry on bob receipt");
        vm.expectRevert();
        this.tryDecryptReceiptAs(bobReceipt, carol);
    }

    function test_AuditorCannotDecryptBeforeGrant() public {
        _wrap(100 * ONE);
        bytes32 receiptId = _pay(bob, uint64(30 * ONE));
        assertFalse(vault.canDecryptReceipt(receiptId, auditor), "auditor starts without access");
        vm.expectRevert();
        this.tryDecryptReceiptAs(receiptId, auditor);
    }

    function test_AuditorDecryptsOnlyGrantedReceiptAfterGrant() public {
        _wrap(100 * ONE);
        bytes32 bobReceipt = _pay(bob, uint64(30 * ONE));
        bytes32 carolReceipt = _pay(carol, uint64(25 * ONE));

        vm.prank(employer);
        vault.grantAuditor(auditor, bobReceipt);

        assertTrue(vault.canDecryptReceipt(bobReceipt, auditor), "auditor granted bob receipt");
        assertEq(_decryptReceiptAs(bobReceipt, auditor), 30 * ONE, "auditor reads granted receipt: 30 USDT");

        // Least privilege: the grant does not extend to carol's receipt.
        assertFalse(vault.canDecryptReceipt(carolReceipt, auditor), "auditor has no access to carol receipt");
        vm.expectRevert();
        this.tryDecryptReceiptAs(carolReceipt, auditor);
    }

    function test_OnlyReceiptEmployerCanGrantAuditor() public {
        _wrap(100 * ONE);
        bytes32 receiptId = _pay(bob, uint64(30 * ONE));
        vm.prank(bob);
        vm.expectRevert(abi.encodeWithSelector(PayrollVault.NotReceiptEmployer.selector, receiptId, bob));
        vault.grantAuditor(auditor, receiptId);
    }

    function test_GrantAuditorUnknownReceiptReverts() public {
        vm.prank(employer);
        vm.expectRevert(abi.encodeWithSelector(PayrollVault.ReceiptNotFound.selector, bytes32(uint256(42))));
        vault.grantAuditor(auditor, bytes32(uint256(42)));
    }

    function test_BalanceHandleIsOpaqueAndDecryptIsOwnerOnly() public {
        _wrap(100 * ONE);
        bytes32 handle = vault.balanceHandle(employer);
        assertTrue(handle != bytes32(0), "handle exists");
        assertTrue(handle != bytes32(uint256(100 * ONE)), "handle must not encode the plaintext");
        assertTrue(vault.canDecryptBalance(employer), "owner can decrypt own balance");
        // A stranger has no balance handle at all and no API to read
        // someone else's balance.
        assertEq(_balanceOf(stranger), 0, "stranger balance is 0");
        assertFalse(vault.canDecryptBalance(stranger), "stranger cannot decrypt a balance");
    }

    // ------------------------------------------------------------------
    // Unwrap (two-step public decryption)
    // ------------------------------------------------------------------

    function test_UnwrapReturnsPlaintextUSDT() public {
        _wrap(100 * ONE);
        _pay(bob, uint64(30 * ONE));
        _unwrap(bob, 30 * ONE);
        assertEq(usdt.balanceOf(bob), 30 * ONE, "bob unwraps 30 USDT");
        assertEq(_balanceOf(bob), 0, "bob confidential balance drained");
    }

    function test_UnwrapMoreThanBalanceUnwrapsZero() public {
        _wrap(10 * ONE);
        _unwrap(employer, 50 * ONE);
        assertEq(usdt.balanceOf(employer), 990 * ONE, "no plaintext released");
        assertEq(_balanceOf(employer), 10 * ONE, "confidential balance intact");
    }

    function test_FinalizeUnwrapRejectsForgedProof() public {
        _wrap(100 * ONE);
        vm.prank(employer);
        bytes32 handle = vault.requestUnwrap(10 * ONE);
        // A forged cleartext/proof pair must fail KMS signature checks.
        vm.expectRevert();
        vault.finalizeUnwrap(handle, abi.encode(uint64(10 * ONE)), hex"00");
    }

    // ------------------------------------------------------------------
    // Receipt indexing
    // ------------------------------------------------------------------

    function test_ReceiptIndexes() public {
        _wrap(100 * ONE);
        bytes32 r1 = _pay(bob, uint64(30 * ONE));
        bytes32 r2 = _pay(bob, uint64(10 * ONE));
        _pay(carol, uint64(25 * ONE));

        bytes32[] memory bobs = vault.receiptsOfEmployee(bob);
        assertEq(bobs.length, 2, "bob has two receipts");
        assertEq(bobs[0], r1, "bob receipt order 1");
        assertEq(bobs[1], r2, "bob receipt order 2");
        assertEq(vault.receiptsOfEmployer(employer).length, 3, "employer issued three receipts");

        (address emp, address empl, bytes32 handle, uint64 ts) = vault.getReceipt(r1);
        assertEq(emp, employer, "receipt employer");
        assertEq(empl, bob, "receipt employee");
        assertTrue(handle != bytes32(0), "receipt handle exists");
        assertTrue(ts > 0, "receipt timestamp set");
    }
}
