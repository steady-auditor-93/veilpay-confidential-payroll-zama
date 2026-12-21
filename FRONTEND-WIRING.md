# Frontend wiring — natural language → confidential payroll → ACL receipt

How the VeilPay copilot flow (reused product layer) connects to the new
Zama FHE core. This is the D5–D7 integration map: every placeholder in
`frontend/index.html` names the real SDK call that replaces it.

## 1. The flow, end to end

```
"给 Bob 发 30 USDT 工资"  /  "Pay Bob 30 USDT salary"
        │
        ▼
intent-parser-zama.js  parseIntent()
  → plan { action: paySalary, amount: 30, token: USDT, recipient: Bob,
           confidentiality: { encrypted[], public[], canDecrypt{} },
           warnings[], steps[] }
        │
        ▼
Plan card (pre-signature privacy explanation)
  "Stays encrypted: salary amount, both balances, receipt amount.
   Becomes public: addresses, timing, ciphertext handles.
   Who can decrypt: Bob (own), you (issued receipts), an auditor only
   for receipts you grant. Insufficient balance moves an encrypted 0 —
   observers cannot tell success from failure."
        │
        ▼
Zama relayer SDK encrypts the amount in the browser
  input = fhevm.createEncryptedInput(PAYROLL_VAULT, employer)
  input.add64(30_000000n)                       // 6-decimal base units
  { handles, inputProof } = await input.encrypt()
        │  plaintext never leaves the device
        ▼
payrollVault.paySalary(bobAddress, handles[0], inputProof)
  → FHE.fromExternal verifies the input proof
  → select-pattern confidential transfer (no revert on low balance)
  → receipt issued; ACL: employer + employee on the receipt handle
        │
        ▼
Three role views update from chain state
  Employer  balanceHandle → userDecrypt (own balance, own receipts)
  Employee  balanceHandle → userDecrypt (own balance, own receipts)
  Auditor   userDecrypt(receipt handle) → refused until grantAuditor, then reads
            exactly one receipt amount
  Observer  BscScan testnet link: handles + metadata, no amounts
```

## 2. Reused vs new (frontend)

| Piece | Source | Change for Zama edition |
|---|---|---|
| `parseIntent` structure, EN/中文 patterns, plan card, LLM-prompt helper | **Reused** from VeilPay `lib/intent-parser.js` | Action set replaced (wrap/paySalary/batchPayroll/grantAuditor/unwrap); warnings rewritten to FHE semantics (select-pattern 0-transfer, grant irreversibility); `confidentiality` block is new |
| Page layout, cards, observer view pattern | **Reused** from VeilPay `index.html` | Two wallet cards → three role cards (Employer/Employee/Auditor); observer view shows BscScan handles instead of nullifiers/notes |
| Demo ledger | **New** (mirrors PayrollVault + ACL semantics locally) | Replaces the AnomaPay shielded-pool demo; enforces the same ACL refusals as the contract so the no-wallet demo is honest |
| `sdkSnippet` | **New** | Zama relayer SDK calls per action (was AnomaPay SDK) |

## 3. SDK integration points (placeholders → live calls)

Config (D5): initialise `@zama-fhe/sdk` with the `bscTestnet` chain preset
(chain 97, shared testnet relayer `https://relayer.testnet.zama.org`);
`sdk.encrypt` for inputs, `sdk.decryption.decryptValues` for
user decryption, `sdk.decryption.decryptPublicValues` for unwrap
finalisation — the exact calls proven in `scripts/flow.mjs`; store the deployed `PAYROLL_VAULT` address in
`CONFIG.payrollVault` after the D4 deployment.

| UI action | Demo behaviour now | Live call (D5–D6) |
|---|---|---|
| Wrap 100 USDT | local balance += 100 | `usdt.approve(vault, amt)` → `vault.wrap(amt)` |
| Execute paySalary | local ACL-checked move + receipt | `createEncryptedInput` → `encrypt()` → `vault.paySalary(emp, handles[0], inputProof)` |
| Batch payroll (plan action) | n/a (plan only) | one `createEncryptedInput`, `add64` per row → `vault.batchPayroll(addrs, handles, proof)` |
| Grant auditor receipt | local ACL add | `vault.grantAuditor(auditor, receiptId)` |
| Employee "Decrypt my balance" | shows local value | `vault.balanceHandle(me)` → `fhevm.userDecrypt([{handle, contractAddress}], signer)` (EIP-712) |
| Auditor "Decrypt granted receipt" | ACL check → value or refusal | `vault.getReceipt(id).amountHandle` → `userDecrypt`; KMS refuses before grant — the refusal is the demo moment |
| Unwrap | local zeroing | `vault.requestUnwrap(amt)` → relayer `decryptPublicValues` → `vault.finalizeUnwrap(handle, cleartexts, proof)` |
| Observer view | local JSON of handles | BscScan testnet tx links + `balanceHandle` reads |

## 4. Role & ACL matrix (what the UI must never blur)

| Data | Employer | Employee | Auditor (granted) | Auditor (not granted) | Public |
|---|---|---|---|---|---|
| Own balance | decrypt | decrypt (own) | ✗ | ✗ | handle only |
| Receipt amount | decrypt (issued) | decrypt (own) | decrypt (that one) | ✗ refused | handle only |
| Other receipts | decrypt (issued) | ✗ | ✗ | ✗ | handle only |
| Addresses / timing | public | public | public | public | public |

UI rules: a decryption refusal is shown as a first-class state (not an
error toast) — it is the product's proof that the ACL works. Amounts are
rendered only after a successful `userDecrypt`; before that, cards show
the handle and a lock, never a cached plaintext from a previous session.

## 5. Read-only demo mode

The page must work with no wallet (judges click links): demo mode runs
the local ACL-mirroring ledger and labels every result "(demo)". Live
mode is enabled by wallet connection on chain 97 and swaps each stub in
§3 for the real call — no other UI changes.
