# Tajik Dictionary (iOS)

**Repo:** `shohrukh-akhmatov/tajikdictionaryios` · **Local folder:** `dictionaryios` · **Primary language:** Swift 6 · **Status:** active

> An offline-first Tajik ⇄ Russian / Tajik ⇄ English dictionary and learning app for iPhone and iPad.
> One bundled read-only `dictionary.sqlite` (63,650 entries) powers instant mixed-language search, while
> SwiftData keeps saved words, history, flashcards and per-profile study progress separate from the lexicon.
> It ships with an SM-2 word game, up to three local learner profiles ("kid mode"), a Word-of-the-Day
> widget, CoreSpotlight lookup, a cross-platform JSON backup and a Yandex-first/AdMob-fallback ad waterfall.

## At a glance

| | |
|---|---|
| Type | iOS app (iPhone + iPad) with a WidgetKit extension and an XCTest bundle |
| Stack | Swift 6 (strict concurrency), SwiftUI, `@Observable`, SQLite3 C API (read-only), SwiftData, WidgetKit, CoreSpotlight, AVSpeechSynthesizer, Swift Package Manager |
| Min platform | iOS 17.0 (`IPHONEOS_DEPLOYMENT_TARGET = 17.0` in every target) |
| Package / bundle id | `tj.tajikdictionary` (app) · `tj.tajikdictionary.widget` (extension) · `tj.tajikdictionary.tests` |
| Build system | Xcode project `objectVersion = 77` (Xcode 16+) with file-system synchronized groups + 3 SPM packages |
| Entry point | `TajikDictionary/App/TajikDictionaryApp.swift:256` (`@main`), root UI at `TajikDictionary/App/TajikDictionaryApp.swift:26` |
| Tests | `TajikDictionaryTests/` — XCTest host-app tests: `DictionaryTests.swift` (15 tests), `AdsLogicTests.swift` (28 tests) |
| CI | none — no `.github/` directory exists in this repo |
| Docs here | `README.md`, `docs/DATA_AND_SEARCH.md`, `docs/FEATURES_AND_UI.md`, `docs/ROADMAP.md`, `docs/FAMILY_PROFILES_ROADMAP.md` |
| Size | 45 Swift files / 10,863 lines, 1 Python tool (402 lines), 63 files / ~13.8 MB (11.4 MB of that is `dictionary.sqlite`); last commit `90fbfe1` on 2026-11-23 |

## 1. What it does

**Lookup**
- Two bidirectional modes — `TJK ⇄ RUS` (default) and `TJK ⇄ ENG` — in one search field; every result carries a `[TJ]`/`[RU]`/`[EN]` badge, so there is no direction switch.
- Tajik keyboard folding: typing `хурдан` on a Russian keyboard finds `хӯрдан` (`ғ→г`, `қ→к`, `ҳ→х`, `ҷ→ч`, `ӣ→и`, `ӯ→у`, `й` preserved).
- Quick-insert letter bar `ғ ӣ қ ӯ ҳ ҷ`; cross-mode hint ("Looks like English — switch to TJK ⇄ ENG?"); 150 ms debounced prefix search ranked exact → frequency → shorter headword.
- Fallback chain: prefix → morphological stems (`ме-`, `на-`, `би-`, `-ҳо`, `-он`, `-ам/-ат/-аш`) → bounded edit-distance typo match → word-by-word phrase lookup.
- Browsable topics (25 topics in the data, e.g. `adjectives` 15,448 rows, `verbs` 9,367, `food` 885), recent searches (last 15 shown), deterministic offline Word of the Day.

**Entry detail**
- Translations grouped by language with usage notes, trilingual examples, homographs, synonyms, related words; every translation is tappable.
- Copy, Share (`ShareLink`), favourite star, offline TTS for Russian/English (`AVSpeechSynthesizer` at `0.75×` or `1.0×`), adjustable word font size, "already know this" / queue-for-practice actions.

**Study (Learn tab)**
- Today's goal, streak, XP, CEFR level, text-coverage estimate, achievements; separate Progress screen with analytics and a vocabulary list.
- Word game rounds built from Saved words, a topic, "due" cards or weak cards: typing, multiple choice, letter tiles, cloze, teaching cards, SM-2/retention scheduling.
- Placement (level) test producing a CEFR level; offline 4-step onboarding on first launch.
- Up to **3 local learner profiles** per phone, "Who's learning?" picker (skipped within 10 minutes), Family & Learners board, avatar/colour editor, **kid mode** (6-word rounds, choice+tiles only, goal 5, no "skip as known", ads disabled).
- Share cards (1080×1350 PNG) for round results, placement level, streak and achievements.

