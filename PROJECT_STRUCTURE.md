# Tajik Dictionary (iOS)

**Repo:** `shohrukh-akhmatov/tajikdictionaryios` · **Local folder:** `dictionaryios` · **Primary language:** Swift 6 · **Status:** active

> An offline-first Tajik ⇄ Russian / Tajik ⇄ English dictionary and learning app for iPhone and iPad.
> One bundled read-only `dictionary.sqlite` (63,663 entries, schema v3) powers instant mixed-language
> search; SwiftData keeps saved words, history, flashcards and per-learner profiles separate from the lexicon.
> The trainer teaches the most-used English/Russian words first, uses Lingvist-style recall (choice on first
> exposure, typing afterwards) and ships with a widget, CoreSpotlight lookup, JSON backup and a
> Yandex-first/AdMob-fallback ad waterfall.

## At a glance

| | |
|---|---|
| Type | iOS app (iPhone + iPad) with a WidgetKit extension and an XCTest bundle |
| Stack | Swift 6 (strict concurrency), SwiftUI, `@Observable`, SQLite3 C API (read-only), SwiftData, WidgetKit, CoreSpotlight, AVSpeechSynthesizer, SPM (Yandex ads, AdMob, UMP) |
| Min platform | iOS 17.0 (`IPHONEOS_DEPLOYMENT_TARGET = 17.0` in every target) |
| Package / bundle id | `tj.tajikdictionary` (app) · `tj.tajikdictionary.widget` (extension) · `tj.tajikdictionary.tests` |
| Build system | Xcode project `objectVersion = 77` (Xcode 16+) with file-system synchronized groups + 3 SPM packages, versions pinned by a committed `Package.resolved` |
| Entry point | `TajikDictionary/App/TajikDictionaryApp.swift:257` (`@main`), root UI at `TajikDictionary/App/TajikDictionaryApp.swift:26` |
| Tests | `TajikDictionaryTests/` — XCTest host-app tests: `DictionaryTests.swift` (15 tests), `AdsLogicTests.swift` (28 tests); one trainer expectation is stale (§9) |
| CI | none — no `.github/` directory exists in this repo |
| Docs here | `README.md`, `docs/DATA_AND_SEARCH.md`, `docs/FEATURES_AND_UI.md`, `docs/ROADMAP.md`, `docs/FAMILY_PROFILES_ROADMAP.md`, `docs/APP_ANALYSIS.md`, `docs/DATABASE_ANALYSIS.md`, `docs/AUDIT_REPORT_2026-11.md`, `docs/ENTRY_ID_MIGRATION_2026-11.md`, three `docs/MULTI_AGENT_*` playbooks |
| Size | 45 Swift files / 12,023 lines, 1 Python tool (509 lines), 73 files / ~14.5 MB (11.56 MB of that is `dictionary.sqlite`); last code/data commit `7b5e375` on 2026-11-30, docs commit on top |

## 1. What it does

**Lookup**
- Two bidirectional modes — `TJK ⇄ RUS` (default) and `TJK ⇄ ENG` — in one search field; every result carries a `[TJ]`/`[RU]`/`[EN]` badge, so there is no direction switch.
- Tajik keyboard folding: typing `хурдан` on a Russian keyboard finds `хӯрдан` (`ғ→г`, `қ→к`, `ҳ→х`, `ҷ→ч`, `ӣ→и`, `ӯ→у`, `й` preserved).
- Quick-insert letter bar `ғ ӣ қ ӯ ҳ ҷ`; cross-mode hint ("Looks like English — switch to TJK ⇄ ENG?"); 150 ms debounced prefix search ranked exact → frequency → shorter headword.
- Fallback chain: prefix → morphological stems (`ме-`, `на-`, `би-`, `-ҳо`, `-он`, `-ам/-ат/-аш`) → bounded edit-distance typo match → word-by-word phrase lookup.
- Browsable topics (25 in the data: `adjectives` 15,425 rows, `verbs` 9,315, `food` 886, …), recent searches (last 15 shown), deterministic offline Word of the Day. Glosses were aligned to Farhangi 2006 / Muller 2007 in a 6,183-row audit (`docs/AUDIT_REPORT_2026-11.md`).

**Entry detail**
- Translations grouped by language with usage notes, trilingual examples, homographs, synonyms, related words; every translation is tappable.
- Copy, Share (`ShareLink`), favourite star, offline TTS for Russian/English (`AVSpeechSynthesizer` at `0.75×` or `1.0×`), adjustable word font size, "already know this" / queue-for-practice actions.

**Study (Learn tab)**
- Today's goal, streak, XP, CEFR level, text-coverage estimate, achievements; separate Progress screen with analytics and a vocabulary list.
- Rounds built from Saved words, a topic, "due" cards or weak cards. New words are ordered by the **usage rank of the English/Russian word they teach** (most-used first), then dictionary frequency, then id (`WordGameEngine.trainerOrder`).
- Lingvist-style recall: first exposure and the first retry are multiple choice, everything after that is typed; a wrong answer is shown as a character diff. The old letter-tile "word builder" UI is gone.
- Placement (level) test producing a CEFR level; offline 4-step onboarding on first launch; share cards (1080×1350 PNG) for results, level, streak and achievements.
- Up to **3 local learner profiles** per phone, "Who's learning?" picker (skipped within 10 minutes), Family & Learners board, avatar/colour editor, and **kid mode**: 6-word rounds, goal 5, no "skip as known", ads disabled (the tile UI is gone — see §9).

