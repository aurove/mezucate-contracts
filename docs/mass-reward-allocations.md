# Mass reward allocations (Merkle rounds)

Production design for Mezucate Campaign mass seats, plus migration from the ballot `allocateRewards` / `shareOf` model.

## Goals

- Lift the practical 1–64 `maxRecipients` seat cap for weekly contribution rewards.
- Keep solvency: reserved yield stays behind `_solvencyFloor` (`totalPrincipal + allocatedYield`).
- Use OpenZeppelin Merkle patterns only (no custom crypto).
- Grandfather existing `shareOf` balances on pre-Merkle clones and keep Growth on the legacy factory.

## Architecture

Merkle rounds are **embedded in Campaign**, not a parallel distributor. Publishing a round reserves `totalAmount` into `allocatedYield`. Settlement credits `claimable[account]` without transferring. One `claim(account)` pays the accumulated balance and decrements the floor. New clones do not include ballot `allocateRewards` / `shareOf`.

```
Accepted proofs + off-chain seat cap
        │
        ▼
 StandardMerkleTree (off-chain)
        │  root + total
        ▼
 creator.publishMerkleRound(root, total)
        │  allocatedYield += total
        │  roundId = merkleRoundCount++
        ▼
 anyone.settleMerkle(...) / settleMerkleBatch(...)
        │  bitmap + claimable[account] += amount
        ▼
 anyone.claim(account)
        │  allocatedYield -= claimable
        ▼
 Id20 → account
```

### Why not a separate MerkleDistributor?

EIP-1167 clones are not upgradeable (`CampaignFactory.implementation` is immutable). A standalone distributor would still need Campaign to release unallocated yield and keep `allocatedYield` in sync across contracts. Embedding keeps one custody and solvency boundary.

### Why ballot methods stay off the new implementation

- Existing Matsnet clones never get Merkle logic (immutable impl).
- New clones cannot be upgraded in place, so unused ballot storage would only bloat the implementation.
- Growth’s proportional ballot stays on the legacy factory for this release.
- Recipients with unclaimed `shareOf` continue to use permissionless `claim(recipient)` against the legacy ABI and addresses kept in the dapp.

## Leaf format

OpenZeppelin `StandardMerkleTree` with value types:

```
["uint256", "address", "uint256"]  // (index, account, amount)
```

On-chain leaf (double-hashed, second-preimage safe):

```solidity
bytes32 leaf = keccak256(bytes.concat(keccak256(abi.encode(index, account, amount))));
```

Verifier: OpenZeppelin `MerkleProof.verify(proof, root, leaf)`.

Claim tracking: OpenZeppelin `BitMaps.BitMap` keyed by leaf `index` per `roundId`.

`index` is the application leaf index assigned when the tree is built (`0..n-1`), not the sorted tree position. Duplicate accounts in one round are allowed only as distinct indices; the dapp builder rejects duplicates.

## On-chain API

```solidity
struct MerkleRound {
    bytes32 root;
    uint256 total;    // reserved at publish
    uint256 claimed;  // running sum settled
    bool active;
}

function publishMerkleRound(bytes32 root, uint256 totalAmount) external returns (uint256 roundId);
function settleMerkle(
    uint256 roundId,
    uint256 index,
    address account,
    uint256 amount,
    bytes32[] calldata proof
) external returns (uint256);
function settleMerkleBatch(MerkleLeaf[] calldata leaves) external returns (uint256 settled);
function claim(address account) external returns (uint256 amount);
function claimable(address account) external view returns (uint256);
function isMerkleClaimed(uint256 roundId, uint256 index) external view returns (bool);
function merkleRoundCount() external view returns (uint256);
```

### `publishMerkleRound`

- Caller must be `creator`.
- `root != 0`, `totalAmount > 0`, `totalAmount <= unallocatedYield()`.
- Assigns the next `roundId` from `merkleRoundCount`.
- Sets round; `allocatedYield += totalAmount`.
- Emits `MerkleRoundPublished(roundId, root, totalAmount)`.
- Rounds are immutable. A wrong root is corrected by publishing a new round after reclaiming the unused remainder (see reclaim).

### `settleMerkle` / `settleMerkleBatch`

- Permissionless; credits `claimable[account]` and does not transfer.
- Round must be `active`; leaf must verify; index must be unsettled.
- `round.claimed + amount` must not exceed `round.total`.
- Marks bitmap; `round.claimed += amount`; `claimable[account] += amount`.
- `allocatedYield` stays reserved until `claim`.
- Emits `MerkleSettled(roundId, index, account, amount)`.
- `isMerkleClaimed` reports whether the leaf has already been settled.
- Protected by existing `nonReentrant`.

