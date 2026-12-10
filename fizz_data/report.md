# Fuzzing Suite Report

> **Current as of 2026-12-10.** Refresh run below covers permissionless `claim(address recipient)` (`Campaign.sol` @ `d71d362` and later). Prior banner about stale claim API is retired.

## Suite Overview
- **Project**: Mezucate (Campaign sponsor vaults — shared mPOS PositionRegistry, amount-based allocateRewards, gauge claims)
- **Suite location**: `test/fizz/`
- **Contracts targeted**: Campaign, CampaignFactory, PositionRegistry, Vault (abstract via Campaign), Id20Interactions (abstract via Campaign)
- **Total handlers**: 31 (29 primary CampaignHandler entry points, 2 secondary/dispatcher — `campaignFactory_secondary`, `positionRegistry_secondary`)
- **Properties**: 83 implemented in `Properties.sol` (44 global, 39 function-specific); PROPERTIES.md also lists 2 skipped `[-]` (SP-38, SP-39)
- **Claim API**: Handlers call `campaign.claim(recipient)` permissionlessly (`campaign_claim`, `campaign_claim_clamped`, allocate→claim round-trips).

## Coverage Results
| Contract | Target | Achieved | Status |
|----------|--------|----------|--------|
| Campaign.sol | 80% | 95% | ✅ |
| PositionRegistry.sol | 60% | 95% | ✅ |
| Vault.sol (via Campaign) | 80% | 91% | ✅ |
| Id20Interactions.sol (via Campaign) | 80% | 90% | ✅ |
| CampaignFactory.sol | 50% | 52% | ✅ |

Status legend: ✅ if achieved ≥ target (or intentional skip), ⚠️ if within 10 points below target, ❌ if more than 10 points below target.

Coverage source: Step 8 Cycle 1 (`fizz_data/coverage-targets.md`, `FUZZ_PROFILE=no-ir`). Final assertion campaign reached ~3738 branches / corpus ~224 (higher than the coverage-cycle plateau of 1591 / 79).

## Skipped Paths
| Contract | Function / Path | Reason |
|----------|----------------|--------|
| Campaign | Malicious ERC721 receiver / deposit callback reentrancy (SP-38) | Intentionally skipped — no malicious-receiver actor wired; PROPERTIES.md `[-]` |
| Campaign / PositionRegistry | Cross-campaign reentrancy via shared registry (SP-39) | Intentionally skipped — depends on callback path above; PROPERTIES.md `[-]` |
| Id20 / Id20Gauge | Live Mezo Id20 + gauge | Substituted with `MockId20` / `MockId20Gauge` in harness setup |
| CampaignFactory | Admin/Ownable/pause paths | N/A — protocol has no Ownable/admin/pause/timelock |
| CampaignFactory | `predictAddress` / view-only indexing edges | Not selected as fuzz entry points; create path covered via secondary dispatcher (including `createDeterministic`) |

## Campaign Results

### Refresh — 2026-12-10 (IGN-05 / permissionless claim)
- **Fuzzer**: Medusa **1.4.1**
- **Source**: `Campaign.sol` includes permissionless `claim(recipient)` (`d71d362`); docs commit `3cec85b` at report update
- **Profile**: `FOUNDRY_PROFILE=fuzz`; `medusa.json` defaults (`testLimit` 500000, workers 10, `assertionTesting` on, `propertyTesting` off)
- **Duration**: ~1m33s fuzzing after ~23s crytic-compile
- **Total calls**: ~514,183 (hit `testLimit` 500,000)
- **Branches hit**: 3655
- **Corpus size**: 267
- **Violations found**: 0
- **Test summary**: **81 assertion tests passed, 0 failed**
- **Log**: `/tmp/mezucate-fuzz/medusa-ign05.log` (local); coverage HTML `fizz_data/corpus_medusa/coverage/coverage_report.html`
- **Fork E2E**: deferred to IGN-11 (opt-in mainnet fork suite)

### Prior recorded run (historical)
- **Fuzzer used**: Medusa
- **Duration**: ~90s of fuzzing (wrapper timeout 600s; stopped earlier on `testLimit`)
- **Total calls**: ~506,659 (hit `testLimit` 500,000)
- **Branches hit**: 3738
- **Corpus size**: 224 (end of run)
- **Test summary**: 81 assertion tests passed, 0 failed
- **Note**: That run predated treating the suite as current for permissionless claim; superseded by the 2026-12-10 refresh above.

### Violation Details
None on the 2026-12-10 refresh. Earlier aborted runs produced harness false positives on GL-37 / GL-03 / GL-07; those were fixed before production campaigns and are **not** campaign violations.

