# ZABONOMUZ — iOS (Tajik / Uzbek / Russian / English)

**Repo:** `shohrukh-akhmatov/tajikdictionaryios` · **Local folder:** `dictionaryios` · **Primary language:** Swift · **Status:** active

> Offline-first Tajik/Uzbek/Russian/English dictionary and FSRS trainer for iPhone and iPad, built with Swift 6,
> SwiftUI, SwiftData and SQLite3. It ships the same read-only lexicon bytes as Android from the shared
> `tajikdictionary-data` submodule, keeps learner state in per-profile SwiftData stores, and adds an interactive
> WidgetKit card, CoreSpotlight indexing, App Intents, StoreKit 2, ads, and the zero-PII Supabase layer.
> 58 commits; the data submodule is pinned to `8885e41`; see `git log` for the current HEAD.

## At a glance

| | |
|---|---|
| Type | iOS/iPadOS app + WidgetKit extension + XCTest target |
| Stack | Swift 6.0, SwiftUI, SwiftData, SQLite3 (C API), StoreKit 2, WidgetKit, AppIntents, CoreSpotlight, AVSpeechSynthesizer, SFSpeechRecognizer, MediaPlayer |
| Min platform | iOS 17.0 (built with the iOS 26 SDK) |
| Bundle ids | `tj.tajikdictionary` (app), `tj.tajikdictionary.widget`, `tj.tajikdictionary.tests` |
| Version | `MARKETING_VERSION 1.0`, `CURRENT_PROJECT_VERSION 1`; display name **ЗАБОНОМУЗ** |
| Build system | `TajikDictionary.xcodeproj` + Swift Package Manager (no CocoaPods), scheme `TajikDictionary` |
| Entry point | `TajikDictionary/App/TajikDictionaryApp.swift:380` (`@main`) → `RootView` (`:26`) |
| Tests | `TajikDictionaryTests/` — 5 XCTest classes, including shared-vector/DB parity tests |
| CI | none — no `.github/`, no Fastlane |
| Docs here | `README.md`, `docs/` (12 files incl. audit reports + `spec/WEEKLY_CHALLENGES.md`) |
| Size | 71 Swift files / ~23,524 LOC; 376 WebP word illustrations; DB 20.4 MB (`8885e41`) |

## 1. What it does

**Dictionary and search**
- Five modes over four languages: `TJ ⇄ RU`, `TJ ⇄ EN`, `UZ ⇄ RU`, `UZ ⇄ EN`, `RU ⇄ EN`
  (`Domain/Language.swift:51`). `TJ ⇄ UZ` is intentionally omitted.
- Offline exact/prefix search with 150 ms debounce, Tajik keyboard folding (`хурдан → хӯрдан`), an on-screen
  `ғ ӣ қ ӯ ҳ ҷ` bar, topics, recent history, and a deterministic illustrated Word of the Day.
- Fallback chain: all-token phrase match (`phrase_tokens`) → stem hints → bounded edit distance → Latin-to-Cyrillic
  Tajik transliteration / Cyrillic-to-Latin Uzbek → word-by-word phrase lookup.
- Entry detail: translations by language with notes, quadrilingual examples, homographs, synonyms, related words,
  containing phrases, IPA, Russian stress, CEFR, exam badge, copy/share/favorite, queue-for-practice,
  mark-as-known, AVSpeech TTS, pronunciation practice, and curated illustration for 376 everyday words.
- **Picture Cards** deck: illustrated words ordered by curriculum rank (`Features/Study/StudyView.swift:23`,`:324`).
- Voice search via `SFSpeechRecognizer` (`Core/Speech/VoiceRecognizer.swift:11`).

**Trainer (FSRS v4.5)**
- Today tab: streak, weekly goal/streak with automatic rest weeks, comeback plan after 3+ idle days, milestones,
  Listen/Reader shortcuts and illustrated Word of the Day.
- Learn tab: Smart Mix / Due / Weak / Saved / Topic / Exam Packs (IELTS, TOEFL, TORFL-Work), optional exam
  “Sprinter” deadline plan, 12-question placement test, CEFR, seven-day chart, badges and XP levels.
- Recognition first, typing/cloze later; two correct answers to graduate a missed card; three free hints,
  offline mistake explanations, session summary and share card.
- FSRS scheduler (`Domain/FsrsScheduler.swift`) matches `shared/spec/fsrs_vectors.json`; skill-separated counters
  (recognition / production / context / listening) gate `KNOWN`.

**Learner state**
- Up to 3 local profiles, each with its own SwiftData store, goal, study language, placement level, streak and XP;
  child profiles get 6-card rounds, multiple choice only, goal 5 and no ads.
- My Words filters Saved / Learning / Known / Looked up with CSV/Anki export.
- Reader: paste or choose a passage, see known-word coverage, tap words to look up/save, TTS.
- Listening: hands-free TTS deck with lock-screen/Control Center now-playing info and remote commands.
- Ambient 3-second notification micro-lessons aligned to a routine anchor, with quiet hours and lock-screen privacy.
- Family board / profile switcher / editor, parent gate, per-profile stats.

