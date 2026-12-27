# Mass reward allocations — change summary

Branch: `feat/mass-reward-allocations` (contracts + dapp).

## What changed

### Contracts (`mezucate/contracts`)

- `Campaign.publishMerkleRound` / `claimMerkle` / `reclaimMerkleRemainder` / `isMerkleClaimed`.
- Sequential `merkleRoundCount`; claims cannot exceed the reserved round total.
- Solvency: publishing reserves `totalAmount` into `allocatedYield`; claims and reclaim decrement it.
- New `Campaign` clones are Merkle-only. Ballot `allocateRewards` / `shareOf` / `claim` remain on pre-Merkle clones; the dapp keeps those ABIs and addresses for migration.
- Design + migration: `docs/mass-reward-allocations.md`, `scripts/migrate-campaign-to-merkle.md`.

### Dapp (`mezucate/dapp`)

- `@openzeppelin/merkle-tree` + `src/lib/merkle/rewardTree.ts`.
- Postgres: `allocation_rounds` / `allocation_leaves` + index tables for Merkle events.
- APIs: signed `POST/GET .../merkle-rounds`, `GET .../merkle-proof`, `GET /api/merkle-leaves`.
- CreatorPanel publishes Merkle rounds on capable clones and keeps ballots on legacy clones.
- ClaimPanel and ClaimsList claim ballot shares and Merkle leaves.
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

Creator: pull gauge → select proofs → split → Publish Merkle round.  
Contributor: claim page → Claim Merkle reward when a leaf exists.

## Mainnet readiness next steps

1. Redeploy `CampaignFactory` on Matsnet; sync dapp registry; smoke create → publish → claim.
2. Document legacy factory address; migrate creators who need mass seats to new clones.
3. Run Medusa/Echidna fizz-sync after ABI drift; refresh x-ray if shipping audit packet.
4. Growth stays on `allocateRewards` until referrer count needs Merkle.
5. Do not flip prod `NEXT_PUBLIC_MEZO_ENV` to mainnet until mainnet factory artifacts exist.
