#!/bin/sh
# Reserved for a sandboxed main-app Run Script phase before signing.
# No network, source-tree writes or changes to the runtime activation flag.
set -eu
fail() { echo "Today preview: $1" >&2; exit 1; }
: "${TARGET_BUILD_DIR:?}" "${UNLOCALIZED_RESOURCES_FOLDER_PATH:?}" "${SCRIPT_OUTPUT_FILE_0:?}"
case "$TARGET_BUILD_DIR" in /*) ;; *) fail "absolute product directory required" ;; esac
case "$UNLOCALIZED_RESOURCES_FOLDER_PATH" in
  */*|.*) fail "unexpected product folder" ;;
  *.app) ;;
  *) fail "main app only" ;;
esac
out="$TARGET_BUILD_DIR/$UNLOCALIZED_RESOURCES_FOLDER_PATH/today_a2.v1.json"
[ "$SCRIPT_OUTPUT_FILE_0" = "$out" ] || fail "unexpected output"
[ ! -L "$TARGET_BUILD_DIR/$UNLOCALIZED_RESOURCES_FOLDER_PATH" ] || fail "symlinked app"
[ ! -L "$out" ] || fail "symlinked output"

# Also clean incremental builds after opt-out; never touch the authoring file.
rm -f "$out"
[ "${CONFIGURATION:-}" = Debug ] || exit 0
[ "${ACTION:-}" = build ] || exit 0
[ "${ZABONO_PRIVATE_TODAY:-NO}" = YES ] || exit 0
: "${SCRIPT_INPUT_FILE_1:?}" "${ZABONO_TODAY_SHA256:?}"
src="$SCRIPT_INPUT_FILE_1"
case "$src" in /*/today_a2.v1.json) ;; *) fail "invalid input name" ;; esac
[ -f "$src" ] && [ ! -L "$src" ] || fail "regular preview input required"
case "$ZABONO_TODAY_SHA256" in *[!0-9a-f]*) fail "invalid checksum" ;; esac
[ "${#ZABONO_TODAY_SHA256}" -eq 64 ] || fail "invalid checksum length"
# Read the file into a new output, check what was copied, remove on failure.
trap 'rm -f "$out"' EXIT
cat "$src" > "$out"
digest=$(/usr/bin/shasum -a 256 < "$out")
[ "${digest%% *}" = "$ZABONO_TODAY_SHA256" ] || fail "preview digest mismatch"
trap - EXIT
