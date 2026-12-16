# fixtures/x402-4741-revert-texts.json

For [x402 issue 4741](https://github.com/x402-foundation/x402/issues/4741) (EIP-8151). Per verification path the harness covers (EIP-2612, EIP-3009 ECDSA only, EIP-3009 USDC style, Permit2 SignatureTransfer, Permit2 AllowanceTransfer): the exact revert bytes when the signer's account is EIP-7851 migrated (code `0xef0101` + delegate), next to the same signature on a plain EOA and under an EIP-7702 delegation.

- `devnetResults`: read only `eth_call`s with state overrides on a real hegota-devnet-0 client (block and client list inside). `revertData` is the raw return data, `revertDecoded` is only its name or `Error(string)` text.
- `simulatedResults`: the same matrix from `forge test` (`out/fixtures/x402-simulated.json`), where a migrated account is an account with code and ecrecover mocked empty. `simulatedVsDevnet` says how many cells match byte for byte.
- Healthy delegate row (`eip7851_migrated_0xef0101_healthy_delegate_new_key_1271`): the migrated account points to a delegate whose ERC-1271 checks the account's new key (stand-in for a post-quantum verifier). The USDC style and both Permit2 cells carry the new key's signature and settle; the EIP-2612 and ECDSA only EIP-3009 cells can only carry the old key's signature and revert with `ECDSAInvalidSignature()`.
- Pinned by block hash: every `eth_call` reads block 9490 with the EIP-1898 block parameter `{ blockHash: 0xcce77c793eca84f4c5eff04d1080f4025a5997b1520829ec5c837239d7cf8da9, requireCanonical: true }`, and the proxy cache is skipped. Two runs give the same cells (only the sampled client list can differ). `--client "*reth*"` sends the whole run to one client, `--block N` reads another block (still by its hash).
- Regenerate: `./run.sh --devnet`, or `forge test && node scripts/x402-4741.mjs`.

What it shows: a migrated signer never reverts with anything that says "migrated". The text is `ECDSAInvalidSignature()`, `Error("FiatTokenV2: invalid signature")`, `InvalidContractSignature()` or empty data, the same bytes a wrong signature gives. Permit2 and USDC style tokens do not call ecrecover for an account with code, they ask the account (ERC-1271), so for them the migrated and the EIP-7702 delegated account without a working ERC-1271 delegate look the same.

The account code is injected with a state override, not made by a migration transaction. The `eip3009_usdc_style` token is a mock of Circle's FiatTokenV2 verification, not USDC. Not an audit.
