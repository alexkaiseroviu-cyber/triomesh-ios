#!/usr/bin/env bash
# Builds the Phase 3 perf harness against the real C++ engine and runs it.
# Requires: swiftc (Linux), cmake, a C++17 compiler.
set -euo pipefail
cd "$(dirname "$0")/../.."
cmake -S engine -B build/engine -DTRIOMESH_BUILD_TESTS=OFF -DCMAKE_BUILD_TYPE=Release >/dev/null
cmake --build build/engine --parallel 2 >/dev/null
swiftc -O -I engine/include scripts/phase3-perf/main.swift \
  build/engine/libtriomesh_engine.a -o /tmp/triomesh-phase3-perf
/tmp/triomesh-phase3-perf
