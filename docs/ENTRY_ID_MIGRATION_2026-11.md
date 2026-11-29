# Entry-ID migration — dictionary alignment 2026-11

**Applies to:** `tajikdictionaryios` and `tajikdictionaryandroid`, shipped asset
`dictionary.sqlite` built from `data/source/dictionary.csv`.
**Status:** the data update is committed but **must not ship to users without the one-time
migration below**, because user rows reference entry ids.

## What changed

| Metric | Before | After |
| :--- | ---: | ---: |
| CSV rows | 18,487 | 18,487 (unchanged) |
| Tajik entries | 18,487 | 18,487 (unchanged, no row lost) |
| RU entries | 24,232 | 24,088 |
| EN entries | 21,265 | 21,139 |
| Translations | 209,230 | 207,788 |
| Entries total | 63,984 | 63,714 (added/removed headword keys = 922 patched rows) |
| `PRAGMA user_version` | 1 | **2** |

The 921 QA-approved corrections changed which Russian/English headwords exist (77 removed,
70 added). `tools/build_dictionary.py` assigns entry ids **in reading order**, so removing an
early headword renumbers everything after it: **61,589 ids moved** across `tg`, `ru` and `en`.

## Why user data is at risk

Favourites, history and flashcards store the raw id:

- iOS `FavoriteItem` / `HistoryItem` / `Flashcard` (`TajikDictionary/Data/User/UserModels.swift`)
- Android `FavoriteEntity` / `HistoryEntity` / `FlashcardEntity`

They also store `lang` and `headword`, which is what makes a lossless migration possible:
the *word* is the stable identity, the id is not.

Without migration, a saved Russian word would open a different entry after the update,
silently.

## One-time migration (apply on first launch after the data update)

Trigger on the database's `user_version` (2) or on `metadata.schema_version == "2"`, run once,
then record that the migration has been applied (e.g. `UserDefaults` / `SharedPreferences`).

### SQL (platform-independent — both apps can run this)

```sql
-- favourite words whose headword still exists get their id re-resolved
UPDATE favorites
   SET entryId = (SELECT e.id FROM entries e
                  WHERE e.lang = favorites.lang AND e.headword = favorites.headword)
 WHERE EXISTS (SELECT 1 FROM entries e
                WHERE e.lang = favorites.lang AND e.headword = favorites.headword);

-- words that no longer exist as an entry are removed (they cannot be opened anyway)
DELETE FROM favorites WHERE entryId NOT IN (SELECT id FROM entries);

-- same two statements for: history, flashcards
```

### iOS (SwiftData)

```swift
func migrateEntryIdsIfNeeded(context: ModelContext) throws {
    let version = try currentDictionaryUserVersion()      // PRAGMA user_version from the bundled DB
    guard version == 2, UserDefaults.standard.integer(forKey: "entryIdSchema") < 2 else { return }

    func resolve(lang: String, headword: String) throws -> Int64? {
        // SELECT id FROM entries WHERE lang = ? AND headword = ?
        try dictionaryStore.entryId(lang: lang, headword: headword)
    }

    for favorite in try context.fetch(FetchDescriptor<FavoriteItem>()) {
        if let id = try resolve(lang: favorite.lang, headword: favorite.headword) {
            favorite.entryId = id
        } else {
            context.delete(favorite)          // headword no longer exists
        }
    }
    // same loop for HistoryItem / Flashcard, then:
    try context.save()
    UserDefaults.standard.set(2, forKey: "entryIdSchema")
}
```

### Android (Room)

```kotlin
@Transaction
suspend fun migrateEntryIdsIfNeeded(db: SupportSQLiteDatabase) {
    val version = db.query("PRAGMA user_version").use { it.moveToFirst(); it.getInt(0) }
    if (version < 2 || prefs.getInt("entryIdSchema", 1) >= 2) return

    db.execSQL("""
        UPDATE favorites SET entryId = (SELECT e.id FROM entries e
              WHERE e.lang = favorites.lang AND e.headword = favorites.headword)
        WHERE EXISTS (SELECT 1 FROM entries e
              WHERE e.lang = favorites.lang AND e.headword = favorites.headword)
    """)
    db.execSQL("DELETE FROM favorites WHERE entryId NOT IN (SELECT id FROM entries)")
    // repeat for history and flashcards
    prefs.edit().putInt("entryIdSchema", 2).apply()
}
```

## Which favourites are lost

Entries removed by the data correction (77) cannot be resolved. Affected favourites are
deleted rather than mis-resolved. The removed headwords are recorded in
`booksofdictionary/extracted/patch_application_report.json` → `edits` (fields `ru`/`en`), and
`booksofdictionary/extracted/migration/entry_id_map.json` contains the full old→new map
(3.2 MB, gitignored) if a server-side or offline migration is ever preferred over re-resolving.

## Verification checklist

- [ ] fresh install: `user_version == 2`, no migration runs
- [ ] upgrade: favourites/history/flashcards re-resolve to the same headwords
- [ ] words that disappeared are removed, not remapped
- [ ] search, study counts and favourite counts look unchanged
- [ ] `--self-test` passes, `--check` warnings 0 in both repos
