#!/bin/sh
# Unsigned simulator build. Skipped when Xcode is absent or TRIOMESH_SKIP_XCODE=1.
set -eu
if [ "${TRIOMESH_SKIP_XCODE:-}" = "1" ]; then
    exit 0
fi
if ! command -v xcodebuild >/dev/null 2>&1; then
    exit 0
fi
cd "$(git rev-parse --show-toplevel)"
echo "building the unsigned iOS simulator app"
xcodebuild -project TRIOMESH.xcodeproj -scheme TRIOMESH -sdk iphonesimulator -configuration Debug CODE_SIGNING_ALLOWED=NO build
