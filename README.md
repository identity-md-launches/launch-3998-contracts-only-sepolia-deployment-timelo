# TimeLockMerkleDropH08

Secret Santa (#simsanta) for cee.wtf, hour 08 of 24 — *Full House: Eight Seats, Eight Bars, 208 MIDI Notes*.

This Sepolia vault records claims. It has no token, minting, payouts to claimants, protocol fees, pause switch, proxy or upgrade path. There is no funding requirement. Callers pay network gas.

**Anyone can occupy any unused index during the window.** The requested verifier takes a raw leaf, with no binding to the caller or index. With zero siblings, the computed hash equals the input leaf, so `verifyLeaf(MERKLE_ROOT, [])` returns true. A proof can be copied, submitted first or reused at another index. Treat records as public participation data. Do not rely on them to establish identity, eligibility or entitlement to a reward.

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
- **Drop organizer.** Publish intended indices, raw `bytes32` leaves and sibling hashes in order from leaf to root. [OpenZeppelin MerkleProof](lib/openzeppelin-contracts/contracts/utils/cryptography/MerkleProof.sol) hashes sorted pairs with Keccak-256. Validate the intended proofs with `verifyLeaf`, which works at any time. The contract enforces no seat count.
- **Claimant.** Check `isWindowOpen()` and `isClaimed(index)`, then submit `claim(index, leaf, proof)` with zero value. The inclusion block timestamp determines validity. Failures in check order are `NotYetUnlocked`, `DropExpired`, `AlreadyClaimed` and `InvalidProof`. A success permanently sets one bit in a 256-index word and emits `DropClaimed`. Read `claimRecord(index)` for the caller, supplied leaf and timestamp in seconds. Unused records return all zeros.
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

The [tests](test/TimeLockMerkleDropH08.t.sol) use the deployed constant root and empty proof for successful claims. No original tree or nonempty proof for this root was supplied. They also check rejected leaves and siblings, time boundaries, bitmap isolation, records and events, owner restrictions, failed payments and reentrancy.
