# TimeLockMerkleDropH08

Secret Santa (#simsanta) for cee.wtf, hour 08 of 24 — *Full House: Eight Seats, Eight Bars, 208 MIDI Notes*.

This Sepolia vault records claims. It has no token, minting, payouts to claimants, protocol fees, pause switch, proxy or upgrade path. There is no funding requirement. Callers pay network gas.

**A claim needs a leaf or node of the tree and at least one sibling.** `claim` answers `InvalidProof` to an empty proof, so the public root on its own occupies nothing. `verifyLeaf` stays the raw OpenZeppelin check the brief specifies, for which `verifyLeaf(MERKLE_ROOT, [])` is true; a true result from `verifyLeaf` with an empty proof is therefore not a valid claim.

**A pair that verifies is not bound to the caller or the index.** The requested interface takes a raw `bytes32` leaf, and the leaf encoding and depth of the tree behind the fixed root are not in this repository. Once one valid `(leaf, proof)` is visible, in a pending transaction or a published list, anyone can submit it first, reuse it at any other unused index, or claim with an interior node and the upper part of that proof. The contract enforces no seat count. Treat records as public participation data. Do not rely on them to establish identity, eligibility or entitlement to a reward. See [Open items](#open-items-for-the-requester).

## Deployment parameters

| Parameter | Fixed value |
| --- | --- |
| Network | Sepolia, chain ID `11155111` |
| Application | [src/TimeLockMerkleDropH08.sol](src/TimeLockMerkleDropH08.sol), contract `TimeLockMerkleDropH08` |
| Constructor arguments and value | `[]`, 0 wei |
| Sweep owner | `0x293a101C65A367263141E0F354f1c6fCD190CEf3` |
| Symbol and total supply | `TLMD08`, `0` |
| `DROP_HOUR` | `8` |
| `UNLOCK_AT` (inclusive) | `1798678800` — 2026-12-31 01:00:00 UTC |
| `EXPIRES_AT` (exclusive) | `1798765200` — 2027-01-01 01:00:00 UTC |
| `MERKLE_ROOT` | `0xe1796a0d78a1800f14c2650328d2be5360a8870568778713b231db3f0b2aab44` |

The launch service deploys this single contract through its factory. The fixed owner is independent of the deployer. Construction has no time check, external call or initialization step. Deploy before unlock to make the full 86,400 seconds available. A late deployment never extends or restarts the window.

## After launch

- **Launch operator.** Verify the chain, deployed bytecode, owner, root and times before publishing the confirmed address. There are no settings to initialize. Arrange independent review before entrusting funds.
- **Drop organizer.** Publish intended indices, raw `bytes32` leaves and sibling hashes in order from leaf to root. [OpenZeppelin MerkleProof](lib/openzeppelin-contracts/contracts/utils/cryptography/MerkleProof.sol) hashes sorted pairs with Keccak-256. Validate the intended proofs with `verifyLeaf`, which works at any time; every claimable proof has at least one sibling, so a tree of a single leaf (root equal to the leaf) cannot be claimed. Publishing the proofs lets anyone use them: hand each holder their own pair privately if the first claimant of an index matters.
- **Claimant.** Check `isWindowOpen()` and `isClaimed(index)`, then submit `claim(index, leaf, proof)` with zero value. The inclusion block timestamp determines validity. Failures in check order are `NotYetUnlocked`, `DropExpired`, `AlreadyClaimed` and `InvalidProof` (an empty proof, or one that does not hash to the root). A success permanently sets one bit in a 256-index word and emits `DropClaimed`. Read `claimRecord(index)` for the caller, supplied leaf and timestamp in seconds. Unused records return all zeros.
- **Sweep owner.** Plain ETH transfers are accepted at any time and create no refund right. At or after expiry, only the fixed owner can call `sweepAfterExpiry(to)` to send the entire balance to a payable recipient. Zero and the vault itself are rejected. An empty balance is a no-op. A failed payment reverts and can be retried. Successful payments emit `Swept`. The reentrancy guard prevents nested sweeps. Later deposits can be swept again. Ownership cannot be transferred or recovered, and there is no token rescue function.

## Reproduce locally

The Solidity source targets `^0.8.24`. The `solc824` profile pins the requested 0.8.24 compiler and writes to `out-solc824/`. The default launch build pins 0.8.26 because the protected deployment tests require that exact version. Both use Cancun, 200 optimizer runs and `bytecode_hash = "none"`. Use the matching compiler and artifact for verification.

With Foundry and those compilers installed, the project builds offline. The required sources and licenses from [OpenZeppelin Contracts v5.4.0](https://github.com/OpenZeppelin/openzeppelin-contracts/tree/v5.4.0) and [forge-std v1.9.7](https://github.com/foundry-rs/forge-std/tree/v1.9.7) are included under `lib/`.

```sh
forge fmt --check
forge build --offline
forge test --offline --fuzz-seed 0xa6536948c137802731967bad2effe7d7996d45169eb3667f42b98a8fd55ea7e3
forge build --offline --profile solc824
forge test --offline --profile solc824 --fuzz-seed 0xa6536948c137802731967bad2effe7d7996d45169eb3667f42b98a8fd55ea7e3
```

No leaf or proof of the real tree was supplied, so no test can make a successful claim against the launch root. The [tests](test/TimeLockMerkleDropH08.t.sol) therefore use two vaults. One is the contract as it launches: launch parameters, time gates, the rejected root-with-empty-proof claim, forged proofs and the sweep run against it. The other is the same compiled runtime with only the root constant replaced (`vm.etch`) by the root of an eight-leaf sorted-pair tree built in the test, and a test asserts that this is the only difference. Successful claims at `UNLOCK_AT` and `EXPIRES_AT - 1`, duplicates, wrong, truncated and extended proofs, bitmap isolation, records and events run against it with real three-sibling proofs. One test pins the documented limits above (reuse across indexes and callers, interior node).

## Open items for the requester

- **Leaf encoding and depth.** Binding a claim to its index and caller, or refusing interior nodes, needs the leaf preimage format (for example `(index, account)`) or the fixed proof length of the real tree. Neither is in the brief, and a guessed value would make the drop unclaimable with no way to correct it, so `claim` only refuses the empty proof. If an open registry is not intended, supply the encoding before launch.
- **Compiler.** The brief names Solidity 0.8.24. The launch artifact is built with 0.8.26 because the launch's protected checks compile in the same project with an exact `0.8.26` pragma. The source is `^0.8.24` and the `solc824` profile builds it with 0.8.24; the two runtimes are not byte-identical. Explorer verification of the launched contract uses 0.8.26.
- **Sweep owner.** `0x293a101C65A367263141E0F354f1c6fCD190CEf3` is the owner the launch gave for this job. It is a constant because the brief requires zero constructor arguments, and it cannot be changed. Confirm it is the intended wallet before any ETH is sent to the vault.
