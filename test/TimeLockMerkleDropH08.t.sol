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

    TimeLockMerkleDropH08 private drop;
    address private alice;
    address payable private bob;

    event DropClaimed(
        uint8 indexed dropHour, uint256 indexed index, address indexed claimant, bytes32 leaf, uint64 claimedAt
    );

    function setUp() public {
        drop = new TimeLockMerkleDropH08();
        alice = makeAddr("alice");
        bob = payable(makeAddr("bob"));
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
        _assertUnused(0);
    }

    function testFuzz_DeploymentAtAnyTimestamp(uint256 timestamp) public {
        vm.warp(timestamp);
        TimeLockMerkleDropH08 deployed = new TimeLockMerkleDropH08{salt: bytes32(timestamp)}();
        assertEq(deployed.owner(), OWNER);
        assertEq(deployed.isWindowOpen(), timestamp >= OPEN && timestamp < END);
    }

    function testBeforeUnlockRejectsEvenValidProof() public {
        vm.warp(OPEN - 1);
        assertFalse(drop.isWindowOpen());
        assertTrue(drop.verifyLeaf(ROOT, new bytes32[](0)));
        vm.expectRevert(TimeLockMerkleDropH08.NotYetUnlocked.selector);
        drop.claim(1, ROOT, new bytes32[](0));
        vm.expectRevert(TimeLockMerkleDropH08.NotYetUnlocked.selector);
        drop.claim(1, bytes32(0), new bytes32[](0));
        _assertUnused(1);
    }

    function testClaimAtUnlockRecordsCallerAndEmitsEventWithoutPayout() public {
        _deposit(1 ether);
        vm.warp(OPEN);
        assertTrue(drop.isWindowOpen());

        vm.expectEmit(true, true, true, true, address(drop));
        emit DropClaimed(8, 0, alice, ROOT, OPEN);
        vm.prank(alice);
        drop.claim(0, ROOT, new bytes32[](0));

        _assertClaim(0, alice, OPEN);
        assertEq(drop.totalSupply(), 0);
        assertEq(address(drop).balance, 1 ether);
        assertEq(alice.balance, 0);
    }

    function testLastSecondAndExactExpiry() public {
        vm.warp(END - 1);
        assertTrue(drop.isWindowOpen());
        vm.prank(bob);
        drop.claim(type(uint256).max, ROOT, new bytes32[](0));
        _assertClaim(type(uint256).max, bob, END - 1);

        vm.warp(END);
        assertFalse(drop.isWindowOpen());
        assertTrue(drop.verifyLeaf(ROOT, new bytes32[](0)));
        vm.expectRevert(TimeLockMerkleDropH08.DropExpired.selector);
        drop.claim(2, ROOT, new bytes32[](0));
        vm.expectRevert(TimeLockMerkleDropH08.DropExpired.selector);
        drop.claim(type(uint256).max, bytes32(0), new bytes32[](0));
        _assertUnused(2);
        _assertClaim(type(uint256).max, bob, END - 1);
    }

    function testDuplicateTakesPrecedenceOverInvalidProofAndPreservesRecord() public {
        vm.warp(OPEN);
        vm.prank(alice);
        drop.claim(7, ROOT, new bytes32[](0));
        vm.warp(OPEN + 1);
        vm.startPrank(bob);
        vm.expectRevert(TimeLockMerkleDropH08.AlreadyClaimed.selector);
        drop.claim(7, ROOT, new bytes32[](0));
        vm.expectRevert(TimeLockMerkleDropH08.AlreadyClaimed.selector);
        drop.claim(7, bytes32(0), new bytes32[](0));
        vm.stopPrank();
        _assertClaim(7, alice, OPEN);
    }

    function testInvalidSiblingDoesNotConsumeIndex() public {
        vm.warp(OPEN);
        bytes32[] memory proof = new bytes32[](1);
        proof[0] = keccak256("unexpected sibling");
        assertFalse(drop.verifyLeaf(ROOT, proof));
        vm.expectRevert(TimeLockMerkleDropH08.InvalidProof.selector);
        drop.claim(3, ROOT, proof);
        _assertUnused(3);
        drop.claim(3, ROOT, new bytes32[](0));
        _assertClaim(3, address(this), OPEN);
    }

    function testFuzz_InvalidLeafWithEmptyProof(uint256 index, bytes32 leaf) public {
        vm.assume(leaf != ROOT);
        vm.warp(OPEN);
        assertFalse(drop.verifyLeaf(leaf, new bytes32[](0)));
        vm.expectRevert(TimeLockMerkleDropH08.InvalidProof.selector);
        drop.claim(index, leaf, new bytes32[](0));
        _assertUnused(index);
    }

    // The public root with no siblings is a valid input to the specified raw-leaf verifier.
    // It can be reused by different callers at every distinct index.
    function testPublicProofAcrossBitmapBoundary() public {
        vm.warp(OPEN);
        vm.prank(alice);
        drop.claim(255, ROOT, new bytes32[](0));
        _assertUnused(256);
        vm.prank(bob);
        drop.claim(256, ROOT, new bytes32[](0));
        _assertClaim(255, alice, OPEN);
        _assertClaim(256, bob, OPEN);
        _assertUnused(0);
        _assertUnused(511);
    }

    function testFuzz_InWindowIndependentBitsAndWords(uint256 index, uint64 offset) public {
        uint64 timestamp = OPEN + offset % (END - OPEN);
        vm.warp(timestamp);
        uint256 adjacentBit = index ^ 1;
        uint256 otherWord = index ^ 256;
        vm.prank(alice);
        drop.claim(index, ROOT, new bytes32[](0));
        _assertUnused(adjacentBit);
        _assertUnused(otherWord);

        vm.prank(bob);
        drop.claim(adjacentBit, ROOT, new bytes32[](0));
        drop.claim(otherWord, ROOT, new bytes32[](0));
        _assertClaim(index, alice, timestamp);
        _assertClaim(adjacentBit, bob, timestamp);
        _assertClaim(otherWord, address(this), timestamp);
        vm.expectRevert(TimeLockMerkleDropH08.AlreadyClaimed.selector);
        drop.claim(index, ROOT, new bytes32[](0));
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
        vm.deal(address(this), amount);
        (bool ok,) = address(drop).call{value: amount}("");
        assertTrue(ok);
    }

    function _assertUnused(uint256 index) private view {
        assertFalse(drop.isClaimed(index));
        (address claimant, bytes32 leaf, uint64 claimedAt) = drop.claimRecord(index);
        assertEq(claimant, address(0));
        assertEq(leaf, bytes32(0));
        assertEq(claimedAt, 0);
    }

    function _assertClaim(uint256 index, address expectedCaller, uint64 expectedTime) private view {
        assertTrue(drop.isClaimed(index));
        (address claimant, bytes32 leaf, uint64 claimedAt) = drop.claimRecord(index);
        assertEq(claimant, expectedCaller);
        assertEq(leaf, ROOT);
        assertEq(claimedAt, expectedTime);
    }
}