**Accounts, sync, monetization**
- Accountless: random `install_id`, no login. Optional 12-character sync code uploads/downloads a full
  `ProfileBackup v1` JSON snapshot to Supabase; local file export/import and automatic local/iCloud snapshot exist.
- Free learners can check three English sentences and translate 20 words in the reader each day.
  Counts reset at local midnight and are shared across profiles on this installation. A rejected batch,
  missing word or failed tutor response uses no allowance. Ordinary dictionary searches remain free.
- Plus includes unlimited local checks and reader taps, Writing Studio, free writing, written role-play,
  dictation, exam packs and grammar unit/level tests. Basic lessons, vocabulary and topic tests stay free.
- Pro adds five successful English tutor answers daily on supported iOS 26+ devices. The tutor uses the
  on-device Foundation Models framework. No remote model key is required. Child profiles cannot ask it.
- StoreKit 2 reconciles verified current entitlements at launch, on foreground, on updates and on restore.
  The existing family product grants Plus. Remove Ads alone grants no paid study access.
- Ads: Google UMP consent, then a Yandex → Google waterfall for banner / entry banner / interstitial, with an
  availability circuit breaker and pacing; suppressed for child profiles and Plus/Pro/Remove Ads.
- 1-on-1 study buddies through Supabase RPCs; anonymous funnel telemetry opt-in (off by default).

**OS integration**
- WidgetKit: illustrated Word of the Day + interactive flip/next card, weekly progress in the widget.
- CoreSpotlight indexing of top entries; App Intents / Siri shortcuts (“Search a word”, “Start 1-minute practice”).
- Deep links `tajikdictionary://` and `zabonomuz://` for lookup/search, practice, entry, referral and challenge codes.
- Quick Lookup sheet from shared links; share cards (image + QR + challenge code); background audio for listening.

## 2. Repository layout

```
.
├── TajikDictionary/
│   ├── App/TajikDictionaryApp.swift          @main, RootView, TabView, deep links, re-link, backups trigger
│   ├── Components/SharedComponents.swift     AppTheme, cards, LanguageTag, PosBadge, ModeSwitcher
│   ├── Components/WordIllustrationView.swift illustrated word card
│   ├── Core/
│   │   ├── Ads/                              AdConfig, AdsManager, UMP consent, waterfall, pacing, sticky banner
│   │   ├── Ambient/                          notification micro-lessons
│   │   ├── Billing/                          StoreKit 2 manager + Plus and Pro catalog
│   │   ├── Cloud/                            zero-PII Supabase HTTP actor
│   │   ├── Database/                         SQLite3 C-API wrapper
│   │   ├── Shortcuts/                        App Intents / AppShortcutsProvider
│   │   ├── Speech/                           voice recognition
│   │   ├── Text/                             normalization, language detection, stemming, transliteration
│   │   ├── BrandConfig.swift                 Zabonomuz name + deep-link schemes
│   │   └── SupportDiagnostics.swift          support email + feedback sheet
│   ├── Data/
│   │   ├── DictionaryRepository.swift        actor over bundled SQLite (search, detail, curriculum, cards)
│   │   ├── SettingsStore.swift               @Observable settings + profile registry + per-profile containers
│   │   ├── SpotlightIndexer.swift            CoreSpotlight index
│   │   ├── WordImageCatalog.swift            bundled illustration manifest + image cache
│   │   └── User/                             SwiftData @Models, backups, weekly challenge store
│   ├── Domain/                               models, FSRS, SM-2 legacy, game/weekly/zero-willpower engines
│   ├── Features/                             Today, Search, Detail, Study, MyWords, You, Reader, Listening,
│   │                                         Wallet, AI, Onboarding, QuickLookup, Share, Settings, Favorites, History
│   ├── Resources/                            Localizable.xcstrings (521 keys × 4 locales), InfoPlist.xcstrings,
│   │                                         Assets.xcassets, word_images/ (376 WebP + JSON manifest)
│   └── Config/TajikDictionary-Info.plist     URL schemes, mic/speech strings, background audio, AdMob app id
├── TajikDictionaryWidget/                    WidgetKit extension (Word of the Day + interactive card)
├── TajikDictionaryTests/                     5 XCTest classes (DB, FSRS, weekly, parity, ads)
├── TajikDictionary.xcodeproj/                project + shared scheme
├── shared/                                   git submodule → tajikdictionary-data (pinned 8885e41)
│   ├── dist/dictionary.sqlite                the shipped lexicon (referenced by the Xcode project)
│   └── spec/*.json, learn_order_*.txt        shared contracts used by tests
├── docs/                                     design/audit docs + weekly-challenge spec + landing page
├── tools/bump_data.sh                        submodule bump helper
├── README.md
└── build/, DerivedData/                      GENERATED, ignore
```

**What lives where.** `Data/DictionaryRepository` owns every SQL read; `SettingsStore` owns all persisted user
settings and the per-profile SwiftData containers; `Domain` is UI-free and unit-tested; `Core` contains the
network/ad/billing/OS services; `Features` contains one folder per screen area.

## 3. Architecture

