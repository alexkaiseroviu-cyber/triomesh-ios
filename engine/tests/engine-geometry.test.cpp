#ifdef NDEBUG
#undef NDEBUG
#endif

#include "triomesh/engine.h"

#include <cassert>
#include <cmath>
#include <cstdint>
#include <iostream>
#include <set>
#include <vector>

namespace {

triomesh_vertex v(float x, float y, float z) {
    return {x, y, z, 0.0f, 1.0f, 0.0f};
}

bool buffers_equal(const triomesh_mesh_buffers &a, const triomesh_mesh_buffers &b) {
    if (a.vertex_count != b.vertex_count || a.index_count != b.index_count) {
        return false;
    }
    for (uint32_t i = 0; i < a.vertex_count; ++i) {
        const triomesh_vertex &x = a.vertices[i];
        const triomesh_vertex &y = b.vertices[i];
        if (x.x != y.x || x.y != y.y || x.z != y.z || x.nx != y.nx || x.ny != y.ny || x.nz != y.nz) {
            return false;
        }
    }
    for (uint32_t i = 0; i < a.index_count; ++i) {
        if (a.indices[i] != b.indices[i]) {
            return false;
        }
    }
    return true;
}

void assert_snapshot_valid(const triomesh_mesh_buffers &buffers) {
    assert(buffers.vertices != nullptr && buffers.indices != nullptr);
    assert(buffers.vertex_count > 0 && buffers.index_count > 0);
    assert(buffers.index_count % 3 == 0);
    for (uint32_t i = 0; i < buffers.vertex_count; ++i) {
        const triomesh_vertex &vertex = buffers.vertices[i];
        assert(std::isfinite(vertex.x) && std::isfinite(vertex.y) && std::isfinite(vertex.z));
        assert(std::isfinite(vertex.nx) && std::isfinite(vertex.ny) && std::isfinite(vertex.nz));
        const float length = std::sqrt(vertex.nx * vertex.nx + vertex.ny * vertex.ny + vertex.nz * vertex.nz);
        assert(length > 0.9f && length < 1.1f);
    }
    for (uint32_t i = 0; i < buffers.index_count; ++i) {
        assert(buffers.indices[i] < buffers.vertex_count);
    }
}

uint64_t make_object(triomesh_engine_handle *engine, const char *name,
                     const std::vector<triomesh_vertex> &vertices,
                     const std::vector<uint32_t> &indices) {
    uint64_t id = 0;
    assert(triomesh_engine_create_mesh_object(engine, name, vertices.data(),
                                              static_cast<uint32_t>(vertices.size()),
                                              indices.data(),
                                              static_cast<uint32_t>(indices.size()), &id) == TRIOMESH_STATUS_OK);
    assert(id != 0);
    return id;
}

triomesh_mesh_buffers snapshot(triomesh_engine_handle *engine, uint64_t id) {
    triomesh_mesh_buffers buffers{};
    assert(triomesh_engine_get_mesh_buffers(engine, id, &buffers) == TRIOMESH_STATUS_OK);
    assert_snapshot_valid(buffers);
    return buffers;
}

void assert_object_valid(triomesh_engine_handle *engine, uint64_t id) {
    triomesh_validation_report report{};
    assert(triomesh_engine_validate_object(engine, id, &report) == TRIOMESH_STATUS_OK);
    assert(report.degenerate_face_count == 0);
    assert(report.non_manifold_edge_count == 0);
    assert(report.invalid_index_count == 0);
    assert(report.non_finite_count == 0);
}

void release(triomesh_mesh_buffers &buffers) {
    triomesh_engine_release_mesh_buffers(&buffers);
}

/* Open quad: two triangles, boundary edges, one component. */
void quad_fixture(std::vector<triomesh_vertex> &vertices, std::vector<uint32_t> &indices) {
    vertices = {v(0, 0, 0), v(1, 0, 0), v(1, 1, 0), v(0, 1, 0)};
    indices = {0, 1, 2, 0, 2, 3};
}

/* Closed tetrahedron. */
void tetra_fixture(std::vector<triomesh_vertex> &vertices, std::vector<uint32_t> &indices) {
    vertices = {v(0, 0, 0), v(1, 0, 0), v(0, 1, 0), v(0, 0, 1)};
    indices = {0, 2, 1, 0, 1, 3, 0, 3, 2, 1, 2, 3};
}

}  // namespace

