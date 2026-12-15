// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

// Runtime code hash pin for StealthSweep7702 (EIP-7851 / EIP-8425 style delegate check).
// Kept in its own file and never imported by StealthSweep7702.sol: the CBOR metadata hash in the runtime
// code covers every source the contract imports, so a pin stored next to the contract would change the
// value it pins.
//
// Value: keccak256(deployedBytecode) of contracts/out/StealthSweep7702.sol/StealthSweep7702.json (default
// profile: solc 0.8.28, optimizer 10000 runs, evm prague). Any edit to StealthSweep7702.sol, including a
// comment, changes it. Ecrecover8151Test.test_expectedRuntimeCodehash_matchesDefaultBuild and the TS test
// delegateGuard.test.ts fail on drift; update this value, ts/src/delegateGuard.ts PINNED_RUNTIME_CODEHASHES
// and the wallet allowlist together.
bytes32 constant EXPECTED_RUNTIME_CODEHASH = 0x6ae9907fdb4fad8501d16767786e5eb5448b9a355dbd86994fc06fd9e47262f6;

