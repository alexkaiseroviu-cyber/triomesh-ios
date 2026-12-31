#!/bin/sh
# The engine contract tests CI runs. Uses cmake when it is installed, otherwise g++.
set -eu
cd "$(git rev-parse --show-toplevel)"
if command -v cmake >/dev/null 2>&1; then
    cmake -S engine -B build/engine -DTRIOMESH_BUILD_TESTS=ON -DCMAKE_BUILD_TYPE=Release
    cmake --build build/engine --parallel 2
    ctest --test-dir build/engine --output-on-failure
    exit 0
fi
if ! command -v g++ >/dev/null 2>&1; then
    echo "engine tests: install cmake or g++" >&2
    exit 1
fi
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT
g++ -std=c++17 -Wall -Wextra -Wpedantic -Werror -I engine/include -c engine/src/engine.cpp -o "$out/engine.o"
g++ -std=c++17 -Wall -Wextra -Wpedantic -Werror -I engine/include "$out/engine.o" engine/tests/engine-contract.test.cpp -pthread -o "$out/contract"
g++ -std=c++17 -Wall -Wextra -Wpedantic -Werror -I engine/include "$out/engine.o" engine/tests/engine-mesh.test.cpp -pthread -o "$out/mesh"
g++ -std=c++17 -Wall -Wextra -Wpedantic -Werror -I engine/include "$out/engine.o" engine/tests/engine-header-c-abi.c -o "$out/abi"
"$out/contract"
"$out/mesh"
"$out/abi"
