# ecrecover-lockout-harness

A legacy ECDSA key signs an EIP-2612 permit, an EIP-3009 authorization (plain and USDC style) and two Uniswap Permit2 messages (SignatureTransfer and AllowanceTransfer). Later the account migrates with EIP-7851 (code `0xef0101 || delegate`), and with EIP-8151 the `ecrecover` precompile returns empty output for that account. This repo checks the same two signatures off chain and on chain after the migration, and runs the 13 fork semantics tests for the same rule.

Built for [status-im/status-app#23669](https://github.com/status-im/status-app/issues/23669), but nothing here is specific to one wallet. Testnets and throwaway keys only. Nothing here is audited.

## One command

Needs Foundry, Node 20 or newer and git.

```
git clone --recurse-submodules https://github.com/siriusthemaster/ecrecover-lockout-harness && cd ecrecover-lockout-harness
./run.sh              # simulated mode, runs anywhere
./run.sh --devnet     # same, plus devnet mode against a real client (needs the public devnet RPC, or set DEVNET_RPC)
./run.sh --forwarder  # the forwarder and vouch case (thread 30787): devnet, read only, block pinned by hash
```

`./run.sh` builds, runs `forge test` (38 tests: 13 fork semantics + 7 lockout + 18 Permit2 and USDC style), then recovers the signers of the signatures the tests made in plain JavaScript. `--devnet` then runs `scripts/devnet.mjs` and `scripts/x402-4741.mjs`.

## What each part does

### 1. Permit and authorization signed before the migration (`test/Lockout.t.sol`, `scripts/devnet.mjs`)

- `src/LockoutTokens.sol` has two tokens. `PermitToken` is OpenZeppelin 5.4 `ERC20Permit`, unchanged. `Auth3009Token` implements `transferWithAuthorization` with the EIP-3009 typehash. Both recover the signer with `ECDSA.recover`, which calls the `ecrecover` precompile, and neither tries ERC-1271.
- `PullDriver` plays the relayer or spender: it submits the permit and pulls the funds, or submits the authorization, and returns the destination balance.
- The key signs both messages while its account is a plain EOA (the tests assert empty code before signing). The EIP-712 digests are built by hand in the test, not by the token.
- **Off chain:** `scripts/offchain.mjs` (and the same code in `devnet.mjs`) recovers the signer with viem. No EVM and no chain state is involved, so the migration cannot change the answer.
- **On chain**, the same signatures are submitted with the owner account in three states: plain EOA (control), EIP-7702 delegation `0xef0100 + delegate`, and EIP-7851 migrated `0xef0101 + delegate`.

### 2. The 13 fork semantics tests (`test/aa/Ecrecover8151.t.sol`)

Copied unchanged from [siriusthemaster/7702-receive](https://github.com/siriusthemaster/7702-receive) at `289ea10`, with the sources they import (`src/StealthSweepCore.sol`, `src/aa/StealthSweepAccount.sol`, `src/vendor/StealthSweep7702.sol`, `src/sinks/IStealthSink.sol`, `test/Base.t.sol`, `test/mocks/`). Nine tests (`Ecrecover8151Test`) cover one-time stealth accounts, as an ERC-4337 account and as an EIP-7702 delegate, once `ecrecover` returns empty output: the lockout when the old key is the only authorization, a recovery path that still works, the normal path, and high-s and `v` handling. Four tests (`Recover7851CodeHashTest`) cover a code-hash pinned EIP-7851 delegate check.

One change from upstream: `foundry.toml` sets `bytecode_hash = "none"` and `cbor_metadata = false`, and `src/vendor/StealthSweep7702CodeHash.sol` holds the runtime code hash of this build. The pin tests compare that constant with the build, and the metadata hash changes with file paths, so the upstream value does not match a different layout.

### 3. Uniswap Permit2 and a USDC style EIP-3009 token (`test/Permit2Lockout.t.sol`, `scripts/x402-4741.mjs`)

- Permit2 is the deployed mainnet runtime code (`src/vendor/permit2/`, provenance and hash in `PROVENANCE.md`), etched at `0x000000000022D473030F116dDEE9F6B43aC78BA3`. Both flows are covered: `permitTransferFrom` (SignatureTransfer) and `permit` then `transferFrom` (AllowanceTransfer). The EIP-712 digests are built by hand.
- **Permit2 does not always call ecrecover.** `SignatureVerification.verify` checks `claimedSigner.code.length`. No code: ecrecover. Any code (an EIP-7702 delegation or an EIP-7851 migrated account is 23 bytes): it never calls ecrecover and asks the account with ERC-1271 `isValidSignature`. So EIP-8151 reaches Permit2 only through what the account's delegate does inside `isValidSignature`.
- `src/Permit2Lockout.sol` has three delegates: none (address `0xdEaD`, no code, as in the other tests), `Ecdsa1271Delegate`, whose `isValidSignature` accepts an ECDSA signature by the account's own old key (it calls ecrecover), and the healthy one, `NewKey1271Delegate`, whose `isValidSignature` accepts the account's new key only (a key whose own account has no code; it stands in for a post-quantum verifier, the same pattern as the wallet mock in mortezashojaei/pqai-signature-paths).
- `UsdcStyleToken` re-implements the Circle FiatTokenV2 verification (`SignatureChecker.isValidSignatureNow`: code means ERC-1271 only, no code means ecrecover) with its strings, from circlefin/stablecoin-evm at `fc85788`. It is a mock, not USDC.

Result, same signature in each state (both Permit2 flows give the same cells; the 8151 rows are the real client in `fixtures/x402-4741-revert-texts.json`):

| Owner account | EIP-2612 | EIP-3009 (ECDSA only) | EIP-3009 USDC style | Permit2 (both flows) |
| --- | --- | --- | --- | --- |
| plain EOA (control) | settles | settles | settles | settles |
| EIP-7702 `0xef0100`, delegate with no ERC-1271 | settles | settles | reverts: `FiatTokenV2: invalid signature` | reverts: empty data |
| EIP-7702 `0xef0100`, delegate with ECDSA ERC-1271 | settles | settles | settles | settles |
| EIP-7851 migrated `0xef0101`, delegate with no ERC-1271 | reverts: `ECDSAInvalidSignature()` | reverts: `ECDSAInvalidSignature()` | reverts: `FiatTokenV2: invalid signature` | reverts: empty data |
| EIP-7851 migrated `0xef0101`, delegate with ECDSA ERC-1271 | reverts: `ECDSAInvalidSignature()` | reverts: `ECDSAInvalidSignature()` | reverts: `FiatTokenV2: invalid signature` | reverts: `InvalidContractSignature()` |
| EIP-7851 migrated `0xef0101`, healthy delegate (ERC-1271 over the new key), new key signature | reverts: `ECDSAInvalidSignature()` (old key signature, the only one it takes) | reverts: `ECDSAInvalidSignature()` (same) | settles | settles |

Read it as: for Permit2 the lockout is real but it is not an ecrecover revert. With a migrated account whose delegate checks the old key, Permit2 reverts with `InvalidContractSignature()` and consumes no nonce and sets no allowance. With a delegate that has no ERC-1271 it reverts with empty data (the call to `isValidSignature` returns nothing to decode), and it does that for an EIP-7702 delegated account too, before any migration. Without code, Permit2 would revert with `InvalidSignature()` (tested with ecrecover mocked empty), but a migrated account always has code. The healthy delegate row is the control for that: with a delegate that checks the new key, the ERC-1271 capable paths (USDC style, both Permit2 flows) settle with the new key's signature, and the old key's signature is refused by them (`InvalidContractSignature()`, `FiatTokenV2: invalid signature`). EIP-2612 and ECDSA only EIP-3009 never ask the account, so for them a migrated owner can only use the direct call. A real post-quantum verifier or a multisig behind ERC-1271 is outside this test; the new key here is an ECDSA key standing in for one.

## Simulated mode and devnet mode

**Simulated (`forge test`).** revm has no EIP-8151 and cannot hold `0xef0101` code (`vm.etch` refuses it). So the migrated case uses `vm.mockCall` on the precompile at address 1: it returns empty output for the exact signatures the test submits. A real client applies the rule to every signature of that account, so this mode shows the effect on the tokens, not the client rule. The 7702 delegation case is real: the test attaches an EIP-7702 delegation and asserts the code is `0xef0100` plus 20 bytes.

**Devnet (`scripts/devnet.mjs`).** Read only: every case is one `eth_call` with state overrides against hegota-devnet-0, so the client applies its own rule. The tokens and driver are injected with their runtime code, the owner is funded by a storage override, and the owner account code is set by a state override. That is not a migration transaction. A real EIP-7851 migration on the same devnet is in [erc8441-hegota-lifecycle](https://github.com/siriusthemaster/erc8441-hegota-lifecycle).

## Results

Simulated mode: `./run.sh` output, 38 of 38 pass (see below). Devnet mode, [results/DEVNET.md](results/DEVNET.md) (block pinned in the file, raw data in `results/DEVNET.json`). The public devnet RPC load balances across clients, so the script samples `web3_clientVersion` and lists the clients that answered:

| Owner account code | EIP-2612 permit, then transferFrom | EIP-3009 transferWithAuthorization |
| --- | --- | --- |
| plain EOA (control) | settles | settles |
| EIP-7702 delegation, code 0xef0100 + delegate | settles | settles |
| EIP-7851 migrated, code 0xef0101 + delegate | reverts: ECDSAInvalidSignature() | reverts: ECDSAInvalidSignature() |

`ECDSAInvalidSignature()` is what `ECDSA.recover` throws when the precompile returns the zero address or empty output. Off chain, both signatures still recover to the owner.

`fixtures/x402-4741-revert-texts.json` (note in `fixtures/README.md`) lists the exact revert bytes of all five paths for the six account states (the healthy delegate row included), from a real client, next to the simulated matrix (30 of 30 cells identical). Every call reads devnet block 9490 by hash (`0xcce77c793eca84f4c5eff04d1080f4025a5997b1520829ec5c837239d7cf8da9`, EIP-1898), so two runs give the same cells.

### 4. Forwarder and vouch case, thread 30787 (`cases/forwarder-vouch/`, `./run.sh --forwarder`)

A relayer contract (StealthForwarder from the public eph-relay) that checks the payer's ECDSA signature itself before it pulls the token, on hegota-devnet-0 at block 6646 pinned by hash, one client per run. Rows for the four payer states of the thread (EOA, 7702 with an ECDSA-1271 delegate, migrated with a healthy wallet delegate, migrated with the delegate not updated) plus the relayable vouch rows. Short version: both migrated states revert with `SignerCodeRestricted` at the relayer's own check, even with a healthy delegate; vouching every ecrecover input in the call path (the withdrawal signature and the permit signature) in the same transaction settles, and vouching only one does not. Details and the client notes in [cases/forwarder-vouch/README.md](cases/forwarder-vouch/README.md), tables in [RESULTS.md](cases/forwarder-vouch/RESULTS.md).

## What this does not show

- It does not test status-go, Keycard or any wallet signing flow, or an x402 facilitator. It tests token and Permit2 verification paths.
- Permit2 is tested with the plain `permitTransferFrom` and `permit` entry points, not the witness variants (they share the same signature verification).
- A token that falls back to ERC-1271 for accounts with code would behave differently. These two do not.
- The devnet rules for EIP-7851 and EIP-8151 may still change, and `results/` is one pinned block of one client.
- Not an audit.

## Layout

| Path | What |
| --- | --- |
| `src/LockoutTokens.sol` | the two tokens and the driver |
| `test/Lockout.t.sol` | simulated mode, 7 tests |
| `src/Permit2Lockout.sol`, `test/Permit2Lockout.t.sol` | Permit2 and USDC style cases and the healthy delegate, 18 tests (incl. the matrix that feeds the fixture) |
| `cases/forwarder-vouch/` | forwarder and vouch case for thread 30787 (devnet, read only) |
| `src/vendor/permit2/` | mainnet Permit2 runtime code and its provenance |
| `scripts/x402-4741.mjs`, `fixtures/` | revert data per path from a real client, for x402 issue 4741 |
| `test/aa/Ecrecover8151.t.sol` and the files it imports | the 13 fork semantics tests, from 7702-receive |
| `scripts/offchain.mjs` | off chain signer recovery |
| `scripts/devnet.mjs` | devnet mode |
| `results/` | devnet output |
| `lib/` | forge-std, solady v0.1.26, openzeppelin-contracts v5.4.0, account-abstraction v0.8.0 (submodules) |

## License

MIT.
