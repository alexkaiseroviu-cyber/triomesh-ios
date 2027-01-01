# TRIOMESH iOS — Architecture (Phase 3)

Phase 3 turns the native engine from a stateless buffer transformer into a
**topology-aware, persistent geometry engine**. The app shell (SwiftUI,
MetalKit, gestures, documents) is unchanged; only the ownership of editable
geometry moved into C++.

## Ownership

| Layer | Owns | Does not own |
|---|---|---|
| C++ engine (`engine/src/engine.cpp`) | Authoritative editable meshes: vertices, indices, revisions, topology, validation, transactions, BVH | UI state, transforms, materials, persistence |
| Swift wrapper (`TriomeshEngine.swift`) | C ABI marshaling, `EngineError` mapping, copying snapshots out of engine memory | Geometry algorithms |
| `WorkspaceScene` (`ContentView.swift`) | UI state, selection, undo snapshots, `.triomesh` persistence snapshots, engine mirroring | Modeling algorithms (delegates to engine) |
| MetalKit (`MetalViewport.swift`) | Rendering engine snapshots | Editable geometry truth |

`StoredMesh` in a `.triomesh` v1 project is a **persistence snapshot only**.
After any successful engine edit the workspace pulls the committed engine
snapshot into `StoredMesh` (`applyEngineEdit`), so the file always reflects
engine-authoritative geometry. On import/undo/redo/project load,
`syncEngineMirror` pushes stored geometry back into the engine with
`setMesh` (or creates a persistent object) whenever it has diverged.

## Engine design

### Persistent objects and revisions

Each engine object created via `triomesh_engine_create_mesh_object` (or
`add_primitive`) stores its mesh plus a monotonically increasing
`revision` starting at 1. Every committed edit increments the revision and
invalidates the cached BVH. Swift uses the revision as a defensive check:
an operation that reports success without a revision bump is treated as a
transaction conflict and touches neither Swift state nor undo history.

### Transactions

All persistent edits run through one path:

```
copy mesh → apply edit → recalculate normals → validate_detailed
→ commit (swap buffers, revision++) ; any failure leaves the stored
mesh byte-identical and returns a typed status.
```

Statuses are additive to ABI v2: `5 = INVALID_MESH`, `6 = TRANSACTION_CONFLICT`,
`7 = LIMIT_EXCEEDED`. Failures surface in Swift as `EngineError` with a
user-facing `statusMessage`; no undo entry is registered for failed edits.

### Topology and validation

Connectivity is by **vertex index** (edge → face map keyed by
`(minIndex << 32) | maxIndex`). Quantized position classes
(`llround(pos * 10000)`) are used only to recognise split-vertex seams
for connected vertex moves and edge bevels — never as primary connectivity,
and never float-distance comparisons.

`validate_detailed` reports:

- **Fatal** (rejects the mesh): out-of-range indices, non-finite
  positions/normals, zero normals, degenerate faces (relative area ≤ 1e-7),
  non-manifold edges (edge shared by > 2 faces).
- **Reported, non-fatal**: boundary edges, disconnected components
  (union-find over faces), duplicate positions, isolated vertices.

### Operations (all in C++, all transactional)

Face extrude / inset / bevel (single transaction: inset then extrude) /
subdivide faces and whole mesh; edge bevel; connected-vertex move;
smooth (strength 0–1 blend toward neighbour average); inflate along
normals; normal recalculation; sculpt stamps (smoothstep falloff,
strength clamped 0–8, referenced vertices only); adjacency-based
coplanar face groups (edge-adjacency flood fill, normal dot > 0.98 —
linear, replacing the previous quadratic Swift scan).

### Picking

A flat BVH is built lazily per (object, revision) and cached in the
engine. `pick_triangle` is Möller–Trumbore over the BVH; vertex and edge
picking measure distance to the ray over real vertices/edges. Picking is
therefore mesh-accurate for imported geometry, not bounding-box based.
Swift retains local fallbacks if the engine is unavailable.

### Limits (validated before allocation)

| Limit | Value |
|---|---|
| Vertices per persistent mesh | 1,000,000 |
| Indices per persistent mesh | 3,000,000 |
| Objects per engine | 10,000 |
| Total vertices per engine | 5,000,000 |
| Legacy stateless buffers | 200,000 verts / 240,000 indices (unchanged) |

Exceeding a limit returns `LIMIT_EXCEEDED` before any large allocation.

## ABI compatibility

C ABI **v2 is preserved**. Phase 3 is purely additive: new functions, new
status codes, and one appended field (`feature_flags`) at the end of
`triomesh_engine_info`. Old callers that ignore the new field and never
call the new functions remain source- and binary-compatible.
`scripts/check-engine-abi.py` guards the contract in CI/pre-commit.
Feature bits (`TRIOMESH_FEATURE_*`, mask `0x3f`) let Swift detect engine
capabilities at runtime.

## Swift compatibility layer

`MeshEditing` in `StudioMath.swift` (extrude/inset/bevel/subdivide/
faceGroup/closest-*) is retained as a fallback and as the surface the
legacy `StudioMathTests` exercise directly. The workspace prefers the
engine for every modeling operation; the Swift implementations are no
longer on the primary path. They are candidates for removal in a later
phase once tests are migrated.

## Undo model

Undo snapshots remain Swift-side `WorkspaceSnapshot`s (100-entry cap,
gesture coalescing via `beginContinuousEdit`/`endContinuousEdit`), exactly
as before Phase 3. Because `applyEngineEdit` registers the pre-edit
snapshot only after a committed engine edit, undo restores the exact
pre-edit geometry, and `syncEngineMirror` re-pushes it into the engine.

## Known limitations

- `syncEngineMirror` divergence detection compares counts, indices and
  the first vertex; a divergence confined to other vertices' positions
  with identical counts/indices would be missed. Undo/redo/import paths
  always re-sync through project state, so this affects only hypothetical
  out-of-band mutation.
- Sculpt hit-testing in the workspace still uses the Swift closest-vertex
  fallback to find the brush centre; the deformation itself is fully
  engine-side.
- No compute-shader geometry path; edits are CPU transactions by design.
