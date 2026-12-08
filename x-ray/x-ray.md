# X-Ray Report

> Mezucate | 392 nSLOC | 86b18c6 (`main`) | Foundry | 06/12/26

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
| Campaign | Campaign, Vault, Id20Interactions | 241 | Principal custody, gauge I/O, creator allocation, claims |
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
├─ emit YieldAllocated(recipient, amount) for each nonzero credit
└─ allocatedYield += available

Anyone.claim(recipient)
├─ read + zero shareOf[recipient]
├─ allocatedYield -= total
└─ id20.safeTransfer → recipient (never the caller)
```

---

## 2. Threat & Trust Model

> **Bullet brevity rule (applies to every bullet-heavy subsection in Sections 2, 3, 6):** one tight sentence per bullet — ideally one line, max two. Don't restate what the `file:line` reference already shows.

### Protocol Threat Profile

> Protocol classified as: **Yield Aggregator / Vault** with **custom reward-distributor** characteristics

Sponsor Id20 is custodied with NFT principal accounting and an external gauge harvest path; surplus distribution is fully creator-directed rather than share-pro-rata. Primary threats track vault donation/surplus accounting and creator allocation integrity; secondary threats follow gauge dependency and clone initialization.

### Actors & Adversary Model

| Actor | Trust Level | Capabilities |
|-------|-------------|-------------|
| Sponsor | Untrusted | Deposit/withdraw own NFT principal; transfer mPOS freely |
| Creator | Bounded (immutable allocator set at init; no transfer/renounce) | Instant `allocateRewards` over all unallocated surplus; not pausable |
| Recipient | Untrusted | Claim full recorded `shareOf` balance |
| Factory caller | Untrusted | Permissionless `create` / `createDeterministic`; becomes that clone’s creator |
| Registered Campaign | Bounded (`onlyCampaign` via factory registration) | Mint/reduce positions bound to self as vault |
| Keeper / anyone | Untrusted | Permissionless `claimGaugeRewards` |

**Adversary Ranking** (ordered by threat level for this protocol type, adjusted by git evidence):

1. **Compromised / malicious creator** — Immutable sole allocator of all surplus for the campaign’s lifetime.
2. **Donation / surplus manipulator** — Direct Id20 transfers inflate `accruedYield` the same as gauge rewards.
3. **Malicious first / parallel campaign deployer** — Permissionless factory create with attacker-chosen Id20/gauge/`maxRecipients`.
4. **External gauge / Id20 behavior change** — Upgradeable or non-standard asset/gauge breaks custody and harvest assumptions.
5. **NFT / position griefing party** — Transfers or holds mPOS to control withdraw timing relative to reserved yield.

See [entry-points.md](entry-points.md) for the full permissionless entry point map.

### Trust Boundaries

- **Creator seat** — No timelock, pause, or rotation; `Campaign.sol` gates allocation only. Worst instant action: assign 100% of unallocated surplus to self whenever allocation is called.

- **Factory → registry** — Immutable `factory` on `PositionRegistry`; `registerCampaign` is one-shot. Compromised factory key (if any were privileged — it is not; create is permissionless) is N/A; blast radius is new clones only.

- **Campaign ↔ PositionRegistry** — `onlyCampaign` + `WrongVault` bind mint/reduce to the registering clone (`PositionRegistry.sol:81-103`). *Git signal: access_control area 5 commits including registry rewrite `1ecbb60`.*

- **Campaign ↔ Id20Gauge** — Init-time `gauge.id20()` match only (`Id20Interactions.sol:25-28`); no ongoing validation of claim amounts.

### Key Attack Surfaces

- **Creator allocation remainder semantics** &nbsp;&#91;[I-7](invariants.md#i-7), [I-2](invariants.md#i-2)&#93; — `allocateRewards` ignores `amounts[0]`, caps later indices, allows duplicates, and emits one `YieldAllocated` event per nonzero credit; off-chain accounting should aggregate duplicate recipients across calls.

- **Balance-based surplus vs reserved yield** &nbsp;&#91;[I-8](invariants.md#i-8), [E-2](invariants.md#e-2), [X-1](invariants.md#x-1)&#93; — `accruedYield` / `unallocatedYield` read `balanceOf` (`Vault.sol:46-52`, `Campaign.sol:105-111`); worth confirming donation and gauge-claim paths stay solvent against `_solvencyFloor`.

- **Permissionless gauge harvest** &nbsp;&#91;[X-3](invariants.md#x-3)&#93; — `claimGaugeRewards` (`Campaign.sol:115-118`) pulls external rewards with no storage Δ until allocation; worth checking claim return vs balance increase and reentrancy through gauge/token callbacks despite `nonReentrant`.

- **NFT principal authority** &nbsp;&#91;[I-1](invariants.md#i-1), [X-2](invariants.md#x-2)&#93; — Withdraw rights follow ERC721 ownership (`Vault.sol:73-78`) while `totalPrincipal` is vault-global; worth tracing transfer + partial withdraw against reserved `allocatedYield`.

- **Clone initialize one-shot** &nbsp;&#91;[I-4](invariants.md#i-4), [I-5](invariants.md#i-5)&#93; — `initialize` (`Campaign.sol:70-97`) is externally callable on uninitialized clones; factory path is atomic, but worth confirming no orphaned-clone init window for CREATE2 salts.

- **Shared registry blast radius** &nbsp;&#91;[I-6](invariants.md#i-6), [G-18](invariants.md#g-18)&#93; — One `PositionRegistry` serves all factory campaigns (`CampaignFactory.sol:40-41`); worth confirming `WrongVault` / `onlyCampaign` isolation under concurrent clones on the same Id20.

### Upgrade Architecture Concerns

- **Fixed implementation clones** — Factory stores immutable `implementation` (`CampaignFactory.sol:17-41`); no UUPS/transparent upgrade. New logic requires a new factory; live clones do not migrate.

- **Implementation locked** — Constructor sets `initialized = true` (`Campaign.sol:61-64`); `NotClone` blocks init on the logic contract.

### Protocol-Type Concerns

**As a Yield Aggregator / Vault:**
- Share-inflation-style first-depositor attack is muted (NFT principal, not ERC4626 shares), but donation still inflates creator-allocatable surplus via `balanceOf` (`Vault.sol:46-52`).
- Withdraw checks solvency after transfer (`Vault.sol:89-93`) — worth confirming CEI ordering vs Id20 callbacks under `nonReentrant`.

**As a reward distributor:**
- Creator allocation is absolute-amount + remainder-to-index-0, not BPS (`Campaign.sol:144-170`); no on-chain check that recipients earned eligibility.

### Temporal Risk Profile

**Deployment & Initialization:**
- `create` / `createDeterministic` initialize in-process (`CampaignFactory.sol:79-98`) — init front-run on the same clone is mitigated; CREATE2 salt griefing of predicted addresses remains.
- Implementation is pre-initialized; clones start `initialized == false` until factory call.

**Market Stress:**
- No oracle/liquidation path; stress surfaces are Id20/gauge pause or claim failure leaving surplus stuck until harvest succeeds, while principal remains withdrawable down to `_solvencyFloor`.

### Composability & Dependency Risks

**Dependency Risk Map:**

> **Id20 (IERC20)** — via `Vault.deposit` / `withdraw` / `_transferAsset`
> - Assumes: standard transfer amounts; no rebase mid-accounting
> - Validates: SafeERC20 wrappers; zero-address at init only
> - Mutability: External (may be upgradeable / pausable / blacklistable)
> - On failure: revert on transfer failure

> **Id20Gauge** — via `Id20Interactions._activateGauge` / `_claimGaugeRewards`
> - Assumes: `id20()` match; `claim` credits this contract; `accountState.claimableReward` truthful
> - Validates: init-time Id20 match; claimable ≠ 0 before claim
> - Mutability: External gauge program
> - On failure: `NoGaugeRewards` / gauge revert — surplus path stalls

> **OpenZeppelin Clones / ERC721 / ReentrancyGuard / SafeERC20** — via factory, registry, vault
> - Assumes: OZ v5.4.0 submodule semantics
> - Validates: N/A (library)
> - Mutability: Pinned submodule
> - On failure: clone/mint/reentrancy assumptions break

**Token Assumptions** *(unvalidated only)*:
- Id20: assumes non-rebasing, no fee-on-transfer — impact if violated: `totalPrincipal` / NFT amounts diverge from real balances
- Id20: assumes transfers do not callback into Campaign beyond `nonReentrant` coverage — impact if violated: cross-function reentrancy surface on registry calls without their own guard

---

## 3. Invariants

> ### 📋 Full invariant map: **[invariants.md](invariants.md)**
>
> A dedicated reference file contains the complete invariant analysis — do not look here for the catalog.
>
> - **18 Enforced Guards** (`G-1` … `G-18`) — per-call preconditions with `Check` / `Location` / `Purpose`
> - **8 Single-Contract Invariants** (`I-1` … `I-8`) — Conservation, Bound, Ratio, StateMachine, Temporal
> - **3 Cross-Contract Invariants** (`X-1` … `X-3`) — caller/callee pairs that cross scope boundaries
> - **2 Economic Invariants** (`E-1` … `E-2`) — higher-order properties deriving from `I-N` + `X-N`
>
> Every inferred block cites a concrete Δ-pair, guard-lift + write-sites, state edge, temporal predicate, or NatSpec quote. The **On-chain=No** blocks are the high-signal ones — each is simultaneously an invariant and a potential bug. Attack-surface bullets above cross-link directly into the relevant blocks (e.g. `[X-3]`, `[I-8]`).

---

## 4. Documentation Quality

| Aspect | Status | Notes |
|--------|--------|-------|
| README | Present | `README.md` — architecture tree, yield flow, deploy commands |
| NatSpec | Present | `@title` / `@notice` / `@dev` / `@inheritdoc` on public surfaces |
| Spec/Whitepaper | Missing | No separate protocol spec beyond README |
| Inline Comments | Adequate | Allocation remainder loop documented in NatSpec (`Campaign.sol:121-126`) |

Doc-stated global properties (per README / NatSpec) treated as `(per spec)` where echoed: creator-only allocation, index-0 remainder, `_solvencyFloor` reserves `allocatedYield`, permissionless gauge claim.

---

## 5. Test Analysis

| Metric | Value | Source |
|--------|-------|--------|
| Test files | 5 (`*.t.sol`) + 2 harness + 2 mocks | File scan |
| Test functions | 35 | File scan |
| Line coverage | 98.37% lines (src files ≥94.87%) | `forge coverage` |
| Branch coverage | 82.61% | `forge coverage` |

### Test Depth

| Category | Count | Contracts Covered |
|----------|-------|-------------------|
| Unit | 35 | Campaign, Vault, Id20Interactions, PositionRegistry, DeployCampaign |
| Stateless Fuzz | 0 | none |
| Stateful Fuzz (Foundry) | 0 | none |
| Formal Verification (Certora) | 0 | none |
| Formal Verification (Halmos) | 0 | none |

### Gaps

- No stateful invariant / Echidna / Medusa suite for `allocatedYield ↔ Σ shareOf` or solvency floor under interleaved deposit/allocate/claim/donate.
- No fork tests against live Id20Gauge.
- No formal verification of conservation Δ-pairs.

---

## 6. Developer & Git History

> Repo shape: normal_dev — 21 commits over 4 days (2026-12-02 → 2026-12-06); analyzed branch: `main` at `86b18c6`.

### Contributors

| Author | Commits | Source Lines (+/-) | % of Source Changes |
|--------|--------:|--------------------|--------------------:|
| newtmex | 21 | +1728 / −1091 | 100% |

### Review & Process Signals

| Signal | Value | Assessment |
|--------|-------|------------|
| Unique contributors | 1 | Single-dev |
| Merge commits | 0 of 21 (0%) | No merge-based peer review signal |
| Repo age | 2026-12-02 → 2026-12-06 | 4 days |
| Recent source activity (30d) | 17 source-touching commits | Entire history is a late burst |
| Test co-change rate | 100% | Every source-touching commit also touched tests (co-modification, not coverage) |

### File Hotspots

| File | Modifications | Note |
|------|-------------:|------|
| src/Rewards.sol (renamed → Campaign) | 9 | Highest churn through vote/lock → creator-allocation rewrite |
| src/Campaign.sol | 7 | Post-rename hotspot |
| src/RewardsFactory.sol (→ CampaignFactory) | 6 | Factory churn with product pivots |
| src/PositionRegistry.sol | 5 | Access-control / fund-flow dangerous area |
| src/interfaces/Vault.sol | 2 | Principal extraction |

### Security-Relevant Commits

| SHA | Date | Subject | Score | Key Signal |
|-----|------|---------|------:|------------|
| 1e28114 | 2026-12-02 | feat: lock sponsor positions to next reward epoch as NFTs | 10 | Guards + access control + transfers (later removed) |
| 1ecbb60 | 2026-12-06 | feat: central PositionRegistry NFT for vault principal | 8 | Access control + fund flows + accounting |
| 40ab383 | 2026-12-06 | feat: creator bps yield allocation without NFT locks | 8 | Large rewrite; removes runtime guards; access control |
| 1b28a48 | 2026-12-04 | feat: weekly equal-share vote and per-winner yield claims | 8 | Accounting + transfers (superseded) |
| 8e0d044 | 2026-12-06 | refactor: extract principal accounting into Vault | 6 | Fund-flow extraction |
| d753b22 | 2026-12-02 | feat: add Rewards vault for sponsor Id20 principal vs yield | 6 | Initial vault accounting |

### Dangerous Area Evolution

| Security Area | Commits | Key Files |
|--------------|--------:|-----------|
| access_control | 5 | PositionRegistry.sol |
| fund_flows | 2 | interfaces/Vault.sol |

### Forked Dependencies

| Library | Path | Upstream | Status | Notes |
|---------|------|----------|--------|-------|
| openzeppelin-contracts | lib/openzeppelin-contracts | OpenZeppelin | Submodule | v5.4.0 pin; multi-pragma tree normal for OZ |

### Technical Debt Markers

None detected (`TODO`/`FIXME`/`HACK`/`XXX` count = 0).

### Security Observations

- **Single-developer dominance** — newtmex authored 100% of source line changes.
- **No merge commits** — no on-branch peer-review signal across 21 commits.
- **4-day product pivot** — vote/lock NFT design (`1e28114`, `1b28a48`) replaced by creator allocation (`40ab383`) then Vault/Id20Interactions extract.
- **100% test co-change** — every source commit touched tests; residual risk is missing fuzz/invariant categories, not untested commits.
- **Access-control hotspot** — PositionRegistry changed in 5 dangerous-area commits including `1ecbb60` / `40ab383`.
- **Large rewrite without residual TODOs** — `40ab383` (−602 lines class) removed locks/voting cleanly on current `main`.

### Cross-Reference Synthesis

- **Campaign/Rewards is #1 churn and #1 allocation surface** — git hotspot + `allocateRewards` remainder semantics → highest-leverage review: `Campaign.sol:127-173` with [I-2](invariants.md#i-2)/[I-7](invariants.md#i-7).
- **PositionRegistry access_control commits align with X-2** — mint/reduce isolation under shared registry is the cross-clone trust boundary.
- **Solvency floor introduced with Vault extract (`8e0d044`) + allocatedYield reserve** — pairs with [X-1](invariants.md#x-1)/[E-1](invariants.md#e-1) for withdraw-vs-claim ordering review.

---

## X-Ray Verdict

**FRAGILE** — Unit tests are thorough (35 passing, ~98% line coverage) and roles are clear, but there is no fuzz/invariant/formal layer and no timelock/pause around the immutable creator allocator after a 4-day single-dev rewrite.

**Structural facts:**
1. 392 in-scope nSLOC across Factory, Campaign (Vault + Id20Interactions), and PositionRegistry.
2. 35 unit tests, 0 fuzz / 0 Foundry invariant / 0 formal verification; forge coverage 98.37% lines / 82.61% branches.
3. Single developer (newtmex) authored 100% of source changes across 21 commits in 4 days; 0 merge commits.
4. No Ownable admin, pause, or upgrade path; creator and gauge/Id20 wiring are one-shot per clone.
5. EIP-1167 clones share one PositionRegistry; implementation is init-locked at construction.
