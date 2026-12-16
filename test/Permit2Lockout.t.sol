// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Test} from "forge-std/Test.sol";
import {ECDSA} from "@openzeppelin/contracts/utils/cryptography/ECDSA.sol";
import {PermitToken, Auth3009Token, PullDriver} from "../src/LockoutTokens.sol";
import {IPermit2, Permit2Driver, Ecdsa1271Delegate, NewKey1271Delegate, UsdcStyleToken, UsdcDriver} from "../src/Permit2Lockout.sol";

/// Simulated mode for Uniswap Permit2 (the deployed mainnet code, etched at its canonical address) and a USDC style
/// EIP-3009 token, next to the EIP-2612 and EIP-3009 tokens of Lockout.t.sol. Same idea: one ECDSA signature made while
/// the account is a plain EOA, submitted after the account has changed.
///
/// What is different about Permit2: SignatureVerification.verify looks at claimedSigner.code.length. No code: it runs
/// ecrecover and compares. Any code (an EIP-7702 delegation 0xef0100, an EIP-7851 migrated account 0xef0101, both 23
/// bytes): it never calls ecrecover and asks the account with ERC-1271 isValidSignature. So the ecrecover rule of
/// EIP-8151 reaches Permit2 only through whatever the account's delegate does inside isValidSignature.
///
/// What is simulated, plainly: revm cannot hold 0xef0101 code and has no EIP-8151. A "migrated" account is modelled as an
/// account that has code (an EIP-7702 delegation, which revm can hold) whose ecrecover answers are mocked empty for the
/// exact signatures made here (vm.mockCall on the precompile at address 1). A real client applies the rule to every
/// signature of that account. scripts/x402-4741.mjs runs the same matrix on a real client with real 0xef0101 code.
contract Permit2LockoutTest is Test {
    IPermit2 constant P2 = IPermit2(0x000000000022D473030F116dDEE9F6B43aC78BA3);
    bytes32 constant P2_CODEHASH = 0xc67d1657868aa5146eaf24fb879fb1fdec3d2d493b3683a61c9c2f4fb2851131;

    bytes32 constant TOKEN_PERMISSIONS_TYPEHASH = keccak256("TokenPermissions(address token,uint256 amount)");
    bytes32 constant PERMIT_TRANSFER_FROM_TYPEHASH = keccak256(
        "PermitTransferFrom(TokenPermissions permitted,address spender,uint256 nonce,uint256 deadline)TokenPermissions(address token,uint256 amount)"
    );
    bytes32 constant PERMIT_DETAILS_TYPEHASH = keccak256("PermitDetails(address token,uint160 amount,uint48 expiration,uint48 nonce)");
    bytes32 constant PERMIT_SINGLE_TYPEHASH = keccak256(
        "PermitSingle(PermitDetails details,address spender,uint256 sigDeadline)PermitDetails(address token,uint160 amount,uint48 expiration,uint48 nonce)"
    );

    uint256 constant OWNER_PK = 0xA11CE0000000000000000000000000000000000000000000000000000000BEEF;
    address owner;
    address constant DEST = address(0xBEEF);
    address constant NO_1271_DELEGATE = address(0xdeaDDeADDEaDdeaDdEAddEADDEAdDeadDEADDEaD); // no code, as in Lockout.t.sol
    uint256 constant VALUE = 100 ether;
    uint256 constant DEADLINE = 4102444800; // 2100-01-01
    bytes32 constant NONCE_3009 = keccak256("ecrecover-lockout-harness/3009");

    PermitToken permitToken;
    Auth3009Token authToken;
    PullDriver driver;
    UsdcStyleToken usdc;
    UsdcDriver usdcDriver;
    PermitToken p2Token; // plain ERC-20 the Permit2 flows move
    Permit2Driver p2Driver;
    Ecdsa1271Delegate delegate1271;
    // the healthy delegate: ERC-1271 over the account's new key (a key whose own account has no code)
    uint256 constant NEW_KEY_PK = 0x0E3C0000000000000000000000000000000000000000000000000000000000AB;
    NewKey1271Delegate delegateNewKey;

    struct Sig { bytes32 digest; uint8 v; bytes32 r; bytes32 s; }
    Sig sPermit; Sig sAuth; Sig sUsdc; Sig sP2Sig; Sig sP2Allow;
    // the same three ERC-1271 capable digests, signed by the new key after the migration
    Sig nUsdc; Sig nP2Sig; Sig nP2Allow;

    function setUp() public {
        owner = vm.addr(OWNER_PK);
        vm.etch(address(P2), vm.parseBytes(vm.readFile("src/vendor/permit2/permit2.runtime.hex")));

        permitToken = new PermitToken();
        authToken = new Auth3009Token();
        driver = new PullDriver();
        usdc = new UsdcStyleToken();
        usdcDriver = new UsdcDriver();
        p2Token = new PermitToken();
        p2Driver = new Permit2Driver();
        delegate1271 = new Ecdsa1271Delegate();
        delegateNewKey = new NewKey1271Delegate(vm.addr(NEW_KEY_PK));
        permitToken.mint(owner, 1000 ether);
        authToken.mint(owner, 1000 ether);
        usdc.mint(owner, 1000 ether);
        p2Token.mint(owner, 1000 ether);
        // The standard Permit2 setup: the owner approved Permit2 once, while still a plain EOA with a working key.
        vm.prank(owner);
        p2Token.approve(address(P2), type(uint256).max);

        // Every signature below is made now, while the account is a plain EOA (before any migration).
        assertEq(owner.code.length, 0);
        sPermit = _sign(_permitDigest());
        sAuth = _sign(_authDigest());
        sUsdc = _sign(_usdcDigest());
        sP2Sig = _sign(_p2SigDigest());
        sP2Allow = _sign(_p2AllowDigest());
        nUsdc = _signWith(NEW_KEY_PK, sUsdc.digest);
        nP2Sig = _signWith(NEW_KEY_PK, sP2Sig.digest);
        nP2Allow = _signWith(NEW_KEY_PK, sP2Allow.digest);
    }

    // ---------------------------------------------------------------- digests (EIP-712, built by hand, not by the contracts)

    function _sign(bytes32 digest) internal pure returns (Sig memory x) {
        x.digest = digest;
        (x.v, x.r, x.s) = vm.sign(OWNER_PK, digest);
    }

    function _signWith(uint256 pk, bytes32 digest) internal pure returns (Sig memory x) {
        x.digest = digest;
        (x.v, x.r, x.s) = vm.sign(pk, digest);
    }

    function _bytes(Sig memory x) internal pure returns (bytes memory) {
        return abi.encodePacked(x.r, x.s, x.v);
    }

    function _typed(bytes32 domain, bytes32 structHash) internal pure returns (bytes32) {
        return keccak256(abi.encodePacked("\x19\x01", domain, structHash));
    }

    function _permitDigest() internal view returns (bytes32) {
        bytes32 sh = keccak256(abi.encode(
            keccak256("Permit(address owner,address spender,uint256 value,uint256 nonce,uint256 deadline)"),
            owner, address(driver), VALUE, permitToken.nonces(owner), DEADLINE
        ));
        return _typed(permitToken.DOMAIN_SEPARATOR(), sh);
    }

    function _authDigest() internal view returns (bytes32) {
        bytes32 sh = keccak256(abi.encode(authToken.TRANSFER_WITH_AUTHORIZATION_TYPEHASH(), owner, DEST, VALUE, uint256(0), DEADLINE, NONCE_3009));
        return _typed(authToken.DOMAIN_SEPARATOR(), sh);
    }

    function _usdcDigest() internal view returns (bytes32) {
        bytes32 sh = keccak256(abi.encode(usdc.TRANSFER_WITH_AUTHORIZATION_TYPEHASH(), owner, DEST, VALUE, uint256(0), DEADLINE, NONCE_3009));
        return _typed(usdc.DOMAIN_SEPARATOR(), sh);
    }

    function _p2SigDigest() internal view returns (bytes32) {
        bytes32 tp = keccak256(abi.encode(TOKEN_PERMISSIONS_TYPEHASH, address(p2Token), VALUE));
        bytes32 sh = keccak256(abi.encode(PERMIT_TRANSFER_FROM_TYPEHASH, tp, address(p2Driver), uint256(0), DEADLINE));
        return _typed(P2.DOMAIN_SEPARATOR(), sh);
    }

    function _p2AllowDigest() internal view returns (bytes32) {
        bytes32 d = keccak256(abi.encode(PERMIT_DETAILS_TYPEHASH, address(p2Token), uint160(VALUE), uint48(DEADLINE), uint48(0)));
        bytes32 sh = keccak256(abi.encode(PERMIT_SINGLE_TYPEHASH, d, address(p2Driver), DEADLINE));
        return _typed(P2.DOMAIN_SEPARATOR(), sh);
    }

    // ---------------------------------------------------------------- submit helpers (low level, so the revert data can be read)

    function _submit(uint256 family) internal returns (bool ok, bytes memory ret) {
        return _submit(family, false);
    }

    /// newKey: the ERC-1271 capable families (USDC style, both Permit2 flows) carry the new key's signature instead of
    /// the old one. EIP-2612 and ECDSA only EIP-3009 cannot take anything but the old key's signature.
    function _submit(uint256 family, bool newKey) internal returns (bool ok, bytes memory ret) {
        if (family == 0) {
            return address(driver).call(abi.encodeCall(PullDriver.permitAndPull, (permitToken, owner, VALUE, DEADLINE, sPermit.v, sPermit.r, sPermit.s, DEST)));
        } else if (family == 1) {
            return address(driver).call(abi.encodeCall(PullDriver.authorize3009, (authToken, owner, DEST, VALUE, 0, DEADLINE, NONCE_3009, sAuth.v, sAuth.r, sAuth.s)));
        } else if (family == 2) {
            return address(usdcDriver).call(abi.encodeCall(UsdcDriver.authorize, (usdc, owner, DEST, VALUE, 0, DEADLINE, NONCE_3009, _bytes(newKey ? nUsdc : sUsdc))));
        } else if (family == 3) {
            return address(p2Driver).call(abi.encodeCall(Permit2Driver.sigTransfer, (P2, address(p2Token), VALUE, 0, DEADLINE, owner, _bytes(newKey ? nP2Sig : sP2Sig), DEST)));
        } else {
            return address(p2Driver).call(abi.encodeCall(Permit2Driver.allowancePermitAndPull, (P2, address(p2Token), uint160(VALUE), uint48(DEADLINE), 0, DEADLINE, owner, _bytes(newKey ? nP2Allow : sP2Allow), DEST)));
        }
    }

    function _sigOf(uint256 family) internal view returns (Sig memory) {
        return family == 0 ? sPermit : family == 1 ? sAuth : family == 2 ? sUsdc : family == 3 ? sP2Sig : sP2Allow;
    }

    function _moved(uint256 family) internal view returns (uint256) {
        if (family == 0) return permitToken.balanceOf(DEST);
        if (family == 1) return authToken.balanceOf(DEST);
        if (family == 2) return usdc.balanceOf(DEST);
        return p2Token.balanceOf(DEST);
    }

    /// EIP-8151 as seen by a contract: ecrecover returns empty output for these signatures.
    function _ecrecoverEmpty() internal {
        for (uint256 f = 0; f < 5; f++) {
            Sig memory x = _sigOf(f);
            vm.mockCall(address(1), abi.encode(x.digest, uint256(x.v), x.r, x.s), bytes(""));
        }
    }

    /// Give the owner account code: an EIP-7702 delegation (real in revm) to `d`.
    function _delegateTo(address d) internal {
        vm.signAndAttachDelegation(d, OWNER_PK);
        vm.prank(owner, owner);
        p2Driver.ping();
        assertEq(owner.code.length, 23);
        assertEq(bytes3(owner.code), bytes3(0xef0100));
    }

    function _selector(bytes memory ret) internal pure returns (bytes4 sel) {
        if (ret.length >= 4) assembly { sel := mload(add(ret, 0x20)) }
    }

    // ---------------------------------------------------------------- Permit2 itself

    function test_permit2CodeHash_isTheMainnetOne() public view {
        assertEq(address(P2).codehash, P2_CODEHASH);
        assertEq(address(P2).code.length, 9152);
    }

    // ---------------------------------------------------------------- SignatureTransfer (permitTransferFrom)

    function test_sigTransfer_control_plainEOA_settles() public {
        (bool ok,) = _submit(3);
        assertTrue(ok);
        assertEq(p2Token.balanceOf(DEST), VALUE);
        assertTrue(P2.nonceBitmap(owner, 0) & 1 == 1, "nonce 0 consumed");
    }

    /// EIP-8151 rule alone, account still without code: Permit2 takes its ecrecover path and reverts InvalidSignature().
    /// Not a state a real migrated account can be in (its code is not empty), shown to separate the two paths.
    function test_sigTransfer_noCode_ecrecoverEmpty_reverts_InvalidSignature() public {
        _ecrecoverEmpty();
        (bool ok, bytes memory ret) = _submit(3);
        assertFalse(ok);
        assertEq(_selector(ret), bytes4(keccak256("InvalidSignature()")));
        assertEq(ret.length, 4);
        _assertNothingMoved(3);
    }

    /// An EIP-7702 delegated account whose delegate has no isValidSignature: the old ECDSA signature does not work with
    /// Permit2 even before any migration, because Permit2 asks the contract and does not run ecrecover. Revert data is empty.
    function test_sigTransfer_7702_delegateWithout1271_reverts_emptyData_noEcrecover() public {
        _delegateTo(NO_1271_DELEGATE);
        (bool ok, bytes memory ret) = _submit(3);
        assertFalse(ok);
        assertEq(ret.length, 0);
        _assertNothingMoved(3);
    }

    /// 7702 delegate with an ECDSA based isValidSignature: settles through ERC-1271, inside the delegate's ecrecover.
    function test_sigTransfer_7702_delegateWithEcdsa1271_settles() public {
        _delegateTo(address(delegate1271));
        (bool ok,) = _submit(3);
        assertTrue(ok);
        assertEq(p2Token.balanceOf(DEST), VALUE);
    }

    /// Migrated (modelled): same account, delegate with ECDSA based isValidSignature, ecrecover now empty. The delegate
    /// answers 0xffffffff and Permit2 reverts InvalidContractSignature(). This is the case that matters for the lockout.
    function test_sigTransfer_migrated_delegateWithEcdsa1271_reverts_InvalidContractSignature() public {
        _delegateTo(address(delegate1271));
        _ecrecoverEmpty();
        (bool ok, bytes memory ret) = _submit(3);
        assertFalse(ok);
        assertEq(_selector(ret), bytes4(keccak256("InvalidContractSignature()")));
        assertEq(ret.length, 4);
        _assertNothingMoved(3);
    }

    // ---------------------------------------------------------------- AllowanceTransfer (permit, then transferFrom)

    function test_allowance_control_plainEOA_settles() public {
        (bool ok,) = _submit(4);
        assertTrue(ok);
        assertEq(p2Token.balanceOf(DEST), VALUE);
        (, , uint48 nonce) = P2.allowance(owner, address(p2Token), address(p2Driver));
        assertEq(nonce, 1);
    }

    function test_allowance_noCode_ecrecoverEmpty_reverts_InvalidSignature() public {
        _ecrecoverEmpty();
        (bool ok, bytes memory ret) = _submit(4);
        assertFalse(ok);
        assertEq(_selector(ret), bytes4(keccak256("InvalidSignature()")));
        _assertNothingMoved(4);
    }

    function test_allowance_7702_delegateWithout1271_reverts_emptyData_noEcrecover() public {
        _delegateTo(NO_1271_DELEGATE);
        (bool ok, bytes memory ret) = _submit(4);
        assertFalse(ok);
        assertEq(ret.length, 0);
        _assertNothingMoved(4);
    }

    function test_allowance_7702_delegateWithEcdsa1271_settles() public {
        _delegateTo(address(delegate1271));
        (bool ok,) = _submit(4);
        assertTrue(ok);
        assertEq(p2Token.balanceOf(DEST), VALUE);
    }

    function test_allowance_migrated_delegateWithEcdsa1271_reverts_InvalidContractSignature() public {
        _delegateTo(address(delegate1271));
        _ecrecoverEmpty();
        (bool ok, bytes memory ret) = _submit(4);
        assertFalse(ok);
        assertEq(_selector(ret), bytes4(keccak256("InvalidContractSignature()")));
        _assertNothingMoved(4);
    }

    function _assertNothingMoved(uint256 family) internal view {
        assertEq(_moved(family), 0);
        if (family == 3) assertEq(P2.nonceBitmap(owner, 0), 0, "nonce not consumed");
        if (family == 4) {
            (uint160 amt,, uint48 nonce) = P2.allowance(owner, address(p2Token), address(p2Driver));
            assertEq(amt, 0);
            assertEq(nonce, 0);
        }
        if (family == 2) assertFalse(usdc.authorizationState(owner, NONCE_3009));
    }

    // ---------------------------------------------------------------- USDC style EIP-3009 (ERC-1271 only for accounts with code)

    function test_usdcStyle_control_plainEOA_settles() public {
        (bool ok,) = _submit(2);
        assertTrue(ok);
        assertEq(usdc.balanceOf(DEST), VALUE);
    }

    function test_usdcStyle_noCode_ecrecoverEmpty_reverts_ECRecover_text() public {
        _ecrecoverEmpty();
        (bool ok, bytes memory ret) = _submit(2);
        assertFalse(ok);
        assertEq(_errorString(ret), "ECRecover: invalid signature");
        _assertNothingMoved(2);
    }

    function test_usdcStyle_migrated_delegateWithEcdsa1271_reverts_FiatTokenV2_text() public {
        _delegateTo(address(delegate1271));
        _ecrecoverEmpty();
        (bool ok, bytes memory ret) = _submit(2);
        assertFalse(ok);
        assertEq(_errorString(ret), "FiatTokenV2: invalid signature");
        _assertNothingMoved(2);
    }

    // ---------------------------------------------------------------- healthy delegate (migrated, ERC-1271 over the new key)

    function test_healthyDelegate_newKeyHasNoCode_andOldSigIsRejectedByIt() public view {
        assertEq(vm.addr(NEW_KEY_PK).code.length, 0);
        assertEq(delegateNewKey.newKey(), vm.addr(NEW_KEY_PK));
        assertEq(delegateNewKey.isValidSignature(sUsdc.digest, _bytes(sUsdc)), bytes4(0xffffffff));
        assertEq(delegateNewKey.isValidSignature(nUsdc.digest, _bytes(nUsdc)), bytes4(0x1626ba7e));
    }

    /// Migrated (modelled) with the healthy delegate: the three ERC-1271 capable paths settle with the new key's
    /// signature, the two ECDSA only paths still revert with ECDSAInvalidSignature() (they never ask the account).
    function test_healthyDelegate_migrated_erc1271Paths_settle_ecdsaOnlyPaths_revert() public {
        for (uint256 f = 0; f < 5; f++) {
            uint256 snap = vm.snapshotState();
            _delegateTo(address(delegateNewKey));
            _ecrecoverEmpty();
            (bool ok, bytes memory ret) = _submit(f, true);
            if (f >= 2) {
                assertTrue(ok, _fname(f));
                assertEq(_moved(f), VALUE);
            } else {
                assertFalse(ok, _fname(f));
                assertEq(_selector(ret), ECDSA.ECDSAInvalidSignature.selector);
                assertEq(_moved(f), 0);
            }
            vm.revertToState(snap);
            vm.clearMockedCalls();
        }
    }

    /// The old key's signature does not pass the healthy delegate: once the delegate is right, a leaked old key cannot
    /// move funds through Permit2 or a USDC style token.
    function test_healthyDelegate_migrated_oldKeySig_reverts() public {
        _delegateTo(address(delegateNewKey));
        _ecrecoverEmpty();
        (bool ok, bytes memory ret) = _submit(3, false);
        assertFalse(ok);
        assertEq(_selector(ret), bytes4(keccak256("InvalidContractSignature()")));
        (ok, ret) = _submit(2, false);
        assertFalse(ok);
        assertEq(_errorString(ret), "FiatTokenV2: invalid signature");
    }

    function _errorString(bytes memory ret) internal pure returns (string memory s) {
        if (ret.length < 4 || _selector(ret) != 0x08c379a0) return "";
        bytes memory body = new bytes(ret.length - 4);
        for (uint256 i = 0; i < body.length; i++) body[i] = ret[i + 4];
        s = abi.decode(body, (string));
    }

    // ---------------------------------------------------------------- the matrix for the x402 4741 fixture

    string constant OBJ = "x402matrix";

    function _fname(uint256 f) internal pure returns (string memory) {
        return f == 0 ? "eip2612_permit" : f == 1 ? "eip3009_ecdsa_only" : f == 2 ? "eip3009_usdc_style" : f == 3 ? "permit2_signature_transfer" : "permit2_allowance_transfer";
    }

    function _errName(bytes memory ret) internal pure returns (string memory) {
        bytes4 s = _selector(ret);
        if (ret.length == 0) return "empty revert data";
        if (s == ECDSA.ECDSAInvalidSignature.selector) return "ECDSAInvalidSignature()";
        if (s == bytes4(keccak256("InvalidSignature()"))) return "InvalidSignature()";
        if (s == bytes4(keccak256("InvalidSigner()"))) return "InvalidSigner()";
        if (s == bytes4(keccak256("InvalidContractSignature()"))) return "InvalidContractSignature()";
        if (s == 0x08c379a0) return string.concat("Error(string): ", _errorString(ret));
        return "unknown";
    }

    /// 7 account states x 5 token families. Writes out/fixtures/x402-simulated.json. The assertions pin the cells the
    /// README quotes; the file has every cell.
    function test_zz_write_x402_matrix() public {
        vm.createDir("out/fixtures", true);
        string[7] memory vname = ["control_plain_eoa", "no_code_ecrecover_empty", "code_no1271_delegate_ecrecover_normal", "code_no1271_delegate_ecrecover_empty", "code_ecdsa1271_delegate_ecrecover_normal", "code_ecdsa1271_delegate_ecrecover_empty", "code_newkey1271_delegate_ecrecover_empty"];
        string memory all;
        for (uint256 v = 0; v < 7; v++) {
            for (uint256 f = 0; f < 5; f++) {
                uint256 snap = vm.snapshotState();
                if (v == 1) _ecrecoverEmpty();
                if (v == 2 || v == 3) _delegateTo(NO_1271_DELEGATE);
                if (v == 4 || v == 5) _delegateTo(address(delegate1271));
                if (v == 6) _delegateTo(address(delegateNewKey));
                if (v == 3 || v == 5 || v == 6) _ecrecoverEmpty();
                (bool ok, bytes memory ret) = _submit(f, v == 6);
                string memory key = string.concat(vname[v], "|", _fname(f));
                vm.serializeString(key, "state", vname[v]);
                vm.serializeString(key, "family", _fname(f));
                vm.serializeBool(key, "settled", ok);
                vm.serializeBytes(key, "revertData", ok ? bytes("") : ret);
                string memory one = vm.serializeString(key, "revertDecoded", ok ? "" : _errName(ret));
                all = vm.serializeString(OBJ, key, one);
                if (ok) assertEq(_moved(f), VALUE);
                else assertEq(_moved(f), 0);
                // cells the README quotes
                if (v == 5 && f == 2) assertEq(_errorString(ret), "FiatTokenV2: invalid signature");
                if (v == 5 && f == 3) assertEq(_selector(ret), bytes4(keccak256("InvalidContractSignature()")));
                if (v == 5 && (f == 0 || f == 1)) assertEq(_selector(ret), ECDSA.ECDSAInvalidSignature.selector);
                if (v == 6) assertEq(ok, f >= 2);
                vm.revertToState(snap);
                vm.clearMockedCalls();
            }
        }
        vm.writeJson(all, "out/fixtures/x402-simulated.json");
    }
}
