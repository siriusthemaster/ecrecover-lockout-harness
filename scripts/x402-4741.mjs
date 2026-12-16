// Fixture generator for x402 issue 4741 (EIP-8151): the exact revert data each signature verification path produces when the
// signer's account is EIP-7851 migrated. READ ONLY: every cell is one eth_call with state overrides against a real
// hegota-devnet-0 client (the client applies EIP-7851 / EIP-8151 itself), plus the simulated matrix that
// test/Permit2Lockout.t.sol wrote (out/fixtures/x402-simulated.json). Nothing is invented: every revertData below is the
// raw bytes the call returned. Throwaway keys only.
//
// Usage: node scripts/x402-4741.mjs [--rpc URL] [--block-hash H | --block N] [--out fixtures/x402-4741-revert-texts.json]
// Default: the block hash pinned below (EIP-1898 block parameter { blockHash, requireCanonical }), so every eth_call reads
// the same state on any backend and two runs give the same file. --block N (or --block head) reads by number instead.
import { readFileSync, writeFileSync, mkdirSync } from "node:fs";
import { dirname } from "node:path";
import {
  concat, encodeAbiParameters, encodeFunctionData, keccak256, numberToHex, toBytes, getAddress, parseAbi,
  recoverTypedDataAddress, decodeAbiParameters, hexToBigInt,
} from "viem";
import { privateKeyToAccount } from "viem/accounts";

const arg = (n, d) => { const i = process.argv.indexOf(n); return i > 0 ? process.argv[i + 1] : d; };
const RPC = arg("--rpc", process.env.DEVNET_RPC ?? "https://rpc.hegota-devnet-0.ethpandaops.io");
const OUT = arg("--out", "fixtures/x402-4741-revert-texts.json");

// The public devnet RPC is an eRPC proxy over several clients. The proxy cache is never read. --client PATTERN (eRPC
// use-upstream directive, for example "*geth*") sends every call of the run to one client.
const CLIENT = arg("--client", null);
async function rpc(method, params) {
  const headers = { "content-type": "application/json", "X-ERPC-Skip-Cache-Read": "true" };
  if (CLIENT) headers["X-ERPC-Use-Upstream"] = CLIENT;
  const res = await fetch(RPC, { method: "POST", headers, body: JSON.stringify({ jsonrpc: "2.0", id: 1, method, params }) });
  const j = await res.json();
  if (j.error) { const e = new Error(j.error.message); e.data = j.error.data; throw e; }
  return j.result;
}
// The public RPC load balances; a backend without the pinned block can answer "0x". A call that must return data is retried.
async function rpcData(params, tries = 16) {
  for (let i = 0; i < tries; i++) {
    try { const out = await rpc("eth_call", params); if (out !== "0x") return out; } catch (e) { if (e.data !== undefined || /revert/i.test(e.message)) throw e; }
    await new Promise((r) => setTimeout(r, 500));
  }
  throw new Error("eth_call kept returning empty data (backend without the pinned block?)");
}

const clientSet = new Set();
for (let i = 0; i < 12; i++) clientSet.add(await rpc("web3_clientVersion", []));
const chainId = Number(BigInt(await rpc("eth_chainId", [])));
// Pinned block of the published fixture (hegota-devnet-0). Change it only together with the fixture.
const PINNED_BLOCK_HASH = "0xcce77c793eca84f4c5eff04d1080f4025a5997b1520829ec5c837239d7cf8da9";
const byNumber = arg("--block", null);
let blk, TAG;
if (byNumber !== null) {
  const head = Number(BigInt(await rpc("eth_blockNumber", [])));
  const n = byNumber === "head" ? head - 256 : Number(byNumber);
  blk = await rpc("eth_getBlockByNumber", [numberToHex(n), false]);
  TAG = { blockHash: blk.hash, requireCanonical: true };
} else {
  const h = arg("--block-hash", PINNED_BLOCK_HASH);
  for (let i = 0; i < 8 && !blk; i++) { blk = await rpc("eth_getBlockByHash", [h, false]); if (!blk) await new Promise((r) => setTimeout(r, 500)); }
  if (!blk) throw new Error("block " + h + " not found on this RPC");
  TAG = { blockHash: h, requireCanonical: true };
}
const blockNo = Number(BigInt(blk.number));

