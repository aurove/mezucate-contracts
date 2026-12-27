# X-Ray Report

> Mezucate | 376 nSLOC | d71d362 (`main`) | Foundry | 09/12/26

---

## 1. Protocol Overview

**What it does:** Factory-deployed EIP-1167 Campaign clones custody Id20 principal as transferable position NFTs and let a fixed creator allocate accrued gauge yield to recipient balances by absolute amounts.

- **Users**: Sponsors deposit/withdraw Id20; campaign creators allocate surplus; anyone may settle recipient balances via `claim(recipient)` or pull gauge rewards into a vault
- **Core flow**: `create` → `deposit` → `claimGaugeRewards` → `allocateRewards` → `claim(recipient)`
- **Key mechanism**: Shared `PositionRegistry` (mPOS) as principal source of truth; Campaign overrides `_solvencyFloor` to `totalPrincipal + allocatedYield`
- **Token model**: External Id20 ERC20 + Id20Gauge; mPOS ERC721 positions; no protocol governance token
- **Admin model**: No Ownable/pause/timelock; immutable `creator` per clone; factory-gated registry registration

For a visual overview of the protocol's architecture, see the [architecture diagram](architecture.svg).

### Contracts in Scope

| Subsystem | Key Contracts | nSLOC | Role |
|-----------|--------------|------:|------|
| Factory | CampaignFactory | 69 | Deploys shared registry + Campaign clones; indexes by Id20 |
| Campaign | Campaign, Vault, Id20Interactions | 225 | Principal custody, gauge I/O, creator allocation, claims |
| Registry | PositionRegistry | 82 | Shared ERC721 ledger for per-deposit principal |

### How It Fits Together

The core trick: each Campaign is an isolated Id20 vault whose withdrawable principal is NFT-gated, while surplus above `totalPrincipal` is creator-allocated into recipient-keyed `shareOf` balances that stay reserved via `_solvencyFloor`.

### Create & Initialize

```
Anyone.create(id20, gauge, maxRecipients)
├─ Clones.clone(implementation)
├─ Campaign.initialize(...)          ← creator = msg.sender; gauge.activate()
└─ PositionRegistry.registerCampaign
```

### Deposit / Withdraw

```
Sponsor.deposit(amount)
├─ id20.safeTransferFrom → Campaign
├─ registry.mint(sponsor, amount)
└─ totalPrincipal += amount

Sponsor.withdraw(tokenId, amount)    ← must own NFT; vaultOf == this
├─ registry.reduceAmount
├─ totalPrincipal -= amount
├─ id20.safeTransfer → sponsor
└─ require balance ≥ totalPrincipal + allocatedYield
```

### Yield Path

```
Anyone.claimGaugeRewards()
└─ gauge.claim(this) → Id20 surplus on Campaign

Creator.allocateRewards(recipients, amounts)
├─ available = unallocatedYield()    ← accruedYield − allocatedYield
├─ indices n-1..1 get capped amounts[i]; index 0 gets remainder
└─ allocatedYield += available

Anyone.claim(recipient)
├─ read + zero shareOf[recipient]
├─ allocatedYield -= total
└─ id20.safeTransfer → recipient (never the caller)
```

---

## 2. Threat & Trust Model

### Protocol Threat Profile

> Protocol classified as: **Yield Aggregator / Vault** with **discretionary reward-distribution** characteristics

Campaigns custody Id20, measure surplus via `balanceOf − totalPrincipal`, harvest external gauge rewards, and route surplus through a creator-controlled allocation into claimable balances — vault accounting plus discretionary yield routing, without ERC4626 share inflation math.

### Actors & Adversary Model

| Actor | Trust Level | Capabilities |
|-------|-------------|-------------|
| Sponsor | Untrusted | Deposit/withdraw own mPOS principal; transfer NFT. Instant; not pausable. |
| Creator | Bounded (immutable per clone; sole allocator) | Instant `allocateRewards` of **all** unallocated surplus; no timelock/pause; cannot seize principal. |
| Recipient | Untrusted | Passive `shareOf`; receives Id20 only via `claim(recipient)`. |
| Factory caller | Untrusted | Permissionless `create` / `createDeterministic`; becomes that clone's creator. |
| Keeper / Anyone | Untrusted | `claimGaugeRewards`, permissionless `claim(recipient)`. |

