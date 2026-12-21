# Demo video script & recording checklist — VeilPay Confidential Payroll on Zama

Source: EVIDENCE.md §7 (five-view demo narrative) + §4 live flow results.
Target length: **2:45–3:00**. Language: English narration, English
on-screen captions (add Chinese subtitles only if time permits).
Everything shown is already on BSC testnet — **no new transactions or
spend are required** to record this video.

Contracts on screen:
- PayrollVault `0x089D58bE24761f6Ad2594f2a654068327A19029e`
- TestUSDT `0x5A7EAA96910856Cf9413e6921dceae688aC84CAa`

## Shot list (分镜)

| # | Time | View / scene | Screen content | Narration (EN) | On-screen text |
|---|---|---|---|---|---|
| 1 | 0:00–0:15 | Hook — the problem | Title card over blurred BscScan tx page; then a public payroll tx with visible amount (generic ERC-20 transfer) | "On-chain payroll today publishes every salary to the world — to competitors, to recruiters. That's why companies don't pay on-chain. VeilPay fixes that with FHE." | "Public payroll = public salaries" |
| 2 | 0:15–0:35 | Copilot intent | Frontend (`frontend/index.html`): type "pay Bob 30 USDT salary"; plan card appears with "Stays encrypted / Becomes public / Who can decrypt" | "An employer just says: pay Bob 30 USDT salary. Before any signature, VeilPay explains exactly what stays encrypted, what becomes public, and who can decrypt it." | "Plain English in. Privacy explained before signing." |
| 3 | 0:35–0:55 | Wrap + pay (employer view) | Terminal: `node scripts/flow.mjs` output lines `[wrap]` and `[paySalary-employee]` (or pre-recorded run); highlight tx hashes | "The employer wraps test USDT into a confidential balance, then pays salaries as FHE-encrypted amounts on BNB Smart Chain testnet, using Zama's official fhEVM library." | "wrap 100 tUSDT → paySalary (encrypted)" |
| 4 | 0:55–1:20 | **Observer view** (EVIDENCE §7) | BscScan testnet paySalary tx: https://testnet.bscscan.com/tx/0xb4580f49a26e86ea71fa83267555509b282ac1fb9e8c31a7deee565897a9e0bd — zoom on `SalaryPaid` event: employer, employee, 32-byte ciphertext handle; scroll to show no amount anywhere | "This is what the whole world sees: the vault call, two addresses, and a 32-byte ciphertext handle. The salary amount is nowhere on this page." | "Observer sees: handle. Never the amount." |
| 5 | 1:20–1:45 | **Employee view** (§7) | Terminal/evidence: `[employee-decrypt] {"balance":"30","receipt":"30"}` from `evidence/flow-run2.log`; optionally frontend Employee card showing 30.000000 tUSDT | "The employee decrypts their own balance and receipt through the Zama relayer — 30 USDT. Same handle, now readable — but only by its owner. The KMS enforces the ACL." | "Employee decrypts: 30 tUSDT" |
| 6 | 1:45–2:05 | **Stranger view** (§7) | Terminal: `[stranger-decrypt-refused] NotEntitledError…`; optionally BscScan read-contract `canDecryptReceipt` = false | "A stranger tries the same handle and is refused by the KMS. On-chain, canDecryptReceipt returns false. The refusal is the proof the ACL works." | "Stranger: refused by KMS" |
| 7 | 2:05–2:30 | **Auditor view** (§7) | grantAuditor tx https://testnet.bscscan.com/tx/0xc5d1fe15b84684687cf1528b5a1c99a91957167beb6a26af8a6e0f8d5d40f56e; then terminal: `[auditor-decrypt-granted] 30` and `[auditor-decrypt-other-refused] NotEntitledError` | "For audits, the employer grants an auditor exactly one receipt. The auditor decrypts that receipt — 30 — and is still refused the second employee's receipt. Least-privilege, per-receipt disclosure." | "Auditor: one receipt only" |
| 8 | 2:30–2:45 | **Unwrap view** (§7) | requestUnwrap tx https://testnet.bscscan.com/tx/0x206db46b173e56218c14f98d2866bf16b9a43dd3407feff59b35724e664dedc8 → finalizeUnwrap tx https://testnet.bscscan.com/tx/0x286624942bee40e7c9e6e02085333b699221cfd3ead7ead921b7ee6ee5e62802; employee plaintext balance 30 tUSDT | "Unwrap is a two-step public decryption, mirroring cUSDT unshielding: the amount becomes public only at finalize, after the KMS proof is verified on-chain. The employee now holds 30 plaintext tUSDT." | "Unwrap: KMS proof verified on-chain" |
| 9 | 2:45–3:00 | Close — evidence & readiness | README deployment table + `evidence/forge-test-official.log` "20 passed" line; end card with contract addresses + repo link placeholder | "VeilPay Confidential Payroll: 20 of 20 tests green, source-verified on BSC testnet, running on Zama's official stack — ready for BSC mainnet. Confidential payroll that stays auditable." | "VeilPay · Zama FHE · BSC testnet · 20/20 tests" |

