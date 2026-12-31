#!/bin/sh
# Shared checks for the versioned git hooks. Source this; do not execute it.
set -eu

reject_conflict_markers() {
    git diff --cached --name-only --diff-filter=ACMR | while IFS= read -r path; do
        [ -n "$path" ] || continue
        if git show ":$path" | grep -E '^(<<<<<<<|>>>>>>>|=======)$' >/dev/null 2>&1; then
            echo "git hook: conflict marker in $path" >&2
            exit 1
        fi
    done
}

validate_staged_documents() {
    git diff --cached --name-only --diff-filter=ACMR | while IFS= read -r path; do
        [ -n "$path" ] || continue
        case "$path" in
            *.json)
                git show ":$path" | python3 -m json.tool >/dev/null || {
                    echo "git hook: invalid JSON in $path" >&2
                    exit 1
                }
                ;;
            *.plist)
                git show ":$path" | python3 -c 'import plistlib,sys; plistlib.loads(sys.stdin.buffer.read())' || {
                    echo "git hook: invalid property list in $path" >&2
                    exit 1
                }
                ;;
        esac
    done
}

check_engine_abi() {
    python3 scripts/check-engine-abi.py
}

staged_engine_changes() {
    git diff --cached --name-only --diff-filter=ACMR | grep -E '^(engine/|TRIOMESH-iOS/TriomeshEngine.swift)$' >/dev/null 2>&1
}

run_engine_tests() {
    scripts/run-engine-tests.sh
}
