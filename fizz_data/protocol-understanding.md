# Mezucate — Fizz protocol understanding (from x-ray)

Source: `x-ray/x-ray.md`, `entry-points.md`, `invariants.md` @ `86b18c6` / later `ec51f76` docs commit.

## Deployment order

1. Deploy `CampaignFactory` (constructor deploys shared `PositionRegistry` + `Campaign` implementation).
2. Call `factory.create(id20, gauge, maxRecipients)` → clone + `initialize` + `registerCampaign` + `gauge.activate()` in one tx.
3. Sponsors approve Id20 to Campaign, then `deposit` / `withdraw`.
4. Keepers call `claimGaugeRewards`; creator calls `allocateRewards`; anyone may `claim(recipient)`.

## Constructor / init meaning

- Factory ctor: no args; wires registry(factory=this) and implementation (init-locked).
- Campaign `initialize(id20, gauge, maxRecipients, creator, registry)`: one-shot on clones; sets asset/gauge/creator; activates gauge.
- `maxRecipients ∈ [1, 64]`; creator immutable after init.

## Actors

| Actor | Role |
|-------|------|
| Sponsor | deposit/withdraw; may transfer mPOS |
| Creator | allocateRewards only (msg.sender == creator) |
| Recipient | holds accumulated `shareOf` balance paid out by `claim(recipient)` |
| Anyone | create campaigns; claimGaugeRewards; permissionless `claim(recipient)` (pays recipient) |

## Approvals / seed state for handlers

- Mock Id20 + Mock Id20Gauge matching id20.
- Seed actor Id20 balances; approve Campaign for deposits.
- Seed gauge claimable for harvest path; optional direct Id20 donate for surplus.
- Track NFT tokenIds minted to actors for withdraw/transfer.

## Fuzz entry points vs plumbing

**Real entry points:** Campaign.deposit/withdraw/claimGaugeRewards/allocateRewards/claim; Factory.create(/Deterministic); PositionRegistry transferFrom (NFT ownership).

**Plumbing (exercise indirectly):** PositionRegistry.mint/reduceAmount/registerCampaign; Campaign.initialize; abstract Vault (same deposit/withdraw as Campaign).

## Candidate invariants (for Step 9)

- I-1: totalPrincipal == Σ amountOf for vault positions
- I-2: allocatedYield == Σ recipient `shareOf` balances
- X-1 / E-1: balance ≥ totalPrincipal + allocatedYield after withdraw
- Donation/surplus: accruedYield from balanceOf includes donations
- Creator-only allocateRewards
- Remainder allocation: index 0 gets leftover; amounts[0] unused
