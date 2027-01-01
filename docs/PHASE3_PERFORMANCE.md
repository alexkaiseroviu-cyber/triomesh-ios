# TRIOMESH Phase 3 — Performance Notes

Only measured results are recorded here. No unsupported numbers are claimed.

## What changed algorithmically

| Operation | Before Phase 3 | Phase 3 |
|---|---|---|
| Face-group expansion | Swift, repeated full-mesh scans + position quantization (quadratic class) | C++ edge-adjacency flood fill — linear in face count |
| Triangle picking | Swift closest-triangle scan over all faces (imported meshes: bounds-based object pick) | C++ BVH (built once per mesh revision, cached) |
| Vertex/edge identity | Float-distance `near_point` comparisons | Index-based edge→face maps; quantized position classes only for split-vertex seams |
| Modeling edits | Swift buffer copies per op, unvalidated | Single engine transaction (copy → edit → validate → commit); Swift copies only the committed snapshot out |
| Sculpt stamp | Swift linear falloff over all vertices | Engine smoothstep falloff over referenced vertices in radius |

## Measured (local, Linux sandbox, Release build)

Native engine test suites (contract, mesh, geometry, C ABI):

```
100% tests passed, 0 tests failed out of 4
Total Test time (real) = 0.01 sec
```

Environment: Ubuntu sandbox, CMake Release, `-Wall -Wextra -Wpedantic
-Werror` clean build. These timings cover the small native fixtures and
are **not** a substitute for large-mesh benchmarks.

## Pending measurement (not claimed)

A Swift harness (`scripts/phase3-perf/main.swift` + `run.sh`) times
`faceGroup`, BVH picking and extrude on a sphere and on 32/64/128 grids
through the real Swift wrapper linked against the engine. It was written
in Phase 3 but could not be executed in the implementation sandbox: the
sandbox is ARM64 while the available Swift 6.0.3 Linux toolchain is
x86_64 (shared-library architecture mismatch), and no macOS/Xcode is
available there. The harness itself type-checks against the same wrapper
code that passed full iOS CI builds.
Run it with:

```bash
bash scripts/phase3-perf/run.sh   # requires swiftc + cmake
```

Results should be appended to this document from that run (or from CI
artifacts) before any performance claim is made publicly. GPU buffer
rebuild behaviour on device likewise remains unmeasured until simulator/
device CI produces it.
