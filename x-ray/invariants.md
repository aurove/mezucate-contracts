# Invariant Map

> Mezucate | 22 guards | 11 inferred | 1 not enforced on-chain

---

## 1. Enforced Guards (Reference)

Per-call preconditions. Heading IDs below (`G-N`) are anchor targets from x-ray.md attack surfaces.

#### G-1
`if (address(this) == _IMPLEMENTATION) revert NotClone()` · `Campaign.sol:68` · Blocks initializing the logic contract so only EIP-1167 clones accept configuration

#### G-2
`if (initialized) revert AlreadyInitialized()` · `Campaign.sol:69` · One-shot latch — clone configuration cannot be rewritten after first success

#### G-3
`if (address(id20_) == address(0) || creator_ == address(0)) revert ZeroAddress()` · `Campaign.sol:70-72` · Rejects null asset or null allocator at initialize

#### G-4
`if (maxRecipients_ == 0 || maxRecipients_ > MAX_RECIPIENTS_CAP) revert InvalidMaxRecipients(...)` · `Campaign.sol:73-75` · Bounds allocation ballot length to `[1, 64]` for gas safety

#### G-5
`if (msg.sender != creator) revert OnlyCreator(msg.sender)` · `Campaign.sol:117` · Restricts surplus assignment to the immutable campaign creator

#### G-6
`if (length == 0 || length > maxRecipients || length != amounts.length) revert InvalidBallot(...)` · `Campaign.sol:120-122` · Enforces ballot shape against configured `maxRecipients`

#### G-7
`if (available == 0) revert ZeroAmount()` · `Campaign.sol:125` · Prevents no-op allocations when no unallocated surplus exists

#### G-8
`if (recipient == address(0)) revert ZeroAddress()` / `if (first == address(0)) revert ZeroAddress()` · `Campaign.sol:132,150` · Rejects null recipients in allocation ballots

#### G-9
`if (total == 0) revert NothingToClaim()` · `Campaign.sol:166` · Blocks empty claims against a recipient with no `shareOf`

#### G-10
`if (amount == 0) revert ZeroAmount()` · `Vault.sol:57` · Rejects zero-value deposits

#### G-11
`if (amount == 0) revert ZeroAmount()` · `Vault.sol:70` · Rejects zero-value withdrawals

#### G-12
`if (IERC721(address(registry)).ownerOf(tokenId) != sponsor) revert NotPositionOwner(...)` · `Vault.sol:73-75` · Only the mPOS owner may withdraw principal from that position

#### G-13
`if (vault != address(this)) revert WrongVault(...)` · `Vault.sol:78` · Position must have been minted by this Campaign vault

#### G-14
`if (balance < floor) revert Insolvency(balance, totalPrincipal)` · `Vault.sol:93` · Post-withdraw ERC-20 balance must cover `_solvencyFloor()` (Campaign: `totalPrincipal + allocatedYield`)

#### G-15
`if (address(asset_) == address(0)) revert ZeroAddress()` · `Vault.sol:106` · One-shot ERC-20 wiring rejects null

#### G-16
`if (address(registry_) == address(0)) revert ZeroAddress()` · `Vault.sol:112` · One-shot registry wiring rejects null

#### G-17
`if (address(gauge_) == address(0)) revert InvalidGauge()` · `Id20Interactions.sol:20` · One-shot gauge wiring rejects null

#### G-18
`if (gaugeToken != id20_) revert GaugeMismatch(id20_, gaugeToken)` · `Id20Interactions.sol:27` · Gauge must index the same ERC-20 the vault custodies as `asset`

#### G-19
`if (_gaugeClaimable() == 0) revert NoGaugeRewards()` · `Id20Interactions.sol:42` · Harvest reverts when gauge reports nothing claimable

#### G-20
`if (msg.sender != factory) revert OnlyFactory(msg.sender)` · `PositionRegistry.sol:46` · Only the deploying factory may register campaigns

#### G-21
`if (!isCampaign[msg.sender]) revert OnlyCampaign(msg.sender)` · `PositionRegistry.sol:51` · Only registered campaigns may mint or reduce positions

#### G-22
`if (vault != msg.sender) revert WrongVault(vault, msg.sender)` · `PositionRegistry.sol:103` · Reducing vault must be the vault recorded at mint

---

## 2. Inferred Invariants (Single-Contract)

#### I-1

`Conservation` · On-chain: **Yes**

> `allocatedYield == Σ shareOf[recipient]` across all recipients

**Derivation** — Δ-pair: `Campaign.sol:143-159` (`shareOf[r] += share`, `allocatedYield += available` with `Σ share == available`) ↔ `Campaign.sol:168-170` (`shareOf[r] = 0`, `allocatedYield -= total` with `total == prior shareOf[r]`). No other write sites for either variable.

