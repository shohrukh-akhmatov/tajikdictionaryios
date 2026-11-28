# Multi-Agent Cross-Check — Execution Plan v2 (macOS, resumable)

**Status:** ready to execute · **Supersedes:** `MULTI_AGENT_CROSSCHECK_EXECUTION_PLAN.md` (v1, analysis-only)
**Baseline verified:** 2026-11-28 · **Task board:** `task-1` … `task-6` (DSH team tasks)
**Repos:** `tajikdictionaryios` (data/app) · `tajikdictionaryandroid` (byte-identical twin) · `booksofdictionary` (books + pipeline)

---

## 0. Executive summary

The playbook (`MULTI_AGENT_CROSSCHECK_TASK.md`) describes a 4-phase programme. In reality
**Phases 0–3a are already built and committed** in the `booksofdictionary` repo — but that
repo is Windows-bound, its artefacts are gitignored and absent, and two secondary book
files never made it to this machine. So v2 is not a re-plan of the programme; it is the
**execution plan for Wave 1 → merge**, plus the small prep needed to make it runnable here.

| | |
| :--- | :--- |
| Rows to adjudicate | **6,183** = 4,938 audit `REVIEW` + 597 `NO_EVIDENCE` + 648 control sample |
| Work units | **237 chunks** × 15–32 rows (avg 26 · ~27 KB each) |
| Agents | 12 Wave-1 auditors · 2 homograph specialists · 4 QA verifiers · 2 example verifiers |
| Critical path | `task-1` → `task-2` → `task-5` → `task-6` (≈ 3.5 h wall clock) |
| Off critical path | `task-3` (homographs, parallel to Wave 1) · `task-4` (examples, second merge batch) |
| Irreversible action | none until `task-6`; every wave writes only under `extracted/` |

**Decision that shapes everything:** the 18,487-row surface is already triaged by a
deterministic engine (`deterministic_audit.json`: OK 12,952 / REVIEW 4,938 / NO_EVIDENCE 597).
Agents audit the **dispute set**, not the whole dictionary. v1's tally of 7,747 rows came from
the older `preclassify` queue; that queue is superseded except as homograph routing.

---

## 1. What is actually on disk (measured this session)

### 1.1 Repos and shipped data

| Item | Value |
| :--- | :--- |
| iOS HEAD | `bbb772f` (clean tree) |
| Android HEAD | `08ecdb1` (clean tree) |
| `data/source/dictionary.csv` | 18,487 rows · 2,212,857 B · sha256 `020c11fd…24ee` · **identical in both repos** |
| `dictionary.sqlite` | 11,509,760 B · **identical in both repos** · 63,984 entries / 209,230 translations / 136 examples |
| `build_dictionary.py --check` | **0 warnings** · pos histogram `n 10541, adj 4925, v 1981, adv 761, pron 58, num 57, conj 49, prep 45, part 38, intj 28, phr 4` |
| Rows with `example_tg` | 136 / 18,487 (0.7 %) · high-frequency (≥70) rows without example: **5,062** |
| Books repo HEAD | `f84079a` · 3,661 LOC of scripts · 12 pipeline scripts |

### 1.2 Pipeline artefacts

`booksofdictionary/extracted/` contains **only** `baseline/` (entry-id map, 62,855 keys) and
three small `patches/*.json` (deterministic audit, preclass stats, chunk manifest).
Every extractor output is gitignored and **absent** — Phases 1–2 must be re-run (2 min, verified).

### 1.3 Reproduced end-to-end in a sandbox (`/tmp/mtest`) — 2026-11-28

Ported copies of the scripts were run against the real books. **Every gate reproduced the
README's published numbers exactly**, so the pipeline is deterministic on macOS too:

| Stage | Time | Result |
| :--- | ---: | :--- |
| `extract_muller_2007` | 5 s | 1,008 pages · EN→RU **29,473** · RU→EN **38,237** · cross-script hyphens 5 / 0 · ctrl 0 · U+FFFD 0 |
| `extract_farhangi_2006` | 3 s | 41,539 headwords · **9,669** `~` phrases · rejected 0 |
| `extract_supporting` | ~50 s | Osimi 40,120 · kaikki 4,359 · **ministry 0 (source missing)** |
| `build_trilingual_shards` | 46 s | **93 shards**, Σ 18,487, evidence **18,191 (98.4 %)**: book-verbatim 13,038 / muller-only 3,830 / book-stem 1,085 / none 296 / kaikki 137 / phrase 53 / osimi 48 |
| `preclassify` | 2 s | tiers A 7,783 / B 5,202 / C 4,225 / D 1,277 · queue 7,747 |
| `deterministic_audit` | 5 s | **OK 12,952 / REVIEW 4,938 / NO_EVIDENCE 597** · 0 PATCH · signals: ru_farhangi_divergence 4,892 · weak_english 3,677 · unattested_english 2,408 · domain 84 |

