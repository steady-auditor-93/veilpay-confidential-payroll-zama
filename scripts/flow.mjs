// VeilPay Confidential Payroll — BSC testnet end-to-end flow.
//
// Runs the full judging flow against the deployed PayrollVault:
//   wrap -> paySalary (encrypted) -> employee userDecrypt (balance+receipt)
//   -> stranger decrypt attempt (must be refused by the KMS/ACL)
//   -> grantAuditor -> auditor decrypts granted receipt
//   -> auditor decrypts a different receipt (must be refused)
//   -> requestUnwrap -> publicDecrypt -> finalizeUnwrap
//
// Usage:
//   VAULT=0x... USDT=0x... EMPLOYER_KEY=0x... node scripts/flow.mjs
// Employee/auditor/stranger keys are generated fresh (testnet only) and
// saved to .scratch/flow-keys.json so the run is reproducible.
// Output: JSON evidence summary on stdout + .scratch/flow-evidence.json.

import { createPublicClient, createWalletClient, http, parseAbi, formatUnits } from "viem";
import { privateKeyToAccount, generatePrivateKey } from "viem/accounts";
import { bscTestnet } from "viem/chains";
import { ZamaSDK } from "@zama-fhe/sdk";
import { createConfig } from "@zama-fhe/sdk/viem";
import { node } from "@zama-fhe/sdk/node";
import { bscTestnet as bscTestnetFhe } from "@zama-fhe/sdk/chains";
import { readFileSync, writeFileSync, existsSync, mkdirSync } from "node:fs";

const RPC = process.env.RPC || "https://bsc-testnet-dataseed.bnbchain.org";
const VAULT = process.env.VAULT;
const USDT = process.env.USDT;
const EMPLOYER_KEY = process.env.EMPLOYER_KEY;
if (!VAULT || !USDT || !EMPLOYER_KEY) {
  console.error("VAULT, USDT and EMPLOYER_KEY env vars are required");
  process.exit(1);
}

const ONE = 1_000_000n; // 1 USDT, 6 decimals

const vaultAbi = parseAbi([
  "function wrap(uint256 amount)",
  "function paySalary(address employee, bytes32 encAmount, bytes proof) returns (bytes32)",
  "function grantAuditor(address auditor, bytes32 receiptId)",
  "function requestUnwrap(uint256 amount) returns (bytes32)",
  "function finalizeUnwrap(bytes32 handle, bytes abiEncodedCleartexts, bytes decryptionProof)",
  "function balanceOf(address account) view returns (bytes32)",
  "function balanceHandle(address account) view returns (bytes32)",
  "function receiptAmount(bytes32 receiptId) view returns (bytes32)",
  "function canDecryptReceipt(bytes32 receiptId, address account) view returns (bool)",
  "function receiptsOfEmployee(address employee) view returns (bytes32[])",
  "event SalaryPaid(bytes32 indexed receiptId, address indexed employer, address indexed employee, bytes32 amountHandle)",
  "event UnwrapRequested(address indexed account, bytes32 handle)",
]);
const usdtAbi = parseAbi([
  "function approve(address spender, uint256 amount) returns (bool)",
  "function balanceOf(address account) view returns (uint256)",
]);

mkdirSync(".scratch", { recursive: true });
let keys;
if (existsSync(".scratch/flow-keys.json")) {
  keys = JSON.parse(readFileSync(".scratch/flow-keys.json", "utf8"));
} else {
  keys = {
    employee: generatePrivateKey(),
    carol: generatePrivateKey(),
    auditor: generatePrivateKey(),
    stranger: generatePrivateKey(),
  };
  writeFileSync(".scratch/flow-keys.json", JSON.stringify(keys, null, 2), { mode: 0o600 });
}

const employer = privateKeyToAccount(EMPLOYER_KEY);
const employee = privateKeyToAccount(keys.employee);
const carol = privateKeyToAccount(keys.carol);
const auditor = privateKeyToAccount(keys.auditor);
const stranger = privateKeyToAccount(keys.stranger);