**Adversary Ranking** (ordered by threat level for this protocol type, adjusted by git evidence):

1. **Compromised / malicious creator** — Holds unilateral, instant control over how all unallocated surplus is assigned.
2. **Donation / direct-transfer attacker** — Can inflate `accruedYield` by sending Id20 outside `deposit`, feeding creator-allocatable surplus.
3. **External gauge / Id20 dependency failure** — Gauge pause, mismatch, or Id20 non-standard behavior breaks harvest and custody assumptions.
4. **mPOS ownership attacker** — NFT theft or phishing moves withdraw rights without changing vault `totalPrincipal`.
5. **First-mover clone configurator** — Permissionless create chooses `id20` / `gauge` / `maxRecipients` for a new isolated campaign.

See [entry-points.md](entry-points.md) for the full permissionless entry point map.

### Trust Boundaries

- **Creator ↔ surplus** — No delay on `allocateRewards` (`Campaign.sol:113-160`); worst instant action is assigning all unallocated yield including donated Id20. *Git signal: allocation path rewritten across `40ab383`, `6adc4c7`, `28666d7`, `d71d362`.*

- **Vault ↔ registry** — Only registered campaigns mint/reduce (`PositionRegistry.sol:50-53,81-121`); factory is sole registrar. Blast radius of a buggy Campaign is limited to positions it minted.

- **Campaign ↔ Id20Gauge** — Initialize checks `gauge.id20()` match (`Id20Interactions.sol:25-28`) then permanent `activate()`; harvest trusts gauge `claim` / `accountState`.

- **Clone initialize** — Factory calls `initialize` in the same tx as clone creation (`CampaignFactory.sol:90-91`), closing the classic separate-tx init front-run window for factory-created clones.

### Key Attack Surfaces

