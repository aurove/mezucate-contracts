# Coverage targets

Fuzz profile: via_ir disabled — coverage numbers are accurate (`FUZZ_PROFILE=no-ir`)

| Contract | Role | Target |
|----------|------|--------|
| Campaign | Core protocol logic | 80%+ |
| CampaignFactory | Peripheral / lifecycle | 50%+ |
| PositionRegistry | Access control / ledger | 60%+ |
| Vault (abstract, via Campaign) | Core (covered via Campaign) | inherited |
| Id20Interactions (abstract) | Core (covered via Campaign) | inherited |

## Cycle 1 — 2026-12-06

| Contract | Role | Target | Hit | Status |
|----------|------|-------:|----:|:------:|
| Campaign.sol | Core | 80% | 95% | ✅ |
| PositionRegistry.sol | Access/ledger | 60% | 95% | ✅ |
| Vault.sol (via Campaign) | Core | 80% | 91% | ✅ |
| Id20Interactions.sol (via Campaign) | Core | 80% | 90% | ✅ |
| CampaignFactory.sol | Peripheral | 50% | 52% | ✅ |

Notes: Medusa `useSlither=false` (template key was wrongly `enabled`). Plateau stopped after ~48s / ~511k calls / 1591 branches / corpus 79. Factory createDeterministic path intentionally unselected → expected lower factory line hit.