const publicClient = createPublicClient({ chain: bscTestnet, transport: http(RPC) });
const walletFor = (account) => createWalletClient({ account, chain: bscTestnet, transport: http(RPC) });

function makeSdk(account) {
  const chain = { ...bscTestnetFhe, network: RPC };
  const config = createConfig({
    chains: [chain],
    publicClient,
    walletClient: walletFor(account),
    relayers: { [chain.id]: node() },
  });
  return new ZamaSDK(config);
}

const evidence = {
  network: "BNB Smart Chain testnet (chain 97)",
  vault: VAULT,
  usdt: USDT,
  employer: employer.address,
  employee: employee.address,
  carol: carol.address,
  auditor: auditor.address,
  stranger: stranger.address,
  steps: [],
};
const log = (step, data) => {
  evidence.steps.push({ step, ...data });
  console.log(`[${step}]`, JSON.stringify(data));
};

async function send(account, request) {
  const hash = await walletFor(account).writeContract({ gasPrice: 100_000_000n, ...request });
  const receipt = await publicClient.waitForTransactionReceipt({ hash });
  if (receipt.status !== "success") throw new Error(`tx reverted: ${hash}`);
  return { hash, receipt };
}

// Fund role wallets with a little tBNB for their own transactions
// (grantAuditor is employer-signed; decrypts are off-chain; unwrap is
// employee-signed, so employee needs gas).
async function fundIfNeeded(account, amountWei) {
  const bal = await publicClient.getBalance({ address: account.address });
  if (bal >= amountWei) return null;
  const hash = await walletFor(employer).sendTransaction({ to: account.address, value: amountWei, gasPrice: 100_000_000n });
  await publicClient.waitForTransactionReceipt({ hash });
  return hash;
}