- **Creator discretionary allocation** &nbsp;[[G-5](invariants.md#g-5), [I-5](invariants.md#i-5), [X-3](invariants.md#x-3)] — `allocateRewards` (`Campaign.sol:113-160`) assigns 100% of `unallocatedYield` with index-0 remainder and allowed duplicates; worth tracing ballot edge cases and donated surplus paths.

- **Donation-inflated surplus** &nbsp;[[X-3](invariants.md#x-3), [I-5](invariants.md#i-5)] — `accruedYield` reads raw `balanceOf` (`Vault.sol:46-52`); worth confirming product intent that non-deposit ERC-20 is creator-allocatable.

- **Solvency floor vs allocated yield** &nbsp;[[X-2](invariants.md#x-2), [E-1](invariants.md#e-1), [G-14](invariants.md#g-14)] — Withdraw checks `balance ≥ totalPrincipal + allocatedYield` (`Campaign.sol:178-180`, `Vault.sol:91-93`); worth confirming claim and withdraw ordering under concurrent surplus.

- **Permissionless claim payee** &nbsp;[[E-2](invariants.md#e-2), [I-1](invariants.md#i-1)] — `claim(recipient)` (`Campaign.sol:164-174`) always pays `recipient`; worth confirming no path redirects to caller and griefing is limited to helping the recipient.

- **Shared PositionRegistry** &nbsp;[[X-1](invariants.md#x-1), [G-21](invariants.md#g-21)] — One registry serves all factory campaigns (`CampaignFactory.sol:40-41`); worth tracing cross-campaign isolation of `vaultOf` / `amountOf`.

- **Gauge harvest dependency** &nbsp;[[G-18](invariants.md#g-18), [G-19](invariants.md#g-19)] — `claimGaugeRewards` (`Campaign.sol:101-104`) trusts external `gauge.claim`; worth confirming activate-once and claimable accounting under Id20 transfer hooks.

- **mPOS transfer of withdraw rights** — ERC721 transfer moves `withdraw` authority without vault storage changes; worth confirming sponsors understand NFT custody risk.

### Upgrade Architecture Concerns

- **EIP-1167 clones, non-upgradeable** — Implementation is init-locked (`Campaign.sol:52-55`); each clone is a fixed bytecode instance. No UUPS/transparent admin upgrade path in scope.
- **Implementation address immutable on factory** — `implementation` set in factory constructor (`CampaignFactory.sol:39-42`); new logic requires a new factory + registry.

### Protocol-Type Concerns

**As a Yield Aggregator / Vault:**
- Surplus uses `balanceOf`-based accounting (`Vault.sol:46-52`) — donation-sensitive by design; no virtual offset / dead shares (principal is 1:1 NFT amount, not ERC4626 shares).
- Harvest is permissionless and thin (`Campaign.sol:101-104`) — no strategy migration approvals to revoke.

**As discretionary reward distribution:**
- Allocation is absolute amounts with leftover-to-index-0 (`Campaign.sol:129-158`), not BPS or equal-share voting — rounding and remainder concentration sit at the creator ballot.
- `shareOf` is epoch-independent and accumulates (`Campaign.sol:143-155`, `28666d7`) — prior unclaimed credit survives re-allocation.

### Temporal Risk Profile

**Deployment & Initialization:**
- Factory create initializes + registers + activates in one tx (`CampaignFactory.sol:64-66,90-91`) — mitigates init front-running for factory clones.
- Implementation constructor latches `initialized=true` (`Campaign.sol:52-55`) — mitigates logic-contract takeover via `initialize`.

**Market Stress:**
- No pause or withdrawal rate limit; sponsors can exit principal anytime subject to solvency floor — allocated yield can strand if Id20 liquidity/hooks fail externally.

### Composability & Dependency Risks

**Dependency Risk Map:**

> **ERC-20 asset (Campaign Id20)** — via `Vault.deposit/withdraw/donate/claim`
> - Assumes: SafeERC20 transfers; Vault credits tokens actually received
> - Validates: non-zero address at init; fee-on-transfer receipts booked from balance delta
> - Mutability: external protocol (upgradeable/governed outside this repo)
> - On failure: transfers revert → user ops revert

> **Id20Gauge** — via `Id20Interactions._activateGauge/_claimGaugeRewards`
> - Assumes: `id20()` match; `claim(receiver)` pays Id20 to Campaign; `accountState.claimableReward` truthful
> - Validates: gauge↔id20 match at init; claimable ≠ 0 before claim
> - Mutability: external; activate is permanent for this account
> - On failure: harvest reverts; surplus can still arrive via direct Id20 transfer

> **OpenZeppelin Clones / ERC721 / ReentrancyGuard / SafeERC20** — via factory, registry, Vault
> - Assumes: OZ v5.4.0 submodule behavior
> - Validates: N/A (library)
> - Mutability: pinned submodule
> - On failure: clone/mint/transfer revert

**Token Assumptions** *(unvalidated only)*:
- Id20: assumes no fee-on-transfer and no rebase — impact if violated: `totalPrincipal` / `allocatedYield` diverge from real balance
- Id20: assumes transfers do not callback into Campaign in a way that bypasses `nonReentrant` on alternate entry — SafeERC20 + guard cover standard paths

**Shared State Exposure:**
- Shared `PositionRegistry` across all campaigns from one factory — NFT id space and `isCampaign` map are global to that factory instance

---

## 3. Invariants

> ### 📋 Full invariant map: **[invariants.md](invariants.md)**
>
> A dedicated reference file contains the complete invariant analysis — do not look here for the catalog.
>
> - **22 Enforced Guards** (`G-1` … `G-22`) — per-call preconditions with `Check` / `Location` / `Purpose`
> - **6 Single-Contract Invariants** (`I-1` … `I-6`) — Conservation, Bound, Ratio, StateMachine, Temporal
> - **3 Cross-Contract Invariants** (`X-1` … `X-3`) — caller/callee pairs that cross scope boundaries
> - **2 Economic Invariants** (`E-1` … `E-2`) — higher-order properties deriving from `I-N` + `X-N`
>
> Every inferred block cites a concrete Δ-pair, guard-lift + write-sites, state edge, temporal predicate, or NatSpec quote. The **On-chain=No** blocks are the high-signal ones — each is simultaneously an invariant and a potential bug. Attack-surface bullets above cross-link directly into the relevant blocks (e.g. `[X-3]`, `[I-1]`).

---

## 4. Documentation Quality

| Aspect | Status | Notes |
|--------|--------|-------|
| README | Present | `README.md` — architecture, develop, fork E2E, audit/fizz tables |
| NatSpec | ~70 annotations | Titles/notices on public API; solid coverage on Campaign/Vault/Registry |
| Spec/Whitepaper | Missing | No formal whitepaper; `fizz_data/protocol-understanding.md` is derived from prior x-ray |
| Inline Comments | Adequate | Allocation remainder rules and solvency override documented in-code |

---

## 5. Test Analysis

| Metric | Value | Source |
|--------|-------|--------|
| Test files | 35 (8 with test/property fns excl. mocks/harness) | File scan |
| Test functions | 36 unit + 3 fork + 83 fizz `property_*` | File scan |
| Line coverage (src) | Campaign 98.4%, Factory 100%, Registry 100%, Vault 94.9%, Id20Interactions 100% | `forge coverage --ir-minimum` |
| Branch coverage (src) | ~84–100% on in-scope files | Same run (total repo % diluted by unscanned fizz/fork helpers) |

### Test Depth

| Category | Count | Contracts Covered |
|----------|-------|-------------------|
| Unit | 36 | Campaign, Vault, Id20Interactions, PositionRegistry, DeployCampaign |
| Integration | covered in Campaign multi-clone + factory tests | CampaignFactory, Campaign, Registry |
| Fork | 3 | Mezo mainnet Earn→Id20→Campaign E2E (opt-in `FORK_TESTS=1`) |
| Stateless Fuzz | 0 | — |
| Stateful Fuzz (Foundry) | 0 | — |
| Stateful Fuzz (Echidna) | 83 properties / 1 config | FuzzTester + Properties.sol |
| Stateful Fuzz (Medusa) | 83 properties / 1 config | same harness (`medusa.json`) |
| Formal Verification (Certora) | 0 | — |
| Formal Verification (Halmos) | 0 | — |
| Formal Verification (HEVM) | 0 | — |

### Gaps

- No Foundry `invariant_` suite or `testFuzz_` harness (Medusa/Echidna cover stateful properties instead)
- No Certora / Halmos / HEVM formal specs
- Fork E2E is opt-in and skipped in default `forge test` / coverage unless `FORK_TESTS=1`
- Recorded Echidna prod run still notes SP-13 sender-model divergence vs Medusa (`campaign_claim_clamped`) — worth confirming property semantics under both tools

---

## 6. Developer & Git History

> Repo shape: normal_dev — 28 commits, 19 source-touching, 6-day date spread (2026-12-02 → 2026-12-08). Analyzed branch: `main` at `d71d362`.

### Contributors

| Author | Commits | Source Lines (+/-) | % of Source Changes |
|--------|--------:|--------------------|--------------------:|
| newtmex | 28 | +1753 / -1139 | 100% |

Single-developer dominance (100% of source changes).

### Review & Process Signals

| Signal | Value | Assessment |
|--------|-------|------------|
| Unique contributors | 1 | Single-dev |
| Merge commits | 0 of 28 (0%) | No merge-based peer review signal |
| Repo age | 2026-12-02 → 2026-12-08 | 6 days |
| Recent source activity (30d) | 19 commits | Active burst (entire history) |
| Test co-change rate | 100% | Every source-touching commit also touched tests |

### File Hotspots

| File | Modifications | Note |
|------|-------------:|------|
| src/Campaign.sol (ex Rewards.sol) | 9+9 | Highest churn — allocation/claim redesign |
| src/CampaignFactory.sol (ex RewardsFactory) | 3+6 | Create/index + registry wiring |
| src/PositionRegistry.sol | 5 | Shared principal NFT |
| src/interfaces/Vault.sol | 2 | Extracted custody layer |
| src/interfaces/Id20Interactions.sol | 2 | Extracted gauge I/O |

### Security-Relevant Commits

| SHA | Date | Subject | Score | Key Signal |
|-----|------|---------|------:|------------|
| 1e28114 | 2026-12-02 | feat: lock sponsor positions to next reward epoch as NFTs | 10 | guards + access + transfers + accounting |
| d71d362 | 2026-12-08 | feat: make Campaign.claim permissionless for any recipient | 8 | access rewrite + transfer payee |
| 1ecbb60 | 2026-12-06 | feat: central PositionRegistry NFT for vault principal | 8 | access + fund flows across 5 files |
| 40ab383 | 2026-12-06 | feat: creator bps yield allocation without NFT locks | 8 | large rewrite; removes prior lock/vote path |
| 1b28a48 | 2026-12-04 | feat: weekly equal-share vote and per-winner yield claims | 8 | access + accounting (later superseded) |
| 28666d7 | 2026-12-07 | Make campaign reward shares epoch independent | 7 | share accounting rewrite |
| 8e0d044 | 2026-12-06 | refactor: extract principal accounting into Vault | 6 | fund-flow extraction |
| d753b22 | 2026-12-02 | feat: add Rewards vault for sponsor Id20 principal vs yield | 6 | initial vault surface |

### Dangerous Area Evolution

| Security Area | Commits | Key Files |
|--------------|--------:|-----------|
| access_control | 5 | PositionRegistry.sol |
| fund_flows | 2 | interfaces/Vault.sol |

### Forked Dependencies

| Library | Path | Upstream | Status | Notes |
|---------|------|----------|--------|-------|
| openzeppelin-contracts | lib/openzeppelin-contracts | OpenZeppelin | Submodule | Pinned v5.4.0; broad pragma matrix is upstream normal |

### Technical Debt Markers

None detected (`TODO`/`FIXME`/`HACK`/`XXX` count = 0).

### Security Observations

- **Single-developer concentration** — newtmex authored 100% of commits and source line changes.
- **No merge commits** — no on-branch peer-review signal in git history.
- **Rapid mechanism churn** — lock/vote/epoch paths added then removed within days (`1e28114` → `40ab383` → `28666d7` → `d71d362`).
- **Permissionless claim is newest change** — `d71d362` (2026-12-08) rewrote claim access + payee semantics with tests.
- **Perfect test co-change** — 100% of source commits also modified tests (co-modification, not coverage).
- **Fizz suite present** — Medusa/Echidna harness + recorded prod runs documented in README (post-`86b18c6` readiness upgrade).
- **OZ submodule pinned** — no internalized fork divergence beyond normal multi-pragma upstream tree.

### Cross-Reference Synthesis

- **Campaign.sol is #1 churn and #1 attack-surface host** — creator allocation, donation surplus, solvency floor, and permissionless claim all live there → highest-leverage review target.
- **`d71d362` claim rewrite aligns with E-2 / I-1** — permissionless caller + recipient-only payee is the economic claim path auditors should re-verify first.
- **Access-control dangerous-area commits cluster on PositionRegistry** — shared NFT ledger isolation (`X-1`) is the cross-campaign trust hinge.
- **X-3 donation gap is intentional product shape** — balanceOf surplus feeds creator allocation; confirm against off-chain expectations rather than treating as accidental omission.

---

## X-Ray Verdict

**FRAGILE** — Access control has clear roles but no timelock/pause/multisig; tests and docs are stronger than the privilege model.

**Structural facts:**
1. 376 in-scope nSLOC across 3 subsystems (Factory, Campaign+Vault+Id20Interactions, PositionRegistry); Foundry, solc 0.8.28.
2. 11 state-changing entry points: 5 permissionless, 5 role-gated, 0 admin-only, plus one-shot `initialize`; no Ownable/pause/upgrade admin.
3. Unit (36) + opt-in fork (3) + Medusa/Echidna stateful properties (83) with recorded Medusa 81/0 prod run; src line coverage ≥94.9% on in-scope files.
4. Single developer (100% commits); 0 merge commits; 6-day repo age; 100% test co-change on source commits.
5. Latest HEAD `d71d362` makes `claim(recipient)` permissionless with recipient-only payout; prior epoch/vote/lock mechanisms removed from current branch code.
