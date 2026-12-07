#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT/shared"
git pull --ff-only
REV="$(git rev-parse --short HEAD)"
cd "$ROOT"
git add shared
echo "Submodule shared/ updated to $REV. Run build/tests, then commit: git commit -m \"Bump dictionary data ($REV)\""