**OS integration & monetization**
- Home-screen Word-of-the-Day widget (`systemSmall`/`systemMedium`) that opens `tajikdictionary://entry/<id>`; CoreSpotlight indexing of the top 250 entries; deep links `tajikdictionary://entry/<id>`.
- Google UMP (GDPR/TCF) consent after onboarding, a "Privacy settings" row when required, pin-bottom banners on Dictionary/Learn/Saved/History, a separate banner on entry detail, interstitials at most every 3 rounds **and** 3 minutes, and no ads inside rounds, flashcards, onboarding or the placement test.
- UI localized in English, Russian and Tajik (`en`, `ru`, `tg`; 335 keys in the string catalog); Light/Dark/System; fully offline, no accounts, no analytics SDKs.

## 2. Repository layout

```
.
├── TajikDictionary.xcodeproj/          Xcode project (objectVersion 77), shared scheme,
│   └── project.xcworkspace/…/swiftpm/Package.resolved   pinned SPM versions (6 pins)
├── TajikDictionary/                    app target — auto-included via a synchronized root group
│   ├── App/                            TajikDictionaryApp.swift (RootView, tabs, deep links, relink)
│   ├── Features/                       one folder per screen: Search, Detail, Study, Favorites,
│   │                                   History, Settings, Onboarding, Share
│   ├── Data/                           DictionaryRepository, SettingsStore, SpotlightIndexer,
│   │                                   User/ (SwiftData models + backup formats)
│   ├── Domain/                         Models, Language, FlashcardScheduler, WordGameEngine
│   │                                   (trainer ordering, queues, placement, summaries)
│   ├── Core/
│   │   ├── Database/                   SQLiteDatabase.swift (thin read-only SQLite3 wrapper)
│   │   ├── Text/                       TextNormalizer, LanguageDetector, WordStemmer, TajikTransliterator
│   │   └── Ads/                        AdConfig, AdsManager, ConsentManager, StickyBannerAd, pacing
│   ├── Components/SharedComponents.swift  AppTheme, ModeSwitcher, TajikLettersBar, SpeechSpeaker, …
│   └── Resources/                      dictionary.sqlite (11.56 MB, generated), Localizable.xcstrings,
│                                       Assets.xcassets (AppIcon slot empty — no artwork yet)
├── TajikDictionaryTests/               XCTest target files (synchronized root group)
├── TajikDictionaryWidget/              WidgetKit extension: Info.plist + WordOfTheDayWidget.swift
├── Config/TajikDictionary-Info.plist   app Info.plist: URL scheme, AdMob app ID, 228 SKAdNetwork IDs
├── data/source/                        dictionary.csv (2.2 MB, source of truth), partner_ranks.csv
│                                       (21,588 EN/RU usage ranks), header-only supplement
├── tools/build_dictionary.py           CSV → SQLite builder, linter, rank loader, normalizer (shared)
└── docs/                               shared specs, audit reports, migration notes, cross-check playbooks
```

`TajikDictionary/` and `TajikDictionaryTests/` are *file-system synchronized* groups, so new files in those
trees join the target automatically. The widget is a classic group and must be added by hand
(`project.pbxproj:107-116`). `dictionary.sqlite` is referenced both from the root group
(`project.pbxproj:56`) and by the widget's Resources phase (`project.pbxproj:291`), so the 11.56 MB file is
copied into the app **and** into the `.appex`.

## 3. Architecture

**Layers**
- `Features/` — SwiftUI screens only; they read `@Environment(SettingsStore.self)`, `@Environment(\.dictionaryRepository)` and SwiftData via `@Query`/`modelContext`.
- `Data/DictionaryRepository.swift:4` — an `actor` over `SQLiteDatabase`; every dictionary read (and the post-update re-link lookups) goes through it, so all SQL lives in one file.
- `Data/SettingsStore.swift:56` — the single `@Observable` app-state object: profile registry, device-wide and per-profile settings, the per-profile `ModelContainer`, and backup export/import.
- `Domain/` — pure value types and logic (no SwiftUI, no SQLite): models, SM-2 scheduler, `WordGameEngine` (trainer ordering, queues, challenges, placement, summaries).
- `Core/` + `Components/` — infrastructure (SQLite wrapper, text pipeline, ad stack) and the shared visual vocabulary + `SpeechSpeaker`.

**State, navigation, concurrency**
- `@Observable` (not `ObservableObject`) + `.environment(settings)`; `@MainActor` UI; `DictionaryRepository` is an actor, and every target builds with `SWIFT_STRICT_CONCURRENCY = complete` and `SWIFT_VERSION = 6.0`.
- Navigation: one `TabView` with five tabs (`Dictionary`, `Learn`, `Saved`, `History`, `Settings`), each tab a `NavigationStack` with value destinations — `Int64` (entry id) and `TopicCount` (`TajikDictionaryApp.swift:37-76`, `SearchView.swift:82-87`). Onboarding and the placement test are `fullScreenCover`s; every tab except Settings gets `.stickyBannerAd()`.
- Each tab is `.id(settings.activeProfileId)`, so switching a learner rebuilds the tab tree and re-points it at that profile's store.

**Data flow (search path)**

```mermaid
flowchart LR
    Q["SearchView text field\n150 ms debounce"] --> VM["SearchViewModel.scheduleSearch"]
    VM --> R["DictionaryRepository.search(query:mode:)"]
    R --> D["LanguageDetector.candidates"]
    R --> N["TextNormalizer.searchKey"]
    R --> SQL["prefixSearch → idx_entries_lang_key"]
    R --> F["stem / fuzzy / word-by-word fallbacks"]
    R --> O["SearchOutcome"]
    O --> UI["result rows + badge + cross-mode hint"]
```

