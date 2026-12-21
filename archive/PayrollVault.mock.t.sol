// SPDX-License-Identifier: BSD-3-Clause-Clear
pragma solidity ^0.8.24;

import {PayrollVault} from "../contracts/PayrollVault.sol";
import {TestUSDT} from "../contracts/TestUSDT.sol";
import {MockCoprocessor} from "../contracts/fhe/MockCoprocessor.sol";
import {externalEuint64} from "../contracts/fhe/FHE.sol";

/// @notice Minimal cheatcode interface (avoids a forge-std dependency so the
///         suite runs offline with a bare Foundry install).
interface Vm {
    function prank(address msgSender) external;
    function expectRevert(bytes calldata revertData) external;
    function expectRevert(bytes4 revertData) external;
    function addr(uint256 privateKey) external returns (address);
}

/// @title PayrollVault tests — wrap / pay / batch / ACL auditor disclosure,
///        including the decryption-permission negative cases the Zama
///        track judging asks for ("who can decrypt it?").
contract PayrollVaultTest {
    Vm internal constant vm = Vm(0x7109709ECfa91a80626fF3989D68f67F5b1DD12D);

    TestUSDT internal usdt;
    MockCoprocessor internal coprocessor;
    PayrollVault internal vault;

    address internal employer;
    address internal bob;
    address internal carol;
    address internal dave;
    address internal auditor;
    address internal stranger;

    uint256 internal constant ONE = 1_000_000; // 1 USDT (6 decimals)

    function setUp() public {
        employer = vm.addr(1);
        bob = vm.addr(2);
        carol = vm.addr(3);
        dave = vm.addr(4);
        auditor = vm.addr(5);
        stranger = vm.addr(6);

        usdt = new TestUSDT();
        coprocessor = new MockCoprocessor();
        vault = new PayrollVault(usdt, address(coprocessor));

        usdt.mint(employer, 1_000 * ONE);
        vm.prank(employer);
        usdt.approve(address(vault), type(uint256).max);
    }

    // ------------------------------------------------------------------
    // Helpers
    // ------------------------------------------------------------------

    /// @dev Simulates the relayer SDK: encrypt `amount` off-chain, return
    ///      the input handle + proof the vault verifies in fromExternal.
    function _enc(uint64 amount) internal returns (externalEuint64 handle, bytes memory proof) {
        bytes32 input = coprocessor.createInput(amount);
        return (externalEuint64.wrap(input), abi.encodePacked("mock-input-proof"));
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

    function _balanceOf(address account) internal returns (uint64) {
        vm.prank(account);
        return vault.decryptMyBalance();
    }

    // ------------------------------------------------------------------
    // Wrap
    // ------------------------------------------------------------------

    function test_WrapCreditsConfidentialBalance() public {
        _wrap(100 * ONE);
        require(_balanceOf(employer) == 100 * ONE, "employer balance should be 100 USDT");
        require(usdt.balanceOf(address(vault)) == 100 * ONE, "vault should custody wrapped USDT");
        require(usdt.balanceOf(employer) == 900 * ONE, "employer plaintext balance should drop by 100");
    }

    function test_WrapAccumulates() public {
        _wrap(40 * ONE);
        _wrap(60 * ONE);
        require(_balanceOf(employer) == 100 * ONE, "two wraps should accumulate to 100 USDT");
    }

    function test_WrapZeroReverts() public {
        vm.prank(employer);
        vm.expectRevert(PayrollVault.ZeroAmount.selector);
        vault.wrap(0);
    }

    function test_WrapWithoutAllowanceReverts() public {
        address noApproval = vm.addr(7);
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

        require(_balanceOf(employer) == 70 * ONE, "employer should keep 70 USDT");
        require(_balanceOf(bob) == 30 * ONE, "bob should receive 30 USDT");

        vm.prank(bob);
        require(vault.decryptReceipt(receiptId) == 30 * ONE, "bob decrypts own receipt: 30 USDT");

        vm.prank(employer);
        require(vault.decryptReceipt(receiptId) == 30 * ONE, "employer decrypts issued receipt: 30 USDT");
    }

    function test_PaySalaryInsufficientBalanceMovesZeroWithoutRevert() public {
        _wrap(10 * ONE);
        // Paying 30 with only 10 wrapped must NOT revert (a revert would
        // leak the failure to observers); it moves an encrypted 0.
        bytes32 receiptId = _pay(bob, uint64(30 * ONE));
        require(_balanceOf(employer) == 10 * ONE, "employer balance unchanged");
        require(_balanceOf(bob) == 0, "bob receives 0");
        vm.prank(bob);
        require(vault.decryptReceipt(receiptId) == 0, "receipt records encrypted 0");
    }

    function test_PaySalaryFromEmptyVaultMovesZero() public {
        bytes32 receiptId = _pay(bob, uint64(30 * ONE));
        require(_balanceOf(bob) == 0, "bob receives 0 from empty vault");
        vm.prank(bob);
        require(vault.decryptReceipt(receiptId) == 0, "receipt records encrypted 0");
    }

    function test_BatchPayrollPaysEveryoneAndConserves() public {
        _wrap(100 * ONE);
        address[] memory employees = new address[](3);
        employees[0] = bob;
        employees[1] = carol;
        employees[2] = dave;
        externalEuint64[] memory amounts = new externalEuint64[](3);
        bytes memory proof;
        (amounts[0], proof) = _enc(uint64(30 * ONE));
        (amounts[1],) = _enc(uint64(25 * ONE));
        (amounts[2],) = _enc(uint64(20 * ONE));

        vm.prank(employer);
        bytes32[] memory receipts = vault.batchPayroll(employees, amounts, proof);

        require(receipts.length == 3, "three receipts expected");
        require(_balanceOf(bob) == 30 * ONE, "bob 30");
        require(_balanceOf(carol) == 25 * ONE, "carol 25");
        require(_balanceOf(dave) == 20 * ONE, "dave 20");
        require(_balanceOf(employer) == 25 * ONE, "employer keeps 25 (100-75)");

        vm.prank(carol);
        require(vault.decryptReceipt(receipts[1]) == 25 * ONE, "carol decrypts own receipt");
    }

    function test_BatchPayrollLengthMismatchReverts() public {
        _wrap(100 * ONE);
        address[] memory employees = new address[](2);
        employees[0] = bob;
        employees[1] = carol;
        externalEuint64[] memory amounts = new externalEuint64[](1);
        bytes memory proof;
        (amounts[0], proof) = _enc(uint64(30 * ONE));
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
        (, , bytes32 handle,) = vault.getReceipt(receiptId);
        vm.prank(stranger);
        vm.expectRevert(abi.encodeWithSelector(PayrollVault.DecryptionNotAllowed.selector, handle, stranger));
        vault.decryptReceipt(receiptId);
    }

    function test_EmployeeCannotDecryptAnotherEmployeesReceipt() public {
        _wrap(100 * ONE);
        bytes32 bobReceipt = _pay(bob, uint64(30 * ONE));
        _pay(carol, uint64(25 * ONE));
        (, , bytes32 handle,) = vault.getReceipt(bobReceipt);
        vm.prank(carol);
        vm.expectRevert(abi.encodeWithSelector(PayrollVault.DecryptionNotAllowed.selector, handle, carol));
        vault.decryptReceipt(bobReceipt);
    }

    function test_AuditorCannotDecryptBeforeGrant() public {
        _wrap(100 * ONE);
        bytes32 receiptId = _pay(bob, uint64(30 * ONE));
        (, , bytes32 handle,) = vault.getReceipt(receiptId);
        require(!vault.canDecryptReceipt(receiptId, auditor), "auditor starts without access");
        vm.prank(auditor);
        vm.expectRevert(abi.encodeWithSelector(PayrollVault.DecryptionNotAllowed.selector, handle, auditor));
        vault.decryptReceipt(receiptId);
    }

    function test_AuditorDecryptsOnlyGrantedReceiptAfterGrant() public {
        _wrap(100 * ONE);
        bytes32 bobReceipt = _pay(bob, uint64(30 * ONE));
        bytes32 carolReceipt = _pay(carol, uint64(25 * ONE));

        vm.prank(employer);
        vault.grantAuditor(auditor, bobReceipt);

        require(vault.canDecryptReceipt(bobReceipt, auditor), "auditor granted bob receipt");
        vm.prank(auditor);
        require(vault.decryptReceipt(bobReceipt) == 30 * ONE, "auditor reads granted receipt: 30 USDT");

        // Least privilege: the grant does not extend to carol's receipt.
        (, , bytes32 carolHandle,) = vault.getReceipt(carolReceipt);
        require(!vault.canDecryptReceipt(carolReceipt, auditor), "auditor has no access to carol receipt");
        vm.prank(auditor);
        vm.expectRevert(abi.encodeWithSelector(PayrollVault.DecryptionNotAllowed.selector, carolHandle, auditor));
        vault.decryptReceipt(carolReceipt);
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
        require(handle != bytes32(0), "handle exists");
        require(handle != bytes32(uint256(100 * ONE)), "handle must not encode the plaintext");
        // A stranger calling decryptMyBalance reads only their own (empty)
        // balance — there is no API to read someone else's.
        require(_balanceOf(stranger) == 0, "stranger balance is 0");
    }

    // ------------------------------------------------------------------
    // Unwrap
    // ------------------------------------------------------------------

    function test_UnwrapReturnsPlaintextUSDT() public {
        _wrap(100 * ONE);
        _pay(bob, uint64(30 * ONE));
        vm.prank(bob);
        vault.unwrap(30 * ONE);
        require(usdt.balanceOf(bob) == 30 * ONE, "bob unwraps 30 USDT");
        require(_balanceOf(bob) == 0, "bob confidential balance drained");
    }

    function test_UnwrapMoreThanBalanceUnwrapsZero() public {
        _wrap(10 * ONE);
        vm.prank(employer);
        vault.unwrap(50 * ONE);
        require(usdt.balanceOf(employer) == 990 * ONE, "no plaintext released");
        require(_balanceOf(employer) == 10 * ONE, "confidential balance intact");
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
        require(bobs.length == 2 && bobs[0] == r1 && bobs[1] == r2, "bob has two receipts in order");
        require(vault.receiptsOfEmployer(employer).length == 3, "employer issued three receipts");

        (address emp, address empl, bytes32 handle, uint64 ts) = vault.getReceipt(r1);
        require(emp == employer && empl == bob && handle != bytes32(0) && ts > 0, "receipt metadata correct");
    }
}
