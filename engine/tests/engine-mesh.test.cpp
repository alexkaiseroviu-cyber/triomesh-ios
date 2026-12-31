#ifdef NDEBUG
#undef NDEBUG
#endif

#include "triomesh/engine.h"

#include <cassert>
#include <cmath>
#include <cstdint>
#include <iostream>
#include <set>
#include <thread>
#include <vector>

namespace {

void assert_valid_snapshot(const triomesh_mesh_buffers &buffers) {
    assert(buffers.vertices != nullptr);
    assert(buffers.indices != nullptr);
    assert(buffers.vertex_count > 0);
    assert(buffers.index_count > 0);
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

}  // namespace

int main() {
    triomesh_engine_handle *engine = nullptr;
    assert(triomesh_engine_create(&engine) == TRIOMESH_STATUS_OK);

    uint64_t cube_id = 0;
    uint64_t sphere_id = 0;
    uint64_t cone_id = 0;
    assert(triomesh_engine_add_primitive(engine, TRIOMESH_PRIMITIVE_CUBE, "Cube", &cube_id) == TRIOMESH_STATUS_OK);
    assert(triomesh_engine_add_primitive(engine, TRIOMESH_PRIMITIVE_SPHERE, "Sphere", &sphere_id) == TRIOMESH_STATUS_OK);
    assert(triomesh_engine_add_primitive(engine, TRIOMESH_PRIMITIVE_CONE, "Cone", &cone_id) == TRIOMESH_STATUS_OK);
    assert(cube_id != 0 && sphere_id != 0 && cone_id != 0);

    triomesh_mesh_buffers cube{};
    assert(triomesh_engine_get_mesh_buffers(engine, cube_id, &cube) == TRIOMESH_STATUS_OK);
    assert_valid_snapshot(cube);
    assert(cube.vertex_count == 24);
    assert(cube.index_count == 36);

    triomesh_mesh_buffers sphere{};
    assert(triomesh_engine_get_mesh_buffers(engine, sphere_id, &sphere) == TRIOMESH_STATUS_OK);
    assert_valid_snapshot(sphere);
    assert(sphere.vertex_count == 2 + 15 * 24);
    assert(sphere.index_count == 720 * 3);

    triomesh_mesh_buffers cone{};
    assert(triomesh_engine_get_mesh_buffers(engine, cone_id, &cone) == TRIOMESH_STATUS_OK);
    assert_valid_snapshot(cone);
    assert(cone.vertex_count == 2 + 2 * 32);
    assert(cone.index_count == 2 * 32 * 3);

    // Snapshot copies are independent of later engine mutation.
    triomesh_mesh_buffers before_removal{};
    assert(triomesh_engine_get_mesh_buffers(engine, cube_id, &before_removal) == TRIOMESH_STATUS_OK);
    assert(triomesh_engine_remove_object(engine, cube_id) == TRIOMESH_STATUS_OK);
    assert(before_removal.vertex_count == 24);
    assert(before_removal.vertices[0].x != 0.0f);

    // Invalid arguments never allocate.
    triomesh_mesh_buffers invalid{};
    assert(triomesh_engine_get_mesh_buffers(nullptr, 1, &invalid) == TRIOMESH_STATUS_INVALID_ARGUMENT);
    assert(triomesh_engine_get_mesh_buffers(engine, 0, &invalid) == TRIOMESH_STATUS_INVALID_ARGUMENT);
    assert(triomesh_engine_get_mesh_buffers(engine, 1, nullptr) == TRIOMESH_STATUS_INVALID_ARGUMENT);
    assert(triomesh_engine_get_mesh_buffers(engine, 999, &invalid) == TRIOMESH_STATUS_NOT_FOUND);
    assert(invalid.vertices == nullptr && invalid.indices == nullptr);
    triomesh_engine_release_mesh_buffers(nullptr);
    triomesh_engine_release_mesh_buffers(&invalid);

    // Static primitive buffers match object snapshots and validate arguments.
    triomesh_mesh_buffers primitive_cube{};
    assert(triomesh_engine_get_primitive_buffers(engine, TRIOMESH_PRIMITIVE_CUBE, &primitive_cube) == TRIOMESH_STATUS_OK);
    assert_valid_snapshot(primitive_cube);
    assert(primitive_cube.vertex_count == cube.vertex_count);
    assert(primitive_cube.index_count == cube.index_count);
    assert(primitive_cube.vertices != cube.vertices);
    triomesh_mesh_buffers rejected{};
    assert(triomesh_engine_get_primitive_buffers(nullptr, TRIOMESH_PRIMITIVE_CUBE, &rejected) == TRIOMESH_STATUS_INVALID_ARGUMENT);
    assert(triomesh_engine_get_primitive_buffers(engine, TRIOMESH_PRIMITIVE_CUBE, nullptr) == TRIOMESH_STATUS_INVALID_ARGUMENT);
    assert(triomesh_engine_get_primitive_buffers(engine, static_cast<triomesh_primitive_type>(999), &rejected) == TRIOMESH_STATUS_INVALID_ARGUMENT);
    assert(rejected.vertices == nullptr && rejected.indices == nullptr);
    triomesh_engine_release_mesh_buffers(&primitive_cube);

    // Double release and release of a zeroed struct are safe.
    triomesh_engine_release_mesh_buffers(&invalid);

    triomesh_engine_release_mesh_buffers(&cube);
    assert(cube.vertices == nullptr && cube.indices == nullptr);
    triomesh_engine_release_mesh_buffers(&sphere);
    triomesh_engine_release_mesh_buffers(&cone);
    triomesh_engine_release_mesh_buffers(&before_removal);

    // Concurrent snapshot requests are safe and return distinct allocations.
    std::vector<std::thread> workers;
    std::vector<triomesh_mesh_buffers> parallel(8);
    workers.reserve(parallel.size());
    for (size_t i = 0; i < parallel.size(); ++i) {
        workers.emplace_back([engine, sphere_id, &parallel, i] {
            assert(triomesh_engine_get_mesh_buffers(engine, sphere_id, &parallel[i]) == TRIOMESH_STATUS_OK);
        });
    }
    for (auto &worker : workers) {
        worker.join();
    }
    std::set<const void *> distinct;
    for (auto &buffers : parallel) {
        assert_valid_snapshot(buffers);
        distinct.insert(static_cast<const void *>(buffers.vertices));
        triomesh_engine_release_mesh_buffers(&buffers);
    }
    assert(distinct.size() == parallel.size());

    triomesh_vertex roof[] = {
        {0.0f, 0.0f, 0.0f, 0.0f, 1.0f, 0.0f},
        {1.0f, 0.0f, 0.0f, 0.0f, 1.0f, 0.0f},
        {0.5f, 0.5f, 0.4f, 0.0f, 1.0f, 0.0f},
        {0.5f, -0.5f, 0.4f, 0.0f, 1.0f, 0.0f},
    };
    uint32_t roof_indices[] = {0, 1, 2, 0, 1, 3};
    triomesh_mesh_buffers beveled{};
    assert(triomesh_engine_bevel_edge(engine, roof, 4, roof_indices, 6, 0, 1, 0.1f, &beveled) == TRIOMESH_STATUS_OK);
    assert_valid_snapshot(beveled);
    assert(beveled.vertex_count == 8);
    assert(beveled.index_count == 12);
    triomesh_mesh_buffers moved{};
    assert(triomesh_engine_move_vertex(engine, roof, 4, roof_indices, 6, 0, -0.25f, 0.1f, 0.0f, &moved) == TRIOMESH_STATUS_OK);
    assert(moved.vertices[0].x == -0.25f);
    assert(moved.vertices[0].y == 0.1f);
    triomesh_mesh_buffers smoothed{};
    assert(triomesh_engine_smooth_mesh(engine, roof, 4, roof_indices, 6, &smoothed) == TRIOMESH_STATUS_OK);
    assert(smoothed.vertex_count == 4);
    triomesh_mesh_buffers inflated{};
    assert(triomesh_engine_inflate_mesh(engine, roof, 4, roof_indices, 6, 0.05f, &inflated) == TRIOMESH_STATUS_OK);
    assert(inflated.vertex_count == 4);
    triomesh_mesh_buffers rejected_edit{};
    assert(triomesh_engine_bevel_edge(nullptr, roof, 4, roof_indices, 6, 0, 1, 0.1f, &rejected_edit) == TRIOMESH_STATUS_INVALID_ARGUMENT);
    assert(triomesh_engine_bevel_edge(engine, roof, 4, roof_indices, 6, 0, 1, 0.0f, &rejected_edit) == TRIOMESH_STATUS_INVALID_ARGUMENT);
    assert(rejected_edit.vertices == nullptr);
    triomesh_engine_release_mesh_buffers(&beveled);
    triomesh_engine_release_mesh_buffers(&moved);
    triomesh_engine_release_mesh_buffers(&smoothed);
    triomesh_engine_release_mesh_buffers(&inflated);

    triomesh_engine_destroy(engine);

    std::cout << "TRIOMESH engine mesh buffer tests passed\n";
    return 0;
}
