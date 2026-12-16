// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import {EIP712} from "@openzeppelin/contracts/utils/cryptography/EIP712.sol";
import {MessageHashUtils} from "@openzeppelin/contracts/utils/cryptography/MessageHashUtils.sol";
import {ECDSA} from "@openzeppelin/contracts/utils/cryptography/ECDSA.sol";

/// Minimal Uniswap Permit2 interface (the struct layouts of the deployed contract).
interface IPermit2 {
    struct TokenPermissions { address token; uint256 amount; }
    struct PermitTransferFrom { TokenPermissions permitted; uint256 nonce; uint256 deadline; }
    struct SignatureTransferDetails { address to; uint256 requestedAmount; }
    struct PermitDetails { address token; uint160 amount; uint48 expiration; uint48 nonce; }
    struct PermitSingle { PermitDetails details; address spender; uint256 sigDeadline; }

    function DOMAIN_SEPARATOR() external view returns (bytes32);
    function nonceBitmap(address owner, uint256 wordPos) external view returns (uint256);
    function allowance(address owner, address token, address spender)
        external view returns (uint160 amount, uint48 expiration, uint48 nonce);
    function permitTransferFrom(
        PermitTransferFrom memory permit,
        SignatureTransferDetails calldata transferDetails,
        address owner,
        bytes calldata signature
    ) external;
    function permit(address owner, PermitSingle memory permitSingle, bytes calldata signature) external;
    function transferFrom(address from, address to, uint160 amount, address token) external;
}

/// Plays the relayer or spender for the two Permit2 flows. msg.sender of Permit2 is this contract, so it is the
/// `spender` the owner signs for.
contract Permit2Driver {
    function ping() external {}

    /// SignatureTransfer: one call, signature checked inside permitTransferFrom.
    function sigTransfer(
        IPermit2 p2, address token, uint256 amount, uint256 nonce, uint256 deadline, address owner, bytes calldata sig, address to
    ) external returns (uint256 received) {
        p2.permitTransferFrom(
            IPermit2.PermitTransferFrom(IPermit2.TokenPermissions(token, amount), nonce, deadline),
            IPermit2.SignatureTransferDetails(to, amount),
            owner,
            sig
        );
        return ERC20(token).balanceOf(to);
    }

    /// AllowanceTransfer: permit() checks the signature and sets an allowance, then transferFrom spends it.
    function allowancePermitAndPull(
        IPermit2 p2, address token, uint160 amount, uint48 expiration, uint48 nonce, uint256 sigDeadline, address owner, bytes calldata sig, address to
    ) external returns (uint256 received) {
        p2.permit(owner, IPermit2.PermitSingle(IPermit2.PermitDetails(token, amount, expiration, nonce), address(this), sigDeadline), sig);
        p2.transferFrom(owner, to, amount, token);
        return ERC20(token).balanceOf(to);
    }
}

/// A delegate (the code an EIP-7702 delegation or an EIP-7851 migrated account points to) that implements ERC-1271 by
/// checking the ECDSA signature against its own address, i.e. the account that delegates to it. This is the common
/// "the old key still controls the account" shape. It calls the ecrecover precompile, so EIP-8151 applies to it.
contract Ecdsa1271Delegate {
    bytes4 internal constant MAGIC = 0x1626ba7e;

    function isValidSignature(bytes32 hash, bytes calldata signature) external view returns (bytes4) {
        (address signer, ECDSA.RecoverError err,) = ECDSA.tryRecover(hash, signature);
        return (err == ECDSA.RecoverError.NoError && signer == address(this)) ? MAGIC : bytes4(0xffffffff);
    }
}

/// The healthy delegate: what a migrated account should point to. Its ERC-1271 accepts a signature by the account's NEW
/// key (newKey, set at construction), never by the old key of the account itself. Here the new key is an ECDSA key
/// whose own account has no code, so ecrecover still answers for it under EIP-8151. It stands in for a post-quantum
/// verifier (same pattern as the wallet mock in mortezashojaei/pqai-signature-paths). For an EIP-7702 or EIP-7851
/// account the code runs in the account's context, so the key lives in the delegate's code (immutable), not in storage.
contract NewKey1271Delegate {
    bytes4 internal constant MAGIC = 0x1626ba7e;
    address public immutable newKey;

    constructor(address newKey_) {
        newKey = newKey_;
    }

    function isValidSignature(bytes32 hash, bytes calldata signature) external view returns (bytes4) {
        (address signer, ECDSA.RecoverError err,) = ECDSA.tryRecover(hash, signature);
        return (err == ECDSA.RecoverError.NoError && signer == newKey && signer != address(0)) ? MAGIC : bytes4(0xffffffff);
    }
}

