# TRIOMESH Project Format — `.triomesh` v1 (unchanged by Phase 3)

The on-disk format is **unchanged in Phase 3**. Format version remains
**1** (`"format": "triomesh-project"`, `"version": 1`); no migration is
required and every pre-Phase-3 project loads identically. The JSON schema
lives at `engine/project-format.schema.json` and is validated in CI with
`python3 -m json.tool`.

## Envelope

```json
{
  "format": "triomesh-project",
  "version": 1,
  "metadata": {
    "selectedObjectID": "<uuid-or-null>",
    "viewport": { "...": "optional viewport settings" }
  },
  "scene": { "objects": [ /* SceneObject */ ] }
}
```

Each `SceneObject` carries `id`, `kind`, `name`, `position`, `rotation`,
`scale`, `material`, and an optional `mesh` snapshot:

```json
"mesh": { "xyzn": [/* x,y,z,nx,ny,nz per vertex */], "indices": [/* uint32 */] }
```

## Phase 3 semantics of the stored mesh

- The stored `mesh` is a **persistence snapshot** of engine-authoritative
  geometry. The C++ engine owns the live editable mesh; Swift writes the
  committed engine snapshot into the project on every successful edit.
- On load/import, stored geometry is validated by the engine
  (`triomesh_engine_validate_buffers`) before it is accepted and mirrored
  into a persistent engine object. Structurally invalid stored meshes are
  rejected with a typed `EngineError` instead of entering the scene.
- Boundary edges, disconnected components and duplicate positions are
  **reported, not rejected**: legacy projects containing open imported
  meshes continue to load and remain editable.

## Size limits

| Check | Limit | Enforced by |
|---|---|---|
| Stored vertices (`xyzn` floats) | ≤ 1,800,000 floats (300k verts) | Swift `StoredMesh.isValid` |
| Stored indices | ≤ 240,000, multiple of 3, all in range | Swift `StoredMesh.isValid` |
| Persistent engine mesh | 1M verts / 3M indices | C++ (`LIMIT_EXCEEDED`) |
| Objects per project/engine | 10,000 (engine) | C++ + Swift validation |

The Swift snapshot caps are intentionally tighter than the engine caps:
the file format remains the conservative v1 envelope, while the engine
can hold larger working meshes during a session. A mesh that exceeds the
snapshot caps after an engine edit still exists in the engine; saving it
would fail validation rather than silently truncating — this is a known
Phase 3 limitation, not a silent data-loss path.

## Compatibility guarantees

- v1 projects written before Phase 3 load, validate and edit unchanged.
- v1 projects written after Phase 3 edits contain plain `xyzn`/`indices`
  snapshots readable by any v1 reader.
- `Phase3EngineTests.testEngineEditSurvivesTriomeshV1RoundTrip` covers
  edit → save → reload → re-edit and asserts byte-equal snapshots.