const art = (f, n) => JSON.parse(readFileSync(`out/${f}/${n}.json`, "utf8"));
const A = {
  permit: art("LockoutTokens.sol", "PermitToken"), auth: art("LockoutTokens.sol", "Auth3009Token"), driver: art("LockoutTokens.sol", "PullDriver"),
  usdc: art("Permit2Lockout.sol", "UsdcStyleToken"), usdcDriver: art("Permit2Lockout.sol", "UsdcDriver"),
  p2Driver: art("Permit2Lockout.sol", "Permit2Driver"), d1271: art("Permit2Lockout.sol", "Ecdsa1271Delegate"),
  dNew: art("Permit2Lockout.sol", "NewKey1271Delegate"),
};
const P2 = "0x000000000022D473030F116dDEE9F6B43aC78BA3";
const P2_CODE = readFileSync("src/vendor/permit2/permit2.runtime.hex", "utf8").trim();
if (keccak256(P2_CODE) !== "0xc67d1657868aa5146eaf24fb879fb1fdec3d2d493b3683a61c9c2f4fb2851131") throw new Error("permit2 runtime hash mismatch");

const owner = privateKeyToAccount("0x" + "a11ce".padStart(64, "0"));
// the migrated account's NEW key (stand-in for a post-quantum key). Its own account has no code, so ecrecover answers for it.
const newKey = privateKeyToAccount("0x" + "0e3c0ab".padStart(64, "0"));
const relayer = privateKeyToAccount("0x59c6995e998f97a5a0044966f0945389dc9e86dae88c7a8412f4603b6b78690d");
const AD = {
  permit: "0x00000000000000000000000000000000000a0001", auth: "0x00000000000000000000000000000000000a0002",
  usdc: "0x00000000000000000000000000000000000a0003", p2Token: "0x00000000000000000000000000000000000a0004",
  driver: "0x00000000000000000000000000000000000f0001", usdcDriver: "0x00000000000000000000000000000000000f0002",
  p2Driver: "0x00000000000000000000000000000000000f0003", d1271: "0x00000000000000000000000000000000000d0001",
  dNew: "0x00000000000000000000000000000000000d0002",
};
const DEST = "0x000000000000000000000000000000000000bEEF";
const NO_1271_DELEGATE = "0x000000000000000000000000000000000000dEaD"; // no code
const VALUE = 100n * 10n ** 18n, FUND = 1000n * 10n ** 18n, DEADLINE = 4102444800n;
const NONCE_3009 = keccak256(toBytes("ecrecover-lockout-harness/3009"));

const runtime = (a, args = "0x") => rpcData([{ data: concat([a.bytecode.object, args]) }, TAG]);
const code = {
  permit: await runtime(A.permit), auth: await runtime(A.auth), usdc: await runtime(A.usdc), driver: await runtime(A.driver),
  usdcDriver: await runtime(A.usdcDriver), p2Driver: await runtime(A.p2Driver), d1271: await runtime(A.d1271),
  dNew: await runtime(A.dNew, encodeAbiParameters([{ type: "address" }], [newKey.address])),
};
const word = (n) => numberToHex(n, { size: 32 });
const mapKey = (key, slot) => keccak256(encodeAbiParameters([{ type: "address" }, { type: "uint256" }], [key, slot]));
// OpenZeppelin 5 ERC20: _balances slot 0, _allowances slot 1 (checked with forge inspect when this was written)
const balKey = (who) => mapKey(who, 0n);
const allowKey = (who, spender) => keccak256(encodeAbiParameters([{ type: "address" }, { type: "bytes32" }], [spender, mapKey(who, 1n)]));

