// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Test} from "forge-std/Test.sol";
import {ECDSA} from "@openzeppelin/contracts/utils/cryptography/ECDSA.sol";
import {PermitToken, Auth3009Token, PullDriver} from "../src/LockoutTokens.sol";

/// Simulated mode. A legacy ECDSA key signs an EIP-2612 permit and an EIP-3009 authorization while its account is a
/// plain EOA. The signatures are then submitted (a) with no migration (control), (b) with the account delegated with
/// EIP-7702 (0xef0100, ECDSA still works), (c) after an EIP-7851 migration, as EIP-8151 defines the precompile for it:
/// ecrecover returns empty output for a recovered account whose code is 0xef0101.
///
/// What is simulated, plainly: revm cannot hold 0xef0101 code (vm.etch: "Unsupported Eip7702 version") and has no
/// EIP-8151, so (c) is modelled with vm.mockCall on the ecrecover precompile (address 1) for the exact inputs this test
/// submits. A real client applies the rule to every signature of that account. The devnet mode (scripts/devnet.mjs)
/// runs the same cases on a real client.
contract LockoutTest is Test {
    PermitToken permitToken;
    Auth3009Token authToken;
    PullDriver driver;

    uint256 constant OWNER_PK = 0xA11CE0000000000000000000000000000000000000000000000000000000BEEF;
    address owner;
    address constant DEST = address(0xBEEF);
    address constant DELEGATE = address(0xdeaDDeADDEaDdeaDdEAddEADDEAdDeadDEADDEaD);
    uint256 constant VALUE = 100 ether;
    uint256 constant DEADLINE = 4102444800; // 2100-01-01
    bytes32 constant NONCE_3009 = keccak256("ecrecover-lockout-harness/3009");

    uint8 pv; bytes32 pr; bytes32 ps; bytes32 pDigest;
    uint8 av; bytes32 ar; bytes32 as_; bytes32 aDigest;

    function setUp() public {
        owner = vm.addr(OWNER_PK);
        permitToken = new PermitToken();
        authToken = new Auth3009Token();
        driver = new PullDriver();
        permitToken.mint(owner, 1000 ether);
        authToken.mint(owner, 1000 ether);

        // Signed now, while the account is a plain EOA (before any migration).
        assertEq(owner.code.length, 0);
        pDigest = _permitDigest();
        (pv, pr, ps) = vm.sign(OWNER_PK, pDigest);
        aDigest = _authDigest();
        (av, ar, as_) = vm.sign(OWNER_PK, aDigest);
    }

    // ---------------------------------------------------------------- digests (EIP-712, built by hand, not by the token)

    function _permitDigest() internal view returns (bytes32) {
        bytes32 structHash = keccak256(
            abi.encode(
                keccak256("Permit(address owner,address spender,uint256 value,uint256 nonce,uint256 deadline)"),
                owner, address(driver), VALUE, permitToken.nonces(owner), DEADLINE
            )
        );
        return keccak256(abi.encodePacked("\x19\x01", permitToken.DOMAIN_SEPARATOR(), structHash));
    }

    function _authDigest() internal view returns (bytes32) {
        bytes32 structHash = keccak256(
            abi.encode(authToken.TRANSFER_WITH_AUTHORIZATION_TYPEHASH(), owner, DEST, VALUE, uint256(0), DEADLINE, NONCE_3009)
        );
        return keccak256(abi.encodePacked("\x19\x01", authToken.DOMAIN_SEPARATOR(), structHash));
    }

    // ---------------------------------------------------------------- submit helpers

    function _submitPermit() internal returns (uint256) {
        return driver.permitAndPull(permitToken, owner, VALUE, DEADLINE, pv, pr, ps, DEST);
    }

    function _submit3009() internal returns (uint256) {
        return driver.authorize3009(authToken, owner, DEST, VALUE, 0, DEADLINE, NONCE_3009, av, ar, as_);
    }

    /// EIP-7851 + EIP-8151 as seen by the token: ecrecover returns empty output for these signatures.
    function _migrated() internal {
        vm.mockCall(address(1), abi.encode(pDigest, uint256(pv), pr, ps), bytes(""));
        vm.mockCall(address(1), abi.encode(aDigest, uint256(av), ar, as_), bytes(""));
    }

    // Off chain check: scripts/offchain.mjs recovers the signer of the fixtures in plain JavaScript (no EVM, no chain
    // state), which is what a wallet, a relayer front end or an SDK does before submitting.

    // ---------------------------------------------------------------- control: plain EOA

    function test_control_plainEOA_permit_settles() public {
        assertEq(_submitPermit(), VALUE);
        assertEq(permitToken.nonces(owner), 1);
    }

    function test_control_plainEOA_3009_settles() public {
        assertEq(_submit3009(), VALUE);
        assertTrue(authToken.authorizationState(owner, NONCE_3009));
    }

    // ---------------------------------------------------------------- EIP-7702 delegation (0xef0100): ECDSA still works

    function test_7702_delegated_0xef0100_permit_and_3009_still_settle() public {
        vm.signAndAttachDelegation(DELEGATE, OWNER_PK);
        // the delegation applies with the next call; any call by the owner's key as tx.origin would do
        vm.prank(owner, owner);
        driver.permitAndPull(permitToken, owner, VALUE, DEADLINE, pv, pr, ps, DEST);
        bytes memory c = owner.code;
        assertEq(c.length, 23);
        assertEq(bytes3(c), bytes3(0xef0100));
        assertEq(_submit3009(), VALUE);
    }

    // ---------------------------------------------------------------- after the EIP-7851 migration (simulated EIP-8151)

    function test_afterMigration_permit_reverts_and_moves_nothing() public {
        _migrated();
        vm.expectRevert(ECDSA.ECDSAInvalidSignature.selector);
        _submitPermit();
        assertEq(permitToken.nonces(owner), 0);
        assertEq(permitToken.balanceOf(DEST), 0);
        assertEq(permitToken.balanceOf(owner), 1000 ether);
        assertEq(permitToken.allowance(owner, address(driver)), 0);
    }

    function test_afterMigration_3009_reverts_and_moves_nothing() public {
        _migrated();
        vm.expectRevert(ECDSA.ECDSAInvalidSignature.selector);
        _submit3009();
        assertFalse(authToken.authorizationState(owner, NONCE_3009));
        assertEq(authToken.balanceOf(DEST), 0);
        assertEq(authToken.balanceOf(owner), 1000 ether);
    }

    function test_afterMigration_precompile_answers_empty_for_the_submitted_signatures() public {
        (bool ok, bytes memory out) = address(1).staticcall(abi.encode(pDigest, uint256(pv), pr, ps));
        assertTrue(ok);
        assertEq(abi.decode(out, (address)), owner, "before the simulated migration the precompile names the owner");
        _migrated();
        (ok, out) = address(1).staticcall(abi.encode(pDigest, uint256(pv), pr, ps));
        assertTrue(ok);
        assertEq(out.length, 0, "after it, empty output");
    }

    // ---------------------------------------------------------------- fixtures for the off chain check (scripts/offchain.mjs)

    function test_zz_write_fixtures() public {
        vm.createDir("out/fixtures", true);
        string memory j = string.concat(
            '{"mode":"simulated","chainId":', vm.toString(block.chainid),
            ',"owner":"', vm.toString(owner), '"',
            ',"permit":{"token":"', vm.toString(address(permitToken)), '","name":"Permit Token","version":"1","spender":"',
            vm.toString(address(driver)), '","value":"', vm.toString(VALUE), '","nonce":"0","deadline":"', vm.toString(DEADLINE),
            '","signature":"', vm.toString(abi.encodePacked(pr, ps, pv)), '"}',
            ',"auth":{"token":"', vm.toString(address(authToken)), '","name":"Auth Token","version":"1","to":"', vm.toString(DEST),
            '","value":"', vm.toString(VALUE), '","validAfter":"0","validBefore":"', vm.toString(DEADLINE),
            '","nonce":"', vm.toString(NONCE_3009), '","signature":"', vm.toString(abi.encodePacked(ar, as_, av)), '"}}'
        );
        vm.writeFile("out/fixtures/simulated.json", j);
    }
}
