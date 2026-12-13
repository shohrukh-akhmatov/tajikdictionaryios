# iOS app audit — bugs & logic gaps

**Date:** 2026-12-12
**Scope:** all 71 Swift files (app + widget + tests), `TajikDictionary.xcodeproj`, `Config/TajikDictionary-Info.plist`,
`Localizable.xcstrings`, and the bundled `dictionary.sqlite`.
**Snapshot:** `main` @ `3fd1c5b` plus 5 uncommitted files (`DictionaryRepository`, `WordGameEngine`, `WordGameView`,
`DictionaryTests`, `Localizable.xcstrings`). Bundled data: `data_version sha256:6727f49…`, 75,008 entries.
**Method:** line-by-line reading, call-site tracing, and SQL checks against the shipped database.
Every finding below points at the code that causes it.

> ## ⚠️ Bottom line
> **The iOS target does not compile.** Three references resolve to symbols that do not exist (F1–F3).
> The app also has two more packaging problems that block a clean build (F4) and several P1 logic defects
> that silently corrupt learning data, entitlements, and cloud backups (F5–F16).
> Everything after F3 is static analysis of code that cannot currently be run.

---

## Severity index

| # | Severity | Area | One-line summary |
|---|:---:|---|---|
| F1 | **P0** | My Words | `settings` used but never declared → compile error |
| F2 | **P0** | Reader | `builtDeckIds` used but never declared → compile error |
| F3 | **P0** | Data | `UIImage` used with only `import Foundation` → compile error |
| F4 | **P1** | Build | Two different `dictionary.sqlite` files wired as the same bundle resource |
| F5 | **P1** | Startup | `try!` on repository and both containers: any DB/store problem is a launch crash |
| F6 | **P1** | Billing | Unverified purchase is swallowed: no entitlement, no error, never finished |
| F7 | **P1** | Billing | Plus / ads-free entitlement is latched on and never re-derived from StoreKit |
| F8 | **P1** | Sync | A failed pull is indistinguishable from “no snapshot” → backup overwrites newer cloud data |
| F9 | **P1** | Progress | Hands-free listening records “I knew it” for every card with no user input |
| F10 | **P1** | Migration | Dictionary re-link marks the data version as done even when some records failed |
| F11 | **P1** | Profiles | A profile store that fails to open silently falls back to the **default** profile's store |
| F12 | **P1** | Navigation | Today and You stacks never register the `Int64` destination their children link to |
| F13 | **P1** | Privacy | TCF personalization consent (purposes 3/4) is computed but never applied |
| F14 | **P1** | Feature | Weekly Challenges are unreachable: nothing in the app ever records a result |
| F15 | **P1** | SRS | FSRS re-initialises every failure of a not-yet-successful card, erasing lapses |
| F16 | **P1** | Content | RU/EN senses are grouped by list position, so mismatched meanings are shown as one “sense” |
| F17 | P2 | Notifications | `cadence` argument is ignored — every request is a daily repeat |
| F18 | P2 | Notifications | The daily micro-lesson is the same word forever |
| F19 | P2 | Notifications | Action handler builds a second `SettingsStore` and a second SwiftData container |
| F20 | P2 | Notifications | Delegate is installed from a view `.task`, after launch |
| F21 | P2 | Progress | `recordAmbientReview` never advances `masteryStage` |
| F22 | P2 | Ads | Interstitial pacing is consumed before the ad is known to have presented |
| F23 | P2 | Ads | Banner gates on non-`@Observable` state, so network/breaker changes never re-render |
| F24 | P2 | Ads | Release builds ship with ads disabled and Google's **test** app ID |
| F25 | P2 | Search | Cross-mode suggestion only fires when *no* language intersects the mode |
| F26 | P2 | Search | Latin-script Tajik search exists in the game but not in the dictionary |
| F27 | P2 | Search | Special-character bar appends at the end instead of at the caret |
| F28 | P2 | Search | In-flight search results can overwrite newer ones |
| F29 | P2 | Stats | Family-board stats are computed against hardcoded, now-wrong lexicon totals |
| F30 | P2 | Stats | “Known words” are credited to frequency tiers top-down and the last tier is mislabelled |
| F31 | P2 | Backup | Partial `settings` block silently resets study mode, goal and placement |
| F32 | P2 | Backup | One malformed daily log drops the entire log/favorite/card array |
| F33 | P2 | Backup | Suspension state and six FSRS fields are not round-tripped |
| F34 | P2 | Backup | Backup format/version is never validated; legacy export writes the wrong version |
| F35 | P2 | Backup | Favorites are merged by raw `entryId`, so a rebuild mis-maps them onto other words |
| F36 | P2 | Weekly | Explorer/Habit quests are unclaimable in a week with no ranked sprint |
| F37 | P2 | Weekly | Claim/record report success after a swallowed save failure |
| F38 | P2 | Weekly | Imported weekly values are unvalidated and can permanently disable attempts |
| F39 | P2 | Widget | Weekly-goal ring cannot work: no App Group entitlement exists |
| F40 | P2 | Profiles | Switching to a child profile leaves the selected tab pointing at a removed tab |
| F41 | P2 | Coins | Round coin grant uses a 15-second time bucket as its idempotency key |
| F42 | P2 | History | `lookupCount` increments on every view/navigation, not per real lookup |
| F43 | P2 | My Words | “Study” always launches the Saved deck, ignoring the active filter |
| F44 | P2 | Today | Practice size and “suggested words” are computed and then discarded |
| F45 | P2 | Listening | Pause/resume re-records the same card |
| F46 | P2 | i18n | ~20 user-facing strings are missing from the catalog (Wallet, You, AI, listening) |
| F47 | P3 | Text | `editDistance` traps on an empty operand |
| F48 | P3 | Habits | Locale-sensitive date parsing can zero the weekly habit and streak |
| F49 | P3 | Habits | `activeDayKeys` is computed and thrown away |
| F50 | P3 | Spotlight | Index is never pruned; stale IDs open the wrong word |
| F51 | P3 | Images | Word-image map resolves normalization collisions nondeterministically |
| F52 | P3 | i18n | `localized()` reads bundle and locale under two separate lock acquisitions |
| F53 | P3 | Search | Word of the Day is cached for the whole process lifetime |
| F54 | P3 | Billing | Trial reminder is scheduled for every subscription, not only trials |
| F55 | P3 | Deep links | Query value is encoded with the wrong character set |
| F56 | P3 | Shortcuts | App Intent deep link is posted before the observer exists on cold launch |
| F57 | P3 | Config | Remote config is fetched, decoded, and discarded |
| F58 | P3 | Widget | Widget's word of the day disagrees with the app's |
| F59 | P3 | Stats | Accuracy displays 100 % for a user with zero reviews |
| F60 | P3 | Placement | Estimated vocabulary double-counts the baseline |
| F61 | P3 | Detail | “Listen” is an enabled no-op when the language has no voice |
| F62 | P3 | A11y | Icon-only controls lack labels and 44 pt targets |
| F63 | P3 | Dead code | Several shipped features/schedulers are wired to nothing |
| F64 | P3 | Settings | Export/import counts describe only the active profile |

---

# P0 — the target does not compile

