// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/// @title Ledger
/// @notice Model of the per-transaction state that EIP-8151 reads when it checks a vouch.
/// - `precompile`: the set of (account, keccak256(hash || v || r || s)) pairs of the VOUCH precompile
///   in ethereum/EIPs PR 12949. It is contract storage, so a reverted scope removes what it added.
/// - `transient`: the TSTORE vouch of EIP-8151 before PR 12949, one slot per account and input.
///   `nextFrame()` clears it, which models the frame boundary of an EIP-8141 frame transaction
///   (transient storage is cleared between frames). The precompile set is not cleared.
/// This is a model in Solidity. revm has no VOUCH precompile and does not clear transient storage
/// between calls, so the frame boundary is explicit.
contract Ledger {
    mapping(address => mapping(bytes32 => bool)) public precompile;
    mapping(address => mapping(bytes32 => bool)) public transient;
    uint256 public frame;

    function signatureKey(bytes32 hash, uint8 v, bytes32 r, bytes32 s) public pure returns (bytes32) {
        return keccak256(abi.encodePacked(hash, v, r, s));
    }

    function addPrecompile(address account, bytes32 key) external {
        precompile[account][key] = true;
    }

    function addTransient(address account, bytes32 key) external {
        transient[account][key] = true;
    }

    function nextFrame() external {
        frame += 1; // transient vouches stamped with an earlier frame stop counting
    }

    /// @dev A write with no effect on any vouch, used by the mock to halt in a static context.
    function touch() external {
        touches += 1;
    }

    uint256 public touches;

    mapping(address => mapping(bytes32 => uint256)) public transientFrame;

    function addTransientStamped(address account, bytes32 key) external {
        transient[account][key] = true;
        transientFrame[account][key] = frame;
    }

    function transientVouched(address account, bytes32 key) public view returns (bool) {
        return transient[account][key] && transientFrame[account][key] == frame;
    }
}

/// @title MockVouchPrecompile
/// @notice Mock of the VOUCH precompile at 0x12 from EIP-8151 as changed by PR 12949:
/// 1. static context: exceptional halt (the first thing it does is a state write, which a static call refuses);
/// 2. 100 gas (VOUCH_GAS). Not modelled: the mock is Solidity code, so its gas is not the precompile's;
/// 3. reached by DELEGATECALL or CALLCODE: the code executes as another address, so it returns empty and vouches nothing;
/// 4. otherwise add (caller, keccak256(hash || v || r || s)) and return empty. No recovery, no state read of the account.
contract MockVouchPrecompile {
    Ledger public immutable ledger;

    constructor(Ledger ledger_) {
        ledger = ledger_;
    }

    fallback(bytes calldata input) external returns (bytes memory) {
        Ledger l = ledger;
        // state write: refused in a static context, which halts the call as step 1 requires
        l.touch();
        if (address(this) != address(0x12)) {
            return "";
        }
        (bytes32 hash, uint8 v, bytes32 r, bytes32 s) = _words(input);
        l.addPrecompile(msg.sender, l.signatureKey(hash, v, r, s));
        return "";
    }

    /// @dev Read the input as ecRecover does: four 32-byte words, zero-padded or truncated.
    function _words(bytes calldata input) internal pure returns (bytes32 hash, uint8 v, bytes32 r, bytes32 s) {
        bytes memory b = new bytes(128);
        for (uint256 i; i < 128 && i < input.length; ++i) {
            b[i] = input[i];
        }
        assembly ("memory-safe") {
            hash := mload(add(b, 32))
            v := byte(31, mload(add(b, 64)))
            r := mload(add(b, 96))
            s := mload(add(b, 128))
        }
    }
}

/// @title RestrictedAccount
/// @notice Stands for an upgraded account whose raw code fails the EIP-8151 code check (for example 0xef0101 || delegate).
/// It vouches either through the TSTORE path (before PR 12949) or through the VOUCH precompile (PR 12949).
contract RestrictedAccount {
    Ledger public immutable ledger;

    constructor(Ledger ledger_) {
        ledger = ledger_;
    }

    function vouchTstore(bytes32 hash, uint8 v, bytes32 r, bytes32 s) external {
        ledger.addTransientStamped(address(this), ledger.signatureKey(hash, v, r, s));
    }

    function vouchPrecompile(bytes calldata input) external returns (bool ok) {
        (ok,) = address(0x12).call(input);
    }

    /// @notice Forwards the vouch with DELEGATECALL, so the precompile code runs as this account, not as 0x12.
    function vouchDelegatecall(bytes calldata input) external returns (bool ok) {
        (ok,) = address(0x12).delegatecall(input);
    }

    /// @notice Forwards the vouch with CALLCODE.
    function vouchCallcode(bytes calldata input) external returns (bool ok) {
        assembly ("memory-safe") {
            ok := callcode(gas(), 0x12, 0, add(input.offset, 0), input.length, 0, 0)
        }
    }

    /// @notice Vouches through the precompile and then reverts, so the vouch is undone with the scope.
    function vouchThenRevert(bytes calldata input) external {
        (bool ok,) = address(0x12).call(input);
        require(ok, "vouch call failed");
        revert("undo");
    }
}

/// @title RestrictedEcRecover
/// @notice Model of ecRecover under EIP-8151: recover, then return the address only if the account passes the
/// code check or the matching vouch exists. `mode` selects the TSTORE rule (before PR 12949) or the
/// precompile rule (PR 12949).
contract RestrictedEcRecover {
    Ledger public immutable ledger;

    constructor(Ledger ledger_) {
        ledger = ledger_;
    }

    function recover(bytes32 hash, uint8 v, bytes32 r, bytes32 s, bool precompileMode) external view returns (address) {
        address a = ecrecover(hash, v, r, s);
        if (a == address(0)) return address(0);
        if (a.code.length == 0) return a;
        bytes32 key = ledger.signatureKey(hash, v, r, s);
        bool vouched = precompileMode ? ledger.precompile(a, key) : ledger.transientVouched(a, key);
        return vouched ? a : address(0);
    }
}
