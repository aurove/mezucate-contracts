# mezucate-contracts

Foundry workspace for **Mezucate** smart contracts.

## Rewards systems

`RewardsFactory` deploys **EIP-1167 clones** of `Rewards`. Each clone is a separate sponsor system:

- Own address and storage (principal / yield accounting)
- One Id20 + matching Id20 gauge
- Sponsors `deposit` / `withdraw` principal only; `checkpoint` harvests gauge yield that stays in that clone
- Clone calls `gauge.activate()` during `initialize`

```bash
# Deploy factory (and optionally one system)
ID20=0x… ID20_GAUGE=0x… forge script script/DeployRewards.s.sol --rpc-url $RPC --broadcast

# Or from an existing factory
cast send $FACTORY "create(address,address)" $ID20 $GAUGE
cast send $FACTORY "createDeterministic(address,address,bytes32)" $ID20 $GAUGE $SALT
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
- OpenZeppelin Contracts `v5.4.0` (Clones, SafeERC20, ReentrancyGuard)

## Layout

```
src/           Rewards, RewardsFactory, minimal Id20/gauge interfaces
test/          Foundry tests + mocks
script/        deploy scripts
lib/           forge dependencies (git submodules)
```

Parent project: [`aurove/mezucate`](https://github.com/aurove/mezucate) (this repo is nested at `contracts/`).
