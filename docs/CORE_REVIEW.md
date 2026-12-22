# Jahon iOS core review · 22 December 2026

This review follows [product vision v2.3, §§0 and 21](../shared/spec/PRODUCT_VISION_AND_FEATURE_SPEC.md) at shared commit `9656f65212dc778c9e5cb7b3a69113a3377cc7c6`. It covers the iOS merge and the dictionary in an existing Android debug APK. Android app behavior, production services and App Store distribution remain outside this run.

## Integration decisions

- Integrated `origin/develop` (`e13d4af`), `dot/ios-defer-ocr-v2` (`6bd6d16`) and `zabono/combined-develop-candidate` (`c46f2f1`, including packets 1–6) over `main` (`9882974`).
- Kept offline OCR under §42.1. Retained profile and content identity checks. A changed meaning blocks grading until it can be reconciled safely.
- Applied the current free-hint and zero-currency rules. Legacy SwiftData types remain readable. Removed the old transaction and startup configuration paths.
- Kept unapproved lookup-to-use lessons out of Today. `LookupToUseSessionTests` covers durable first responses, delayed transfer, failed writes and profile changes. The new attempt store still needs integration with approved lessons.
- Left live referrals off. `ReferralServiceKey` defaults to nil and opening a link cannot grant a benefit. The app shows planned terms only.

## All 25 acceptance criteria

**Two data checks verified, 19 partial, four open.** Verified refers to the specific artifacts tested. Partial means tests or code cover part of the criterion. Open means a required product path or acceptance run is missing. These findings do not establish release readiness on both platforms. Test names refer to [the iOS test target](../TajikDictionaryTests).

| §21 | Check | Finding | Evidence and remaining work |
|---:|---|---|---|
| 1 | Accountless directions | Partial | `testBothDirectionsOfEveryBundledPair` exercises all ten directions, previews and saved candidates. Repeat from first launch in airplane mode. |
| 2 | Offline spelling | Partial | Shared normalization and search cases exercise canonical spelling, folded input and whole phrases. Measure the 50 ms p95 target on low-memory hardware. |
| 3 | Separate meanings | Partial | `DictionaryTests` checks real homographs, ordered senses and separation between synthetic entries. Verify the displayed groups across pairs. |
| 4 | Inspect and save | Partial | `EntryDetailSaveBoundaryTests` verifies isolated saves, stale actions and rollback. Quick Lookup confirms both favorite and card before showing success. Exercise the buttons on device. |
| 5 | Restart and updates | Partial | `AccountFreeFlowVerificationTests` reopens a file-backed store after a reverse-direction grade and rejects a changed meaning. Test a real content upgrade with preserved sense, profile and history. |
| 6 | Recognition and recall | Partial | Saved items feed `WordGameEngine` and the writer tracks distinct skills. Run both exercise types from the saved list on device. |
| 7 | Accepted alternatives | Partial | The two CORE-07 tests cover typed, cloze and sense-specific alternatives. Check the corresponding prompts in both apps. |
| 8 | Scheduling | Partial | `ZabonomuzV2ParityTests` checks FSRS v4.5 vectors and sequences. `WordGameDueQueueTests` checks due priority. Replay on Android with the same inputs. |
| 9 | Skill distinction | Partial | `UnaidedRecallEvidenceTests` and writer tests distinguish recognition, guided answers, retries, skips and independent recall. Check the profile display after a mixed session. |
| 10 | Short session | Partial | `testWordGameClozeAndSummaryStreak` and round save tests cover summary values and failed writes. Verify comprehensible feedback in the UI. |
| 11 | No account | Partial | `AccountFreeFlowVerificationTests` uses the bundled dictionary, local save, practice, hints and grade with no sync code. Repeat a cold install without connectivity. |
| 12 | Accessibility | Open | Save and profile labels improved. Complete the core flow with VoiceOver, TalkBack, large text and keyboard focus. |
| 13 | Shared database | Verified | The iOS Debug and Release simulator bundles and existing Android debug APK match the pinned database byte for byte. SQLite integrity and foreign keys pass. |
| 14 | Rebuild | Verified | The pinned builder recreated all 13 tables and 20 indexes. Schema and rows match after disregarding build time and normalizing source path separators. |
| 15 | Interruptions | Partial | Missed-day, journal replay, backup merge and lesson recovery tests protect local progress. Exercise interrupted sync and reconnection across profiles. |
| 16 | Separate visits | Partial | Candidate service tests issue no benefit for visits, previews or installs. Verify deployed visit measurement independent of attribution. |
| 17 | Single inviter | Partial | Candidate tests cover one-time activation and replay after five prompts in 14 days. Verify real first-install identity and competing inviters. |
| 18 | Upfront terms | Partial | Planned terms include deadlines and caps. Consent tests block absent terms and child profiles. Show both participants the selected benefit before any live share or acceptance. |
| 19 | Atomic grants | Open | Simulated paired grants and replay pass. A deployed transactional service must survive concurrent retries and failure between recipients. |
| 20 | Status and support | Open | The wire types represent outcomes. Both participants still need live status, expiry, rejection and support or appeal. |
| 21 | Local benefit | Partial | `StudyAccessTests` checks three distinct days, 50 distinct items, restart, duplicate prevention and 24-hour expiry. Verify other activities and actual ad suppression offline. |
| 22 | Free assistance | Partial | `WordGameProgressiveHintProgressTests` and the writer verify all three tiers, assisted correct as `.hard` and misses as `.again`. Check explanations after every exercise type. |
| 23 | Essential access | Partial | Free local practice and plan and quota tests pass. Exercise the full UI with an expired trial, unavailable ads and no referral. |
| 24 | Household fairness | Open | A candidate test allows shared IPs and rejects self-attribution and duplicates. Repeat with independent installations and the deployed eligibility service. |
| 25 | Immutable dictionary | Partial | SQLite opens read-only. The bundled SHA-256 stays unchanged during both milestone grants, restart and expiry checks. Repeat through live grant, reversal, export and deletion. |

## Reproduction

Follow the [build instructions](../README.md#build--test). The verification run used Xcode 27.2 and an arm64 iPhone 17 Pro simulator on iOS 26.5. All 436 XCTest cases passed with zero failures. The Release simulator build succeeded. The Harper library also rebuilt separately from the locked Rust dependencies for arm64 simulator and device. Two warnings remain in the Google banner sizing API and a mutable test fixture in `FreshLocalRegistrationTests`.

`testSharedSearchGoldenCases` passed all 16 shared queries and then timed ten repetitions. The warm repository p95 was 3.54 ms across 160 queries. That sample covers the Tajik–English and Tajik–Russian vectors and excludes startup and rendering. The separate ten-direction test checks results for all five pairs.

```bash
python3 tools/verify_core_dictionary.py \
  --ios-app /path/to/TajikDictionary.app \
  --android-apk /path/to/app-debug.apk
```

Omit the two flags for just the source and rebuild checks. The script exports the pinned submodule into a temporary directory and runs the builder and its 18 normalization vectors. This run matched 75,008 entries, 746,774 translations and 10,095 senses. The packaged database SHA-256 was `5b41eb6be5eeb6c3210c2c48bbe0f2e890c1f6301b13da57f946d6086c8e4303`.

The separate referral evidence comes from `tajikdictionary-data` commit `60a76a5caa53c1aebe5b5ff3beaef8568327af05`. Running `node --test referral-authority.test.cjs` in its `backend/referrals` directory passed seven simulated tests. That candidate is outside the app's pinned submodule and was neither integrated nor deployed.