const STATES = [
  { id: "control_plain_eoa", label: "plain EOA (control)", acctCode: undefined },
  { id: "eip7702_0xef0100_delegate_without_1271", label: "EIP-7702 delegation 0xef0100 to a delegate with no isValidSignature", acctCode: "0xef0100" + NO_1271_DELEGATE.slice(2).toLowerCase() },
  { id: "eip7702_0xef0100_delegate_ecdsa_1271", label: "EIP-7702 delegation 0xef0100 to a delegate whose isValidSignature checks the old ECDSA key", acctCode: "0xef0100" + AD.d1271.slice(2).toLowerCase() },
  { id: "eip7851_migrated_0xef0101_delegate_without_1271", label: "EIP-7851 migrated, code 0xef0101 to a delegate with no isValidSignature", acctCode: "0xef0101" + NO_1271_DELEGATE.slice(2).toLowerCase() },
  { id: "eip7851_migrated_0xef0101_delegate_ecdsa_1271", label: "EIP-7851 migrated, code 0xef0101 to a delegate whose isValidSignature checks the old ECDSA key", acctCode: "0xef0101" + AD.d1271.slice(2).toLowerCase() },
  { id: "eip7851_migrated_0xef0101_healthy_delegate_new_key_1271", label: "EIP-7851 migrated, code 0xef0101 to the healthy delegate: isValidSignature checks the account's new key (stand-in for a post-quantum verifier); the ERC-1271 capable paths carry the new key's signature", acctCode: "0xef0101" + AD.dNew.slice(2).toLowerCase(), newKey: true },
];
const overrides = (acctCode) => {
  const o = {
    [AD.permit]: { code: code.permit, stateDiff: { [balKey(owner.address)]: word(FUND) } },
    [AD.auth]: { code: code.auth, stateDiff: { [balKey(owner.address)]: word(FUND) } },
    [AD.usdc]: { code: code.usdc, stateDiff: { [balKey(owner.address)]: word(FUND) } },
    [AD.p2Token]: { code: code.permit, stateDiff: { [balKey(owner.address)]: word(FUND), [allowKey(owner.address, P2)]: word(2n ** 256n - 1n) } },
    [AD.driver]: { code: code.driver }, [AD.usdcDriver]: { code: code.usdcDriver }, [AD.p2Driver]: { code: code.p2Driver },
    [AD.d1271]: { code: code.d1271 }, [AD.dNew]: { code: code.dNew },
    [P2]: { code: P2_CODE },
  };
  if (acctCode) o[owner.address] = { code: acctCode };
  return o;
};

// ---- sign while the account is a plain EOA, before any state is chosen
const D = (name, version, verifyingContract) => ({ name, version, chainId, verifyingContract });
const permitDomain = D("Permit Token", "1", AD.permit);
const permitTypes = { Permit: [{ name: "owner", type: "address" }, { name: "spender", type: "address" }, { name: "value", type: "uint256" }, { name: "nonce", type: "uint256" }, { name: "deadline", type: "uint256" }] };
const permitMsg = { owner: owner.address, spender: AD.driver, value: VALUE, nonce: 0n, deadline: DEADLINE };
const authTypes = { TransferWithAuthorization: [{ name: "from", type: "address" }, { name: "to", type: "address" }, { name: "value", type: "uint256" }, { name: "validAfter", type: "uint256" }, { name: "validBefore", type: "uint256" }, { name: "nonce", type: "bytes32" }] };
const authMsg = { from: owner.address, to: DEST, value: VALUE, validAfter: 0n, validBefore: DEADLINE, nonce: NONCE_3009 };
const p2Domain = { name: "Permit2", chainId, verifyingContract: P2 };
const p2SigTypes = { PermitTransferFrom: [{ name: "permitted", type: "TokenPermissions" }, { name: "spender", type: "address" }, { name: "nonce", type: "uint256" }, { name: "deadline", type: "uint256" }], TokenPermissions: [{ name: "token", type: "address" }, { name: "amount", type: "uint256" }] };
const p2SigMsg = { permitted: { token: AD.p2Token, amount: VALUE }, spender: AD.p2Driver, nonce: 0n, deadline: DEADLINE };
const p2AllowTypes = { PermitSingle: [{ name: "details", type: "PermitDetails" }, { name: "spender", type: "address" }, { name: "sigDeadline", type: "uint256" }], PermitDetails: [{ name: "token", type: "address" }, { name: "amount", type: "uint160" }, { name: "expiration", type: "uint48" }, { name: "nonce", type: "uint48" }] };
const p2AllowMsg = { details: { token: AD.p2Token, amount: VALUE, expiration: Number(DEADLINE), nonce: 0 }, spender: AD.p2Driver, sigDeadline: DEADLINE };
const SIG = {
  permit: await owner.signTypedData({ domain: permitDomain, types: permitTypes, primaryType: "Permit", message: permitMsg }),
  auth: await owner.signTypedData({ domain: D("Auth Token", "1", AD.auth), types: authTypes, primaryType: "TransferWithAuthorization", message: authMsg }),
  usdc: await owner.signTypedData({ domain: D("USD Coin", "2", AD.usdc), types: authTypes, primaryType: "TransferWithAuthorization", message: authMsg }),
  p2Sig: await owner.signTypedData({ domain: p2Domain, types: p2SigTypes, primaryType: "PermitTransferFrom", message: p2SigMsg }),
  p2Allow: await owner.signTypedData({ domain: p2Domain, types: p2AllowTypes, primaryType: "PermitSingle", message: p2AllowMsg }),
};
// the new key signs the three ERC-1271 capable messages after the migration (healthy delegate row)
const NSIG = {
  usdc: await newKey.signTypedData({ domain: D("USD Coin", "2", AD.usdc), types: authTypes, primaryType: "TransferWithAuthorization", message: authMsg }),
  p2Sig: await newKey.signTypedData({ domain: p2Domain, types: p2SigTypes, primaryType: "PermitTransferFrom", message: p2SigMsg }),
  p2Allow: await newKey.signTypedData({ domain: p2Domain, types: p2AllowTypes, primaryType: "PermitSingle", message: p2AllowMsg }),
};
// off chain: no EVM, no chain state
const offchain = {};
const recov = async (k, args) => { offchain[k] = getAddress(await recoverTypedDataAddress({ ...args, signature: SIG[k] })) === owner.address; };
await recov("permit", { domain: permitDomain, types: permitTypes, primaryType: "Permit", message: permitMsg });
await recov("auth", { domain: D("Auth Token", "1", AD.auth), types: authTypes, primaryType: "TransferWithAuthorization", message: authMsg });
await recov("usdc", { domain: D("USD Coin", "2", AD.usdc), types: authTypes, primaryType: "TransferWithAuthorization", message: authMsg });
await recov("p2Sig", { domain: p2Domain, types: p2SigTypes, primaryType: "PermitTransferFrom", message: p2SigMsg });
await recov("p2Allow", { domain: p2Domain, types: p2AllowTypes, primaryType: "PermitSingle", message: p2AllowMsg });