```mermaid
flowchart TB
    Views["SwiftUI views (Features/)"] --> Store["SettingsStore (@Observable)"]
    Views --> Repo["DictionaryRepository (actor)"]
    Repo --> DB["SQLiteDatabase (SQLITE_OPEN_READONLY)"] --> File[("Resources/dictionary.sqlite")]
    Store --> Defaults["UserDefaults (settings, profiles JSON v1)"]
    Store --> Container["ModelContainer per profile"]
    Container --> SD[("default store / Learning/learning_*.store")]
    Views --> Ads["AdsManager (@MainActor)"]
    Ads --> Y["YandexMobileAds 8.7.x (completion API)"]
    Ads --> G["GoogleMobileAds 13.13 + UMP 3.1"]
```

**External services:** no backend, no accounts, no sync. The only network SDKs are the ad stack — Yandex first, Google AdMob as the waterfall fallback, UMP for GDPR/TCF consent. Everything else (dictionary, study data, backups, widget) is local.

## 4. Dependencies

Direct SPM dependencies. Declared ranges live in `project.pbxproj:668-711`; the **resolved** versions are pinned in `TajikDictionary.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved`:

| Name | Declared | Resolved (pinned) | Purpose |
|---|---|---|---|
| `yandexmobile/yandex-ads-sdk-ios` → `YandexMobileAds` | `upToNextMajor` from `8.7.0` | **8.7.1** (`Package.resolved:50-57`) | primary ad SDK (banner + interstitial legs) |
| `googleads/swift-package-manager-google-mobile-ads` → `GoogleMobileAds` | `upToNextMajor` from `13.13.0` | **13.13.0** (`:23-30`) | fallback ad SDK |
| `googleads/swift-package-manager-google-user-messaging-platform` → product `GoogleUserMessagingPlatform`, module `UserMessagingPlatform` | `upToNextMinor` from `3.1.0` | **3.1.0** (`:32-39`) | GDPR/TCF consent form |

Transitive pins carried by those SDKs: `appmetrica-sdk-ios` 7.0.0 (`:5-12`), `KSCrash` 2.5.1 (`:14-21`), `swift-protobuf` 1.41.0 (`:41-48`). Apple frameworks used directly: `SwiftUI`, `SwiftData`, `WidgetKit`, `SQLite3`, `CoreSpotlight`, `UniformTypeIdentifiers`, `AVFoundation`, `UIKit` (banner hosting), `XCTest`. Dev tooling: **Xcode 16+** (`objectVersion = 77`, `LastUpgradeCheck = 2600`) and **Python 3.9+** for `tools/build_dictionary.py` (standard library only).

## 5. Data model & storage

### 5.1 Lexicon — bundled SQLite, read-only, schema v3

`TajikDictionary/Resources/dictionary.sqlite` is generated; the app opens it with
`SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX` (`SQLiteDatabase.swift:26`) and never writes to it.

```sql
metadata     (key TEXT PK, value TEXT)                      -- schema_version, data_version, built_at, source, stats
entries      (id INTEGER PK, lang TEXT, headword TEXT, search_key TEXT,
              pos TEXT, frequency INTEGER, topic TEXT,
              rank INTEGER)                                 -- EN/RU only: usage rank, 1 = most used
translations (id INTEGER PK, from_id INTEGER, to_id INTEGER, position INTEGER, note TEXT)
examples     (id INTEGER PK, entry_id INTEGER, tg TEXT NOT NULL, ru TEXT, en TEXT)
-- idx_entries_lang_key(entries.lang, search_key), idx_translations_from(translations.from_id, position)
```

Actual contents of the checked-in file (queried read-only):

| Fact | Value |
|---|---|
| `PRAGMA user_version` / `metadata.schema_version` | `3` / `3` |
| `metadata.data_version` | `sha256:2aa22392a0e797db` (content-addressed, first 16 hex of the CSV hash) |
| `metadata.built_at` | `2026-11-30T15:47:12+00:00` |
| Entries | 63,663 total — `tg` 18,487 · `ru` 24,061 · `en` 21,115 |
| Translation links / examples / topics | 207,968 / 136 / 25 distinct topics |
| Ranked words | 21,588 (`en` 13,210 · `ru` 8,378) from `data/source/partner_ranks.csv` |
| Homograph groups | 189 `(lang, headword)` keys with more than one entry |

The CSV has 18,487 data rows, i.e. one row per Tajik entry; Russian and English entries are generated and
deduplicated by headword. `search_key` is the normalized form from §5.3. `rank` never changes a translation —
it only orders training (`docs/DATA_AND_SEARCH.md:171`).

### 5.2 User data — SwiftData, one store per profile

Four models (`Data/User/UserModels.swift`), all keyed by dictionary entry id and duplicated `lang`/`headword`
so records can be re-linked after a dictionary rebuild:

| Model | Key fields | Purpose |
|---|---|---|
| `FavoriteItem` (`:5`) | `@Attribute(.unique) entryId`, `lang`, `headword`, `preview`, `addedAt` | saved words |
| `HistoryItem` (`:26`) | same + `viewedAt`; `maxItems = 200` (`:43`) | recent lookups, trimmed in `EntryDetailView.recordHistory` (`:522-527`) |
| `FlashcardProgress` (`:48`) | `entryId`, `repetitions`, `intervalDays`, `easeFactor`, `nextReviewAt`, `masteryStage`, `stabilityDays`, `lapses`, `lastReviewedAt`, `isKnownSkipped` | SM-2 / retention state per word |
| `DailyStudyLog` (`:109`) | `@Attribute(.unique) dateKey` + reviewed/learned/XP/rounds/seconds/correct counts | streak, goal, analytics |

Storage locations (`SettingsStore.swift:499-545`): the default profile (`id == "default"`, name "Me") uses SwiftData's default `Application Support/default.store`; additional profiles use `Application Support/TajikDictionary/learning/learning_<safeId>.store` with one cached `ModelContainer` each (`:503`). Deleting a profile removes those files plus `-wal`/`-shm` (`:538-545`) and its scoped `UserDefaults` keys (`:488-495`).

