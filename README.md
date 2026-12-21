# VeilPay Confidential Payroll on Zama

Confidential on-chain payroll for the BNB Privacy Hackathon (Zama track):
employers pay salaries as FHE-encrypted amounts on BNB Smart Chain
testnet; employees decrypt only their own pay; auditors verify
individual receipts through per-receipt ACL grants; chain observers see
ciphertext handles — never amounts.

**Why confidentiality is essential here:** public on-chain payroll
publishes every salary to competitors and recruiters — which is why
companies don't pay on-chain. Encrypting amounts and balances makes
on-chain payroll viable, while ACL-based selective disclosure keeps it
auditable. This is confidentiality, not anonymity: addresses and timing
stay public, and the design says so honestly.

Built on the official Zama Protocol stack for BNB Chain:
`@fhevm/solidity` 0.14.9 (`ZamaBscConfig`), `@fhevm/forge` 0.14.2 for
tests, and `@zama-fhe/sdk` 3.9.2 (`bscTestnet` preset) against the live
Zama relayer/KMS. Full verification notes: [EVIDENCE.md](EVIDENCE.md).

## Live deployment — BNB Smart Chain testnet (chain 97)

| Contract | Address | Deploy tx |
|---|---|---|
| PayrollVault | `0x089D58bE24761f6Ad2594f2a654068327A19029e` | [0x61564ad2…f9504](https://testnet.bscscan.com/tx/0x61564ad27598863b752d82efb1f7a095afe6ef805d9af1536b311adccf2f9504) |
| TestUSDT (tUSDT, 6 decimals) | `0x5A7EAA96910856Cf9413e6921dceae688aC84CAa` | [0x245d564f…1241d](https://testnet.bscscan.com/tx/0x245d564fb4024f0af3a3bbf91ce7f88e896be3b45419781998ecf5360f01241d) |

- Deployer: `0x9dF45E5C94F47ed1760be0a88920961810591aE1`
- Source verification (Sourcify, **exact_match** creation + runtime,
  re-verified 2026-12-21): PayrollVault job
  `88188c12-bc48-457f-b9bf-aad7eb69ef82`, TestUSDT job
  `b743a9ca-7525-4777-a2cd-084bc4a836cc`
  (https://sourcify.dev/server/v2/verify/&lt;job-id&gt;)
- Employer mint (1,000 tUSDT):
  https://testnet.bscscan.com/tx/0xcde233624d4219db1e7488cc52669ad3bd856bf701a8976a072c0323c4e4291c

### End-to-end flow executed against the live relayer/KMS (2026-12-21)

Machine-readable record: [evidence/flow-evidence.json](evidence/flow-evidence.json);
run log: [evidence/flow-run2.log](evidence/flow-run2.log).

| Step | Result | Tx |
|---|---|---|
| wrap 100 tUSDT | ok | https://testnet.bscscan.com/tx/0x51a04c51be72fcb6d276de745f4a0c386d24b1f40950fcb02a05a037caacbda1 |
| paySalary employee 30 (encrypted) | receipt `0x639a46a524ac29aadd466eaf4e9a9f725afc9bd72a34892bedb36dab0d89b5a7` | https://testnet.bscscan.com/tx/0xb4580f49a26e86ea71fa83267555509b282ac1fb9e8c31a7deee565897a9e0bd |
| paySalary carol 25 (encrypted) | receipt `0x075afbf46ac6a30ce4592c5f6b9d41d77b73097eb1607948546f764082403fff` | https://testnet.bscscan.com/tx/0x448e981765a8cd3aa80ea0bed39e50982c35af1a3d5798fc0053f127368a8134 |
| employee `userDecrypt` | balance **30**, receipt **30** | off-chain (relayer) |
| stranger decrypt | **refused** (KMS `NotEntitledError`) | off-chain |
| grantAuditor | ok | https://testnet.bscscan.com/tx/0xc5d1fe15b84684687cf1528b5a1c99a91957167beb6a26af8a6e0f8d5d40f56e |
| auditor decrypt granted receipt | **30** | off-chain |
| auditor decrypt other receipt | **refused** (`NotEntitledError`) | off-chain |
| requestUnwrap | ok | https://testnet.bscscan.com/tx/0x206db46b173e56218c14f98d2866bf16b9a43dd3407feff59b35724e664dedc8 |
| finalizeUnwrap | employee plaintext balance **30 tUSDT** | https://testnet.bscscan.com/tx/0x286624942bee40e7c9e6e02085333b699221cfd3ead7ead921b7ee6ee5e62802 |

## Confidentiality design

| Data | State | Who can decrypt |
|---|---|---|
| Salary amounts | Encrypted (`euint64`) | The employee, the issuing employer, an auditor granted that receipt |
| Balances | Encrypted (`euint64`) | The account owner only |
| Receipt amounts | Encrypted (own handle per receipt) | Employer + employee; auditor only after `grantAuditor` |
| Addresses, timing, handles | Public | — (handles reveal nothing without ACL rights) |

Mechanics worth noting:

- **No-revert transfers.** Paying more than the confidential balance
  moves an encrypted 0 instead of reverting (Zama's `select` pattern),
  so observers cannot distinguish success from insufficient funds.
- **Least-privilege auditing.** Each receipt amount is its own handle.
  `grantAuditor` gives an auditor decryption rights over exactly one
  receipt — no balances, no other receipts. Grants are per-receipt and
  cannot be revoked on-chain; the UI warns about this before signing.
- **Public boundaries.** Wrap/unwrap amounts are visible (same as
  shielding into cUSDT); confidentiality applies between them. Unwrap is
  a two-step public decryption (`requestUnwrap` → KMS `checkSignatures`
  → `finalizeUnwrap`), mirroring cUSDT unshielding.

## Architecture

```
Employer (natural language)
   │  "pay Bob 30 USDT salary"
   ▼
Copilot intent layer ──► payroll plan + pre-signature privacy explanation
   │
   ▼
Zama relayer SDK encrypts the amount client-side (input proof)
   │
   ▼
PayrollVault (BNB Smart Chain testnet, chain 97)
   wrap(amount)                       test USDT → confidential balance
   paySalary(employee, enc, proof)    encrypted salary + private receipt
   batchPayroll(employees, encs, proof)
   grantAuditor(auditor, receiptId)   ACL selective disclosure
   requestUnwrap(amount)              select-pattern deduction, public decrypt
   finalizeUnwrap(handle, texts, proof)  KMS-verified payout to plaintext USDT
   │
   ├─► Employee: userDecrypt own balance / receipts
   ├─► Auditor:  userDecrypt granted receipt only (refused before grant)
   └─► Observer: BscScan shows handles + metadata, no amounts
```

## Repository layout

```
contracts/PayrollVault.sol   FHE confidential payroll vault (official Zama lib)
contracts/TestUSDT.sol       6-decimal test token (public mint faucet, demo only)
test/PayrollVault.t.sol      20 Foundry tests on the official cleartext stack
script/Deploy.s.sol          Foundry deploy script (chain 97)
scripts/flow.mjs             Live end-to-end flow vs the Zama relayer/KMS
frontend/                    Copilot UI (demo mode; see FRONTEND-WIRING.md)
FRONTEND-WIRING.md           Intent → SDK → contract integration map
EVIDENCE.md                  Deployment, tests, judging-criteria mapping
evidence/                    flow-evidence.json + test/flow logs from the live run
archive/                     Pre-official-library mock, kept for reference (not imported)
DEMO-VIDEO-SCRIPT.md         Demo video shot list + narration
```

## Run it

Prerequisites: Foundry and Node.js. Dependencies install from npm
(`@fhevm/solidity` 0.14.9, `@fhevm/forge` 0.14.2, `@zama-fhe/sdk`,
`viem`, `forge-std`).

```bash
npm install
forge test -vv
```

20/20 tests green on Zama's official cleartext stack
([evidence/forge-test-official.log](evidence/forge-test-official.log)):
wrap/accumulation, encrypted salary payment with balance conservation,
insufficient-balance encrypted-0 behaviour, batch payroll, two-step
unwrap including rejection of a forged KMS proof, receipt indexing —
and the ACL negative cases: strangers cannot decrypt receipts,
employees cannot decrypt each other's receipts, auditors are refused
before a grant and can read exactly the granted receipt after it.

Deploy your own instance to BSC testnet (needs a deployer funded with
≥ ~0.002 tBNB):

```bash
forge script script/Deploy.s.sol \
  --rpc-url https://bsc-testnet-dataseed.bnbchain.org \
  --broadcast --private-key $DEPLOYER_KEY
# source verification (Sourcify, no API key):
forge verify-contract <VAULT> contracts/PayrollVault.sol:PayrollVault \
  --chain 97 --verifier sourcify --constructor-args $(cast abi-encode "constructor(address)" <USDT>)
forge verify-contract <USDT> contracts/TestUSDT.sol:TestUSDT \
  --chain 97 --verifier sourcify
```

Run the live end-to-end flow against the deployed contracts:

```bash
VAULT=0x089D58bE24761f6Ad2594f2a654068327A19029e \
USDT=0x5A7EAA96910856Cf9413e6921dceae688aC84CAa \
EMPLOYER_KEY=$DEPLOYER_KEY node scripts/flow.mjs
```

This executes wrap → two encrypted salary payments → employee
`userDecrypt` → stranger refusal → `grantAuditor` → auditor decrypts
(30, then refused on the other receipt) → two-step unwrap, and writes
`.scratch/flow-evidence.json`. Role keys (employee/auditor/stranger) are
generated fresh for testnet and stored in `.scratch/flow-keys.json`
(mode 0600, git-ignored) — never commit that file. Note: BSC testnet
RPC rejects viem's default EIP-1559 fee estimation, so the script sends
an explicit legacy `gasPrice` of 0.1 gwei.

Frontend: open `frontend/index.html` (serve the folder, e.g.
`npx serve frontend`). It runs in a clearly labelled demo mode that
mirrors the contract's ACL semantics locally so judges can explore
without a wallet; `CONFIG` in the page points at the deployed vault,
and [FRONTEND-WIRING.md](FRONTEND-WIRING.md) maps every UI action to
the exact live SDK call proven in `scripts/flow.mjs`.

## Reuse disclosure

Per the hackathon's pre-existing-work rules: the product/UX layer
(natural-language copilot intent parsing, frontend skeleton,
selective-disclosure concept, demo narrative) is reused from our
VeilPay Copilot entry in this hackathon's AnomaPay track. The FHE core
— `PayrollVault` on the official Zama library, encrypted
payroll/receipts, ACL auditing, two-step unwrap, the 20-test suite and
the live BSC testnet flow — is new for the Zama track. Nothing reused
is presented as new. Details: EVIDENCE.md §2 and FRONTEND-WIRING.md §2.
The earlier local fhEVM mock used before BSC support shipped in the
library is preserved under `archive/` for reference and is not
imported by the production contracts.

## Mainnet readiness

The same `@fhevm/solidity` package ships `ZamaBscConfig` for BSC
mainnet (Zama's BSC mainnet launch is planned for Q1 2027); the
contracts are source-verified, covered by 20 tests including negative
ACL cases and forged-proof rejection, and documented with a
judging-criteria mapping and runbook in EVIDENCE.md.

## Status

- [x] FHE contract on official `@fhevm/solidity` 0.14.9 + `ZamaBscConfig`; 20/20 tests green
- [x] Deployed + Sourcify exact_match verified on BSC testnet (chain 97)
- [x] Full live flow vs Zama relayer/KMS: wrap → pay → decrypt → grant → audit → unwrap
- [x] Copilot frontend (demo mode) with three-role ACL views + wiring map
- [ ] Demo video (script ready: DEMO-VIDEO-SCRIPT.md)
- [ ] X thread

Submission deadline: 2027-01-15 23:59 UTC (BNB Privacy Hackathon,
Zama track).

## License

BSD-3-Clause-Clear (see [LICENSE](LICENSE); SPDX headers in source
files).
