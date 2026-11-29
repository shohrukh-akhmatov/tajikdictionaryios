# Entry-ID migration — dictionary alignment 2026-11

**Applies to:** `tajikdictionaryios` and `tajikdictionaryandroid`, shipped asset
`dictionary.sqlite` built from `data/source/dictionary.csv`.
**Status:** implemented in both apps (this document describes the shipped mechanism and what to
verify before release).

## What changed in the data

| Metric | Before (`bbb772f`) | After |
| :--- | ---: | ---: |
| CSV rows | 18,487 | 18,487 |
| Tajik entries | 18,487 | 18,487 (no row lost) |
| RU entries | 24,232 | 24,061 |
| EN entries | 21,265 | 21,115 |
| Translations | 209,230 | 207,968 |
| Entries total | 63,984 | 63,663 |
| `PRAGMA user_version` | 1 | **2** |
| `metadata.data_version` | timestamp | **`sha256:<csv-hash>`** (content-addressed) |

The audit changed which Russian/English headwords exist, and `tools/build_dictionary.py` assigns
entry ids in reading order, so **61,624 distinct `(lang, search_key)` ids were renumbered**
(18,072 tg · 23,676 ru · 19,876 en). Stored user rows reference `entryId`, so they must be
re-linked. Both apps already store `lang` + `headword` (+ `preview`) beside the id, which makes
the re-link lossless for every row whose headword still exists.

## Shipped implementation (not a manual step)

Both apps run the re-link automatically on launch, once per data version, per learner profile:

| Platform | Code | Trigger |
| :--- | :--- | :--- |
| iOS | `TajikDictionaryApp.relinkUserDataIfNeeded()` + `DictionaryRepository.resolveEntryId(lang:headword:preview:)` | `metadata.data_version` differs from `UserDefaults["relinked_data_version_<profileId>"]` |
| Android | `UserDataRepository.relinkIfNeeded()` / `relinkAllLocked()` + `DictionaryRepository.resolveEntryId(lang, headword, preview)` | `metadata.data_version` differs from `SharedPreferences("user_data_relink_<profileId>")` |

Both were already present for earlier id churn; this release **hardened** them.

### The four pitfalls, and how they are handled

1. **Two separate databases.** The re-link never runs raw SQL across stores. It reads the
   read-only dictionary through the respective `DictionaryRepository` (`entry(id)`,
   `resolveEntryId(...)`) and writes user rows through SwiftData / Room. No `ATTACH DATABASE`
   is needed.
2. **Primary-key collisions.** A row is re-pointed only after checking whether the target id is
   already taken:
   - Android: `delete(old)` then `upsert(merged)` inside `db.withTransaction { … }`
     (`androidx.room.withTransaction`), merging addedAt/viewedAt/study state.
   - iOS: the existing object for the target id absorbs the data (`addedAt` earliest,
     `repetitions`/`masteryStage`/`stabilityDays`/`lapses` max, `isKnownSkipped` OR), the
     duplicate is deleted, and the context is saved once at the end.
3. **Family profiles.** Android opens one Room database per profile (`user.db`, `learning_<profileId>.db`)
   and keeps a **per-profile** re-link marker; the re-link runs on profile switch. iOS keeps one
   model container per profile and a per-profile `relinked_data_version_<profileId>` key, and
   `RootView` re-runs the check with `.task(id: settings.activeProfileId)`.
4. **189 Tajik homographs.** `(lang, headword)` alone is ambiguous (`боз`, `дар`, `яд`, …).
   Resolution now scores every candidate whose `LOWER(headword)` matches by **token overlap
   between the stored `preview` and the candidate's translation headwords**; ties fall back to
   the previous order (higher frequency, lower id). Android's scoring is a unit-tested pure
   component (`PreviewMatcher`, 4 tests); iOS uses the same algorithm in
   `DictionaryRepository.chooseByPreview`.

`data_version` is now content-addressed (`sha256:<csv hash>`), so a rebuild that produces
identical data does **not** re-trigger the migration; any real data change does.

## Release checklist

- [ ] Fresh install: `user_version == 2`, data_version `sha256:…`, no re-link runs.
- [ ] Upgrade from `bbb772f` build: favourites/history/flashcards resolve to the **same
      headwords** (spot-check a Tajik homograph such as `боз`, `дар`, `яд`, plus one RU/EN word).
- [ ] Words removed by the audit (551 headword keys) disappear from saved lists instead of
      pointing at a different word.
- [ ] Study progress survives: repetitions/intervals/mastery are preserved or take the max.
- [ ] Family profiles: each profile's favourites/study data re-link independently.
- [ ] `--self-test` passes and `--check` reports 0 warnings in both repos.
- [ ] CSV and SQLite sha256 identical across iOS and Android.

## Known limitation

A favourite whose headword no longer exists in the new dictionary cannot be re-linked. The
re-link skips such rows (they keep their stale id) rather than deleting them; the UI already
treats an unresolvable id as a missing entry. If product wants them removed, do it in the
same transaction with a count logged for support.
