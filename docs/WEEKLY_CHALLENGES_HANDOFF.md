# Weekly Challenges v1 + Share Cards v2 — Handoff Document

Status as of **2026-12-08**: Foundation, domain engine, persistence, backup, landing page, golden tests, and Android Share Cards v2 are implemented. Weekly Hub UI, Trainer Weekly Sprint wiring, iOS Share Cards v2, and Deep Links remain to be implemented.

---

## 1. Work-Machine Setup Note (`shared/` submodule)
- Local `/Users/a/Dev/tajikdictionary-data` is at commit `0daab43` (`Spec: add Weekly Challenges v1 spec and golden vectors`) and has **no remote configured** (`.gitmodules` points `shared` to `../tajikdictionary-data`).
- Because `0daab43` could not be pushed to GitHub directly, both spec files are mirrored inside both app repos under `docs/spec/`:
  - `docs/spec/WEEKLY_CHALLENGES.md`
  - `docs/spec/weekly_challenge_vectors.json`
- **If pulling onto a work machine whose `../tajikdictionary-data` is older than `0daab43`**, copy `docs/spec/*` into `../tajikdictionary-data/spec/`, commit it there, and update `shared/` (`./tools/bump_data.sh`) so unit tests reading `shared/spec/weekly_challenge_vectors.json` find the golden vectors.

---

## 2. What Is DONE

### Shared Spec, Landing Page & Docs (Both Repos)
- `docs/spec/WEEKLY_CHALLENGES.md` & `docs/spec/weekly_challenge_vectors.json` (mirrored from `tajikdictionary-data` `0daab43`)
- `docs/challenge-landing/index.html` & `docs/challenge-landing/README.md`: static web landing page decoding `TJ1-...` (`?c=<CODE>`) and offering `tajikdictionary://c/<CODE>` deep-link launch
- `docs/ROADMAP.md` & `docs/FAMILY_PROFILES_ROADMAP.md` updated for Weekly Challenges v1

### Android (`/Users/a/Dev/tajikdictionaryandroid`)
- **Domain & Engine**:
  - `domain/model/WeeklyChallengeEngine.kt`: ISO week keys (`weekInfo`, `weekForLocalDate`), 12-week rotating themes (`WeeklyTheme`), SplitMix64 + FNV-1a-64 deterministic deck selection (`selectDeck`), deterministic distractors/tiles/round items (`deterministicChoices`, `deterministicTiles`, `deterministicRoundItems`), integer-only scoring (`scoreWords`, `0..1000`, medals `NONE..DIAMOND`), `ChallengeCode v1` codec (`extractCode`, `encodeCode`, `decodeCode`).
  - `domain/model/Models.kt`: `ProfileStatsSnapshot` weekly fields (`weeklyWeekKey`, `weeklyScore`, `weeklyAccuracy`, `weeklyXp`).
  - `core/AppLinks.kt`: `challengeUrl(code)` & `challengeDeepLink(code)`.
- **Data & Persistence**:
  - `data/dictionary/DictionaryRepository.kt`: `weeklyChallengePool(theme, mode)` query (§2.1 SQL).
  - `data/user/UserDatabase.kt` (Room v4→v5 + migration), `WeeklyChallengeEntity`, `LeaderboardPeerEntity`.
  - `data/user/UserDataRepository.kt`: `weeklyRecords`, `leaderboardPeers`, `observeWeeklyRecord`, `recordWeeklyAttempt`, `claimWeeklyQuest`, `addBonusXp`, `importLeaderboardPeer`, `clearLeaderboardPeers`, updates `computeAndSaveActiveProfileStats`.
  - `data/settings/SettingsRepository.kt`: `senderTag`, `ensureSenderTag`, `showNameOnShareCards` (forced `false` for child profiles), `streakShieldsAvailable`, `addStreakShield`.
  - `data/user/FavoritesBackup.kt`: weekly challenge export/import in backup JSON.
- **Tests**:
  - `WeeklyChallengeEngineTest.kt`, `ChallengeCodeTest.kt`, `WeeklyChallengeMigrationTest.kt`, `WeeklyChallengesSettingsTest.kt`, `FavoritesBackupTest.kt`.
