# Forwarder and vouch case

For Ethereum Magicians thread 30787 ("Relayed token signatures after migration to post-quantum accounts"). The token rows in the root of this repo ask "does the token still accept the payer's signature". This case asks the next question: what happens when the relayer contract itself checks the payer's ECDSA signature before it pulls the token.

The relayer under test is `StealthForwarder` from the public [siriusthemaster/eph-relay](https://github.com/siriusthemaster/eph-relay) at `8090a18`. It verifies a signed withdrawal with `ecrecover`, then pulls the token with an EIP-2612 permit, Permit2, or a 7702 delegate.

## One command

From the repo root:

```
./run.sh --forwarder
```

It clones eph-relay at the pinned commit into `cases/forwarder-vouch/work/` (not committed), copies `overlay/` on top, builds, runs the matrix on hegota-devnet-0 and writes [RESULTS.md](RESULTS.md) and [RESULTS.json](RESULTS.json).

- Read only: every cell is one `eth_call` with state overrides. No transaction, no deploy, no faucet. Keys are public Foundry dev keys.
- Pinned block: block 6646, read by hash (`0x2bca22a7be17fe49de802ce67adf8483162db0787db8a66fa8b53fa8613f1495`, EIP-1898 block parameter with `requireCanonical`). Two runs give an identical file.
- One client per run. The public RPC is an eRPC proxy over several clients, so the runner sends the eRPC use-upstream directive (default `*erigon*`, change with `--client "*reth*"`) and skips the proxy cache. Without that, one run can mix answers from different clients.
- Erigon, reth and Nethermind give the same cells at this block hash. When this was run, geth and ethrex no longer served the state of block 6646, besu answered "Internal error", and the Nimbus EL backend returned empty output for a view call with overrides, so those are not compared.

## What it shows

1. **Forwarder rows for the four payer states of the thread** (EOA, 7702 with an ECDSA-1271 delegate, migrated with a healthy wallet delegate, migrated with the delegate not updated): EIP-2612 and Permit2 pulls settle for the first two and revert with `SignerCodeRestricted` for both migrated states. The forwarder's own `ecrecover` check fails first, so even a healthy ERC-1271 delegate does not help.
2. **The original 3 pull modes x 4 account states** (EOA, 7702, 7851, smart account), with the local revm reference (`test/DevnetMatrixRef.t.sol`, all 12 cells match).
3. **Vouch rows** (0xef0101 payer, relayable `vouch()` per mortezashojaei/relayable-vouches, EIP-712 authorization with a deadline, TSTORE vouch per EIP-8151): vouching both the withdrawal signature and the permit signature settles; vouching only one of them reverts; a wrong authorizer key or an expired deadline reverts at `vouch()`.

Practical point for relayer authors: a vouch has to cover every `ecrecover` input in the call path, the relayer's own signature check included, not just the token's.

## Files

| Path | What |
| --- | --- |
| `run.sh` | clone at the pinned commit, overlay, build, run |
| `overlay/client/devnet/matrix.mjs` | the matrix runner (block hash pin, one client per run) |
| `overlay/test/DevnetMatrixRef.t.sol` | local revm reference for the 12 cell matrix |
| `overlay/test/mocks/DevnetMatrixMocks.sol` | wallet (healthy) and ECDSA-1271 delegates, batch driver, ecrecover probe |
| `overlay/test/mocks/vendor/relayable-vouches/` | vendored from mortezashojaei/relayable-vouches at `ba7cf71`, CC0-1.0 (license file included) |
| `RESULTS.md`, `RESULTS.json` | the measured output |

Same run as [siriusthemaster/eph-relay-8151-matrix](https://github.com/siriusthemaster/eph-relay-8151-matrix), plus the four payer state rows, the block hash pin and the one client per run rule. Devnet rules for EIP-7851 and EIP-8151 may still change. Not an audit.