**Foundry repro**: N/A — `FoundryTester.sol` has no `test_repro_*` bodies (no violations to replay).

## Properties Implemented
| # | Property | Type | Guarantee | Confidence |
|---|----------|------|-----------|------------|
| 1 | property_solvencyFloor (GL-01) `[x]` | Global | SHOULD-HOLD | HIGH |
| 2 | property_totalPrincipalEqualsSumAmountOf (GL-02) `[x]` | Global | SHOULD-HOLD | HIGH |
| 3 | property_allocatedYieldEqualsSumShareOf (GL-03) `[x]` | Global | SHOULD-HOLD | MEDIUM — sums only tracked epochs × 3 fuzz actors; external recipients not in ghost set |
| 4 | property_balancePartition (GL-04) `[x]` | Global | SHOULD-HOLD | HIGH |
| 5 | property_accruedYieldIdentity (GL-05) `[x]` | Global | SHOULD-HOLD | HIGH |
| 6 | property_totalPrincipalGhostFlow (GL-06) `[x]` | Global | SHOULD-HOLD | HIGH |
| 7 | property_surplusGhostFlow (GL-07) `[x]` | Global | SHOULD-HOLD | MEDIUM — early-returns when TP ≠ deposited−withdrawn; primary-campaign ghost path only |
| 8 | property_allocatedYieldGhostFlow (GL-08) `[x]` | Global | SHOULD-HOLD | HIGH |
| 9 | property_balanceGhostCustody (GL-09) `[x]` | Global | SHOULD-HOLD | HIGH |
| 10 | property_yieldSurplusDecomposition (GL-10) `[x]` | Global | SHOULD-HOLD | HIGH |
| 11 | property_claimCannotEatPrincipal (GL-11) `[x]` | Global | SHOULD-HOLD | HIGH |
| 12 | property_id20Wired (GL-12) `[x]` | Global | SHOULD-HOLD | HIGH |
| 13 | property_gaugeMatchesId20 (GL-13) `[x]` | Global | SHOULD-HOLD | HIGH |
| 14 | property_nextIdMonotonic (GL-14) `[x]` | Global | SHOULD-HOLD | HIGH |
| 15 | property_initializedSticky (GL-15) `[x]` | Global | SHOULD-HOLD | HIGH |
| 16 | property_registryIsCampaignSticky (GL-16) `[x]` | Global | SHOULD-HOLD | HIGH |
| 17 | property_factoryIsCampaignSticky (GL-17) `[x]` | Global | SHOULD-HOLD | HIGH |
| 18 | property_campaignsCountMonotonic (GL-18) `[x]` | Global | SHOULD-HOLD | HIGH |
| 19 | property_amountOfNeverIncreases (GL-19) `[x]` | Global | SHOULD-HOLD | HIGH |
| 20 | property_positionExistsIffPositivePrincipal (GL-20) `[x]` | Global | SHOULD-HOLD | HIGH |
| 21 | property_factoryRegistryCampaignSync (GL-21) `[x]` | Global | SHOULD-HOLD | HIGH |
| 22 | property_vaultOfIsRegisteredCampaign (GL-22) `[x]` | Global | SHOULD-HOLD | HIGH |
| 23 | property_maxRecipientsBound (GL-23) `[x]` | Global | SHOULD-HOLD | HIGH |
| 24 | property_wiringLatchesImmutable (GL-24) `[x]` | Global | SHOULD-HOLD | HIGH |
| 25 | property_nextIdEqualsOnePlusMinted (GL-25) `[x]` | Global | SHOULD-HOLD | HIGH |
| 26 | property_onlyCreatorAllocates (GL-26) `[x]` | Global | SHOULD-HOLD | HIGH |
| 27 | property_onlyOwnerWithdraws (GL-27) `[x]` | Global | SHOULD-HOLD | HIGH |
| 28 | property_crossCampaignWithdrawBlocked (GL-28) `[x]` | Global | SHOULD-HOLD | HIGH |
| 29 | property_registryOnlyCampaign (GL-29) `[x]` | Global | SHOULD-HOLD | HIGH |
| 30 | property_onlyFactoryRegisters (GL-30) `[x]` | Global | SHOULD-HOLD | HIGH |
| 31 | property_noReinitialize (GL-31) `[x]` | Global | SHOULD-HOLD | HIGH |
| 32 | property_unallocatedDoesNotBlockWithdraw (GL-32) `[x]` | Global | SHOULD-HOLD | HIGH |
| 33 | property_sponsorFullWithdrawLiveness (GL-33) `[x]` | Global | SHOULD-HOLD | HIGH |
| 34 | property_claimLiveness (GL-34) `[x]` | Global | SHOULD-HOLD | HIGH |
| 35 | property_claimGaugeRewardsLiveness (GL-35) `[x]` | Global | EXPLORATORY | LOW — does not call `claimGaugeRewards`; only asserts gauge wired / initialized when claimable > 0 |
| 36 | property_allocateLiveness (GL-36) `[x]` | Global | EXPLORATORY | LOW — precondition probe only; does not attempt allocate under the stated happy path |
| 37 | property_noFreeProfit (GL-37) `[x]` | Global | EXPLORATORY | MEDIUM — aggregate form with looser ceiling (`+ claimedYield`); transfer-safe but soft |
| 38 | property_zeroAndDustSafety (GL-38) `[x]` | Global | EXPLORATORY | LOW — when TP=AY=0 checks views only; does not execute deposit(1)/withdraw(1) |
| 39 | property_creatorGriefCannotBrickPrincipal (GL-39) `[x]` | Global | EXPLORATORY | MEDIUM — balance/floor inequalities; does not force allocate-to-dead then withdraw |
| 40 | property_flashNoExtraValue (GL-40) `[x]` | Global | EXPLORATORY | HIGH — custody identity (same as GL-09 shape) |
| 41 | property_ghostsMonotonic (GL-41) `[x]` | Global | EXPLORATORY | HIGH |
| 42 | property_allocatedZeroImpliesNoTrackedShares (GL-42) `[x]` | Global | EXPLORATORY | MEDIUM — tracked actors×epochs only |
| 43 | property_withdrawHasNoLock (GL-43) `[x]` | Global | SHOULD-HOLD | HIGH |
| 44 | property_depositIsOneToOne_noShareInflation (GL-44) `[x]` | Global | SHOULD-HOLD | HIGH |
| 45 | property_depositWithdrawRoundTrip (SP-01) `[x]` | Specific | SHOULD-HOLD | HIGH |
| 46 | property_depositWithdrawRoundTripN (SP-02) `[x]` | Specific | SHOULD-HOLD | HIGH |
| 47 | property_withdrawRedepositRoundTrip (SP-03) `[x]` | Specific | SHOULD-HOLD | HIGH |
| 48 | property_partialDepositWithdraw (SP-04) `[x]` | Specific | SHOULD-HOLD | HIGH |
| 49 | property_allocateClaimFullRoundTrip (SP-05) `[x]` | Specific | SHOULD-HOLD | HIGH |
| 50 | property_roundTripNoProfitWithYieldPresent (SP-06) `[x]` | Specific | SHOULD-HOLD | HIGH |
| 51 | property_claimIdempotent (SP-07) `[x]` | Specific | SHOULD-HOLD | HIGH |
| 52 | property_allocateConsumesAllUnallocated (SP-08) `[x]` | Specific | SHOULD-HOLD | HIGH |
| 53 | property_allocateLeavesCustodyUnchanged (SP-09) `[x]` | Specific | SHOULD-HOLD | HIGH |
| 54 | property_allocateOnlyCurrentEpochAccumulates (SP-10) `[x]` | Specific | SHOULD-HOLD | HIGH |
| 55 | property_allocateIndex0Remainder (SP-11) `[x]` | Specific | SHOULD-HOLD | HIGH |
| 56 | property_allocateCannotAmplify (SP-12) `[x]` | Specific | SHOULD-HOLD | HIGH |
| 57 | property_claimConservation (SP-13) `[x]` | Specific | SHOULD-HOLD | HIGH |
| 58 | property_cannotClaimOthersShares (SP-14) `[x]` | Specific | SHOULD-HOLD | MEDIUM — other-share check limited to fuzz actors |
| 59 | property_depositConservation (SP-15) `[x]` | Specific | SHOULD-HOLD | HIGH |
| 60 | property_depositLeavesAllocatedUnchanged (SP-16) `[x]` | Specific | SHOULD-HOLD | HIGH |
| 61 | property_depositCreditsCaller (SP-17) `[x]` | Specific | SHOULD-HOLD | HIGH |
| 62 | property_withdrawConservation (SP-18) `[x]` | Specific | SHOULD-HOLD | HIGH |
| 63 | property_withdrawLeavesAllocatedUnchanged (SP-19) `[x]` | Specific | SHOULD-HOLD | HIGH |
| 64 | property_claimGaugeRewardsOnlyBoostsSurplus (SP-20) `[x]` | Specific | SHOULD-HOLD | HIGH |
| 65 | property_claimGaugeUnallocatedWeaklyIncreases (SP-21) `[x]` | Specific | EXPLORATORY | HIGH |
| 66 | property_claimGaugeLeavesShareOfUnchanged (SP-22) `[x]` | Specific | SHOULD-HOLD | MEDIUM — tracked shareOf keys only |
| 67 | property_harvestDoesNotPayCaller (SP-23) `[x]` | Specific | SHOULD-HOLD | HIGH |
| 68 | property_gaugeClaimCreditsMatchBalance (SP-24) `[x]` | Specific | EXPLORATORY | MEDIUM — depends on mock 1:1 gauge credit |
| 69 | property_nftTransferPreservesPrincipal (SP-25) `[x]` | Specific | SHOULD-HOLD | HIGH |
| 70 | property_nftTransferMovesWithdrawRights (SP-26) `[x]` | Specific | SHOULD-HOLD | HIGH |
| 71 | property_factoryCreateIndexing (SP-27) `[x]` | Specific | SHOULD-HOLD | HIGH |
| 72 | property_depositWithdrawRestoresPrincipalState (SP-28) `[x]` | Specific | SHOULD-HOLD | HIGH |
| 73 | property_allocateClaimRestoresAllocatedState (SP-29) `[x]` | Specific | SHOULD-HOLD | HIGH |
| 74 | property_firstDepositOnEmptyVault (SP-30) `[x]` | Specific | SHOULD-HOLD | HIGH |
| 75 | property_depositZeroReverts (SP-31) `[x]` | Specific | SHOULD-HOLD | HIGH |
| 76 | property_withdrawZeroReverts (SP-32) `[x]` | Specific | SHOULD-HOLD | HIGH |
| 77 | property_withdrawOverPrincipalReverts (SP-33) `[x]` | Specific | SHOULD-HOLD | HIGH |
| 78 | property_donationDoesNotBreakSolvency (SP-34) `[x]` | Specific | EXPLORATORY | HIGH |
| 79 | property_depositCreditsMatchReceived (SP-35) `[x]` | Specific | EXPLORATORY | MEDIUM — mock Id20 is non-fee; cannot catch fee-on-transfer alone |
| 80 | property_claimCannotUnderflowFloor (SP-36) `[x]` | Specific | EXPLORATORY | HIGH |
| 81 | property_allocatedYieldDirection (SP-37) `[x]` | Specific | SHOULD-HOLD | HIGH |
| 82 | property_create2CreatorIntegrity (SP-40) `[x]` | Specific | EXPLORATORY | HIGH |
| 83 | property_harvestSandwichCannotStealPrincipal (SP-41) `[x]` | Specific | EXPLORATORY | HIGH |

