// Off chain check: recover the signer of the fixtures that test/Lockout.t.sol wrote, in plain JavaScript.
// No EVM and no chain state is involved, so an EIP-7851 migration cannot change this answer.
import { readFileSync } from "node:fs";
import { recoverTypedDataAddress, getAddress } from "viem";

export async function offchainCheck(fx) {
  const chainId = Number(fx.chainId);
  const permit = await recoverTypedDataAddress({
    domain: { name: fx.permit.name, version: fx.permit.version, chainId, verifyingContract: fx.permit.token },
    types: { Permit: [
      { name: "owner", type: "address" }, { name: "spender", type: "address" }, { name: "value", type: "uint256" },
      { name: "nonce", type: "uint256" }, { name: "deadline", type: "uint256" } ] },
    primaryType: "Permit",
    message: { owner: fx.owner, spender: fx.permit.spender, value: BigInt(fx.permit.value), nonce: BigInt(fx.permit.nonce), deadline: BigInt(fx.permit.deadline) },
    signature: fx.permit.signature,
  });
  const auth = await recoverTypedDataAddress({
    domain: { name: fx.auth.name, version: fx.auth.version, chainId, verifyingContract: fx.auth.token },
    types: { TransferWithAuthorization: [
      { name: "from", type: "address" }, { name: "to", type: "address" }, { name: "value", type: "uint256" },
      { name: "validAfter", type: "uint256" }, { name: "validBefore", type: "uint256" }, { name: "nonce", type: "bytes32" } ] },
    primaryType: "TransferWithAuthorization",
    message: { from: fx.owner, to: fx.auth.to, value: BigInt(fx.auth.value), validAfter: BigInt(fx.auth.validAfter), validBefore: BigInt(fx.auth.validBefore), nonce: fx.auth.nonce },
    signature: fx.auth.signature,
  });
  return { permit: getAddress(permit) === getAddress(fx.owner), auth: getAddress(auth) === getAddress(fx.owner) };
}

if (import.meta.url === `file://${process.argv[1]}`) {
  const file = process.argv[2] ?? "out/fixtures/simulated.json";
  const fx = JSON.parse(readFileSync(file, "utf8"));
  const r = await offchainCheck(fx);
  console.log(`off chain (${fx.mode}, no EVM): EIP-2612 permit signature recovers to owner: ${r.permit}; EIP-3009 authorization recovers to owner: ${r.auth}`);
  if (!r.permit || !r.auth) process.exit(1);
}
