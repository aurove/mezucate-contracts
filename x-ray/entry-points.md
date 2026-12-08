# Entry Point Map

> Mezucate | 11 entry points | 6 permissionless | 4 role-gated | 0 admin-only | 1 initialization

---

## Protocol Flow Paths

### Setup (Anyone → Factory)

`CampaignFactory.create()` / `createDeterministic()` → `Campaign.initialize()` → `PositionRegistry.registerCampaign()` → `gauge.activate()`

### Sponsor Flow

`[factory create above]` → `Campaign.deposit()` → `PositionRegistry.mint()`
                              ├─→ `Campaign.withdraw()` → `PositionRegistry.reduceAmount()`  ◄── caller owns NFT; balance ≥ totalPrincipal + allocatedYield
                              └─→ NFT `transfer` / `safeTransfer` (OZ ERC721)  ◄── moves withdraw rights; vault `totalPrincipal` unchanged

### Yield Intake (Anyone)

`[campaign activated above]` → `Campaign.claimGaugeRewards()` → `Id20Gauge.claim`  ◄── claimableReward > 0

### Creator Allocation

`[unallocatedYield > 0]` → `Campaign.allocateRewards(recipients, amounts)`  ◄── msg.sender == creator; may repeat whenever new surplus arrives

### Recipient Claim

`[allocateRewards above]` → `Campaign.claim(recipient)`  ◄── permissionless; shareOf[recipient] > 0; pays and clears that recipient's full balance

---

## Permissionless

### `CampaignFactory.create()`

| Aspect | Detail |
|--------|--------|
| Visibility | external |
| Caller | Anyone (becomes campaign `creator`) |
| Parameters | id20_ (user-controlled), gauge_ (user-controlled), maxRecipients_ (user-controlled) |
| Call chain | `→ Clones.clone → Campaign.initialize → PositionRegistry.registerCampaign → gauge.activate` |
| State modified | `isCampaign[campaign]`, `_campaignsById20[id20]`, clone init state, registry `isCampaign` |
| Value flow | None |
| Reentrancy guard | no |

### `CampaignFactory.createDeterministic()`

| Aspect | Detail |
|--------|--------|
| Visibility | external |
| Caller | Anyone (becomes campaign `creator`) |
| Parameters | id20_ (user-controlled), gauge_ (user-controlled), maxRecipients_ (user-controlled), salt (user-controlled) |
| Call chain | `→ Clones.cloneDeterministic → Campaign.initialize → PositionRegistry.registerCampaign → gauge.activate` |
| State modified | Same as `create`, address derived from salt |
| Value flow | None |
| Reentrancy guard | no |

### `Campaign.deposit()` *(inherited from Vault)*

| Aspect | Detail |
|--------|--------|
| Visibility | external, nonReentrant |
| Caller | Sponsor |
| Parameters | amount (user-controlled) |
| Call chain | `→ id20.safeTransferFrom → PositionRegistry.mint → totalPrincipal +=` |
| State modified | `totalPrincipal`, registry `_amountOf` / `_vaultOf` / `nextId`, ERC721 ownership |
| Value flow | Id20: sponsor → Campaign |
| Reentrancy guard | yes |

### `Campaign.withdraw()` *(inherited from Vault)*

| Aspect | Detail |
|--------|--------|
| Visibility | external, nonReentrant |
| Caller | Position NFT owner |
| Parameters | tokenId (user-controlled), amount (user-controlled) |
| Call chain | `→ PositionRegistry.reduceAmount → totalPrincipal -= → id20.safeTransfer → solvency check` |
| State modified | `totalPrincipal`, registry position amount or burn |
| Value flow | Id20: Campaign → sponsor |
| Reentrancy guard | yes |

### `Campaign.claimGaugeRewards()`

| Aspect | Detail |
|--------|--------|
| Visibility | external, nonReentrant |
| Caller | Anyone (keeper / user) |
| Parameters | none |
| Call chain | `→ Id20Interactions._claimGaugeRewards → gauge.claim(this)` |
| State modified | External gauge state; Campaign Id20 balance increases (no yield ledger write) |
| Value flow | Id20 rewards: gauge → Campaign |
| Reentrancy guard | yes |

### `Campaign.claim(address recipient)`

| Aspect | Detail |
|--------|--------|
| Visibility | external, nonReentrant |
| Caller | Anyone (permissionless settle) |
| Parameters | `recipient` — address whose `shareOf` is paid out |
| Call chain | `→ read and zero shareOf[recipient] → allocatedYield -= → Vault._transferAsset(recipient)` |
| State modified | `shareOf[recipient]`, `allocatedYield` |
| Value flow | Id20: Campaign → recipient (never the caller) |
| Event | `YieldClaimed(recipient, amount)` |
| Reentrancy guard | yes |

---

## Role-Gated

### `creator`

#### `Campaign.allocateRewards()`

| Aspect | Detail |
|--------|--------|
| Visibility | external, nonReentrant; `msg.sender == creator` |
| Caller | Campaign creator (set at initialize; immutable) |
| Parameters | recipients_ (user-controlled), amounts (user-controlled; `amounts[0]` unused) |
| Call chain | `→ unallocatedYield → credit recipient shareOf balances → allocatedYield += available` |
| State modified | `shareOf`, `allocatedYield` |
| Events | `YieldAllocated(recipient, amount)` once per nonzero share credit |
| Value flow | None (accounting only) |
| Reentrancy guard | yes |

### `onlyFactory`

#### `PositionRegistry.registerCampaign()`

| Aspect | Detail |
|--------|--------|
| Visibility | external, onlyFactory |
| Caller | CampaignFactory (immutable `factory`) |
| Parameters | campaign (protocol-derived from clone) |
| Call chain | `→ isCampaign[campaign] = true` |
| State modified | `isCampaign` |
| Value flow | None |
| Reentrancy guard | no |

### `onlyCampaign`

#### `PositionRegistry.mint()`

| Aspect | Detail |
|--------|--------|
| Visibility | external, onlyCampaign |
| Caller | Registered Campaign via `deposit` |
| Parameters | to (protocol-derived sponsor), amount (user-controlled via deposit) |
| Call chain | `→ _amountOf / _vaultOf write → _safeMint` |
| State modified | `nextId`, `_amountOf`, `_vaultOf`, ERC721 |
| Value flow | None (Id20 already pulled by Vault) |
| Reentrancy guard | no |

#### `PositionRegistry.reduceAmount()`

| Aspect | Detail |
|--------|--------|
| Visibility | external, onlyCampaign |
| Caller | Owning Campaign via `withdraw` |
| Parameters | tokenId (user-controlled), amount (user-controlled) |
| Call chain | `→ WrongVault check → reduce or burn` |
| State modified | `_amountOf`, optionally burn `_vaultOf` + ERC721 |
| Value flow | None (Id20 sent by Vault after) |
| Reentrancy guard | no |

---

## Admin-Only

None. No `Ownable`, `AccessControl`, pause, or upgrade authority in scope.

---

## Initialization

### `Campaign.initialize()`

| Aspect | Detail |
|--------|--------|
| Visibility | external; one-shot (`AlreadyInitialized` / `NotClone`) |
| Caller | CampaignFactory in the same transaction as clone (permissionless if a clone were left uninitialized) |
| Parameters | id20_, gauge_, maxRecipients_, creator_, registry_ (factory-provided) |
| Call chain | `→ _setId20 → _setRegistry → _setGauge → _requireGaugeId20 → _activateGauge` |
| State modified | `initialized`, `id20`, `registry`, `gauge`, `maxRecipients`, `creator` |
| Value flow | None |
| Reentrancy guard | no |