const newKeyRecovers = {
  usdc: getAddress(await recoverTypedDataAddress({ domain: D("USD Coin", "2", AD.usdc), types: authTypes, primaryType: "TransferWithAuthorization", message: authMsg, signature: NSIG.usdc })) === newKey.address,
  p2Sig: getAddress(await recoverTypedDataAddress({ domain: p2Domain, types: p2SigTypes, primaryType: "PermitTransferFrom", message: p2SigMsg, signature: NSIG.p2Sig })) === newKey.address,
  p2Allow: getAddress(await recoverTypedDataAddress({ domain: p2Domain, types: p2AllowTypes, primaryType: "PermitSingle", message: p2AllowMsg, signature: NSIG.p2Allow })) === newKey.address,
};
const split = (sig) => ({ r: sig.slice(0, 66), s: "0x" + sig.slice(66, 130), v: parseInt(sig.slice(130, 132), 16) });
const abi = parseAbi([
  "function permitAndPull(address token,address owner,uint256 value,uint256 deadline,uint8 v,bytes32 r,bytes32 s,address to) returns (uint256)",
  "function authorize3009(address token,address from,address to,uint256 value,uint256 validAfter,uint256 validBefore,bytes32 nonce,uint8 v,bytes32 r,bytes32 s) returns (uint256)",
  "function authorize(address token,address from,address to,uint256 value,uint256 validAfter,uint256 validBefore,bytes32 nonce,bytes sig) returns (uint256)",
  "function sigTransfer(address p2,address token,uint256 amount,uint256 nonce,uint256 deadline,address owner,bytes sig,address to) returns (uint256)",
  "function allowancePermitAndPull(address p2,address token,uint160 amount,uint48 expiration,uint48 nonce,uint256 sigDeadline,address owner,bytes sig,address to) returns (uint256)",
  "function balanceOf(address) view returns (uint256)",
]);
const pS = split(SIG.permit), aS = split(SIG.auth);
const FAMILIES = [
  { id: "eip2612_permit", contract: "OpenZeppelin 5.4 ERC20Permit", flow: "permit(), then transferFrom", to: AD.driver,
    data: encodeFunctionData({ abi, functionName: "permitAndPull", args: [AD.permit, owner.address, VALUE, DEADLINE, pS.v, pS.r, pS.s, DEST] }) },
  { id: "eip3009_ecdsa_only", contract: "Auth3009Token (harness): ECDSA.recover only, never ERC-1271", flow: "transferWithAuthorization(v,r,s)", to: AD.driver,
    data: encodeFunctionData({ abi, functionName: "authorize3009", args: [AD.auth, owner.address, DEST, VALUE, 0n, DEADLINE, NONCE_3009, aS.v, aS.r, aS.s] }) },
  { id: "eip3009_usdc_style", contract: "UsdcStyleToken (harness mock of Circle FiatTokenV2 verification): ERC-1271 only when the signer has code", flow: "transferWithAuthorization(bytes signature)", to: AD.usdcDriver,
    data: encodeFunctionData({ abi, functionName: "authorize", args: [AD.usdc, owner.address, DEST, VALUE, 0n, DEADLINE, NONCE_3009, SIG.usdc] }) },
  { id: "permit2_signature_transfer", contract: "Uniswap Permit2 (mainnet runtime code)", flow: "permitTransferFrom(PermitTransferFrom, details, owner, signature)", to: AD.p2Driver,
    data: encodeFunctionData({ abi, functionName: "sigTransfer", args: [P2, AD.p2Token, VALUE, 0n, DEADLINE, owner.address, SIG.p2Sig, DEST] }) },
  { id: "permit2_allowance_transfer", contract: "Uniswap Permit2 (mainnet runtime code)", flow: "permit(owner, PermitSingle, signature), then transferFrom", to: AD.p2Driver,
    data: encodeFunctionData({ abi, functionName: "allowancePermitAndPull", args: [P2, AD.p2Token, VALUE, Number(DEADLINE), 0, DEADLINE, owner.address, SIG.p2Allow, DEST] }) },
];

