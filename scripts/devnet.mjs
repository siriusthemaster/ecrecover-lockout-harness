// Devnet mode. READ ONLY: every cell is one eth_call with state overrides against a real hegota-devnet-0 client.
// No transaction, no deploy, no faucet. Throwaway keys only.
//
// A legacy ECDSA key signs an EIP-2612 permit and an EIP-3009 authorization while its account is a plain EOA.
// The signatures are checked off chain (viem, no EVM), then submitted on chain with the owner's account in three states:
//   EOA (control), EIP-7702 delegation 0xef0100||delegate, EIP-7851 migrated 0xef0101||delegate.
// The account code is injected with a state override, not made by a migration transaction. A real migration on the same
// devnet is in https://github.com/siriusthemaster/erc8441-hegota-lifecycle.
//
// Usage: node scripts/devnet.mjs [--rpc URL] [--block N] [--out results/DEVNET.md]
import { readFileSync, writeFileSync, mkdirSync } from "node:fs";
import { execFileSync } from "node:child_process";
import { dirname } from "node:path";
import {
  concat, decodeAbiParameters, encodeAbiParameters, encodeFunctionData, keccak256, numberToHex, pad, toBytes, getAddress,
  recoverTypedDataAddress, hexToBigInt, parseAbi,
} from "viem";
import { privateKeyToAccount } from "viem/accounts";

const arg = (n, d) => { const i = process.argv.indexOf(n); return i > 0 ? process.argv[i + 1] : d; };
const RPC = arg("--rpc", process.env.DEVNET_RPC ?? "https://rpc.hegota-devnet-0.ethpandaops.io");
const OUT = arg("--out", "results/DEVNET.md");
const FORGE = process.env.FORGE ?? (process.env.HOME + "/.foundry/bin/forge");

// The public RPC load balances across backends. A backend that does not have the pinned block yet can answer an
// eth_call with "0x", so a call that must return data is retried and never read as a result.
async function rpcData(params, tries = 8) {
  for (let i = 0; i < tries; i++) {
    try { const out = await rpc("eth_call", params); if (out !== "0x") return out; } catch (e) { if (e.data) throw e; }
    await new Promise((r) => setTimeout(r, 500));
  }
  throw new Error("eth_call kept returning empty data (backend without the pinned block?)");
}

async function rpc(method, params) {
  const res = await fetch(RPC, { method: "POST", headers: { "content-type": "application/json" }, body: JSON.stringify({ jsonrpc: "2.0", id: 1, method, params }) });
  const j = await res.json();
  if (j.error) { const e = new Error(j.error.message); e.data = j.error.data; throw e; }
  return j.result;
}

// The public RPC load balances across clients, so sample the version a few times and list what answered.
const clientSet = new Set();
for (let i = 0; i < 12; i++) clientSet.add(await rpc("web3_clientVersion", []));
const clientVersion = [...clientSet].sort().join(" ; ");
const chainId = Number(BigInt(await rpc("eth_chainId", [])));
const head = Number(BigInt(await rpc("eth_blockNumber", [])));
const blockNo = Number(arg("--block", String(head - 256)));
const TAG = numberToHex(blockNo);
const blk = await rpc("eth_getBlockByNumber", [TAG, false]);

const art = (f, n) => JSON.parse(readFileSync(`out/${f}/${n}.json`, "utf8"));
const A = { permit: art("LockoutTokens.sol", "PermitToken"), auth: art("LockoutTokens.sol", "Auth3009Token"), driver: art("LockoutTokens.sol", "PullDriver") };
const layout = (c) => JSON.parse(execFileSync(FORGE, ["inspect", c, "storageLayout", "--json"], { encoding: "utf8" })).storage;
const balSlot = (c) => { const s = layout(c).find((x) => x.label === "_balances"); if (!s) throw new Error("no _balances slot in " + c); return BigInt(s.slot); };
const SLOT = { permit: balSlot("src/LockoutTokens.sol:PermitToken"), auth: balSlot("src/LockoutTokens.sol:Auth3009Token") };

