// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {TimeLockMerkleDropH08 as Drop} from "../src/TimeLockMerkleDropH08.sol";

/// @dev No leaf of the launch tree was supplied, so no test can claim against the launch root.
///      This deploys the vault and replaces only its root constant with the root of an eight-leaf,
///      sorted-pair keccak256 tree, so that claims need genuine three-sibling proofs.
abstract contract SeatedDrop is Test {
    bytes32 internal constant LAUNCH_ROOT = 0xe1796a0d78a1800f14c2650328d2be5360a8870568778713b231db3f0b2aab44;
    uint256 internal constant SEATS = 8;

    function _deploySeated() internal returns (Drop vault) {
        vault = new Drop();
        bytes32 root = _treeRoot();
        bytes memory code = address(vault).code;
        uint256 swaps;
        for (uint256 i = 32; i <= code.length; ++i) {
            bytes32 word;
            assembly ("memory-safe") {
                word := mload(add(code, i))
            }
            if (word != LAUNCH_ROOT) continue;
            assembly ("memory-safe") {
                mstore(add(code, i), root)
            }
            ++swaps;
        }
        assertGt(swaps, 0, "launch root not found in the runtime");
        vm.etch(address(vault), code);
        assertEq(vault.MERKLE_ROOT(), root);
    }

    function _leaf(uint256 seat) internal pure returns (bytes32) {
        return keccak256(bytes.concat(keccak256(abi.encode("test seat", seat))));
    }

    /// @dev Siblings from the leaf to the root.
    function _proof(uint256 seat) internal pure returns (bytes32[] memory proof) {
        proof = new bytes32[](3);
        proof[0] = _leaf(seat ^ 1);
        proof[1] = _pair((seat >> 1) ^ 1);
        proof[2] = _quad((seat >> 2) ^ 1);
    }

    function _treeRoot() internal pure returns (bytes32) {
        return _hashPair(_quad(0), _quad(1));
    }

    function _quad(uint256 i) private pure returns (bytes32) {
        return _hashPair(_pair(2 * i), _pair(2 * i + 1));
    }

    function _pair(uint256 i) private pure returns (bytes32) {
        return _hashPair(_leaf(2 * i), _leaf(2 * i + 1));
    }

    function _hashPair(bytes32 a, bytes32 b) private pure returns (bytes32) {
        return a < b ? keccak256(abi.encode(a, b)) : keccak256(abi.encode(b, a));
    }
}
