# Development Roadmap (Tajik–Russian–English Offline Dictionary)

> Shared product roadmap for both native apps (`tajikdictionaryandroid` and `tajikdictionaryios`).

> [!IMPORTANT]
> **Historical Baseline Note:** Phases 0–3.7 below record the completed v1.x foundation. All active v2.2 Four-Strand Fluency specifications (`§35–§43`) and implementation workstreams (`WS-0` through `WS-13`) live in [`shared/spec/PRODUCT_VISION_AND_FEATURE_SPEC.md`](../shared/spec/PRODUCT_VISION_AND_FEATURE_SPEC.md), [`shared/spec/ACTIVE_ROADMAP.md`](../shared/spec/ACTIVE_ROADMAP.md), and `tajikdictionary-data/spec/ENGAGEMENT_DUELS_SHARING_AND_TRAINING_POLICY.md`.
>
> **19 December 2026 Policy Updates:** Zero-Currency (**Coins retired**; all 3 hints free with `.hard` FSRS; referrals grant **`7 + 7 Days Ad-Free / Plus`**; local 24h Ad-Free on weekly/`50`-item milestones) · **Plus-Only Cloud Sync** (free manual JSON export/import kept) · **`5 → 50`/day progressive training ramp** · **All-in Firebase target** (compact RTDB `/last` live duels + Champion Badges + Call-for-Challenge + free FCM/Analytics, static CDN `remote_config`, R2 media).

## Phase 0 — Core Foundation & Seed Dictionary (MVP)
- [x] Shared CSV → SQLite build pipeline (`tools/build_dictionary.py`) with 200+ core seed entries
- [x] Cross-platform `TextNormalizer` (14 test vectors) and `LanguageDetector`
- [x] Bidirectional `TJK ⇄ RUS` / `TJK ⇄ ENG` modes with mixed-language inline search & `[TJ]`/`[RU]`/`[EN]` badges
- [x] On-screen Tajik quick-insert letter bar (`ғ ӣ қ ӯ ҳ ҷ`)
- [x] Entry Detail with grouped tappable translations, examples, Copy, Share, Favorite, and offline RU/EN TTS
- [x] Word of the Day (deterministic offline), Favorites, History (max 200), Settings, Light/Dark theme, `en`/`ru`/`tg` UI localization

## Phase 1 — Smart Search, Topics & 5k–10k Lexicon Readiness
- [x] CSV quality linter & statistics validator in `tools/build_dictionary.py --check` (duplicate detection, POS validation, sense formatting, coverage report)
- [x] **Tajik & Russian Stemming / Inflection Hints** (recognizes `ме-`, `на-`, `би-`, `-ҳо`, `-он`, `-ро`, `-ам/-ат/-аш` so searching `меравам` finds `рафтан`)
- [x] **Fuzzy / Typo Fallback** (edit-distance-1 + phonetic similarity when exact/prefix search returns no direct hits)
- [x] **Topic / Category Browser** (`greetings`, `food`, `family`, `home`, `nature`, `travel`, `health`, `education`, `verbs`, `numbers`, etc.)
- [x] Scale `data/source/dictionary.csv` to **5,000 → 10,000** curated Tajik entries with frequency rankings and examples (currently **8,041** Tajik / **29,893** total entries)

## Phase 2 — Learning & Study Tools
- [x] **Offline Flashcard Quiz (SM-2 Spaced Repetition)** powered by Saved words or Topic packs, with flip cards, streak tracking, and persistent study progress
- [x] **TTS Speed Toggle** (`0.75×` / `1.0×`) + **Entry Font Size** setting (`Small` / `Medium` / `Large`)
- [x] **Tajik Alphabet & Grammar Quick Reference** sheet (letters `ғ ӣ қ ӯ ҳ ҷ`, verb stem patterns, ezafe `-и`)
- [ ] Optional downloadable native Tajik audio pack (Opus/AAC) for top 2,000–3,000 words

## Phase 3 — OS Integrations & Power Features
- [x] **Home Screen Widget** showing Word of the Day (Android AppWidget / iOS WidgetKit)
- [x] **Favorites Export / Import (JSON)** so users can back up or transfer saved words across devices
- [x] **System Quick Lookup** polish (Android `ACTION_PROCESS_TEXT` live intent handling; iOS `CoreSpotlight` indexing / deep links)
- [ ] Offline Camera OCR Lookup (ML Kit on Android / VisionKit on iOS)

