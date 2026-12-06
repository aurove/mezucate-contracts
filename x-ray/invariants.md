# Invariant Map

> Mezucate | 18 guards | 13 inferred | 4 not enforced on-chain

---

## 1. Enforced Guards (Reference)

Per-call preconditions. Heading IDs below (`G-N`) are anchor targets from x-ray.md attack surfaces.

#### G-1
`if (amount == 0) revert ZeroAmount()` · `Vault.sol:57` · Blocks zero-value deposits that would mint empty positions.

#### G-2
`if (amount == 0) revert ZeroAmount()` · `Vault.sol:70` · Blocks zero-value withdrawals that would still hit the registry.

#### G-3
`if (IERC721(address(registry)).ownerOf(tokenId) != sponsor) revert NotPositionOwner(...)` · `Vault.sol:73-75` · Ensures only the NFT owner can withdraw principal.

#### G-4
`if (vault != address(this)) revert WrongVault(...)` · `Vault.sol:78` · Prevents withdrawing a position minted by a different Campaign clone.

#### G-5
`if (balance < floor) revert Insolvency(balance, totalPrincipal)` · `Vault.sol:93` · Enforces post-withdraw Id20 balance ≥ `_solvencyFloor()` (principal + reserved yield on Campaign).

#### G-6
`if (address(id20_) == address(0)) revert ZeroAddress()` · `Vault.sol:106` · One-shot Id20 wiring rejects the zero token.

#### G-7
`if (address(registry_) == address(0)) revert ZeroAddress()` · `Vault.sol:112` · One-shot registry wiring rejects the zero ledger.

#### G-8
`if (address(this) == _IMPLEMENTATION) revert NotClone()` · `Campaign.sol:77` · Locks the logic contract against `initialize`.

#### G-9
`if (initialized) revert AlreadyInitialized()` · `Campaign.sol:78` · One-shot latch — clone init runs at most once.

#### G-10
`if (address(id20_) == address(0) || creator_ == address(0)) revert ZeroAddress()` · `Campaign.sol:79-81` · Rejects zero asset or zero creator at init.

#### G-11
`if (maxRecipients_ == 0 || maxRecipients_ > MAX_RECIPIENTS_CAP) revert InvalidMaxRecipients(...)` · `Campaign.sol:82-84` · Bounds allocation list length to `[1, 64]`.

#### G-12
`if (msg.sender != creator) revert OnlyCreator(msg.sender)` · `Campaign.sol:131` · Sole allocator gate for yield assignment.

#### G-13
`if (length == 0 || length > maxRecipients || length != amounts.length) revert InvalidBallot(...)` · `Campaign.sol:134-136` · Ballot shape must match configured max and parallel amounts array.

#### G-14
`if (available == 0) revert ZeroAmount()` · `Campaign.sol:139` · Allocation requires positive unallocated surplus.

#### G-15
`if (recipient == address(0)) revert ZeroAddress()` / `if (first == address(0)) revert ZeroAddress()` · `Campaign.sol:147,164` · Rejects zero-address recipients in allocation.

#### G-16
`if (length == 0) revert NothingToClaim()` / `if (total == 0) revert NothingToClaim()` · `Campaign.sol:180,190` · Claim requires a non-empty epoch list with at least one positive share.

#### G-17
`if (msg.sender != factory) revert OnlyFactory(msg.sender)` · `PositionRegistry.sol:46` · Only the deploying factory may register campaigns.

#### G-18
`if (!isCampaign[msg.sender]) revert OnlyCampaign(msg.sender)` · `PositionRegistry.sol:51` · Only registered campaigns may mint or reduce positions.

---

## 2. Inferred Invariants (Single-Contract)

---

#### I-1

`Conservation` · On-chain: **Yes**

> `totalPrincipal` equals the sum of `amountOf` across all open positions whose `vaultOf == this` Campaign.

**Derivation** — Δ-pair: `Vault.sol:62-63` (`registry.mint` + `totalPrincipal += amount`) ↔ `Vault.sol:81-86` (`registry.reduceAmount` + `totalPrincipal -= amount`). Registry mint/reduce are the only writers of `_amountOf`/`_vaultOf` for that vault (`PositionRegistry.sol:90-118`).

**If violated** — Withdraw solvency math and `accruedYield` diverge from real principal liability.

---

#### I-2

`Conservation` · On-chain: **Yes**

> `allocatedYield == Σ_epochs Σ_recipients shareOf[epoch][recipient]`.

**Derivation** — Δ-pair: `Campaign.sol:155-170` (`shareOf[epoch][…] += share` totaling `available`, then `allocatedYield += available`) ↔ `Campaign.sol:187-193` (zero shares totaling `total`, then `allocatedYield -= total`). No other write sites for either variable.

**If violated** — Claims could over/under-drain reserved surplus relative to recorded shares.

---

#### I-3

`Bound` · On-chain: **Yes**

> `maxRecipients ∈ [1, MAX_RECIPIENTS_CAP]` (64) for every initialized Campaign.

**Derivation** — guard-lift: `Campaign.sol:82-84` + sole write site `maxRecipients = maxRecipients_` at `Campaign.sol:91`.

