# mezucate-contracts

Foundry workspace for **Mezucate** smart contracts.

## Rewards systems

`RewardsFactory` deploys **EIP-1167 clones** of `Rewards`. Each clone is a separate sponsor system:

- Own address and storage
- One Id20 + matching Id20 gauge
- `deposit` mints a **transferable position NFT** locked until the **next weekly reward epoch** (`block.timestamp / 1 weeks + 1`, same cadence as Id20Gauge eligibility)
- After unlock, `withdraw(tokenId, amount)` returns principal only; `checkpoint` harvests gauge yield that stays in that clone
- Positions transfer with standard ERC721 `transferFrom` / `safeTransferFrom` (lock travels with the NFT)

```bash
# Deploy factory (and optionally one system)
ID20=0x… ID20_GAUGE=0x… forge script script/DeployRewards.s.sol --rpc-url $RPC --broadcast

cast send $FACTORY "create(address,address)" $ID20 $GAUGE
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

## Layout

```
src/           Rewards, RewardsFactory, minimal Id20/gauge interfaces
test/          Foundry tests + mocks
script/        deploy scripts
lib/           forge dependencies (git submodules)
```

Parent project: [`aurove/mezucate`](https://github.com/aurove/mezucate) (this repo is nested at `contracts/`).
