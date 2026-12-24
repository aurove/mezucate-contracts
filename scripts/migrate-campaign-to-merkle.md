# Migrate a campaign to Merkle allocations

Clones are not upgradeable. Mass seats require a **new** Campaign on a **new** Merkle-capable factory.

## Checklist

1. **Redeploy factory** (testnet first)
   - From `mezucate/contracts`: deploy with existing Hardhat tags (`pnpm deploy:testnet`).
   - Confirm `Campaign` ABI includes `publishMerkleRound` / `claimMerkle` / `reclaimMerkleRemainder`.
   - Record new `CampaignFactory`, `CampaignImplementation`, `PositionRegistry` under `deployments/testnet/`.
   - Keep prior factory address labeled **legacy** in README / ops notes.

2. **Sync dapp registry**
   - From mezucate root: `pnpm sync:dapp-registry testnet --exec`.
   - Confirm dapp `src/contracts/registry.ts` picks up Merkle selectors.

3. **Drain legacy campaign (optional but recommended)**
   - Recipients: claim remaining `shareOf` via `claim(recipient)`.
   - Sponsors: withdraw principal NFTs if moving capital.
   - Leave unallocated surplus on the old campaign or donate/transfer Id20 to the new campaign (product choice; no forced script).

4. **Create new campaign**
   - `CampaignFactory.create(id20, gauge, maxRecipients)` on the new factory.
   - `maxRecipients` still gates the ballot path only; Merkle seats are off-chain (`MERKLE_MAX_SEATS`).
   - Signed `PUT /api/campaigns/{address}` meta; point proofs / Discover at the new address.

5. **First Merkle round**
   - Build tree from previous-epoch proofs with `@openzeppelin/merkle-tree`.
   - Truncate to the off-chain seat cap.
   - Creator calls `publishMerkleRound(root, totalAmount)`.
   - Persist round + leaves in Postgres via signed `POST /api/campaigns/{address}/merkle-rounds`.
   - Serve proofs via `GET /api/campaigns/{address}/merkle-proof`.

6. **Rollback**
   - Stop publishing rounds; use `allocateRewards` on the new campaign if needed.
   - Reclaim an unused Merkle remainder with `reclaimMerkleRemainder(roundId)`.
   - Legacy factory campaigns are untouched.

## Export unclaimed shares (read-only sketch)

```bash
# Pseudocode — use explorer / cast / a small viem script against legacy campaign
cast call $LEGACY_CAMPAIGN "shareOf(address)(uint256)" $RECIPIENT --rpc-url $RPC
cast call $LEGACY_CAMPAIGN "allocatedYield()(uint256)" --rpc-url $RPC
```

No automated fund-move script in v1 (avoids silent principal/yield mistakes).