**OS integration & monetization**
- Home-screen Word-of-the-Day widget (`systemSmall`/`systemMedium`) that opens `tajikdictionary://entry/<id>`; CoreSpotlight indexing of the top 250 entries; deep links `tajikdictionary://entry/<id>`.
- Google UMP (GDPR/TCF) consent after onboarding, a "Privacy settings" row when required, pin-bottom banners on Dictionary/Learn/Saved/History, a separate banner on entry detail, interstitials at most every 3 rounds **and** 3 minutes, and no ads inside rounds, flashcards, onboarding or the placement test.
- UI localized in English, Russian and Tajik (`en`, `ru`, `tg`; 335 keys in the string catalog); Light/Dark/System; fully offline, no accounts, no analytics SDKs.

## 2. Repository layout

```
.
├── TajikDictionary.xcodeproj/          Xcode project (objectVersion 77, SPM refs), shared scheme
├── TajikDictionary/                    app target — auto-included via a synchronized root group
│   ├── App/                            TajikDictionaryApp.swift (RootView, tabs, deep links, relink)
│   ├── Features/                       one folder per screen: Search, Detail, Study, Favorites,
│   │                                   History, Settings, Onboarding, Share
│   ├── Data/                           DictionaryRepository.swift, SettingsStore.swift,
│   │   │                               SpotlightIndexer.swift, User/ (SwiftData models + backup formats)
│   ├── Domain/                         Models.swift, Language.swift, FlashcardScheduler.swift,
│   │                                   WordGameEngine.swift (game/placement/summary logic)
│   ├── Core/
│   │   ├── Database/                   SQLiteDatabase.swift (thin read-only SQLite3 wrapper)
│   │   ├── Text/                       TextNormalizer, LanguageDetector, WordStemmer, TajikTransliterator
│   │   └── Ads/                        AdConfig, AdsManager, ConsentManager, StickyBannerAd, waterfall/pacing
│   ├── Components/SharedComponents.swift  AppTheme, ModeSwitcher, TajikLettersBar, SpeechSpeaker, …
│   └── Resources/                      dictionary.sqlite (11.4 MB, generated), Localizable.xcstrings,
│                                       Assets.xcassets (AppIcon slot is empty — no artwork yet)
├── TajikDictionaryTests/               XCTest targets files (synchronized root group)
├── TajikDictionaryWidget/              WidgetKit extension: Info.plist + WordOfTheDayWidget.swift
├── Config/TajikDictionary-Info.plist   app Info.plist: URL scheme, AdMob app ID, 228 SKAdNetwork IDs
├── data/source/                        dictionary.csv (2.2 MB, source of truth) + header-only supplement
├── tools/build_dictionary.py           CSV → SQLite builder, linter and normalizer (shared with Android)
└── docs/                               shared specs/roadmaps, kept identical to the Android repo
```

`TajikDictionary/` and `TajikDictionaryTests/` are *file-system synchronized* groups, so new files in those
trees join the target automatically. The widget is a classic group and must be added by hand
(`project.pbxproj:107-116`). `dictionary.sqlite` is referenced both from the root group
(`project.pbxproj:56`) and by the widget's Resources phase (`project.pbxproj:291`), so the 11.4 MB file is
copied into the app **and** into the `.appex`.

## 3. Architecture

**Layers**
- `Features/` — SwiftUI screens only; they read `@Environment(SettingsStore.self)`, `@Environment(\.dictionaryRepository)` and SwiftData via `@Query`/`modelContext`.
- `Data/DictionaryRepository.swift:4` — an `actor` over `SQLiteDatabase`; every dictionary read goes through it, so all SQL lives in one file.
- `Data/SettingsStore.swift:56` — the single `@Observable` app-state object: profile registry, device-wide and per-profile settings, the per-profile `ModelContainer`, and backup export/import.
- `Domain/` — pure value types and logic (no SwiftUI, no SQLite): models, SM-2 scheduler, `WordGameEngine` (queues, challenges, placement, summaries).
- `Core/` — infrastructure: SQLite wrapper, text normalization/detection/stemming, ad stack.
- `Components/` — shared visual vocabulary and `SpeechSpeaker`.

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
    Ads --> Y["YandexMobileAds 8.7"]
    Ads --> G["GoogleMobileAds 13.13 + UMP 3.1"]