Settings live in plain `UserDefaults` (`SettingsStore.swift:61-90`): device-wide `dictionary_mode`, `appearance_theme`, `speech_rate`, `font_scale`, `has_completed_onboarding`, `active_profile_id`, `profiles_json_v1`, `profile_stats_json_v1`; per-profile values use suffixed keys such as `daily_goal_<profileId>`, `study_mode_<profileId>`, `placement_level_<profileId>`.

Migration story: there is **no** `VersionedSchema`/`SchemaMigrationPlan`. The SwiftData schema is additive, opening a per-profile container falls back to the default store on failure (`SettingsStore.swift:519-520`), and dictionary evolution is handled out-of-band by regenerating `dictionary.sqlite` and bumping `metadata.data_version` (which triggers §5.5).

### 5.3 Text normalization contract

`Core/Text/TextNormalizer.swift:18` must match `tools/build_dictionary.py::normalize` (`:94`) and Android's
`TextNormalizer.kt`: lowercase → NFD → drop combining marks except U+0306 (breve, keeps `й`) → NFC →
fold `ғ→г, қ→к, ҳ→х, ҷ→ч` → strip apostrophes/backticks → non-word → space → collapse spaces.
`searchKey` (`:56`) additionally drops a leading `"to "`. Fourteen test vectors are asserted in
`TajikDictionaryTests/DictionaryTests.swift:7`.

### 5.4 Backup formats

`Data/User/FavoritesBackup.swift` implements three generations: `v1` favourites-only and `v2` full
single-profile backup (`Payload`, `version` 1/2) are still readable; **`ProfileBackup v1`**
(`MultiProfilePayload`, `format: "tajikdictionary.profile-backup"`, `:150-217`) holds all profiles with
`settings`, `favorites`, `progress`, `dailyLogs`, `app{platform,version}` and is the cross-platform format
shared with Android; `FavoritesBackupDocument: FileDocument` (`:338`) drives the SwiftUI
`fileExporter`/`fileImporter`.

Merge rules on import (`SettingsStore.importProfilesBackup` `:611`, `importRecords` `:675`): per flashcard keep the later `lastReviewedAt`/higher `masteryStage`, per daily log keep the maximum of each counter; entries are matched by `(lang, headword)` first and `entryId` second.

### 5.5 Re-linking after a data update (homograph-safe)

`DictionaryRepository.info()` (`:513`) returns `data_version`. `RootView.relinkUserDataIfNeeded`
(`TajikDictionaryApp.swift:142`) compares it to `UserDefaults` key `relinked_data_version_<profileId>` and,
when it changes, re-resolves every favourite/history/card and saves once.

Because ids are positional in the CSV, the 2026-11 audit renumbered **61,624** `(lang, search_key)` ids and
removed 551 headword keys (`docs/ENTRY_ID_MIGRATION_2026-11.md`). Two mechanisms make that safe:

- **Preview disambiguation for the 189 Tajik homographs.** `resolveEntryId(lang:headword:preview:)` (`:529`) first asks `chooseByPreview` (`:560`) to score every entry with the same `LOWER(headword)` by token overlap between the stored `preview` and that candidate's translation headwords; ties keep the old order (higher frequency, lower id). `RootView` passes `preview` for favourites (`:159`), history (`:190`) and flashcards (`:221`).
- **Content-addressed `data_version`.** The build writes `sha256:<first 16 hex of dictionary.csv>` (`tools/build_dictionary.py:434`), so a rebuild that changes nothing cannot re-trigger the migration, while any real data change does.

Known limitation: a saved word whose headword no longer exists is skipped (stale id kept), not deleted
(`docs/ENTRY_ID_MIGRATION_2026-11.md:77-82`).

### 5.6 iCloud / local snapshots

Every export also writes `Application Support/TajikDictionary/Backups/tajik-dictionary-profiles.json` and
copies it into `FileManager.url(forUbiquityContainerIdentifier: nil)/Documents` when that URL exists
(`SettingsStore.swift:767-781`). There is **no `.entitlements` file**, so the ubiquity container is normally
unavailable and only the local snapshot is written (§9).

## 6. Build, run, test

Coding can happen on the Windows machine, but every build step below requires macOS with Xcode.

**Prerequisites**
1. macOS with Xcode 16 or newer (project `objectVersion = 77`, `LastUpgradeCheck 2600`) and command-line tools: `xcode-select --install`. Python 3.9+ is needed only to regenerate the dictionary (`python3 --version`).
2. Apple ID / team for a device build — the project uses `CODE_SIGN_STYLE = Automatic` and
   `DEVELOPMENT_TEAM = QFQ4Y77UM9` (`project.pbxproj:343`, `:494`, `:605`). Either join that team or replace it in Xcode → target → Signing & Capabilities.

**Clone and open**

```bash
git clone https://github.com/shohrukh-akhmatov/tajikdictionaryios.git
cd tajikdictionaryios
open TajikDictionary.xcodeproj
```

Xcode resolves the three SPM packages to the versions in `Package.resolved` on first open (File → Packages → Resolve Package Versions re-resolves only if that file is deleted or edited).

**Build / run**

```bash
# from the repo root, list simulators first if "iPhone 17 Pro" is missing
xcrun simctl list devices available

xcodebuild -project TajikDictionary.xcodeproj -scheme TajikDictionary \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro' build

# or just press Run in Xcode with the TajikDictionary scheme
```

The shared scheme `TajikDictionary` builds `TajikDictionary.app` (Debug), includes the widget as a
dependency, and embeds `TajikDictionaryWidget.appex` via an "Embed Foundation Extensions" phase.