### F1. `MyWordsView` references `settings` that does not exist
- **Where:** [`MyWordsView.swift:199`](TajikDictionary/Features/MyWords/MyWordsView.swift#L199)
- **Code:** `settings.recordDeletedFavoriteId(entryId)`
- **Why:** the view declares only `@Environment(\.modelContext)` (line 28). There is no
  `@Environment(SettingsStore.self) private var settings`, no extension, and `SettingsStore` has no `shared`
  instance, so the name is unresolved. This is the Saved tab — the app cannot build.
- **Fix:** add `@Environment(SettingsStore.self) private var settings`.

### F2. `ReaderView` references `builtDeckIds` that does not exist
- **Where:** [`ReaderView.swift:146`](TajikDictionary/Features/Reader/ReaderView.swift#L146),
  [`148`](TajikDictionary/Features/Reader/ReaderView.swift#L148),
  [`180`](TajikDictionary/Features/Reader/ReaderView.swift#L180)
- **Code:** `source: builtDeckIds.isEmpty ? .saved : .smartMix`, `priorityCardIds: builtDeckIds`,
  `builtDeckIds = newlyBuiltIds`
- **Why:** the state block (lines 17–23) declares `selectedPreset`, `text`, `tappedDetail`, `showLookupSheet`,
  `showGame`, `deckStatus`, `isBuildingDeck` — no `builtDeckIds`. `newlyBuiltIds` is a function-local `var`.
  The intended state was never added, so the file does not compile.
- **Fix:** `@State private var builtDeckIds: [Int64] = []`.

### F3. `WordImageCatalog` uses `UIImage` with only `import Foundation`
- **Where:** [`WordImageCatalog.swift:1`](TajikDictionary/Data/WordImageCatalog.swift#L1),
  [`18`](TajikDictionary/Data/WordImageCatalog.swift#L18),
  [`68`](TajikDictionary/Data/WordImageCatalog.swift#L68),
  [`74`](TajikDictionary/Data/WordImageCatalog.swift#L74)
- **Code:** `private let imageCache = NSCache<NSString, UIImage>()` / `func image(forKey:) -> UIImage?`
  / `UIImage(contentsOfFile: url.path)`
- **Why:** `UIImage` lives in UIKit. Imports are per-file in Swift; there is no bridging header,
  no `@_exported import UIKit`, and no prefix header in the project, so this file is compiled without UIKit.
  Build error: *cannot find type 'UIImage' in scope*.
- **Fix:** `import UIKit` (or `import SwiftUI`).

---

# P1 — build, crash, data-loss and compliance defects

### F4. Two different `dictionary.sqlite` files are wired as the same bundle resource
- **Where:** [`project.pbxproj:57`](TajikDictionary.xcodeproj/project.pbxproj#L57) (`path = shared/dist/dictionary.sqlite`),
  the app Resources phase (line 279) and the widget Resources phase (line 294),
  plus the untracked [`TajikDictionary/Resources/dictionary.sqlite`](TajikDictionary/Resources/dictionary.sqlite)
  which the file-system-synchronized root group picks up automatically.
- **Why it's a bug:** both are copied to the same destination name `dictionary.sqlite` at the bundle root.
  Xcode 15+ resolves this as *“Multiple commands produce …/dictionary.sqlite”*; at best one of two **different**
  databases wins. They are not the same file:
  | | `shared/dist` (referenced) | `Resources` (untracked) |
  |---|---|---|
  | size | 20,361,216 B | 38,293,504 B |
  | entries | 72,159 | 75,008 |
  | Uzbek entries | 7,991 | 10,840 |
  | cloze cards | 445 | 8,443 |
  | `data_version` | `sha256:839c1902…` | `sha256:6727f49e…` |
- **Impact:** non-reproducible builds and a 95 % loss of cloze content if the stale copy ships.
- **Fix:** keep one source. Delete the untracked `Resources/dictionary.sqlite` (or drop the explicit reference and
  let the synchronized group own the resource).

### F5. Launch is a single point of failure: `try!` on the DB and on both containers
- **Where:** [`TajikDictionaryApp.swift:6-8`](TajikDictionary/App/TajikDictionaryApp.swift#L6-L8),
  [`383`](TajikDictionary/App/TajikDictionaryApp.swift#L383);
  [`SettingsStore.swift:1080`](TajikDictionary/Data/SettingsStore.swift#L1080),
  [`1085`](TajikDictionary/Data/SettingsStore.swift#L1085)
- **Code:** `try! DictionaryRepository()`, `try! ModelContainer(for: schema)`
- **Why:** `DictionaryRepository.init` throws when `Bundle.main` has no `dictionary.sqlite`; `ModelContainer`
  throws on a store that cannot be opened or migrated. A `try!` converts any of those into an instant crash
  on launch with no diagnostics and no recovery path. Combined with F4 (two DB copies) and F11 (fallback),
  this is the difference between “degrade gracefully” and “unusable app”.
- **Fix:** hold the error, render a recovery screen (“dictionary missing / reset local data”), and recreate the
  store (moving a corrupt file aside) instead of trapping.

### F6. An unverified purchase is silently swallowed
- **Where:** [`StoreKitManager.swift:78-96`](TajikDictionary/Core/Billing/StoreKitManager.swift#L78-L96) (`if case .verified …` at line 81), listener at [`52-60`](TajikDictionary/Core/Billing/StoreKitManager.swift#L52-L60)
- **Code:** `case .success(let verification): if case .verified(let tx) = verification { … }`
- **Why:** there is no `else`. An `.unverified` result (bad JWS signature, StoreKit-testing config, compromised
  device, verification failure after a real charge) drops out of the `switch`: no `tx.finish()`, no
  `applyEntitlement`, no `statusMessage`. The paid user gets nothing and sees nothing; the unfinished transaction
  is redelivered by `Transaction.updates` on every launch, forever. The listener has the same shape.
- **Fix:** handle `.unverified` explicitly — finish it, surface “purchase could not be verified”, log the error.

### F7. Plus / ads-free entitlement is latched on and never re-derived
- **Where:** [`StoreKitManager.swift:142-149`](TajikDictionary/Core/Billing/StoreKitManager.swift#L142-L149),
  [`49-63`](TajikDictionary/Core/Billing/StoreKitManager.swift#L49-L63),
  [`102-119`](TajikDictionary/Core/Billing/StoreKitManager.swift#L102-L119)
- **Code:** `settings.plusActive = true; settings.adsRemoved = true` — only `restore()` ever writes `false`.
- **Why:** nothing scans `Transaction.currentEntitlements` at launch. `Transaction.updates` only fires for
  events while running; a plain lapse (auto-renew off, billing failure) produces no event, so the flags stay
  `true` forever and the user keeps Plus ad-free. Conversely `restore()` begins with `AppStore.sync()`
  (prompts for an Apple ID password) and **is called from the background listener** on refund/revocation
  (line 58), so a silent StoreKit event can pop a sign-in dialog out of nowhere.
- **Fix:** reconcile entitlements from `currentEntitlements` on launch and on `scenePhase == .active`; split
  `restore()` into an explicit `syncAndRestore()` and a silent `recomputeEntitlements()`.

### F8. A failed pull is indistinguishable from “no snapshot” → backup overwrites newer cloud data
- **Where:** [`SupabaseSyncClient.swift:184-191`](TajikDictionary/Core/Cloud/SupabaseSyncClient.swift#L184-L191),
  [`399-401`](TajikDictionary/Core/Cloud/SupabaseSyncClient.swift#L399-L401);
  [`YouView.swift:440-447`](TajikDictionary/Features/You/YouView.swift#L440-L447)
- **Code:** `guard let data = await post(…) … else { return nil }` then
  `if hadExistingCode, let remoteData = await …pullSyncSnapshot(…) { import }` … `pushSyncSnapshot(code: code, …)`
- **Why:** `post` returns `nil` for timeout, non-2xx, and unparseable body. `pullSyncSnapshot` collapses all of
  that into the same `nil` as `found == false`. In “Backup Now” a flaky request therefore skips the merge and the
  next line **pushes this device's state over the remote snapshot**, discarding progress made on another device.
  “Backup” also imports the remote payload into local data first, which is the opposite of a backup.
- **Fix:** return a `Result`/enum (`notFound` vs `unreachable`); on unreachable, abort the push. Never pull
  during a backup.

### F9. Hands-free listening records “I knew it” for every card with no user input
- **Where:** [`ListeningSessionView.swift:126-133`](TajikDictionary/Features/Study/ListeningSessionView.swift#L126-L133)
- **Code:** `settings.recordAmbientReview(… knewIt: true …)` is called by the auto-advance timer.
- **Why:** `recordAmbientReview` treats `knewIt: true` as a successful retrieval: `+8 XP`, `correctReviews += 1`,
  FSRS rating `.good`, and for a new card `masteryStage: 1`
  ([`SettingsStore.swift:496-513`](TajikDictionary/Data/SettingsStore.swift#L496-L513)). Passively listening
  therefore fabricates XP, streak days, daily-goal completion, accuracy and “known words”, and promotes unseen
  words in the SRS. Every progress number in the app becomes untrustworthy.
- **Fix:** record exposure only (no XP/FSRS), or require an explicit “knew it / didn’t” action.

### F10. Dictionary re-link marks the data version as done even when some records failed
- **Where:** [`TajikDictionaryApp.swift:283`](TajikDictionary/App/TajikDictionaryApp.swift#L283),
  [`314`](TajikDictionary/App/TajikDictionaryApp.swift#L314),
  [`345`](TajikDictionary/App/TajikDictionaryApp.swift#L345),
  [`376`](TajikDictionary/App/TajikDictionaryApp.swift#L376)
- **Code:** `guard let newId = try? await repository.resolveEntryId(…) else { continue }` … then
  `UserDefaults.standard.set(info.dataVersion, forKey: defaultsKey)` unconditionally.
- **Why:** the version key is the only thing preventing a re-run. A record that hit `continue` keeps its old
  numeric `entryId`, which after a rebuild points at a *different* word — a favorite “китоб” opens “кӯҳ”
  permanently, with no retry ever.
- **Fix:** only persist the version when every record resolved; otherwise retry next launch (or store a
  per-record “unresolved” flag).

### F11. A profile store that fails to open silently falls back to the **default** profile's store
- **Where:** [`SettingsStore.swift:1064-1089`](TajikDictionary/Data/SettingsStore.swift#L1064-L1089)
- **Code:** `(try? ModelContainer(for: schema, configurations: [config])) ?? (try! ModelContainer(for: schema))`
- **Why:** `ModelContainer(for:)` with no configuration opens the **default** store. So if a child/family
  profile's store cannot be opened (bad migration, disk issue, id collision — see F18-adjacent), that profile
  silently reads and writes another learner's favorites, cards and logs. Cross-profile data corruption is
  worse than a visible failure.
- **Fix:** surface the failure; never substitute a different store.

### F12. Today and You stacks never register the `Int64` destination their children link to
- **Where:** [`TodayView.swift:69`](TajikDictionary/Features/Today/TodayView.swift#L69) (stack),
  [`90-91`](TajikDictionary/Features/Today/TodayView.swift#L90-L91) (pushes `EntryDetailView`);
  [`YouView.swift:61`](TajikDictionary/Features/You/YouView.swift#L61),
  [`330-334`](TajikDictionary/Features/You/YouView.swift#L330-L334)
- **Why:** `EntryDetailView` navigates with `NavigationLink(value:)` for translations, homographs, synonyms,
  related words and phrases ([`296`](TajikDictionary/Features/Detail/EntryDetailView.swift#L296),
  [`353`](TajikDictionary/Features/Detail/EntryDetailView.swift#L353),
  [`397`](TajikDictionary/Features/Detail/EntryDetailView.swift#L397),
  [`489`](TajikDictionary/Features/Detail/EntryDetailView.swift#L489),
  [`628`](TajikDictionary/Features/Detail/EntryDetailView.swift#L628)), as do `TopicEntriesView` and
  `VocabularyListView`. Those links need `.navigationDestination(for: Int64.self)`. Only Search, Learn,
  Favorites, History and My Words register it. Consequence: open Word of the Day from **Today** (or progress →
  My Vocabulary from **You**) and every cross-link inside the detail page is a dead tap.
- **Fix:** register the destination in both stacks (or hoist it into `RootView`).

### F13. TCF personalization consent (purposes 3/4) is computed but never applied
- **Where:** [`AdsManager.swift:132-137`](TajikDictionary/Core/Ads/AdsManager.swift#L132-L137);
  [`TcfConsentSignals.swift:41`](TajikDictionary/Core/Ads/TcfConsentSignals.swift#L41)
- **Code:** `YandexAds.setUserConsent(signals.allowsYandex(consentNotRequired: …))`
- **Why:** `allowsPersonalization(consentNotRequired:)` — the check for purposes 3 and 4 — has **no production
  caller** (tests only). A user who consents to storage but refuses ad personalization still hands Yandex
  `setUserConsent(true)`, which is Yandex's switch for processing personal data for targeting. The file's own
  comment describes non-personalized behavior that was never wired.
- **Impact:** GDPR/TCF violation the moment release ads are enabled (currently latent, see F24).
- **Fix:** pass personalization consent to the SDK (or force contextual-only when it is absent).

### F14. Weekly Challenges are unreachable: nothing in the app ever records a result
- **Where:** [`WeeklyChallengeStore.swift:31-64`](TajikDictionary/Data/User/WeeklyChallengeStore.swift#L31-L64);
  only production usage is [`SettingsStore.swift:1271-1272`](TajikDictionary/Data/SettingsStore.swift#L1271-L1272)
- **Why:** `WeeklyChallengeStore.record`, `claim`, `importPeer`, `peers`, `clearPeers`, `addBonusXp` and the
  engine's `selectDeck`/`scoreWords`/`deterministicRoundItems`/codec are called only from tests. There is no
  challenge UI anywhere under `Features/`; `ShareCard.challengeURL` is also unused. Consequently `refreshStats`
  writes `weeklyScore: 0, weeklyXp: 0` for every profile, forever, and `WeeklyHabitRecord` is in the schema but
  never read or written.
- **Impact:** a documented headline feature (family board, medals, quests, streak shields, challenge codes) is
  shipped dead; the Family board's weekly ranking can never show anything.
- **Fix:** wire the challenge entry points to `record`/`claim`, or remove the feature from the target so it does
  not masquerade as shipping.

### F15. FSRS re-initialises every failure of a not-yet-successful card, erasing lapses
- **Where:** [`FsrsScheduler.swift:139-144`](TajikDictionary/Domain/FsrsScheduler.swift#L139-L144)
- **Code:** `if current.reps == 0 { s = initStability(rating); d = initDifficulty(rating); reps = rating == .again ? 0 : 1; lapses = rating == .again ? 1 : 0 … }`
- **Why:** `again` on a new card keeps `reps == 0`, so the **next** failure re-enters the initialisation branch:
  stability is reset to `0.4872`, difficulty to `5.1618`, and `lapses` is overwritten with `1`. The
  `nextForgetStability` path is unreachable while `reps == 0`. A word failed five times and then answered
  “good” ends up with `reps = 1, lapses = 0` — identical to a word never failed. Those are precisely the words
  the scheduler most needs to hold back.
- **Why the tests miss it:** the shared vectors exercise only `again → good`, never `again → again → good`.
- **Fix:** gate on “has ever been reviewed” (e.g. `lapses == 0 && lastReviewedAt == nil`), not `reps == 0`, and
  never reset `lapses` on success.

### F16. RU/EN senses are grouped by list position, so mismatched meanings are shown as one “sense”
- **Where:** [`EntryDetailView.swift:161-172`](TajikDictionary/Features/Detail/EntryDetailView.swift#L161-L172)
  (rendered at [`330-349`](TajikDictionary/Features/Detail/EntryDetailView.swift#L330-L349))
- **Code:** `let groupedByPos = Dictionary(grouping: allTranslations, by: \.position)` → `Sense N` per position
- **Why:** `ru` and `en` translation lists are independent `;`-lists, so position *i* does not identify the same
  meaning in both languages. Measured on the shipped DB: **10,029 of 18,649 Tajik entries (53.8 %)** have a
  different number of senses across partner languages. Example `рафтан` (id 47): 3 English senses but 4 Russian
  (`to go / to leave / to depart` vs `идти / уходить / ехать / пойти`) — so “Sense 3” forces `to depart` and
  `ехать` together, and “Sense 4” is a Russian-only bucket presented as a sense of the word.
- **Impact:** users are taught the wrong equivalence; the trilingual promise of the app breaks on the detail page.
- **Fix:** group by language (`RUSSIAN` / `ENGLISH` / `UZBEK` sections, partner first) until the build pipeline
  emits aligned sense IDs.

---

# P2 — behavioural and logic defects

### F17. Notification `cadence` is ignored
[`AmbientNotificationManager.swift:84`](TajikDictionary/Core/Ambient/AmbientNotificationManager.swift#L84):
the trigger is built from `hour`/`minute` only with `repeats: true`, so it fires **daily** regardless of
`cadence`. The parameter is used only as `userInfo["cadenceIntervalDays"]` (line 81). `NotificationCadence.everyTwoDays/.weeklySummary`
therefore do nothing, and the adaptive downgrade `ZeroWillpowerEngine.nextNotificationCadence`
([`281`](TajikDictionary/Domain/ZeroWillpowerEngine.swift#L281)) has no caller. Fix: encode the cadence in the
trigger (weekday/day components or a rolling set of one-shot requests).

### F18. The daily micro-lesson is the same word forever
[`AmbientNotificationManager.swift:58-86`](TajikDictionary/Core/Ambient/AmbientNotificationManager.swift#L58-L86):
`candidates.first` is fetched once at scheduling time and baked into a repeating request. Nothing re-schedules
it (the `.task` in [`TajikDictionaryApp.swift:120`](TajikDictionary/App/TajikDictionaryApp.swift#L120) only runs
when a setting changes), so the learner gets one headword every day indefinitely — and tapping “I know ✓”
re-grades that same card each time. Fix: schedule distinct one-shot requests from the candidate list, or
re-schedule on foreground.

### F19. Notification action handler builds a second `SettingsStore` and a second container
[`AmbientNotificationManager.swift:124-125`](TajikDictionary/Core/Ambient/AmbientNotificationManager.swift#L124-L125):
`let settings = SettingsStore()` opens another `ModelContainer` on the same store file while the app's
container is live, and the writes at 134–135 (`notificationCadence`, `ignoredNotificationCount`) only touch the
throwaway object — the running app's `@Observable` settings keep the old values. Fix: inject the app's live
store.

### F20. Notification delegate is installed after launch
[`AmbientNotificationManager.swift:40`](TajikDictionary/Core/Ambient/AmbientNotificationManager.swift#L40) is
reached only from a SwiftUI `.task` ([`TajikDictionaryApp.swift:107`](TajikDictionary/App/TajikDictionaryApp.swift#L107));
there is no `UIApplicationDelegateAdaptor` anywhere in the project. A cold launch *caused by* tapping a
notification action can therefore deliver `didReceive` before the delegate exists, so the action is dropped.
Fix: install it from an app delegate (or `@main` init).

### F21. `recordAmbientReview` never advances mastery
[`SettingsStore.swift:476-505`](TajikDictionary/Data/SettingsStore.swift#L476-L505): the update branch writes
`repetitions`, `intervalDays`, `nextReviewAt`, `stabilityDays`, `lapses`, `difficulty`, `vocabState`,
`recognition/productionReps` — but not `masteryStage` (and not `contextReps`/`listeningReps`). Notification and
listening reviews can never raise a word out of stage 0/1, unlike the game path
([`WordGameView.swift:1464`](TajikDictionary/Features/Study/WordGameView.swift#L1464)). Fix: apply the same
fields as the game/flashcard paths.

### F22. Interstitial pacing is consumed before the ad is known to have presented
[`AdsManager.swift:209-212`](TajikDictionary/Core/Ads/AdsManager.swift#L209-L212) resets `roundsSinceInterstitial`,
stamps `lastInterstitialAt`/`lastShownDayIndex` and increments `interstitialsShownToday` **before**
`ad.show(from:)`. If presentation fails, the user paid a 3-round credit, a 180-second cooldown and one of four
daily impressions for an ad they never saw. Fix: commit in the “will present” callback.

### F23. Banner gates on non-observed state
[`StickyBannerAd.swift:30-31`](TajikDictionary/Core/Ads/StickyBannerAd.swift#L30-L31) reads
`AdsAvailability.shared.isOnline` / `shouldTryAds`, but [`AdsAvailability`](TajikDictionary/Core/Ads/AdsAvailability.swift#L16)
is a plain `@MainActor` class, not `@Observable` — SwiftUI never invalidates the view when connectivity or the
circuit breaker changes. The banner stays collapsed until some unrelated observed value changes. Fix: make it
`@Observable` (or expose the state through `AdsManager`).

### F24. Release builds ship with ads disabled and Google's test app ID
[`AdConfig.swift:19-23`](TajikDictionary/Core/Ads/AdConfig.swift#L19-L23): production slots are empty, so
`isEnabled == false` in release — no ads. [`Config/TajikDictionary-Info.plist`](Config/TajikDictionary-Info.plist)
carries `GADApplicationIdentifier = ca-app-pub-3940256099942544~1458002511`, Google's **demo** app ID. Both are
documented TODOs, but shipping either is a release blocker (and ad-revenue features are dead code). The same
plist also lacks `NSUserTrackingUsageDescription`; harmless only because no ATT request exists (F13 shows
personalization is already mishandled).

### F25. Cross-mode suggestion only fires when *no* language intersects the mode
[`DictionaryRepository.swift:61-76`](TajikDictionary/Data/DictionaryRepository.swift#L61-L76): `suggestedMode`
is set only when `languages.isEmpty`. Typing a Russian word in **TJ ⇄ EN** yields candidates
`{tajik, russian}`; intersecting `{tg, en}` leaves `{tg}`, so the query is searched against Tajik and the user
sees “No results” instead of “Switch to TJ ⇄ RU”. Typing Uzbek in TJ ⇄ RU suggests **TJ ⇄ EN** (first mode whose
languages intersect) rather than a UZ mode. Fix: suggest when the *detected* language is not the mode's base,
and rank candidates by base-language match.

### F26. Latin-script Tajik search exists in the game but not in the dictionary
`TajikTransliterator.fromLatin` / `looksLatin` exist and are used by `checkTypedAnswer`
([`WordGameEngine.swift:1105`](TajikDictionary/Domain/WordGameEngine.swift#L1105)), but
`DictionaryRepository.search` never tries them: typing `salom`, `khona`, `dūst` in TJ ⇄ EN/RU finds nothing
(`LanguageDetector` classifies any ASCII input as English, then intersects with the mode). This is a
cross-platform parity gap (Android has `TRANSLIT` matches) and a real usability gap for users without a Tajik
keyboard, which the on-screen letter bar only partly mitigates. Fix: attempt `searchKey(fromLatin(query))` when
the query is pure Latin and the mode contains Tajik.

### F27. Special-character bar appends instead of inserting at the caret
[`SearchView.swift:89-95`](TajikDictionary/Features/Search/SearchView.swift#L89-L95): `query += letter`.
With the caret mid-word (normal when fixing one letter), `қ` after `ки` in `китоб` becomes `китобқ`. Same
pattern in [`PlacementTestView.swift:222`](TajikDictionary/Features/Study/PlacementTestView.swift#L222) and
[`WordGameView.swift:629-631`](TajikDictionary/Features/Study/WordGameView.swift#L629-L631). Fix: insert into
the current selection.

### F28. In-flight search results can overwrite newer ones
[`SearchView.swift:473-486`](TajikDictionary/Features/Search/SearchView.swift#L473-L486) cancels only the 150 ms
debounce task; once `repository.search` is running, cancellation is a no-op while
[`SearchViewModel.swift:49-53`](TajikDictionary/Features/Search/SearchViewModel.swift#L49-L53) assigns
`outcome` unconditionally. An older query that resolves later replaces the newer query's results. Fix: token
per keystroke and drop stale outcomes. (Related dead code: `SearchViewModel.scheduleSearch` is a no-op because
`currentMode` is only supplied by `onModeChanged`; the view duplicates the debounce logic.)

### F29. Family-board stats use hardcoded, now-wrong lexicon totals
[`SettingsStore.swift:1255-1291`](TajikDictionary/Data/SettingsStore.swift#L1255-L1291) passes
`lexiconStats: .fallback`, and [`WordGameEngine.swift:71-77`](TajikDictionary/Domain/WordGameEngine.swift#L71-L77)
hardcodes `18,447 / 307 / 1,534 / 4,555 / 12,051`. The shipped DB has **18,649 / 300 / 676 / 4,357 / 13,316**
(173 of those below `frequency 40`). The “Everyday” denominator is 2.3× too large, so every profile's
`ProfileStatsSnapshot.knownWordsCount` and tier progress on the Family board are wrong. Fix: query
`repository.lexiconStats()` (the game/detail screens already do).

### F30. “Known words” are credited to tiers top-down; the last tier is mislabelled
[`WordGameEngine.swift:1490-1503`](TajikDictionary/Domain/WordGameEngine.swift#L1490-L1503): the estimated
vocabulary is allocated `t90 → t80 → t70 → t40` until it runs out, rather than counting words per tier actually
learned. A user who only studies `adjectives` still shows “Core Survival 100 %”, and the bottom bucket is
labelled “Advanced (40–69)” although it includes every entry with `frequency < 40` (173 rows, minimum 22).
Fix: compute per-tier counts from `FlashcardProgress` + entry frequency.

### F31. Partial `settings` block silently resets study mode, goal and placement
[`FavoritesBackup.swift:141-160`](TajikDictionary/Data/User/FavoritesBackup.swift#L141-L160) and
[`272`](TajikDictionary/Data/User/FavoritesBackup.swift#L272):
`(try? c.decode(ProfileSettingsBackup.self, forKey: .settings)) ?? ProfileSettingsBackup(...)`. Swift's
synthesized decoder calls `decode` for non-optionals — property defaults are **not** used for absent keys — so a
`settings` object missing any field fails as a whole and falls back to defaults. `upsertImportedProfile` then
writes those defaults over the live profile ([`SettingsStore.swift:1009-1018`](TajikDictionary/Data/SettingsStore.swift#L1009-L1018)):
importing an old/partial backup silently flips TJ ⇄ RU → TJ ⇄ EN, resets the daily goal and drops placement.
The repo's own fixture uses `"settings": {"dailyGoal": 10}`. Fix: tolerant `init(from:)` with `decodeIfPresent`.

### F32. One malformed daily log drops the entire array
[`FavoritesBackup.swift:274-281`](TajikDictionary/Data/User/FavoritesBackup.swift#L274-L281):
`(try? c.decode([DailyLogRecord].self, …)) ?? []`. `DailyLogRecord` (109-117) has seven non-optional fields and
no tolerant decoder; `studySeconds`/`correctReviews` are recent additions. One element missing one key makes the
whole array throw, and `try?` turns it into `[]` — the user's complete streak/XP/study-time history silently
vanishes while the import reports success. Same shape for `favorites`/`flashcards`. Fix: element-wise tolerant
decoding.

### F33. Suspension state and six FSRS fields are not round-tripped
[`FavoritesBackup.swift:20-39`](TajikDictionary/Data/User/FavoritesBackup.swift#L20-L39): `FlashcardRecord` has
no `isSuspended`, and
[`encodeFull` (403-419)](TajikDictionary/Data/User/FavoritesBackup.swift#L403-L419) omits `difficulty`,
`vocabState`, `recognitionReps`, `productionReps`, `contextReps`, `listeningReps`. After export→import a paused
word comes back with `vocabState == "SUSPENDED"` but `isSuspended == false` — the scheduler treats it as
suspended while My Words offers “Pause” and un-suspends it. The legacy path also resets difficulty to 5.0 and
all skill counters to 0, undoing the “Known” gate. Fix: add `isSuspended`, pass all fields, and infer
`isSuspended` from `vocabState` when absent.

### F34. Backup format/version is never validated
[`FavoritesBackup.swift:9-10`](TajikDictionary/Data/User/FavoritesBackup.swift#L9-L10) declares
`profileBackupFormat` / `profileBackupVersion`, but
[`decodeProfiles` (331)](TajikDictionary/Data/User/FavoritesBackup.swift#L331) and `decodeFull` (471) never
compare them. Any JSON carrying `profiles` is imported as v1, and
[`encodeRecords` (449)](TajikDictionary/Data/User/FavoritesBackup.swift#L449) writes `version: 1` while
`currentVersion` is 2. Fix: reject incompatible format/version explicitly; write `currentVersion`.

### F35. Favorites are merged by raw `entryId`
[`SettingsStore.swift:1300-1322`](TajikDictionary/Data/SettingsStore.swift#L1300-L1322): import looks up an
existing `FavoriteItem` by `entryId` only. Entry IDs are renumbered by dictionary rebuilds (the repo's own audit
records 61,624 keys renumbered), so importing a backup from an older data version merges word A's metadata onto
whatever word now owns that ID, until a later re-link fixes it. Fix: resolve by `(lang, headword)`/`searchKey`
(and preview for homographs) before merging.

### F36. Explorer/Habit quests are unclaimable without a ranked sprint
[`WeeklyChallengeStore.swift:73`](TajikDictionary/Data/User/WeeklyChallengeStore.swift#L73):
`guard let record = current(…) else { return false }`, but a record is only created by `record` (line 44). A
learner who explores topics or practices daily but never plays a sprint can never claim those two quests (nor
the Steady-Habit shield). Fix: create the week record on demand in `claim`.

### F37. Claim/record report success after a swallowed save failure
[`WeeklyChallengeStore.swift:62`](TajikDictionary/Data/User/WeeklyChallengeStore.swift#L62),
[`86`](TajikDictionary/Data/User/WeeklyChallengeStore.swift#L86),
[`171`](TajikDictionary/Data/User/WeeklyChallengeStore.swift#L171): `try? context.save(); return true`. The
once-per-week flag *is* the idempotency guard, so a failed save lets the caller hand out the reward while the
flag remains `false` — claimable again after relaunch. Fix: check the save result, revert the flag on failure.

### F38. Imported weekly values are unvalidated and can disable attempts forever
[`FavoritesBackup.swift:211-226`](TajikDictionary/Data/User/FavoritesBackup.swift#L211-L226) copies `attempts`,
`bestScore`, `bestAccuracy` without range checks; `UserModels.swift:180` claims “clamped to 0…3” but nothing
clamps. An `attempts: 9` makes `record.attempts < maxRankedAttempts` false forever (no score can ever be set
again); a `bestScore: 99999` reaches the family board. The challenge-code decoder *does* validate
([`WeeklyChallengeEngine.swift:841-842`](TajikDictionary/Domain/WeeklyChallengeEngine.swift#L841-L842)), so the
trust boundary is inconsistent. Fix: clamp/validate on import.

### F39. The widget's weekly-goal ring cannot work — no App Group entitlement exists
[`SettingsStore.swift:362-366`](TajikDictionary/Data/SettingsStore.swift#L362-L366) writes
`widget_weekly_completed` into `UserDefaults(suiteName: "group.com.shohlabs.langlearn")`, and
[`WordOfTheDayWidget.swift:20-43`](TajikDictionaryWidget/WordOfTheDayWidget.swift#L20-L43) reads it. There is
**no `.entitlements` file anywhere and no `CODE_SIGN_ENTITLEMENTS` in the project**, so the app and the extension
do not share that suite; the `?? .standard` fallback on either side writes to its own container. The accessory
ring therefore always shows `0 / 3`. Fix: add the App Group capability + entitlement to both targets (and the
`com.apple.security.application-groups` key).

### F40. Switching to a child profile leaves the selected tab pointing at a removed tab
[`TajikDictionaryApp.swift:46-102`](TajikDictionary/App/TajikDictionaryApp.swift#L46-L102) removes the Today and
You tabs for child profiles, but `selectedTab` stays `.you`/`.today` (the switcher is opened *from* YouView,
`YouView.swift:370`). `applyAdaptiveDefaultTab` cannot correct it because `defaultTabApplied` is already `true`
([`233-247`](TajikDictionary/App/TajikDictionaryApp.swift#L233-L247)). The TabView is left with a selection that
matches no child. Fix: reset `selectedTab` when the active profile's kind changes.

### F41. Round coin grant uses a 15-second bucket as its idempotency key
[`WordGameView.swift:1547-1548`](TajikDictionary/Features/Study/WordGameView.swift#L1547-L1548):
`"round_\(key)_\(Int(Date().timeIntervalSince1970 / 15))"`. Two rounds finished within the same 15-second window
grant the 5 coins once (second silently rejected); a repeat completion after 15 seconds grants them again. Fix:
key on a per-round UUID (or round ordinal per day).

### F42. `lookupCount` increments on navigation, not per real lookup
[`EntryDetailView.swift:65-73`](TajikDictionary/Features/Detail/EntryDetailView.swift#L65-L73) runs
`recordHistory` from `.task`, and
[`679-690`](TajikDictionary/Features/Detail/EntryDetailView.swift#L679-L690) does `lookupCount += 1`. Pushing a
related word and coming back re-runs the parent's task, so browsing inflates counts. `MyWordsView` renders “N×”
badges and Today's auto-capture uses `lookupCount >= 2`, so features trigger from navigation rather than
interest. Fix: record once per presented entry id.

### F43. My Words “Study” always launches the Saved deck
[`MyWordsView.swift:171-182`](TajikDictionary/Features/MyWords/MyWordsView.swift#L171-L182): the toolbar button
appears when favorites/cards exist but the cover is always `WordGameView(source: .saved)`. With the
“Learning”/“Known” filter active and no favorites, tapping Study opens a screen that immediately says “Nothing
to practice yet”. Fix: derive the source from `filter`.

### F44. Today's practice size and suggested words are computed and then discarded
[`TajikDictionaryApp.swift:49-56`](TajikDictionary/App/TajikDictionaryApp.swift#L49-L56) +
[`185-190`](TajikDictionary/App/TajikDictionaryApp.swift#L185-L190): `onContinuePractice: { _, _ in … }` ignores
both arguments, and the cover uses `roundSize: comebackCardIds.isEmpty ? 5 : count`. The 1/5/10 segmented
picker and the “estimated 3 min · 10 cards” label have no effect, and the “looked up N words recently”
suggestions ([`TodayView.swift:44-52`](TajikDictionary/Features/Today/TodayView.swift#L44-L52)) are never passed
as priorities. Fix: thread the selected size and ids through.

### F45. Pause/resume re-records the same listening card
[`ListeningSessionView.swift:110`](TajikDictionary/Features/Study/ListeningSessionView.swift#L110):
`.task(id: "\(currentIndex)_\(isPlaying)_\(slowMode)")` restarts from the top when `isPlaying` or `slowMode`
flips, so pause after the meaning appears and resume → the same word is re-reviewed (+1 review, +8 XP, another
FSRS update). Fix: track recorded ids or record in the advance step only.

### F46. ~20 user-facing strings are missing from the catalog
The catalog itself is healthy (522 keys, all four languages, correct `%@` format entries). But these are passed
as bare `Text`/`Section`/`Button` literals **and** absent from `Localizable.xcstrings`, so Russian/Tajik/Uzbek
users see English:
- [`WalletAndReferralViews.swift`](TajikDictionary/Features/Wallet/WalletAndReferralViews.swift#L34-L126):
  `Section("Optional Coin Perks")`, `"Ad-Free unlocked!"`, `"Need 40 coins"`, `"24h Ad-Free Pass (40 coins)"`,
  `"Recent activity"`, `"Finish a practice round or invite a learner to see coin activity."`,
  `"Have a friend's invite code?"`, `"Plans"`, `"Free forever: 100% offline dictionary & unlimited SRS"`.
- [`YouView.swift`](TajikDictionary/Features/You/YouView.swift#L91-L166): `Section("Skills & Real-World Progress")`,
  `Section("Rewards & Plus")`, `Button("Backup Now")`, `"Restore"`, `"Tap Backup to generate"` — and
  `skillStat` takes a `String` ([`401-410`](TajikDictionary/Features/You/YouView.swift#L401-L410)), so
  “Recognition / Context / Production” can never localize.
- [`AiExplainSheet.swift`](TajikDictionary/Features/AI/AiExplainSheet.swift#L116-L173): `"Go"`, `"Action"`,
  `"Thinking with dictionary facts…"`, `"Report issue"`.
- [`ListeningSessionView.swift:48`](TajikDictionary/Features/Study/ListeningSessionView.swift#L48)
  `"Think for 3 seconds…"`, [`SharedComponents.swift:286`](TajikDictionary/Components/SharedComponents.swift#L286)
  `"Try again"`, [`MyWordsView.swift:143-148`](TajikDictionary/Features/MyWords/MyWordsView.swift#L143-L148)
  `"Resume"/"Pause"` (badges/actions built from `String` values).
Fix: wrap in `AppLanguage.localized` and add catalog entries; make helpers take localized strings.

---

# P3 — robustness, dead code, polish

### F47. `editDistance` traps on an empty operand
[`WordStemmer.swift:102-105`](TajikDictionary/Core/Text/WordStemmer.swift#L102-L105): `for i in 1...aChars.count`
/ `for j in 1...bChars.count`. When one side is empty and the length delta is within `maxDistance`,
`1...0` traps (`Range requires lowerBound <= upperBound`). Currently unreachable from `search` (query is
guarded and `search_key` is never empty), but it is a one-line latch. Fix: early-return `bChars.count` /
`aChars.count`.

### F48. Locale-sensitive date parsing can zero the weekly habit and streak
[`ZeroWillpowerEngine.swift:115-121`](TajikDictionary/Domain/ZeroWillpowerEngine.swift#L115-L121) parses
stored `yyyy-MM-dd` keys with a `DateFormatter` that has **no `locale`** and a Gregorian calendar. In locales
using non-ASCII digits (Arabic-Indic, Persian) `date(from:)` fails for every key → `completedDaysThisWeek = 0`,
`weeklyStreakWeeks = 0`, and `buildComebackPlan` returns `nil`, so the comeback card never appears. Fix:
`en_US_POSIX` (or parse with `split`/`Int`, as `WeeklyChallengeEngine` already does).
Same root cause in `computeSummary`'s `DateFormatter` for longest streak
([`WordGameEngine.swift:1434-1438`](TajikDictionary/Domain/WordGameEngine.swift#L1434-L1438)).

### F49. `activeDayKeys` is computed and thrown away
[`ZeroWillpowerEngine.swift:123`](TajikDictionary/Domain/ZeroWillpowerEngine.swift#L123) builds the set and
[`155`](TajikDictionary/Domain/ZeroWillpowerEngine.swift#L155) does `_ = activeDayKeys`. Dead work in a hot
path, and a sign the day-counting logic was refactored without cleanup.

### F50. Spotlight index is never pruned and stale IDs open the wrong word
[`SpotlightIndexer.swift:10-26`](TajikDictionary/Data/SpotlightIndexer.swift#L10-L26) only ever indexes; there is
no `deleteSearchableItems` and identifiers embed mutable entry ids. Re-indexing happens once per launch, top
250, while re-link rewrites ids on data-version change (F10) — a pre-update Spotlight hit deep-links to a
different word. The doc comment also promises favorites are indexed, but only `spotlightEntries(...)` is called
([`TajikDictionaryApp.swift:157-161`](TajikDictionary/App/TajikDictionaryApp.swift#L157-L161)). Fix: delete the
domain before re-indexing, re-index on version change, and key by a stable headword hash.

### F51. Word-image map resolves normalization collisions nondeterministically
[`WordImageCatalog.swift:33-40`](TajikDictionary/Data/WordImageCatalog.swift#L33-L40): iteration over a
`Dictionary` with `out[nk] = nv` — Swift dictionary order is hash-seeded, so two manifest keys that normalize to
the same string (e.g. `Об`/`об`) produce a different illustration between launches. `Manifest.version` is decoded
and never checked, and `dailyHeadword(for:)` (59-66) has no callers (a second, dead implementation of the daily
word). Fix: sort keys and assert on collisions; validate `version`; delete the dead function.

### F52. `localized()` reads bundle and locale under two separate locks
[`AppLanguage.swift:100`](TajikDictionary/Core/Text/AppLanguage.swift#L100) evaluates `currentBundle` and
`currentLocale` in separate acquisitions, so a `current =` assignment between them yields a string from one
language formatted with another's locale. Every view body calls this during a language switch. Fix: one
snapshot read under a single lock.

### F53. Word of the Day is cached for the process lifetime
[`SearchViewModel.swift:22-25`](TajikDictionary/Features/Search/SearchViewModel.swift#L22-L25) returns the cached
entry forever, and [`SearchView.swift:120-125`](TajikDictionary/Features/Search/SearchView.swift#L120-L125) only
refreshes when the model is first created. Leaving the app open overnight keeps yesterday's card, and it can
disagree with the Today tab (which refetches). Fix: key the cache by day (and data version).

### F54. Trial reminder is scheduled for every subscription and only once
[`StoreKitManager.swift:134`](TajikDictionary/Core/Billing/StoreKitManager.swift#L134) gates on
`productId.isSubscription` and `trialStartEpoch == 0` — nothing checks whether the product actually has an
introductory offer, and the message is hard-coded “Your free trial renews in 2 days”
([`AmbientNotificationManager.swift:102`](TajikDictionary/Core/Ambient/AmbientNotificationManager.swift#L102))
against a fixed 7-day/2-day lead. A yearly buyer gets a false trial notice; a re-subscriber gets none. Fix: gate
on `product.subscription?.introductoryOffer` and the verified transaction's `expirationDate`.

### F55. Deep-link query is encoded with the wrong character set
[`ZabonomuzShortcuts.swift:13`](TajikDictionary/Core/Shortcuts/ZabonomuzShortcuts.swift#L13) uses
`.urlQueryAllowed`, which permits `&`, `=`, `+` inside a *value*. `q=a&b` is parsed as `q=a`, silently
searching a truncated term. Fix: `URLComponents` + `URLQueryItem` (or a stricter allowed set).

### F56. App Intent deep link is posted before any observer exists on cold launch
[`ZabonomuzShortcuts.swift:15`](TajikDictionary/Core/Shortcuts/ZabonomuzShortcuts.swift#L15) posts to
`NotificationCenter`, which does not buffer. Both intents set `openAppWhenRun = true`, so from a terminated app
`perform()` runs before the root view's `.onReceive` subscribes
([`TajikDictionaryApp.swift:171`](TajikDictionary/App/TajikDictionaryApp.swift#L171)) and the URL is lost. Fix:
persist a pending URL (or open the scheme) and consume it when the root view appears.

### F57. Remote config is fetched, decoded, and discarded
[`SupabaseSyncClient.swift:52-89`](TajikDictionary/Core/Cloud/SupabaseSyncClient.swift#L52-L89) decodes four
economy fields; the only call site is `_ = await …fetchRemoteConfig()`
([`TajikDictionaryApp.swift:116`](TajikDictionary/App/TajikDictionaryApp.swift#L116)) and nothing reads the
struct. Ad pressure and new-user grace remain compile-time constants. Fix: inject the config into
`AdsManager`/`InterstitialPacing`, or delete the dead pipeline.

### F58. The widget's word of the day disagrees with the app's
[`WordOfTheDayWidget.swift:68-126`](TajikDictionaryWidget/WordOfTheDayWidget.swift#L68-L126) picks by id offset
over `frequency >= 50`; the app prefers an illustrated-pool word first
([`DictionaryRepository.swift:654-690`](TajikDictionary/Data/DictionaryRepository.swift#L654-L690)). The Home
Screen card and the in-app card can show different words on the same day. Fix: share one deterministic selector
(or persist the chosen id for the day).

### F59. Accuracy displays 100 % for a user with zero reviews
[`WordGameEngine.swift:1457`](TajikDictionary/Domain/WordGameEngine.swift#L1457):
`totalReviews > 0 ? … : 100`. A brand-new profile is shown “100 % accuracy”. Fix: return `nil`/`—` and render a
placeholder.

### F60. Estimated vocabulary double-counts the baseline
[`WordGameEngine.swift:1353`](TajikDictionary/Domain/WordGameEngine.swift#L1353):
`level.baselineKnownWords + knownIds.count`, where the baseline is already documented as the level's expected
known-word count. A B2 result reports `3200 + 12`. Fix: use the baseline alone (optionally refined by accuracy).

### F61. “Listen” is an enabled no-op when the language has no voice
[`EntryDetailView.swift:103-112`](TajikDictionary/Features/Detail/EntryDetailView.swift#L103-L112) always renders
the bottom “Listen” button, but the action is `if canSpeak { … }` with no `else`. Tajik has no `tg-TJ` voice
([`Language.swift:30-37`](TajikDictionary/Domain/Language.swift#L30-L37)), so every Tajik entry shows a tappable
button that does nothing (the hero copy at 227-238 correctly hides itself). Fix: hide/disable with a reason.

### F62. Icon-only controls lack labels and 44 pt targets
[`ListeningSessionView.swift:65-87`](TajikDictionary/Features/Study/ListeningSessionView.swift#L65-L87) (bare
`Image` transport controls, no frame), [`QuickLookupSheetView.swift:30-37`](TajikDictionary/Features/QuickLookup/QuickLookupSheetView.swift#L30-L37),
[`ReaderView.swift:207-213`](TajikDictionary/Features/Reader/ReaderView.swift#L207-L213),
[`EntryDetailView.swift:445-453`](TajikDictionary/Features/Detail/EntryDetailView.swift#L445-L453) and
[`614-623`](TajikDictionary/Features/Detail/EntryDetailView.swift#L614-L623). VoiceOver announces unnamed
buttons and the transport glyphs are hard to hit. Fix: `.accessibilityLabel` + minimum hit area.

### F63. Dead code that hides unfinished features
- [`FlashcardScheduler.swift`](TajikDictionary/Domain/FlashcardScheduler.swift#L16-L45) (SM-2) and `ReviewRating`
  are used only by tests; the app schedules with FSRS. Two competing SRS models remain in the target, and
  `evaluateClassicFlashcard` continues to write `masteryStage` from the legacy model while intervals come from
  FSRS — a maintenance trap for anyone touching scheduling.
- [`ProgressiveHintTier.coinCost`](TajikDictionary/Domain/ZeroWillpowerEngine.swift#L42) is never read, so the
  “paid” hint tiers are free ([`WordGameView.swift:653-681`](TajikDictionary/Features/Study/WordGameView.swift#L653-L681)).
- [`BrandConfig.appShareURL`](TajikDictionary/Core/BrandConfig.swift#L9) is unused while shares hardcode other
  URLs ([`ShareCard.swift:8`](TajikDictionary/Features/Share/ShareCard.swift#L8),
  [`WalletAndReferralViews.swift:110`](TajikDictionary/Features/Wallet/WalletAndReferralViews.swift#L110)), so
  the “single source of truth” comment is false.
- [`FavoritesView.swift`](TajikDictionary/Features/Favorites/FavoritesView.swift#L4) is referenced nowhere (the
  Saved tab is `MyWordsView`), so its star-to-remove row and Practice toolbar are unreachable.
- `BooleanAlias` in [`ZeroWillpowerEngine.swift:284/297`](TajikDictionary/Domain/ZeroWillpowerEngine.swift#L284)
  is an Android port leftover in a public signature.

### F64. Export/import counts describe only the active profile
[`SettingsView.swift:240`](TajikDictionary/Features/Settings/SettingsView.swift#L240) and
[`258`](TajikDictionary/Features/Settings/SettingsView.swift#L258) report
`favorites.count + flashcards.count` (active profile only) after exporting/importing **all** profiles, so the
toast undercounts by up to 3×.

---

# Verified, not bugs (avoid false positives)

These were reported previously or look suspicious, and are actually correct in the current tree:

1. **`TajikTransliterator.looksLatin` / `fromLatin` exist** (lines 85–112) and `WordGameEngine` uses them —
   the earlier “P0 compile blocker” is fixed.
2. **Localization catalog is complete for `AppLanguage.localized` calls**: 522 keys, `en`/`ru`/`tg`/`uz` all
   populated, and the interpolated strings resolve to real `%@` entries (`No Results for "%@"`,
   `Phrases with “%@”`, `%lld s`, …). Only bare literals (F46) are missing.
3. **`SQLiteDatabase` statement lifetime is sound**: `defer { sqlite3_finalize }`, `SQLITE_TRANSIENT` bindings,
   NULL handled explicitly, connection closed in `deinit`. `SQLITE_OPEN_NOMUTEX` is safe while it stays inside
   the repository actor.
4. **FSRS math matches the shared vectors**; `nextForgetStability` receives pre-update difficulty. The defect is
   the `reps == 0` gate (F15), not the formulas.
5. **The widget does bundle `dictionary.sqlite`** (explicit build file in its Resources phase) and both URL
   schemes are registered in `Config/TajikDictionary-Info.plist`.
6. **Data normalization is consistent**: every `search_key` is lowercase/ASCII-folded, no dangling translation
   or example rows, `(lang, learn_rank_*)` pairs are unique, `word_count` matches spaces, and Uzbek `oʻ/gʻ`
   are folded to `o`/`g` in `search_key`. No duplicate-`entryId` crash risk in the SwiftData stores
   (`@Attribute(.unique)` is present on every keyed model).

---

# Cross-cutting themes and recommended order

1. **Restore a build, then a green test run.** F1–F4 are the gate; nothing else can be validated until then.
   The three undefined symbols look like an interrupted refactor (Reader deck, My Words delete, image catalog),
   so check `git log -p` for the last commits touching those files.
2. **Data safety before features.** F5 (crash), F11 (cross-profile store), F8 (cloud overwrite), F10 (bad
   relink), F31–F35 (backup round-trip) all destroy or corrupt learner state. F31/F32 are especially nasty
   because they are silent and one-way.
3. **Fix the learning signal.** F9 (listening fabricates progress), F15 (FSRS lapses), F21 (ambient reviews
   never mature), F29/F30 (wrong denominators and tier attribution) together mean the app's headline numbers —
   streak, accuracy, known words, CEFR — are not trustworthy.
4. **Then monetization/compliance.** F6/F7 (StoreKit) and F13/F17–F20 (consent + notifications) before release
   ads are enabled; F24 is the release switch.
5. **Decide the fate of Weekly Challenges (F14).** Half a feature is worse than none: either surface it or
   remove the store/engine/models so the Family board stops showing a permanent zero.
6. **Localization pass (F46, F62).** The catalog is good; the remaining gap is mechanical (bare literals and
   `String`-typed helper parameters), and it affects the Russian/Tajik audiences that dominate this app.
