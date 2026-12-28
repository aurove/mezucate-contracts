# Entry Point Map

> Mezucate | 11 entry points | 5 permissionless | 5 role-gated | 0 admin-only (+ 1 initializer)

---

## Protocol Flow Paths

### Setup (Anyone → Factory)

`CampaignFactory.constructor()` → `create(id20, gauge, maxRecipients)` / `createDeterministic(..., salt)`
→ `Campaign.initialize(...)` → `PositionRegistry.registerCampaign(campaign)` → `gauge.activate()`
◄── `id20` / `gauge` non-zero; `gauge.id20() == id20`; `maxRecipients ∈ [1, 64]`

### Sponsor Flow

`[create above]` → (optional) BTC/MEZO Earn wrap **or** MUSD→Id20 CL swap to wallet → Id20 `approve(campaign)` → `Campaign.deposit(amount)` → mPOS
├─→ `Campaign.withdraw(tokenId, amount)`  ◄── caller owns mPOS; `vaultOf == campaign`; post-balance ≥ floor
└─→ mPOS `transferFrom` / `safeTransferFrom`  ◄── moves withdraw rights; vault `totalPrincipal` unchanged

### Donate Flow (unsolicited Id20)

Anyone → (BTC/MEZO) Ledger `depositErc20` → wrap ERC-1155 → Id20 `transfer(campaign, amount)`
**or** Mezo CL `exactInput(Single)` with `recipient = campaign` (e.g. MUSD → Id20)
→ raises `accruedYield` / `unallocatedYield` (balance − `totalPrincipal`); **no** mPOS minted; **not** withdrawable as principal
→ then same Yield Flow as gauge surplus

### Yield Flow

`[deposit above]` and/or `[donate above]` → (optional) `Anyone.claimGaugeRewards()`  ◄── gauge `claimableReward > 0`
→ `Creator.allocateRewards(recipients, amounts)`  ◄── `unallocatedYield > 0`; ballot length valid
→ `Anyone.claim(recipient)`  ◄── `shareOf[recipient] > 0`; Id20 paid to recipient

### Registry (internal to create / deposit / withdraw)

`[factory create]` → `registerCampaign` (`onlyFactory`)
`[deposit]` → `mint` (`onlyCampaign`)
`[withdraw]` → `reduceAmount` (`onlyCampaign`)

---

## Permissionless

### `CampaignFactory.create()`

| Aspect | Detail |
|--------|--------|
| Visibility | external |
| Caller | Anyone |
| Parameters | `id20_` (user-controlled), `gauge_` (user-controlled), `maxRecipients_` (user-controlled) |
| Call chain | `→ Clones.clone → Campaign.initialize → PositionRegistry.registerCampaign → gauge.activate` |
| State modified | `isCampaign[campaign]`, `_campaignsById20[id20]`; clone: `initialized`, `asset`, `registry`, `gauge`, `maxRecipients`, `creator` |
| Value flow | None (clone setup) |
| Reentrancy guard | no (initialize path has no nonReentrant; gauge.activate external) |

### `CampaignFactory.createDeterministic()`

| Aspect | Detail |
|--------|--------|
| Visibility | external |
| Caller | Anyone |
| Parameters | `id20_`, `gauge_`, `maxRecipients_`, `salt` (all user-controlled) |
| Call chain | `→ Clones.cloneDeterministic → Campaign.initialize → PositionRegistry.registerCampaign → gauge.activate` |
| State modified | Same as `create` at CREATE2 address |
| Value flow | None |
| Reentrancy guard | no |

### `Campaign.deposit()` *(inherited Vault)*

| Aspect | Detail |
|--------|--------|
| Visibility | external, nonReentrant |
| Caller | Sponsor (any address with Id20 + approval) |
| Parameters | `amount` (user-controlled) |
| Call chain | `→ asset.safeTransferFrom → PositionRegistry.mint → totalPrincipal +=` |
| State modified | `totalPrincipal`; registry `_amountOf`, `_vaultOf`, `nextId`, ERC721 ownership |
| Value flow | ERC-20: sponsor → Campaign |
| Reentrancy guard | yes |

### `Campaign.claimGaugeRewards()`

