#ifndef TRIOMESH_ENGINE_H
#define TRIOMESH_ENGINE_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/*
 * ABI v2 is preserved exactly: every v2 declaration below keeps its name,
 * signature and semantics. Phase 3 adds functions and statuses only; it does
 * not change, remove or repurpose any v2 symbol, struct layout or enum value.
 * New functionality is therefore usable only by callers that check
 * TRIOMESH_ENGINE_ABI_VERSION / triomesh_engine_info and feature flags, while
 * existing v2 consumers continue to link and run unchanged.
 */
#define TRIOMESH_ENGINE_ABI_VERSION 2u
#define TRIOMESH_PROJECT_FORMAT_VERSION 1u

typedef struct triomesh_engine_handle triomesh_engine_handle;

typedef enum triomesh_status {
    TRIOMESH_STATUS_OK = 0,
    TRIOMESH_STATUS_INVALID_ARGUMENT = 1,
    TRIOMESH_STATUS_UNSUPPORTED_VERSION = 2,
    TRIOMESH_STATUS_INTERNAL_ERROR = 3,
    TRIOMESH_STATUS_NOT_FOUND = 4,
    /* Phase 3 additions (appended; existing values unchanged). */
    TRIOMESH_STATUS_INVALID_MESH = 5,
    TRIOMESH_STATUS_TRANSACTION_CONFLICT = 6,
    TRIOMESH_STATUS_LIMIT_EXCEEDED = 7
} triomesh_status;

/* Phase 3 feature flags, reported in triomesh_engine_info.feature_flags. */
#define TRIOMESH_FEATURE_PERSISTENT_MESHES 0x00000001u
#define TRIOMESH_FEATURE_TOPOLOGY_VALIDATION 0x00000002u
#define TRIOMESH_FEATURE_FACE_OPERATIONS 0x00000004u
#define TRIOMESH_FEATURE_SCULPTING 0x00000008u
#define TRIOMESH_FEATURE_TRANSACTIONS 0x00000010u
#define TRIOMESH_FEATURE_PICKING 0x00000020u
#define TRIOMESH_FEATURE_ALL_PHASE3 0x0000003fu

typedef enum triomesh_primitive_type {
    TRIOMESH_PRIMITIVE_CUBE = 1,
    TRIOMESH_PRIMITIVE_SPHERE = 2,
    TRIOMESH_PRIMITIVE_CONE = 3
} triomesh_primitive_type;

typedef struct triomesh_engine_info {
    uint32_t abi_version;
    uint32_t project_format_version;
    /* Phase 3: appended field. v2 callers that allocate only the two v2
     * fields must be passed a struct they sized for ABI v2; Phase 3 callers
     * zero-initialise the struct and read feature_flags only when the call
     * succeeds. The engine writes feature_flags unconditionally on success,
     * so Phase 3 callers must allocate the full struct. */
    uint32_t feature_flags;
    uint32_t reserved;
} triomesh_engine_info;

typedef struct triomesh_mesh_info {
    uint64_t object_id;
    uint32_t primitive_type;
    uint32_t vertex_count;
    uint32_t face_count;
} triomesh_mesh_info;

/* Phase 3 validation report. Counts are exact for the validated mesh. */
typedef struct triomesh_validation_report {
    uint32_t vertex_count;
    uint32_t edge_count;
    uint32_t face_count;
    uint32_t boundary_edge_count;
    uint32_t non_manifold_edge_count;
    uint32_t degenerate_face_count;
    uint32_t invalid_index_count;
    uint32_t non_finite_count;
    uint32_t duplicate_vertex_count;
    uint32_t component_count;
    uint32_t isolated_vertex_count;
    uint32_t flags;
} triomesh_validation_report;

#define TRIOMESH_VALIDATION_BOUNDARY_EDGES 0x00000001u
#define TRIOMESH_VALIDATION_NON_MANIFOLD 0x00000002u
#define TRIOMESH_VALIDATION_DEGENERATE 0x00000004u
#define TRIOMESH_VALIDATION_INVALID_INDICES 0x00000008u
#define TRIOMESH_VALIDATION_NON_FINITE 0x00000010u
#define TRIOMESH_VALIDATION_DUPLICATES 0x00000020u
#define TRIOMESH_VALIDATION_DISCONNECTED 0x00000040u
#define TRIOMESH_VALIDATION_ISOLATED_VERTICES 0x00000080u

/*
 * Interleaved render vertex: position + normal, 6 floats, no padding.
 * Positions and normals are finite; normals are unit length.
 */
typedef struct triomesh_vertex {
    float x;
    float y;
    float z;
    float nx;
    float ny;
    float nz;
} triomesh_vertex;

/*
 * Validated mesh snapshot. The engine allocates vertices/indices; the caller
 * owns them after a successful get and must release them exactly once with
 * triomesh_engine_release_mesh_buffers. Never free them directly and never
 * mutate them.
 */
