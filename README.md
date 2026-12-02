# mezucate-contracts

Foundry workspace for **Mezucate** smart contracts.

## Rewards

`Rewards` accepts **one Id20** from many sponsors:

- Sponsors `deposit` Id20 (principal tracked per address)
- Sponsors `withdraw` only their remaining principal
- `checkpoint` harvests Id20 gauge yield into the contract; surplus Id20 stays as accrued yield
- The contract calls `gauge.activate()` in the constructor so held Id20 is reward-eligible

```bash
forge build
forge test
forge fmt
```

## Tooling

- solc `0.8.28`, EVM `cancun`
- optimizer on, `runs = 200`, `via_ir = true`
- `forge-std` `v1.16.1`
- OpenZeppelin Contracts `v5.4.0` (SafeERC20 / ReentrancyGuard)

## Layout

```
src/           Rewards + minimal Id20/gauge interfaces
test/          Foundry tests + mocks
script/        deploy scripts
lib/           forge dependencies (git submodules)
```

Parent project: [`aurove/mezucate`](https://github.com/aurove/mezucate) (this repo is nested at `contracts/`).