Total narration ≈ 330 words ≈ 2:30 at a measured pace; leave 2–3 s of
silence on each zoom so the evidence is readable.

## Recording materials checklist (录制素材清单)

Pre-open these tabs/pages before recording (in shot order):

- [ ] Title card (make in any editor): "VeilPay Confidential Payroll on Zama — BNB Privacy Hackathon"
- [ ] Frontend served locally: `npx serve frontend` (or any static server) → open `frontend/index.html`; verify the copilot plan card renders for "pay Bob 30 USDT salary"
- [ ] Terminal 1: `cat evidence/flow-run2.log` (12 lines; enlarge font; this is the employee/stranger/auditor proof)
- [ ] Terminal 2 (optional, only if re-running live): `VAULT=… USDT=… EMPLOYER_KEY=… node scripts/flow.mjs` — see "Live re-run" below
- [ ] BscScan testnet tabs:
  - [ ] PayrollVault contract: https://testnet.bscscan.com/address/0x089D58bE24761f6Ad2594f2a654068327A19029e
  - [ ] paySalary tx: https://testnet.bscscan.com/tx/0xb4580f49a26e86ea71fa83267555509b282ac1fb9e8c31a7deee565897a9e0bd
  - [ ] grantAuditor tx: https://testnet.bscscan.com/tx/0xc5d1fe15b84684687cf1528b5a1c99a91957167beb6a26af8a6e0f8d5d40f56e
  - [ ] requestUnwrap tx: https://testnet.bscscan.com/tx/0x206db46b173e56218c14f98d2866bf16b9a43dd3407feff59b35724e664dedc8
  - [ ] finalizeUnwrap tx: https://testnet.bscscan.com/tx/0x286624942bee40e7c9e6e02085333b699221cfd3ead7ead921b7ee6ee5e62802
- [ ] `evidence/forge-test-official.log` open at the "20 passed" summary
- [ ] README.md deployment table (GitHub page after upload, or local render)
- [ ] End card: contract addresses + GitHub repo URL (fill in after upload)

Recording settings:

- [ ] 1920×1080, browser zoom 110–125% so hashes/handles are legible
- [ ] Hide bookmarks bar, notifications, and any wallet popups
- [ ] Terminal: dark theme, font ≥ 16pt, window maximised
- [ ] Record narration separately (or TTS) and sync in edit; keep each shot 2–3 s longer than the narration for zoom room
- [ ] Export MP4 (H.264), then upload (YouTube unlisted or HackQuest-accepted host) and paste the link into the HackQuest form

## Safety — never show on screen

- [ ] `.scratch/flow-keys.json` (testnet role keys) — do not open it
- [ ] Any `EMPLOYER_KEY` / `DEPLOYER_KEY` value, shell history, or `.env` file
- [ ] Wallet seed phrases, email inboxes, or unrelated tabs

## Live re-run (optional, not required)

The video can be recorded entirely from the existing on-chain evidence
above. Re-running `scripts/flow.mjs` live is optional colour for shot 3;
if attempted: the employer wallet needs tBNB for gas, each Zama encrypt
round-trip took ~51 s in the recorded run, so record the run in advance
and cut the waits — do not attempt a single-take live run. The archived
`evidence/flow-run2.log` is the fallback and shows identical results.

## Fallbacks

- If BscScan testnet is slow/down: use the tx table in README.md /
  EVIDENCE.md §4 and `evidence/flow-evidence.json` on screen instead.
- If the frontend server misbehaves: shot 2 can use a static screenshot
  of the plan card; narration unchanged.
- If narration recording fails: ship with burned-in captions from the
  "On-screen text" column plus the narration as subtitles.