```

**External services:** no backend, no accounts, no sync. The only network SDKs are the ad stack — Yandex first, Google AdMob as the waterfall fallback, UMP for GDPR/TCF consent. Everything else (dictionary, study data, backups, widget) is local.

## 4. Dependencies

Direct SPM dependencies (all remote, pinned only by minimum version — there is **no `Package.resolved`** in the repo):

| Name | Version | Purpose | Notes |
|---|---|---|---|
| `yandexmobile/yandex-ads-sdk-ios` → `YandexMobileAds` | `8.7.0`, `upToNextMajorVersion` | primary ad SDK for banner/interstitial legs | demo units in Debug, ids empty in Release |
| `googleads/swift-package-manager-google-mobile-ads` → `GoogleMobileAds` | `13.13.0`, `upToNextMajorVersion` | fallback ad SDK | test units in Debug |
| `googleads/swift-package-manager-google-user-messaging-platform` → `GoogleUserMessagingPlatform` | `3.1.0`, `upToNextMinorVersion` | GDPR/TCF consent form | shown after onboarding |

Apple frameworks used directly: `SwiftUI`, `SwiftData`, `WidgetKit`, `SQLite3`, `CoreSpotlight`, `UniformTypeIdentifiers`, `AVFoundation` (via `AVSpeechSynthesizer`), `XCTest`.

Dev-only tooling: **Xcode 16+** (the project uses `objectVersion = 77`, `LastUpgradeCheck = 2600`; the widget links `iPhoneOS26.0.sdk` framework paths) and **Python 3.9+** for `tools/build_dictionary.py` (standard library only — no pip packages, no virtualenv).

## 5. Data model & storage

### 5.1 Lexicon — bundled SQLite, read-only

`TajikDictionary/Resources/dictionary.sqlite` is generated; the app opens it with
`SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX` (`SQLiteDatabase.swift:26`) and never writes to it.

```sql
metadata     (key TEXT PK, value TEXT)                      -- schema_version, data_version, built_at, source, stats
entries      (id INTEGER PK, lang TEXT, headword TEXT, search_key TEXT,
              pos TEXT, frequency INTEGER, topic TEXT)