## Phase 3.5 — Family Profiles & Sharing (see [`FAMILY_PROFILES_ROADMAP.md`](FAMILY_PROFILES_ROADMAP.md))
- [x] Share cards for round results, placement level, streaks and achievements (iOS + Android) with app link + QR
- [x] Local multi-learner profiles on one device (up to 3 profiles per phone, one learning store per profile, no server), "Who's learning?" switcher
- [x] Kid mode (6-word rounds, choice & tiles only, ads disabled), local Family & Learners board on Learn page, cross-platform `ProfileBackup v1` + iCloud / Google Account Auto Backup
- [x] First-launch onboarding; simpler Learn screen with a separate Progress screen
- [ ] Daily reminder (local notifications), CI for both repos, GitHub Pages landing + privacy policy

## Phase 3.6 — Monetization (ads + GDPR consent)
- [x] Google UMP consent (GDPR/TCF) on launch, after onboarding; "Privacy settings" row in Settings where required
- [x] Waterfall on every slot: Yandex Mobile Ads 8.7.0 first, Google Mobile Ads (iOS 13.13 / Android next-gen SDK 1.3.1) when Yandex has no fill
- [x] Placements (same on both apps): pinned bottom banner on Dictionary / Learn / Saved / History (not Settings); separate banner unit on the word detail screen; interstitial at most every 3 finished game rounds and 3 min, only when leaving the game. No ads inside game rounds, flashcards, onboarding or the placement test
- [x] Debug builds use Yandex demo + Google test units; release builds keep ads off until every ID is filled in (iOS `AdConfig.swift`, Android `Config/AdUnits.properties`)
- [ ] Before release: real AdMob app IDs (iOS Info.plist `GADApplicationIdentifier`, Android manifest) + published GDPR message in AdMob, real Yandex and AdMob ad units, store privacy labels / Data safety form updated for advertising data
- [x] Kid mode turns ads off while a child profile is active: COPPA, Google Play Families policy, App Store Kids category rules

## Phase 3.7 — Weekly Challenges & Share Cards v2
- [x] **Deterministic zero-server Weekly Sprint:** ISO-8601 week key, 12-week theme rotation, 10 words (6 in Kid Mode) drawn by a SplitMix64 deck straight from the bundled `dictionary.sqlite`; no backend, no network, no accounts
- [x] **0–1000 scoring** with best-of-3 ranked attempts (after that it stays available as unranked practice) and Bronze / Silver / Gold / Diamond medals
- [x] **3 offline personal weekly quests:** Weekly Sprint (+100 XP + trophy), Word Explorer (+75 XP), Steady Habit (+75 XP + 1 Streak Shield), granted once per profile per week
- [x] **Challenge Code v1** (`TJ1-…`, Crockford base32 + CRC-16) embedded in a QR / deep link `tajikdictionary://c/<CODE>` and web link `https://shohrukh-akhmatov.github.io/tajikdictionary/?c=<CODE>`
- [x] Static zero-server landing page at `docs/challenge-landing/` that decodes a `?c=` Challenge Code fully client-side
- [x] Cross-platform parity: normative `shared/spec/WEEKLY_CHALLENGES.md` with `weekly_challenge_vectors.json` golden vectors, asserted by Android JUnit and iOS XCTest suites
- [ ] **Peer-to-peer weekly leaderboard** from local family profiles + imported friends (no accounts; no child names or sync in Kid Mode)
- [ ] **Share Cards v2:** 3 themes (Emerald Pride, Pamir Midnight, Navruz Sunrise), 4:5 feed + 9:16 story sizes, glass stat tiles, QR footer dock, Weekly / Word Spotlight / Podium card types
- [ ] Phase B (future): optional ultra-light online community league — cache-first, one weekly document, opt-in anonymous, off in Kid Mode

## Phase 4 — Store Release & OTA Lexicon Updates
- [ ] Over-the-air lightweight SQLite delta/manifest update check (keeping user data untouched in Room / SwiftData)
- [ ] Community word submission & correction pipeline
- [ ] Google Play, RuStore, and Apple App Store production releases
