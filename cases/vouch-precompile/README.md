# VOUCH precompile variant (EIP-8151 as changed by EIPs PR 12949)

Sits next to the TSTORE vouch rows in [`../forwarder-vouch/`](../forwarder-vouch/). Those rows use the relayable `vouch()` of relayable-vouches, which writes the vouch with `TSTORE`. [ethereum/EIPs PR 12949](https://github.com/ethereum/EIPs/pull/12949) replaces that with a `VOUCH` precompile at `0x12`:

- 100 gas (`VOUCH_GAS`);
- exceptional halt in a static context;
- reached by `DELEGATECALL` or `CALLCODE` it returns empty and vouches for nothing;
- otherwise it adds `(caller, keccak256(hash || v || r || s))` to a per-transaction set and returns empty;
- a pair added in a scope that reverts is removed with that scope;
- the set lasts the whole transaction, across the frames of an EIP-8141 frame transaction, while the TSTORE vouch is cleared between frames.

## Run

```
FOUNDRY_PROFILE=vouch forge test -vv
```

## Result (local, 10 tests pass)

| Context | TSTORE vouch (before PR 12949) | VOUCH precompile mock (PR 12949) |
| --- | --- | --- |
| no vouch, restricted account | ecRecover model returns empty | ecRecover model returns empty |
| CALL from the account | vouches for the account | vouches for the caller; the address is returned for that exact input only |
| STATICCALL | TSTORE fails in static | call halts, nothing vouched |
| DELEGATECALL | runs as the account | returns empty, vouches nothing |
| CALLCODE | runs as the account | returns empty, vouches nothing |
| vouch then revert | undone | undone |
| next frame of the same transaction | cleared | still vouched |
| vouch by another caller | not applicable | does not vouch for the signer |

## Limits

- This is a Solidity model. revm has no VOUCH precompile, so the mock at `0x12` follows the four steps of PR 12949 but its gas is not the precompile's 100. `VOUCH_GAS` is not measured.
- revm does not clear transient storage between calls, so the frame boundary is an explicit `nextFrame()` in the model ledger.
- The restricted account holds regular contract code, because revm refuses to etch an `0xef01` indicator. Regular code fails the EIP-8151 code check the same way `0xef0101` does.
- Not an audit.
