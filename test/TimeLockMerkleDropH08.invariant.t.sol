// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {TimeLockMerkleDropH08 as Drop} from "../src/TimeLockMerkleDropH08.sol";
import {SeatedDrop} from "./SeatedDrop.sol";

uint256 constant OPEN = 1798678800;
uint256 constant END = OPEN + 1 days;
address constant OWNER = 0x293a101C65A367263141E0F354f1c6fCD190CEf3;

// A small domain forces collisions, including same-bit positions in different words.
function claimIndices() pure returns (uint256[8] memory) {
    return [uint256(0), 1, 254, 255, 256, 257, 511, type(uint256).max];
}

contract DropHandler is SeatedDrop {
    struct FirstClaim {
        address claimant;
        uint256 timestamp;
        bytes32 leaf;
    }

    Drop private immutable drop;
    address[2] public actors;
    mapping(uint256 => FirstClaim) public firstClaims;
    mapping(address => uint256) public expectedBalance;
    uint256 public deposited;
    uint256 public swept;
    bool public unexpectedResult;

    constructor(Drop vault) {
        drop = vault;
        actors = [makeAddr("donor A"), makeAddr("donor B")];
        for (uint256 i; i < actors.length; ++i) {
            vm.deal(actors[i], 100 ether);
            expectedBalance[actors[i]] = 100 ether;
        }
    }

    // Always move forward, stopping at each boundary so calls can interleave there.
    function advance(uint256 secondsSeed) external {
        uint256 next = block.timestamp + bound(secondsSeed, 1, 12 hours);
        if (block.timestamp < OPEN) next = OPEN;
        else if (block.timestamp < END - 1 && next >= END) next = END - 1;
        else if (block.timestamp == END - 1) next = END;
        vm.warp(next);
    }

    function deposit(bool second, uint256 amountSeed) external {
        address donor = actors[second ? 1 : 0];
        uint256 amount = bound(amountSeed, 0, expectedBalance[donor]);
        vm.prank(donor);
        (bool ok,) = address(drop).call{value: amount}("");
        if (!ok) unexpectedResult = true;
        expectedBalance[donor] -= amount;
        deposited += amount;
    }

    function claim(bool second, uint256 indexSeed, uint256 seatSeed, uint256 kindSeed) external {
        address caller = actors[second ? 1 : 0];
        uint256[8] memory indices = claimIndices();
        uint256 index = indices[bound(indexSeed, 0, indices.length - 1)];
        // Half of the claims carry a genuine proof, the others one of four invalid ones.
        uint256 kind = bound(kindSeed, 0, 7);
        bool valid = kind > 3;
        (bytes32 leaf, bytes32[] memory proof) = _claimInput(bound(seatSeed, 0, SEATS - 1), kind);

        bytes4 expectedError;
        if (block.timestamp < OPEN) expectedError = Drop.NotYetUnlocked.selector;
        else if (block.timestamp >= END) expectedError = Drop.DropExpired.selector;
        else if (firstClaims[index].claimant != address(0)) expectedError = Drop.AlreadyClaimed.selector;
        else if (!valid) expectedError = Drop.InvalidProof.selector;

        _checkCall(caller, abi.encodeCall(drop.claim, (index, leaf, proof)), expectedError);
        if (expectedError == 0) firstClaims[index] = FirstClaim(caller, block.timestamp, leaf);
    }

    function _claimInput(uint256 seat, uint256 kind) private pure returns (bytes32 leaf, bytes32[] memory proof) {
        // The public root, which the raw verifier accepts without siblings.
        if (kind == 0) return (_treeRoot(), new bytes32[](0));
        leaf = _leaf(seat);
        bytes32[] memory full = _proof(seat);
        if (kind == 1) {
            full[seat % 3] = ~full[seat % 3];
            return (leaf, full);
        }
        if (kind > 3) return (leaf, full);
        // Truncated by one sibling, or extended by a zero one.
        proof = new bytes32[](kind == 2 ? 2 : 4);
        for (uint256 i; i < proof.length && i < full.length; ++i) {
            proof[i] = full[i];
        }
    }

    function sweep(bool byOwner, bool second, bool rejectPayment) external {
        address actor = actors[second ? 1 : 0];
        // The handler has no payable receiver. A funded payment to it must fail.
        address payable recipient = payable(rejectPayment ? address(this) : actor);
        uint256 amount = deposited - swept;
        bytes4 expectedError;
        if (!byOwner) expectedError = Drop.NotOwner.selector;
        else if (block.timestamp < END) expectedError = Drop.DropNotExpired.selector;
        else if (rejectPayment && amount != 0) expectedError = Drop.SweepFailed.selector;

        _checkCall(byOwner ? OWNER : actor, abi.encodeCall(drop.sweepAfterExpiry, (recipient)), expectedError);
        if (expectedError == 0) {
            expectedBalance[recipient] += amount;
            swept += amount;
        }
    }

    // Record mismatches persistently. Foundry can discard a reverting handler call.
    function _checkCall(address caller, bytes memory data, bytes4 expectedError) private {
        vm.prank(caller);
        (bool ok, bytes memory result) = address(drop).call(data);
        if (expectedError == 0) {
            if (!ok) unexpectedResult = true;
        } else if (ok || result.length != 4 || bytes4(result) != expectedError) {
            unexpectedResult = true;
        }
    }
}

/// forge-config: default.invariant.runs = 256
/// forge-config: default.invariant.depth = 64
contract TimeLockMerkleDropH08InvariantTest is SeatedDrop {
    Drop private drop;
    DropHandler private handler;

    function setUp() public {
        vm.warp(OPEN - 1);
        drop = _deploySeated();
        handler = new DropHandler(drop);
        targetContract(address(handler));
    }

    function invariant_onlyAuthorizedSweepsMoveDepositedEth() public view {
        assertFalse(handler.unexpectedResult(), "unexpected call result or revert selector");
        assertEq(drop.owner(), OWNER);
        assertEq(drop.totalSupply(), 0);
        if (block.timestamp < END) assertEq(handler.swept(), 0);
        assertEq(address(drop).balance + handler.swept(), handler.deposited());
        for (uint256 i; i < 2; ++i) {
            address actor = handler.actors(i);
            assertEq(actor.balance, handler.expectedBalance(actor), "incorrect sender or recipient balance");
        }
    }

    function invariant_bitmapAndRecordsReflectOnlyFirstValidClaims() public view {
        assertFalse(handler.unexpectedResult(), "unexpected call result or revert selector");
        assertEq(drop.isWindowOpen(), block.timestamp >= OPEN && block.timestamp < END);
        uint256[8] memory indices = claimIndices();
        for (uint256 i; i < indices.length; ++i) {
            uint256 index = indices[i];
            (address first, uint256 timestamp, bytes32 firstLeaf) = handler.firstClaims(index);
            (address claimant, bytes32 leaf, uint64 claimedAt) = drop.claimRecord(index);
            bool claimed = first != address(0);
            assertEq(drop.isClaimed(index), claimed);
            assertEq(claimant, first);
            assertEq(leaf, firstLeaf);
            assertEq(claimedAt, timestamp);
        }
    }

    // Even after failed payments or new deposits, the owner can recover the full remainder.
    function afterInvariant() public {
        if (vm.getBlockTimestamp() < END) vm.warp(END);
        handler.sweep(true, false, false);
        assertEq(address(drop).balance, 0);
        invariant_onlyAuthorizedSweepsMoveDepositedEth();
        invariant_bitmapAndRecordsReflectOnlyFirstValidClaims();
    }
}
