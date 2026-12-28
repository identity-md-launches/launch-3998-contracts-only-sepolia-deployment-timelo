// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Vm} from "forge-std/Vm.sol";
import {TimeLockMerkleDropH08 as Drop} from "../src/TimeLockMerkleDropH08.sol";
import {SeatedDrop} from "./SeatedDrop.sol";
import {WalletGas} from "./WalletGas.sol";

contract SweepPayee {
    uint256 public received;
    uint256 private immutable refund;

    event PaymentReceived(address indexed sender, uint256 amount);

    constructor(uint256 refundAmount) {
        refund = refundAmount;
    }

    receive() external payable {
        received += msg.value;
        emit PaymentReceived(msg.sender, msg.value);
        if (refund != 0) {
            (bool ok,) = msg.sender.call{value: refund}("");
            require(ok, "refund failed");
        }
    }
}

contract TimeLockMerkleDropH08ScenariosTest is WalletGas, SeatedDrop {
    Drop private drop;
    address private owner;
    address payable private participant;
    uint64 private unlock;
    uint64 private expiry;

    function setUp() public {
        drop = _deploySeated();
        owner = drop.owner();
        participant = payable(makeAddr("participant"));
        unlock = drop.UNLOCK_AT();
        expiry = drop.EXPIRES_AT();
    }

    function testWalletGas_DepositAndClaimAtUnlock() public {
        vm.warp(unlock);
        vm.deal(participant, 1 ether);
        assertSameAtWalletGas(participant, address(drop), 1 ether, "");
        vm.prank(participant);
        (bool ok,) = address(drop).call{value: 1 ether}("");
        assertTrue(ok);

        bytes memory data = abi.encodeCall(drop.claim, (255, _leaf(7), _proof(7)));
        assertSameAtWalletGas(participant, address(drop), data);
        vm.prank(participant);
        drop.claim(255, _leaf(7), _proof(7));
        assertTrue(drop.isClaimed(255));
        assertEq(address(drop).balance, 1 ether);
        assertEq(participant.balance, 0);
    }

    function testWalletGas_FundedSweepToContractAtExpiry() public {
        SweepPayee payee = new SweepPayee(0);
        vm.deal(address(drop), 1 wei);
        vm.warp(expiry);
        bytes memory data = abi.encodeCall(drop.sweepAfterExpiry, (payable(address(payee))));
        assertSameAtWalletGas(owner, address(drop), data);

        vm.prank(owner);
        drop.sweepAfterExpiry(payable(address(payee)));
        assertEq(payee.received(), 1 wei);
        assertEq(address(payee).balance, 1 wei);
        assertEq(address(drop).balance, 0);
    }

    function test_AttachedEthCannotPayForAClaimOrSweep() public {
        vm.warp(unlock);
        vm.deal(participant, 1 wei);
        bytes memory claimData = abi.encodeCall(drop.claim, (0, _leaf(0), _proof(0)));
        vm.prank(participant);
        (bool claimed,) = address(drop).call{value: 1 wei}(claimData);
        assertFalse(claimed);
        assertFalse(drop.isClaimed(0));
        assertEq(participant.balance, 1 wei);
        assertEq(address(drop).balance, 0);
        // The attached ETH was the only reason for the failure.
        vm.prank(participant);
        (claimed,) = address(drop).call(claimData);
        assertTrue(claimed);
        assertTrue(drop.isClaimed(0));

        vm.warp(expiry);
        vm.deal(address(drop), 1 ether);
        vm.deal(owner, 1 wei);
        vm.prank(owner);
        (bool swept,) = address(drop).call{value: 1 wei}(abi.encodeCall(drop.sweepAfterExpiry, (participant)));
        assertFalse(swept);
        assertEq(owner.balance, 1 wei);
        assertEq(address(drop).balance, 1 ether);
        assertEq(participant.balance, 1 wei);
    }

    function test_OwnerHasNoStandardPauseMintOrUpgradeControls() public {
        vm.warp(unlock);
        vm.startPrank(owner);
        (bool paused,) = address(drop).call(abi.encodeWithSignature("pause()"));
        (bool minted,) = address(drop).call(abi.encodeWithSignature("mint(address,uint256)", participant, 1));
        (bool transferred,) = address(drop).call(abi.encodeWithSignature("transferOwnership(address)", participant));
        (bool upgraded,) =
            address(drop).call(abi.encodeWithSignature("upgradeToAndCall(address,bytes)", address(this), ""));
        vm.stopPrank();
        assertFalse(paused);
        assertFalse(minted);
        assertFalse(transferred);
        assertFalse(upgraded);
        assertEq(drop.owner(), owner);
        assertEq(drop.totalSupply(), 0);
        vm.prank(participant);
        drop.claim(1, _leaf(1), _proof(1));
        assertTrue(drop.isClaimed(1));
    }

    function test_ForwardedCallsUseSenderForClaimAndSweepAuthority() public {
        vm.deal(address(drop), 1 ether);
        vm.warp(unlock - 1);
        vm.expectRevert(Drop.NotYetUnlocked.selector);
        drop.claim(0, _leaf(0), _proof(0));
        vm.warp(unlock);
        vm.prank(participant, owner);
        drop.claim(0, _leaf(0), _proof(0));

        vm.warp(expiry - 1);
        vm.prank(owner);
        vm.expectRevert(Drop.DropNotExpired.selector);
        drop.sweepAfterExpiry(participant);
        vm.prank(owner);
        drop.claim(1, _leaf(1), _proof(1));

        vm.warp(expiry);
        vm.prank(participant, owner);
        vm.expectRevert(Drop.NotOwner.selector);
        drop.sweepAfterExpiry(participant);
        assertEq(address(drop).balance, 1 ether);
        vm.prank(owner, participant);
        drop.sweepAfterExpiry(participant);
        assertEq(participant.balance, 1 ether);

        vm.expectRevert(Drop.DropExpired.selector);
        drop.claim(0, _leaf(0), _proof(0));
        (address claimant, bytes32 leaf, uint64 at) = drop.claimRecord(0);
        assertEq(claimant, participant);
        assertEq(leaf, _leaf(0));
        assertEq(at, unlock);
        assertTrue(drop.isClaimed(1));
    }

    function test_LateDeploymentCannotReopenWindowByTruncatingTimestamp() public {
        // The low 64 bits alone would appear to be exactly the opening second.
        vm.warp((uint256(1) << 64) + unlock);
        Drop late = _deploySeated();
        assertFalse(late.isWindowOpen());
        vm.expectRevert(Drop.DropExpired.selector);
        late.claim(0, _leaf(0), _proof(0));
        assertFalse(late.isClaimed(0));
        vm.deal(address(late), 1 wei);
        vm.prank(owner);
        late.sweepAfterExpiry(participant);
        assertEq(participant.balance, 1 wei);
    }

    function testFuzz_RefundDuringSweepIsAvailableForNextSweep(uint96 amountSeed, uint96 refundSeed) public {
        uint256 amount = bound(amountSeed, 1, type(uint96).max);
        uint256 refund = bound(refundSeed, 1, amount);
        SweepPayee payee = new SweepPayee(refund);
        vm.deal(address(drop), amount);
        vm.warp(expiry);

        vm.expectEmit(true, false, false, true, address(drop));
        emit Drop.Swept(address(payee), amount);
        vm.prank(owner);
        drop.sweepAfterExpiry(payable(address(payee)));
        assertEq(payee.received(), amount);
        assertEq(address(payee).balance, amount - refund);
        assertEq(address(drop).balance, refund);

        vm.prank(owner);
        drop.sweepAfterExpiry(participant);
        assertEq(address(drop).balance, 0);
        assertEq(participant.balance, refund);
    }

    function testFuzz_ExtraSiblingsRejectWithoutConsumingIndex(uint256 index, uint256 seat, bytes32[] memory extra)
        public
    {
        seat = bound(seat, 0, SEATS - 1);
        if (extra.length == 0) extra = new bytes32[](1);
        bytes32 seatLeaf = _leaf(seat);
        bytes32[] memory proof = _proof(seat);
        bytes32[] memory extended = new bytes32[](proof.length + extra.length);
        for (uint256 i; i < extended.length; ++i) {
            extended[i] = i < proof.length ? proof[i] : extra[i - proof.length];
        }
        vm.warp(expiry - 1);
        assertFalse(drop.verifyLeaf(seatLeaf, extended));
        vm.expectRevert(Drop.InvalidProof.selector);
        drop.claim(index, seatLeaf, extended);
        assertFalse(drop.isClaimed(index));

        vm.recordLogs();
        vm.prank(participant);
        drop.claim(index, seatLeaf, proof);
        Vm.Log[] memory logs = vm.getRecordedLogs();
        assertEq(logs.length, 1);
        assertEq(logs[0].emitter, address(drop));
        bytes32 signature = keccak256("DropClaimed(uint8,uint256,address,bytes32,uint64)");
        assertEq(abi.encodePacked(logs[0].topics), abi.encode(signature, uint8(8), index, participant));
        assertEq(logs[0].data, abi.encode(seatLeaf, expiry - 1));
        vm.prank(participant);
        vm.expectRevert(Drop.AlreadyClaimed.selector);
        drop.claim(index, seatLeaf, proof);
    }

    function testFuzz_ClaimsShareOnePackedWord(uint256 index) public {
        vm.warp(unlock);
        uint256 other = index ^ 255;
        bytes32 slot = _bitmapSlot(index);
        assertEq(_bitmapSlot(other), slot);
        assertNotEq(_bitmapSlot(index ^ 256), slot);
        uint256 mask = uint256(1) << (index % 256);
        drop.claim(index, _leaf(2), _proof(2));
        assertEq(uint256(vm.load(address(drop), slot)), mask);
        drop.claim(other, _leaf(5), _proof(5));
        assertEq(uint256(vm.load(address(drop), slot)), mask | (uint256(1) << (other % 256)));
    }

    // Discover the word via the getter without hardcoding the contract's storage layout.
    function _bitmapSlot(uint256 index) private returns (bytes32) {
        vm.record();
        drop.isClaimed(index);
        (bytes32[] memory reads,) = vm.accesses(address(drop));
        assertEq(reads.length, 1);
        return reads[0];
    }
}
