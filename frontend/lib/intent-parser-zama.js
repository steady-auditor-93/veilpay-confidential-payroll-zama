// VeilPay Confidential Payroll — natural-language intent layer (Zama edition).
//
// REUSED LAYER (disclosed per HackQuest pre-existing-work rules): the
// parsing approach, bilingual patterns and plan/explanation structure are
// reused from VeilPay Copilot's `lib/intent-parser.js` (built for the
// AnomaPay track). What is NEW here: the payroll action set (wrap /
// paySalary / batchPayroll / grantAuditor), the FHE confidentiality
// explanations, and the Zama SDK execution snippets.
//
// Turns a plain sentence ("pay Bob 30 USDT salary" / "给 Bob 发 30 USDT 工资")
// into a structured, explainable confidential-payroll plan: the contract
// calls, what stays encrypted, what becomes public, and the Zama SDK calls
// that execute it. Deterministic and fully offline by default;
// `buildLlmPrompt()` produces the prompt an optional LLM refinement step
// would use — the LLM only rephrases, it never sees keys or plaintexts.

const TOKEN_RE = /\b(USDT|USDC|BNB)\b/i;
const AMOUNT_RE = /(\d+(?:\.\d+)?)\s*(USDT|USDC|BNB)?/i;

const ACTION_PATTERNS = [
  { action: "grantAuditor", re: /\b(audit|receipt|auditor|verify)\b|审计|回执|凭证/i },
  { action: "unwrap", re: /\b(withdraw|unwrap|cash ?out)\b|提现|取出|解包/i },
  { action: "wrap", re: /\b(deposit|wrap|shield|fund|top ?up)\b|存入|充值|封装/i },
  { action: "batchPayroll", re: /\b(payroll|team|salaries|everyone)\b|发工资|工资表|批量/i },
  { action: "paySalary", re: /\b(pay|send|transfer|salary)\b|发给|付给|工资|打款/i },
];

function extractRecipient(text) {
  const m = text.match(/\b(?:to|pay|for)\s+([A-Z][a-zA-Z0-9_]{1,30})\b/i)
    || text.match(/(?:给|发给|付给)\s*([A-Za-z][A-Za-z0-9_]{1,30})/)
    || text.match(/(0x[a-fA-F0-9]{40})/);
  return m ? m[1] : null;
}

/** Parse a payroll intent into an explainable plan. */
export function parseIntent(text) {
  const raw = String(text || "").trim();
  const lower = raw.toLowerCase();

  let action = "paySalary";
  for (const p of ACTION_PATTERNS) {
    if (p.re.test(raw)) { action = p.action; break; }
  }

  const amountMatch = raw.match(AMOUNT_RE);
  const amount = amountMatch ? Number(amountMatch[1]) : null;
  const tokenMatch = raw.match(TOKEN_RE);
  const token = tokenMatch ? tokenMatch[1].toUpperCase() : "USDT";
  const recipient = (action === "paySalary" || action === "grantAuditor")
    ? extractRecipient(raw) : null;

  const confidentiality = {
    encrypted: ["salary amount", "employer confidential balance", "employee confidential balance", "receipt amount"],
    public: ["employer & employee addresses", "transaction timing", "contract address", "ciphertext handles"],
    canDecrypt: {
      employee: "own balance + own receipts",
      employer: "own balance + receipts it issued",
      auditor: "only receipts explicitly granted via grantAuditor",
      public: "nothing (handles only)",
    },
  };

  const warnings = [];
  if (action === "wrap") {
    warnings.push("Wrapping is a public boundary: the wrap amount and your address are visible on-chain (same as shielding into cUSDT). Confidentiality starts after the wrap lands.");
  }
  if (action === "unwrap") {
    warnings.push("Unwrapping reveals the withdrawn amount on-chain. Consider unwrapping to a fresh address.");
  }
  if (action === "paySalary" || action === "batchPayroll") {
    warnings.push("The salary amount is FHE-encrypted end-to-end: BscScan shows only a ciphertext handle. Addresses and timing stay public — this is confidentiality, not anonymity. Small teams: timing patterns can still hint at payroll cycles.");
    warnings.push("If the confidential balance is insufficient, the payment moves an encrypted 0 instead of reverting, so observers cannot tell success from failure. Check your balance first.");
  }
  if (action === "grantAuditor") {
    warnings.push("Granting an auditor reveals ONLY the selected receipt amount to that auditor address — not balances, not other receipts. Grants cannot be revoked on-chain; grant per-receipt, never in bulk.");
  }

  const steps = {
    wrap: [
      "Approve the PayrollVault to spend your test USDT",
      `Call wrap(${amount ?? "amount"}) — USDT moves into the vault`,
      "Your confidential balance increases; only you can decrypt it",
    ],
    paySalary: [
      "Encrypt the salary amount in your browser (Zama SDK input proof — the plaintext never leaves your device)",
      `Sign paySalary(${recipient ?? "employee"}, encryptedAmount, proof)`,
      "The vault moves the encrypted amount; a receipt is issued",
      `${recipient ?? "The employee"} can decrypt their new balance and the receipt; observers see only a handle`,
    ],
    batchPayroll: [
      "Review the payroll table (each salary encrypted separately)",
      "Sign one batchPayroll transaction",
      "Each employee receives their encrypted salary + a private receipt",
    ],
    grantAuditor: [
      "Pick the receipt to disclose",
      `Sign grantAuditor(${recipient ?? "auditor"}, receiptId)`,
      "The auditor can now decrypt that one receipt amount — nothing else",
    ],
    unwrap: [
      `Request unwrap(${amount ?? "amount"}) from your confidential balance`,
      "The vault verifies your encrypted balance covers it (no revert either way)",
      "Plaintext USDT lands in your wallet; the amount becomes public",
    ],
  }[action];

  const needsRecipient = action === "paySalary" || action === "grantAuditor";
  const needsAmount = action !== "grantAuditor" && action !== "batchPayroll";
  return {
    raw,
    action,
    amount,
    token,
    recipient,
    confidentiality,
    warnings,
    steps,
    ready: (!needsAmount || (amount !== null && amount > 0)) && (!needsRecipient || recipient !== null),
    missing: [
      ...(needsAmount && amount === null ? ["amount"] : []),
      ...(needsRecipient && recipient === null ? ["recipient name or address"] : []),
    ],
  };
}