- **Modern Share Cards v2 + Word Spotlight (DONE on Android)**:
  - `ui/share/ShareCards.kt`: v2 Canvas renderer (`ShareTheme`: `EMERALD_PRIDE`, `PAMIR_MIDNIGHT`, `NAVRUZ_SUNRISE`; `ShareFormat`: `FEED` 1080×1350, `STORY` 1080×1920; `ShareIdentity`, `WordSpotlight`, `PodiumEntry`, diamond lattice + radial glow + frosted glass tiles + QR dock).
  - `ui/share/ShareCardUi.kt`: `WeeklyTheme.localizedTitle`, `WeeklyMedal.localizedTitle`, `ShareCardsContent.weekly`, `wordSpotlight`, `podium`; interactive v2 `ShareCardDialog` (3 themes, 4:5/9:16 format toggle, adult `Show my name` switch with live `encodeCode`/`decodeCode` refresh & Kid Mode enforcement, Copy Code, prominent `Share` action; preserves `ShareCardButton` and `ShareCardIconButton`).
  - `ui/detail/EntryDetailScreen.kt` & `ui/search/SearchScreen.kt`: Word Spotlight share card wired to Entry Detail Hero `Share` pill and `WordOfTheDayCard`.
  - `res/values{,-ru,-tg}/strings.xml`: EN/RU/TG strings for Share Cards v2 & Weekly medal/theme labels.

### iOS (`/Users/a/Dev/tajikdictionaryios`)
- **Domain & Engine**:
  - `Domain/WeeklyChallengeEngine.swift`: Bit-identical Swift implementation (`weekInfo`, `week(for:)`, `selectDeck`, `deterministicRoundItems`, `scoreWords`, `ChallengeCode v1` `extractCode(from:)`, `encode(_:)`, `decode(_:)`).
  - `Domain/Models.swift`: `ProfileStatsSnapshot` weekly fields (`weeklyWeekKey`, `weeklyScore`, `weeklyAccuracy`, `weeklyXp`).
- **Data & Persistence**:
  - `Data/DictionaryRepository.swift`: `weeklyChallengePool(theme:mode:)`.
  - `Data/User/UserModels.swift`: `WeeklyChallengeRecord` & peer/weekly models registered in SwiftData container.
  - `Data/User/WeeklyChallengeStore.swift`: `current`, `record`, `claim`, `addBonusXp`, `peers`, `importPeer`, `clearPeers`.
  - `Data/SettingsStore.swift`: `senderTag`, `ensureSenderTag(for:)`, `showNameOnShareCards` (forced `false` for child profiles), `streakShieldsAvailable`, `addStreakShield(_:)`.
  - `Data/User/FavoritesBackup.swift`: `WeeklyChallengeRecordBackup` import/export.
- **Tests & Links**:
  - `TajikDictionaryTests/WeeklyChallengeTests.swift`, `TajikDictionaryTests/WeeklyChallengeStoreTests.swift`.
  - `Features/Share/ShareCard.swift`: `AppLinks.challengeURL(code:)` & `challengeDeepLink(code:)`.

---

## 3. What Is LEFT To Do

1. **iOS Modern Share Cards v2 + Word Spotlight**:
   - Upgrade `TajikDictionary/Features/Share/ShareCard.swift`: add `ShareTheme` (`.emeraldPride`, `.pamirMidnight`, `.navruzSunrise`), `ShareFormat` (`.feed` 360×450 @3x, `.story` 360×640 @3x), `ShareIdentity`, `WordSpotlight`, `SharePodiumEntry`; add `.weekly`, `.wordSpotlight`, `.podium` builders; upgrade `ShareCardView` (lattice `Canvas`, glow orbs, frosted tiles, spotlight/podium bodies, QR dock) and `ShareCardSheet` (theme/format controls, adult `Show my name` switch updating `ChallengeCodeData`, Copy Code/Link, ShareLink) while **preserving** `.prominent`, `.pill`, `.compact` styles on `ShareCardButton`.
   - Wire Word Spotlight into `Features/Detail/EntryDetailView.swift` (replace Hero `ShareLink` with `ShareCardButton(..., style: .pill)`) and `Features/Search/SearchView.swift` (`wordOfTheDayCard`).