// public throwaway keys and fixed labels
const owner = privateKeyToAccount("0x" + "a11ce".padStart(64, "0"));
const relayer = privateKeyToAccount("0x59c6995e998f97a5a0044966f0945389dc9e86dae88c7a8412f4603b6b78690d");
const AD = {
  permit: "0x00000000000000000000000000000000000a0001",
  auth: "0x00000000000000000000000000000000000a0002",
  driver: "0x00000000000000000000000000000000000f0001",
};
const DEST = "0x000000000000000000000000000000000000bEEF";
const DELEGATE = "0x000000000000000000000000000000000000dEaD";
const VALUE = 100n * 10n ** 18n, FUND = 1000n * 10n ** 18n, DEADLINE = 4102444800n;
const NONCE_3009 = keccak256(toBytes("ecrecover-lockout-harness/3009"));

const runtime = (a) => rpcData([{ data: a.bytecode.object }, TAG]);
const code = { permit: await runtime(A.permit), auth: await runtime(A.auth), driver: await runtime(A.driver) };
const word = (n) => numberToHex(n, { size: 32 });
const balKey = (who, slot) => keccak256(encodeAbiParameters([{ type: "address" }, { type: "uint256" }], [who, slot]));
const STATES = {
  "plain EOA (control)": undefined,
  "EIP-7702 delegation, code 0xef0100 + delegate": "0xef0100" + DELEGATE.slice(2).toLowerCase(),
  "EIP-7851 migrated, code 0xef0101 + delegate": "0xef0101" + DELEGATE.slice(2).toLowerCase(),
};
const overrides = (acctCode) => {
  const o = {
    [AD.permit]: { code: code.permit, stateDiff: { [balKey(owner.address, SLOT.permit)]: word(FUND) } },
    [AD.auth]: { code: code.auth, stateDiff: { [balKey(owner.address, SLOT.auth)]: word(FUND) } },
    [AD.driver]: { code: code.driver },
  };
  if (acctCode) o[owner.address] = { code: acctCode };
  return o;
};

// ---- sign while the account is a plain EOA, before any state is chosen
const permitDomain = { name: "Permit Token", version: "1", chainId, verifyingContract: AD.permit };
const permitTypes = { Permit: [{ name: "owner", type: "address" }, { name: "spender", type: "address" }, { name: "value", type: "uint256" }, { name: "nonce", type: "uint256" }, { name: "deadline", type: "uint256" }] };
const permitMsg = { owner: owner.address, spender: AD.driver, value: VALUE, nonce: 0n, deadline: DEADLINE };
const authDomain = { name: "Auth Token", version: "1", chainId, verifyingContract: AD.auth };
const authTypes = { TransferWithAuthorization: [{ name: "from", type: "address" }, { name: "to", type: "address" }, { name: "value", type: "uint256" }, { name: "validAfter", type: "uint256" }, { name: "validBefore", type: "uint256" }, { name: "nonce", type: "bytes32" }] };
const authMsg = { from: owner.address, to: DEST, value: VALUE, validAfter: 0n, validBefore: DEADLINE, nonce: NONCE_3009 };
const permitSig = await owner.signTypedData({ domain: permitDomain, types: permitTypes, primaryType: "Permit", message: permitMsg });
const authSig = await owner.signTypedData({ domain: authDomain, types: authTypes, primaryType: "TransferWithAuthorization", message: authMsg });

// ---- off chain check (no EVM, no chain state)
const offPermit = getAddress(await recoverTypedDataAddress({ domain: permitDomain, types: permitTypes, primaryType: "Permit", message: permitMsg, signature: permitSig })) === owner.address;
const offAuth = getAddress(await recoverTypedDataAddress({ domain: authDomain, types: authTypes, primaryType: "TransferWithAuthorization", message: authMsg, signature: authSig })) === owner.address;