typedef struct triomesh_mesh_buffers {
    triomesh_vertex *vertices;
    uint32_t *indices;
    uint32_t vertex_count;
    uint32_t index_count;
} triomesh_mesh_buffers;

/* Engine operations synchronize internally. Never destroy a handle while in use. */
triomesh_status triomesh_engine_get_info(triomesh_engine_info *out_info);
triomesh_status triomesh_engine_create(triomesh_engine_handle **out_engine);
void triomesh_engine_destroy(triomesh_engine_handle *engine);
triomesh_status triomesh_engine_add_primitive(
    triomesh_engine_handle *engine,
    triomesh_primitive_type primitive,
    const char *name,
    uint64_t *out_object_id
);
triomesh_status triomesh_engine_remove_object(
    triomesh_engine_handle *engine,
    uint64_t object_id
);
triomesh_status triomesh_engine_get_mesh_info(
    triomesh_engine_handle *engine,
    uint64_t object_id,
    triomesh_mesh_info *out_info
);
triomesh_status triomesh_engine_get_object_count(
    triomesh_engine_handle *engine,
    uint64_t *out_count
);
triomesh_status triomesh_engine_get_mesh_buffers(
    triomesh_engine_handle *engine,
    uint64_t object_id,
    triomesh_mesh_buffers *out_buffers
);
triomesh_status triomesh_engine_get_primitive_buffers(
    triomesh_engine_handle *engine,
    triomesh_primitive_type primitive,
    triomesh_mesh_buffers *out_buffers
);
void triomesh_engine_release_mesh_buffers(triomesh_mesh_buffers *buffers);

/* Topology edits allocate a new snapshot. The caller releases it once. */
triomesh_status triomesh_engine_bevel_edge(
    triomesh_engine_handle *engine,
    const triomesh_vertex *vertices,
    uint32_t vertex_count,
    const uint32_t *indices,
    uint32_t index_count,
    uint32_t edge_start,
    uint32_t edge_end,
    float amount,
    triomesh_mesh_buffers *out_buffers
);
triomesh_status triomesh_engine_move_vertex(
    triomesh_engine_handle *engine,
    const triomesh_vertex *vertices,
    uint32_t vertex_count,
    const uint32_t *indices,
    uint32_t index_count,
    uint32_t vertex_index,
    float x,
    float y,
    float z,
    triomesh_mesh_buffers *out_buffers
);
triomesh_status triomesh_engine_smooth_mesh(
    triomesh_engine_handle *engine,
    const triomesh_vertex *vertices,
    uint32_t vertex_count,
    const uint32_t *indices,
    uint32_t index_count,
    triomesh_mesh_buffers *out_buffers
);
triomesh_status triomesh_engine_inflate_mesh(
    triomesh_engine_handle *engine,
    const triomesh_vertex *vertices,
    uint32_t vertex_count,
    const uint32_t *indices,
    uint32_t index_count,
    float distance,
    triomesh_mesh_buffers *out_buffers
);

/* ------------------------------------------------------------------ */
/* Phase 3: persistent editable meshes, topology, transactions.       */
/* All functions below are additive. On any non-OK status the target  */
/* mesh (if any) is left byte-for-byte unchanged.                     */
/* ------------------------------------------------------------------ */

/* Creates a persistent mesh object from caller-supplied geometry.
 * The engine validates and copies the data; the caller keeps ownership of
 * the input buffers. Limits: 1,000,000 vertices / 3,000,000 indices per
 * mesh, 10,000 objects per engine. */
triomesh_status triomesh_engine_create_mesh_object(
    triomesh_engine_handle *engine,
    const char *name,
    const triomesh_vertex *vertices,
    uint32_t vertex_count,
    const uint32_t *indices,
    uint32_t index_count,
    uint64_t *out_object_id
);

/* Replaces a persistent mesh's geometry atomically after validation. */
triomesh_status triomesh_engine_set_mesh_buffers(
    triomesh_engine_handle *engine,
    uint64_t object_id,
    const triomesh_vertex *vertices,
    uint32_t vertex_count,
    const uint32_t *indices,
    uint32_t index_count
);

/* Validates a caller-supplied mesh without storing it. */
triomesh_status triomesh_engine_validate_buffers(
    const triomesh_vertex *vertices,
    uint32_t vertex_count,
    const uint32_t *indices,
    uint32_t index_count,
    triomesh_validation_report *out_report
);

/* Validates a persistent engine mesh and fills its report. Boundary and
 * disconnected components are reported, not treated as errors. */
triomesh_status triomesh_engine_validate_object(
    triomesh_engine_handle *engine,
    uint64_t object_id,
    triomesh_validation_report *out_report
);

/* Monotonic revision of a persistent mesh; increments on every committed
 * mutation. Used for optimistic transaction conflict detection. */
triomesh_status triomesh_engine_get_mesh_revision(
    triomesh_engine_handle *engine,
    uint64_t object_id,
    uint64_t *out_revision
);