translations (id INTEGER PK, from_id INTEGER, to_id INTEGER, position INTEGER, note TEXT)
examples     (id INTEGER PK, entry_id INTEGER, tg TEXT NOT NULL, ru TEXT, en TEXT)
-- idx_entries_lang_key(entries.lang, search_key), idx_translations_from(translations.from_id, position)
```

Actual contents of the checked-in file (queried read-only):

| Fact | Value |
|---|---|
| `metadata.data_version` | `2026.11.22.1638` |
| `metadata.built_at` | `2026-11-22T16:38:09+00:00` |
| Entries | 63,650 total — `tg` 18,447 · `ru` 24,113 · `en` 21,090 |
| Translation links | 207,970 (always written in both directions) |
| Examples | 120 |
| Topics | 25 distinct values |

The CSV has 18,447 data rows, i.e. one row per Tajik entry; Russian and English entries are generated and
deduplicated by headword. `search_key` is the normalized form from §5.3.

### 5.2 User data — SwiftData, one store per profile

Four models (`Data/User/UserModels.swift`), all keyed by dictionary entry id and duplicated `lang`/`headword`
so records can be re-linked after a dictionary rebuild:

| Model | Key fields | Purpose |
|---|---|---|
| `FavoriteItem` (`:5`) | `@Attribute(.unique) entryId`, `lang`, `headword`, `preview`, `addedAt` | saved words |
| `HistoryItem` (`:26`) | same + `viewedAt`; `maxItems = 200` (`:43`) | recent lookups, trimmed in `EntryDetailView.recordHistory` (`:522-527`) |
| `FlashcardProgress` (`:48`) | `entryId`, `repetitions`, `intervalDays`, `easeFactor`, `nextReviewAt`, `masteryStage`, `stabilityDays`, `lapses`, `lastReviewedAt`, `isKnownSkipped` | SM-2 / retention state per word |
| `DailyStudyLog` (`:109`) | `@Attribute(.unique) dateKey` + reviewed/learned/XP/rounds/seconds/correct counts | streak, goal, analytics |

Storage locations (`SettingsStore.swift:499-545`):
- **Default profile** (`id == "default"`, name "Me"): `try! ModelContainer(for: schema)` — SwiftData's default `Application Support/default.store`.
- **Additional profiles:** `Application Support/TajikDictionary/learning/learning_<safeId>.store`, one `ModelContainer` cached per profile in `containersByProfile`.
- Deleting a profile removes `learning_*.store` plus `-wal`/`-shm` (`:538-545`) and its scoped `UserDefaults` keys (`:488-495`).

Settings live in plain `UserDefaults` (`SettingsStore.swift:61-90`): device-wide `dictionary_mode`, `appearance_theme`, `speech_rate`, `font_scale`, `has_completed_onboarding`, `active_profile_id`, `profiles_json_v1`, `profile_stats_json_v1`; per-profile values use suffixed keys such as `daily_goal_<profileId>`, `study_mode_<profileId>`, `placement_level_<profileId>`.

Migration story: there is **no** `VersionedSchema`/`SchemaMigrationPlan` anywhere in the repo. The schema is additive, opening a per-profile container falls back to the default store on failure (`SettingsStore.swift:519-520`), and dictionary-schema evolution is handled out-of-band by regenerating `dictionary.sqlite` and bumping `metadata.data_version` (which triggers the §5.5 re-link).

### 5.3 Text normalization contract

`Core/Text/TextNormalizer.swift:18` must match `tools/build_dictionary.py::normalize` and Android's
`TextNormalizer.kt`: lowercase → NFD → drop combining marks except U+0306 (breve, keeps `й`) → NFC →
fold `ғ→г, қ→к, ҳ→х, ҷ→ч` → strip apostrophes/backticks → non-word → space → collapse spaces.
`searchKey` (`:56`) additionally drops a leading `"to "`. Fourteen test vectors are asserted in
`TajikDictionaryTests/DictionaryTests.swift:7`.

### 5.4 Backup formats

`Data/User/FavoritesBackup.swift` implements three generations:
- `v1` favourites-only and `v2` full single-profile backup (`Payload`, `version` 1/2) — still readable.
- **`ProfileBackup v1`** (`MultiProfilePayload`, `format: "tajikdictionary.profile-backup"`, `:150-217`) — all profiles with `settings`, `favorites`, `progress`, `dailyLogs`, `app{platform,version}`; the cross-platform format shared with Android.
- `FavoritesBackupDocument: FileDocument` (`:338`) drives the SwiftUI `fileExporter`/`fileImporter`.

Merge rules on import (`SettingsStore.importProfilesBackup` `:611`, `importRecords` `:675`): per flashcard keep the later `lastReviewedAt`/higher `masteryStage`, per daily log keep the maximum of each counter; entries are matched by `(lang, headword)` first and `entryId` second.

### 5.5 Re-linking after a data update

`DictionaryRepository.info()` returns `data_version`; `RootView.relinkUserDataIfNeeded`
(`TajikDictionaryApp.swift:142`) compares it to `UserDefaults` key `relinked_data_version_<profileId>` and,
when it changes, re-resolves every favourite/history/card by `(lang, headword)`, merges duplicates and
saves. This is what makes `@Attribute(.unique) entryId` safe across dictionary rebuilds.

### 5.6 iCloud / local snapshots

Every export also writes `Application Support/TajikDictionary/Backups/tajik-dictionary-profiles.json`, and
additionally copies it into `FileManager.url(forUbiquityContainerIdentifier: nil)/Documents` when that URL
exists (`SettingsStore.swift:767-781`). There is **no `.entitlements` file** in the repo, so the ubiquity
container is normally unavailable and only the local snapshot is written — see §9.

## 6. Build, run, test

Coding can happen on the Windows machine, but every build step below requires macOS with Xcode.

**Prerequisites**
1. macOS with Xcode 16 or newer (project `objectVersion = 77`, `LastUpgradeCheck 2600`), command-line tools installed: `xcode-select --install`.
2. Apple ID / team for a device build — the project uses `CODE_SIGN_STYLE = Automatic` and
   `DEVELOPMENT_TEAM = QFQ4Y77UM9` (`project.pbxproj:343`, `:494`, `:605`). Either join that team or replace it in Xcode → target → Signing & Capabilities.
3. Python 3.9+ only if you regenerate the dictionary (`python3 --version`).

**Clone and open**

```bash
git clone https://github.com/shohrukh-akhmatov/tajikdictionaryios.git
cd tajikdictionaryios
open TajikDictionary.xcodeproj
```

Xcode resolves the three SPM packages on first open (File → Packages → Resolve Package Versions if needed).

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
directly (e.g. `DictionaryTests.swift:37`). There is no UI-test target and no CI.

**Regenerate the dictionary** (after any CSV edit)

```bash
python3 tools/build_dictionary.py --self-test   # 14 normalization vectors
python3 tools/build_dictionary.py --check      # lint CSV, print stats, write nothing
python3 tools/build_dictionary.py              # builds dictionary.sqlite and copies it into
                                               # every iOS/Android checkout it finds
