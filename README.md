# Jahon for iOS

An offline dictionary and language learning app built with Swift 6, SwiftUI, SQLite and SwiftData.

## Key Features
* **100% Offline SQLite3 Lexicon:** Instant prefix & exact-match search with zero internet required.
* **Five bidirectional pairs** support Tajik–Russian, Tajik–English, Uzbek–Russian, Uzbek–English and Russian–English. Type in either language of the active pair.
* **Tajik Keyboard Folding:** Typing `хурдан` on a Russian keyboard finds `хӯрдан` (`ғ→г`, `қ→к`, `ҳ→х`, `ҷ→ч`, `ӣ→и`, `ӯ→у`).
* **On-Screen Tajik Letter Bar:** One-tap `ғ ӣ қ ӯ ҳ ҷ` buttons right under the search bar.
* **Cross-Mode Detection:** Typing English while in `TJK ⇄ RUS` offers a one-tap switch to `TJK ⇄ ENG`.
* **Entry Detail:** Tappable cross-linked translations, usage notes, trilingual examples, Copy, Share, Favorite, and offline Russian/English `AVSpeechSynthesizer` pronunciation (`0.75×` / `1.0×` speed + adjustable word font size).
* **Smart Fallback Search & Topics:** Morphological stem hints (`ме-`, `на-`, `би-`, `-ҳо`, `-он`, `-ам/-ат/-аш`), bounded edit-distance typo matching, and browsable topic categories.
* **Offline study** includes FSRS vocabulary review, saved words, topic practice and grammar lessons.
* **Saved & History + Backup:** Stored in SwiftData separately from the read-only `dictionary.sqlite` bundle, with cross-platform JSON export/import.
* **WidgetKit & CoreSpotlight:** Offline Word of the Day Home Screen widget (`tajikdictionary://entry/<id>`) and `CoreSpotlight` indexing of top dictionary entries.

## Cloning & Shared Dictionary Database
Clone with submodules so `shared/dist/dictionary.sqlite` is present:

```bash
git clone --recurse-submodules https://github.com/shohrukh-akhmatov/tajikdictionaryios.git
```

The CSVs, deterministic SQLite builder, spec, and pre-built `dist/dictionary.sqlite` live in the single shared repository (`tajikdictionary-data`) mounted at `shared/`. After updating `tajikdictionary-data`, bump this repo with:

```bash
./tools/bump_data.sh
```

## Docs
* [Product vision and feature specification](shared/spec/PRODUCT_VISION_AND_FEATURE_SPEC.md) and [iOS review of the 25 core checks](docs/CORE_REVIEW.md)
* [`docs/DATA_AND_SEARCH.md`](docs/DATA_AND_SEARCH.md) — SQLite schema, normalization spec, and search queries
* [`docs/FEATURES_AND_UI.md`](docs/FEATURES_AND_UI.md) — UI wireframes, color palette, and feature matrix
* [`docs/ROADMAP.md`](docs/ROADMAP.md) — Detailed multi-phase roadmap

## Build & Test

On a fresh Apple Silicon checkout, initialize the submodule and build the local Harper grammar library with Xcode and Rust installed. The script uses the shared Cargo lockfile and builds arm64 device and simulator slices. It leaves an existing XCFramework untouched.

```bash
git submodule update --init --recursive
rustup target add aarch64-apple-ios-sim aarch64-apple-ios
./tools/build_harper_ios.sh
```

Run the suite with an installed simulator.

```bash
xcodebuild -project TajikDictionary.xcodeproj -scheme TajikDictionary \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro' test
```
