# mezucate-contracts

Foundry workspace for **Mezucate** smart contracts.

## Architecture

```
RewardsFactory
├── PositionRegistry (central ERC721 `mPOS`)  ← all positions live here
└── Rewards clones (per Id20 + lockEpochs + maxRecipients)
    ← hold Id20 / weekly yield vote + per-winner claim
```

- **`PositionRegistry`**: single NFT registry — ownership, amount, unlock epoch (source of truth)
- **`Rewards`**: EIP-1167 clone per system; holds Id20, `totalPrincipal` for yield split
- **`lockEpochs`**: set at system create, `1…26` weekly epochs (max ≈ 6 months)
- **`maxRecipients`**: set at system create, `1…64`; max ballot size and equal-share eligibility divisor
- Positions transfer on the registry; no per-owner principal mirror on Rewards
- Id20 transfer checkpointing / upstream `Id20.claimRewards` stay external
- Permissionless `claimGaugeRewards` pulls this system's gauge accrual into the vault
- Weekly yield flow:
  - locked position owners `vote` once per epoch; weight is 1:1 with the tokenId amount (unlocked positions cannot vote)
  - ballot length ∈ `[1, maxRecipients]`; any non-zero address may be named (vote introduces candidates)
  - live midpoint `eligibilityThreshold = ceil(totalVotes / maxRecipients)` rises as votes pile up
  - eligible iff `votesFor * maxRecipients >= totalVotes` (at most `maxRecipients` can clear the bar)
  - when an epoch ends, unallocated surplus locks into that epoch's pot if it had votes
  - eligibles claim via permissionless `claim(epoch, recipient)`, pro-rata by eligible weight

```bash
ID20=0x… ID20_GAUGE=0x… LOCK_EPOCHS=4 MAX_RECIPIENTS=8 \
  forge script script/DeployRewards.s.sol --rpc-url $RPC --broadcast

forge build && forge test
```

## Tooling

- solc `0.8.28`, EVM `cancun`, optimizer `200`, `via_ir`
- forge-std `v1.16.1`, OpenZeppelin `v5.4.0`
