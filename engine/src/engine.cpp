#include "triomesh/engine.h"

#include <algorithm>
#include <cmath>
#include <cstdlib>
#include <limits>
#include <mutex>
#include <string>
#include <vector>

struct triomesh_engine_handle {
    struct Object {
        uint64_t id = 0;
        triomesh_primitive_type primitive = TRIOMESH_PRIMITIVE_CUBE;
        std::string name;
        std::vector<triomesh_vertex> vertices;
        std::vector<uint32_t> indices;
    };

    std::mutex mutex;
    std::vector<Object> objects;
    uint64_t next_object_id = 1;
};

namespace {

constexpr uint32_t kSphereLatitudeRows = 16;
constexpr uint32_t kSphereLongitudeColumns = 24;
constexpr uint32_t kConeSegments = 32;

constexpr float kCubeHalfExtent = 0.8f;
constexpr float kSphereRadius = 0.9f;
constexpr float kConeRadius = 0.9f;
constexpr float kConeHeight = 1.8f;

constexpr size_t kMaximumNameLength = 255;
constexpr double kPi = 3.14159265358979323846;

struct FaceCorner {
    float x, y, z;
    float nx, ny, nz;
};

void push_quad(std::vector<triomesh_vertex> &vertices,
               std::vector<uint32_t> &indices,
               const FaceCorner corners[4]) {
    const uint32_t base = static_cast<uint32_t>(vertices.size());
    for (int i = 0; i < 4; ++i) {
        vertices.push_back({corners[i].x, corners[i].y, corners[i].z,
                            corners[i].nx, corners[i].ny, corners[i].nz});
    }
    indices.insert(indices.end(), {base, base + 1, base + 2, base, base + 2, base + 3});
}

void make_cube(std::vector<triomesh_vertex> &vertices, std::vector<uint32_t> &indices) {
    const float h = kCubeHalfExtent;

    const FaceCorner faces[6][4] = {
        {{-h, -h,  h,  0, 0,  1}, { h, -h,  h,  0, 0,  1}, { h,  h,  h,  0, 0,  1}, {-h,  h,  h,  0, 0,  1}},
        {{ h, -h, -h,  0, 0, -1}, {-h, -h, -h,  0, 0, -1}, {-h,  h, -h,  0, 0, -1}, { h,  h, -h,  0, 0, -1}},
        {{ h, -h,  h,  1, 0,  0}, { h, -h, -h,  1, 0,  0}, { h,  h, -h,  1, 0,  0}, { h,  h,  h,  1, 0,  0}},
        {{-h, -h, -h, -1, 0,  0}, {-h, -h,  h, -1, 0,  0}, {-h,  h,  h, -1, 0,  0}, {-h,  h, -h, -1, 0,  0}},
        {{-h,  h,  h,  0, 1,  0}, { h,  h,  h,  0, 1,  0}, { h,  h, -h,  0, 1,  0}, {-h,  h, -h,  0, 1,  0}},
        {{-h, -h, -h,  0, -1, 0}, { h, -h, -h,  0, -1, 0}, { h, -h,  h,  0, -1, 0}, {-h, -h,  h,  0, -1, 0}},
    };

    vertices.reserve(24);
    indices.reserve(36);
    for (const auto &face : faces) {
        push_quad(vertices, indices, face);
    }
}

void make_sphere(std::vector<triomesh_vertex> &vertices, std::vector<uint32_t> &indices) {
    const uint32_t rows = kSphereLatitudeRows;
    const uint32_t cols = kSphereLongitudeColumns;

    vertices.clear();
    indices.clear();
    vertices.reserve(2 + (rows - 1) * cols);
    indices.reserve(2 * (rows - 1) * cols * 3);

    const auto ring_vertex_index = [cols, rows](uint32_t row, uint32_t column) {
        return 1u + (row - 1u) * cols + (column % cols);
    };

    vertices.push_back({0.0f, kSphereRadius, 0.0f, 0.0f, 1.0f, 0.0f});
    for (uint32_t row = 1; row < rows; ++row) {
        const float phi = static_cast<float>(kPi) * static_cast<float>(row) / static_cast<float>(rows);
        const float sy = std::cos(phi);
        const float sr = std::sin(phi);
        for (uint32_t column = 0; column < cols; ++column) {
            const float theta = 2.0f * static_cast<float>(kPi) * static_cast<float>(column) / static_cast<float>(cols);
            const float x = kSphereRadius * sr * std::cos(theta);
            const float z = kSphereRadius * sr * std::sin(theta);
            vertices.push_back({x, kSphereRadius * sy, z, x / kSphereRadius, sy, z / kSphereRadius});
        }
    }
    vertices.push_back({0.0f, -kSphereRadius, 0.0f, 0.0f, -1.0f, 0.0f});

    for (uint32_t column = 0; column < cols; ++column) {
        indices.insert(indices.end(),
                       {0u, ring_vertex_index(1, column), ring_vertex_index(1, column + 1)});
    }
    for (uint32_t row = 1; row < rows - 1; ++row) {
        for (uint32_t column = 0; column < cols; ++column) {
            const uint32_t a = ring_vertex_index(row, column);
            const uint32_t b = ring_vertex_index(row, column + 1);
            const uint32_t c = ring_vertex_index(row + 1, column + 1);
            const uint32_t d = ring_vertex_index(row + 1, column);
            indices.insert(indices.end(), {a, d, c, a, c, b});
        }
    }
    for (uint32_t column = 0; column < cols; ++column) {
        indices.insert(indices.end(),
                       {static_cast<uint32_t>(vertices.size() - 1),
                        ring_vertex_index(rows - 1, column),
                        ring_vertex_index(rows - 1, column + 1)});
    }
}

void make_cone(std::vector<triomesh_vertex> &vertices, std::vector<uint32_t> &indices) {
    const uint32_t segments = kConeSegments;
    const float r = kConeRadius;
    const float half_height = kConeHeight / 2.0f;
    const float slope = std::sqrt(kConeHeight * kConeHeight + r * r);
    const float side_nx_scale = kConeHeight / slope;
    const float side_ny = r / slope;

    vertices.clear();
    indices.clear();
    vertices.reserve(2 + 2 * segments);
    indices.reserve(2 * segments * 3);

    const uint32_t apex_index = 0;
    const uint32_t side_ring_base = 1;
    const uint32_t cap_ring_base = 1 + segments;
    const uint32_t cap_center_index = 1 + 2 * segments;

    vertices.push_back({0.0f, half_height, 0.0f, 0.0f, 1.0f, 0.0f});
    for (uint32_t i = 0; i < segments; ++i) {
        const float theta = 2.0f * static_cast<float>(kPi) * static_cast<float>(i) / static_cast<float>(segments);
        const float c = std::cos(theta);
        const float s = std::sin(theta);
        vertices.push_back({r * c, -half_height, r * s, side_nx_scale * c, side_ny, side_nx_scale * s});
    }
    for (uint32_t i = 0; i < segments; ++i) {
        const float theta = 2.0f * static_cast<float>(kPi) * static_cast<float>(i) / static_cast<float>(segments);
        const float c = std::cos(theta);
        const float s = std::sin(theta);
        vertices.push_back({r * c, -half_height, r * s, 0.0f, -1.0f, 0.0f});
    }
    vertices.push_back({0.0f, -half_height, 0.0f, 0.0f, -1.0f, 0.0f});

    for (uint32_t i = 0; i < segments; ++i) {
        const uint32_t next = (i + 1) % segments;
        indices.insert(indices.end(),
                       {apex_index, side_ring_base + i, side_ring_base + next});
    }
    for (uint32_t i = 0; i < segments; ++i) {
        const uint32_t next = (i + 1) % segments;
        indices.insert(indices.end(),
                       {cap_center_index, cap_ring_base + next, cap_ring_base + i});
    }
}

bool validate_buffers(const std::vector<triomesh_vertex> &vertices,
                      const std::vector<uint32_t> &indices) {
    if (vertices.empty() || indices.empty() || indices.size() % 3 != 0) {
        return false;
    }
    const uint32_t vertex_count = static_cast<uint32_t>(vertices.size());
    for (const triomesh_vertex &vertex : vertices) {
        if (!std::isfinite(vertex.x) || !std::isfinite(vertex.y) || !std::isfinite(vertex.z) ||
            !std::isfinite(vertex.nx) || !std::isfinite(vertex.ny) || !std::isfinite(vertex.nz)) {
            return false;
        }
        const float length = std::sqrt(vertex.nx * vertex.nx + vertex.ny * vertex.ny + vertex.nz * vertex.nz);
        if (!(length > 0.0f)) {
            return false;
        }
    }
    for (const uint32_t index : indices) {
        if (index >= vertex_count) {
            return false;
        }
    }
    return true;
}

triomesh_engine_handle::Object *find_object(triomesh_engine_handle *engine, uint64_t id) noexcept {
    const auto it = std::find_if(engine->objects.begin(), engine->objects.end(),
                                 [id](const triomesh_engine_handle::Object &object) {
                                     return object.id == id;
                                 });
    return it == engine->objects.end() ? nullptr : &*it;
}

}  // namespace