int main() {
    triomesh_engine_handle *engine = nullptr;
    assert(triomesh_engine_create(&engine) == TRIOMESH_STATUS_OK);

    /* Feature flags advertise Phase 3. */
    triomesh_engine_info info{};
    assert(triomesh_engine_get_info(&info) == TRIOMESH_STATUS_OK);
    assert(info.abi_version == 2);
    assert((info.feature_flags & TRIOMESH_FEATURE_ALL_PHASE3) == TRIOMESH_FEATURE_ALL_PHASE3);

    /* ---- Validation fixtures ---- */
    {
        std::vector<triomesh_vertex> vertices;
        std::vector<uint32_t> indices;
        quad_fixture(vertices, indices);
        triomesh_validation_report report{};
        assert(triomesh_engine_validate_buffers(vertices.data(), 4, indices.data(), 6, &report) == TRIOMESH_STATUS_OK);
        assert(report.vertex_count == 4 && report.face_count == 2);
        assert(report.edge_count == 5);
        assert(report.boundary_edge_count == 4);
        assert(report.component_count == 1);
        assert((report.flags & TRIOMESH_VALIDATION_BOUNDARY_EDGES) != 0);
    }
    {
        std::vector<triomesh_vertex> vertices;
        std::vector<uint32_t> indices;
        tetra_fixture(vertices, indices);
        triomesh_validation_report report{};
        assert(triomesh_engine_validate_buffers(vertices.data(), 4, indices.data(), 12, &report) == TRIOMESH_STATUS_OK);
        assert(report.boundary_edge_count == 0);
        assert(report.component_count == 1);
        assert(report.degenerate_face_count == 0);
    }
    {
        /* Two disconnected tetrahedra. */
        std::vector<triomesh_vertex> vertices;
        std::vector<uint32_t> indices;
        tetra_fixture(vertices, indices);
        std::vector<triomesh_vertex> second;
        std::vector<uint32_t> second_indices;
        tetra_fixture(second, second_indices);
        for (auto &vertex : second) {
            vertex.x += 5.0f;
        }
        const uint32_t offset = static_cast<uint32_t>(vertices.size());
        vertices.insert(vertices.end(), second.begin(), second.end());
        for (const uint32_t index : second_indices) {
            indices.push_back(index + offset);
        }
        triomesh_validation_report report{};
        assert(triomesh_engine_validate_buffers(vertices.data(), static_cast<uint32_t>(vertices.size()),
                                                indices.data(), static_cast<uint32_t>(indices.size()),
                                                &report) == TRIOMESH_STATUS_OK);
        assert(report.component_count == 2);
        assert((report.flags & TRIOMESH_VALIDATION_DISCONNECTED) != 0);
    }
    {
        /* Degenerate triangle: collinear points. */
        std::vector<triomesh_vertex> vertices = {v(0, 0, 0), v(1, 0, 0), v(2, 0, 0)};
        std::vector<uint32_t> indices = {0, 1, 2};
        triomesh_validation_report report{};
        assert(triomesh_engine_validate_buffers(vertices.data(), 3, indices.data(), 3, &report) ==
               TRIOMESH_STATUS_INVALID_MESH);
        assert(report.degenerate_face_count == 1);
        /* And it cannot be stored. */
        uint64_t id = 0;
        assert(triomesh_engine_create_mesh_object(engine, "Degenerate", vertices.data(), 3, indices.data(), 3, &id) ==
               TRIOMESH_STATUS_INVALID_MESH);
        assert(id == 0);
    }
    {
        /* Non-manifold edge: three triangles sharing one edge. */
        std::vector<triomesh_vertex> vertices = {v(0, 0, 0), v(1, 0, 0), v(0.5f, 1, 0), v(0.5f, 0, 1), v(0.5f, -1, 0)};
        std::vector<uint32_t> indices = {0, 1, 2, 0, 1, 3, 1, 0, 4};
        triomesh_validation_report report{};
        assert(triomesh_engine_validate_buffers(vertices.data(), 5, indices.data(), 9, &report) ==
               TRIOMESH_STATUS_INVALID_MESH);
        assert(report.non_manifold_edge_count >= 1);
    }
    {
        /* Invalid index, non-finite coordinate, zero normal. */
        std::vector<triomesh_vertex> vertices = {v(0, 0, 0), v(1, 0, 0), v(0, 1, 0)};
        std::vector<uint32_t> bad_index = {0, 1, 7};
        triomesh_validation_report report{};
        assert(triomesh_engine_validate_buffers(vertices.data(), 3, bad_index.data(), 3, &report) ==
               TRIOMESH_STATUS_INVALID_MESH);
        assert(report.invalid_index_count == 1);

        std::vector<triomesh_vertex> nan_vertices = vertices;
        nan_vertices[0].x = std::nanf("");
        std::vector<uint32_t> good = {0, 1, 2};
        assert(triomesh_engine_validate_buffers(nan_vertices.data(), 3, good.data(), 3, &report) ==
               TRIOMESH_STATUS_INVALID_MESH);
        assert(report.non_finite_count >= 1);

        std::vector<triomesh_vertex> zero_normal = vertices;
        zero_normal[1].nx = 0.0f;
        zero_normal[1].ny = 0.0f;
        zero_normal[1].nz = 0.0f;
        assert(triomesh_engine_validate_buffers(zero_normal.data(), 3, good.data(), 3, &report) ==
               TRIOMESH_STATUS_INVALID_MESH);
    }
    {
        /* Duplicate positions are reported but storable (split vertices). */
        std::vector<triomesh_vertex> vertices = {v(0, 0, 0), v(1, 0, 0), v(1, 1, 0), v(0, 0, 0), v(1, 1, 0), v(0, 1, 0)};
        std::vector<uint32_t> indices = {0, 1, 2, 3, 4, 5};
        triomesh_validation_report report{};
        assert(triomesh_engine_validate_buffers(vertices.data(), 6, indices.data(), 6, &report) == TRIOMESH_STATUS_OK);
        assert(report.duplicate_vertex_count == 2);
        const uint64_t id = make_object(engine, "SplitQuad", vertices, indices);
        triomesh_mesh_buffers snap = snapshot(engine, id);
        release(snap);
        assert(triomesh_engine_remove_object(engine, id) == TRIOMESH_STATUS_OK);
    }

    /* ---- Persistent primitives validate cleanly ---- */
    for (const auto primitive : {TRIOMESH_PRIMITIVE_CUBE, TRIOMESH_PRIMITIVE_SPHERE, TRIOMESH_PRIMITIVE_CONE}) {
        uint64_t id = 0;
        assert(triomesh_engine_add_primitive(engine, primitive, "Prim", &id) == TRIOMESH_STATUS_OK);
        assert_object_valid(engine, id);
        triomesh_mesh_buffers snap = snapshot(engine, id);
        release(snap);
        assert(triomesh_engine_remove_object(engine, id) == TRIOMESH_STATUS_OK);
    }

    /* ---- Face operations on an open quad ---- */
    {
        std::vector<triomesh_vertex> vertices;
        std::vector<uint32_t> indices;
        quad_fixture(vertices, indices);
        const uint64_t id = make_object(engine, "Quad", vertices, indices);

        uint32_t faces = 0;
        const uint32_t both[2] = {0, 1};
        assert(triomesh_engine_extrude_faces(engine, id, both, 2, 0.3f, &faces) == TRIOMESH_STATUS_OK);
        assert(faces == 10); /* 2 capped + 8 side */
        assert_object_valid(engine, id);
        triomesh_mesh_buffers extruded = snapshot(engine, id);
        assert(extruded.vertex_count == 8);
        release(extruded);

        /* Failed operations are transactional: snapshot identical after. */
        triomesh_mesh_buffers before = snapshot(engine, id);
        uint64_t revision_before = 0;
        assert(triomesh_engine_get_mesh_revision(engine, id, &revision_before) == TRIOMESH_STATUS_OK);
        const uint32_t bad_face[1] = {9999};
        assert(triomesh_engine_extrude_faces(engine, id, bad_face, 1, 0.3f, nullptr) ==
               TRIOMESH_STATUS_INVALID_ARGUMENT);
        assert(triomesh_engine_extrude_faces(engine, id, both, 2, std::nanf(""), nullptr) ==
               TRIOMESH_STATUS_INVALID_ARGUMENT);
        assert(triomesh_engine_inset_faces(engine, id, both, 2, 0.99f, nullptr) ==
               TRIOMESH_STATUS_INVALID_ARGUMENT);
        triomesh_mesh_buffers after = snapshot(engine, id);
        assert(buffers_equal(before, after));
        uint64_t revision_after = 0;
        assert(triomesh_engine_get_mesh_revision(engine, id, &revision_after) == TRIOMESH_STATUS_OK);
        assert(revision_after == revision_before);
        release(before);
        release(after);
        assert(triomesh_engine_remove_object(engine, id) == TRIOMESH_STATUS_OK);
    }
    {
        std::vector<triomesh_vertex> vertices;
        std::vector<uint32_t> indices;
        quad_fixture(vertices, indices);
        const uint64_t id = make_object(engine, "QuadInset", vertices, indices);
        const uint32_t both[2] = {0, 1};
        uint32_t faces = 0;
        assert(triomesh_engine_inset_faces(engine, id, both, 2, 0.3f, &faces) == TRIOMESH_STATUS_OK);
        assert(faces == 10);
        assert_object_valid(engine, id);
        triomesh_mesh_buffers snap = snapshot(engine, id);
        release(snap);
        assert(triomesh_engine_remove_object(engine, id) == TRIOMESH_STATUS_OK);
    }
    {
        std::vector<triomesh_vertex> vertices;
        std::vector<uint32_t> indices;
        quad_fixture(vertices, indices);
        const uint64_t id = make_object(engine, "QuadBevel", vertices, indices);
        const uint32_t both[2] = {0, 1};
        uint32_t faces = 0;
        assert(triomesh_engine_bevel_faces(engine, id, both, 2, 0.2f, &faces) == TRIOMESH_STATUS_OK);
        assert(faces > 2);
        assert_object_valid(engine, id);
        triomesh_mesh_buffers snap = snapshot(engine, id);
        release(snap);
        assert(triomesh_engine_remove_object(engine, id) == TRIOMESH_STATUS_OK);
    }
    {
        std::vector<triomesh_vertex> vertices;
        std::vector<uint32_t> indices;
        quad_fixture(vertices, indices);
        const uint64_t id = make_object(engine, "QuadSubdivide", vertices, indices);
        uint32_t faces = 0;
        assert(triomesh_engine_subdivide_mesh(engine, id, &faces) == TRIOMESH_STATUS_OK);
        assert(faces == 8);
        assert_object_valid(engine, id);
        triomesh_mesh_buffers snap = snapshot(engine, id);
        assert(snap.vertex_count == 9); /* 4 corners + 5 edge midpoints */
        release(snap);
        /* Face subdivision of one triangle only. */
        const uint32_t one[1] = {0};
        assert(triomesh_engine_subdivide_faces(engine, id, one, 1, &faces) == TRIOMESH_STATUS_OK);
        assert(faces == 11);
        assert_object_valid(engine, id);
        assert(triomesh_engine_remove_object(engine, id) == TRIOMESH_STATUS_OK);
    }

    /* ---- Vertex / edge / mesh operations on persistent objects ---- */
    {
        std::vector<triomesh_vertex> roof = {v(0, 0, 0), v(1, 0, 0), v(0.5f, 0.5f, 0.4f), v(0.5f, -0.5f, 0.4f)};
        std::vector<uint32_t> indices = {0, 1, 2, 0, 1, 3};
        const uint64_t id = make_object(engine, "Roof", roof, indices);

        assert(triomesh_engine_bevel_object_edge(engine, id, 0, 1, 0.1f) == TRIOMESH_STATUS_OK);
        assert_object_valid(engine, id);
        triomesh_mesh_buffers beveled = snapshot(engine, id);
        assert(beveled.vertex_count == 8);
        release(beveled);

        assert(triomesh_engine_move_object_vertex(engine, id, 0, -0.25f, 0.1f, 0.0f) == TRIOMESH_STATUS_OK);
        assert_object_valid(engine, id);
        assert(triomesh_engine_move_object_vertex(engine, id, 999, 0, 0, 0) == TRIOMESH_STATUS_INVALID_ARGUMENT);

        assert(triomesh_engine_smooth_object(engine, id, 1.0f) == TRIOMESH_STATUS_OK);
        assert_object_valid(engine, id);
        assert(triomesh_engine_smooth_object(engine, id, 2.0f) == TRIOMESH_STATUS_INVALID_ARGUMENT);

        assert(triomesh_engine_inflate_object(engine, id, 0.05f) == TRIOMESH_STATUS_OK);
        assert_object_valid(engine, id);

        assert(triomesh_engine_recalculate_normals(engine, id) == TRIOMESH_STATUS_OK);
        assert_object_valid(engine, id);

        /* Sculpt: displacement near vertex 2 moves it; far vertices stay. */
        triomesh_mesh_buffers before_sculpt = snapshot(engine, id);
        triomesh_sculpt_params params{};
        params.center_x = before_sculpt.vertices[2].x;
        params.center_y = before_sculpt.vertices[2].y;
        params.center_z = before_sculpt.vertices[2].z;
        params.delta_x = 0.0f;
        params.delta_y = 0.2f;
        params.delta_z = 0.0f;
        params.radius = 0.25f;
        params.strength = 1.0f;
        assert(triomesh_engine_sculpt_object(engine, id, &params) == TRIOMESH_STATUS_OK);
        assert_object_valid(engine, id);
        triomesh_mesh_buffers after_sculpt = snapshot(engine, id);
        assert(std::fabs(after_sculpt.vertices[2].y - (before_sculpt.vertices[2].y + 0.2f)) < 0.001f);
        release(before_sculpt);
        release(after_sculpt);

        /* Invalid sculpt params fail without mutation. */
        triomesh_mesh_buffers stable = snapshot(engine, id);
        params.radius = -1.0f;
        assert(triomesh_engine_sculpt_object(engine, id, &params) == TRIOMESH_STATUS_INVALID_ARGUMENT);
        triomesh_mesh_buffers stable_after = snapshot(engine, id);
        assert(buffers_equal(stable, stable_after));
        release(stable);
        release(stable_after);

        assert(triomesh_engine_remove_object(engine, id) == TRIOMESH_STATUS_OK);
    }

    /* Connected-vertex move: split cube corners move together. */
    {
        uint64_t id = 0;
        assert(triomesh_engine_add_primitive(engine, TRIOMESH_PRIMITIVE_CUBE, "CubeMove", &id) == TRIOMESH_STATUS_OK);
        triomesh_mesh_buffers cube = snapshot(engine, id);
        /* Vertex 0 is (-0.8,-0.8,0.8); other indices share that position. */
        assert(triomesh_engine_move_object_vertex(engine, id, 0, -1.0f, -1.0f, 1.0f) == TRIOMESH_STATUS_OK);
        triomesh_mesh_buffers moved = snapshot(engine, id);
        int moved_count = 0;
        for (uint32_t i = 0; i < moved.vertex_count; ++i) {
            if (moved.vertices[i].x == -1.0f && moved.vertices[i].y == -1.0f && moved.vertices[i].z == 1.0f) {
                moved_count += 1;
            }
        }
        assert(moved_count == 3);
        release(cube);
        release(moved);
        assert(triomesh_engine_remove_object(engine, id) == TRIOMESH_STATUS_OK);
    }

    /* ---- Face group (adjacency flood fill) ---- */
    {
        uint64_t id = 0;
        assert(triomesh_engine_add_primitive(engine, TRIOMESH_PRIMITIVE_CUBE, "CubeGroup", &id) == TRIOMESH_STATUS_OK);
        uint32_t *groups = nullptr;
        uint32_t count = 0;
        assert(triomesh_engine_face_group(engine, id, 0, &groups, &count) == TRIOMESH_STATUS_OK);
        assert(count == 2); /* one cube face = two coplanar triangles */
        assert(groups[0] == 0 && groups[1] == 1);
        triomesh_engine_release_uint32s(groups);
        assert(triomesh_engine_face_group(engine, id, 9999, &groups, &count) == TRIOMESH_STATUS_INVALID_ARGUMENT);
        assert(groups == nullptr && count == 0);
        assert(triomesh_engine_remove_object(engine, id) == TRIOMESH_STATUS_OK);
    }
    {
        std::vector<triomesh_vertex> vertices;
        std::vector<uint32_t> indices;
        quad_fixture(vertices, indices);
        const uint64_t id = make_object(engine, "QuadGroup", vertices, indices);
        uint32_t *groups = nullptr;
        uint32_t count = 0;
        assert(triomesh_engine_face_group(engine, id, 1, &groups, &count) == TRIOMESH_STATUS_OK);
        assert(count == 2);
        triomesh_engine_release_uint32s(groups);
        assert(triomesh_engine_remove_object(engine, id) == TRIOMESH_STATUS_OK);
    }

    /* ---- Picking ---- */
    {
        uint64_t id = 0;
        assert(triomesh_engine_add_primitive(engine, TRIOMESH_PRIMITIVE_CUBE, "CubePick", &id) == TRIOMESH_STATUS_OK);
        uint32_t triangle = 0;
        float distance = 0.0f;
        /* Ray from +Z hits the front (+Z) face, triangles 0/1. */
        assert(triomesh_engine_pick_triangle(engine, id, 0.0f, 0.0f, 5.0f, 0.0f, 0.0f, -1.0f, &triangle, &distance) ==
               TRIOMESH_STATUS_OK);
        assert(triangle <= 1);
        assert(std::fabs(distance - 4.2f) < 0.01f);
        /* Miss. */
        assert(triomesh_engine_pick_triangle(engine, id, 5.0f, 5.0f, 5.0f, 0.0f, 0.0f, -1.0f, &triangle, &distance) ==
               TRIOMESH_STATUS_NOT_FOUND);
        /* Vertex near (-0.8,-0.8,0.8). */
        uint32_t vertex = 0;
        assert(triomesh_engine_pick_vertex(engine, id, -0.75f, -0.75f, 5.0f, 0.0f, 0.0f, -1.0f, 0.3f, &vertex, &distance) ==
               TRIOMESH_STATUS_OK);
        /* Edge along the front-bottom edge. */
        uint32_t start = 0;
        uint32_t end = 0;
        assert(triomesh_engine_pick_edge(engine, id, 0.0f, -0.8f, 5.0f, 0.0f, 0.0f, -1.0f, 0.3f, &start, &end, &distance) ==
               TRIOMESH_STATUS_OK);
        assert(start != end);
        /* Invalid ray. */
        assert(triomesh_engine_pick_triangle(engine, id, 0.0f, 0.0f, 5.0f, 0.0f, 0.0f, 0.0f, &triangle, &distance) ==
               TRIOMESH_STATUS_INVALID_ARGUMENT);
        assert(triomesh_engine_remove_object(engine, id) == TRIOMESH_STATUS_OK);
    }

    /* ---- Replacement (set_mesh_buffers) is validated + atomic ---- */
    {
        std::vector<triomesh_vertex> vertices;
        std::vector<uint32_t> indices;
        quad_fixture(vertices, indices);
        const uint64_t id = make_object(engine, "Replace", vertices, indices);
        std::vector<triomesh_vertex> scaled = vertices;
        for (auto &vertex : scaled) {
            vertex.x *= 2.0f;
            vertex.y *= 2.0f;
        }
        assert(triomesh_engine_set_mesh_buffers(engine, id, scaled.data(), 4, indices.data(), 6) == TRIOMESH_STATUS_OK);
        triomesh_mesh_buffers snap = snapshot(engine, id);
        assert(snap.vertices[1].x == 2.0f);
        release(snap);
        /* Invalid replacement leaves the mesh unchanged. */
        std::vector<triomesh_vertex> degenerate = {v(0, 0, 0), v(1, 0, 0), v(2, 0, 0)};
        std::vector<uint32_t> degenerate_indices = {0, 1, 2};
        assert(triomesh_engine_set_mesh_buffers(engine, id, degenerate.data(), 3, degenerate_indices.data(), 3) ==
               TRIOMESH_STATUS_INVALID_MESH);
        triomesh_mesh_buffers unchanged = snapshot(engine, id);
        assert(unchanged.vertices[1].x == 2.0f);
        release(unchanged);
        assert(triomesh_engine_remove_object(engine, id) == TRIOMESH_STATUS_OK);
    }

    /* ---- Limits are enforced before allocation ---- */
    {
        uint64_t id = 0;
        triomesh_vertex single = v(0, 0, 0);
        uint32_t single_index = 0;
        assert(triomesh_engine_create_mesh_object(engine, "TooSmall", &single, 1, &single_index, 1, &id) ==
               TRIOMESH_STATUS_LIMIT_EXCEEDED);
        assert(id == 0);
        triomesh_validation_report report{};
        /* validate_buffers reports defects rather than storage limits:
         * a 1-vertex/1-index mesh is malformed, not merely oversized. */
        assert(triomesh_engine_validate_buffers(&single, 1, &single_index, 1, &report) ==
               TRIOMESH_STATUS_INVALID_MESH);
    }

    /* ---- Larger mesh: subdivided sphere stays valid and pickable ---- */
    {
        uint64_t id = 0;
        assert(triomesh_engine_add_primitive(engine, TRIOMESH_PRIMITIVE_SPHERE, "BigSphere", &id) == TRIOMESH_STATUS_OK);
        uint32_t faces = 0;
        assert(triomesh_engine_subdivide_mesh(engine, id, &faces) == TRIOMESH_STATUS_OK);
        assert(faces == 720 * 4);
        assert_object_valid(engine, id);
        uint32_t triangle = 0;
        float distance = 0.0f;
        assert(triomesh_engine_pick_triangle(engine, id, 0.0f, 0.0f, 5.0f, 0.0f, 0.0f, -1.0f, &triangle, &distance) ==
               TRIOMESH_STATUS_OK);
        assert(distance > 3.5f && distance < 5.0f);
        assert(triomesh_engine_remove_object(engine, id) == TRIOMESH_STATUS_OK);
    }

    /* ---- Snapshot independence after mutation ---- */
    {
        std::vector<triomesh_vertex> vertices;
        std::vector<uint32_t> indices;
        quad_fixture(vertices, indices);
        const uint64_t id = make_object(engine, "Independent", vertices, indices);
        triomesh_mesh_buffers before = snapshot(engine, id);
        const uint32_t face[1] = {0};
        assert(triomesh_engine_extrude_faces(engine, id, face, 1, 0.5f, nullptr) == TRIOMESH_STATUS_OK);
        assert(before.vertex_count == 4);
        assert(before.vertices[1].x == 1.0f);
        release(before);
        assert(triomesh_engine_remove_object(engine, id) == TRIOMESH_STATUS_OK);
    }

    triomesh_engine_destroy(engine);
    std::cout << "TRIOMESH engine geometry (Phase 3) tests passed\n";
    return 0;
}
