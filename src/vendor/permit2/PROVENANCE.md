# Permit2 runtime code

`permit2.runtime.hex` is the runtime code of Uniswap Permit2 as deployed on Ethereum mainnet at
`0x000000000022D473030F116dDEE9F6B43aC78BA3` (`eth_getCode`, 9152 bytes, keccak256
`0xc67d1657868aa5146eaf24fb879fb1fdec3d2d493b3683a61c9c2f4fb2851131`).

Cross check: building [Uniswap/permit2](https://github.com/Uniswap/permit2) at commit
`cc56ad0f3439c502c246fc5cfcc3db92bb8b7219` with its own `foundry.toml` (solc 0.8.17, via_ir, optimizer_runs 1000000,
bytecode_hash none) gives the same 9152 bytes except the 32 byte immutable `_CACHED_DOMAIN_SEPARATOR` (it contains the
deployment address) and nothing else.

Permit2 pins `pragma solidity 0.8.17`, this repo compiles with 0.8.28, so the deployed bytes are used as they are
instead of recompiling the sources. The harness etches them at the canonical address. The test
`Permit2LockoutTest.test_permit2CodeHash_isTheMainnetOne` checks the hash.