### `claim`

- Permissionless; Id20 always paid to `account` (never `msg.sender`).
- Pays the full `claimable[account]`, then zeros it.
- `allocatedYield -= amount`.
- Reverts `NothingToClaim` when the balance is zero.
- Emits `RewardsClaimed(account, amount)`.
- Recipients accumulate settled leaves across rounds and withdraw once.

### `reclaimMerkleRemainder`

- Creator-only.
- After publish, unsettled reserved yield stays locked until settled or reclaimed.
- `reclaimMerkleRemainder(roundId)` returns `total - claimed` to unallocated yield by decreasing `allocatedYield`, then deactivates the round so remaining proofs cannot settle.
- Amounts already credited to `claimable` stay reserved until `claim`.
- Use when a round was published with the wrong tree, or leftover dust should be reallocated.

### Limited seats

Enforced **off-chain** when building the tree (dapp default `MERKLE_MAX_SEATS = 1024`, still overridable per campaign later). On-chain only verifies the committed root and reserved total. Legacy clones still cap ballots with `maxRecipients`.

## Threat notes

| Risk | Mitigation |
|------|------------|
| Second-preimage / leaf injection | Double-hash + typed `abi.encode(index, account, amount)` |
| Double settle | Per-round bitmap on `index` |
| Claim pays caller | Transfer always to `account` |
| Root update griefing | Rounds immutable; reclaim + new round to correct |
| Over-reservation | `totalAmount <= unallocatedYield()` at publish |
| Under-reservation / inflated leaves | Settles revert once `claimed + amount > total` |
| Solvency breach | Withdraw reverts if `balance < TP + AY` |
| Unauthorized publish / reclaim | `OnlyCreator` |
| Reentrancy | `nonReentrant` + CEI |
| Off-chain proof store tampering | Persist API requires creator signature, on-chain root/total match, and a valid proof for every stored leaf; claims still verify on-chain |

## Migration

### Existing clones (pre-Merkle factory)

1. Recipients claim remaining `shareOf` via `claim(recipient)`.
2. Creators who need mass seats deploy a **new** campaign on a **new** `CampaignFactory` (Merkle-capable impl).
3. Point off-chain meta / proof workflow at the new campaign address.
4. No in-place EIP-1167 upgrade path.

### New factory deploy

1. Deploy updated `CampaignFactory` (constructor deploys new `Campaign` impl).
2. Record addresses under `deployments/{testnet,mainnet}/`.
3. `pnpm sync:dapp-registry` → dapp ABI includes Merkle selectors.
4. Document prior factory as legacy (ballot-only clones). Dapp keeps the legacy ABI and addresses for leftover `shareOf` claims, Growth, and migration. New clones are Merkle-only.

### Data

- Do **not** rewrite `contribution_proofs`.
- Add `allocation_rounds` + `allocation_leaves` (dapp Postgres).
- Event index: `MerkleRoundPublished` / `MerkleSettled` for Claims discovery. Claims also read `claimable(account)` plus unsettled leaves.

### Rollback

- Stop publishing Merkle rounds; reclaim unused remainders.
- Unused new factory can be abandoned; legacy factory campaigns unaffected.
- DB round tables are additive; dropping them does not break proofs.

### Checklist

See [`../scripts/migrate-campaign-to-merkle.md`](../scripts/migrate-campaign-to-merkle.md).

## Off-chain / dapp

- Tree builder: `@openzeppelin/merkle-tree` `StandardMerkleTree` matching leaf types above.
- Creator UI: Select → Split → `publishMerkleRound`, persist proofs, then settle leaves in Multicall3 batches on Merkle-capable campaigns; ballot path on legacy clones.
- Claim UI: show one withdrawable total (`claimable` plus unsettled leaves); settle remaining leaves if needed, then `claim(account)` once. Keep `shareOf` claims on legacy clones.
- Claims list discovers ballot `shareOf`, settled `claimable`, and unsettled Merkle leaves.
- Persist round: creator-signed POST after on-chain publish; server re-reads `merkleRounds(roundId)`.
- Growth: remains on `allocateRewards` for this release.

## Testing

- Foundry `CampaignMerkle.t.sol`: happy path, invalid proof, double settle, solvency, independent rounds, over-settle vs reserved total, reclaim after settle, accumulation across rounds, batch settle, many leaves.
- Full `forge test` (non-fork) must stay green.
- Leaf-parity TS helper against a known fixture root.