// healthy delegate row: same calls, the ERC-1271 capable families carry the new key's signature
const NEW_DATA = {
  eip3009_usdc_style: encodeFunctionData({ abi, functionName: "authorize", args: [AD.usdc, owner.address, DEST, VALUE, 0n, DEADLINE, NONCE_3009, NSIG.usdc] }),
  permit2_signature_transfer: encodeFunctionData({ abi, functionName: "sigTransfer", args: [P2, AD.p2Token, VALUE, 0n, DEADLINE, owner.address, NSIG.p2Sig, DEST] }),
  permit2_allowance_transfer: encodeFunctionData({ abi, functionName: "allowancePermitAndPull", args: [P2, AD.p2Token, VALUE, Number(DEADLINE), 0, DEADLINE, owner.address, NSIG.p2Allow, DEST] }),
};
const SIGS = ["ECDSAInvalidSignature()", "ECDSAInvalidSignatureLength(uint256)", "ECDSAInvalidSignatureS(bytes32)", "ERC2612InvalidSigner(address,address)", "InvalidSignature()", "InvalidSigner()", "InvalidContractSignature()", "InvalidSignatureLength()", "AuthBadSigner()"];
const NAMES = Object.fromEntries(SIGS.map((s) => [keccak256(toBytes(s)).slice(0, 10), s]));
function decode(data) {
  if (data === "0x") return "empty revert data";
  const sel = data.slice(0, 10);
  if (sel === "0x08c379a0") return "Error(string): " + decodeAbiParameters([{ type: "string" }], "0x" + data.slice(10))[0];
  return NAMES[sel] ?? "unknown selector " + sel;
}
async function call(f, o) {
  try {
    const out = await rpcData([{ from: relayer.address, to: f.to, data: f.data, gas: "0x7a1200" }, TAG, o]);
    return { settled: true, revertData: "", revertDecoded: "", destinationBalance: (BigInt(out) / 10n ** 18n).toString() };
  } catch (err) {
    const d = typeof err.data === "string" ? err.data : /revert/i.test(err.message) ? "0x" : null;
    if (d === null) return { settled: false, error: err.message };
    return { settled: false, revertData: d, revertDecoded: decode(d) };
  }
}

const results = [];
for (const st of STATES) {
  const o = overrides(st.acctCode);
  const bal = hexToBigInt(await rpcData([{ to: AD.permit, data: encodeFunctionData({ abi, functionName: "balanceOf", args: [owner.address] }) }, TAG, o]));
  if (bal !== FUND) throw new Error("balance override did not apply (" + bal + ")");
  const row = { state: st.id, description: st.label, accountCode: st.acctCode ?? "0x", families: {} };
  for (const f of FAMILIES) row.families[f.id] = await call(st.newKey && NEW_DATA[f.id] ? { ...f, data: NEW_DATA[f.id] } : f, o);
  results.push(row);
}