**Tests** (the command documented in `README.md:35-36`)

```bash
xcodebuild -project TajikDictionary.xcodeproj -scheme TajikDictionary \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro' test
```

These are host-app unit tests (`TEST_HOST` → `TajikDictionary.app`, `BUNDLE_LOADER` set,
`project.pbxproj:564-576`), so they need the app to build and they read the bundled `dictionary.sqlite`
directly (e.g. `DictionaryTests.swift:37`). There is no UI-test target and no CI. One trainer assertion is
known-stale (§9) — expect a red test until it is updated.

**Regenerate the dictionary** (after any CSV edit)

```bash
python3 tools/build_dictionary.py --self-test   # 14 normalization vectors
python3 tools/build_dictionary.py --check      # lint CSV (0 warnings required), print stats, write nothing
python3 tools/build_dictionary.py              # builds dictionary.sqlite and copies it into
                                               # every iOS/Android checkout it finds
python3 tools/build_dictionary.py --ranks ''   # optional: build without EN/RU usage ranks
```

`--ranks` defaults to `data/source/partner_ranks.csv` (`tools/build_dictionary.py:59`, `:454`); the build
copies one file byte-for-byte to every sibling checkout (`:502`). To inspect the result:
`sqlite3 TajikDictionary/Resources/dictionary.sqlite 'select * from metadata;'`.

**Release checklist visible in the code** — set real IDs before shipping:
`Core/Ads/AdConfig.swift:19-23` (production slots are empty, so Release keeps ads off), and
`Config/TajikDictionary-Info.plist:19-20` (`GADApplicationIdentifier` is still Google's test app id
`ca-app-pub-3940256099942544~1458002511`). Bundle versions: `MARKETING_VERSION = 1.0`,
`CURRENT_PROJECT_VERSION = 1` in all targets.

## 7. Feature map — "where do I find X?"