/** Prompt for the optional LLM refinement step (rephrasing only). */
export function buildLlmPrompt(plan) {
  return [
    "You are a confidential-payroll copilot. Rewrite the plan below in friendly,",
    "non-technical language. Explain in one sentence what stays encrypted and",
    "what becomes public, and who can decrypt what. Do not invent amounts,",
    "addresses, or fees.",
    "",
    JSON.stringify(plan, null, 2),
  ].join("\n");
}

/** The Zama SDK + contract calls that execute this plan on BSC testnet. */
export function sdkSnippet(plan) {
  const amt = plan.amount ?? 0;
  const baseUnits = `${Math.round(amt * 1e6)}n`; // USDT 6 decimals
  if (plan.action === "wrap") {
    return `// 1) Approve + wrap test USDT into a confidential balance
await usdt.approve(PAYROLL_VAULT, ${baseUnits});
await payrollVault.wrap(${baseUnits});
// Your balance is now an euint64 handle — only you can decrypt it.`;
  }
  if (plan.action === "grantAuditor") {
    return `// Grant an auditor ACL access to ONE receipt (selective disclosure)
await payrollVault.grantAuditor(auditorAddress, receiptId);
// The auditor then decrypts via the relayer:
//   const { clearValues } = await fhevm.userDecrypt(
//     [{ handle: receiptAmountHandle, contractAddress: PAYROLL_VAULT }],
//     auditorSigner);
// Every other receipt and all balances stay encrypted for them.`;
  }
  if (plan.action === "unwrap") {
    return `// Unwrap back to plaintext USDT (public boundary, two steps)
const handle = await payrollVault.requestUnwrap(${baseUnits});
const { abiEncodedClearValues, decryptionProof } =
  await sdk.decryption.decryptPublicValues([handle]);
await payrollVault.finalizeUnwrap(handle, abiEncodedClearValues, decryptionProof);`;
  }
  if (plan.action === "batchPayroll") {
    return `// Batch payroll: encrypt each salary separately, one transaction
const input = fhevm.createEncryptedInput(PAYROLL_VAULT, employerAddress);
for (const row of payrollRows) input.add64(row.amountBaseUnits);
const { handles, inputProof } = await input.encrypt();
await payrollVault.batchPayroll(employeeAddresses, handles, inputProof);`;
  }
  return `// 1) Encrypt the salary amount in the browser (plaintext never leaves)
const input = fhevm.createEncryptedInput(PAYROLL_VAULT, employerAddress);
input.add64(${baseUnits}); // ${amt} USDT in 6-decimal base units
const { handles, inputProof } = await input.encrypt();

// 2) Pay: the vault moves the encrypted amount, issues a private receipt
const tx = await payrollVault.paySalary(employeeAddress, handles[0], inputProof);

// 3) Employee decrypts their own balance via the relayer (EIP-712 signed):
//   const balanceHandle = await payrollVault.balanceHandle(employeeAddress);
//   const { clearValues } = await fhevm.userDecrypt(
//     [{ handle: balanceHandle, contractAddress: PAYROLL_VAULT }], employeeSigner);`;
}
