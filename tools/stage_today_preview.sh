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
app="$TARGET_BUILD_DIR/$UNLOCALIZED_RESOURCES_FOLDER_PATH"
out="$app/today_a2.v1.json"
lookup="$app/lu01_lookup.private.v1.json"
lookup_sha256=eba9c82a971daa6e11e374e4513d60f3d21a2949253ac755e1b96b7f0b8dbd34
[ "$SCRIPT_OUTPUT_FILE_0" = "$out" ] || fail "unexpected output"
[ ! -L "$app" ] || fail "symlinked app"
[ ! -L "$out" ] || fail "symlinked output"

# Output 1 is optional only for legacy one-asset phases. Any phase that has
# staged lookup must keep this output declared in all configurations.
if [ -n "${SCRIPT_OUTPUT_FILE_1:-}" ]; then
    [ "$SCRIPT_OUTPUT_FILE_1" = "$lookup" ] || fail "unexpected lookup output"
    [ ! -L "$lookup" ] || fail "symlinked lookup output"
elif [ -e "$lookup" ] || [ -L "$lookup" ]; then
    fail "stale lookup output without declared path"
fi

# Check self-copy before cleaning stale outputs; never remove an input.
for source in "${SCRIPT_INPUT_FILE_1:-}" "${SCRIPT_INPUT_FILE_2:-}"; do
    [ -n "$source" ] || continue
    [ ! "$source" -ef "$out" ] || fail "preview input aliases output"
    if [ -n "${SCRIPT_OUTPUT_FILE_1:-}" ]; then
        [ ! "$source" -ef "$lookup" ] || fail "lookup input aliases output"
    fi
done

# Clean stale outputs even in default/Release/Archive configurations.
rm -f "$out"
if [ -n "${SCRIPT_OUTPUT_FILE_1:-}" ]; then rm -f "$lookup"; fi
[ "${CONFIGURATION:-}" = Debug ] || exit 0
[ "${ACTION:-}" = build ] || exit 0
if [ "${ZABONO_PRIVATE_TODAY:-NO}" != YES ]; then
    [ "${ZABONO_PRIVATE_LOOKUP:-NO}" != YES ] || fail "lookup requires opted-in preview"
    exit 0
fi
: "${SCRIPT_INPUT_FILE_1:?}" "${ZABONO_TODAY_SHA256:?}"
src="$SCRIPT_INPUT_FILE_1"
case "$src" in /*/today_a2.v1.json) ;; *) fail "invalid input name" ;; esac
[ -f "$src" ] && [ ! -L "$src" ] || fail "regular preview input required"
case "$ZABONO_TODAY_SHA256" in *[!0-9a-f]*) fail "invalid checksum" ;; esac
[ "${#ZABONO_TODAY_SHA256}" -eq 64 ] || fail "invalid checksum length"
# Read the file into a new output, check what was copied, remove on failure.
cleanup() {
    rm -f "$out"
    if [ -n "${SCRIPT_OUTPUT_FILE_1:-}" ]; then rm -f "$lookup"; fi
}
trap cleanup EXIT
cat "$src" > "$out"
digest=$(/usr/bin/shasum -a 256 < "$out")
[ "${digest%% *}" = "$ZABONO_TODAY_SHA256" ] || fail "preview digest mismatch"
if [ "${ZABONO_PRIVATE_LOOKUP:-NO}" = YES ]; then
    [ -n "${SCRIPT_OUTPUT_FILE_1:-}" ] || fail "lookup output must be declared"
    : "${SCRIPT_INPUT_FILE_2:?lookup input must be declared}"
    case "$SCRIPT_INPUT_FILE_2" in /*/lu01_lookup.private.v1.json) ;; *) fail "invalid lookup input name" ;; esac
    [ -f "$SCRIPT_INPUT_FILE_2" ] && [ ! -L "$SCRIPT_INPUT_FILE_2" ] || fail "regular lookup input required"
    cat "$SCRIPT_INPUT_FILE_2" > "$lookup"
    digest=$(/usr/bin/shasum -a 256 < "$lookup")
    [ "${digest%% *}" = "$lookup_sha256" ] || fail "lookup digest mismatch"
fi
trap - EXIT
