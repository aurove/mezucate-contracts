# mezucate-contracts

Foundry workspace for **Mezucate** smart contracts.

## Architecture

```
CampaignFactory
├── PositionRegistry (shared ERC721 mPOS — principal source of truth)
└── Campaign clones (per Id20 + maxRecipients; creator = factory caller)
    ├── Vault (Id20 custody + totalPrincipal; mint/reduce via registry)
    └── Id20Interactions (abstract gauge read/write)
```

- **`PositionRegistry`**: shared per-deposit NFTs; `amountOf` / `vaultOf` hold principal; transferable; no lock epochs
- **`Vault`**: pulls Id20 on `deposit` (mints NFT), `withdraw(tokenId, amount)` reduces/burns; keeps `totalPrincipal` + `accruedYield`
- **`Id20Interactions`**: abstract Id20 gauge wiring — match check, activate, claimable, claim
- **`Campaign`**: EIP-1167 clone extending both; creator yield allocation + multi-epoch claim
- **`maxRecipients`**: set at campaign create, `1…64`; max length of an `allocateRewards` recipient list
- **`creator`**: factory `create` / `createDeterministic` caller; sole allocator
- Withdrawals keep `allocatedYield` reserved via `_solvencyFloor`
- Id20 transfer checkpointing / upstream `Id20.claimRewards` stay external
- Permissionless `claimGaugeRewards` pulls this campaign's gauge accrual into the vault
- Yield flow:
  - creator `allocateRewards(recipients, amounts)` assigns **all unallocated yield** for the current epoch (may repeat as new surplus arrives)
  - `unallocatedYield` excludes `allocatedYield`, so prior `shareOf` is not overwritten
  - indices `n-1..1` get `amounts[i]` (capped by remaining available yield); **index 0 always gets the remainder** (`amounts[0]` unused)
  - duplicates are allowed within one call (shares accumulate); allocation does not use creator principal
  - recipients `claim(epochs[])` to pull their recorded `shareOf` across one or more epochs

```bash
ID20=0x… ID20_GAUGE=0x… MAX_RECIPIENTS=8 \
  forge script script/DeployCampaign.s.sol --rpc-url $RPC --broadcast

forge build && forge test
```

## Tooling

- solc `0.8.28`, EVM `cancun`, optimizer `200`, `via_ir`
- forge-std `v1.16.1`, OpenZeppelin `v5.4.0`
