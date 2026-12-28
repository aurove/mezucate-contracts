# Mass reward allocations — change summary

Branch: `feat/mass-reward-allocations` (contracts + dapp).

## What changed

### Contracts (`mezucate/contracts`)

- `Campaign.publishMerkleRound` / `settleMerkle` / `settleMerkleBatch` / `claim` / `claimable` / `reclaimMerkleRemainder` / `isMerkleClaimed`.
- Sequential `merkleRoundCount`; settles cannot exceed the reserved round total.
- Solvency: publishing reserves `totalAmount` into `allocatedYield`; settle credits `claimable` without unlocking yield; `claim` and reclaim decrement `allocatedYield`.
- New `Campaign` clones are Merkle-only. Ballot `allocateRewards` / `shareOf` / `claim` remain on pre-Merkle clones; the dapp keeps those ABIs and addresses for migration.
- Design + migration: `docs/mass-reward-allocations.md`, `scripts/migrate-campaign-to-merkle.md`.

### Dapp (`mezucate/dapp`)

- `@openzeppelin/merkle-tree` + `src/lib/merkle/rewardTree.ts`.
- Postgres: `allocation_rounds` / `allocation_leaves` + index tables for Merkle events.
- APIs: signed `POST/GET .../merkle-rounds`, `GET .../merkle-proof`, `GET /api/merkle-leaves`.
- CreatorPanel publishes Merkle rounds, persists proofs, and settles leaves on capable clones; ballots stay on legacy clones.
- ClaimPanel and ClaimsList show one accumulated withdrawable balance and claim once after settling any leftover leaves.
- Leaf parity script: `node scripts/merkle-leaf-parity.mjs`.

## How to test locally

```bash
# Contracts
cd mezucate/contracts
forge test --match-contract CampaignMerkle
forge test --no-match-path 'test/fork/*'

# Dapp leaf parity
cd mezucate/dapp
node scripts/merkle-leaf-parity.mjs
pnpm typecheck

# DB migration (local Supabase)
# from aurove root: pnpm supabase:start
# then from mezucate/dapp: node scripts/migrate.mjs
```

Creator: pull gauge → select proofs → split → Publish and settle rewards.  
Contributor: claim page → Claim rewards once for the accumulated balance.

## Mainnet readiness next steps

1. Redeploy `CampaignFactory` on Matsnet; sync dapp registry; smoke create → publish → claim.
2. Document legacy factory address; migrate creators who need mass seats to new clones.
3. Run Medusa/Echidna fizz-sync after ABI drift; refresh x-ray if shipping audit packet.
4. Growth stays on `allocateRewards` until referrer count needs Merkle.
5. Do not flip prod `NEXT_PUBLIC_MEZO_ENV` to mainnet until mainnet factory artifacts exist.