| Feature / responsibility | Where | Notes |
|---|---|---|
| App shell, 5 tabs, profile-scoped `.id` | `TajikDictionary/App/TajikDictionaryApp.swift:26` | tab enum at `:18` |
| Environment injection (`SettingsStore`, repository, container) | `TajikDictionary/App/TajikDictionaryApp.swift:257-268` | `ModelContainer` from `settings.activeModelContainer` |
| First-launch onboarding gate | `TajikDictionaryApp.swift:127` (`checkOnboarding`), `:85` cover | skipped if user data already exists |
| Deep links + Spotlight activation | `TajikDictionaryApp.swift:111-122`, `Data/SpotlightIndexer.swift:28-43` | `CSSearchableItemActionType`, `tajikdictionary://entry/<id>` |
| Re-link after a lexicon rebuild | `TajikDictionaryApp.swift:142` | preview-aware calls at `:159`, `:190`, `:221` |
| Search entry point + language detection | `Data/DictionaryRepository.swift:35`; `Core/Text/LanguageDetector.swift:9` | mode ∩ detected languages; Latin→en, `ғ ӣ қ ӯ ҳ ҷ`→tg, `ц щ ы ь`→ru |
| Prefix SQL and ranking | `DictionaryRepository.swift:187` (`prefixSearch`) | `search_key >= key AND < key+char(65535)`, exact → frequency → length |
| Fallbacks: stems / typos / phrases | `DictionaryRepository.swift:223` (`fuzzySearch`), `:124` (`wordByWordSearch`), `Core/Text/WordStemmer.swift:34` | stem affixes + edit distance ≤2 (`WordStemmer.swift:94`) |
| Keyboard folding / normalization | `Core/Text/TextNormalizer.swift:18`, `:56` | shared contract with `tools/build_dictionary.py:94` and Android |
| Latin ⇄ Cyrillic transliteration | `Core/Text/TajikTransliterator.swift:9` (`toLatin`), `:85` (`fromLatin`), `:108` (`looksLatin`) | `fromLatin` is the inverse used by answer checking |
| Search screen, mode switcher, letter bar | `Features/Search/SearchView.swift:4`, `:26`, `:64` | `ModeSwitcher` at `Components/SharedComponents.swift:117`, letter bar `:169` |
| Debounce (150 ms), cancellation, cross-mode hint | `Features/Search/SearchViewModel.swift:57`, `SearchView.swift:357-370`, `:123-132` | hint uses `SearchOutcome.suggestedMode` |
| Home content: Word of the Day, topics, recent | `SearchView.swift:194`, `:198`, `:232`, card `:277` | WOTD in `DictionaryRepository.swift:458` (`frequency >= 50`, `daysSinceEpoch % count`) |
| Topics list / topic screen | `DictionaryRepository.swift:278`, `Features/Search/TopicEntriesView.swift:3` | practice button syncs study mode at `:48` |
| Entry detail: sections, links, examples | `Features/Detail/EntryDetailView.swift:4`, `:80`, `:270`, `:441`, `:461` | loads via `DictionaryRepository.detail(id:mode:)` `:328` |
| Copy / Share / favourite / history / mark known | `EntryDetailView.swift:148`, `:163`, `:493`, `:507`, `:577` | share text built at `:530` |
| Offline TTS (RU/EN) + speech speed | `Components/SharedComponents.swift:273` (`SpeechSpeaker`), `:276`, `:285`; `SettingsStore.swift:219` | `Language.speechLocaleIdentifier` (`Domain/Language.swift:25`); no Tajik locale |
| Font size setting | `SettingsStore.swift:161`, applied at `EntryDetailView.swift:119` | Small/Medium/Large multipliers |
| SM-2 scheduler + flashcard quiz | `Domain/FlashcardScheduler.swift:16`, `:19`; `Features/Study/StudyView.swift:12`, grade `:298` | `again=1`, `good=4`, `easy=5`; 1/6 days then `interval × EF` |
| Trainer ordering + usage ranks | `Domain/WordGameEngine.swift:283` (`trainerOrder`), `DictionaryRepository.swift:713-733`; `data/source/partner_ranks.csv` | `partnerRank` asc → `frequency` desc → id; ranks loaded by `tools/build_dictionary.py:231` into `entries.rank` |
| Round queues / challenges / cloze | `Domain/WordGameEngine.swift:298`, `:398`, `:445`, `:530`, `:575`, `:667`, `:684` | `challengeKind` at `:526`: choice ≤ stage 1, typing after |
| Lingvist recall UI + Latin input | `Features/Study/WordGameView.swift:307` (`typingAnswerArea`), `:368` (`answerDiff`), `:51`; `WordGameEngine.swift:721-722` | no letter counts; `looksLatin`+`fromLatin` accept "salom" |
| Game round orchestration | `Features/Study/WordGameView.swift:22`, `:592` (`startNewRound`), `:784` (`completeAnswer`) | persistence `:870`, completion `:944` |
| Round summary, streak, XP, share | `WordGameView.swift:480-540`, `WordGameEngine.swift:950` (`computeSummary`) | "Round complete, <name>!" at `:480` |
| Learn tab + progress screen + vocabulary | `Features/Study/LearnView.swift:4`, `:49`, `:81`, `:195`; `LearnProgressView.swift:5`; `VocabularyListView.swift:24` | placement `:113`, progress link `:252`, vocab round `:140` |
| Placement test | `Features/Study/PlacementTestView.swift:4`, `WordGameEngine.swift:851`, `:888` | result view `:131`, saved via `SettingsStore.applyPlacement` `:308` |
| Profiles: registry, add/switch/delete, UI | `Data/SettingsStore.swift:94-128`, `:318`, `:371`, `:383`; `ProfileSwitcherViews.swift:26`, `:45`, `:95`, `:297`, `:451` | types `Domain/Models.swift:105-199`, `MAX_PROFILES = 3`, editor `:530` |
| "Who's learning?" picker | `Features/Study/LearnView.swift:93-103`, `SettingsStore.swift:122-128` | 10-minute cooldown `Models.swift:184`; toggle `SettingsView.swift:74` |
| Kid mode behaviour | `Domain/Models.swift:105-123`, `WordGameView.swift:699`, `:291`, `:546`, `Core/Ads/StickyBannerAd.swift:24` | 6-word rounds, goal 5, no skip-as-known, banners off; tile UI removed (§9) |
| Per-profile SwiftData containers | `Data/SettingsStore.swift:499-545` | default store vs `learning_<id>.store` |
| Export / import / iCloud snapshot | `SettingsStore.swift:549`, `:611`, `:767`; `Data/User/FavoritesBackup.swift:7` | UI `SettingsView.swift:110-208`, `fileExporter` `:180`, `fileImporter` `:193` |
| Learning language vs dictionary mode | `Features/Settings/SettingsView.swift:28-29`; `FavoritesView.swift:64`, `TopicEntriesView.swift:48` | separate per-profile `studyMode`, synced when practising |
| Onboarding flow (4 steps) | `Features/Onboarding/OnboardingView.swift:5` | finish callback from `TajikDictionaryApp.swift:95` |
| Grammar / alphabet reference | `Features/Settings/GrammarGuideView.swift:3` | opened from Settings `:99` |
| Share cards (render + share sheet) | `Features/Share/ShareCard.swift:7` (`AppLinks`), `:105`, `:106`, `:229`, `:249`, `:274` | 360×450 pt rendered at ×3 = 1080×1350 |
| Ads config, waterfall, consent, pacing, banner | `Core/Ads/AdConfig.swift:13`, `AdsManager.swift:61`, `:135`, `:142`, `:186`, `ConsentManager.swift:1`, `StickyBannerAd.swift:17`, `:24`, `:201` | Yandex 8.x completion API; UMP module `UserMessagingPlatform`; `adContentSize()` |
| Word-of-the-Day widget | `TajikDictionaryWidget/WordOfTheDayWidget.swift:14`, `:94`, `:162`, `:157` | reads its own bundled sqlite; families `:172` |
| Data build, lint, ranks, data_version | `tools/build_dictionary.py:54`, `:231`, `:332-347`, `:434` | `--check` must stay at 0 warnings |
| Dark/light palette and badges | `Components/SharedComponents.swift:4` (`AppTheme`), `Domain/Language.swift:34` | colours in `docs/FEATURES_AND_UI.md` |

**Common tasks**