Environment: `booksofdictionary/.venv` (Python 3.14.7 + `pypdfium2` 5.15.2, installed today).
System `python3` is 3.9.6 and **cannot** run the PDF extractor.

---

## 2. Blockers and defects to clear in Phase A (`task-1`)

| # | Problem | Evidence | Fix |
| :-- | :--- | :--- | :--- |
| B1 | All 12 scripts hardcode `D:\Projects\…` — 28 constants **plus 5 backslash fragments inside `os.path.join`** (`r"data\source\dictionary.csv"`, `r"TajikDictionary\Resources\dictionary.sqlite"`, `r"app\src\main\assets\dictionary.sqlite"`, `r"tools\build_dictionary.py"` ×3) | `grep -rn 'D:\\' scripts/` | `scripts/config.py` with env-overridable roots; defaults keep the Windows strings so that checkout still works |
| B2 | No `books/` dir; PDF, zip and clean text sit at repo root | `ls` | `BOOKS_DIR` defaults to repo root (or `books/` when present) |
| B3 | `books/vozhahoi_seristemol.txt` (Ministry 2022) **missing**, not in git | absent on disk | accept degraded secondary source; document; `extract_supporting` must still dump an empty `ministry2022.json` |
| B4 | `books/saymiddinov2006_tj-ru.json` (40,874 headwords) **missing** | absent on disk | non-fatal (`os.path.exists` guard); `base_json_headwords` becomes 0 — cosmetic |
| B5 | `build_trilingual_shards.py` **hard-crashes** when `ministry2022.json` is absent (`FileNotFoundError`) — reproduced | sandbox run | `.get("lines", [])` + always write the file |
| B6 | `extracted/patches/verdicts/` is never created; `merge_verdicts` then reports all chunks missing and **exits 0** — a silent no-op | code + contract recon | create the dir in Phase A; always pass `--expect` |
| B7 | `deterministic_audit` emits `NO_EVIDENCE`, which is not a legal verdict for `validate_verdicts`/`apply_verified_patches`; its `PATCH` branch is unreachable (0 PATCH) | code + output | never feed audit output to the merge chain; agents translate `NO_EVIDENCE` dispositions into `REVIEW` + reason |
| B8 | `validate_verdicts` drops `reason` from `OK`/`REVIEW`, so agent provenance is lost for the report | code | preserve `reason`; add optional `noise` flag |

Also true and worth planning around: all quality gates are bare `assert`s → **run without `-O`**;
re-running `preclassify`/`deterministic_audit`/`build_review_chunks` rewrites three tracked JSONs,
so expect `git status` dirt in the books repo after Phase A (commit it as pipeline metadata).

---

## 3. Audit surface — the maths

| Wave | Rows | Units | Agents | Output |
| :--- | ---: | :--- | ---: | :--- |
| 1 — trilingual audit | 6,183 | 237 × ~26 | 12 | `patches/verdicts/verdict_NNN.json` |
| 2 — homograph specialists | 394 targeted (+39 spot check) = 433 | 11 × ~40 | 2 | `patches/bridge_verdicts.json` |
| 3 — independent QA | 100 % of PATCH + control OK | units × 20 | 4 | `patches/qa_approved.json` |
| 4 — examples (off path) | 5,062 candidates → 2,117 mineable | 2 legs | 2 | `patches/examples_and_additions.json` |

**Why 6,183 and not 18,487:** the deterministic engine already settles 12,952 rows with no
signal (OK) and its signal set is objective/reproducible. Re-auditing those rows doubles cost
for near-zero yield. The 648-row control sample (5 % of OK, `seed=20261128`) measures the
engine's precision so the report can state it honestly instead of asserting it.

**Why 394 and not 1,277 homographs:** 494 of the 1,277 are already `REVIEW` and therefore in
the Wave-1 queue. 782 were called OK; of those **394 have ≥2 distinct Muller sense bodies for
the Russian pivot** — the only ones where a leaked homograph is plausible. The remaining 388
are single-sense and get a 10 % spot check.

