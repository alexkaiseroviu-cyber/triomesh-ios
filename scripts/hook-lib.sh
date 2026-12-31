#!/bin/sh
# Shared checks for the versioned git hooks. Source this; do not execute it.
set -eu

repo_root() {
    git rev-parse --show-toplevel
}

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
    python3 - <<'PY'
import re
import sys
from pathlib import Path

header = Path("engine/include/triomesh/engine.h").read_text()
declared = set(re.findall(r"\b(triomesh_engine_[A-Za-z0-9_]+)\b", header))
missing = []
for path in Path(".").rglob("*.swift"):
    if any(part in {".git", "build"} for part in path.parts):
        continue
    for name in set(re.findall(r"\b(triomesh_engine_[A-Za-z0-9_]+)\b", path.read_text())):
        if name not in declared:
            missing.append(f"{path}: {name}")
if missing:
    print("git hook: Swift calls an engine symbol the C header does not declare:", file=sys.stderr)
    print("\n".join(missing), file=sys.stderr)
    sys.exit(1)
PY
}

staged_engine_changes() {
    git diff --cached --name-only --diff-filter=ACMR | grep -E '^(engine/|TRIOMESH-iOS/TriomeshEngine.swift)$' >/dev/null 2>&1
}

run_engine_tests() {
    root=$(repo_root)
    if command -v cmake >/dev/null 2>&1; then
        cmake -S "$root/engine" -B "$root/build/engine" -DTRIOMESH_BUILD_TESTS=ON -DCMAKE_BUILD_TYPE=Release
        cmake --build "$root/build/engine" --parallel 2
        ctest --test-dir "$root/build/engine" --output-on-failure
        return
    fi
    if ! command -v g++ >/dev/null 2>&1; then
        echo "git hook: install cmake or g++ to run the engine tests" >&2
        exit 1
    fi
    out=$(mktemp -d)
    trap 'rm -rf "$out"' EXIT
    g++ -std=c++17 -Wall -Wextra -Wpedantic -Werror -I "$root/engine/include" -c "$root/engine/src/engine.cpp" -o "$out/engine.o"
    g++ -std=c++17 -Wall -Wextra -Wpedantic -Werror -I "$root/engine/include" "$out/engine.o" "$root/engine/tests/engine-contract.test.cpp" -pthread -o "$out/contract"
    g++ -std=c++17 -Wall -Wextra -Wpedantic -Werror -I "$root/engine/include" "$out/engine.o" "$root/engine/tests/engine-mesh.test.cpp" -pthread -o "$out/mesh"
    g++ -std=c++17 -Wall -Wextra -Wpedantic -Werror -I "$root/engine/include" "$out/engine.o" "$root/engine/tests/engine-header-c-abi.c" -o "$out/abi"
    "$out/contract"
    "$out/mesh"
    "$out/abi"
}
