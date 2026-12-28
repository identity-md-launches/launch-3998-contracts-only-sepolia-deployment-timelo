// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {TimeLockMerkleDropH08} from "../src/TimeLockMerkleDropH08.sol";

contract SweepReceiver {
    bytes4 public nestedError;

    receive() external payable {
        TimeLockMerkleDropH08 vault = TimeLockMerkleDropH08(payable(msg.sender));
        try vault.sweepAfterExpiry(payable(address(this))) {}
        catch (bytes memory reason) {
            nestedError = bytes4(reason);
        }
    }
}

contract TimeLockMerkleDropH08Test is Test {
    uint64 private constant OPEN = 1798678800;
    uint64 private constant END = 1798765200;
    bytes32 private constant ROOT = 0xe1796a0d78a1800f14c2650328d2be5360a8870568778713b231db3f0b2aab44;
    address private constant OWNER = 0x293a101C65A367263141E0F354f1c6fCD190CEf3;
    uint256 private constant SEATS = 8;

    // The contract as it launches, with the real root. No leaf of that tree is in this repository.
    TimeLockMerkleDropH08 private drop;
    // The same compiled runtime with only the root constant replaced by `treeRoot`, the root of
    // the eight-leaf sorted-pair tree below, so that genuine proofs can be exercised.
    TimeLockMerkleDropH08 private seated;
    address private alice;
    address payable private bob;

    bytes32[8] private leaves;
    bytes32[4] private pairs;
    bytes32[2] private quads;
    bytes32 private treeRoot;

    event DropClaimed(
        uint8 indexed dropHour, uint256 indexed index, address indexed claimant, bytes32 leaf, uint64 claimedAt
    );

    function setUp() public {
        drop = new TimeLockMerkleDropH08();
        alice = makeAddr("alice");
        bob = payable(makeAddr("bob"));

        for (uint256 i; i < SEATS; ++i) {
            leaves[i] = keccak256(bytes.concat(keccak256(abi.encode(i, address(uint160(0xA11CE0 + i))))));
        }
        for (uint256 i; i < 4; ++i) {
            pairs[i] = _hashPair(leaves[2 * i], leaves[2 * i + 1]);
        }
        quads[0] = _hashPair(pairs[0], pairs[1]);
        quads[1] = _hashPair(pairs[2], pairs[3]);
        treeRoot = _hashPair(quads[0], quads[1]);

        seated = new TimeLockMerkleDropH08();
        bytes memory original = address(seated).code;
        (bytes memory swapped, uint256 swaps) = _replaceWord(original, ROOT, treeRoot);
        assertGt(swaps, 0);
        vm.etch(address(seated), swapped);
    }

    function testLaunchParameters() public view {
        assertEq(drop.symbol(), "TLMD08");
        assertEq(drop.totalSupply(), 0);
        assertEq(drop.DROP_HOUR(), 8);
        assertEq(drop.UNLOCK_AT(), OPEN);
        assertEq(drop.EXPIRES_AT(), END);
        assertEq(drop.EXPIRES_AT() - drop.UNLOCK_AT(), 1 days);
        assertEq(drop.MERKLE_ROOT(), ROOT);
        assertEq(drop.owner(), OWNER);
        assertNotEq(drop.owner(), address(this));
        _assertUnused(drop, 0);
    }

    // The test vault is the launch runtime with nothing but the root constant changed.
    function testSeatedRuntimeDiffersOnlyInRoot() public view {
        assertEq(seated.MERKLE_ROOT(), treeRoot);
        (bytes memory restored, uint256 swaps) = _replaceWord(address(seated).code, treeRoot, ROOT);
        assertGt(swaps, 0);
        assertEq(keccak256(restored), keccak256(address(drop).code));
        assertEq(seated.UNLOCK_AT(), OPEN);
        assertEq(seated.EXPIRES_AT(), END);
        assertEq(seated.owner(), OWNER);
        for (uint256 i; i < SEATS; ++i) {
            assertTrue(seated.verifyLeaf(leaves[i], _proof(i)));
            assertFalse(drop.verifyLeaf(leaves[i], _proof(i)));
        }
    }

    function testFuzz_DeploymentAtAnyTimestamp(uint256 timestamp) public {
        vm.warp(timestamp);
        TimeLockMerkleDropH08 deployed = new TimeLockMerkleDropH08{salt: bytes32(timestamp)}();
        assertEq(deployed.owner(), OWNER);
        assertEq(deployed.isWindowOpen(), timestamp >= OPEN && timestamp < END);
    }

    function testBeforeUnlockRejectsEvenValidProof() public {
        vm.warp(OPEN - 1);
        assertFalse(seated.isWindowOpen());
        assertTrue(seated.verifyLeaf(leaves[1], _proof(1)));
        vm.expectRevert(TimeLockMerkleDropH08.NotYetUnlocked.selector);
        seated.claim(1, leaves[1], _proof(1));
        vm.expectRevert(TimeLockMerkleDropH08.NotYetUnlocked.selector);
        seated.claim(1, bytes32(0), new bytes32[](0));
        vm.expectRevert(TimeLockMerkleDropH08.NotYetUnlocked.selector);
        drop.claim(1, ROOT, new bytes32[](0));
        _assertUnused(seated, 1);
        _assertUnused(drop, 1);
    }

    function testClaimAtUnlockRecordsCallerAndEmitsEventWithoutPayout() public {
        _deposit(seated, 1 ether);
        vm.warp(OPEN);
        assertTrue(seated.isWindowOpen());

        vm.expectEmit(true, true, true, true, address(seated));
        emit DropClaimed(8, 0, alice, leaves[0], OPEN);
        vm.prank(alice);
        seated.claim(0, leaves[0], _proof(0));

        _assertClaim(0, alice, leaves[0], OPEN);
        assertEq(seated.totalSupply(), 0);
        assertEq(address(seated).balance, 1 ether);
        assertEq(alice.balance, 0);
    }

    function testLastSecondAndExactExpiry() public {
        vm.warp(END - 1);
        assertTrue(seated.isWindowOpen());
        vm.prank(bob);
        seated.claim(type(uint256).max, leaves[7], _proof(7));
        _assertClaim(type(uint256).max, bob, leaves[7], END - 1);

        vm.warp(END);
        assertFalse(seated.isWindowOpen());
        assertTrue(seated.verifyLeaf(leaves[2], _proof(2)));
        vm.expectRevert(TimeLockMerkleDropH08.DropExpired.selector);
        seated.claim(2, leaves[2], _proof(2));
        vm.expectRevert(TimeLockMerkleDropH08.DropExpired.selector);
        seated.claim(type(uint256).max, bytes32(0), new bytes32[](0));
        vm.expectRevert(TimeLockMerkleDropH08.DropExpired.selector);
        drop.claim(2, ROOT, new bytes32[](0));
        _assertUnused(seated, 2);
        _assertClaim(type(uint256).max, bob, leaves[7], END - 1);
    }

    function testDuplicateTakesPrecedenceOverInvalidProofAndPreservesRecord() public {
        vm.warp(OPEN);
        vm.prank(alice);
        seated.claim(7, leaves[7], _proof(7));
        vm.warp(OPEN + 1);
        vm.startPrank(bob);
        vm.expectRevert(TimeLockMerkleDropH08.AlreadyClaimed.selector);
        seated.claim(7, leaves[7], _proof(7));
        vm.expectRevert(TimeLockMerkleDropH08.AlreadyClaimed.selector);
        seated.claim(7, leaves[6], _proof(6));
        vm.expectRevert(TimeLockMerkleDropH08.AlreadyClaimed.selector);
        seated.claim(7, bytes32(0), new bytes32[](0));
        vm.stopPrank();
        _assertClaim(7, alice, leaves[7], OPEN);
    }

    function testInvalidSiblingDoesNotConsumeIndex() public {
        vm.warp(OPEN);
        bytes32[] memory proof = _proof(3);
        proof[1] = keccak256("unexpected sibling");
        assertFalse(seated.verifyLeaf(leaves[3], proof));
        vm.expectRevert(TimeLockMerkleDropH08.InvalidProof.selector);
        seated.claim(3, leaves[3], proof);
        // Another seat's proof does not carry this leaf either.
        vm.expectRevert(TimeLockMerkleDropH08.InvalidProof.selector);
        seated.claim(3, leaves[3], _proof(4));
        _assertUnused(seated, 3);
        seated.claim(3, leaves[3], _proof(3));
        _assertClaim(3, address(this), leaves[3], OPEN);
    }

    // The root is public. With no siblings it satisfies the raw verifier, and must not be a ticket.
    function testPublicRootWithEmptyProofIsNotATicket() public {
        vm.warp(OPEN);
        bytes32[] memory none = new bytes32[](0);
        assertTrue(drop.verifyLeaf(ROOT, none));
        assertTrue(seated.verifyLeaf(treeRoot, none));
        for (uint256 i; i <= SEATS; ++i) {
            uint256 index = i == SEATS ? type(uint256).max : i;
            vm.startPrank(alice);
            vm.expectRevert(TimeLockMerkleDropH08.InvalidProof.selector);
            drop.claim(index, ROOT, none);
            vm.expectRevert(TimeLockMerkleDropH08.InvalidProof.selector);
            seated.claim(index, treeRoot, none);
            vm.stopPrank();
            _assertUnused(drop, index);
            _assertUnused(seated, index);
        }
        // The seats stay free for their holders.
        for (uint256 i; i < SEATS; ++i) {
            address holder = address(uint160(0xA11CE0 + i));
            vm.prank(holder);
            seated.claim(i, leaves[i], _proof(i));
            _assertClaim(i, holder, leaves[i], OPEN);
        }
    }

    function testFuzz_EmptyProofNeverClaims(uint256 index, bytes32 leaf, bool useRoot) public {
        if (useRoot) leaf = ROOT;
        vm.warp(OPEN);
        bytes32[] memory none = new bytes32[](0);
        assertEq(drop.verifyLeaf(leaf, none), leaf == ROOT);
        vm.expectRevert(TimeLockMerkleDropH08.InvalidProof.selector);
        drop.claim(index, leaf, none);
        _assertUnused(drop, index);
    }

    function testFuzz_ForgedProofIsRejected(uint256 index, bytes32 leaf, bytes32[] memory proof) public {
        vm.warp(OPEN);
        assertEq(drop.verifyLeaf(leaf, proof), proof.length == 0 && leaf == ROOT);
        vm.expectRevert(TimeLockMerkleDropH08.InvalidProof.selector);
        drop.claim(index, leaf, proof);
        _assertUnused(drop, index);
    }

    function testFuzz_TruncatedOrExtendedProofIsRejected(uint256 index, uint8 seat, bytes32 extra) public {
        seat = seat % uint8(SEATS);
        vm.warp(OPEN);
        bytes32[] memory full = _proof(seat);

        bytes32[] memory shorter = new bytes32[](2);
        shorter[0] = full[0];
        shorter[1] = full[1];
        vm.expectRevert(TimeLockMerkleDropH08.InvalidProof.selector);
        seated.claim(index, leaves[seat], shorter);

        bytes32[] memory longer = new bytes32[](4);
        longer[0] = full[0];
        longer[1] = full[1];
        longer[2] = full[2];
        longer[3] = extra;
        vm.expectRevert(TimeLockMerkleDropH08.InvalidProof.selector);
        seated.claim(index, leaves[seat], longer);
        _assertUnused(seated, index);
    }

    // Documented limits of the raw-leaf interface, which the contract cannot close without the
    // leaf encoding and depth of the real tree: a pair that verifies is bound to neither the index
    // nor the caller, and an interior node verifies with the upper part of a published proof.
    function testDocumentedLimit_ValidPairIsReusableAcrossIndexesAndCallers() public {
        vm.warp(OPEN);
        vm.prank(alice);
        seated.claim(255, leaves[5], _proof(5));
        _assertUnused(seated, 256);
        vm.prank(bob);
        seated.claim(256, leaves[5], _proof(5));
        _assertClaim(255, alice, leaves[5], OPEN);
        _assertClaim(256, bob, leaves[5], OPEN);
        _assertUnused(seated, 0);
        _assertUnused(seated, 511);

        bytes32[] memory upper = new bytes32[](1);
        upper[0] = quads[1];
        vm.prank(bob);
        seated.claim(6, quads[0], upper);
        _assertClaim(6, bob, quads[0], OPEN);
    }

    function testFuzz_InWindowIndependentBitsAndWords(uint256 index, uint64 offset, uint8 seat) public {
        seat = seat % uint8(SEATS);
        uint64 timestamp = OPEN + offset % (END - OPEN);
        vm.warp(timestamp);
        uint256 adjacentBit = index ^ 1;
        uint256 otherWord = index ^ 256;
        bytes32 leaf = leaves[seat];
        bytes32[] memory proof = _proof(seat);
        vm.prank(alice);
        seated.claim(index, leaf, proof);
        _assertUnused(seated, adjacentBit);
        _assertUnused(seated, otherWord);

        vm.prank(bob);
        seated.claim(adjacentBit, leaf, proof);
        seated.claim(otherWord, leaf, proof);
        _assertClaim(index, alice, leaf, timestamp);
        _assertClaim(adjacentBit, bob, leaf, timestamp);
        _assertClaim(otherWord, address(this), leaf, timestamp);
        vm.expectRevert(TimeLockMerkleDropH08.AlreadyClaimed.selector);
        seated.claim(index, leaf, proof);
    }

    function testFuzz_ClaimGatedByTime(uint256 index, uint64 timestamp, uint8 seat) public {
        seat = seat % uint8(SEATS);
        vm.warp(timestamp);
        if (timestamp < OPEN) {
            vm.expectRevert(TimeLockMerkleDropH08.NotYetUnlocked.selector);
        } else if (timestamp >= END) {
            vm.expectRevert(TimeLockMerkleDropH08.DropExpired.selector);
        }
        seated.claim(index, leaves[seat], _proof(seat));
        assertEq(seated.isClaimed(index), timestamp >= OPEN && timestamp < END);
        assertEq(seated.isWindowOpen(), timestamp >= OPEN && timestamp < END);
    }

    function testSweepOnlyByOwnerStartingAtExpiry() public {
        _deposit(2 ether);
        vm.warp(OPEN - 1);
        vm.prank(OWNER);
        vm.expectRevert(TimeLockMerkleDropH08.DropNotExpired.selector);
        drop.sweepAfterExpiry(bob);

        vm.warp(END - 1);
        vm.prank(OWNER);
        vm.expectRevert(TimeLockMerkleDropH08.DropNotExpired.selector);
        drop.sweepAfterExpiry(bob);

        vm.warp(END);
        // Even the deployer has no sweep authority.
        vm.expectRevert(TimeLockMerkleDropH08.NotOwner.selector);
        drop.sweepAfterExpiry(bob);
        assertEq(address(drop).balance, 2 ether);
        assertEq(bob.balance, 0);

        vm.expectEmit(true, false, false, true, address(drop));
        emit TimeLockMerkleDropH08.Swept(bob, 2 ether);
        vm.prank(OWNER);
        drop.sweepAfterExpiry(bob);
        assertEq(address(drop).balance, 0);
        assertEq(bob.balance, 2 ether);
    }

    function testEmptySweepSkipsExternalCall() public {
        vm.warp(END);
        vm.prank(OWNER);
        drop.sweepAfterExpiry(payable(address(this)));
        assertEq(address(drop).balance, 0);
    }

    function testSweepFailureRetainsFundsAndOwnerCanRetry() public {
        _deposit(1 ether);
        vm.warp(END + 1);
        vm.startPrank(OWNER);
        vm.expectRevert(TimeLockMerkleDropH08.InvalidRecipient.selector);
        drop.sweepAfterExpiry(payable(address(0)));
        vm.expectRevert(TimeLockMerkleDropH08.InvalidRecipient.selector);
        drop.sweepAfterExpiry(payable(address(drop)));
        // This test contract has no payable receiver.
        vm.expectRevert(TimeLockMerkleDropH08.SweepFailed.selector);
        drop.sweepAfterExpiry(payable(address(this)));
        assertEq(address(drop).balance, 1 ether);
        drop.sweepAfterExpiry(bob);
        vm.stopPrank();
        assertEq(address(drop).balance, 0);
        assertEq(bob.balance, 1 ether);
    }

    function testSweepRejectsReentrantCall() public {
        SweepReceiver receiver = new SweepReceiver();
        _deposit(1 ether);
        vm.warp(END);
        vm.prank(OWNER);
        drop.sweepAfterExpiry(payable(address(receiver)));
        assertEq(receiver.nestedError(), ReentrancyGuard.ReentrancyGuardReentrantCall.selector);
        assertEq(address(receiver).balance, 1 ether);
        assertEq(address(drop).balance, 0);
    }

    function testFuzz_SweepLaterDeposits(uint96 first, uint96 second) public {
        vm.warp(END + 1);
        _deposit(first);
        vm.prank(OWNER);
        drop.sweepAfterExpiry(bob);
        assertEq(bob.balance, first);
        assertEq(address(drop).balance, 0);

        _deposit(second);
        vm.prank(OWNER);
        drop.sweepAfterExpiry(bob);
        assertEq(bob.balance, uint256(first) + second);
        assertEq(address(drop).balance, 0);
    }

    function _deposit(uint256 amount) private {
        _deposit(drop, amount);
    }

    function _deposit(TimeLockMerkleDropH08 vault, uint256 amount) private {
        vm.deal(address(this), amount);
        (bool ok,) = address(vault).call{value: amount}("");
        assertTrue(ok);
    }

    function _hashPair(bytes32 a, bytes32 b) private pure returns (bytes32) {
        return a < b ? keccak256(abi.encode(a, b)) : keccak256(abi.encode(b, a));
    }

    function _proof(uint256 seat) private view returns (bytes32[] memory proof) {
        proof = new bytes32[](3);
        proof[0] = leaves[seat ^ 1];
        proof[1] = pairs[(seat >> 1) ^ 1];
        proof[2] = quads[(seat >> 2) ^ 1];
    }

    /// Returns a copy of `code` with every occurrence of the 32-byte word `from` replaced by `to`.
    function _replaceWord(bytes memory code, bytes32 from, bytes32 to)
        private
        pure
        returns (bytes memory out, uint256 swaps)
    {
        out = bytes.concat(code);
        for (uint256 i; i + 32 <= out.length; ++i) {
            bytes32 word;
            assembly ("memory-safe") {
                word := mload(add(add(out, 32), i))
            }
            if (word == from) {
                assembly ("memory-safe") {
                    mstore(add(add(out, 32), i), to)
                }
                ++swaps;
            }
        }
    }

    function _assertUnused(TimeLockMerkleDropH08 vault, uint256 index) private view {
        assertFalse(vault.isClaimed(index));
        (address claimant, bytes32 leaf, uint64 claimedAt) = vault.claimRecord(index);
        assertEq(claimant, address(0));
        assertEq(leaf, bytes32(0));
        assertEq(claimedAt, 0);
    }

    function _assertClaim(uint256 index, address expectedCaller, bytes32 expectedLeaf, uint64 expectedTime)
        private
        view
    {
        assertTrue(seated.isClaimed(index));
        (address claimant, bytes32 leaf, uint64 claimedAt) = seated.claimRecord(index);
        assertEq(claimant, expectedCaller);
        assertEq(leaf, expectedLeaf);
        assertEq(claimedAt, expectedTime);
    }
}
