// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import {ERC20Permit} from "@openzeppelin/contracts/token/ERC20/extensions/ERC20Permit.sol";
import {EIP712} from "@openzeppelin/contracts/utils/cryptography/EIP712.sol";
import {ECDSA} from "@openzeppelin/contracts/utils/cryptography/ECDSA.sol";

/// EIP-2612 token: OpenZeppelin 5.4 ERC20Permit, unchanged. permit() recovers the signer with the ecrecover precompile
/// (ECDSA.recover) and compares it with `owner`. It never tries ERC-1271.
contract PermitToken is ERC20, ERC20Permit {
    constructor() ERC20("Permit Token", "PTK") ERC20Permit("Permit Token") {}

    function mint(address to, uint256 amount) external {
        _mint(to, amount);
    }
}

/// EIP-3009 token: transferWithAuthorization with the EIP-3009 typehash, verified with ECDSA.recover (the ecrecover
/// precompile). Minimal on purpose (no receiveWithAuthorization, no cancel). It never tries ERC-1271.
contract Auth3009Token is ERC20, EIP712 {
    bytes32 public constant TRANSFER_WITH_AUTHORIZATION_TYPEHASH = keccak256(
        "TransferWithAuthorization(address from,address to,uint256 value,uint256 validAfter,uint256 validBefore,bytes32 nonce)"
    );

    mapping(address authorizer => mapping(bytes32 nonce => bool)) public authorizationState;

    error AuthNotYetValid();
    error AuthExpired();
    error AuthUsed();
    error AuthBadSigner();

    constructor() ERC20("Auth Token", "ATK") EIP712("Auth Token", "1") {}

    function mint(address to, uint256 amount) external {
        _mint(to, amount);
    }

    function DOMAIN_SEPARATOR() external view returns (bytes32) {
        return _domainSeparatorV4();
    }

    function transferWithAuthorization(
        address from,
        address to,
        uint256 value,
        uint256 validAfter,
        uint256 validBefore,
        bytes32 nonce,
        uint8 v,
        bytes32 r,
        bytes32 s
    ) external {
        if (block.timestamp <= validAfter) revert AuthNotYetValid();
        if (block.timestamp >= validBefore) revert AuthExpired();
        if (authorizationState[from][nonce]) revert AuthUsed();
        bytes32 digest = _hashTypedDataV4(
            keccak256(abi.encode(TRANSFER_WITH_AUTHORIZATION_TYPEHASH, from, to, value, validAfter, validBefore, nonce))
        );
        if (ECDSA.recover(digest, v, r, s) != from) revert AuthBadSigner();
        authorizationState[from][nonce] = true;
        _transfer(from, to, value);
    }
}

/// Plays the relayer or spender: submits an owner's signature and reports whether the funds moved.
/// Used by the simulated tests and by the devnet runner, so both take the same code path.
contract PullDriver {
    function permitAndPull(
        PermitToken token,
        address owner,
        uint256 value,
        uint256 deadline,
        uint8 v,
        bytes32 r,
        bytes32 s,
        address to
    ) external returns (uint256 received) {
        token.permit(owner, address(this), value, deadline, v, r, s);
        token.transferFrom(owner, to, value);
        return token.balanceOf(to);
    }

    function authorize3009(
        Auth3009Token token,
        address from,
        address to,
        uint256 value,
        uint256 validAfter,
        uint256 validBefore,
        bytes32 nonce,
        uint8 v,
        bytes32 r,
        bytes32 s
    ) external returns (uint256 received) {
        token.transferWithAuthorization(from, to, value, validAfter, validBefore, nonce, v, r, s);
        return token.balanceOf(to);
    }
}