**If violated** — Reserved floor and claimable balances diverge; withdraw insolvency checks or claims would mis-account Id20.

---

#### I-2

`Bound` · On-chain: **Yes**

> `maxRecipients ∈ [1, MAX_RECIPIENTS_CAP]` (64) for every initialized campaign

**Derivation** — guard-lift: `G-4` at `Campaign.sol:73-75`; sole write site is `maxRecipients = maxRecipients_` at `Campaign.sol:82` inside the same guarded `initialize`.

**If violated** — Allocation loops could exceed intended gas bounds.

---

#### I-3

`StateMachine` · On-chain: **Yes**

> `initialized`: `false → true` one-shot on clones; implementation starts `true` with no reverse path

**Derivation** — edge: `initialized==false@69 → true@77`; constructor latches implementation at `Campaign.sol:54`. No function clears `initialized`.

**If violated** — Re-init could retarget `id20` / `gauge` / `creator` / `registry` under existing principal.

---

#### I-4

`StateMachine` · On-chain: **Yes**

> `creator` and `id20` / `gauge` / `registry` are set once at initialize and never rewritten

**Derivation** — edge: one-shot writes at `Campaign.sol:78-83` / `_setAsset` / `_setRegistry` / `_setGauge`; no setters afterward.

**If violated** — Allocator or asset identity could change under live deposits.

---

#### I-5

`Conservation` · On-chain: **Yes**

> `unallocatedYield() == max(0, accruedYield() − allocatedYield)` and `allocateRewards` consumes the entire available amount into `shareOf`

**Derivation** — Δ-pair / formula: `Campaign.sol:91-98` definition; `allocateRewards` reads `available` then credits exactly `available` across recipients (`Campaign.sol:124-159`).

**If violated** — Creator could leave or over-assign surplus relative to Id20 balance.

---

#### I-6

`Bound` · On-chain: **Yes**

> Position `_amountOf[tokenId]` never underflows; reduce requires `amount ≤ current`

**Derivation** — guard-lift: `InsufficientAmount` at `PositionRegistry.sol:106`; sole reduce write path `PositionRegistry.sol:98-121`.

**If violated** — Principal NFT accounting would desync from vault `totalPrincipal`.

---

## 3. Inferred Invariants (Cross-Contract)

#### X-1

On-chain: **Yes**

> For each Campaign vault, `totalPrincipal` equals the sum of `PositionRegistry.amountOf` over positions with `vaultOf == campaign`

**Caller side** — `Vault.sol:62-63` (`mint` then `totalPrincipal += amount`); `Vault.sol:81-86` (`reduceAmount` then `totalPrincipal -= amount`)

**Callee side** — `PositionRegistry.sol:90` (`_amountOf[tokenId] = amount`); `PositionRegistry.sol:113-118` (delete or reduce). Mint/reduce gated to registered campaigns (`G-21`, `G-22`).

**If violated** — Withdraw/solvency math would not match NFT principal.

---

#### X-2

On-chain: **Yes**

> After every successful `withdraw`, `asset.balanceOf(campaign) ≥ totalPrincipal + allocatedYield`

**Caller side** — `Vault.sol:91-93` checks `balance ≥ _solvencyFloor()`; Campaign overrides floor at `Campaign.sol:178-180`

**Callee side** — `allocatedYield` only decreases on `claim` (`Campaign.sol:170`) which also transfers Id20 out; `totalPrincipal` only decreases on withdraw after registry reduce

**If violated** — Sponsors could extract principal that was reserved for unclaimed recipient shares.

---

#### X-3

On-chain: **No**

> `accruedYield()` / `unallocatedYield()` reflect only protocol-earned surplus (gauge claims), not arbitrary Id20 donations

**Caller side** — `Vault.sol:46-52` uses raw `asset.balanceOf(this) − totalPrincipal`; `Campaign.sol:91-98` feeds that into allocation

**Callee side** — Any address can `asset.transfer(campaign, amount)` outside deposit; also `claimGaugeRewards` adds balance without minting principal

**If violated** — Donated Id20 becomes creator-allocatable surplus; sponsors cannot reclaim donations as principal.

---

## 4. Economic Invariants

#### E-1

On-chain: **Yes**

> Unclaimed recipient credit remains reserved against sponsor withdrawals: withdrawable principal ≤ `balance − allocatedYield`

**Follows from** — `I-1` + `X-2`

**If violated** — Sponsors could drain Id20 owed to recipients via principal withdraw.

---

#### E-2

On-chain: **Yes**

> Permissionless `claim(recipient)` pays Id20 only to `recipient`, never to `msg.sender`, for the full current `shareOf[recipient]`

**Follows from** — `I-1` + claim path `Campaign.sol:164-174` (`_transferAsset(recipient, total)`)

**If violated** — Callers could redirect allocated yield to themselves.