```

Optional sanity check of the built file:

```bash
sqlite3 TajikDictionary/Resources/dictionary.sqlite 'select * from metadata;'
```

**Release checklist visible in the code** — set real IDs before shipping:
`Core/Ads/AdConfig.swift:19-23` (production slots are empty, so Release keeps ads off), and
`Config/TajikDictionary-Info.plist:19-20` (`GADApplicationIdentifier` is still Google's test app id
`ca-app-pub-3940256099942544~1458002511`). Bundle versions: `MARKETING_VERSION = 1.0`,
`CURRENT_PROJECT_VERSION = 1` in all targets.

## 7. Feature map — "where do I find X?"

| Feature / responsibility | Where | Notes |
|---|---|---|
| App shell, 5 tabs, profile-scoped `.id` | `TajikDictionary/App/TajikDictionaryApp.swift:26` | tab enum at `:18` |
| Environment injection (`SettingsStore`, repository, container) | `TajikDictionary/App/TajikDictionaryApp.swift:256-268` | `ModelContainer` comes from `settings.activeModelContainer` |
| First-launch onboarding gate | `TajikDictionary/App/TajikDictionaryApp.swift:127` (`checkOnboarding`), `:85` cover | skipped silently if user data already exists |
| Deep links + Spotlight activation | `TajikDictionary/App/TajikDictionaryApp.swift:111-122`, `Data/SpotlightIndexer.swift:28-43` | `CSSearchableItemActionType` and `tajikdictionary://entry/<id>` |
| Re-link user data after a lexicon rebuild | `TajikDictionary/App/TajikDictionaryApp.swift:142` | driven by `metadata.data_version` |
| Search entry point (whole fallback chain) | `TajikDictionary/Data/DictionaryRepository.swift:35` | mode + language detection + 4 fallbacks |
| Prefix SQL and ranking | `DictionaryRepository.swift:187` (`prefixSearch`) | `search_key >= key AND < key+char(65535)`, exact → frequency → length |
| Stem hints | `Core/Text/WordStemmer.swift:34` (`candidateStems`) | Tajik prefixes/suffixes + Russian suffixes; edit distance at `:94` |
| Fuzzy/typo search | `DictionaryRepository.swift:223` | bounded edit distance, phonetic-friendly |
| Word-by-word phrase fallback | `DictionaryRepository.swift:124` | keeps query order, `matchType == .words` |
| Query language detection | `Core/Text/LanguageDetector.swift:9` | Latin→en, `ғ ӣ қ ӯ ҳ ҷ`→tg, `ц щ ы ь`→ru, other Cyrillic→tg+ru |
| Keyboard folding / normalization | `Core/Text/TextNormalizer.swift:18` and `:56` | shared contract with the CSV builder and Android |
| Transliteration (display helper) | `Core/Text/TajikTransliterator.swift:9` | `toLatin` |
| Search screen, mode switcher, letter bar | `Features/Search/SearchView.swift:4`, `:26`, `:64` | `ModeSwitcher` at `Components/SharedComponents.swift:117`, `TajikLettersBar` at `:169` |
| Debounce (150 ms) and search task cancellation | `Features/Search/SearchViewModel.swift:57`, `SearchView.swift:357-370` | `Task.sleep(for: .milliseconds(150))` |
| Cross-mode "switch mode?" hint | `Features/Search/SearchView.swift:123-132` | uses `SearchOutcome.suggestedMode` |
| Home content: Word of the Day, topics, recent | `SearchView.swift:194`, `:198`, `:232` | Word-of-the-Day card at `:277` |
| Word of the Day (deterministic) | `DictionaryRepository.swift:458` | `frequency >= 50`, `daysSinceEpoch % count`, same word as Android |
| Topics list / topic screen | `DictionaryRepository.swift:278`, `Features/Search/TopicEntriesView.swift:3` | practice button at `:56` |
| Entry detail (all sections) | `Features/Detail/EntryDetailView.swift:4`, `:80` | loads via `DictionaryRepository.detail(id:mode:)` `:328` |
| Tappable translations / examples / related chips | `EntryDetailView.swift:270`, `:441`, `:461` | translation rows push another `Int64` destination |
| Copy / Share / favourite / history / mark known | `EntryDetailView.swift:148`, `:163`, `:493`, `:507`, `:577` | share text built at `:530` |
| Offline TTS (RU/EN) + speech speed | `Components/SharedComponents.swift:273` (`SpeechSpeaker`), `:276`, `:285`; `SettingsStore.swift:219` | `Language.speechLocaleIdentifier` (`Domain/Language.swift:25`); Tajik has no locale |
| Font size setting | `SettingsStore.swift:161`, applied at `EntryDetailView.swift:119` | Small/Medium/Large multipliers |
| SM-2 scheduler | `Domain/FlashcardScheduler.swift:16`, `:19` | `again=1`, `good=4`, `easy=5`; first intervals 1/6 days, then `interval × EF` |
| Classic flashcard quiz screen | `Features/Study/StudyView.swift:12`, grade at `:298` | reachable from Settings → Flashcards |
| Game round orchestration | `Features/Study/WordGameView.swift:22`, `:614` (`startNewRound`), `:803` (`completeAnswer`) | totals & persistence at `:478`, `:961` |
| Round queue / challenge / cloze / tiles | `Domain/WordGameEngine.swift:254`, `:363`, `:410`, `:488`, `:502`, `:547`, `:619`, `:639`, `:656` | pure logic, unit-tested |
| Round summary, streak, XP, share | `WordGameView.swift:478-560`, `WordGameEngine.swift:922` (`computeSummary`) | "Round complete, <name>!" at `:502` |
| Learn tab (goal, streak, family card, start round) | `Features/Study/LearnView.swift:4`, `:49`, `:81`, `:195` | placement entry at `:113`, progress link at `:251` |
| Progress screen, analytics, vocabulary list | `Features/Study/LearnProgressView.swift:5`, `Features/Study/VocabularyListView.swift:24` | vocabulary opens a round at `:140` |
| Placement test | `Features/Study/PlacementTestView.swift:4`, `Domain/WordGameEngine.swift:823`, `:860` | result view at `:131`, saved via `SettingsStore.applyPlacement` `:308` |
| Profiles: registry, add/switch/delete | `Data/SettingsStore.swift:94-128`, `:318`, `:371`, `:383` | types in `Domain/Models.swift:105-199`, `MAX_PROFILES = 3` |
| Profile UI (chip, family board, sheets) | `Features/Study/ProfileSwitcherViews.swift:26`, `:45`, `:95`, `:297`, `:451` | editor has the Adult/Kid picker at `:530` |
| "Who's learning?" picker | `Features/Study/LearnView.swift:93-103`, `SettingsStore.swift:122-128` | 10-minute cooldown `Models.swift:184`; toggle in Settings `SettingsView.swift:74` |
| Kid mode behaviour | `Domain/Models.swift:105-123`, `WordGameView.swift:720`, `:395`, `:568`, `Core/Ads/StickyBannerAd.swift:24` | 6-word rounds, goal 5, no skip-as-known, banners off |
| Per-profile SwiftData containers | `Data/SettingsStore.swift:499-545` | default store vs `learning_<id>.store` |
| Export / import / iCloud snapshot | `SettingsStore.swift:549`, `:611`, `:767`; `Data/User/FavoritesBackup.swift:7` | UI at `SettingsView.swift:106-208` (`fileExporter` `:176`, `fileImporter` `:189`) |
| Onboarding flow (4 steps) | `Features/Onboarding/OnboardingView.swift:5` | finish callback driven from `TajikDictionaryApp.swift:95` |
| Grammar / alphabet reference | `Features/Settings/GrammarGuideView.swift:3` | opened from Settings `:99` |
| Share cards (render + share sheet) | `Features/Share/ShareCard.swift:7` (`AppLinks`), `:105`, `:106`, `:229`, `:249`, `:274` | 360×450 pt rendered at ×3 = 1080×1350 |
| Ads config, waterfall, consent, pacing | `Core/Ads/AdConfig.swift:13`, `AdsManager.swift:62`, `:136`, `:143`, `ConsentManager.swift`, `BannerWaterfall.swift`, `InterstitialPacing.swift` | banner modifier `StickyBannerAd.swift` (gate at `:24`) |
| Word-of-the-Day widget | `TajikDictionaryWidget/WordOfTheDayWidget.swift:14`, `:94`, `:162`, `:157` | reads its own bundled sqlite; families at `:172` |
| Dark/light palette and badges | `Components/SharedComponents.swift:4` (`AppTheme`), `Domain/Language.swift:34` | colours documented in `docs/FEATURES_AND_UI.md` |

