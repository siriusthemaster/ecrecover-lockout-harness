# EIP-2612 permit and EIP-3009 authorization signed before an EIP-7851 migration, devnet mode

Read only: every cell is one `eth_call` with state overrides against a real client. No transaction, no deploy, no faucet.

| | |
| --- | --- |
| RPC | https://rpc.hegota-devnet-0.ethpandaops.io |
| Chain id | 705632405 |
| Clients answering web3_clientVersion (12 samples, each cell may be served by any of them) | `reth/v2.12.1-0799c5a/x86_64-unknown-linux-gnu` |
| Block (pinned) | 7698 (0x5491824c2f1662d331f9824f45bbe7a1df44684a048f62b81dffc165a8eb213e, timestamp 1797339804) |
| Owner (throwaway key) | 0xe05fcC23807536bEe418f142D19fa0d21BB0cfF7 |

## Off chain: no EVM and no chain state, so a migration cannot change it

- EIP-2612 permit signature recovers to the owner: true
- EIP-3009 authorization signature recovers to the owner: true

## On chain, same two signatures, owner account in three states

| Owner account code | EIP-2612 permit, then transferFrom | EIP-3009 transferWithAuthorization |
| --- | --- | --- |
| plain EOA (control) | settles, destination balance 100 tokens | settles, destination balance 100 tokens |
| EIP-7702 delegation, code 0xef0100 + delegate | settles, destination balance 100 tokens | settles, destination balance 100 tokens |
| EIP-7851 migrated, code 0xef0101 + delegate | reverts: ECDSAInvalidSignature() | reverts: ECDSAInvalidSignature() |

The 0xef0100 and 0xef0101 account code is injected with a state override, not created by a migration transaction.
Both tokens recover the signer with the ecrecover precompile and never try ERC-1271.
