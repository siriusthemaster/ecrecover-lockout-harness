// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {Ledger, MockVouchPrecompile, RestrictedAccount, RestrictedEcRecover} from "../src/VouchMocks.sol";

/// @notice VOUCH precompile variant (EIP-8151 as changed by ethereum/EIPs PR 12949) next to the TSTORE vouch.
/// Local Solidity model: the mock is etched at 0x12 and the recovery check is a model of ecRecover under EIP-8151.
contract VouchPrecompileTest is Test {
    Ledger ledger;
    RestrictedAccount account;
    RestrictedEcRecover checker;
    uint256 constant KEY = 0xA11CE;
    bytes32 hash;
    uint8 v;
    bytes32 r;
    bytes32 s;
    bytes input;

    function setUp() public {
        ledger = new Ledger();
        account = new RestrictedAccount(ledger);
        checker = new RestrictedEcRecover(ledger);
        vm.etch(address(0x12), address(new MockVouchPrecompile(ledger)).code);
        // the mock reads its immutable ledger from its own code; etching keeps the immutable, and the etched
        // address is not 0x12's creator, so check the ledger address survived
        hash = keccak256("withdrawal");
        (v, r, s) = vm.sign(KEY, hash);
        input = abi.encodePacked(hash, bytes32(uint256(v)), r, s);
        // the signing address is restricted: it holds regular contract code, which fails the EIP-8151 code
        // check just like 0xef0101 (revm refuses to etch an 0xef01 indicator). The same code lets it vouch.
        _restrictedSigner();
    }

    function _restrictedSigner() internal returns (address a) {
        a = vm.addr(KEY);
        vm.etch(a, address(account).code);
    }

    function _pre(bytes32 h, uint8 vv, bytes32 rr, bytes32 ss) internal view returns (address) {
        return checker.recover(h, vv, rr, ss, true);
    }

    function _ts(bytes32 h, uint8 vv, bytes32 rr, bytes32 ss) internal view returns (address) {
        return checker.recover(h, vv, rr, ss, false);
    }

    function test_mockLedgerIsTheTestLedger() public view {
        assertEq(address(MockVouchPrecompile(address(0x12)).ledger()), address(ledger));
    }

    function test_restrictedAccountWithoutVouch_returnsEmpty() public view {
        assertEq(_pre(hash, v, r, s), address(0));
        assertEq(_ts(hash, v, r, s), address(0));
    }

    function test_call_vouchesForTheCaller() public {
        address a = _restrictedSigner();
        vm.prank(a);
        RestrictedAccount(a).vouchPrecompile(input);
        assertEq(_pre(hash, v, r, s), a);
    }

    function test_call_vouchIsBoundToTheExactInput() public {
        address a = _restrictedSigner();
        vm.prank(a);
        RestrictedAccount(a).vouchPrecompile(input);
        bytes32 other = keccak256("permit");
        (uint8 v2, bytes32 r2, bytes32 s2) = vm.sign(KEY, other);
        assertEq(_pre(other, v2, r2, s2), address(0));
    }

    function test_staticcall_halts() public {
        address a = _restrictedSigner();
        vm.prank(a);
        (bool ok,) = address(0x12).staticcall(input);
        assertFalse(ok, "VOUCH in a static context must halt");
        assertEq(_pre(hash, v, r, s), address(0));
    }

    function test_delegatecall_vouchesNothing() public {
        address a = _restrictedSigner();
        vm.prank(a);
        bool ok = RestrictedAccount(a).vouchDelegatecall(input);
        assertTrue(ok, "returns empty, does not halt");
        assertEq(_pre(hash, v, r, s), address(0));
        assertFalse(ledger.precompile(a, ledger.signatureKey(hash, v, r, s)));
        assertFalse(ledger.precompile(address(this), ledger.signatureKey(hash, v, r, s)));
    }

    function test_callcode_vouchesNothing() public {
        address a = _restrictedSigner();
        vm.prank(a);
        bool ok = RestrictedAccount(a).vouchCallcode(input);
        assertTrue(ok, "returns empty, does not halt");
        assertEq(_pre(hash, v, r, s), address(0));
        assertFalse(ledger.precompile(a, ledger.signatureKey(hash, v, r, s)));
    }

    function test_revert_undoesTheVouch() public {
        address a = _restrictedSigner();
        vm.prank(a);
        try RestrictedAccount(a).vouchThenRevert(input) {
            fail();
        } catch {}
        assertEq(_pre(hash, v, r, s), address(0));
    }

    function test_acrossFrames_precompileVouchLasts_tstoreVouchClears() public {
        address a = _restrictedSigner();
        vm.startPrank(a);
        RestrictedAccount(a).vouchPrecompile(input);
        RestrictedAccount(a).vouchTstore(hash, v, r, s);
        vm.stopPrank();
        assertEq(_pre(hash, v, r, s), a, "precompile vouch in the same frame");
        assertEq(_ts(hash, v, r, s), a, "TSTORE vouch in the same frame");
        ledger.nextFrame(); // EIP-8141 frame boundary
        assertEq(_pre(hash, v, r, s), a, "VOUCH lasts the whole transaction, across frames");
        assertEq(_ts(hash, v, r, s), address(0), "TSTORE vouch is cleared between frames");
    }

    function test_vouchByAnotherCaller_doesNotVouchForTheSigner() public {
        account.vouchPrecompile(input); // caller is the RestrictedAccount contract, not the signer
        assertEq(_pre(hash, v, r, s), address(0));
    }
}
