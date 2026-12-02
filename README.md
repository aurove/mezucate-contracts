# mezucate-contracts

Foundry workspace for **Mezucate** smart contracts.

## Architecture

```
RewardsFactory
├── PositionRegistry (central ERC721 `mPOS`)  ← all positions live here
└── Rewards clones (per Id20 + lockEpochs)    ← hold Id20 / yield accounting
```

- **`PositionRegistry`**: single NFT registry for every sponsor position across all systems
- **`Rewards`**: EIP-1167 clone per sponsor system; deposits mint on the registry; withdraw burns/reduces there
- **`lockEpochs`**: set at system create, `1…26` weekly epochs (max ≈ 6 months)
- Positions are transferable on the registry; lock and system binding travel with the NFT
- Gauge yield harvested via `checkpoint` stays in the Rewards clone

```bash
ID20=0x… ID20_GAUGE=0x… LOCK_EPOCHS=4 \
  forge script script/DeployRewards.s.sol --rpc-url $RPC --broadcast

forge build && forge test
```

## Tooling

- solc `0.8.28`, EVM `cancun`, optimizer `200`, `via_ir`
- forge-std `v1.16.1`, OpenZeppelin `v5.4.0`
