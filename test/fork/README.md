# Mezo mainnet fork E2E

End-to-end tests that fork **Mezo mainnet (31612)**, deposit through **Aurove Earn** (`Ledger.depositErc20` → managed tranche), **wrap to live Id20** (avBTCm / avMEZOm), then exercise a freshly deployed **mezucate `CampaignFactory`** against the live Id20 gauges.

## Opt-in

Default `forge test` **skips** these tests. Enable with:

```bash
cd mezucate/contracts
FORK_TESTS=1 forge test --match-path 'test/fork/*' -vvv
```

Optional env:

| Var | Default |
|-----|---------|
| `FORK_RPC_URL` / `MEZO_MAINNET_RPC_URL` | `https://rpc-internal.mezo.org` |
| `FORK_BLOCK` | pinned in `MainnetForkFixture.sol` |

## Flow

```text
mint shim BTC|MEZO → ledger.depositErc20 → ERC-1155 tranche
  → safeTransferFrom(tranche → Id20) → Id20 ERC20
  → Campaign.deposit / withdraw / allocateRewards / claim / claimGaugeRewards
```

BTC/MEZO are etched with a mintable ERC20 under forge (live precompiles break `deal` / pulls).

## Files

- `MainnetForkFixture.sol` — fork, addresses, Earn+wrap helpers
- `MezucateEarnE2E.t.sol` — avBTCm + avMEZOm full Campaign flows
- `interfaces/` — minimal Ledger / Id20 / gauge ABIs (no `packages/core` imports)