**App shell.** `@main TajikDictionaryApp` creates one `SettingsStore` (`@State`) and one `DictionaryRepository`
(`try!`), injects them through `.environment(...)` / a custom `EnvironmentKey`, and attaches
`.modelContainer(settings.activeModelContainer)`. `RootView` is a `TabView` with five tabs
(`Today`, `Dictionary`, `Learn`, `My Words`, `You`); child profiles hide Today and You. There is no global
`NavigationStack` coordinator: tabs own their `NavigationLink`s, and cross-cutting screens are sheets/full-screen
covers (onboarding, placement, quick practice, listening, reader, quick lookup, referral).

**State.** `SettingsStore` is `@MainActor @Observable`, backed by `UserDefaults` for scalar settings and JSON blobs
for the profile registry/stats, plus a cache of `ModelContainer`s keyed by profile id. Views use `@Environment`,
`@Query` for SwiftData rows, and small `@State` view models. `SearchViewModel` is the only `@MainActor @Observable`
view model; most screens query repositories directly in `.task`/`Task`.

**Concurrency.** Swift 6 strict concurrency. UI/settings are `@MainActor`; `DictionaryRepository`, `SupabaseSyncClient`
and the SQLite wrapper are actors/`@unchecked Sendable`; domain structs are `Sendable`. Long SQL runs off the main
actor via the repository actor; SwiftData writes happen on the main context.

**Persistence stack.**
- **Read-only lexicon:** `shared/dist/dictionary.sqlite`, opened with the SQLite3 C API (`Core/Database/SQLiteDatabase.swift`).
  The Xcode project references the file directly at `shared/dist/dictionary.sqlite`.
- **User data:** SwiftData. The default profile uses the default app container; named profiles use
  `Application Support/TajikDictionary/learning/learning_<id>.store` (`-wal`/`-shm` deleted on profile delete).
  Eight `@Model` types: favorites, history, flashcards, daily logs, weekly challenges, leaderboard peers, coin
  transactions, weekly habit.
- **Settings:** `UserDefaults` keys in `SettingsStore.Keys`.
- **Backups:** `ProfileBackup v1` JSON, written to `Application Support/TajikDictionary/Backups/` and, when an
  iCloud ubiquity container is available, to its `Documents/` folder.

**Search pipeline** (`DictionaryRepository.search`:57): normalize → detect candidates → intersect with mode →
prefix/exact (`prefixSearch`:342 / `exactMatches`:308) → all-token phrase (`:184`) → stems → fuzzy (`:378`) →
word-by-word (`:279`); Tajik Latin input is transliterated, Uzbek Cyrillic input is romanized. The same
`SearchMatchType` contract as Android drives hint chips.

**Trainer pipeline.** `WordGameView.startNewRound` (`:946`) loads candidates, calls
`WordGameEngine.buildRoundQueue/buildDueRoundQueue/buildWeakRoundQueue`, then `makeRoundItems` to build
multiple-choice/typing/cloze items. Answers go through `checkTypedAnswer` → `persistEvaluation` (`:1379`) →
`WordGameEngine.evaluateAnswer` + `FsrsScheduler.review` → SwiftData flashcard + daily log. Round completion records XP and the daily round count.

**External services.** Ads (Yandex, Google), StoreKit 2, and Supabase (`https://ieefeasxkdnvbjdhqbzz.supabase.co`,
public anon key hard-coded in `Core/Cloud/SupabaseSyncClient.swift:45-50`). No Firebase, analytics SDK, auth, or
third-party networking library. All remote failures degrade offline.

## 4. Dependencies

### Swift Package Manager (pinned in `Package.resolved`)

| Package | Version | Purpose | Notes |
|---|---|---|---|
| `swift-package-manager-google-mobile-ads` | 13.13.0 | AdMob banner/interstitial | UMP + ads SDK |
| `swift-package-manager-google-user-messaging-platform` | 3.1.0 | GDPR/TCF consent | |
| `yandex-ads-sdk-ios` | 8.7.1 | waterfall leg 1 | pulls AppMetrica |
| `appmetrica-sdk-ios` (transitive) | 7.0.0 | Yandex analytics dependency | not called directly |
| `KSCrash` (transitive) | 2.5.1 | Yandex crash dependency | not configured directly |
| `swift-protobuf` (transitive) | 1.41.0 | Yandex dependency | |

### System frameworks / SDK

| Framework | Purpose |
|---|---|
| SwiftUI, Foundation | UI and app lifecycle |
| SwiftData | per-profile user stores |
| SQLite3 | read-only lexicon |
| WidgetKit + AppIntents | Word of the Day / interactive card widget + Siri shortcuts |
| StoreKit 2 | Plus, Pro and Remove Ads |
| CoreSpotlight | index top dictionary entries |
| AVFoundation / MediaPlayer | TTS, listening session, now-playing/lock screen |
| Speech | voice search |
| CoreImage | QR generation on share cards |
| UserNotifications | ambient micro-lessons |

No CocoaPods, Carthage, Supabase SDK, Alamofire, or analytics SDK. `Package.resolved` is committed.

## 5. Data model and storage

