// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {MerkleProof} from "@openzeppelin/contracts/utils/cryptography/MerkleProof.sol";
import {BitMaps} from "@openzeppelin/contracts/utils/structs/BitMaps.sol";

/// @notice Secret Santa hour 08. Claims record participation and transfer no assets.
/// @dev The supplied leaf is independent of the caller and index, so a valid pair is
///      public once it has been seen. `verifyLeaf` is the raw OpenZeppelin check, for
///      which the root verifies with no siblings; `claim` refuses an empty proof, so
///      the public root alone is not a ticket.
contract TimeLockMerkleDropH08 is ReentrancyGuard {
    using BitMaps for BitMaps.BitMap;

    uint8 public constant DROP_HOUR = 8;
    uint64 public constant UNLOCK_AT = 1798678800;
    uint64 public constant EXPIRES_AT = 1798765200;
    bytes32 public constant MERKLE_ROOT = 0xe1796a0d78a1800f14c2650328d2be5360a8870568778713b231db3f0b2aab44;

    // The launch factory deploys the vault on behalf of this fixed owner.
    address private constant OWNER = 0x293a101C65A367263141E0F354f1c6fCD190CEf3;

    struct ClaimRecord {
        address claimant;
        uint64 claimedAt;
        bytes32 leaf;
    }

    BitMaps.BitMap private _claimed;
    mapping(uint256 index => ClaimRecord) private _records;

    error NotYetUnlocked();
    error DropExpired();
    error AlreadyClaimed();
    error InvalidProof();
    error NotOwner();
    error DropNotExpired();
    error InvalidRecipient();
    error SweepFailed();

    event DropClaimed(
        uint8 indexed dropHour, uint256 indexed index, address indexed claimant, bytes32 leaf, uint64 claimedAt
    );
    event Swept(address indexed to, uint256 amount);

    /// @notice Optional native ETH can only be swept after the window closes.
    receive() external payable {}

    function owner() external pure returns (address) {
        return OWNER;
    }

    function symbol() external pure returns (string memory) {
        return "TLMD08";
    }

    function totalSupply() external pure returns (uint256) {
        return 0;
    }

    function isWindowOpen() external view returns (bool) {
        return block.timestamp >= UNLOCK_AT && block.timestamp < EXPIRES_AT;
    }

    function isClaimed(uint256 index) external view returns (bool) {
        return _claimed.get(index);
    }

    function claimRecord(uint256 index) external view returns (address claimant, bytes32 leaf, uint64 claimedAt) {
        ClaimRecord storage record = _records[index];
        return (record.claimant, record.leaf, record.claimedAt);
    }

    /// @notice Checks a raw leaf and its sorted-pair proof independently of the claim window.
    function verifyLeaf(bytes32 leaf, bytes32[] calldata proof) public pure returns (bool) {
        return MerkleProof.verify(proof, MERKLE_ROOT, leaf);
    }

    /// @notice The first successful caller for an index permanently occupies it.
    /// @dev A claim needs at least one sibling: with none, the only value that verifies
    ///      is MERKLE_ROOT itself, which everyone can read from this contract.
    function claim(uint256 index, bytes32 leaf, bytes32[] calldata proof) external {
        if (block.timestamp < UNLOCK_AT) revert NotYetUnlocked();
        if (block.timestamp >= EXPIRES_AT) revert DropExpired();
        if (_claimed.get(index)) revert AlreadyClaimed();
        if (proof.length == 0 || !verifyLeaf(leaf, proof)) revert InvalidProof();

        // The expiry check bounds the timestamp well below the uint64 maximum.
        uint64 claimedAt = uint64(block.timestamp);
        _claimed.set(index);
        _records[index] = ClaimRecord({claimant: msg.sender, claimedAt: claimedAt, leaf: leaf});
        emit DropClaimed(DROP_HOUR, index, msg.sender, leaf, claimedAt);
    }

    /// @notice Sends the entire current balance. Any later deposits can be swept again.
    function sweepAfterExpiry(address payable to) external nonReentrant {
        if (msg.sender != OWNER) revert NotOwner();
        if (block.timestamp < EXPIRES_AT) revert DropNotExpired();
        if (to == address(0) || to == address(this)) revert InvalidRecipient();

        uint256 amount = address(this).balance;
        if (amount == 0) return;

        emit Swept(to, amount);
        (bool sent,) = to.call{value: amount}("");
        if (!sent) revert SweepFailed();
    }
}