**If violated** — Allocation loops could exceed the intended gas bound.

---

#### I-4

`StateMachine` · On-chain: **Yes**

> `initialized`: `false → true` once per clone; implementation constructed already `true`.

**Derivation** — edge: `false@Campaign.sol:78` → `true@Campaign.sol:86`; constructor latches impl at `Campaign.sol:63`. No reverse path.

**If violated** — Re-init could retarget Id20/gauge/creator.

---

#### I-5

`StateMachine` · On-chain: **Yes**

> `creator` and `id20` / `registry` / `gauge` are one-shot latches set only during `initialize`.

**Derivation** — edge: default `address(0)` → concrete at `Campaign.sol:87-92` via `_setId20` / `_setRegistry` / `_setGauge` / `creator = creator_`. No setter after init.

**If violated** — Asset custody or allocator identity could change under live principal.

---

#### I-6

`StateMachine` · On-chain: **Yes**

> `PositionRegistry.isCampaign[campaign]`: `false → true` once; never cleared.

**Derivation** — edge: `false@PositionRegistry.sol:75` → `true@PositionRegistry.sol:76`; factory also indexes `isCampaign` at `CampaignFactory.sol:93`. No unregister path.

**If violated** — Orphaned or duplicate campaign registration could break mint authority.

---

#### I-7

`Bound` · On-chain: **No**

> For every epoch allocation, `Σ shareOf increments == unallocatedYield()` at call time (index 0 remainder pattern).

**Derivation** — guard-lift attempt from allocation loop `Campaign.sol:144-170`: index `n-1..1` take `min(amounts[i], remaining)`, index 0 takes leftover. On-chain math holds inside one call, but `amounts[0]` is intentionally unused and duplicates accumulate — no global check that creator-intended split equals `amounts` vector. Property is local conservation (Yes for “all available distributed”) but the *stated ballot amounts* are not enforced as a global bound (No for “amounts[i] honored exactly when under-subscribed”).

**If violated** — Off-chain UIs assuming `amounts[0]` matters or exact `amounts[i]` always apply would misreport.

---

#### I-8

`Conservation` · On-chain: **No**

> `accruedYield() == id20.balanceOf(this) - totalPrincipal` when balance ≥ principal (else 0) — and donations are indistinguishable from gauge yield.

**Derivation** — `Vault.sol:46-52` reads raw `balanceOf`. No Δ tracking of gauge claims vs direct transfers. `claimGaugeRewards` (`Campaign.sol:115-118`) adds balance with zero storage Δ for yield ledgers until `allocateRewards`.

**If violated** — Creator can allocate donated Id20 the same as earned gauge rewards; principal solvency still protected by `_solvencyFloor`.

---

## 3. Inferred Invariants (Cross-Contract)

---

#### X-1

On-chain: **Yes**

> After `withdraw`, `id20.balanceOf(campaign) ≥ totalPrincipal + allocatedYield`.

**Caller side** — `Vault.sol:91-93` checks `balance < _solvencyFloor()`; Campaign overrides floor at `Campaign.sol:201-203`.

**Callee side** — `allocatedYield` writers: `Campaign.sol:170` (+), `Campaign.sol:193` (−); `totalPrincipal` writers: `Vault.sol:63` (+), `Vault.sol:86` (−).

**If violated** — Principal exit could consume reserved recipient shares.

---

#### X-2

On-chain: **Yes**

> Registry position principal for a vault stays consistent with that vault’s `totalPrincipal` across mint/reduce called only by registered campaigns.

**Caller side** — `Vault.deposit` / `Vault.withdraw` call `registry.mint` / `reduceAmount` then adjust `totalPrincipal` (`Vault.sol:62-86`).

**Callee side** — `PositionRegistry.mint` / `reduceAmount` gated by `onlyCampaign` (`PositionRegistry.sol:81-121`); `WrongVault` blocks cross-campaign reduce.

**If violated** — NFT amounts and vault aggregate diverge → insolvency false positives/negatives.

---

#### X-3

On-chain: **No**

> `gauge.claim(address(this))` credits exactly the prior `claimableReward` into this Campaign’s Id20 balance.

**Caller side** — `Id20Interactions.sol:41-44` checks claimable ≠ 0 then calls `gauge.claim`.

**Callee side** — External `Id20Gauge` (out of scope) writes reward state; Campaign storage has no Δ for claimed amount beyond subsequent `balanceOf`-based `accruedYield`.

**If violated** — Claimed amount could mismatch surplus increase; allocation would use whatever balance arrived.

---

## 4. Economic Invariants

---

#### E-1

On-chain: **Yes**

> Sponsors cannot withdraw principal that would leave the vault below reserved unclaimed recipient yield.

**Follows from** — `I-1` + `I-2` + `X-1`

**If violated** — Recipients’ `claim` would fail for lack of Id20 while shares remain recorded.

---

#### E-2

On-chain: **No**

> All Id20 above `totalPrincipal` is creator-allocatable economic surplus (gauge rewards and direct donations share the same pool).

**Follows from** — `I-8` + `X-3`

**If violated** — Distinguishing “earned” vs “donated” surplus is impossible on-chain; economic intent relies on off-chain discipline.