### 5.1 Bundled dictionary — schema v4 (read-only)

Same artifact as Android: `metadata`, `entries`, `translations`, `examples`, `phrase_tokens`, `cloze_cards`.

| Table | Key columns | Notes |
|---|---|---|
| `metadata` | `key`, `value` | schema 4, data version, build time, stats JSON |
| `entries` | `id`, `lang` (`tg/ru/en/uz`), `headword`, `search_key`, `pos`, `frequency`, `topic`, `rank`, `word_count`, `learn_rank_en/ru/uz`, `stressed_headword`, `cefr_level`, `ipa`, `exam_tag` | `rank` EN/RU only |
| `translations` | `from_id`, `to_id`, `position`, `note` | both directions, position 0 = primary |
| `examples` | `entry_id`, `tg`, `ru`, `en`, `uz` | quadrilingual |
| `phrase_tokens` | `entry_id`, `token` | multi-word search |
| `cloze_cards` | `entry_id`, `en_cloze`, `ru_cloze`, `tg_sentence`, `hint_*`, `accepted_*`, `difficulty`, `uz_cloze`, … | 445 cards at the pinned commit |

Pinned-commit DB (`8885e41`): 72,159 entries (18,649 tg / 24,229 ru / 21,290 en / 7,991 uz), 281,606 links,
2,322 examples, 34,496 phrase tokens, 445 cloze cards, 21,588 ranked words; `data_version sha256:839c1902b79c8f59`.
The app reads whatever `shared/dist/dictionary.sqlite` contains at build time.

### 5.2 SwiftData models (per profile)

All in `Data/User/UserModels.swift`:

| Model | Unique key | Fields |
|---|---|---|
| `FavoriteItem` | `entryId` | `lang`, `headword`, `preview`, `addedAt` |
| `HistoryItem` | `entryId` | `lang`, `headword`, `preview`, `viewedAt`, `lookupCount`; capped at 200 |
| `FlashcardProgress` | `entryId` | SM-2 legacy fields + `masteryStage`, `stabilityDays`, `lapses`, `lastReviewedAt`, `isKnownSkipped`, `difficulty`, `vocabState`, `recognitionReps`, `productionReps`, `contextReps`, `listeningReps`, `isSuspended` |
| `DailyStudyLog` | `dateKey` | `wordsReviewed`, `wordsLearned`, `xpEarned`, `roundsCompleted`, `studySeconds`, `correctReviews` |
| `WeeklyChallengeRecord` | `weekKey` | best score/accuracy/streak/XP, attempts, four claim flags |
| `LeaderboardPeerEntry` | `senderTag` | name, avatar, week, score, accuracy, platform; never exported |
| `CoinTransactionRecord` | `id` | `amount`, `kind`, `reason`, `status`, `createdAt`, `synced` |
| `WeeklyHabitRecord` | `weekKey` | `goalDays`, `completedDays`, `pausedRestUsed` |

Default profile → default SwiftData container; other profiles → `learning_<id>.store` under Application Support.
There is **no** explicit `VersionedSchema`/migration plan; SwiftData lightweight migration is relied on, and a failed
named-store open falls back to the default container (`SettingsStore:1084-1085`).

### 5.3 Settings keys (`SettingsStore.Keys`)

`dictionary_mode`, `study_mode`, `app_language`, `appearance_theme`, `speech_rate`, `font_scale`, `daily_goal`,
placement keys (device + per profile + per profile+mode), `has_completed_placement`, `has_completed_onboarding`,
`profiles_json_v1`, `active_profile_id`, `profile_stats_json_v1`, `ask_who_is_learning`,
`last_profile_switch_epoch`, plus ZABONOMUZ v2 keys: `install_id_v2`, `install_timestamp_epoch_v2`,
`weekly_goal_days_v2`, `routine_anchor_v2`, notification keys, `lock_screen_private_v2`,
`auto_learn_all_lookups_v2`, `ai_memory_enabled_v2`, `learner_goal_tag_v2`, `study_daily_usage_v1`,
`ad_free_until_epoch_v2`, referral keys, `sync_code_v2`, sprinter keys, `analytics_opt_in_v2`,
`trial_start_epoch_v2`, `if_then_plan_v2`, `recurring_mistakes_v2`, per-profile `deleted_fav_ids_<id>`,
`sender_tag_<id>`, `show_name_on_share_cards_<id>`, `streak_shields_available_<id>`.
See `Data/SettingsStore.swift:61-125`.

### 5.4 Backup and sync

