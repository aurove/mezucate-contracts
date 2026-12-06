# mezucate-contracts

Foundry workspace for **Mezucate** smart contracts.

## Architecture

```
CampaignFactory
└── Campaign clones (per Id20 + maxRecipients; creator = factory caller)
    ← hold Id20 / creator yield allocation + multi-epoch claim
```

- **`Campaign`**: EIP-1167 clone per system; holds Id20, tracks `principalOf` / `totalPrincipal` for yield split
- **`maxRecipients`**: set at system create, `1…64`; max length of an `allocateRewards` recipient list
- **`creator`**: factory `create` / `createDeterministic` caller; sole allocator
- Sponsors deposit and withdraw anytime (no NFT positions, no lock epochs)
- Id20 transfer checkpointing / upstream `Id20.claimRewards` stay external
- Permissionless `claimGaugeRewards` pulls this system's gauge accrual into the vault
- Yield flow:
  - creator `allocateRewards(recipients, weightsBps)` assigns **all unallocated yield** for the current epoch
  - indices `n-1..1` get `amount * bps / BPS` (capped by remaining); **index 0 always gets the remainder** — no total-bps sum check
  - duplicates are allowed (shares accumulate); allocation does not use creator principal
  - recipients `claim(epochs[])` to pull their recorded `shareOf` across one or more epochs

```bash
ID20=0x… ID20_GAUGE=0x… MAX_RECIPIENTS=8 \
  forge script script/DeployCampaign.s.sol --rpc-url $RPC --broadcast

forge build && forge test
```

## Tooling

- solc `0.8.28`, EVM `cancun`, optimizer `200`, `via_ir`
- forge-std `v1.16.1`, OpenZeppelin `v5.4.0`
