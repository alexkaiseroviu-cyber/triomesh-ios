# TRIOMESH Phase 3 — Audit Report

Baseline audited: `3de9702` (merge PR #7). This report records the
problems found in the pre-Phase-3 codebase, how Phase 3 addressed each,
and what remains.

## Original problems → fixes

### 1. Geometry edits were stateless buffer-in/buffer-out in Swift
Modeling (extrude/inset/bevel/subdivide) lived in Swift `MeshEditing`;
the C++ engine stored scene objects but every edit round-tripped whole
buffers through Swift with no persistence, revision, or validation gate.
**Fix:** persistent engine meshes with revisions; all operations are
engine-side transactions on stored topology. Swift pulls the committed
snapshot back (`applyEngineEdit`).

### 2. Quadratic face-group expansion
Swift `faceGroup` repeatedly rescanned the mesh and quantized positions,
giving O(faces²)-class behaviour on large meshes.
**Fix:** engine edge-adjacency flood fill (linear) with coplanarity test;
workspace face picking expands through `triomesh_engine_face_group`.

### 3. Float-distance vertex identity (`near_point`)
Edge bevel and connected-vertex logic compared positions by float
distance, which is fragile under transforms and precision.
**Fix:** connectivity is by vertex index via edge→face maps; quantized
position classes (`llround(pos*10000)`) are used only for split-vertex
seams. No float-distance comparisons remain in the engine edit paths.

### 4. No transactional guarantee
A failed or partial Swift edit could leave geometry and undo history
inconsistent.
**Fix:** copy → edit → recalc normals → validate → commit. Failure leaves
the engine mesh byte-identical (native tests assert this) and registers
no undo entry; Swift additionally verifies the revision bumped before
touching state.

### 5. No detailed mesh validation
Validation checked counts/finiteness only; degenerate faces,
non-manifold edges, boundary edges, disconnected components and isolated
vertices were invisible.
**Fix:** `validate_detailed` with fatal vs reported classes (see
`docs/ARCHITECTURE.md`), exercised by native fixtures for open, closed,
disconnected, degenerate and non-manifold meshes.

### 6. Sculpting was Swift-side and unvalidated
Linear falloff, no normal recomputation, no validation, no strength clamp.
**Fix:** engine sculpt stamps with smoothstep falloff, strength 0–8,
pressure/altitude shaping in the workspace, normal recalculation and
transactional validation; one undo entry per gesture.

### 7. Object picking used primitive bounds only
Imported meshes could not be picked mesh-accurately.
**Fix:** per-revision BVH in the engine; triangle/vertex/edge picking
over real geometry, with Swift fallbacks retained.

### 8. Engine mirror never received stored/imported meshes
`syncEngineMirror` only added primitives, so imported geometry was not
engine-resident and could not be edited by the engine.
**Fix:** full sync — `createMeshObject` for new stored meshes, `setMesh`
when the stored snapshot diverged; OBJ import is engine-validated before
acceptance.

### 9. No engine size limits on persistent meshes
**Fix:** 1M verts / 3M indices per mesh, 10k objects, 5M total verts,
checked before allocation; legacy stateless caps unchanged.

### 10. CI ran with `permissions: write-all`
Both workflows granted every scope.
**Fix:** `contents: read` in `ci.yml` and `release.yml`; Dependabot
PR #8 (`upload-artifact` v4→v7) merged and aligned. PR #6
(`setup-python` v5→v7) was conflicting after Phase 3 landed; it was
rebased (keeping checkout v7.0.1 from main), verified green, and
merged as `45a6d31`.

### 11. Stale documentation claims
README stated topology edits were "still future work" while
`RELEASE_STATUS.md` claimed engine topology edits already existed.
**Fix:** both updated to the Phase 3 reality; architecture, format,
performance and audit docs added.

## Remaining limitations (honest list)

1. **iOS verification completed via CI.** Branch CI run 53191828902 is
   fully green (build, analyzer, 39 unit tests incl. 10 new Phase 3
   tests, XCUITest iPhone + iPad with screenshot artifacts). Physical
   device verification remains unavailable and is not claimed.
2. **Mirror divergence heuristic.** `syncEngineMirror` detects divergence
   by counts + indices + first vertex. A hypothetical mutation touching
   only other vertices' positions would be missed; all real paths
   (undo/redo/import/load) re-sync from project state.
3. **Swift `MeshEditing` retained.** Kept as fallback and legacy-test
   surface; removal awaits test migration in a later phase.
4. **Sculpt centre-finding** still uses Swift closest-vertex; deformation
   is engine-side.
5. **Snapshot caps tighter than engine caps** (see `PROJECT_FORMAT.md`):
   meshes beyond 300k verts/240k indices can be edited in-engine but
   cannot be persisted in v1 without a format revision.
6. **Dependabot PR #6** (`setup-python` v7): resolved — rebased onto post-Phase-3 main, CI green (run 53198827158), merged as `45a6d31`.
7. **File split (3J) deferred.** `ContentView.swift` remains large;
   splitting `WorkspaceScene`/`SceneModels` was judged higher-risk than
   valuable mid-phase and is left as follow-up work.
8. **Release signing** still requires Apple Developer secrets; not
   fabricated or bypassed.