- `ProfileBackup v1` multi-profile JSON produced by `SettingsStore.exportAllProfilesData` (`:1114`), parsed by
  `importProfilesBackup` (`:1201`); legacy single-profile v1/v2 still imports. Excludes leaderboard peers (other
  people's data) but includes weekly challenge state and deletion tombstones.
- Local snapshot path: `Application Support/TajikDictionary/Backups/tajik-dictionary-profiles.json`; optional iCloud
  Documents copy when `url(forUbiquityContainerIdentifier:)` is available.
- Sync code: 12-character user-held code; `SupabaseSyncClient.push/pullSyncSnapshot` stores/pulls the JSON keyed by
  SHA-256 of the code. Anyone with the code can read that snapshot.

### 5.5 Supabase contract

Same project/tables/RPCs as Android: `remote_config`, `coin_accounts`, `coin_transactions`, `referral_codes`,
`referral_events`, `referral_attributions`, `content_feedback`, `sync_snapshots`, `study_buddy_profiles`,
`study_buddy_links`, `anonymous_funnel_events`, `economy_rules`, plus `ai-assistant`.
Methods: `fetchRemoteConfig`, `getOrCreateReferralCode`, `trackReferralEvent`, `activateQualifiedReferral`,
`recordCoinTransaction(Detailed)`, `submitContentFeedback`, `push/pullSyncSnapshot`, `askAiAssistant`,
`upsertStudyBuddyProfile`, `linkStudyBuddy`, `sendBuddyNudge`, `logAnonymousFunnelEvent`; offline grounded fallback
when the Edge Function is unreachable.

## 6. Build, run, test

Prerequisites: macOS with Xcode 26 (project generates against the iOS 26 SDK; deployment target 17.0), an Apple
developer team, and the `shared/` submodule present.

```bash
# 0. Clone with the data submodule
git clone --recurse-submodules https://github.com/shohrukh-akhmatov/tajikdictionaryios.git
git submodule update --init --recursive

# 1. Open, select your team (Signing & Capabilities), run the TajikDictionary scheme
open TajikDictionary.xcodeproj

# 2. Command-line build/test
xcodebuild -project TajikDictionary.xcodeproj -scheme TajikDictionary \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro' build
xcodebuild -project TajikDictionary.xcodeproj -scheme TajikDictionary \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro' test

# 3. Update the lexicon after tajikdictionary-data changes
bash tools/bump_data.sh
# or: git -C shared pull --ff-only && git add shared

# 4. Data rebuild (from the shared repo, not here)
python3 shared/tools/build_dictionary.py --self-test
python3 shared/tools/build_dictionary.py --check
python3 shared/tools/build_dictionary.py
```

`Package.resolved` pins ad SDKs; Xcode resolves them on first open. There is no CocoaPods step, no `.storekit`
configuration file, and no CI. StoreKit products (`zabonomuz_plus_monthly`, `_yearly`, `_family`,
`jahon_pro_monthly`, `jahon_pro_yearly`, `zabonomuz_remove_ads`) and the AdMob app id must exist/be replaced in App Store Connect and
`Config/TajikDictionary-Info.plist` before release. Configure Plus and Pro in one subscription group with Pro ranked above Plus.

## 7. Function dependency map — “which function depends where”

### 7.1 Launch and navigation

```
TajikDictionaryApp @main :380
├─ SettingsStore() (settings) + DictionaryRepository() (repository)
├─ WindowGroup → RootView :26
│   ├─ TabView :46 → TodayView | SearchView | LearnView | MyWordsView | YouView
│   ├─ .task(id: activeProfileId) :106
│   │   ├─ AmbientNotificationManager.registerCategoryAndDelegate
│   │   ├─ StoreKitManager.startTransactionUpdatesListener :49
│   │   ├─ AdsManager isChild/isSuppressed/installTimestamp
│   │   ├─ relinkUserDataIfNeeded :266 → repository.info + resolveEntryId → SwiftData
│   │   ├─ settings.refreshStats :1255
│   │   ├─ checkOnboarding :251
│   │   ├─ applyAdaptiveDefaultTab :233
│   │   ├─ SupabaseSyncClient.fetchRemoteConfig :60
│   │   └─ AdsManager.start :93
│   ├─ .onOpenURL / .onContinueUserActivity → handleIncomingURL :203
│   │   ├─ SpotlightIndexer.entryId → Dictionary tab + entry id
│   │   ├─ host "practice" → WordGameView
│   │   ├─ host "c/<code>" → referral tracking + ReferralSheetView
│   │   └─ host "lookup?q=" → QuickLookupSheetView
│   └─ covers: OnboardingView, PlacementTestView, WordGameView, ListeningSessionView, ReaderView
└─ .modelContainer(settings.activeModelContainer) :391
```

| Type | Depends on | Why |
|---|---|---|
| `RootView` | `SettingsStore`, `DictionaryRepository`, `AdsManager`, `AmbientNotificationManager`, `StoreKitManager`, `SupabaseSyncClient` | shell, gating, sync, navigation |
| `SettingsStore` | UserDefaults, SwiftData `ModelContainer`, `FavoritesBackup` | settings + profile stores |
| `DictionaryRepository` | `SQLiteDatabase`, `TextNormalizer`, transliterators | all lexicon reads |
| `WordGameView` | repository, settings, modelContext, `WordGameEngine`, `FsrsScheduler`, `SupabaseSyncClient` | round lifecycle |
| `StoreKitManager` | StoreKit 2, `SettingsStore` | entitlements |
| `AdsManager` | `ConsentManager`, Yandex, Google, `AdsAvailability`, `InterstitialPacing` | ads |
| `SupabaseSyncClient` | `URLSession`, `CryptoKit` | all remote calls |

### 7.2 Search (query → SQL → UI)

```
SearchView :4
├─ VoiceRecognizer (mic) / Tajik letter bar
└─ SearchViewModel :6
   ├─ searchTask (150 ms debounce) :62-71
   └─ DictionaryRepository.search :57
      ├─ TextNormalizer.searchKey / LanguageDetector.candidates
      ├─ prefixSearch :342
      ├─ exactMatches :308
      ├─ allTokensPhraseSearch :184
      ├─ WordStemmer.candidateStems → exactMatches
      ├─ fuzzySearch :378
      └─ wordByWordSearch :279
   → SearchOutcome → result rows / suggestion chip / phrases
```

### 7.3 Entry detail

```
EntryDetailView :4
├─ .task :67 → repository.detail(id, mode) :488
│   └─ translations/examples/homographs/synonyms/related/phrases + illustration key
├─ toggleFavorite :659 → modelContext insert/delete FavoriteItem
├─ queueForPractice :725 → FlashcardProgress + preview
├─ mark known / pronunciation practice → FlashcardProgress + DailyStudyLog
└─ AiExplainSheet / ShareCardView
```

### 7.4 Trainer round (deck → FSRS → XP)

```
LearnView :4 / TodayView :4
└─ WordGameView :35
   ├─ startNewRound :946
   │   ├─ repository.learningCandidates :978/:1274 | examPackCandidates :1361 | illustratedCandidates :692
   │   ├─ WordGameEngine.buildRoundQueue :383 | buildDueRoundQueue :528 | buildWeakRoundQueue :575
   │   └─ makeRoundItems :822
   ├─ handleMultipleChoice :1108 / submitTextAnswer :1131 → checkTypedAnswer :1010
   ├─ persistEvaluation :1379
   │   ├─ evaluateAnswer :1117
   │   ├─ FsrsScheduler.ratingForGameOutcome :70
   │   ├─ FsrsScheduler.review :125
   │   ├─ modelContext.insert/update FlashcardProgress
   │   └─ insertDailyLog (DailyStudyLog)
   ├─ revealAnswer :1207 / completeAnswerImmediate :1276 / markAlreadyKnown :1330
   └─ markRoundCompleted :1488
       └─ settings.refreshStats :1255
```

### 7.5 Picture Cards / Word of the Day

```
TodayView :4
└─ .task :302 → repository.illustratedWordOfTheDay :654
   ├─ WordImageCatalog.shared.dailyPool (Resources/word_images/word_images.json)
   └─ SQL lookup by headword → TodayWordOfTheDay
      └─ WordIllustrationView :4 → WordImageCatalog.image(forKey:) → WebP

StudyView :28
└─ selectedDeck == .illustrated :23/:70
   ├─ repository.illustratedCandidates :692
   └─ WordIllustrationView in the card :117
```

### 7.6 Cloud, billing, ads, widget

| Flow | Call chain |
|---|---|
| Sync backup | `YouView` Backup → `settings.exportAllProfilesData` :1114 → `saveCloudAndLocalSnapshot` :1447 → `SupabaseSyncClient.pushSyncSnapshot` :169/:177 → RPC |
| Sync restore | `YouView` Restore → `pullSyncSnapshot` :184 → `settings.importProfilesBackup` :1201 (per-profile merge) |
| Subscription purchase | `PlusPaywallSheetView` → `StoreKitManager.purchase` → `recomputeEntitlements` → `SettingsStore.studyPlan` |
| Ads | `AdsManager.start` :93 → `ConsentManager.gatherConsent` → SDK init → `StickyBannerAd` / interstitial waterfall |
| Widget | Widget timeline → `WidgetDictionaryLoader.wordOfTheDay` :69 (direct SQLite) → `WordOfTheDayWidget`; `FlipWidgetCardIntent` / `NextWidgetCardIntent` update shared defaults |
| Spotlight | `RootView.task` :157 → `repository.spotlightEntries` :662 → `SpotlightIndexer.indexEntries` |
| Profile switch | `SettingsStore.switchProfile` :921 → `activeModelContainer` :1060 → RootView re-render / `.id(activeProfileId)` |

## 8. Feature map — “where do I find X?”

| Feature / responsibility | Where | Notes |
|---|---|---|
| App entry, tabs, deep links, re-link | `App/TajikDictionaryApp.swift:380`,`:26`,`:203`,`:266` | 5 tabs; child hides Today/You |
| Settings store, profile registry, containers | `Data/SettingsStore.swift:56`,`:867`,`:921`,`:1064` | 3-profile limit, per-profile stores |
| Search screen / state | `Features/Search/SearchView.swift:4`, `SearchViewModel.swift:6` | 150 ms debounce |
| Search SQL / fallbacks | `Data/DictionaryRepository.swift:57`,`:184`,`:279`,`:308`,`:342`,`:378` | same order as Android |
| Language detection | `Core/Text/LanguageDetector.swift:5` | Latin→en, Tajik letters→tg |
| Normalization contract | `Core/Text/TextNormalizer.swift:5` | must match Python/Kotlin |
| Stemming / edit distance | `Core/Text/WordStemmer.swift:5` | |
| Tajik Latin / Uzbek Cyrillic transliteration | `Core/Text/TajikTransliterator.swift:4`, `UzbekTransliterator.swift:4` | |
| Entry detail / save / queue | `Features/Detail/EntryDetailView.swift:4`,`:659`,`:725` | AI, share, illustration |
| Word of the Day (text/illustrated) | `DictionaryRepository.swift:629`,`:654` | freq ≥ 50 |
| Picture Cards deck | `Features/Study/StudyView.swift:23`,`:324`, `WordImageCatalog.swift`, `WordIllustrationView.swift` | 376 WebP |
| Today dashboard | `Features/Today/TodayView.swift:4` | goal, comeback, milestones |
| Learn tab / exam packs / sprinter | `Features/Study/LearnView.swift:4` | `GameDeckSource` |
| Word game | `Features/Study/WordGameView.swift:35` | start :946, persist :1379 |
| FSRS scheduler | `Domain/FsrsScheduler.swift:46`,`:125` | v4.5, shared vectors |
| Placement test | `Features/Study/PlacementTestView.swift:4`, `WordGameEngine.swift:1212` | 12 questions |
| Progress / CEFR / badges | `Features/Study/LearnProgressView.swift:5` | share card |
| My Words / CSV | `Features/MyWords/MyWordsView.swift:27` | Saved/Learning/Known/Looked up |
| Reader | `Features/Reader/ReaderView.swift:10` | known %, tap-to-save |
| Listening / lock screen | `Features/Study/ListeningSessionView.swift:6` | `MPNowPlayingInfoCenter` |
| Ambient notifications | `Core/Ambient/AmbientNotificationManager.swift:7` | quiet hours/privacy |
| Grammar guide | `Features/Settings/GrammarGuideView.swift:3` | static |
| Profiles / family board | `Features/Study/ProfileSwitcherViews.swift:45`,`:95`,`:297` | parent gate |
| Backup export/import | `Data/SettingsStore.swift:1114`,`:1201`, `Data/User/FavoritesBackup.swift` | cross-platform v1 |
| Settings (language/theme/TTS/backup/privacy) | `Features/Settings/SettingsView.swift:5` | 4 locales |
| Subscription plans | `Features/Wallet/WalletAndReferralViews.swift` | StoreKit |
| You (sync/buddy/If-Then/AI memory) | `Features/You/YouView.swift:4` | sync code, buddy |
| AI explain/compare/role-play | `Features/AI/AiExplainSheet.swift:3` | grounded prompt + fallback |
| Billing | `Core/Billing/StoreKitManager.swift:39`,`:73`,`:142` | StoreKit 2 |
| Ads consent/waterfall | `Core/Ads/AdsManager.swift:13`,`:93`, `ConsentManager.swift`, `StickyBannerAd.swift` | child/Plus suppression |
| Share cards / challenge code | `Features/Share/ShareCard.swift:7`,`:113` | QR, image |
| Widget (WOTD + interactive) | `TajikDictionaryWidget/WordOfTheDayWidget.swift:7`,`:45`,`:69` | 2 kinds |
| Spotlight / App Intents | `Data/SpotlightIndexer.swift:6`, `Core/Shortcuts/ZabonomuzShortcuts.swift:4` | Siri shortcuts |
| Voice search | `Core/Speech/VoiceRecognizer.swift:11` | mic + speech permissions |
| Theme / brand | `Components/SharedComponents.swift:4`, `Core/BrandConfig.swift:5` | Zabonomuz |
| Support diagnostics | `Core/SupportDiagnostics.swift:13`,`:116` | email/feedback |
| Localization | `Resources/Localizable.xcstrings` | 521 keys × en/ru/tg/uz |

### Common tasks

- **Add a string** → `Localizable.xcstrings` (4 locales); use `AppLanguage.localized("…")`.
- **Add a screen** → new `Features/<Area>/…View.swift`, add it to the Xcode target, present it from a tab/sheet;
  no central route table exists.
- **Change search ranking** → `DictionaryRepository` SQL + `previewColumn`; mirror Android and
  `shared/spec/search_golden.json`.
- **Change curriculum order** → `WordGameEngine` + `learn_rank_*` SQL + `shared/spec/learn_order_*.txt`; keep parity tests green.
- **Add a dictionary field** → CSV/schema in `shared`, rebuild, update `Entry`/SQL and the Android twin.
- **Add an exam pack** → `ipa_and_exams.csv`, `DictionaryRepository.examPackCandidates`, `GameDeckSource` labels.
- **Add a product** → `PlusProductId` + App Store Connect + `StoreKitManager.recomputeEntitlements`.
- **Add an ad slot** → `AdConfig.Slot`, `AdsManager`, `StickyBannerAd`/interstitial path, Info.plist AdMob id.
- **Add a word illustration** → WebP in `Resources/word_images/` + manifest entry; no code change.

## 9. Conventions and gotchas

- **The lexicon comes from the submodule.** `shared/` must be initialized; tests read `shared/dist/dictionary.sqlite`
  and `shared/spec/*`. The Xcode project references the DB at `shared/dist/dictionary.sqlite`, not a local copy.
- **Untracked `Resources/dictionary.sqlite` currently exists.** It is not referenced by `project.pbxproj` (which points
  at `shared/dist/`); it is a build-script copy. Delete it or add it to `.gitignore` to avoid confusion.
- **Entry IDs are positional.** `relinkUserDataIfNeeded` repairs favorites/history/flashcards by
  `(lang, headword, preview)` when `data_version` changes. Never reorder/delete CSV rows.
- **SwiftData migration is implicit.** No `VersionedSchema`; the named-store open falls back to a default container on
  failure. Export/import backups before changing models, and add a migration test when models change.
- **App Group is referenced but not entitled.** `WidgetCardState` uses
  `UserDefaults(suiteName: "group.com.shohlabs.langlearn")`, but no `.entitlements` file or
  `com.apple.security.application-groups` capability is checked in. Shared widget weekly state will not work until the
  capability is added on both the app and widget targets.
- **iCloud backup is opportunistic.** `saveCloudAndLocalSnapshot` writes to the ubiquity container if one exists, but
  there is no iCloud entitlement; until enabled, only the local Application Support snapshot is guaranteed.
- **Two deep-link schemes, two constants.** `BrandConfig.deepLinkScheme = "zabonomuz"` while
  `AppLinks.challengeDeepLink` builds `tajikdictionary://c/...`; both schemes are registered in Info.plist and handled
  by `handleIncomingURL`, but keep them aligned for share links.
- **Ad IDs are empty in release.** `AdConfig.production` slots are blank → `isEnabled` is false unless a slot is
  filled. Debug always uses test/demo units. `GADApplicationIdentifier` in `Config/TajikDictionary-Info.plist` is
  Google's test app id.
- **StoreKit is client-side only.** `recomputeEntitlements` trusts the verified transaction locally; there is no server
  receipt validation or cross-device entitlement reconciliation. Restore uses `AppStore.sync()`.
- **Weekly Challenges are dormant UI-wise.** Engine, SwiftData model, backup round-trip and tests exist, but no
  dedicated screen/route surfaces them; only challenge-code encode/decode helpers exist.
- **Child profiles:** Today and You tabs disappear, rounds are 6 cards with multiple choice, goal 5, no ads.
- **TTS:** AVSpeechSynthesizer supports Russian/English; Tajik only if a `tg` voice exists.
- **No privacy manifest.** No `PrivacyInfo.xcprivacy` is bundled; App Store submission requires one for the ad SDKs
  and required-reason APIs.
- **Docs are behind the code.** `README.md`, `docs/*`, `docs/FEATURES_AND_UI.md` and the `FlashcardProgress` comment
  still describe the pre-ZABONOMUZ two-mode/SM-2 app. Trust this doc + code.
- **Localization is four-locale.** `Localizable.xcstrings` has 521 keys with en/ru/tg/uz; missing keys fall back to the
  source language. `verify_ios_integrity.py` in the data repo checks locale presence and delimiter balance.

## 10. Known issues / TODO / roadmap

**Current working tree / release blockers**
- `TajikDictionary/Resources/dictionary.sqlite` is untracked; decide whether to ignore or delete it. The Xcode project
  references the submodule copy, not this file.
- No App Group / iCloud entitlements; widget shared state and iCloud backup need capability setup.
- AdMob app id is the test id; all production Yandex/AdMob slots in `AdConfig` are empty.
- StoreKit products must be created in App Store Connect; no `.storekit` test configuration exists.
- No privacy manifest, no CI, no Fastlane; archive/export is manual.
- `MARKETING_VERSION 1.0` while the product is still pre-launch; README/store copy is stale.

**Product gaps**
- Weekly Challenges has no UI despite a complete engine/model/test suite.
- Only 376 illustrated words; Picture Cards is a curated deck.
- 2,322 examples for 18,649 Tajik entries at the pinned commit; 445 cloze cards.
- Tajik TTS depends on an installed voice; no bundled audio pack.
- The study assistant uses local dictionary templates. Only Pro tutor questions invoke a generative model.
- Parent PIN / child time limits / parent overview are not implemented.

## 11. Related projects

| Project | Where | Why it matters |
|---|---|---|
| Shared data/backend `tajikdictionary-data` | `D:\My Projects\tajikdictionary-data` | `shared/` submodule: CSV source, schema-v4 SQLite, specs/vectors, Supabase migrations + Edge Function |
| Android twin `tajikdictionaryandroid` | `D:\My Projects\dictionaryandroid` | Kotlin/Compose counterpart; same lexicon bytes, same Supabase contract, parity tests |
| Book corpus / extractors | `D:\My Projects\tajik-dictionary-books` | Farhangi 2006 / Muller 2007 sources, frequency lists, rank builder, audit scripts |
| Source PDFs | `D:\My Projects\books` | raw dictionaries behind the CSV |
| Landing/legal | `D:\My Projects\shohrukh-akhmatov.github.io` | `tajikdictionary/` page, privacy policy, `app-ads.txt` referenced by share cards and ads |