extern "C" {

triomesh_status triomesh_engine_get_info(triomesh_engine_info *out_info) {
    if (!out_info) {
        return TRIOMESH_STATUS_INVALID_ARGUMENT;
    }
    out_info->abi_version = TRIOMESH_ENGINE_ABI_VERSION;
    out_info->project_format_version = TRIOMESH_PROJECT_FORMAT_VERSION;
    return TRIOMESH_STATUS_OK;
}

triomesh_status triomesh_engine_create(triomesh_engine_handle **out_engine) {
    if (!out_engine) {
        return TRIOMESH_STATUS_INVALID_ARGUMENT;
    }
    *out_engine = nullptr;
    try {
        *out_engine = new triomesh_engine_handle();
        return TRIOMESH_STATUS_OK;
    } catch (...) {
        return TRIOMESH_STATUS_INTERNAL_ERROR;
    }
}

void triomesh_engine_destroy(triomesh_engine_handle *engine) {
    delete engine;
}

triomesh_status triomesh_engine_add_primitive(triomesh_engine_handle *engine,
                                              triomesh_primitive_type primitive,
                                              const char *name,
                                              uint64_t *out_object_id) {
    if (!engine || !name || !out_object_id) {
        return TRIOMESH_STATUS_INVALID_ARGUMENT;
    }
    *out_object_id = 0;

    try {
        const std::string object_name(name);
        if (object_name.empty() || object_name.size() > kMaximumNameLength) {
            return TRIOMESH_STATUS_INVALID_ARGUMENT;
        }

        triomesh_engine_handle::Object object;
        object.id = 0;
        object.primitive = primitive;
        object.name = object_name;
        switch (primitive) {
            case TRIOMESH_PRIMITIVE_CUBE:
                make_cube(object.vertices, object.indices);
                break;
            case TRIOMESH_PRIMITIVE_SPHERE:
                make_sphere(object.vertices, object.indices);
                break;
            case TRIOMESH_PRIMITIVE_CONE:
                make_cone(object.vertices, object.indices);
                break;
            default:
                return TRIOMESH_STATUS_INVALID_ARGUMENT;
        }
        if (!validate_buffers(object.vertices, object.indices)) {
            return TRIOMESH_STATUS_INTERNAL_ERROR;
        }

        std::lock_guard<std::mutex> lock(engine->mutex);
        if (engine->next_object_id == std::numeric_limits<uint64_t>::max()) {
            return TRIOMESH_STATUS_INTERNAL_ERROR;
        }
        object.id = engine->next_object_id;
        engine->objects.push_back(std::move(object));
        *out_object_id = engine->next_object_id;
        ++engine->next_object_id;
        return TRIOMESH_STATUS_OK;
    } catch (...) {
        return TRIOMESH_STATUS_INTERNAL_ERROR;
    }
}

triomesh_status triomesh_engine_remove_object(triomesh_engine_handle *engine, uint64_t id) {
    if (!engine || id == 0) {
        return TRIOMESH_STATUS_INVALID_ARGUMENT;
    }
    try {
        std::lock_guard<std::mutex> lock(engine->mutex);
        const auto it = std::find_if(engine->objects.begin(), engine->objects.end(),
                                     [id](const triomesh_engine_handle::Object &object) {
                                         return object.id == id;
                                     });
        if (it == engine->objects.end()) {
            return TRIOMESH_STATUS_NOT_FOUND;
        }
        engine->objects.erase(it);
        return TRIOMESH_STATUS_OK;
    } catch (...) {
        return TRIOMESH_STATUS_INTERNAL_ERROR;
    }
}

triomesh_status triomesh_engine_get_mesh_info(triomesh_engine_handle *engine, uint64_t id,
                                              triomesh_mesh_info *out_info) {
    if (!engine || id == 0 || !out_info) {
        return TRIOMESH_STATUS_INVALID_ARGUMENT;
    }
    try {
        std::lock_guard<std::mutex> lock(engine->mutex);
        const triomesh_engine_handle::Object *object = find_object(engine, id);
        if (!object) {
            return TRIOMESH_STATUS_NOT_FOUND;
        }
        out_info->object_id = object->id;
        out_info->primitive_type = static_cast<uint32_t>(object->primitive);
        out_info->vertex_count = static_cast<uint32_t>(object->vertices.size());
        out_info->face_count = static_cast<uint32_t>(object->indices.size()) / 3u;
        return TRIOMESH_STATUS_OK;
    } catch (...) {
        return TRIOMESH_STATUS_INTERNAL_ERROR;
    }
}

triomesh_status triomesh_engine_get_object_count(triomesh_engine_handle *engine, uint64_t *out_count) {
    if (!engine || !out_count) {
        return TRIOMESH_STATUS_INVALID_ARGUMENT;
    }
    try {
        std::lock_guard<std::mutex> lock(engine->mutex);
        *out_count = static_cast<uint64_t>(engine->objects.size());
        return TRIOMESH_STATUS_OK;
    } catch (...) {
        return TRIOMESH_STATUS_INTERNAL_ERROR;
    }
}

triomesh_status triomesh_engine_get_mesh_buffers(triomesh_engine_handle *engine, uint64_t id,
                                                 triomesh_mesh_buffers *out_buffers) {
    if (!engine || id == 0 || !out_buffers) {
        return TRIOMESH_STATUS_INVALID_ARGUMENT;
    }
    out_buffers->vertices = nullptr;
    out_buffers->indices = nullptr;
    out_buffers->vertex_count = 0;
    out_buffers->index_count = 0;

    try {
        std::vector<triomesh_vertex> vertices_copy;
        std::vector<uint32_t> indices_copy;
        {
            std::lock_guard<std::mutex> lock(engine->mutex);
            const triomesh_engine_handle::Object *object = find_object(engine, id);
            if (!object) {
                return TRIOMESH_STATUS_NOT_FOUND;
            }
            vertices_copy = object->vertices;
            indices_copy = object->indices;
        }

        if (!validate_buffers(vertices_copy, indices_copy)) {
            return TRIOMESH_STATUS_INTERNAL_ERROR;
        }

        const size_t vertex_bytes = vertices_copy.size() * sizeof(triomesh_vertex);
        const size_t index_bytes = indices_copy.size() * sizeof(uint32_t);
        triomesh_vertex *vertices = static_cast<triomesh_vertex *>(std::malloc(vertex_bytes));
        if (!vertices) {
            return TRIOMESH_STATUS_INTERNAL_ERROR;
        }
        uint32_t *indices = static_cast<uint32_t *>(std::malloc(index_bytes));
        if (!indices) {
            std::free(vertices);
            return TRIOMESH_STATUS_INTERNAL_ERROR;
        }

        std::copy(vertices_copy.begin(), vertices_copy.end(), vertices);
        std::copy(indices_copy.begin(), indices_copy.end(), indices);

        out_buffers->vertices = vertices;
        out_buffers->indices = indices;
        out_buffers->vertex_count = static_cast<uint32_t>(vertices_copy.size());
        out_buffers->index_count = static_cast<uint32_t>(indices_copy.size());
        return TRIOMESH_STATUS_OK;
    } catch (...) {
        return TRIOMESH_STATUS_INTERNAL_ERROR;
    }
}

namespace {

triomesh_status copy_primitive_buffers(triomesh_primitive_type primitive,
                                       triomesh_mesh_buffers *out_buffers) {
    try {
        std::vector<triomesh_vertex> vertices;
        std::vector<uint32_t> indices;
        switch (primitive) {
            case TRIOMESH_PRIMITIVE_CUBE:
                make_cube(vertices, indices);
                break;
            case TRIOMESH_PRIMITIVE_SPHERE:
                make_sphere(vertices, indices);
                break;
            case TRIOMESH_PRIMITIVE_CONE:
                make_cone(vertices, indices);
                break;
            default:
                return TRIOMESH_STATUS_INVALID_ARGUMENT;
        }
        if (!validate_buffers(vertices, indices)) {
            return TRIOMESH_STATUS_INTERNAL_ERROR;
        }

        const size_t vertex_bytes = vertices.size() * sizeof(triomesh_vertex);
        const size_t index_bytes = indices.size() * sizeof(uint32_t);
        triomesh_vertex *vertex_data = static_cast<triomesh_vertex *>(std::malloc(vertex_bytes));
        if (!vertex_data) {
            return TRIOMESH_STATUS_INTERNAL_ERROR;
        }
        uint32_t *index_data = static_cast<uint32_t *>(std::malloc(index_bytes));
        if (!index_data) {
            std::free(vertex_data);
            return TRIOMESH_STATUS_INTERNAL_ERROR;
        }
        std::copy(vertices.begin(), vertices.end(), vertex_data);
        std::copy(indices.begin(), indices.end(), index_data);

        out_buffers->vertices = vertex_data;
        out_buffers->indices = index_data;
        out_buffers->vertex_count = static_cast<uint32_t>(vertices.size());
        out_buffers->index_count = static_cast<uint32_t>(indices.size());
        return TRIOMESH_STATUS_OK;
    } catch (...) {
        return TRIOMESH_STATUS_INTERNAL_ERROR;
    }
}

struct Vec3 {
    float x;
    float y;
    float z;
};

Vec3 from_vertex(const triomesh_vertex &vertex) { return {vertex.x, vertex.y, vertex.z}; }
float dot3(Vec3 a, Vec3 b) { return a.x * b.x + a.y * b.y + a.z * b.z; }
Vec3 sub3(Vec3 a, Vec3 b) { return {a.x - b.x, a.y - b.y, a.z - b.z}; }
Vec3 add3(Vec3 a, Vec3 b) { return {a.x + b.x, a.y + b.y, a.z + b.z}; }
Vec3 scale3(Vec3 a, float s) { return {a.x * s, a.y * s, a.z * s}; }
Vec3 cross3(Vec3 a, Vec3 b) {
    return {a.y * b.z - a.z * b.y, a.z * b.x - a.x * b.z, a.x * b.y - a.y * b.x};
}
float length3(Vec3 a) { return std::sqrt(dot3(a, a)); }
Vec3 unit3(Vec3 a) {
    const float length = length3(a);
    if (!(length > 0.000001f)) {
        return {0.0f, 1.0f, 0.0f};
    }
    return scale3(a, 1.0f / length);
}
bool near_point(Vec3 a, Vec3 b) { return length3(sub3(a, b)) < 0.0001f; }

void recompute_normals(std::vector<triomesh_vertex> &vertices, const std::vector<uint32_t> &indices) {
    std::vector<Vec3> accumulated(vertices.size(), {0.0f, 0.0f, 0.0f});
    for (size_t index = 0; index + 2 < indices.size(); index += 3) {
        const Vec3 a = from_vertex(vertices[indices[index]]);
        const Vec3 b = from_vertex(vertices[indices[index + 1]]);
        const Vec3 c = from_vertex(vertices[indices[index + 2]]);
        const Vec3 normal = cross3(sub3(b, a), sub3(c, a));
        accumulated[indices[index]] = add3(accumulated[indices[index]], normal);
        accumulated[indices[index + 1]] = add3(accumulated[indices[index + 1]], normal);
        accumulated[indices[index + 2]] = add3(accumulated[indices[index + 2]], normal);
    }
    for (size_t index = 0; index < vertices.size(); ++index) {
        const Vec3 normal = unit3(accumulated[index]);
        vertices[index].nx = normal.x;
        vertices[index].ny = normal.y;
        vertices[index].nz = normal.z;
    }
}

triomesh_status publish_buffers(std::vector<triomesh_vertex> vertices,
                                std::vector<uint32_t> indices,
                                triomesh_mesh_buffers *out_buffers) {
    recompute_normals(vertices, indices);
    if (!validate_buffers(vertices, indices)) {
        return TRIOMESH_STATUS_INTERNAL_ERROR;
    }
    const size_t vertex_bytes = vertices.size() * sizeof(triomesh_vertex);
    const size_t index_bytes = indices.size() * sizeof(uint32_t);
    triomesh_vertex *vertex_data = static_cast<triomesh_vertex *>(std::malloc(vertex_bytes));
    if (!vertex_data) {
        return TRIOMESH_STATUS_INTERNAL_ERROR;
    }
    uint32_t *index_data = static_cast<uint32_t *>(std::malloc(index_bytes));
    if (!index_data) {
        std::free(vertex_data);
        return TRIOMESH_STATUS_INTERNAL_ERROR;
    }
    std::copy(vertices.begin(), vertices.end(), vertex_data);
    std::copy(indices.begin(), indices.end(), index_data);
    out_buffers->vertices = vertex_data;
    out_buffers->indices = index_data;
    out_buffers->vertex_count = static_cast<uint32_t>(vertices.size());
    out_buffers->index_count = static_cast<uint32_t>(indices.size());
    return TRIOMESH_STATUS_OK;
}

bool copy_input(const triomesh_vertex *vertices,
                uint32_t vertex_count,
                const uint32_t *indices,
                uint32_t index_count,
                std::vector<triomesh_vertex> &out_vertices,
                std::vector<uint32_t> &out_indices) {
    if (!vertices || !indices || vertex_count < 3 || index_count < 3 || index_count % 3 != 0 ||
        vertex_count > 200000 || index_count > 240000) {
        return false;
    }
    out_vertices.assign(vertices, vertices + vertex_count);
    out_indices.assign(indices, indices + index_count);
    for (uint32_t index : out_indices) {
        if (index >= vertex_count) {
            return false;
        }
    }
    return true;
}

}  // namespace

triomesh_status triomesh_engine_get_primitive_buffers(triomesh_engine_handle *engine,
                                                      triomesh_primitive_type primitive,
                                                      triomesh_mesh_buffers *out_buffers) {
    if (!engine || !out_buffers) {
        return TRIOMESH_STATUS_INVALID_ARGUMENT;
    }
    out_buffers->vertices = nullptr;
    out_buffers->indices = nullptr;
    out_buffers->vertex_count = 0;
    out_buffers->index_count = 0;
    return copy_primitive_buffers(primitive, out_buffers);
}

triomesh_status triomesh_engine_bevel_edge(triomesh_engine_handle *engine,
                                           const triomesh_vertex *vertices,
                                           uint32_t vertex_count,
                                           const uint32_t *indices,
                                           uint32_t index_count,
                                           uint32_t edge_start,
                                           uint32_t edge_end,
                                           float amount,
                                           triomesh_mesh_buffers *out_buffers) {
    if (!engine || !out_buffers || !std::isfinite(amount) || !(amount > 0.0001f) || amount > 10.0f ||
        edge_start == edge_end) {
        return TRIOMESH_STATUS_INVALID_ARGUMENT;
    }
    out_buffers->vertices = nullptr;
    out_buffers->indices = nullptr;
    out_buffers->vertex_count = 0;
    out_buffers->index_count = 0;
    std::vector<triomesh_vertex> mesh_vertices;
    std::vector<uint32_t> mesh_indices;
    if (!copy_input(vertices, vertex_count, indices, index_count, mesh_vertices, mesh_indices) ||
        edge_start >= vertex_count || edge_end >= vertex_count) {
        return TRIOMESH_STATUS_INVALID_ARGUMENT;
    }

    struct Side {
        uint32_t triangle;
        uint32_t start_index;
        uint32_t end_index;
        uint32_t opposite;
        bool forward;
    };
    std::vector<Side> sides;
    const Vec3 start_point = from_vertex(mesh_vertices[edge_start]);
    const Vec3 end_point = from_vertex(mesh_vertices[edge_end]);
    for (uint32_t triangle = 0; triangle < mesh_indices.size() / 3; ++triangle) {
        const uint32_t ids[3] = {mesh_indices[triangle * 3], mesh_indices[triangle * 3 + 1], mesh_indices[triangle * 3 + 2]};
        int start_corner = -1;
        int end_corner = -1;
        for (int corner = 0; corner < 3; ++corner) {
            const Vec3 point = from_vertex(mesh_vertices[ids[corner]]);
            if (near_point(point, start_point)) {
                start_corner = corner;
            }
            if (near_point(point, end_point)) {
                end_corner = corner;
            }
        }
        if (start_corner < 0 || end_corner < 0 || start_corner == end_corner) {
            continue;
        }
        const int opposite = 3 - start_corner - end_corner;
        sides.push_back(Side{triangle, ids[start_corner], ids[end_corner], ids[static_cast<size_t>(opposite)], (start_corner + 1) % 3 == end_corner});
        if (sides.size() > 2) {
            return TRIOMESH_STATUS_INVALID_ARGUMENT;
        }
    }
    if (sides.empty()) {
        return TRIOMESH_STATUS_NOT_FOUND;
    }

    struct Pair {
        uint32_t start_vertex;
        uint32_t end_vertex;
    };
    std::vector<Pair> created;
    for (const Side &side : sides) {
        const Vec3 a = from_vertex(mesh_vertices[side.start_index]);
        const Vec3 b = from_vertex(mesh_vertices[side.end_index]);
        const Vec3 c = from_vertex(mesh_vertices[side.opposite]);
        const Vec3 edge = unit3(sub3(b, a));
        Vec3 toward = sub3(c, scale3(add3(a, b), 0.5f));
        toward = sub3(toward, scale3(edge, dot3(toward, edge)));
        const float altitude = length3(toward);
        if (!(altitude > 0.00001f)) {
            return TRIOMESH_STATUS_INVALID_ARGUMENT;
        }
        const Vec3 direction = unit3(toward);
        const float used = std::min(amount, altitude * 0.45f);
        const Vec3 start_inset = add3(a, scale3(direction, used));
        const Vec3 end_inset = add3(b, scale3(direction, used));
        const Vec3 normal = unit3(cross3(sub3(b, a), sub3(c, a)));
        mesh_vertices.push_back({start_inset.x, start_inset.y, start_inset.z, normal.x, normal.y, normal.z});
        mesh_vertices.push_back({end_inset.x, end_inset.y, end_inset.z, normal.x, normal.y, normal.z});
        const uint32_t new_start = static_cast<uint32_t>(mesh_vertices.size() - 2);
        const uint32_t new_end = new_start + 1;
        created.push_back(Pair{new_start, new_end});
        for (int corner = 0; corner < 3; ++corner) {
            uint32_t &slot = mesh_indices[side.triangle * 3 + static_cast<size_t>(corner)];
            if (slot == side.start_index) {
                slot = new_start;
            } else if (slot == side.end_index) {
                slot = new_end;
            }
        }
    }

    if (created.size() == 1) {
        const Side &side = sides[0];
        const Pair &pair = created[0];
        if (side.forward) {
            const uint32_t extra[] = {side.start_index, side.end_index, pair.end_vertex, side.start_index, pair.end_vertex, pair.start_vertex};
            mesh_indices.insert(mesh_indices.end(), extra, extra + 6);
        } else {
            const uint32_t extra[] = {side.end_index, side.start_index, pair.start_vertex, side.end_index, pair.start_vertex, pair.end_vertex};
            mesh_indices.insert(mesh_indices.end(), extra, extra + 6);
        }
    } else if (created.size() == 2) {
        const uint32_t a1 = created[0].start_vertex;
        const uint32_t b1 = created[0].end_vertex;
        const uint32_t a2 = created[1].start_vertex;
        const uint32_t b2 = created[1].end_vertex;
        const Vec3 p0 = from_vertex(mesh_vertices[a1]);
        const Vec3 p1 = from_vertex(mesh_vertices[b1]);
        const Vec3 p2 = from_vertex(mesh_vertices[b2]);
        const Vec3 quad_normal = cross3(sub3(p1, p0), sub3(p2, p0));
        const Vec3 outward = unit3(add3(
            unit3(cross3(sub3(from_vertex(mesh_vertices[sides[0].end_index]), from_vertex(mesh_vertices[sides[0].start_index])),
                         sub3(from_vertex(mesh_vertices[sides[0].opposite]), from_vertex(mesh_vertices[sides[0].start_index])))),
            unit3(cross3(sub3(from_vertex(mesh_vertices[sides[1].end_index]), from_vertex(mesh_vertices[sides[1].start_index])),
                         sub3(from_vertex(mesh_vertices[sides[1].opposite]), from_vertex(mesh_vertices[sides[1].start_index]))))));
        if (dot3(quad_normal, outward) >= 0.0f) {
            const uint32_t extra[] = {a1, b1, b2, a1, b2, a2};
            mesh_indices.insert(mesh_indices.end(), extra, extra + 6);
        } else {
            const uint32_t extra[] = {a1, b2, b1, a1, a2, b2};
            mesh_indices.insert(mesh_indices.end(), extra, extra + 6);
        }
    }
    return publish_buffers(std::move(mesh_vertices), std::move(mesh_indices), out_buffers);
}

triomesh_status triomesh_engine_move_vertex(triomesh_engine_handle *engine,
                                            const triomesh_vertex *vertices,
                                            uint32_t vertex_count,
                                            const uint32_t *indices,
                                            uint32_t index_count,
                                            uint32_t vertex_index,
                                            float x,
                                            float y,
                                            float z,
                                            triomesh_mesh_buffers *out_buffers) {
    if (!engine || !out_buffers || !std::isfinite(x) || !std::isfinite(y) || !std::isfinite(z)) {
        return TRIOMESH_STATUS_INVALID_ARGUMENT;
    }
    out_buffers->vertices = nullptr;
    out_buffers->indices = nullptr;
    out_buffers->vertex_count = 0;
    out_buffers->index_count = 0;
    std::vector<triomesh_vertex> mesh_vertices;
    std::vector<uint32_t> mesh_indices;
    if (!copy_input(vertices, vertex_count, indices, index_count, mesh_vertices, mesh_indices) ||
        vertex_index >= vertex_count) {
        return TRIOMESH_STATUS_INVALID_ARGUMENT;
    }
    const Vec3 original = from_vertex(mesh_vertices[vertex_index]);
    for (triomesh_vertex &vertex : mesh_vertices) {
        if (near_point(from_vertex(vertex), original)) {
            vertex.x = x;
            vertex.y = y;
            vertex.z = z;
        }
    }
    return publish_buffers(std::move(mesh_vertices), std::move(mesh_indices), out_buffers);
}

triomesh_status triomesh_engine_smooth_mesh(triomesh_engine_handle *engine,
                                            const triomesh_vertex *vertices,
                                            uint32_t vertex_count,
                                            const uint32_t *indices,
                                            uint32_t index_count,
                                            triomesh_mesh_buffers *out_buffers) {
    if (!engine || !out_buffers) {
        return TRIOMESH_STATUS_INVALID_ARGUMENT;
    }
    out_buffers->vertices = nullptr;
    out_buffers->indices = nullptr;
    out_buffers->vertex_count = 0;
    out_buffers->index_count = 0;
    std::vector<triomesh_vertex> mesh_vertices;
    std::vector<uint32_t> mesh_indices;
    if (!copy_input(vertices, vertex_count, indices, index_count, mesh_vertices, mesh_indices)) {
        return TRIOMESH_STATUS_INVALID_ARGUMENT;
    }
    std::vector<Vec3> accum(mesh_vertices.size(), {0.0f, 0.0f, 0.0f});
    std::vector<int> counts(mesh_vertices.size(), 0);
    for (size_t index = 0; index + 2 < mesh_indices.size(); index += 3) {
        const uint32_t ids[3] = {mesh_indices[index], mesh_indices[index + 1], mesh_indices[index + 2]};
        for (int corner = 0; corner < 3; ++corner) {
            const uint32_t current = ids[corner];
            const uint32_t next = ids[(corner + 1) % 3];
            accum[current] = add3(accum[current], from_vertex(mesh_vertices[next]));
            counts[current] += 1;
        }
    }
    for (size_t index = 0; index < mesh_vertices.size(); ++index) {
        if (counts[index] == 0) {
            continue;
        }
        const Vec3 average = scale3(accum[index], 1.0f / static_cast<float>(counts[index]));
        const Vec3 current = from_vertex(mesh_vertices[index]);
        const Vec3 mixed = add3(scale3(current, 0.5f), scale3(average, 0.5f));
        mesh_vertices[index].x = mixed.x;
        mesh_vertices[index].y = mixed.y;
        mesh_vertices[index].z = mixed.z;
    }
    return publish_buffers(std::move(mesh_vertices), std::move(mesh_indices), out_buffers);
}

triomesh_status triomesh_engine_inflate_mesh(triomesh_engine_handle *engine,
                                             const triomesh_vertex *vertices,
                                             uint32_t vertex_count,
                                             const uint32_t *indices,
                                             uint32_t index_count,
                                             float distance,
                                             triomesh_mesh_buffers *out_buffers) {
    if (!engine || !out_buffers || !std::isfinite(distance) || std::fabs(distance) > 10.0f) {
        return TRIOMESH_STATUS_INVALID_ARGUMENT;
    }
    out_buffers->vertices = nullptr;
    out_buffers->indices = nullptr;
    out_buffers->vertex_count = 0;
    out_buffers->index_count = 0;
    std::vector<triomesh_vertex> mesh_vertices;
    std::vector<uint32_t> mesh_indices;
    if (!copy_input(vertices, vertex_count, indices, index_count, mesh_vertices, mesh_indices)) {
        return TRIOMESH_STATUS_INVALID_ARGUMENT;
    }
    recompute_normals(mesh_vertices, mesh_indices);
    for (triomesh_vertex &vertex : mesh_vertices) {
        vertex.x += vertex.nx * distance;
        vertex.y += vertex.ny * distance;
        vertex.z += vertex.nz * distance;
    }
    return publish_buffers(std::move(mesh_vertices), std::move(mesh_indices), out_buffers);
}

void triomesh_engine_release_mesh_buffers(triomesh_mesh_buffers *buffers) {
    if (!buffers) {
        return;
    }
    std::free(buffers->vertices);
    std::free(buffers->indices);
    buffers->vertices = nullptr;
    buffers->indices = nullptr;
    buffers->vertex_count = 0;
    buffers->index_count = 0;
}

}  // extern "C"
