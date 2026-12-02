# mezucate-contracts

Foundry workspace for **Mezucate** smart contracts.

## Rewards systems

`RewardsFactory` deploys **EIP-1167 clones** of `Rewards`. Each clone is a separate sponsor system:

- Own address and storage
- One Id20 + matching Id20 gauge
- **`lockEpochs` set at initialize** — each deposit locks for that many weekly epochs (`1 … 26`, max ≈ 6 months)
- `deposit` mints a transferable position NFT with `unlockEpoch = currentEpoch + lockEpochs`
- After unlock, `withdraw(tokenId, amount)` returns principal only; `checkpoint` harvests gauge yield that stays in that clone

```bash
ID20=0x… ID20_GAUGE=0x… LOCK_EPOCHS=4 \
  forge script script/DeployRewards.s.sol --rpc-url $RPC --broadcast

cast send $FACTORY "create(address,address,uint256)" $ID20 $GAUGE 4
```

```bash
forge build
forge test
forge fmt
```

## Tooling

- solc `0.8.28`, EVM `cancun`
- optimizer on, `runs = 200`, `via_ir = true`
- `forge-std` `v1.16.1`
- OpenZeppelin Contracts `v5.4.0`

Parent project: [`aurove/mezucate`](https://github.com/aurove/mezucate).
