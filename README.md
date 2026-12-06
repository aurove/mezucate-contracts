# mezucate-contracts

Foundry workspace for **Mezucate** smart contracts: factory-deployed Campaign clones that custody Id20 principal as transferable position NFTs and let a fixed creator allocate accrued Id20Gauge yield to recipients by absolute amounts per weekly epoch.

## Architecture

```
CampaignFactory
├── PositionRegistry (shared ERC721 mPOS — principal source of truth)
└── Campaign clones (per Id20 + maxRecipients; creator = factory caller)
    ├── Vault (Id20 custody + totalPrincipal; mint/reduce via registry)
    └── Id20Interactions (abstract gauge read/write)
```

- **`PositionRegistry`**: shared per-deposit NFTs; `amountOf` / `vaultOf` hold principal; transferable; no lock epochs
- **`Vault`**: pulls Id20 on `deposit` (mints NFT), `withdraw(tokenId, amount)` reduces/burns; keeps `totalPrincipal` + `accruedYield`
- **`Id20Interactions`**: abstract Id20 gauge wiring — match check, activate, claimable, claim
- **`Campaign`**: EIP-1167 clone extending both; creator yield allocation + multi-epoch claim
- **`maxRecipients`**: set at campaign create, `1…64`; max length of an `allocateRewards` recipient list
- **`creator`**: factory `create` / `createDeterministic` caller; sole allocator
- Withdrawals keep `allocatedYield` reserved via `_solvencyFloor`
- Id20 transfer checkpointing / upstream `Id20.claimRewards` stay external
- Permissionless `claimGaugeRewards` pulls this campaign's gauge accrual into the vault
- Yield flow:
  - creator `allocateRewards(recipients, amounts)` assigns **all unallocated yield** for the current epoch (may repeat as new surplus arrives)
  - `unallocatedYield` excludes `allocatedYield`, so prior `shareOf` is not overwritten
  - indices `n-1..1` get `amounts[i]` (capped by remaining available yield); **index 0 always gets the remainder** (`amounts[0]` unused)
  - duplicates are allowed within one call (shares accumulate); allocation does not use creator principal
  - recipients `claim(epochs[])` to pull their recorded `shareOf` across one or more epochs

## Develop

```bash
forge build && forge test
```

```bash
ID20=0x… ID20_GAUGE=0x… MAX_RECIPIENTS=8 \
  forge script script/DeployCampaign.s.sol --rpc-url $RPC --broadcast
```

Unit tests live under `test/` (`Campaign`, `Vault`, `Id20Interactions`, `PositionRegistry`, `DeployCampaign`).

### Mainnet fork E2E (Earn → Id20 → Campaign)

Opt-in Mezo mainnet fork suite under [`test/fork/`](./test/fork/): Aurove Ledger `depositErc20` (managed Earn tranche) → wrap to live avBTCm / avMEZOm → exercise a fresh mezucate `CampaignFactory` against live Id20 gauges.

```bash
FORK_TESTS=1 forge test --match-path 'test/fork/*' -vvv
```

See [`test/fork/README.md`](./test/fork/README.md) for RPC / block overrides.

## Audit & security readiness

Pre-audit and fuzzing artifacts for this package:

### x-ray (static readiness)

| File | Contents |
|------|----------|
| [`x-ray/x-ray.md`](./x-ray/x-ray.md) | Protocol overview, threat model, test/git readiness, verdict |
| [`x-ray/invariants.md`](./x-ray/invariants.md) | Enforced guards and inferred conservation / cross-contract / economic invariants |
| [`x-ray/entry-points.md`](./x-ray/entry-points.md) | Permissionless, role-gated, and initialization entry-point map |
| [`x-ray/architecture.svg`](./x-ray/architecture.svg) | Architecture diagram (actors, factory, Campaign, registry, Id20 / gauge) |

Latest x-ray snapshot: branch `main` @ `86b18c6` (2026-12-06). Regenerate after material contract changes so the report stays aligned with source.

### fizz (stateful invariant fuzzing)

Medusa / Echidna harness for Campaign vaults, factory, and shared PositionRegistry.

| Path | Contents |
|------|----------|
| [`test/fizz/`](./test/fizz/) | Handlers, ghosts/snapshots, `Properties.sol`, `FuzzTester` entry |
| [`PROPERTIES.md`](./PROPERTIES.md) | English property checklist (global + specific; guarantee tags) |
| [`fizz_data/report.md`](./fizz_data/report.md) | Suite report (coverage targets, campaign results, skipped paths) |
| [`fizz_data/property-plan.md`](./fizz_data/property-plan.md) | Implementation plan (ghosts, snapshots, handler wiring) |
| [`fizz_data/coverage-targets.md`](./fizz_data/coverage-targets.md) | Step-8 line coverage vs targets |
| [`medusa.json`](./medusa.json) / [`echidna.yaml`](./echidna.yaml) | Fuzzer configs (`FOUNDRY_PROFILE=fuzz`) |

Notable suite commits: `de2b5a7` (initial suite), `b793a80` (allocate→claim SP-05/SP-29 prior-share fix).

**Recorded runs (local; corpora/logs are gitignored):**

| Run | Tool | Budget | Result |
|-----|------|--------|--------|
| Initial assertion campaign | Medusa | ~500k calls | 81 passed, 0 failed — see [`fizz_data/report.md`](./fizz_data/report.md) |
| Production #1 (pre SP-05 fix) | Medusa 5M + Echidna 500k | — | Medusa 79/2 (false-positive SP-05); fixed in `b793a80` |
| Production #2 (post SP-05 fix) | Medusa 5M + Echidna 500k | — | **Medusa 81/0**; Echidna 1/38 (`campaign_claim_clamped` / SP-13 under Echidna sender model; not reproduced by Medusa) |

Re-run (from this directory; keep `~/.local/bin` on `PATH` for Medusa):

```bash
FOUNDRY_PROFILE=fuzz forge build
medusa fuzz
# Echidna: FOUNDRY_PROFILE=fuzz required (DeployHelper / dynamic linking).
# Echidna 2.2.5 ignores disableSlither — stub slither on PATH if analysis hangs on OZ.
FOUNDRY_PROFILE=fuzz echidna . --contract FuzzTester --config echidna.yaml
```

After source drift, refresh the harness with `/fizz-sync` (snapshot: `fizz_data/last-run.json`).

These x-ray and fizz artifacts are readiness / investigation aids. They are not a substitute for a professional security audit.

## Tooling

- solc `0.8.28`, EVM `cancun`, optimizer `200`, `via_ir`
- forge-std `v1.16.1`, OpenZeppelin `v5.4.0`