- **Add a screen** → create `Features/<Area>/<Name>View.swift` under `TajikDictionary/` (the synchronized group picks it up; no `project.pbxproj` edit). Reach it from a tab in `TajikDictionaryApp.swift:37`, or add a `.navigationDestination(for:)` in `SearchView.swift:82`. Add strings to `Resources/Localizable.xcstrings` for `en`/`ru`/`tg` (source language `en`); UI literals use `String(localized:)`.
- **Add or change a dictionary query** → add a method to the `DictionaryRepository` actor (bind text/int only — `SQLiteValue` has two cases; read nullable ints with `SQLiteRow.intOrNil`), expose value types from `Domain/Models.swift`, call it from a view model or `.task`. Keep semantics documented in `docs/DATA_AND_SEARCH.md`.
- **Change search ranking or fallback order** → `DictionaryRepository.search` (`:35`) plus helpers at `:153/:187/:223`; mirror in the Android repo and update `docs/DATA_AND_SEARCH.md`.
- **Change trainer ordering** → edit the build-time curriculum in `shared/tools/build_dictionary.py` (which pre-computes `entries.learn_rank_en` and `entries.learn_rank_ru` from `shared/data/source/usage_freq.csv`), rebuild `shared/dist/dictionary.sqlite`, and bump the submodule (`./tools/bump_data.sh`). Both apps simply read `ORDER BY learn_rank_*` (`shared/spec/DATA_AND_SEARCH.md`).
- **Change the re-link** → `resolveEntryId(lang:headword:preview:)` (`:529`) + `chooseByPreview` (`:560`); always pass the stored `preview`, then run the checklist in `docs/ENTRY_ID_MIGRATION_2026-11.md`.
- **Add a word / collocation / fix a translation** → edit `data/source/dictionary_supplement.csv` (or `dictionary.csv` for in-place fixes) inside the `tajikdictionary-data` repo, run `python3 tools/build_dictionary.py --write-golden && python3 tools/verify.py`, commit `tajikdictionary-data`, then run `./tools/bump_data.sh` in both app repos. Append new rows only — ids are positional and stored in favourites/history/flashcards.
- **Add a per-profile setting** → add a `for profileId` key (`SettingsStore.swift:84-89`), load it in `reloadActiveProfileSettings` (`:273`), add it to `ProfileSettingsBackup` (`FavoritesBackup.swift:68`) for export/import, and cover it in `DictionaryTests.testMultiLearnerProfilesLimitAndSettingsIsolation` (`:410`).
- **Change ad placements or IDs** → `Core/Ads/AdConfig.swift` (slots + pacing), call sites `WordGameView.swift:546`, `.stickyBannerAd()`; keep `GADApplicationIdentifier` in sync in `Config/TajikDictionary-Info.plist`.
- **Add a widget family or a second widget** → `TajikDictionaryWidget/WordOfTheDayWidget.swift`, then add the file manually to the widget target (classic group, `project.pbxproj:107`).

## 8. Conventions & gotchas

- **Swift 6 strict concurrency everywhere** (`SWIFT_STRICT_CONCURRENCY = complete`, `SWIFT_VERSION = 6.0` in all targets). Cross-actor work must be `Sendable`; the repository is an `actor`, so all dictionary reads are `await`. SDK ObjC types are bridged explicitly — e.g. `extension GoogleMobileAds.InterstitialAd: @retroactive @unchecked Sendable` at the end of `AdsManager.swift`.
- **State is `@Observable`**, not `ObservableObject`/`@Published`. Inject with `.environment(settings)`, read with `@Environment(SettingsStore.self)`; mutating settings from a view needs `@Bindable`.
- **Two storage systems, never mixed:** dictionary data is read-only SQLite; all user data is SwiftData. Do not add user tables to `dictionary.sqlite` and do not copy dictionary rows into SwiftData beyond id/lang/headword/preview snapshots.
- **`dictionary.sqlite` is generated** — never hand-edit it. Ids are positional, so reordering or deleting CSV rows silently corrupts favourites; the `data_version` re-link pass is the safety net, not a licence to reorder (the whole 2026-11 audit obeyed "no row deleted, no row reordered").
- **Single build-time trainer order.** `entries.learn_rank_en` / `learn_rank_ru` are computed once at build time in `shared/tools/build_dictionary.py` from unified written+spoken Zipf data (`usage_freq.csv`), with collocation gating (phrases after their component words) and golden verification (`shared/spec/learn_order_{en,ru}.txt`). Usage ranks order training only — never search ranking or translations.
- **Data-hygiene linter is load-bearing.** `--check` enforces no bracket literals, no duplicate items inside a row, no leading dictionary abbreviations and no comma-joined glosses (`tools/build_dictionary.py:332-347`); the 2026-11-29 audit regressions all came from rows that broke these rules. Keep it at 0 warnings.
- **`resolveEntryId` must be called with `preview`** when re-linking. The two-argument overload (`:520`) exists but cannot tell the 189 Tajik homographs apart, so it may pin a saved word to the wrong sense.
- **The `.sqlite` ships twice** (app + widget appex) because the widget opens its own bundle copy (`WordOfTheDayWidget.swift:23`). Expect ~23 MB of bundled lexicons; changing this means sharing a container/app group (no entitlements file exists today).
- **File-system synchronized groups**: files under `TajikDictionary/` and `TajikDictionaryTests/` are picked up automatically; files under `TajikDictionaryWidget/` are not.
- **`try!` on startup**: `DictionaryRepository()` is force-tried in an `EnvironmentKey` default and in `@main` (`TajikDictionaryApp.swift:5-9`, `:259`), and the default `ModelContainer` is force-tried (`SettingsStore.swift:515`). A missing/corrupt bundle resource crashes at launch rather than degrading.
- **`docs/` is shared with Android** — `DATA_AND_SEARCH.md`, `FEATURES_AND_UI.md`, `ROADMAP.md`, `FAMILY_PROFILES_ROADMAP.md` say they must stay identical; the audit/analysis docs cover both platforms. Edit both or none. Note `docs/FAMILY_PROFILES_ROADMAP.md:42` still claims per-profile settings use `UserDefaults(suiteName: "profile.<id>")`; the code uses key suffixes (`SettingsStore.swift:84-89`).
- **Debug vs Release ads**: Debug always uses demo/test units and `AdConfig.isEnabled == true`; Release computes `isEnabled` from all production slots being non-empty (`AdConfig.swift:31-47`), so empty IDs silently disable ads.
- **Windows workstation**: editing, grepping and the Python pipeline work here, but `xcodebuild`, the simulator and XCTest do not; verify compiler/SwiftUI changes on a Mac. On this machine `python3` is not on `PATH` (use `py`).
- **Localization is a String Catalog** (`Resources/Localizable.xcstrings`, 335 keys, `sourceLanguage: en`), not `.strings` files; `LOCALIZATION_PREFERS_STRING_CATALOGS = YES`.
- Tests are host-app tests and hit the real bundled database, so a broken `dictionary.sqlite` fails tests, not just the app.

