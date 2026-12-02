# mezucate-contracts

Foundry workspace for **Mezucate** smart contracts.

## Architecture

```
RewardsFactory
├── PositionRegistry (central ERC721 `mPOS`)  ← all positions live here
└── Rewards clones (per Id20 + lockEpochs)    ← hold Id20 / yield accounting
```

- **`PositionRegistry`**: single NFT registry — ownership, amount, unlock epoch (source of truth)
- **`Rewards`**: EIP-1167 clone per system; holds Id20, `totalPrincipal` for yield split only
- **`lockEpochs`**: set at system create, `1…26` weekly epochs (max ≈ 6 months)
- Positions transfer on the registry; no per-owner principal mirror on Rewards
- Id20 transfer checkpointing / upstream `Id20.claimRewards` stay external
- Permissionless `claimGaugeRewards` pulls this system's gauge accrual into the vault (yield stays)

```bash
ID20=0x… ID20_GAUGE=0x… LOCK_EPOCHS=4 \
  forge script script/DeployRewards.s.sol --rpc-url $RPC --broadcast

forge build && forge test
```

## Tooling

- solc `0.8.28`, EVM `cancun`, optimizer `200`, `via_ir`
- forge-std `v1.16.1`, OpenZeppelin `v5.4.0`