/* Face operations on persistent meshes. face_indices are triangle indices
 * into the object's index buffer. Results are validated before commit; on
 * failure the mesh is unchanged. out_face_count (if non-NULL) receives the
 * triangle count of the resulting mesh. */
triomesh_status triomesh_engine_extrude_faces(
    triomesh_engine_handle *engine,
    uint64_t object_id,
    const uint32_t *face_indices,
    uint32_t face_count,
    float distance,
    uint32_t *out_face_count
);
triomesh_status triomesh_engine_inset_faces(
    triomesh_engine_handle *engine,
    uint64_t object_id,
    const uint32_t *face_indices,
    uint32_t face_count,
    float amount,
    uint32_t *out_face_count
);
triomesh_status triomesh_engine_bevel_faces(
    triomesh_engine_handle *engine,
    uint64_t object_id,
    const uint32_t *face_indices,
    uint32_t face_count,
    float amount,
    uint32_t *out_face_count
);
triomesh_status triomesh_engine_subdivide_faces(
    triomesh_engine_handle *engine,
    uint64_t object_id,
    const uint32_t *face_indices,
    uint32_t face_count,
    uint32_t *out_face_count
);
triomesh_status triomesh_engine_subdivide_mesh(
    triomesh_engine_handle *engine,
    uint64_t object_id,
    uint32_t *out_face_count
);

/* Persistent-object versions of the v2 stateless edits. */
triomesh_status triomesh_engine_bevel_object_edge(
    triomesh_engine_handle *engine,
    uint64_t object_id,
    uint32_t edge_start,
    uint32_t edge_end,
    float amount
);
triomesh_status triomesh_engine_move_object_vertex(
    triomesh_engine_handle *engine,
    uint64_t object_id,
    uint32_t vertex_index,
    float x,
    float y,
    float z
);
triomesh_status triomesh_engine_smooth_object(
    triomesh_engine_handle *engine,
    uint64_t object_id,
    float strength
);
triomesh_status triomesh_engine_inflate_object(
    triomesh_engine_handle *engine,
    uint64_t object_id,
    float distance
);
triomesh_status triomesh_engine_recalculate_normals(
    triomesh_engine_handle *engine,
    uint64_t object_id
);

/* Brush sculpting on a persistent mesh, in local (object) space.
 * center is the brush centre (typically the picked surface point), delta
 * the local-space displacement for this stamp, radius the brush radius,
 * strength a multiplier clamped to [0, 8]. Falloff is smoothstep over the
 * radius. Only vertices referenced by faces are moved; normals are
 * recalculated and the result validated before commit. */
typedef struct triomesh_sculpt_params {
    float center_x;
    float center_y;
    float center_z;
    float delta_x;
    float delta_y;
    float delta_z;
    float radius;
    float strength;
} triomesh_sculpt_params;

triomesh_status triomesh_engine_sculpt_object(
    triomesh_engine_handle *engine,
    uint64_t object_id,
    const triomesh_sculpt_params *params
);

/* Topology-aware face group: flood fill from a seed triangle across edges
 * shared (by vertex index) with coplanar neighbours (normal dot > 0.98).
 * Runs in linear time using an edge->face adjacency table.
 * out_groups (engine-allocated, released with triomesh_engine_release_uint32s)
 * receives sorted triangle indices; out_count receives their number. */
triomesh_status triomesh_engine_face_group(
    triomesh_engine_handle *engine,
    uint64_t object_id,
    uint32_t seed_triangle,
    uint32_t **out_groups,
    uint32_t *out_count
);
void triomesh_engine_release_uint32s(uint32_t *values);

/* Ray picking in local space against a persistent mesh. The caller supplies
 * the ray already transformed into object space (origin + direction, any
 * non-zero direction length). Returns TRIOMESH_STATUS_NOT_FOUND on a miss. */
triomesh_status triomesh_engine_pick_triangle(
    triomesh_engine_handle *engine,
    uint64_t object_id,
    float origin_x,
    float origin_y,
    float origin_z,
    float direction_x,
    float direction_y,
    float direction_z,
    uint32_t *out_triangle,
    float *out_distance
);
triomesh_status triomesh_engine_pick_vertex(
    triomesh_engine_handle *engine,
    uint64_t object_id,
    float origin_x,
    float origin_y,
    float origin_z,
    float direction_x,
    float direction_y,
    float direction_z,
    float max_radial_distance,
    uint32_t *out_vertex,
    float *out_distance
);
triomesh_status triomesh_engine_pick_edge(
    triomesh_engine_handle *engine,
    uint64_t object_id,
    float origin_x,
    float origin_y,
    float origin_z,
    float direction_x,
    float direction_y,
    float direction_z,
    float max_radial_distance,
    uint32_t *out_start,
    uint32_t *out_end,
    float *out_distance
);

#ifdef __cplusplus
}
#endif

#endif
