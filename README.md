# mezucate-contracts

Foundry workspace for **Mezucate** smart contracts.

## Tooling

- solc `0.8.28`, EVM `cancun`
- optimizer on, `runs = 200`, `via_ir = true`
- `forge-std` `v1.16.1`
- OpenZeppelin Contracts `v5.4.0`

## Commands

```bash
forge build
forge test
forge fmt
```

## Layout

```
src/       contracts
test/      Foundry tests
script/    deploy / ops scripts
lib/       forge dependencies (git submodules)
```

Parent project: [`aurove/mezucate`](https://github.com/aurove/mezucate) (this repo is nested at `contracts/`).
