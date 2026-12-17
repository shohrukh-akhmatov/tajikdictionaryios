# Today preview: proposed local Debug-only phase

The helper is **not wired into the project**. It stages only an externally
verified, inactive fixture in a local app build. Do not add a JSON reference,
change shared-data pins, disable sandboxing/signing, or check in private bytes.

Host check: `python3 -B tools/test_stage_today_preview.py`.

For validation in a disposable checkout on macOS, add an always-run Run Script
phase to the **main app only**, after Copy Bundle Resources and before signing.
Run `/bin/sh "$SCRIPT_INPUT_FILE_0"` with these declared paths:

- Input 0: `$(SRCROOT)/tools/stage_today_preview.sh`
- Input 1: `$(ZABONO_TODAY_INPUT)`
- Output 0: `$(TARGET_BUILD_DIR)/$(UNLOCALIZED_RESOURCES_FOLDER_PATH)/today_a2.v1.json`

Define `ZABONO_TODAY_INPUT` by default as the **existing** `$(SRCROOT)/README.md`
sentinel for every configuration, and `ZABONO_PRIVATE_TODAY=NO`. Only override
these settings in a private, local **Debug** configuration: set the input to the
absolute, preflight-verified external path ending in `today_a2.v1.json`, set
`ZABONO_PRIVATE_TODAY=YES`, and set `ZABONO_TODAY_SHA256` to the lowercase digest
from the independent private preflight (not merely the digest of arbitrary input).
Remove all overrides together when opting out. Never set overrides globally:
Xcode resolves declared inputs before a script can reject a missing path.

Before adopting the phase, require a real sandboxed Xcode check: clean Debug
without the optional data; Debug opt-in with exact digest and a bad-digest failure;
incremental Debug opt-out without cleaning; Release and archive with no candidate.
Inspect the signed products for absence/presence and hashes, including a valid
signature. Check Xcode accepts the deliberately absent optional output on non-preview
runs and has no dependency cycle; if not, do not merge the phase. No activation,
decoding or learner progress is performed by this helper.