## 9. Known issues / TODO / roadmap

- **A trainer test is stale.** `DictionaryTests.swift:395` still asserts `goItem.challengeKind == .wordBuilder`, but `WordGameEngine.challengeKind` (`:526`) now returns only `.multipleChoice` (stage ≤ 1) or `.typing`. That assertion cannot pass; update it when the suite is next run on macOS.
- **Kid mode lost its tile UI.** `WordGameView` maps child items' `.typing` to `.wordBuilder` (`:699-707`), but the builder branch was deleted — `.wordBuilder` now renders the same typing field as `.typing` (`WordGameView.swift:275`). So kid mode currently asks children to type, exactly what the tile UI existed to avoid; `GameRoundItem.tiles` and `makeTiles` (`WordGameEngine.swift:206`, `:647`) are dead code.
- **Docs drift after the audit:** `docs/DATA_AND_SEARCH.md:24` still says `user_version = 1` and omits `entries.rank` (actual 3); `docs/ENTRY_ID_MIGRATION_2026-11.md:67` checks `user_version == 2` (rank later bumped it to 3); `docs/DATABASE_ANALYSIS.md:14-18` snapshots 63,984 entries / 209,230 translations / 11,509,760 bytes (actual 63,663 / 207,968 / 11,558,912); `docs/APP_ANALYSIS.md:29-34` still lists missing `looksLatin`/`fromLatin` as a P0 blocker (now implemented at `TajikTransliterator.swift:85`, `:108`) and `:21` still describes kid mode as Multiple Choice & Word Builder.
- **Tooling referenced by the audit report is not in this repo.** `docs/AUDIT_REPORT_2026-11.md:3` cites `scripts/write_audit_report.py` and `extracted/`; they live in `D:\My Projects\tajik-dictionary-books` with `build_partner_ranks.py` and the OpenSubtitles lists. That repo is the second half of the data pipeline.
- **Removed headwords stay in user data** (551 keys dropped by the audit): the re-link skips them and the UI treats the stale id as a missing entry (`docs/ENTRY_ID_MIGRATION_2026-11.md:77-82`).
- **Only 136 of 18,487 Tajik entries have examples**, and evidence coverage in the audit was 98.4% (296 rows had no book evidence); cloze exercises inherit that sparseness.
- **No Tajik TTS**: `Language.speechLocaleIdentifier` is `nil` for Tajik (`Domain/Language.swift:25`) and `SpeechSpeaker.canSpeak` needs a `tg-TJ` voice (`SharedComponents.swift:276`), so Tajik entries are silent.
- **No app icon artwork**: `AppIcon.appiconset/Contents.json` declares one 1024×1024 slot with no image; **iCloud backup is best-effort** because no `.entitlements` exists, so `url(forUbiquityContainerIdentifier: nil)` (`SettingsStore.swift:775`) normally returns `nil` and only the local snapshot is written.
- **No CI and no data-parity gate**: nothing builds or tests on push; the iOS↔Android CSV/SQLite hash comparison is a manual audit step (`docs/ROADMAP.md:37` still lists CI as missing).
- **Release blockers**: production ad slots empty (`AdConfig.swift:19-23`), AdMob app id still the Google sample (`Config/TajikDictionary-Info.plist:19-20`), no privacy policy/landing page (`docs/FAMILY_PROFILES_ROADMAP.md:176-179`).
- **Roadmap `[ ]` items** in `docs/FAMILY_PROFILES_ROADMAP.md`: parent PIN (`:82`), per-child reminder/time limit (`:83`), picture topics (`:84`), parent overview (`:88`), family streak (`:89`), daily reminder on iOS (`:182`); in `docs/ROADMAP.md`: OTA updates (`:48`), community submissions (`:49`), camera OCR (`:30`).
- **Stale counts elsewhere**: `docs/ROADMAP.md:18` still says "8,041 Tajik / 29,893 total entries" vs 18,487 / 63,663 today; `data/source/dictionary_supplement.csv` remains header-only.

## 10. Related projects

- `D:\My Projects\dictionaryandroid` — the Android twin (`tajikdictionaryandroid`). It shares `data/source/dictionary.csv`, `partner_ranks.csv`, `dictionary_supplement.csv`, `tools/build_dictionary.py` and all shared `docs/`; both apps must behave identically. **Evidence:** the bundled SQLite files are byte-identical (SHA-256 `f7f9ec14…080cb7`, 11,558,912 bytes each), `tools/build_dictionary.py:64-75` copies one built database into every sibling checkout, and the audit reports CSV and SQLite parity (`docs/AUDIT_REPORT_2026-11.md:83-94`).
- `D:\My Projects\tajik-dictionary-books` — the data/tooling repo: `scripts/build_partner_ranks.py` (→ `partner_ranks.csv`), audit tools (`deterministic_audit.py`, `merge_qa.py`, `write_audit_report.py`), `datasets/frequency/` (OpenSubtitles lists) and `extracted/` (Muller 2007, Farhangi 2006 artefacts). The docs call it `booksofdictionary` and write `D:\Projects\booksofdictionary`; neither name exists locally — this folder is the real one.
- `D:\My Projects\books` — PDF source dictionaries (`novyj-russko-tadzhikskij-slovar.pdf`, two English–Russian dictionaries) that feed extraction; the repo counterpart is `tajik-dictionary-books`.
- `D:\My Projects\.doc-template.md` — the documentation standard this file follows.