**Common tasks**

- **Add a screen** → create `Features/<Area>/<Name>View.swift` under `TajikDictionary/` (the synchronized group picks it up; no `project.pbxproj` edit). Reach it from a tab in `TajikDictionaryApp.swift:37`, or add a `.navigationDestination(for:)` in `SearchView.swift:82`. Add user-facing strings to `Resources/Localizable.xcstrings` for `en`/`ru`/`tg` (source language `en`); UI literals use `String(localized:)`.
- **Add or change a dictionary query** → add a method to the `DictionaryRepository` actor (bind text/int only — `SQLiteValue` supports two cases), expose value types from `Domain/Models.swift`, call it from a view model or a `.task` in the view. Keep the SQL semantics documented in `docs/DATA_AND_SEARCH.md`.
- **Change search ranking or fallback order** → `DictionaryRepository.search` (`:35`) plus the helpers at `:153/:187/:223`; mirror the change in the Android repo and update `docs/DATA_AND_SEARCH.md` (shared file).
- **Add a word / fix a translation** → edit `data/source/dictionary.csv`, run the three `tools/build_dictionary.py` commands, commit the regenerated `.sqlite`. Append new rows only — ids are assigned in reading order and stored in favourites/history/flashcards. `data/source/dictionary_supplement.csv` is the append-only place for additions.
- **Add a per-profile setting** → add a key to `SettingsStore.Keys` with a `for profileId` variant (`:84-89`), load it in `reloadActiveProfileSettings` (`:273`), add it to `ProfileSettingsBackup` (`FavoritesBackup.swift:68`) so export/import keeps it, and cover it in `DictionaryTests.testMultiLearnerProfilesLimitAndSettingsIsolation` (`:410`).
- **Change ad placements or IDs** → `Core/Ads/AdConfig.swift` (slots + `roundsBetweenInterstitials`/`minSecondsBetweenInterstitials`), placement call sites `WordGameView.swift:568` and the `.stickyBannerAd()` modifier; keep `Config/TajikDictionary-Info.plist` `GADApplicationIdentifier` in sync.
- **Add a widget family or a second widget** → `TajikDictionaryWidget/WordOfTheDayWidget.swift`, then add the file manually to the widget target (classic group, `project.pbxproj:107`).