// ---- on chain
const split = (sig) => ({ r: sig.slice(0, 66), s: "0x" + sig.slice(66, 130), v: parseInt(sig.slice(130, 132), 16) });
const abi = parseAbi([
  "function permitAndPull(address token,address owner,uint256 value,uint256 deadline,uint8 v,bytes32 r,bytes32 s,address to) returns (uint256)",
  "function authorize3009(address token,address from,address to,uint256 value,uint256 validAfter,uint256 validBefore,bytes32 nonce,uint8 v,bytes32 r,bytes32 s) returns (uint256)",
  "function balanceOf(address) view returns (uint256)",
]);
const pS = split(permitSig), aS = split(authSig);
const ERRS = {};
for (const s of ["ECDSAInvalidSignature()", "ECDSAInvalidSignatureLength(uint256)", "ECDSAInvalidSignatureS(bytes32)", "ERC2612InvalidSigner(address,address)", "ERC2612ExpiredSignature(uint256)", "AuthBadSigner()", "AuthUsed()", "AuthExpired()", "AuthNotYetValid()"]) ERRS[keccak256(toBytes(s)).slice(0, 10)] = s;
function outcome(err) {
  const d = err.data;
  if (typeof d === "string" && d.length >= 10) return "reverts: " + (ERRS[d.slice(0, 10)] ?? d.slice(0, 10));
  return /revert/i.test(err.message) ? "reverts: empty data" : "error: " + err.message;
}
async function call(data, o) {
  try {
    const out = await rpcData([{ from: relayer.address, to: AD.driver, data, gas: "0x7a1200" }, TAG, o]);
    return { ok: true, text: "settles, destination balance " + (BigInt(out) / 10n ** 18n) + " tokens" };
  } catch (err) { return { ok: false, text: outcome(err) }; }
}
const permitData = encodeFunctionData({ abi, functionName: "permitAndPull", args: [AD.permit, owner.address, VALUE, DEADLINE, pS.v, pS.r, pS.s, DEST] });
const authData = encodeFunctionData({ abi, functionName: "authorize3009", args: [AD.auth, owner.address, DEST, VALUE, 0n, DEADLINE, NONCE_3009, aS.v, aS.r, aS.s] });

const rows = [];
for (const [name, c] of Object.entries(STATES)) {
  const o = overrides(c);
  // sanity: the override really funded the owner and the code really is what the row says
  const bal = hexToBigInt(await rpcData([{ to: AD.permit, data: encodeFunctionData({ abi, functionName: "balanceOf", args: [owner.address] }) }, TAG, o]));
  if (bal !== FUND) throw new Error("balance override did not apply (" + bal + ")");
  rows.push({ state: name, code: c ?? "0x", permit: await call(permitData, o), auth: await call(authData, o) });
}

const md = [
  "# EIP-2612 permit and EIP-3009 authorization signed before an EIP-7851 migration, devnet mode",
  "",
  "Read only: every cell is one `eth_call` with state overrides against a real client. No transaction, no deploy, no faucet.",
  "",
  "| | |", "| --- | --- |",
  `| RPC | ${RPC} |`, `| Chain id | ${chainId} |`, `| Clients answering web3_clientVersion (12 samples, each cell may be served by any of them) | ${[...clientSet].sort().map((c) => "`" + c + "`").join(", ")} |`,
  `| Block (pinned) | ${blockNo} (${blk.hash}, timestamp ${parseInt(blk.timestamp, 16)}) |`,
  `| Owner (throwaway key) | ${owner.address} |`,
  "",
  "## Off chain: no EVM and no chain state, so a migration cannot change it",
  "",
  `- EIP-2612 permit signature recovers to the owner: ${offPermit}`,
  `- EIP-3009 authorization signature recovers to the owner: ${offAuth}`,
  "",
  "## On chain, same two signatures, owner account in three states",
  "",
  "| Owner account code | EIP-2612 permit, then transferFrom | EIP-3009 transferWithAuthorization |",
  "| --- | --- | --- |",
  ...rows.map((r) => `| ${r.state} | ${r.permit.text} | ${r.auth.text} |`),
  "",
  "The 0xef0100 and 0xef0101 account code is injected with a state override, not created by a migration transaction.",
  "Both tokens recover the signer with the ecrecover precompile and never try ERC-1271.",
  "",
].join("\n");
mkdirSync(dirname(OUT), { recursive: true });
writeFileSync(OUT, md);
writeFileSync(OUT.replace(/\.md$/, ".json"), JSON.stringify({ rpc: RPC, chainId, clientVersion, block: blockNo, blockHash: blk.hash, offchain: { permit: offPermit, auth: offAuth }, rows }, null, 2) + "\n");
console.log(md);
if (!offPermit || !offAuth) process.exit(1);
