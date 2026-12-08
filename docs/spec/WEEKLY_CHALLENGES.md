# Weekly Challenges v1 — Shared Cross-Platform Specification

Status: **normative**. Android (`tajikdictionaryandroid`) and iOS (`tajikdictionaryios`) must produce
bit-identical results for every algorithm in this document. `weekly_challenge_vectors.json` is the
golden-test evidence: both platforms have tests that read the same file and assert the exact values.

Everything is **pure, offline and deterministic**:

- no server, no network, no accounts, no clock-dependent deck content (only the week key depends on
  the local calendar date);
- no floating-point arithmetic in anything that feeds a persisted score or a challenge code;
- no locale-dependent number/string formatting;
- all 64-bit values are **unsigned 64-bit**, stored in Kotlin `Long` (two's complement bits) and
  Swift `UInt64`. Right shifts are **logical** (`ushr` / `>>` on `UInt64`).

Golden vectors: `shared/spec/weekly_challenge_vectors.json` (same file in both repositories).

---

## 1. Week keys

The challenge rotates on the **ISO-8601 week** (Monday 00:00 → Sunday 23:59, local device time).

Inputs are always a **local civil date** `(year, month, day)` obtained from the device calendar.
The week-number computation itself is timezone- and clock-independent.

Epoch: the Monday of ISO week `2026-W01` is **2025-12-29**.

```
weekIndex = (mondayOfDate - monday(2025-12-29)) / 7      // integer, can be negative for old dates
weekKey   = "<isoYear>-W<isoWeek:02>"                   // ASCII, e.g. "2026-W50"
```

`isoYear` / `isoWeek` are the standard ISO-8601 week-year and week-of-year of the date (Thursday
rule). `weekIndex` is the global index used inside Challenge Codes; it must be `>= 0` to encode a
code (12-bit field, so weeks after ~2104 are out of range).

Reference civil-date helpers (must be implemented identically; do **not** rely on platform
`Calendar`/`DateComponents` for week numbering, only for extracting local `(y, m, d)`):

```
daysFromCivil(y, m, d):                       # Howard Hinnant, days since 1970-01-01
    y -= (m <= 2) ? 1 : 0
    era = floorDiv(y, 400)                    # floor, not truncation
    yoe = y - era*400
    doy = (153*(m + (m > 2 ? -3 : 9)) + 2)/5 + d - 1
    doe = yoe*365 + yoe/4 - yoe/100 + doy
    return era*146097 + doe - 719468

civilFromDays(z):                             # inverse, for the Thursday of the week
    z += 719468
    era = floorDiv(z, 146097)
    doe = z - era*146097
    yoe = (doe - doe/1460 + doe/36524 - doe/146096)/365
    y = yoe + era*400
    doy = doe - (365*yoe + yoe/4 - yoe/100)
    mp = (5*doy + 2)/153
    d = doy - (153*mp + 2)/5 + 1
    m = mp + (mp < 10 ? 3 : -9)
    return (y + (m <= 2 ? 1 : 0), m, d)

weekInfo(y, m, d):
    ed       = daysFromCivil(y, m, d)
    monday0  = (ed + 3) mod 7                 # 0 = Monday … 6 = Sunday (1970-01-01 = Thursday)
    thursday = ed - monday0 + 3
    (iy, _, _) = civilFromDays(thursday)
    jan4      = daysFromCivil(iy, 1, 4)
    jan4wd    = (jan4 + 3) mod 7
    week1mon  = jan4 - jan4wd
    monday    = ed - monday0
    isoWeek   = (monday - week1Mon)/7 + 1
    weekIndex = (monday - daysFromCivil(2025,12,29))/7
    return (iy, isoWeek, weekIndex, monday)
```

`floorDiv` is mathematical floor (negative values round toward negative infinity). Python `//`,
Swift `Int` division truncates: implement `floorDiv(a,b) = (a >= 0) ? a/b : -((-a + b - 1)/b)`.

### 1.1 12-week rotating themes

```
themes = [
  "Core Survival Mix", "food", "verbs", "travel", "family", "home",
  "nature", "time", "animals", "body", "education", "adjectives"
]
themeIndex = floorMod(weekIndex, 12)
```

`Core Survival Mix` is the only theme with **no SQL topic filter** (§2.1). Every other theme value is
the literal `entries.topic` value in `dictionary.sqlite`.

---

## 2. Deterministic deck selection

### 2.1 Eligible pool (SQL)

`partner` is `"ru"` or `"en"` (the learner's study mode partner language). `rankCol` is
`learn_rank_ru` for `ru`, `learn_rank_en` for `en`.

```
-- themed week (theme != "Core Survival Mix")
SELECT id, rankCol AS rank
FROM entries
WHERE lang = 'tg' AND topic = :theme AND rankCol IS NOT NULL
ORDER BY id ASC;

-- Core Survival Mix
SELECT id, rankCol AS rank
FROM entries
WHERE lang = 'tg' AND topic IS NULL AND rankCol IS NOT NULL AND rankCol <= 6000
ORDER BY id ASC;
```

The order is part of the contract: **always `ORDER BY id ASC`**. Do not add tie-breakers or filters
(the curriculum rank column already guarantees a partner translation exists).

### 2.2 Difficulty tiers

```
tierHigh      : rank <= 1500
tierMedium    : 1500 < rank <= 3500
tierStretch   : rank > 3500
```

Quotas per deck (adult = 10 words, kid = 6 words):

```
adult quotas = [4, 4, 2]     # high, medium, stretch
kid   quotas = [3, 2, 1]
```

### 2.3 PRNG and seed

Seed string (UTF-8 bytes), no spaces:

```
"TJ-WEEKLY|<weekKey>|<partner>|<1 if kid else 0>"
e.g. "TJ-WEEKLY|2026-W50|ru|0"
```

Hash with **FNV-1a-64**:

```
h = 0xCBF29CE484222325
for each byte b: h ^= b; h = (h * 0x100000001B3) mod 2^64
```

Seed the **SplitMix64** generator with `h` (the state IS the hash; do not advance it first):

```
next():
    state = (state + 0x9E3779B97F4A7C15) mod 2^64
    z = state
    z = ((z xor (z >> 30)) * 0xBF58476D1CE4E5B9) mod 2^64
    z = ((z xor (z >> 27)) * 0x94D049BB133111EB) mod 2^64
    return z xor (z >> 31)
```

`>>` is logical (unsigned). `xor` is bitwise. All multiplication wraps modulo 2^64.

### 2.4 Selection algorithm (normative)

```
selectDeck(pool, prng, isKid):
    quotas = isKid ? [3,2,1] : [4,4,2]
    total  = isKid ? 6 : 10
    tiers  = [[],[],[]]
    for row in pool (already id-ascending):       # stable partition, preserves id order
        tiers[tierOf(row.rank)].append(row)

    picks = []; leftovers = []
    for t in 0..2:
        shuffled = fisherYates(tiers[t], prng)    # see below
        take = min(quotas[t], shuffled.length)
        picks += shuffled[0..take)
        leftovers[t] = shuffled[take..)

    shortage = total - picks.length
    for t in 0..2:
        if shortage <= 0: break
        take = min(shortage, leftovers[t].length)
        picks += leftovers[t][0..take)
        shortage -= take

    return fisherYates(picks, prng)               # final play order

fisherYates(list, prng):
    a = copy(list)
    for i from a.length-1 down to 1:
        j = next() mod (i+1)                      # unsigned modulo
        swap(a[i], a[j])
    return a
```

If the pool has fewer rows than `total`, the deck simply contains every available row (in the final
shuffled order). The deck is a list of `entries.id` values, in play order.

### 2.5 Loading card details

Fetch full `WordCardCandidate` rows for the selected ids with the existing repository API
(`learningCandidates(forEntryIds:…)`), then re-order them to the selected id order. Do not use
`buildRoundQueue` (it depends on review state and time). The weekly deck is the same for everybody,
including users who have already studied the words.

### 2.6 Distractor pool

Deterministic and identical on both platforms:

1. re-use the **eligible pool ids** from §2.1 (same id-ascending order);
2. take the **first 200 ids** plus the selected ids;
3. fetch their full `WordCardCandidate` rows; keep them sorted by `entryId ASC`.

This pool feeds §5 deterministic choices. It is deliberately independent of review history.

---

## 3. Weekly scoring (0–1000 points)

The sprint always quizzes every deck word. A word is recorded **once**, on its first evaluation in
the round; later requeues are learning only and do not change its points.

Outcome per word, in round order:

| Outcome | Meaning |
|---|---|
| `exact` | first attempt, typed/selected exactly right (no hint / no near-miss acknowledgement) |
| `nearMiss` | first attempt correct only after accepting the Tajik-letter near-miss suggestion |
| `wrong` | first attempt wrong (including "I don't know"); later re-attempts are ignored |

`elapsedMs` is the time from the card being shown until the first evaluation, clamped to `>= 0`.

### 3.1 Per-word points

```
combo += 1 on exact/nearMiss; combo = min(combo, 5)
combo = 0 on wrong

if wrong:           points = 0
else:
    base  = (exact ? 70 : 50)
    speed = 20                                   if elapsedMs <= 3000
          = floor(20 * (12000 - elapsedMs) / 9000) if 3000 < elapsedMs < 12000
          = 0                                    if elapsedMs >= 12000
    points = base + speed + 2*combo
```

`combo` starts at 0 and is capped at 5 for the bonus (display may show larger combos).
Speed uses integer floor division — no floating point.

### 3.2 Weekly total, accuracy, medal

```
rawTotal   = sum(points of all n words)          # n = 10 adult, 6 kid
score      = isKid ? (rawTotal*1000 + 300)/600 : rawTotal    # integer; / is floor
score      = clamp(score, 0, 1000)
accuracy   = (100*firstTryCorrect + n/2)/n       # integer round-half-up; firstTryCorrect = exact+nearMiss
```

Medal (strict order):

```
diamond : score >= 950 AND accuracy == 100
gold    : score >= 850
silver  : score >= 650
bronze  : score >= 400
none    : otherwise
```

### 3.3 Attempts / best score

- Per ISO week a profile has at most **3 ranked attempts**. The best `score`, `accuracy`,
  `streakDays` and `weeklyXp` of those attempts are kept in the weekly record.
- After 3 ranked attempts the sprint stays available as **unranked practice**; its result is shown
  but never lowers/replaces the best score and never increments `attempts`.
- One completion of a ranked attempt grants the Weekly Sprint quest exactly once (§4).

---

## 4. Offline weekly quests (per profile)

Computed from `DailyStudyLog` (date keys `YYYY-MM-DD`, local) plus the weekly record. The week of a
log date key is derived with §1 from its `(y,m,d)`.

| Quest | Requirement | Reward |
|---|---|---|
| Weekly Sprint | complete this week's ranked sprint (`attempts >= 1`) | +100 XP + trophy (medal stored in record) |
| Word Explorer | `sum(wordsReviewed)` of this week's logs `>= 40` (kid: `>= 20`) | +75 XP |
| Steady Habit | `count(distinct dateKeys with wordsReviewed > 0) >= 4` this week | +75 XP + 1 Streak Shield |

Each reward is granted **once per profile per week**; the record stores three boolean claimed flags
plus `streakShieldGranted`. XP is added to today's `DailyStudyLog.xpEarned` (the same field as round
XP), so all existing level/XP UI keeps working.

---

## 5. Deterministic round items (choices & tiles)

For the weekly sprint the quiz items are built with the existing
`makeRoundItems`/`makeRoundItems`-equivalent helper, then `choices` and `tiles` are **replaced** with
the deterministic versions below. Everything else (cloze, accepted answers, challenge kind, …) is
unchanged.

### 5.1 Choices

Inputs: `cardId`, `cardPos`, `cardFrequency`, `correctTarget` (the primary partner-language word,
same as `primaryTargetWord(preview)`), the distractor pool (§2.6), the fallback list (§5.3) and the
built-in list (§5.3).

```
seen = { lowercase(correctTarget) }
candidates = []

samePos = pool where id != cardId AND pos == cardPos
          sorted by (abs(frequency - cardFrequency) ASC, id ASC)
for row in samePos: add row.target if not seen, until 3

if candidates < 3:
    rest = pool where id != cardId
           sorted by (abs(frequency - cardFrequency) ASC, id ASC)
    add targets until 3

if candidates < 3: add fallback list entries in order until 3
if candidates < 3: add built-in list entries in order until 3

options = [correctTarget] + candidates        # always 4 entries in normal pools
k = cardId mod 4                              # 0..3
return options[1..] with correctTarget inserted at index k
```

Distractor targets are compared case-insensitively (lowercase) when deduplicating but emitted with
their original casing.

### 5.2 Tiles

```
chunk   = target.length <= 6 ? 1 : 2
tiles   = consecutive chunks of target (code-point safe; Tajik text is BMP, ASCII/`Character` safe)
if tiles.length <= 1: return tiles
prng    = SplitMix64(fnv1a64("TJ-TILE|<weekKey>|<cardId>"))   # no extra advance
shuffle tiles with fisherYates(tiles, prng)                    # same algorithm as §2.4
if shuffled == original order: reverse(shuffled)
return shuffled
```

### 5.3 Fallback and built-in lists (must match `WordGameEngine` exactly)

```
fallbackEn = ["water", "house", "book", "time", "school", "friend"]
fallbackRu = ["вода", "дом", "книга", "время", "школа", "друг"]

builtInEn  = ["water", "house", "book", "time", "school", "friend"]
builtInRu  = ["вода", "дом", "книга", "время", "школа", "друг"]
```

(They are identical to `FALLBACK_EN_DISTRACTORS` / `FALLBACK_RU_DISTRACTORS` in both
`WordGameEngine`s; the duplicated constants guarantee the weekly path does not depend on engine
internals.)

---

## 6. Challenge Code v1

Wire form: `TJ1-<base32 groups of 4, dash separated>`, e.g.
`TJ1-20RG-TWQ0-610N-8JHZ-KHJT-C5S6-JVK1-1D8Z`. Uppercase canonical; decoding is case-insensitive
and ignores spaces/dashes after the prefix.

### 6.1 Payload bit layout

Bits are written **MSB-first**, fields in this exact order:

| Field | Bits | Range / meaning |
|---|---|---|
| `version` | 4 | always `1` |
| `weekIndex` | 12 | §1 global week index, `0..4095` |
| `mode` | 2 | `0` = adult TJ↔RU, `1` = adult TJ↔EN, `2` = kid TJ↔RU, `3` = kid TJ↔EN |
| `platform` | 2 | `0` = iOS, `1` = Android |
| `score` | 10 | `0..1000` |
| `accuracy` | 7 | `0..100` |
| `streakDays` | 9 | `0..511` |
| `avatarIndex` | 5 | index into `LearnerProfile.avatars` (only 12 valid, encode `0..11`) |
| `weeklyXp` | 13 | `0..8191` |
| `senderTag` | 24 | stable random per-profile id, `1..16777215` |
| `nameLen` | 4 | UTF-8 byte length of the (possibly truncated) name, `0..12` |
| `nameBytes` | `8*nameLen` | UTF-8 bytes; **omitted** when `nameLen = 0` |

Then zero-pad the payload bit string to a whole number of bytes (highest bit first; at most 7 zero
bits). `payloadBytes = ceil((92 + 8*nameLen) / 8)`.

Name encoding: take the profile display name, drop leading/trailing whitespace, UTF-8 encode, and if
longer than 12 bytes truncate to the longest prefix that is still valid UTF-8 (`nameLen <= 12`).
Never transmit child-profile names (`nameLen = 0`).

### 6.2 CRC and encoding

```
crc = CRC-16/CCITT-FALSE over (salt || payloadBytes)
salt = ASCII "TJCHAL1"
# poly 0x1021, init 0xFFFF, no reflection, xorout 0
data = payloadBytes || [crc >> 8, crc & 0xFF]        # big-endian CRC

base32: Crockford alphabet "0123456789ABCDEFGHJKMNPQRSTVWXYZ"
        encode `data` bit-by-bit, 5 bits per character, MSB-first;
        zero-pad the final 5-bit group;
        group the characters in runs of 4 joined by "-", prefixed with "TJ1-".
```

Typical sizes: anonymous adult code 31–32 chars, 6-byte name 43 chars, 12-byte name 56 chars.

### 6.3 Decoding & validation

1. trim; require `TJ1-` prefix (case-insensitive); strip `-` and spaces from the remainder.
2. Crockford-decode, accepting `O→0`, `I→1`, `L→1`; any other invalid character is an error.
   The bit-stream length must be a whole number of bytes and any trailing pad bits must be zero.
3. split `payload || crc`; require at least 2 bytes; verify CRC (salt as above).
4. read fields MSB-first; reject `version != 1`, `nameLen > 12`, `score > 1000`, `accuracy > 100`,
   any field value that exceeds its declared maximum, or a truncated name.
5. all unused trailing payload bits after the name must be zero (canonical form).
6. decode the name as UTF-8; invalid UTF-8 is an error.

A code is rejected on any failure (no partial results). Importing a peer with the same `senderTag`
**replaces** that peer's row for the same week when the new score is higher, or when it is a newer
score for the same week (updates instead of duplicating).

### 6.4 Extraction from text / links

Find the first case-insensitive match of:

```
TJ1(?:-[0-9A-Za-z]{1,4})+
```

Deep link: `tajikdictionary://c/<CODE>`.
Web link: `https://shohrukh-akhmatov.github.io/tajikdictionary/?c=<CODE>`.

Both apps accept raw codes, `?c=` links and any message containing a code (clipboard paste).

### 6.5 Golden cases (see JSON)

The JSON contains valid codecs (including Cyrillic, emoji, truncated and empty names), invalid codes
(tampered CRC, bad prefix, truncated, bad alphabet) and extraction cases. Every field in a decoded
vector must match exactly.

---

## 7. Persistence & backup (both platforms)

Per-profile weekly state (iOS SwiftData `@Model`, Android Room):

```
WeekRecord:
  weekKey           String (PK)   "2026-W50"
  bestScore         Int
  bestAccuracy      Int
  attempts          Int           0..3 ranked attempts
  bestStreakDays    Int
  bestWeeklyXp      Int
  lastPlayedAtMs    Long
  sprintXpClaimed   Boolean
  explorerXpClaimed Boolean
  habitXpClaimed    Boolean
  shieldGranted     Boolean

LeaderboardPeer:
  senderTag         Int (PK)      24-bit
  name              String?       optional, never child names
  avatarIndex        Int
  weekKey           String
  weekIndex         Int
  score             Int
  accuracy          Int
  streakDays        Int
  weeklyXp          Int
  platform          String        "ios" | "android"
  importedAtMs      Long
```

Room database version bumps `4 → 5` with a migration that only creates the two new tables (no
existing table is altered).

Per-profile settings additions:

```
senderTag             24-bit nonzero random, generated once and persisted per profile
showNameOnShareCards  Boolean, default true; forced false for child profiles
streakShieldsAvailable Int, default 0 (Steady Habit grants +1)
```

`ProfileStatsSnapshot` gains `weeklyWeekKey`, `weeklyScore`, `weeklyAccuracy`, `weeklyXp` (defaults
`""`, `0`, `0`, `0`) so the local Family board can rank profiles without opening their databases.
All decoders must remain backward compatible with snapshots written before this change.

`ProfileBackup v1` (cross-platform `tajikdictionary.profile-backup`) gains an **optional**
`weeklyChallenges` array per profile:

```json
"weeklyChallenges": [
  {"weekKey":"2026-W50","bestScore":860,"bestAccuracy":92,"attempts":2,
   "bestStreakDays":12,"bestWeeklyXp":340,"lastPlayedAt":1765000000000,
   "sprintXpClaimed":true,"explorerXpClaimed":false,"habitXpClaimed":false,"shieldGranted":false}
]
```

Missing array/fields decode to empty/default values. Peer imports are **not** exported (they are
other people's data).

---

## 8. Determinism / parity checklist

- unsigned 64-bit math only; Kotlin `Long` + `ushr`, Swift `UInt64`;
- integer division is floor where stated; `%` on unsigned values;
- no `shuffled()`/`Random()`/`Date.now()` in deck, choices or tiles;
- no `String.format` of numbers into persisted values;
- UTF-8 everywhere (names, seeds, hash);
- SQL `ORDER BY id ASC` and no implicit ordering elsewhere;
- JSON vectors are the contract: run `WeeklyChallengeTests` (XCTest) and
  `WeeklyChallengeEngineTest` / `ChallengeCodeTest` (JUnit) against them;
- cross-platform smoke: encode a code in one platform's test fixture and decode it in the other's
  (both suites assert the same JSON vectors, which is equivalent).