## 8. Conventions & gotchas

- **Swift 6 strict concurrency everywhere** (`SWIFT_STRICT_CONCURRENCY = complete`, `SWIFT_VERSION = 6.0` in all targets). Cross-actor work must be `Sendable`; the repository is an `actor`, so all dictionary reads are `await`.
- **State is `@Observable`**, not `ObservableObject`/`@Published`. Inject with `.environment(settings)` and read with `@Environment(SettingsStore.self)`; mutating settings from a view needs `@Bindable`.
- **Two storage systems, never mixed:** dictionary data is read-only SQLite; all user data is SwiftData. Do not add user tables to `dictionary.sqlite` and do not copy dictionary rows into SwiftData beyond id/lang/headword/preview snapshots.
- **`dictionary.sqlite` is generated** — never hand-edit it. Ids are positional, so reordering or deleting CSV rows silently corrupts favourites; the `data_version` re-link pass (`TajikDictionaryApp.swift:142`) is the safety net, not a licence to reorder.
- **The `.sqlite` ships twice** (app + widget appex) because the widget opens its own bundle copy (`WordOfTheDayWidget.swift:23`). Expect ~23 MB of bundled lexicons; changing this means sharing a container/app group (no entitlements file exists today).
- **File-system synchronized groups**: files under `TajikDictionary/` and `TajikDictionaryTests/` are picked up automatically; files under `TajikDictionaryWidget/` are not.
- **`try!` on startup**: `DictionaryRepository()` is force-tried in an `EnvironmentKey` default and in `@main` (`TajikDictionaryApp.swift:5-9`, `:259`), and the default `ModelContainer` is force-tried (`SettingsStore.swift:515`). A missing/corrupt bundle resource crashes the app at launch rather than degrading.
- **`docs/` is shared with Android** — `docs/DATA_AND_SEARCH.md`, `docs/FEATURES_AND_UI.md`, `docs/ROADMAP.md`, `docs/FAMILY_PROFILES_ROADMAP.md` state they must stay identical in both repos; edit both or none.
- **Recorded-vs-actual drift**: `docs/FAMILY_PROFILES_ROADMAP.md:42` describes per-profile settings via `UserDefaults(suiteName: "profile.<id>")`, but the code uses key suffixes in standard defaults (`SettingsStore.swift:84-89`). Follow the code.
- **Debug vs Release ads**: Debug always uses demo/test units and `AdConfig.isEnabled == true`; Release computes `isEnabled` from all production slots being non-empty (`AdConfig.swift:31-47`), so empty IDs silently disable ads.
- **Windows workstation**: editing, grepping and the Python pipeline work here, but `xcodebuild`, the simulator and XCTest do not; verify compiler/SwiftUI changes on a Mac. On this machine `python3` is not on `PATH` (use `py`), while macOS uses `python3`.
- **Localization is a String Catalog** (`Resources/Localizable.xcstrings`, 335 keys, `sourceLanguage: en`), not `.strings`/`.stringsdict` files. `LOCALIZATION_PREFERS_STRING_CATALOGS = YES` at project level.
- Tests are host-app tests and hit the real bundled database, so a broken `dictionary.sqlite` fails tests, not just the app.

