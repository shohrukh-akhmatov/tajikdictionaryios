#!/usr/bin/env bash
# Build the local Swift package dependency from the shared submodule on Apple Silicon.
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
bridge="$root/shared/tools/harper-bridge"
output="${1:-$root/Packages/HarperBridge/HarperBridge.xcframework}"
target="${CARGO_TARGET_DIR:-$root/Packages/HarperBridge/.build/rust}"
if [[ -e "$output" ]]; then
    echo "An XCFramework already exists at $output. Move it aside or supply a new output path." >&2
    exit 1
fi

args=()
for platform in aarch64-apple-ios-sim aarch64-apple-ios; do
    cargo build --locked --release --manifest-path "$bridge/Cargo.toml" \
        --target-dir "$target" --target "$platform"
    args+=(-library "$target/$platform/release/libharper_bridge.a" -headers "$bridge/include")
done
xcodebuild -create-xcframework "${args[@]}" -output "$output"
