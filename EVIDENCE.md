# EVIDENCE — VeilPay Confidential Payroll (Zama track, BNB Privacy Hackathon)

Prepared 2026-12-21 (Asia/Shanghai). Checkpoint target: FHE full flow on
BSC testnet by 2027-01-05. Submission deadline 2027-01-15 23:59 UTC.

## 1. Zama fhEVM on BSC testnet — officially available (verified 2026-12-21)

**Verdict: BSC testnet is officially supported. No fallback needed.**

Evidence:

- Zama launched the protocol on BSC testnet on 2026-12-15 (Zama blog
  "Zama is now multichain: bringing confidentiality to the BNB Chain
  ecosystem", zama.org; BSC mainnet planned Q1 2027).
- `@fhevm/solidity` **0.14.9** (npm dist-tag `next`; `latest` 0.13.4
  predates BSC support) ships `ZamaBscConfig` in
  `config/ZamaConfig.sol`. BSC testnet (chain 97) addresses, read from
  the published package source:
  - ACL: `0x9Adac873Ae2f737AF011f0778305Cff0B220ac36`
  - Coprocessor: `0x24f6bBCd97E2FE90E43cb9C32B89A9828d8Ece08`
  - KMSVerifier: `0x1F7CAD0c05fDED5F988683AdfDB4F242b310cdcB`
- All three contracts verified deployed on chain 97 via `eth_getCode`
  (170-byte proxies) against `https://bsc-testnet-dataseed.bnbchain.org`.
- `@zama-fhe/sdk` 3.9.2 ships a `bscTestnet` chain preset (chain 97,
  relayer `https://relayer.testnet.zama.org`, shared testnet relayer,
  no API key). The preset's ACL/KMS addresses match `ZamaConfig`
  exactly. A live encrypt probe from this machine succeeded
  (euint64 input + 462-byte proof, ~51 s round-trip).
- The Zama track requires "a functioning application built on the Zama
  Protocol and deployed on BNB Smart Chain testnet" — this is exactly
  the supported configuration. The Sepolia fallback and the Hinkal
  alternative are **not needed**.

## 2. Mock → official library swap (done 2026-12-21)

`PayrollVault.sol` now imports `@fhevm/solidity/lib/FHE.sol` and
inherits `ZamaBscConfig`. Application logic is unchanged except where
the official API has no synchronous on-chain decryption:

| Mock API | Official replacement |
|---|---|
| `FHE.setCoprocessor(addr)` constructor arg | `ZamaBscConfig` constructor (chain-routed; also answers on local 31337) |
| `FHE.decrypt(handle, account)` in `unwrap` | Two-step public decryption: `requestUnwrap` (select-pattern deduction + `makePubliclyDecryptable`) → `finalizeUnwrap` (`FHE.checkSignatures` KMS verification, then payout) |
| `decryptReceipt` / `decryptMyBalance` views | Typed handle getters (`receiptAmount`, `balanceOf`) + `canDecryptReceipt` / `canDecryptBalance` ACL pre-checks; decryption itself is off-chain `userDecrypt` via the relayer, KMS-enforced |

Everything else — `asEuint64`, `fromExternal`, `le`, `select`, `add`,
`sub`, `allow`, `allowThis`, `isAllowed` — mapped 1:1 with identical
signatures. The old mock backend is preserved under `archive/fhe-mock/`
for reference and is no longer imported.

## 3. Tests — 20/20 green on the official cleartext stack

`forge test -vv` with `@fhevm/forge` 0.14.2 (`TestFhevm`), log at
`evidence/forge-test-official.log`:

- Wrap: credits balance, accumulates, zero reverts, no-allowance reverts
- Pay: encrypted transfer + conservation, insufficient-balance moves
  encrypted 0 without reverting, empty-vault pays 0, batch payroll
  conserves (100 = 30+25+20+25), length mismatch reverts
- ACL negative cases (decryption goes through the same ACL checks the
  production KMS enforces): stranger refused, employee cannot decrypt
  another employee's receipt, auditor refused before grant, auditor
  decrypts exactly the granted receipt and is refused the next one,
  only the receipt's employer can grant, unknown receipt reverts
- Unwrap: two-step public decryption returns plaintext, over-balance
  request unwraps 0, forged KMS proof is rejected on-chain
- Receipt indexing and metadata

## 4. BSC testnet deployment — LIVE (broadcast 2026-12-21)

Deployer `0x9dF45E5C94F47ed1760be0a88920961810591aE1`, chain 97,
gas price 0.1 gwei. Deployment gas 2,908,259 (≈ 0.00029 tBNB);
PayrollVault runtime 7,657 bytes.

- TestUSDT: `0x5A7EAA96910856Cf9413e6921dceae688aC84CAa` — deploy tx
  https://testnet.bscscan.com/tx/0x245d564fb4024f0af3a3bbf91ce7f88e896be3b45419781998ecf5360f01241d
- PayrollVault: `0x089D58bE24761f6Ad2594f2a654068327A19029e` — deploy tx
  https://testnet.bscscan.com/tx/0x61564ad27598863b752d82efb1f7a095afe6ef805d9af1536b311adccf2f9504
- Employer mint (1,000 tUSDT): tx
  https://testnet.bscscan.com/tx/0xcde233624d4219db1e7488cc52669ad3bd856bf701a8976a072c0323c4e4291c
- Source verification (Sourcify): both contracts **exact_match**
  (creation + runtime), re-verified 2026-12-21 via the Sourcify API:
  PayrollVault job `88188c12-bc48-457f-b9bf-aad7eb69ef82`,
  TestUSDT job `b743a9ca-7525-4777-a2cd-084bc4a836cc`
  (https://sourcify.dev/server/v2/verify/<job-id>).

### End-to-end flow results (scripts/flow.mjs, 2026-12-21)

Full evidence: `evidence/flow-evidence.json` (archived copy of the run output); log `evidence/flow-run2.log`.
All steps passed against the live Zama relayer/KMS on chain 97:

| Step | Result | Tx |
|---|---|---|
| wrap 100 tUSDT | ok | https://testnet.bscscan.com/tx/0x51a04c51be72fcb6d276de745f4a0c386d24b1f40950fcb02a05a037caacbda1 |
| paySalary employee 30 (encrypted) | receipt `0x639a46a524ac29aadd466eaf4e9a9f725afc9bd72a34892bedb36dab0d89b5a7` | https://testnet.bscscan.com/tx/0xb4580f49a26e86ea71fa83267555509b282ac1fb9e8c31a7deee565897a9e0bd |
| paySalary carol 25 (encrypted) | receipt `0x075afbf46ac6a30ce4592c5f6b9d41d77b73097eb1607948546f764082403fff` | https://testnet.bscscan.com/tx/0x448e981765a8cd3aa80ea0bed39e50982c35af1a3d5798fc0053f127368a8134 |
| employee userDecrypt | balance **30**, receipt **30** | off-chain (relayer) |
| stranger decrypt | **refused** (KMS NotEntitledError) | off-chain |
| grantAuditor | ok | https://testnet.bscscan.com/tx/0xc5d1fe15b84684687cf1528b5a1c99a91957167beb6a26af8a6e0f8d5d40f56e |
| auditor decrypt granted receipt | **30** | off-chain |
| auditor decrypt other receipt | **refused** (NotEntitledError) | off-chain |
| requestUnwrap | ok | https://testnet.bscscan.com/tx/0x206db46b173e56218c14f98d2866bf16b9a43dd3407feff59b35724e664dedc8 |
| finalizeUnwrap | employee plaintext balance **30 tUSDT** | https://testnet.bscscan.com/tx/0x286624942bee40e7c9e6e02085333b699221cfd3ead7ead921b7ee6ee5e62802 |

Note: BSC testnet RPC rejects viem's default EIP-1559 fee estimation
("Missing or invalid parameters"); flow.mjs now sends explicit legacy
`gasPrice: 100_000_000n` (0.1 gwei), matching the chain minimum.

## 5. Runbook (once the deployer holds ≥0.002 tBNB)

```bash
cd build
forge script script/Deploy.s.sol \
  --rpc-url https://bsc-testnet-dataseed.bnbchain.org \
  --broadcast --private-key $DEPLOYER_KEY
# source verification (Sourcify, no API key):
forge verify-contract <VAULT> contracts/PayrollVault.sol:PayrollVault \
  --chain 97 --verifier sourcify --constructor-args $(cast abi-encode "constructor(address)" <USDT>)
forge verify-contract <USDT> contracts/TestUSDT.sol:TestUSDT \
  --chain 97 --verifier sourcify
# end-to-end flow (writes .scratch/flow-evidence.json):
VAULT=<VAULT> USDT=<USDT> EMPLOYER_KEY=$DEPLOYER_KEY node scripts/flow.mjs
```

The flow records: wrap tx, two paySalary txs + receipt ids, employee
userDecrypt results (balance 30, receipt 30), stranger refusal,
grantAuditor tx, auditor decrypt of the granted receipt (30) and
refusal on the ungranted one, requestUnwrap/finalizeUnwrap txs and the
employee's final plaintext USDT balance (30).

## 6. Judging-criteria mapping (Zama track)

| Criterion | Evidence |
|---|---|
| Use case — confidentiality unlocks payroll | Public payroll exposes every salary; encrypted amounts + balances make on-chain payroll viable while ACL receipts keep it auditable (§2 design, README) |
| Confidentiality design — what stays encrypted, who decrypts | Decryption matrix in README; amounts/balances/receipts encrypted per-handle; employee/employer/granted-auditor only; addresses+timing public (honest boundary) |
| Functionality — works end-to-end on BSC testnet | §3 tests + §5 live flow: wrap → pay → decrypt → grant → audit decrypt → unwrap, all on chain 97 with real tx hashes |
| UX — encrypted state feels simple | Copilot layer: natural-language intent → plan → pre-signature privacy explanation (frontend, FRONTEND-WIRING.md); stranger/auditor refusal moments are demo-able |
| Mainnet readiness — clean, tested, documented | Official library + `ZamaBscConfig` (BSC mainnet config already in the same package for Q1 2027), 20 tests incl. negative cases, verified source, reuse disclosure in README |

## 7. Screenshot-equivalent notes (text form, for the video/demo)

- **Observer view (BscScan testnet):** the paySalary transaction shows
  the vault call, employer and employee addresses, and a 32-byte
  ciphertext handle in the `SalaryPaid` event — no amount anywhere.
- **Employee view:** after `userDecrypt`, the same receipt handle
  resolves to 30.000000 tUSDT and the confidential balance reads 30.
- **Stranger view:** `userDecrypt` on the same handle is refused by the
  KMS (no ACL entry); `canDecryptReceipt` returns false on-chain.
- **Auditor view:** before `grantAuditor`, refusal identical to the
  stranger; after the grant, the granted receipt decrypts to 30 while
  the second employee's receipt remains refused — least-privilege,
  per-receipt disclosure.
- **Unwrap view:** `requestUnwrap` reveals nothing (select pattern);
  the amount becomes public only in `finalizeUnwrap`, mirroring
  cUSDT unshielding, and the KMS proof is verified on-chain.