## 9. Known issues / TODO / roadmap

- **Stale counts in `docs/ROADMAP.md:18`** ("currently 8,041 Tajik / 29,893 total entries"). The shipped DB actually has 18,447 Tajik / 63,650 total — the CSV grew without the doc being updated.
- **Only 120 of 18,447 Tajik entries have examples** (verified in both the CSV and the DB; `FAMILY_PROFILES_ROADMAP.md:168-171` calls this the biggest content gap). Cloze exercises and the Examples section inherit that sparseness.
- **No Tajik TTS**: `Language.speechLocaleIdentifier` returns `nil` for Tajik (`Domain/Language.swift:25`) and `SpeechSpeaker.canSpeak` requires a `tg-TJ` voice (`SharedComponents.swift:276`), so Tajik entries are silent today. Roadmap item in `docs/ROADMAP.md:24`.
- **No app icon artwork**: `Resources/Assets.xcassets/AppIcon.appiconset/Contents.json` declares a single 1024×1024 slot with no image file. Store submission needs one.
- **iCloud backup is best-effort**: no `.entitlements` file exists, so `url(forUbiquityContainerIdentifier: nil)` (`SettingsStore.swift:775`) normally returns `nil`; only `Application Support/TajikDictionary/Backups/tajik-dictionary-profiles.json` is written. No CloudKit, no app group.
- **No CI**: `docs/FAMILY_PROFILES_ROADMAP.md:179` and `docs/ROADMAP.md:37` list GitHub Actions as still missing; nothing builds or tests on push.
- **No `Package.resolved`**: the three ad SDKs resolve to whatever satisfies `8.7.0`/`13.13.0`/`3.1.0` minimums, so a fresh checkout can pull newer SDKs than the last tested build.
- **Release blockers**: production ad slots empty (`AdConfig.swift:19-23`), AdMob app id still the Google sample (`Config/TajikDictionary-Info.plist:19-20`), no privacy policy/landing page, unverified store metadata (`docs/ROADMAP.md:44`, `docs/FAMILY_PROFILES_ROADMAP.md:176-179`).
- **Roadmap items marked `[ ]`** in `docs/FAMILY_PROFILES_ROADMAP.md`: parent PIN (`:82`), per-child daily reminder/time limit (`:83`), picture topics (`:84`), parent overview (`:88`), family streak (`:89`), daily reminder on iOS (`:182`).
- **Not implemented** from `docs/ROADMAP.md`: OTA dictionary delta updates (`:48`), community word submissions (`:49`), camera OCR (`:30`).
- **`data/source/dictionary_supplement.csv` is header-only** (62 bytes) — the append-only supplement mechanism exists but carries no rows.
- The working tree was clean at `90fbfe1` before this document was added, and history is only two commits, so `git blame` gives little context.

## 10. Related projects

- `D:\My Projects\dictionaryandroid` — the Android twin (`tajikdictionaryandroid`). It shares `data/source/dictionary.csv`, `data/source/dictionary_supplement.csv`, `tools/build_dictionary.py` and all four files in `docs/`; both apps must behave identically. **Evidence they really are one product:** `D:\My Projects\dictionaryandroid\app\src\main\assets\dictionary.sqlite` and this repo's `TajikDictionary/Resources/dictionary.sqlite` are byte-identical (SHA-256 `e51ac834…a99ccf`, both 11,444,224 bytes), and `tools/build_dictionary.py:64-75` deliberately copies one built database into every sibling checkout it finds. Backup and profile formats (`ProfileBackup v1`) and the share-card spec are also shared.
- `D:\My Projects\books` — PDF source dictionaries (`novyj-russko-tadzhikskij-slovar.pdf`, two English–Russian dictionaries) that feed the CSV content; the repo counterpart is `tajik-dictionary-books`.
- `D:\My Projects\.doc-template.md` — the documentation standard this file follows.