let simulated = null;
try { simulated = JSON.parse(readFileSync("out/fixtures/x402-simulated.json", "utf8")); } catch { /* run forge test first */ }
// does the simulated matrix (forge, mocked ecrecover) give the same revert bytes as the real client for each state?
const SIM_OF = {
  control_plain_eoa: "control_plain_eoa",
  eip7702_0xef0100_delegate_without_1271: "code_no1271_delegate_ecrecover_normal",
  eip7702_0xef0100_delegate_ecdsa_1271: "code_ecdsa1271_delegate_ecrecover_normal",
  eip7851_migrated_0xef0101_delegate_without_1271: "code_no1271_delegate_ecrecover_empty",
  eip7851_migrated_0xef0101_delegate_ecdsa_1271: "code_ecdsa1271_delegate_ecrecover_empty",
  eip7851_migrated_0xef0101_healthy_delegate_new_key_1271: "code_newkey1271_delegate_ecrecover_empty",
};
let agree = null;
if (simulated) {
  agree = { cells: 0, same: 0, differ: [] };
  for (const r of results) for (const f of FAMILIES) {
    const sim = simulated[SIM_OF[r.state] + "|" + f.id]; const dev = r.families[f.id];
    agree.cells++;
    if (sim && sim.settled === dev.settled && (sim.revertData === "0x" && !sim.settled ? "0x" : sim.revertData.replace(/^0x$/, "")) === (dev.revertData || "")) agree.same++;
    else agree.differ.push(r.state + "|" + f.id);
  }
}
const out = {
  issue: "https://github.com/x402-foundation/x402/issues/4741",
  what: "Exact revert data per signature verification path when the signer account is EIP-7851 migrated (code 0xef0101 + delegate, EIP-8151: ecrecover returns empty output for it). Read only eth_calls with state overrides against a real hegota-devnet-0 client. The raw bytes are in revertData, nothing is edited.",
  note: "Account code is injected with a state override, not made by a migration transaction. Token and Permit2 code is injected the same way. The ECDSA signatures were made while the account was a plain EOA and recover to the owner off chain in every case. The 'eip3009_usdc_style' token is a harness mock that re-implements Circle's FiatTokenV2 verification, it is not USDC itself. Three migrated rows because the outcome depends on what the delegate does with ERC-1271: a delegate that does not implement isValidSignature, one that checks the old ECDSA key inside isValidSignature (the old key's ecrecover is then empty), and the healthy delegate that checks the account's new key (a stand-in for a post-quantum verifier; the ERC-1271 capable paths then carry the new key's signature, the ECDSA only paths can only carry the old one). Every eth_call reads the block by hash (EIP-1898).",
  devnet: { rpc: RPC, chainId, block: blockNo, blockHash: blk.hash, blockParameter: "EIP-1898 { blockHash, requireCanonical: true }", clients: [...clientSet].sort() },
  owner: owner.address,
  offchainSignatureRecoversToOwner: offchain,
  newKey: newKey.address,
  offchainNewKeySignatureRecoversToNewKey: newKeyRecovers,
  families: Object.fromEntries(FAMILIES.map((f) => [f.id, { contract: f.contract, flow: f.flow }])),
  simulatedVsDevnet: agree,
  devnetResults: results,
  simulatedResults: simulated,
};
mkdirSync(dirname(OUT), { recursive: true });
writeFileSync(OUT, JSON.stringify(out, null, 2) + "\n");

const pad = (s, n) => String(s).padEnd(n);
if (agree) console.log(`simulated vs devnet: ${agree.same} of ${agree.cells} cells identical${agree.differ.length ? ", differ: " + agree.differ.join(", ") : ""}\n`);
console.log(`block ${blockNo}  clients: ${[...clientSet].join(", ")}\n`);
for (const r of results) {
  console.log("== " + r.description + "  (" + r.accountCode + ")");
  for (const f of FAMILIES) { const c = r.families[f.id]; console.log("   " + pad(f.id, 28) + (c.settled ? "settles" : c.error ? "ERROR " + c.error : "reverts " + c.revertData.slice(0, 74) + "  " + c.revertDecoded)); }
}
if (Object.values(offchain).some((x) => !x) || Object.values(newKeyRecovers).some((x) => !x)) { console.error("off chain recovery failed"); process.exit(1); }
if (results.some((r) => Object.values(r.families).some((c) => c.error))) { console.error("some cells errored"); process.exit(1); }