async function main() {
  const employerSdk = makeSdk(employer);
  const employeeSdk = makeSdk(employee);
  const auditorSdk = makeSdk(auditor);
  const strangerSdk = makeSdk(stranger);

  log("fund-roles", {
    employee: await fundIfNeeded(employee, 2_000_000_000_000_000n), // 0.002 tBNB
  });

  // 1. Employer wraps 100 tUSDT.
  await send(employer, { address: USDT, abi: usdtAbi, functionName: "approve", args: [VAULT, 100n * ONE] });
  const wrap = await send(employer, { address: VAULT, abi: vaultAbi, functionName: "wrap", args: [100n * ONE] });
  log("wrap", { tx: wrap.hash, amount: "100 tUSDT (public boundary)" });

  // 2. Employer pays employee 30 (encrypted) and carol 25 (encrypted).
  async function pay(employeeAccount, amount) {
    const { encryptedValues, inputProof } = await employerSdk.encrypt({
      values: [{ type: "euint64", value: amount }],
      contractAddress: VAULT,
      userAddress: employer.address,
    });
    const { hash, receipt } = await send(employer, {
      address: VAULT,
      abi: vaultAbi,
      functionName: "paySalary",
      args: [employeeAccount.address, encryptedValues[0], inputProof],
    });
    const paidLog = receipt.logs.find((l) => l.address.toLowerCase() === VAULT.toLowerCase());
    return { hash, receiptId: paidLog.topics[1] };
  }
  const payBob = await pay(employee, 30n * ONE);
  log("paySalary-employee", { tx: payBob.hash, receiptId: payBob.receiptId, amount: "encrypted (30 tUSDT)" });
  const payCarol = await pay(carol, 25n * ONE);
  log("paySalary-carol", { tx: payCarol.hash, receiptId: payCarol.receiptId, amount: "encrypted (25 tUSDT)" });

  // 3. Employee decrypts own balance + receipt via userDecrypt.
  const empBalanceHandle = await publicClient.readContract({
    address: VAULT, abi: vaultAbi, functionName: "balanceOf", args: [employee.address],
  });
  const empBalance = await employeeSdk.decryption.decryptValues([
    { encryptedValue: empBalanceHandle, contractAddress: VAULT },
  ]);
  const empReceiptHandle = await publicClient.readContract({
    address: VAULT, abi: vaultAbi, functionName: "receiptAmount", args: [payBob.receiptId],
  });
  const empReceipt = await employeeSdk.decryption.decryptValues([
    { encryptedValue: empReceiptHandle, contractAddress: VAULT },
  ]);
  log("employee-decrypt", {
    balance: formatUnits(BigInt(empBalance[empBalanceHandle]), 6),
    receipt: formatUnits(BigInt(empReceipt[empReceiptHandle]), 6),
    rawBalance: JSON.stringify(empBalance, (_, v) => (typeof v === "bigint" ? v.toString() : v)),
  });

  // 4. Stranger attempts to decrypt the employee receipt — must be refused.
  let strangerRefused = false;
  try {
    await strangerSdk.decryption.decryptValues([{ encryptedValue: empReceiptHandle, contractAddress: VAULT }]);
  } catch (e) {
    strangerRefused = true;
    log("stranger-decrypt-refused", { error: String(e).slice(0, 200) });
  }
  if (!strangerRefused) throw new Error("SECURITY FAILURE: stranger decrypted a receipt");

  // 5. Employer grants auditor access to the employee receipt only.
  const grant = await send(employer, {
    address: VAULT, abi: vaultAbi, functionName: "grantAuditor", args: [auditor.address, payBob.receiptId],
  });
  log("grantAuditor", { tx: grant.hash, receiptId: payBob.receiptId });

  // 6. Auditor decrypts the granted receipt; carol's receipt stays refused.
  const audReceipt = await auditorSdk.decryption.decryptValues([
    { encryptedValue: empReceiptHandle, contractAddress: VAULT },
  ]);
  log("auditor-decrypt-granted", {
    receipt: formatUnits(BigInt(audReceipt[empReceiptHandle]), 6),
  });
  const carolReceiptHandle = await publicClient.readContract({
    address: VAULT, abi: vaultAbi, functionName: "receiptAmount", args: [payCarol.receiptId],
  });
  let auditorRefusedOther = false;
  try {
    await auditorSdk.decryption.decryptValues([{ encryptedValue: carolReceiptHandle, contractAddress: VAULT }]);
  } catch (e) {
    auditorRefusedOther = true;
    log("auditor-decrypt-other-refused", { error: String(e).slice(0, 200) });
  }
  if (!auditorRefusedOther) throw new Error("SECURITY FAILURE: auditor decrypted an ungranted receipt");

  // 7. Employee unwraps 30: request -> publicDecrypt -> finalize.
  const req = await send(employee, {
    address: VAULT, abi: vaultAbi, functionName: "requestUnwrap", args: [30n * ONE],
  });
  const reqLog = req.receipt.logs.find((l) => l.address.toLowerCase() === VAULT.toLowerCase());
  const handle = reqLog.data.slice(0, 66);
  const pub = await employeeSdk.decryption.decryptPublicValues([handle]);
  const fin = await send(employee, {
    address: VAULT, abi: vaultAbi, functionName: "finalizeUnwrap",
    args: [handle, pub.abiEncodedClearValues, pub.decryptionProof],
  });
  const empUsdt = await publicClient.readContract({
    address: USDT, abi: usdtAbi, functionName: "balanceOf", args: [employee.address],
  });
  log("unwrap", {
    requestTx: req.hash, finalizeTx: fin.hash,
    employeePlaintextUsdt: formatUnits(empUsdt, 6),
  });

  writeFileSync(".scratch/flow-evidence.json", JSON.stringify(evidence, null, 2));
  console.log("\nFLOW COMPLETE. Evidence written to .scratch/flow-evidence.json");
}

main().catch((e) => {
  console.error("FLOW FAILED:", e);
  writeFileSync(".scratch/flow-evidence.json", JSON.stringify(evidence, null, 2));
  process.exit(1);
});