**Why 32 rows/chunk:** the earlier 62-row chunks are ~42 KB and beyond reliable one-pass
reading (README's own recon found reliable PATCH judgement needs 10–15 rows/batch). The
budget is 32 rows / 30 KB, but evidence-rich rows bind on bytes first: the realised packing
is **237 chunks, 15–32 rows, avg 26 · 27.3 KB** — one self-contained agent turn, two passes.

---

## 4. Phases

### Phase A — prep (`task-1`)
Port paths → fix B3–B6 → build `review_queue_v2.json` and 237 chunks → regenerate artefacts.
**Run:** `phase0_guardrails → extract_muller → extract_farhangi → extract_supporting →
build_trilingual_shards → preclassify → build_audit_queue → build_review_chunks →
deterministic_audit`. **Gate:** the §1.3 table must reproduce exactly; extractor re-runs
byte-identical (sha256). **≈ 20 min.**

### Phase B — Wave 1 (`task-2`)
Pilot 3 chunks first and measure the PATCH rate (expected 5–15 %); if >25 % the prompt is
over-eager, if <2 % it is too timid — retune before fanning out. Then 12 concurrent agents,
one chunk each; each child writes its own `verdict_NNN.json` and returns only counts.
Validate every chunk with `validate_verdicts.py`; retry failures ≤2×. Merge with
`--expect 6183`. **Gate:** 0 invalid chunks, 6,183 rows covered. **≈ 90 min.**

### Phase C — Wave 2 (`task-3`, parallel with B)
2 specialists adjudicate the 394 ambiguous pivots with Muller sense markers quoted. **Gate:**
100 % coverage, every PATCH carries a quoted sense marker, conflicts vs Wave 1 logged.
**≈ 25 min.**

### Phase D — Wave 3 (`task-5`)
QA is a *separate* set of agents with raw book bodies (no truncation beyond 600 chars) packed
per unit — not the auditors' reasoning. 100 % of PATCH, 100 % of control-sample OKs, 20 % of
other OKs. Rejections carry codes (`unsupported_translation`, `sense_order_broken`,
`drops_modern_word`, …). **Gate:** approval rate + per-code histogram reported; any code >10
occurrences is treated as a systematic defect. **≈ 40 min.**

### Phase E — Wave 4 (`task-4`, off path)
Deterministic mining first: 2,117 of the 5,062 example-less high-frequency rows already match
a Farhangi `~` phrase; the triplet is assembled **verbatim** (Tajik from the book, Russian from
the same phrase record, English only if Muller has an attested RU→EN entry). Agents only
verify 1:1 — no free translation. Lands as a **second merge batch** after translations are
green. **≈ 60 min, non-blocking.**

### Phase F — merge + rebuild (`task-6`)
Dry run → entry-id preflight → `--write` → `--self-test` / `--check` (warnings 0) → rebuild
SQLite → CSV+SQLite sha256 parity across both repos → id-diff → two separate data commits →
`extracted/audit_report.md`. **Gate:** row count and line→tg mapping unchanged; no tg entry
disappeared; every shifted RU/EN id classified. **≈ 20 min.**

---

## 5. Agent topology on DSH

```
Lead (root, sole merge authority)
├─ task-1  Phase A prep            — 1 agent, deterministic scripts
├─ task-2  Wave 1                  — workflow: 237 chunk agents, 12 concurrent/round
├─ task-3  Wave 2                  — 2 specialist subagents × 5 units
├─ task-4  Wave 4 examples         — 1 mining agent + 2 verifiers
├─ task-5  Wave 3 QA               — 4 verifier subagents
└─ task-6  Phase F                 — Lead + verify_and_rebuild.py
```

Mechanics that matter:

- **Wave 1 runs as one `workflow` script**, not 237 tool calls: the script loops chunk batches,
  calls one `agent()` per chunk, and each child writes its own verdict file (workflow scripts
  have no filesystem access, so children must persist their own output). Children return
  `{chunk, rows, OK, PATCH, REVIEW, invalid}` — summaries only, never row payloads.
- **Validation is deterministic and outside the model**: `validate_verdicts.py` per chunk,
  `merge_verdicts.py --expect 6183` at the end. A chunk that fails validation is re-run, not
  patched by hand.
- **Independence for QA**: verifiers get fresh context and a packed evidence file; they never
  see the auditor's transcript, only `reason`.
- **No parallel writer collisions**: only `task-6` writes `data/source/dictionary.csv`; all
  other tasks write under `extracted/` (verified by the task write scopes).
- **Failure policy**: a null child is retried twice, then dropped with its lines recorded as
  `REVIEW / auditor_failed` so coverage maths still closes at 6,183.

---

## 6. Gates

| Gate | Condition |
| :--- | :--- |
| G1 extraction | §1.3 numbers exact; 0 control bytes; cross-script hyphens ≤5; re-run byte-identical |
| G2 queue | 6,183 rows, dedup by line, every chunk ≤32 rows / ≤30 KB |
| G3 Wave 1 coverage | 237/237 valid chunks, `rows_covered == 6,183`, 0 conflicts |
| G4 homographs | 394/394 adjudicated; every PATCH quotes a Muller sense marker |
| G5 QA | 100 % PATCH reviewed; approval rate and per-code histogram reported; 0 DROP |
| G6 merge | row count 18,487 unchanged; line→tg unchanged; `--check` warnings 0 |
| G7 parity | CSV and SQLite sha256 identical iOS↔Android; no tg entry id lost |
| G8 report | `audit_report.md` with before/after, per-verdict counts, QA precision, id-diff, hashes |

---

## 7. Decisions (defaults recommended, all reversible until Phase F)

| # | Decision | Default | Rationale |
| :-- | :--- | :--- | :--- |
| D1 | `DROP_CANDIDATE` semantics | **quarantine only**, never delete | deleting shifts entry ids stored by both apps (favourites/history); `build_dictionary.py` forbids it |
| D2 | Audit queue source | **deterministic-audit dispute set + 5 % OK control** | 3.3× cheaper than v1's 7,747; still measures precision |
| D3 | Chunk size | **32 rows / 30 KB** | one-pass reliability; 62 rows was the old compromise |
| D4 | Wave 2 scope | **394 targeted**, not all 1,277 | 494 already in Wave 1; 388 have no sense split to disambiguate |
| D5 | Examples | **verbatim mining only, second batch** | 5,062 rows is the biggest gap but also the biggest hallucination risk |
| D6 | Android sync | **same commit batch, byte parity enforced** | repos ship identical assets today; drift would be silent |
| D7 | Ministry 2022 | **proceed without it**, document the loss | the file is not on this machine; 3 % authority, cannot justify blocking |

---

## 8. Risks

| Risk | Severity | Mitigation |
| :--- | :--- | :--- |
| LLM invents a translation unsupported by any book | **High** | QA gates 100 % of PATCH; rejection codes; evidence pack per row |
| Sense-order contract broken (6,872 rows have `len(ru) ≠ len(en)`) | **High** | `sense_order_broken` QA code; parallel-item rule in the auditor prompt |
| Entry-id churn from legitimate RU/EN headword changes | Medium | baseline diff + classify every shift; abort on unexplained shifts |
| Over-trusting `muller-only` rows (Muller entries are often truncated) | Medium | auditors may answer REVIEW without penalty; `evidence_strength` visible per row |
| 237 children is a lot of parallel work | Medium | 12-way batching, per-chunk retries, deterministic merge as the source of truth |
| Missing Ministry 2022 weakens civic terminology checks | Low | documented in the report; those rows fall to Wave 1 REVIEW |
| Re-run dirties three tracked JSONs in the books repo | Low | commit as pipeline metadata, separately from data commits |

---

## 9. Time and budget

| Phase | Wall clock | Notes |
| :--- | ---: | :--- |
| A prep | ~20 min | mostly the 46 s shard build + 50 s Osimi |
| B Wave 1 | ~110 min | 237 chunk turns at 12-way concurrency |
| C Wave 2 | ~25 min | parallel with B |
| D QA | ~40 min | after B+C |
| E examples | ~60 min | parallel with B–D, lands later |
| F merge | ~20 min | deterministic |
| **Critical path** | **≈ 3.5 h** | B → D → F |

Rough token load for Wave 1: 237 × (~7k in + ~2k out) ≈ 2.1 M tokens in total.

---

## 10. Definition of done

- [ ] Phase A gates G1–G2 reproduced exactly, artefacts on disk and re-runnable
- [ ] 6,183 disputed rows each carry exactly one verdict; 0 invalid chunks
- [ ] 394 homograph rows adjudicated with quoted sense evidence
- [ ] 100 % of PATCH independently QA'd; approval rate and rejection codes reported
- [ ] CSV 18,487 rows, `--self-test` pass, `--check` **0 warnings**
- [ ] CSV + SQLite sha256 identical in `tajikdictionaryios` and `tajikdictionaryandroid`
- [ ] Entry-id baseline diff: no tg entry lost, every shift classified
- [ ] `extracted/audit_report.md` written with before/after and per-verdict counts
- [ ] Both data commits green and separate from source commits

---

## 11. One-command reminder (Phase A, after `task-1` lands)

```bash
cd /Users/a/Dev/booksofdictionary
export BOOKS_REPO=$PWD IOS_REPO=/Users/a/Dev/tajikdictionaryios AND_REPO=/Users/a/Dev/tajikdictionaryandroid
PY=.venv/bin/python
$PY scripts/phase0_guardrails.py && $PY scripts/extract_muller_2007.py && \
$PY scripts/extract_farhangi_2006.py && $PY scripts/extract_supporting.py && \
$PY scripts/build_trilingual_shards.py && $PY scripts/preclassify.py && \
$PY scripts/build_audit_queue.py && $PY scripts/build_review_chunks.py && \
$PY scripts/deterministic_audit.py
```

Never run with `python -O` (quality gates are `assert`s) and never with system `python3`
(no `pypdfium2`).