| Aspect | Detail |
|--------|--------|
| Visibility | external, nonReentrant |
| Caller | Anyone (keeper / sponsor / creator) |
| Parameters | none |
| Call chain | `→ Id20Interactions._claimGaugeRewards → gauge.claim(this)` |
| State modified | Id20 balance of Campaign increases; no principal / share storage writes |
| Value flow | Id20: gauge → Campaign (surplus) |
| Reentrancy guard | yes |

### `Campaign.claim(address recipient)`

| Aspect | Detail |
|--------|--------|
| Visibility | external, nonReentrant |
| Caller | Anyone |
| Parameters | `recipient` (user-controlled) |
| Call chain | `→ zero shareOf[recipient] → allocatedYield -= → id20.safeTransfer(recipient)` |
| State modified | `shareOf[recipient]`, `allocatedYield` |
| Value flow | Id20: Campaign → recipient (never caller) |
| Reentrancy guard | yes |

---

## Role-Gated

### Creator

#### `Campaign.allocateRewards()`

| Aspect | Detail |
|--------|--------|
| Visibility | external, nonReentrant; `msg.sender == creator` |
| Caller | Campaign creator (set at initialize) |
| Parameters | `recipients_[]` (creator-provided), `amounts[]` (creator-provided; `amounts[0]` unused) |
| Call chain | `→ unallocatedYield → shareOf[r] += → allocatedYield += available` |
| State modified | `shareOf[*]`, `allocatedYield` |
| Value flow | None (accounting only; Id20 stays in vault) |
| Reentrancy guard | yes |

### Position owner (mPOS)

#### `Campaign.withdraw()` *(inherited Vault)*

| Aspect | Detail |
|--------|--------|
| Visibility | external, nonReentrant; `ownerOf(tokenId) == msg.sender` |
| Caller | Current mPOS owner |
| Parameters | `tokenId` (user-controlled), `amount` (user-controlled) |
| Call chain | `→ registry.reduceAmount → totalPrincipal -= → asset.safeTransfer → solvency check` |
| State modified | `totalPrincipal`; registry `_amountOf` / burn |
| Value flow | Id20: Campaign → sponsor |
| Reentrancy guard | yes |

### Factory

#### `PositionRegistry.registerCampaign()`

| Aspect | Detail |
|--------|--------|
| Visibility | external, `onlyFactory` |
| Caller | `CampaignFactory` during create |
| Parameters | `campaign` (protocol-derived clone address) |
| Call chain | `→ isCampaign[campaign] = true` |
| State modified | `isCampaign` |
| Value flow | None |
| Reentrancy guard | no |

### Campaign (registered vault)

#### `PositionRegistry.mint()`

| Aspect | Detail |
|--------|--------|
| Visibility | external, `onlyCampaign` |
| Caller | Registered Campaign via `deposit` |
| Parameters | `to` (sponsor), `amount` (deposit amount) |
| Call chain | `→ _safeMint → _amountOf / _vaultOf writes` |
| State modified | `nextId`, `_amountOf`, `_vaultOf`, ERC721 |
| Value flow | None (ERC-20 already pulled by Vault) |
| Reentrancy guard | no |

#### `PositionRegistry.reduceAmount()`

| Aspect | Detail |
|--------|--------|
| Visibility | external, `onlyCampaign` |
| Caller | Registered Campaign via `withdraw` |
| Parameters | `tokenId`, `amount` |
| Call chain | `→ reduce or burn position` |
| State modified | `_amountOf`, `_vaultOf`, possibly burn |
| Value flow | None |
| Reentrancy guard | no |

---

## Admin-Only

None. No `Ownable`, `AccessControl`, pause, or upgrade admin. Privileged surface is limited to per-campaign immutable `creator` and factory/campaign registry gates above.

---

## Initialization

### `Campaign.initialize()`

| Aspect | Detail |
|--------|--------|
| Visibility | external; one-shot (`!initialized`); `NotClone` on implementation |
| Caller | `CampaignFactory` in the same transaction as `create` / `createDeterministic` |
| Parameters | `id20_`, `gauge_`, `maxRecipients_`, `creator_`, `registry_` (factory-provided; `creator_ = factory msg.sender`) |
| Call chain | `→ _setAsset / _setRegistry / _setGauge → _requireGaugeId20 → _activateGauge` |
| State modified | `initialized`, `asset`, `registry`, `gauge`, `maxRecipients`, `creator` |
| Value flow | None |
| Reentrancy guard | no |
