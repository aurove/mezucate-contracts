# mezucate-contracts

Foundry workspace for **Mezucate** smart contracts.

## Architecture

```
CampaignFactory
└── Campaign clones (per Id20 + maxRecipients; creator = factory caller)
    ├── Vault (abstract principal accounting)
    └── Id20Interactions (abstract gauge read/write)
```

- **`Vault`**: abstract principal ledger — `deposit` / `withdraw`, `principalOf`, `totalPrincipal`, `accruedYield`
- **`Id20Interactions`**: abstract Id20 gauge wiring — match check, activate, claimable, claim
- **`Campaign`**: EIP-1167 clone extending both; creator yield allocation + multi-epoch claim
- **`maxRecipients`**: set at system create, `1…64`; max length of an `allocateRewards` recipient list
- **`creator`**: factory `create` / `createDeterministic` caller; sole allocator
- Sponsors deposit and withdraw anytime (no NFT positions, no lock epochs); withdrawals keep `allocatedYield` reserved
- Id20 transfer checkpointing / upstream `Id20.claimRewards` stay external
- Permissionless `claimGaugeRewards` pulls this system's gauge accrual into the vault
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