2. **Trainer Weekly Sprint Mode (Both Platforms)**:
   - **iOS (`Features/Study/WordGameView.swift`)**: add `GameDeckSource.weeklyChallenge(String)`; load pool via `repository.weeklyChallengePool` + `WeeklyChallengeEngine.selectDeck` + `deterministicRoundItems`; track first-attempt `WeeklyWordResult` (`exact`/`nearMiss`/`wrong` + `elapsedMs`); score via `WeeklyChallengeEngine.scoreWords`; save attempt via `WeeklyChallengeStore.record`; auto-claim completed quests (`sprint`, `explorer`, `habit` + `settings.addStreakShield(1)`); show Weekly Summary with medal/score/attempts + adult **"Challenge a Friend"** `ShareCardButton` carrying `ChallengeCodeData` (hidden for child profiles).
   - **Android (`ui/study/WordGameScreen.kt`, `ui/AppNavigation.kt`)**: add `GameDeckSource.WeeklyChallenge(val weekKey: String)` and `game?source=weekly&weekKey=...` navigation route with 1:1 parity (`WeeklyChallengeEngine.encodeCode`, `userData.recordWeeklyAttempt`, `claimWeeklyQuest`, `addBonusXp`, `settings.addStreakShield`).

3. **Weekly Hub, Learn Tab Card & Deep Links (Both Platforms)**:
   - Create `TajikDictionary/Features/Study/WeeklyHubView.swift` (Xcode uses `PBXFileSystemSynchronizedRootGroup`, so new `.swift` files under `TajikDictionary/` compile automatically without editing `project.pbxproj`) and `app/src/main/java/tj/tajikdictionary/ui/study/WeeklyHubScreen.kt`.
   - Hub UI: Two segments (`Challenge & Quests` / `Leaderboard`): Week # & localized theme hero, countdown, attempts (`X/3`), medal tier bar, **Start Weekly Sprint**, **Challenge a Friend** (hidden in Kid Mode), 3 Weekly Quests (`Weekly Sprint`, `Word Explorer`, `Steady Habit` + Streak Shield badge), Trophy Cabinet; Leaderboard with Top-3 Podium, Family (`ProfileStatsSnapshot`) + imported Friends (`LeaderboardPeer`) ranked list, motivation badge (`"You beat X!"` / `"N pts to pass X"`), **"Add Friend's Score"** sheet (`extractCode`), **"Share Podium"** button.
   - Add vibrant Weekly Challenge entry card to `LearnView.swift` & `LearnScreen.kt` below Streak & Level.
   - Deep links `tajikdictionary://c/<CODE>` & `?c=<CODE>`:
     - **iOS (`TajikDictionaryApp.swift`)**: `Config/TajikDictionary-Info.plist` already declares the `tajikdictionary` URL scheme; handle `tajikdictionary://c/<CODE>` & `?c=<CODE>` in `.onOpenURL` -> extract code, import peer (blocked in Kid Mode), and open `WeeklyHubView`.
     - **Android (`AndroidManifest.xml`, `MainActivity.kt`, `AppNavigation.kt`)**: add `<intent-filter>` for `tajikdictionary://c/*`, extract `challengeCode` in `MainActivity.extractLaunchRequest`, and route/import in `AppNavigation.kt`.

4. **Remaining EN/RU/TG Localizations & Final Verification**:
   - Add Weekly Hub / Quests / Leaderboard / Add Friend strings to `Localizable.xcstrings` and Android `values{,-ru,-tg}/strings.xml`.
   - Run Node smoke check testing `docs/challenge-landing/index.html` decoder against `weekly_challenge_vectors.json`.

---

## 4. Constraints & Pitfalls
- **NEVER use iOS Simulator** (`platform=iOS Simulator`, `simctl`, or simulator `xcodebuild test` — simulators were deleted). Verify iOS ONLY with:
  ```bash
  xcodebuild -project /Users/a/Dev/tajikdictionaryios/TajikDictionary.xcodeproj \
    -scheme TajikDictionary -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO build
  ```
- Verify Android with:
  ```bash
  cd /Users/a/Dev/tajikdictionaryandroid && ./gradlew testDebugUnitTest assembleDebug
  ```
- Kotlin uses `WeeklyChallengeEngine.encodeCode` / `decodeCode`; Swift uses `WeeklyChallengeEngine.encode` / `decode`.
- Preserve all Lingvist trainer & UX fixes from `8f80aac` (Android) / `27176ab` (iOS): missing-word-only translation, 1s auto-advance, `"Learn the word"` before input, capped `Hint`, `AVAudioSession` background queue, bottom banner ad layout, prominent Share buttons, formatted Settings stats, sentence placement test.
- Kid Mode safety: child profiles play 6-word sprints, `showNameOnShareCards` is forced `false`, `name = ""` in `ChallengeCode`, and peer challenge sharing / friend import are hidden.