/// EIP-3009 token with the USDC (Circle FiatTokenV2) signature path: transferWithAuthorization(bytes signature) checks
/// `SignatureChecker.isValidSignatureNow(from, digest, signature)`: if `from` has code, ERC-1271 only (staticcall,
/// result must be the magic value), otherwise ECRecover.recover(digest, signature) == from. Failure text is
/// "FiatTokenV2: invalid signature". Logic and strings are re-implemented in 0.8 from circlefin/stablecoin-evm
/// (Apache-2.0) at fc85788, contracts/util/SignatureChecker.sol, contracts/util/ECRecover.sol and contracts/v2/EIP3009.sol.
/// It is a mock, not USDC.
contract UsdcStyleToken is ERC20, EIP712 {
    bytes32 public constant TRANSFER_WITH_AUTHORIZATION_TYPEHASH = keccak256(
        "TransferWithAuthorization(address from,address to,uint256 value,uint256 validAfter,uint256 validBefore,bytes32 nonce)"
    );
    mapping(address authorizer => mapping(bytes32 nonce => bool)) public authorizationState;

    constructor() ERC20("USD Coin", "USDC") EIP712("USD Coin", "2") {}

    function mint(address to, uint256 amount) external { _mint(to, amount); }
    function DOMAIN_SEPARATOR() external view returns (bytes32) { return _domainSeparatorV4(); }
    function decimals() public pure override returns (uint8) { return 6; }

    function transferWithAuthorization(
        address from, address to, uint256 value, uint256 validAfter, uint256 validBefore, bytes32 nonce, bytes memory signature
    ) external {
        require(block.timestamp > validAfter, "FiatTokenV2: authorization is not yet valid");
        require(block.timestamp < validBefore, "FiatTokenV2: authorization is expired");
        require(!authorizationState[from][nonce], "FiatTokenV2: authorization is used or canceled");
        bytes32 digest = _hashTypedDataV4(
            keccak256(abi.encode(TRANSFER_WITH_AUTHORIZATION_TYPEHASH, from, to, value, validAfter, validBefore, nonce))
        );
        require(_isValidSignatureNow(from, digest, signature), "FiatTokenV2: invalid signature");
        authorizationState[from][nonce] = true;
        _transfer(from, to, value);
    }

    function _isValidSignatureNow(address signer, bytes32 digest, bytes memory signature) internal view returns (bool) {
        if (signer.code.length == 0) return _ecRecover(digest, signature) == signer;
        (bool success, bytes memory result) =
            signer.staticcall(abi.encodeWithSelector(0x1626ba7e, digest, signature));
        return success && result.length >= 32 && abi.decode(result, (bytes32)) == bytes32(bytes4(0x1626ba7e));
    }

    function _ecRecover(bytes32 digest, bytes memory signature) internal pure returns (address) {
        require(signature.length == 65, "ECRecover: invalid signature length");
        bytes32 r; bytes32 s; uint8 v;
        assembly {
            r := mload(add(signature, 0x20))
            s := mload(add(signature, 0x40))
            v := byte(0, mload(add(signature, 0x60)))
        }
        require(uint256(s) <= 0x7FFFFFFFFFFFFFFFFFFFFFFFFFFFFFFF5D576E7357A4501DDFE92F46681B20A0, "ECRecover: invalid signature 's' value");
        require(v == 27 || v == 28, "ECRecover: invalid signature 'v' value");
        address signer = ecrecover(digest, v, r, s);
        require(signer != address(0), "ECRecover: invalid signature");
        return signer;
    }
}

/// Submits a USDC-style authorization (bytes signature).
contract UsdcDriver {
    function authorize(
        UsdcStyleToken token, address from, address to, uint256 value, uint256 validAfter, uint256 validBefore, bytes32 nonce, bytes calldata sig
    ) external returns (uint256 received) {
        token.transferWithAuthorization(from, to, value, validAfter, validBefore, nonce, sig);
        return token.balanceOf(to);
    }
}