Skipped in PROPERTIES.md (not present in `Properties.sol`):
| Spec | Name | Status | Guarantee | Notes |
|------|------|--------|-----------|-------|
| SP-38 | property_depositCallbackCannotSkim | `[-]` | EXPLORATORY | Reentrancy path not implemented |
| SP-39 | property_crossCampaignReentrancySolvency | `[-]` | EXPLORATORY | Reentrancy path not implemented |

## Open TODOs
No `TODO` / `FIXME` comments found under `test/fizz/` (Base.sol, Snapshots.sol, Properties.sol, handlers, FoundryTester.sol).

`FoundryTester.sol` retains an empty `test_sequence()` placeholder and a comment block for future `test_repro_*` hooks — not marked TODO; unused because the campaign found no violations.

## Next Steps
1. **No campaign violations** — nothing to fix from false-positive classification on this run. Keep the GL-37 aggregate / allocate actor-remap / GL-07 surplus-guard fixes in place; do not regress them.
2. **Strengthen LOW-confidence properties**:
   - GL-35: under `claimable > 0`, actually call `claimGaugeRewards` (or staticcall probe) and assert success.
   - GL-36: when creator + valid ballot + `unallocatedYield > 0`, attempt `allocateRewards` and assert non-revert.
   - GL-38: when TP=AY=0, perform deposit(1) then withdraw(1) and assert TP returns to 0.
3. **Coverage**: all targets met (✅). Optional: raise CampaignFactory target and drive more `create` / `createDeterministic` / indexing edges if factory line coverage should grow past ~52%.
4. **Open production gaps**: implement SP-38 / SP-39 with a malicious ERC721 receiver actor (or document permanent skip). Expand GL-03 / GL-42 / SP-14 / SP-22 ghost tracking if allocate can credit non-actor addresses beyond the 3 fuzz actors.
5. **Recommended production campaign**: current run ≈90s / ~500k calls / 0 failures. For production validation, run at least **4–8 hours** (or `testLimit` ≥ 5–10M) with both Medusa and Echidna, and keep corpus reuse enabled.

### Manual campaign commands
From `mezucate/contracts` (PROJECT_ROOT):

```bash
medusa fuzz
echidna test/fizz/FuzzTester.sol --contract FuzzTester --config echidna.yaml
```
