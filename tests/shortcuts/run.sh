#!/bin/bash
# Run from a macOS checkout with an existing native iSH Meson build.
set -euo pipefail
cd "$(dirname "$0")/../.."
build="${1:?Usage: tests/shortcuts/run.sh BUILD_DIR OFFLINE_ALPINE_ROOT}"
root="${2:?Supply a stopped fakefs root containing data/ and meta.db}"
test -d "$root/data" && test -f "$root/meta.db" || exit 2
scratch="$(mktemp -d)"
trap 'rm -rf "$scratch"' EXIT
cp -R "$root" "$scratch/root"
ninja -C "$build" ish
xcrun swiftc -parse-as-library app/ScriptReview.swift tests/shortcuts/ScriptReviewTests.swift \
    -o "$scratch/review"
"$scratch/review"
xcrun clang -fobjc-arc -fblocks -I. -DENGINE_ASBESTOS=1 -framework Foundation \
    app/ScriptRunner.m tests/shortcuts/ScriptRunnerHostTests.m \
    "$build"/{libish,libish_emu,libfakefs}.a -lm -ldl -lsqlite3 -o "$scratch/runner"
"$scratch/runner" "$scratch/root/data"
