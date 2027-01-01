#include "triomesh/engine.h"

#include <algorithm>
#include <cmath>
#include <cstdint>
#include <cstdlib>
#include <functional>
#include <limits>
#include <mutex>
#include <string>
#include <unordered_map>
#include <unordered_set>
#include <utility>
#include <vector>

/*
 * Phase 3 native geometry engine.
 *
 * The engine owns persistent, editable meshes. Each object stores indexed
 * vertices and triangle indices; connectivity is derived from vertex
 * indices (never from floating-point coordinate comparisons) into an
 * edge->face adjacency table built on demand for validation, face grouping
 * and picking. Mutations are transactional: an operation works on a copy,
 * recomputes normals, validates the result, and only then commits and
 * increments the object revision. A failed operation leaves the mesh
 * byte-for-byte unchanged.
 *
 * The ABI v2 surface is preserved exactly; Phase 3 additions are appended
 * in engine.h and never alter v2 signatures, layouts or semantics.
 */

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

/* Phase 3 geometry limits. Checked before any large allocation/copy. */
constexpr uint32_t kMaximumVerticesPerMesh = 1000000u;
constexpr uint32_t kMaximumIndicesPerMesh = 3000000u;
constexpr uint32_t kMaximumObjectsPerEngine = 10000u;
constexpr uint64_t kMaximumTotalVerticesPerEngine = 5000000u;
constexpr uint32_t kLegacyMaximumVertices = 200000u;
constexpr uint32_t kLegacyMaximumIndices = 240000u;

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
bool finite3(Vec3 a) { return std::isfinite(a.x) && std::isfinite(a.y) && std::isfinite(a.z); }

uint64_t edge_key(uint32_t a, uint32_t b) {
    const uint32_t lo = std::min(a, b);
    const uint32_t hi = std::max(a, b);
    return (static_cast<uint64_t>(lo) << 32) | static_cast<uint64_t>(hi);
}

/* Flat BVH over triangles, cached per object and rebuilt after mutation. */
struct BvhNode {
    float min_x = 0.0f, min_y = 0.0f, min_z = 0.0f;
    float max_x = 0.0f, max_y = 0.0f, max_z = 0.0f;
    uint32_t left = 0;
    uint32_t right = 0;
    uint32_t start = 0;
    uint32_t count = 0; /* >0 means leaf */
};

struct Bvh {
    std::vector<uint32_t> triangles;
    std::vector<BvhNode> nodes;
};

}  // namespace

struct triomesh_engine_handle {
    struct Object {
        uint64_t id = 0;
        triomesh_primitive_type primitive = TRIOMESH_PRIMITIVE_CUBE;
        std::string name;
        std::vector<triomesh_vertex> vertices;
        std::vector<uint32_t> indices;
        uint64_t revision = 1;
        mutable Bvh bvh;
        mutable uint64_t bvh_revision = std::numeric_limits<uint64_t>::max();
    };

    std::mutex mutex;
    std::vector<Object> objects;
    uint64_t next_object_id = 1;
};

namespace {

/* ------------------------------------------------------------------ */
/* Validation                                                          */
/* ------------------------------------------------------------------ */

bool validate_buffers_basic(const std::vector<triomesh_vertex> &vertices,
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

struct QuantizedPoint {
    int64_t x, y, z;
    bool operator==(const QuantizedPoint &other) const {
        return x == other.x && y == other.y && z == other.z;
    }
};

struct QuantizedPointHash {
    size_t operator()(const QuantizedPoint &p) const noexcept {
        uint64_t h = static_cast<uint64_t>(p.x) * 0x9E3779B97F4A7C15ull;
        h ^= static_cast<uint64_t>(p.y) * 0xC2B2AE3D27D4EB4Full;
        h ^= static_cast<uint64_t>(p.z) * 0x165667B19E3779F9ull;
        h ^= h >> 29;
        return static_cast<size_t>(h);
    }
};

QuantizedPoint quantize(Vec3 p) {
    return {static_cast<int64_t>(std::llround(static_cast<double>(p.x) * 10000.0)),
            static_cast<int64_t>(std::llround(static_cast<double>(p.y) * 10000.0)),
            static_cast<int64_t>(std::llround(static_cast<double>(p.z) * 10000.0))};
}

/*
 * Detailed topology validation. Fatal conditions (invalid indices,
 * non-finite positions/normals, zero-length normals, degenerate faces,
 * non-manifold edges) make the mesh unfit to commit. Boundary edges,
 * disconnected components, duplicate positions and isolated vertices are
 * reported but are legitimate mesh states (open/partial geometry).
 */
triomesh_status validate_detailed(const std::vector<triomesh_vertex> &vertices,
                                  const std::vector<uint32_t> &indices,
                                  triomesh_validation_report *report) {
    triomesh_validation_report local{};
    local.vertex_count = static_cast<uint32_t>(vertices.size());
    local.face_count = static_cast<uint32_t>(indices.size() / 3);
    if (report) {
        *report = local;
    }
    if (vertices.empty() || indices.empty() || indices.size() % 3 != 0) {
        return TRIOMESH_STATUS_INVALID_MESH;
    }
    const uint32_t vertex_count = static_cast<uint32_t>(vertices.size());
    bool fatal = false;

    for (const triomesh_vertex &vertex : vertices) {
        const bool finite = std::isfinite(vertex.x) && std::isfinite(vertex.y) &&
                            std::isfinite(vertex.z) && std::isfinite(vertex.nx) &&
                            std::isfinite(vertex.ny) && std::isfinite(vertex.nz);
        const float nlen2 = vertex.nx * vertex.nx + vertex.ny * vertex.ny + vertex.nz * vertex.nz;
        if (!finite || !(nlen2 > 0.0f)) {
            local.non_finite_count += 1;
            fatal = true;
        }
    }
    for (const uint32_t index : indices) {
        if (index >= vertex_count) {
            local.invalid_index_count += 1;
            fatal = true;
        }
    }
    if (local.invalid_index_count > 0) {
        local.flags |= TRIOMESH_VALIDATION_INVALID_INDICES;
    }
    if (local.non_finite_count > 0) {
        local.flags |= TRIOMESH_VALIDATION_NON_FINITE;
    }
    if (fatal) {
        if (report) {
            *report = local;
        }
        return TRIOMESH_STATUS_INVALID_MESH;
    }

    /* Duplicate positions (exact quantized position seen before). */
    {
        std::unordered_set<QuantizedPoint, QuantizedPointHash> seen;
        seen.reserve(vertices.size() * 2);
        for (const triomesh_vertex &vertex : vertices) {
            if (!seen.insert(quantize(from_vertex(vertex))).second) {
                local.duplicate_vertex_count += 1;
            }
        }
        if (local.duplicate_vertex_count > 0) {
            local.flags |= TRIOMESH_VALIDATION_DUPLICATES;
        }
    }

    /* Degenerate faces: repeated index, or (relative) zero area. */
    const uint32_t face_count = local.face_count;
    for (uint32_t face = 0; face < face_count; ++face) {
        const uint32_t a = indices[face * 3];
        const uint32_t b = indices[face * 3 + 1];
        const uint32_t c = indices[face * 3 + 2];
        bool degenerate = (a == b || b == c || a == c);
        if (!degenerate) {
            const Vec3 pa = from_vertex(vertices[a]);
            const Vec3 pb = from_vertex(vertices[b]);
            const Vec3 pc = from_vertex(vertices[c]);
            const Vec3 e1 = sub3(pb, pa);
            const Vec3 e2 = sub3(pc, pa);
            const float scale = length3(e1) * length3(e2);
            const float cross_len = length3(cross3(e1, e2));
            if (!(scale > 0.0f) || cross_len <= 1e-7f * scale) {
                degenerate = true;
            }
        }
        if (degenerate) {
            local.degenerate_face_count += 1;
        }
    }
    if (local.degenerate_face_count > 0) {
        local.flags |= TRIOMESH_VALIDATION_DEGENERATE;
        fatal = true;
    }

    /* Edge adjacency, boundary/non-manifold counts, components. */
    std::unordered_map<uint64_t, std::vector<uint32_t>> edge_faces;
    edge_faces.reserve(static_cast<size_t>(face_count) * 2);
    std::vector<char> referenced(vertex_count, 0);
    for (uint32_t face = 0; face < face_count; ++face) {
        const uint32_t ids[3] = {indices[face * 3], indices[face * 3 + 1], indices[face * 3 + 2]};
        for (int corner = 0; corner < 3; ++corner) {
            referenced[ids[corner]] = 1;
            edge_faces[edge_key(ids[corner], ids[(corner + 1) % 3])].push_back(face);
        }
    }
    local.edge_count = static_cast<uint32_t>(edge_faces.size());
    for (const auto &entry : edge_faces) {
        if (entry.second.size() == 1) {
            local.boundary_edge_count += 1;
        } else if (entry.second.size() > 2) {
            local.non_manifold_edge_count += 1;
        }
    }
    if (local.boundary_edge_count > 0) {
        local.flags |= TRIOMESH_VALIDATION_BOUNDARY_EDGES;
    }
    if (local.non_manifold_edge_count > 0) {
        local.flags |= TRIOMESH_VALIDATION_NON_MANIFOLD;
        fatal = true;
    }
    for (const char flag : referenced) {
        if (!flag) {
            local.isolated_vertex_count += 1;
        }
    }
    if (local.isolated_vertex_count > 0) {
        local.flags |= TRIOMESH_VALIDATION_ISOLATED_VERTICES;
    }

    /* Connected components over faces sharing an undirected edge. */
    if (face_count > 0) {
        std::vector<uint32_t> parent(face_count);
        for (uint32_t i = 0; i < face_count; ++i) {
            parent[i] = i;
        }
        std::function<uint32_t(uint32_t)> find_root = [&](uint32_t x) {
            uint32_t root = x;
            while (parent[root] != root) {
                root = parent[root];
            }
            while (parent[x] != x) {
                const uint32_t next = parent[x];
                parent[x] = root;
                x = next;
            }
            return root;
        };
        for (const auto &entry : edge_faces) {
            const std::vector<uint32_t> &faces = entry.second;
            for (size_t i = 1; i < faces.size(); ++i) {
                const uint32_t ra = find_root(faces[0]);
                const uint32_t rb = find_root(faces[i]);
                if (ra != rb) {
                    parent[rb] = ra;
                }
            }
        }
        uint32_t components = 0;
        for (uint32_t face = 0; face < face_count; ++face) {
            if (find_root(face) == face) {
                components += 1;
            }
        }
        local.component_count = components;
        if (components > 1) {
            local.flags |= TRIOMESH_VALIDATION_DISCONNECTED;
        }
    }

    if (report) {
        *report = local;
    }
    return fatal ? TRIOMESH_STATUS_INVALID_MESH : TRIOMESH_STATUS_OK;
}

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

/* ------------------------------------------------------------------ */
/* Primitive generators (unchanged from ABI v2)                        */
/* ------------------------------------------------------------------ */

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
    const auto ring_vertex_index = [cols](uint32_t row, uint32_t column) {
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

triomesh_engine_handle::Object *find_object(triomesh_engine_handle *engine, uint64_t id) noexcept {
    const auto it = std::find_if(engine->objects.begin(), engine->objects.end(),
                                 [id](const triomesh_engine_handle::Object &object) {
                                     return object.id == id;
                                 });
    return it == engine->objects.end() ? nullptr : &*it;
}

bool copy_input_legacy(const triomesh_vertex *vertices,
                       uint32_t vertex_count,
                       const uint32_t *indices,
                       uint32_t index_count,
                       std::vector<triomesh_vertex> &out_vertices,
                       std::vector<uint32_t> &out_indices) {
    if (!vertices || !indices || vertex_count < 3 || index_count < 3 || index_count % 3 != 0 ||
        vertex_count > kLegacyMaximumVertices || index_count > kLegacyMaximumIndices) {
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

/* Position-equivalence classes over quantized positions. Used where the
 * render mesh intentionally splits vertices (e.g. cube face corners):
 * connectivity by index alone cannot see that two indices are the same
 * corner. Classes are precomputed once per operation (linear), replacing
 * the previous per-triangle floating-point distance searches. */
std::vector<uint32_t> position_classes(const std::vector<triomesh_vertex> &vertices) {
    std::vector<uint32_t> classes(vertices.size(), 0);
    std::unordered_map<QuantizedPoint, uint32_t, QuantizedPointHash> ids;
    ids.reserve(vertices.size() * 2);
    uint32_t next = 0;
    for (size_t i = 0; i < vertices.size(); ++i) {
        const QuantizedPoint key = quantize(from_vertex(vertices[i]));
        const auto it = ids.find(key);
        if (it == ids.end()) {
            ids.emplace(key, next);
            classes[i] = next;
            next += 1;
        } else {
            classes[i] = it->second;
        }
    }
    return classes;
}

/* ------------------------------------------------------------------ */
/* Stateless edit cores (shared by ABI v2 functions and Phase 3)       */
/* ------------------------------------------------------------------ */

triomesh_status bevel_edge_inplace(std::vector<triomesh_vertex> &mesh_vertices,
                                   std::vector<uint32_t> &mesh_indices,
                                   uint32_t edge_start,
                                   uint32_t edge_end,
                                   float amount) {
    struct Side {
        uint32_t triangle;
        uint32_t start_index;
        uint32_t end_index;
        uint32_t opposite;
        bool forward;
    };
    const std::vector<uint32_t> classes = position_classes(mesh_vertices);
    const uint32_t start_class = classes[edge_start];
    const uint32_t end_class = classes[edge_end];
    if (start_class == end_class) {
        return TRIOMESH_STATUS_INVALID_ARGUMENT;
    }
    std::vector<Side> sides;
    for (uint32_t triangle = 0; triangle < mesh_indices.size() / 3; ++triangle) {
        const uint32_t ids[3] = {mesh_indices[triangle * 3], mesh_indices[triangle * 3 + 1], mesh_indices[triangle * 3 + 2]};
        int start_corner = -1;
        int end_corner = -1;
        for (int corner = 0; corner < 3; ++corner) {
            if (classes[ids[corner]] == start_class) {
                start_corner = corner;
            }
            if (classes[ids[corner]] == end_class) {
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
    return TRIOMESH_STATUS_OK;
}

void smooth_inplace(std::vector<triomesh_vertex> &mesh_vertices,
                    const std::vector<uint32_t> &mesh_indices,
                    float strength) {
    const float factor = 0.5f * strength;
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
        const Vec3 mixed = add3(scale3(current, 1.0f - factor), scale3(average, factor));
        mesh_vertices[index].x = mixed.x;
        mesh_vertices[index].y = mixed.y;
        mesh_vertices[index].z = mixed.z;
    }
}

triomesh_status publish_buffers(std::vector<triomesh_vertex> vertices,
                                std::vector<uint32_t> indices,
                                triomesh_mesh_buffers *out_buffers) {
    recompute_normals(vertices, indices);
    const triomesh_status validation = validate_detailed(vertices, indices, nullptr);
    if (validation != TRIOMESH_STATUS_OK) {
        return validation == TRIOMESH_STATUS_INVALID_MESH ? TRIOMESH_STATUS_INVALID_MESH
                                                          : TRIOMESH_STATUS_INTERNAL_ERROR;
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

void zero_buffers(triomesh_mesh_buffers *buffers) {
    buffers->vertices = nullptr;
    buffers->indices = nullptr;
    buffers->vertex_count = 0;
    buffers->index_count = 0;
}

}  // namespace

extern "C" {

triomesh_status triomesh_engine_get_info(triomesh_engine_info *out_info) {
    if (!out_info) {
        return TRIOMESH_STATUS_INVALID_ARGUMENT;
    }
    out_info->abi_version = TRIOMESH_ENGINE_ABI_VERSION;
    out_info->project_format_version = TRIOMESH_PROJECT_FORMAT_VERSION;
    out_info->feature_flags = TRIOMESH_FEATURE_ALL_PHASE3;
    out_info->reserved = 0;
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
        if (!validate_buffers_basic(object.vertices, object.indices)) {
            return TRIOMESH_STATUS_INTERNAL_ERROR;
        }
        std::lock_guard<std::mutex> lock(engine->mutex);
        if (engine->objects.size() >= kMaximumObjectsPerEngine) {
            return TRIOMESH_STATUS_LIMIT_EXCEEDED;
        }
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
    zero_buffers(out_buffers);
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
        if (!validate_buffers_basic(vertices_copy, indices_copy)) {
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

triomesh_status triomesh_engine_get_primitive_buffers(triomesh_engine_handle *engine,
                                                      triomesh_primitive_type primitive,
                                                      triomesh_mesh_buffers *out_buffers) {
    if (!engine || !out_buffers) {
        return TRIOMESH_STATUS_INVALID_ARGUMENT;
    }
    zero_buffers(out_buffers);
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
        if (!validate_buffers_basic(vertices, indices)) {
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
    zero_buffers(out_buffers);
    std::vector<triomesh_vertex> mesh_vertices;
    std::vector<uint32_t> mesh_indices;
    if (!copy_input_legacy(vertices, vertex_count, indices, index_count, mesh_vertices, mesh_indices) ||
        edge_start >= vertex_count || edge_end >= vertex_count) {
        return TRIOMESH_STATUS_INVALID_ARGUMENT;
    }
    const triomesh_status status = bevel_edge_inplace(mesh_vertices, mesh_indices, edge_start, edge_end, amount);
    if (status != TRIOMESH_STATUS_OK) {
        return status;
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
    zero_buffers(out_buffers);
    std::vector<triomesh_vertex> mesh_vertices;
    std::vector<uint32_t> mesh_indices;
    if (!copy_input_legacy(vertices, vertex_count, indices, index_count, mesh_vertices, mesh_indices) ||
        vertex_index >= vertex_count) {
        return TRIOMESH_STATUS_INVALID_ARGUMENT;
    }
    const std::vector<uint32_t> classes = position_classes(mesh_vertices);
    const uint32_t target_class = classes[vertex_index];
    for (size_t i = 0; i < mesh_vertices.size(); ++i) {
        if (classes[i] == target_class) {
            mesh_vertices[i].x = x;
            mesh_vertices[i].y = y;
            mesh_vertices[i].z = z;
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
    zero_buffers(out_buffers);
    std::vector<triomesh_vertex> mesh_vertices;
    std::vector<uint32_t> mesh_indices;
    if (!copy_input_legacy(vertices, vertex_count, indices, index_count, mesh_vertices, mesh_indices)) {
        return TRIOMESH_STATUS_INVALID_ARGUMENT;
    }
    smooth_inplace(mesh_vertices, mesh_indices, 1.0f);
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
    zero_buffers(out_buffers);
    std::vector<triomesh_vertex> mesh_vertices;
    std::vector<uint32_t> mesh_indices;
    if (!copy_input_legacy(vertices, vertex_count, indices, index_count, mesh_vertices, mesh_indices)) {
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

/* ------------------------------------------------------------------ */
/* Phase 3: persistent meshes, validation, transactions, picking       */
/* ------------------------------------------------------------------ */

namespace {

bool mesh_within_limits(uint32_t vertex_count, uint32_t index_count) {
    return vertex_count >= 3 && index_count >= 3 && index_count % 3 == 0 &&
           vertex_count <= kMaximumVerticesPerMesh && index_count <= kMaximumIndicesPerMesh;
}

/* Copies caller buffers into owned vectors after limit checks performed
 * before any allocation sized by the caller. */
triomesh_status copy_caller_mesh(const triomesh_vertex *vertices,
                                 uint32_t vertex_count,
                                 const uint32_t *indices,
                                 uint32_t index_count,
                                 std::vector<triomesh_vertex> &out_vertices,
                                 std::vector<uint32_t> &out_indices) {
    if (!vertices || !indices) {
        return TRIOMESH_STATUS_INVALID_ARGUMENT;
    }
    if (!mesh_within_limits(vertex_count, index_count)) {
        return TRIOMESH_STATUS_LIMIT_EXCEEDED;
    }
    out_vertices.assign(vertices, vertices + vertex_count);
    out_indices.assign(indices, indices + index_count);
    return TRIOMESH_STATUS_OK;
}

/* Transactional mutation helper: copies the stored mesh, applies the edit,
 * recomputes normals, validates, and commits only on success. The caller
 * holds engine->mutex. Returns the resulting face count via out_faces. */
template <typename Edit>
triomesh_status transact_object(triomesh_engine_handle *engine,
                                uint64_t object_id,
                                Edit &&edit,
                                uint32_t *out_faces) {
    triomesh_engine_handle::Object *object = find_object(engine, object_id);
    if (!object) {
        return TRIOMESH_STATUS_NOT_FOUND;
    }
    std::vector<triomesh_vertex> vertices = object->vertices;
    std::vector<uint32_t> indices = object->indices;
    const triomesh_status status = edit(vertices, indices);
    if (status != TRIOMESH_STATUS_OK) {
        return status;
    }
    if (vertices.size() > kMaximumVerticesPerMesh || indices.size() > kMaximumIndicesPerMesh) {
        return TRIOMESH_STATUS_LIMIT_EXCEEDED;
    }
    recompute_normals(vertices, indices);
    const triomesh_status validation = validate_detailed(vertices, indices, nullptr);
    if (validation != TRIOMESH_STATUS_OK) {
        return validation;
    }
    object->vertices = std::move(vertices);
    object->indices = std::move(indices);
    object->revision += 1;
    object->bvh = Bvh{};
    object->bvh_revision = std::numeric_limits<uint64_t>::max();
    if (out_faces) {
        *out_faces = static_cast<uint32_t>(object->indices.size() / 3);
    }
    return TRIOMESH_STATUS_OK;
}

/* Directed edge -> (face, corner) adjacency used by face grouping. */
using EdgeFaceMap = std::unordered_map<uint64_t, std::vector<uint32_t>>;

EdgeFaceMap build_edge_face_map(const std::vector<uint32_t> &indices) {
    EdgeFaceMap map;
    map.reserve(indices.size());
    const uint32_t face_count = static_cast<uint32_t>(indices.size() / 3);
    for (uint32_t face = 0; face < face_count; ++face) {
        const uint32_t ids[3] = {indices[face * 3], indices[face * 3 + 1], indices[face * 3 + 2]};
        for (int corner = 0; corner < 3; ++corner) {
            map[edge_key(ids[corner], ids[(corner + 1) % 3])].push_back(face);
        }
    }
    return map;
}

bool triangle_normal_at(const std::vector<triomesh_vertex> &vertices,
                        const std::vector<uint32_t> &indices,
                        uint32_t triangle,
                        Vec3 &out_normal) {
    const uint32_t a = indices[triangle * 3];
    const uint32_t b = indices[triangle * 3 + 1];
    const uint32_t c = indices[triangle * 3 + 2];
    const Vec3 n = cross3(sub3(from_vertex(vertices[b]), from_vertex(vertices[a])),
                          sub3(from_vertex(vertices[c]), from_vertex(vertices[a])));
    if (!(length3(n) > 0.0f)) {
        return false;
    }
    out_normal = unit3(n);
    return true;
}

Vec3 group_normal(const std::vector<triomesh_vertex> &vertices,
                  const std::vector<uint32_t> &indices,
                  const std::vector<uint32_t> &triangles) {
    Vec3 accumulated{0.0f, 0.0f, 0.0f};
    for (const uint32_t triangle : triangles) {
        Vec3 normal{0.0f, 0.0f, 0.0f};
        if (triangle_normal_at(vertices, indices, triangle, normal)) {
            accumulated = add3(accumulated, normal);
        }
    }
    return unit3(accumulated);
}

/* Shared split-face core for extrude/inset/bevel. Duplicates the selected
 * triangles' corners, relocates the copies, and stitches boundary edges
 * with side quads. Connectivity is by vertex index only. */
triomesh_status split_faces(std::vector<triomesh_vertex> &vertices,
                            std::vector<uint32_t> &indices,
                            const std::vector<uint32_t> &selected,
                            const std::function<Vec3(Vec3)> &relocate) {
    const uint32_t face_count = static_cast<uint32_t>(indices.size() / 3);
    const Vec3 normal = group_normal(vertices, indices, selected);
    std::unordered_map<uint32_t, uint32_t> remap;
    remap.reserve(selected.size() * 3);
    for (const uint32_t triangle : selected) {
        if (triangle >= face_count) {
            return TRIOMESH_STATUS_INVALID_ARGUMENT;
        }
        for (int corner = 0; corner < 3; ++corner) {
            const uint32_t source = indices[triangle * 3 + static_cast<uint32_t>(corner)];
            if (remap.find(source) != remap.end()) {
                continue;
            }
            const Vec3 point = relocate(from_vertex(vertices[source]));
            if (!finite3(point)) {
                return TRIOMESH_STATUS_INVALID_ARGUMENT;
            }
            vertices.push_back({point.x, point.y, point.z, normal.x, normal.y, normal.z});
            remap.emplace(source, static_cast<uint32_t>(vertices.size() - 1));
        }
    }

    std::unordered_map<uint64_t, int> edge_uses;
    std::unordered_map<uint64_t, std::pair<uint32_t, uint32_t>> directed;
    edge_uses.reserve(selected.size() * 3);
    for (const uint32_t triangle : selected) {
        const uint32_t corners[3] = {indices[triangle * 3], indices[triangle * 3 + 1], indices[triangle * 3 + 2]};
        for (int edge = 0; edge < 3; ++edge) {
            const uint32_t start = corners[edge];
            const uint32_t end = corners[(edge + 1) % 3];
            const uint64_t key = edge_key(start, end);
            edge_uses[key] += 1;
            directed.emplace(key, std::make_pair(start, end));
        }
    }
    const size_t original_index_count = indices.size();
    for (const auto &entry : edge_uses) {
        if (entry.second != 1) {
            continue;
        }
        const auto directed_it = directed.find(entry.first);
        if (directed_it == directed.end()) {
            continue;
        }
        const uint32_t start = directed_it->second.first;
        const uint32_t end = directed_it->second.second;
        const auto new_start_it = remap.find(start);
        const auto new_end_it = remap.find(end);
        if (new_start_it == remap.end() || new_end_it == remap.end()) {
            continue;
        }
        const uint32_t new_start = new_start_it->second;
        const uint32_t new_end = new_end_it->second;
        const uint32_t quad[] = {start, end, new_end, start, new_end, new_start};
        indices.insert(indices.end(), quad, quad + 6);
    }
    (void)original_index_count;
    for (const uint32_t triangle : selected) {
        for (int corner = 0; corner < 3; ++corner) {
            uint32_t &slot = indices[triangle * 3 + static_cast<uint32_t>(corner)];
            const auto it = remap.find(slot);
            if (it == remap.end()) {
                return TRIOMESH_STATUS_INTERNAL_ERROR;
            }
            slot = it->second;
        }
    }
    return TRIOMESH_STATUS_OK;
}

bool select_valid_faces(const std::vector<uint32_t> &indices,
                        const uint32_t *face_indices,
                        uint32_t face_count,
                        std::vector<uint32_t> &out_selected) {
    if (!face_indices || face_count == 0) {
        return false;
    }
    const uint32_t total = static_cast<uint32_t>(indices.size() / 3);
    out_selected.clear();
    std::unordered_set<uint32_t> seen;
    seen.reserve(face_count * 2);
    for (uint32_t i = 0; i < face_count; ++i) {
        const uint32_t face = face_indices[i];
        if (face >= total) {
            return false;
        }
        if (seen.insert(face).second) {
            out_selected.push_back(face);
        }
    }
    std::sort(out_selected.begin(), out_selected.end());
    return !out_selected.empty();
}

/* ------------------------------------------------------------------ */
/* Flat BVH for triangle picking                                       */
/* ------------------------------------------------------------------ */

struct TriBounds {
    float min_x, min_y, min_z, max_x, max_y, max_z;
    Vec3 centroid;
};

TriBounds triangle_bounds(const std::vector<triomesh_vertex> &vertices,
                          const std::vector<uint32_t> &indices,
                          uint32_t triangle) {
    const Vec3 a = from_vertex(vertices[indices[triangle * 3]]);
    const Vec3 b = from_vertex(vertices[indices[triangle * 3 + 1]]);
    const Vec3 c = from_vertex(vertices[indices[triangle * 3 + 2]]);
    TriBounds bounds;
    bounds.min_x = std::min({a.x, b.x, c.x});
    bounds.min_y = std::min({a.y, b.y, c.y});
    bounds.min_z = std::min({a.z, b.z, c.z});
    bounds.max_x = std::max({a.x, b.x, c.x});
    bounds.max_y = std::max({a.y, b.y, c.y});
    bounds.max_z = std::max({a.z, b.z, c.z});
    bounds.centroid = scale3(add3(add3(a, b), c), 1.0f / 3.0f);
    return bounds;
}

uint32_t build_bvh_range(std::vector<uint32_t> &order,
                         std::vector<BvhNode> &nodes,
                         const std::vector<TriBounds> &bounds,
                         uint32_t start,
                         uint32_t count) {
    const uint32_t node_index = static_cast<uint32_t>(nodes.size());
    nodes.emplace_back();
    TriBounds merged = bounds[order[start]];
    for (uint32_t i = start + 1; i < start + count; ++i) {
        const TriBounds &b = bounds[order[i]];
        merged.min_x = std::min(merged.min_x, b.min_x);
        merged.min_y = std::min(merged.min_y, b.min_y);
        merged.min_z = std::min(merged.min_z, b.min_z);
        merged.max_x = std::max(merged.max_x, b.max_x);
        merged.max_y = std::max(merged.max_y, b.max_y);
        merged.max_z = std::max(merged.max_z, b.max_z);
    }
    nodes[node_index].min_x = merged.min_x;
    nodes[node_index].min_y = merged.min_y;
    nodes[node_index].min_z = merged.min_z;
    nodes[node_index].max_x = merged.max_x;
    nodes[node_index].max_y = merged.max_y;
    nodes[node_index].max_z = merged.max_z;

    constexpr uint32_t kLeafSize = 8;
    if (count <= kLeafSize) {
        nodes[node_index].start = start;
        nodes[node_index].count = count;
        return node_index;
    }
    Vec3 cmin = bounds[order[start]].centroid;
    Vec3 cmax = cmin;
    for (uint32_t i = start + 1; i < start + count; ++i) {
        const Vec3 c = bounds[order[i]].centroid;
        cmin = {std::min(cmin.x, c.x), std::min(cmin.y, c.y), std::min(cmin.z, c.z)};
        cmax = {std::max(cmax.x, c.x), std::max(cmax.y, c.y), std::max(cmax.z, c.z)};
    }
    const float ex = cmax.x - cmin.x;
    const float ey = cmax.y - cmin.y;
    const float ez = cmax.z - cmin.z;
    const int axis = (ex >= ey && ex >= ez) ? 0 : (ey >= ez ? 1 : 2);
    const uint32_t mid = start + count / 2;
    std::nth_element(order.begin() + static_cast<std::ptrdiff_t>(start),
                     order.begin() + static_cast<std::ptrdiff_t>(mid),
                     order.begin() + static_cast<std::ptrdiff_t>(start + count),
                     [&](uint32_t lhs, uint32_t rhs) {
                         const float l = axis == 0 ? bounds[lhs].centroid.x : (axis == 1 ? bounds[lhs].centroid.y : bounds[lhs].centroid.z);
                         const float r = axis == 0 ? bounds[rhs].centroid.x : (axis == 1 ? bounds[rhs].centroid.y : bounds[rhs].centroid.z);
                         return l < r;
                     });
    const uint32_t left = build_bvh_range(order, nodes, bounds, start, mid - start);
    const uint32_t right = build_bvh_range(order, nodes, bounds, mid, start + count - mid);
    nodes[node_index].left = left;
    nodes[node_index].right = right;
    nodes[node_index].count = 0;
    return node_index;
}

const Bvh &object_bvh(const triomesh_engine_handle::Object &object) {
    if (object.bvh_revision == object.revision && !object.bvh.nodes.empty()) {
        return object.bvh;
    }
    const uint32_t face_count = static_cast<uint32_t>(object.indices.size() / 3);
    object.bvh.triangles.resize(face_count);
    std::vector<TriBounds> bounds;
    bounds.reserve(face_count);
    for (uint32_t face = 0; face < face_count; ++face) {
        object.bvh.triangles[face] = face;
        bounds.push_back(triangle_bounds(object.vertices, object.indices, face));
    }
    object.bvh.nodes.clear();
    if (face_count > 0) {
        build_bvh_range(object.bvh.triangles, object.bvh.nodes, bounds, 0, face_count);
    }
    object.bvh_revision = object.revision;
    return object.bvh;
}

bool ray_box(const BvhNode &node, Vec3 origin, Vec3 direction) {
    float t_min = 0.0f;
    float t_max = std::numeric_limits<float>::max();
    const float origins[3] = {origin.x, origin.y, origin.z};
    const float directions[3] = {direction.x, direction.y, direction.z};
    const float minima[3] = {node.min_x, node.min_y, node.min_z};
    const float maxima[3] = {node.max_x, node.max_y, node.max_z};
    for (int axis = 0; axis < 3; ++axis) {
        if (std::fabs(directions[axis]) < 1e-12f) {
            if (origins[axis] < minima[axis] || origins[axis] > maxima[axis]) {
                return false;
            }
            continue;
        }
        float t1 = (minima[axis] - origins[axis]) / directions[axis];
        float t2 = (maxima[axis] - origins[axis]) / directions[axis];
        if (t1 > t2) {
            std::swap(t1, t2);
        }
        t_min = std::max(t_min, t1);
        t_max = std::min(t_max, t2);
        if (t_min > t_max) {
            return false;
        }
    }
    return t_max >= 0.0f;
}

/* Moller-Trumbore. Returns ray parameter t (>0) or -1 on miss. */
float ray_triangle(Vec3 origin, Vec3 direction, Vec3 a, Vec3 b, Vec3 c) {
    const Vec3 edge1 = sub3(b, a);
    const Vec3 edge2 = sub3(c, a);
    const Vec3 p = cross3(direction, edge2);
    const float determinant = dot3(edge1, p);
    if (std::fabs(determinant) < 1e-12f) {
        return -1.0f;
    }
    const float inverse = 1.0f / determinant;
    const Vec3 offset = sub3(origin, a);
    const float u = dot3(offset, p) * inverse;
    if (u < 0.0f || u > 1.0f) {
        return -1.0f;
    }
    const Vec3 q = cross3(offset, edge1);
    const float v = dot3(direction, q) * inverse;
    if (v < 0.0f || u + v > 1.0f) {
        return -1.0f;
    }
    const float t = dot3(edge2, q) * inverse;
    return t > 0.0f ? t : -1.0f;
}

bool valid_ray(Vec3 origin, Vec3 direction) {
    return finite3(origin) && finite3(direction) && length3(direction) > 1e-12f;
}

}  // namespace

extern "C" {

triomesh_status triomesh_engine_create_mesh_object(
    triomesh_engine_handle *engine,
    const char *name,
    const triomesh_vertex *vertices,
    uint32_t vertex_count,
    const uint32_t *indices,
    uint32_t index_count,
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
        std::vector<triomesh_vertex> mesh_vertices;
        std::vector<uint32_t> mesh_indices;
        const triomesh_status copy_status =
            copy_caller_mesh(vertices, vertex_count, indices, index_count, mesh_vertices, mesh_indices);
        if (copy_status != TRIOMESH_STATUS_OK) {
            return copy_status;
        }
        recompute_normals(mesh_vertices, mesh_indices);
        const triomesh_status validation = validate_detailed(mesh_vertices, mesh_indices, nullptr);
        if (validation != TRIOMESH_STATUS_OK) {
            return validation;
        }
        std::lock_guard<std::mutex> lock(engine->mutex);
        if (engine->objects.size() >= kMaximumObjectsPerEngine) {
            return TRIOMESH_STATUS_LIMIT_EXCEEDED;
        }
        uint64_t total_vertices = 0;
        for (const auto &existing : engine->objects) {
            total_vertices += existing.vertices.size();
        }
        if (total_vertices + mesh_vertices.size() > kMaximumTotalVerticesPerEngine) {
            return TRIOMESH_STATUS_LIMIT_EXCEEDED;
        }
        if (engine->next_object_id == std::numeric_limits<uint64_t>::max()) {
            return TRIOMESH_STATUS_INTERNAL_ERROR;
        }
        triomesh_engine_handle::Object object;
        object.id = engine->next_object_id;
        object.primitive = TRIOMESH_PRIMITIVE_CUBE;
        object.name = object_name;
        object.vertices = std::move(mesh_vertices);
        object.indices = std::move(mesh_indices);
        engine->objects.push_back(std::move(object));
        *out_object_id = engine->next_object_id;
        ++engine->next_object_id;
        return TRIOMESH_STATUS_OK;
    } catch (...) {
        return TRIOMESH_STATUS_INTERNAL_ERROR;
    }
}

triomesh_status triomesh_engine_set_mesh_buffers(
    triomesh_engine_handle *engine,
    uint64_t object_id,
    const triomesh_vertex *vertices,
    uint32_t vertex_count,
    const uint32_t *indices,
    uint32_t index_count) {
    if (!engine || object_id == 0) {
        return TRIOMESH_STATUS_INVALID_ARGUMENT;
    }
    try {
        std::vector<triomesh_vertex> mesh_vertices;
        std::vector<uint32_t> mesh_indices;
        const triomesh_status copy_status =
            copy_caller_mesh(vertices, vertex_count, indices, index_count, mesh_vertices, mesh_indices);
        if (copy_status != TRIOMESH_STATUS_OK) {
            return copy_status;
        }
        recompute_normals(mesh_vertices, mesh_indices);
        const triomesh_status validation = validate_detailed(mesh_vertices, mesh_indices, nullptr);
        if (validation != TRIOMESH_STATUS_OK) {
            return validation;
        }
        std::lock_guard<std::mutex> lock(engine->mutex);
        triomesh_engine_handle::Object *object = find_object(engine, object_id);
        if (!object) {
            return TRIOMESH_STATUS_NOT_FOUND;
        }
        object->vertices = std::move(mesh_vertices);
        object->indices = std::move(mesh_indices);
        object->revision += 1;
        object->bvh = Bvh{};
        object->bvh_revision = std::numeric_limits<uint64_t>::max();
        return TRIOMESH_STATUS_OK;
    } catch (...) {
        return TRIOMESH_STATUS_INTERNAL_ERROR;
    }
}

triomesh_status triomesh_engine_validate_buffers(
    const triomesh_vertex *vertices,
    uint32_t vertex_count,
    const uint32_t *indices,
    uint32_t index_count,
    triomesh_validation_report *out_report) {
    if (!vertices || !indices || !out_report) {
        return TRIOMESH_STATUS_INVALID_ARGUMENT;
    }
    *out_report = triomesh_validation_report{};
    try {
        if (vertex_count > kMaximumVerticesPerMesh || index_count > kMaximumIndicesPerMesh) {
            out_report->flags = TRIOMESH_VALIDATION_INVALID_INDICES;
            return TRIOMESH_STATUS_LIMIT_EXCEEDED;
        }
        std::vector<triomesh_vertex> mesh_vertices(vertices, vertices + vertex_count);
        std::vector<uint32_t> mesh_indices(indices, indices + index_count);
        return validate_detailed(mesh_vertices, mesh_indices, out_report);
    } catch (...) {
        return TRIOMESH_STATUS_INTERNAL_ERROR;
    }
}

triomesh_status triomesh_engine_validate_object(
    triomesh_engine_handle *engine,
    uint64_t object_id,
    triomesh_validation_report *out_report) {
    if (!engine || object_id == 0 || !out_report) {
        return TRIOMESH_STATUS_INVALID_ARGUMENT;
    }
    *out_report = triomesh_validation_report{};
    try {
        std::lock_guard<std::mutex> lock(engine->mutex);
        const triomesh_engine_handle::Object *object = find_object(engine, object_id);
        if (!object) {
            return TRIOMESH_STATUS_NOT_FOUND;
        }
        return validate_detailed(object->vertices, object->indices, out_report);
    } catch (...) {
        return TRIOMESH_STATUS_INTERNAL_ERROR;
    }
}

triomesh_status triomesh_engine_get_mesh_revision(
    triomesh_engine_handle *engine,
    uint64_t object_id,
    uint64_t *out_revision) {
    if (!engine || object_id == 0 || !out_revision) {
        return TRIOMESH_STATUS_INVALID_ARGUMENT;
    }
    try {
        std::lock_guard<std::mutex> lock(engine->mutex);
        const triomesh_engine_handle::Object *object = find_object(engine, object_id);
        if (!object) {
            return TRIOMESH_STATUS_NOT_FOUND;
        }
        *out_revision = object->revision;
        return TRIOMESH_STATUS_OK;
    } catch (...) {
        return TRIOMESH_STATUS_INTERNAL_ERROR;
    }
}

triomesh_status triomesh_engine_extrude_faces(
    triomesh_engine_handle *engine,
    uint64_t object_id,
    const uint32_t *face_indices,
    uint32_t face_count,
    float distance,
    uint32_t *out_face_count) {
    if (!engine || object_id == 0 || !std::isfinite(distance) || std::fabs(distance) <= 0.00001f ||
        std::fabs(distance) > 100.0f) {
        return TRIOMESH_STATUS_INVALID_ARGUMENT;
    }
    try {
        std::lock_guard<std::mutex> lock(engine->mutex);
        const triomesh_engine_handle::Object *probe = find_object(engine, object_id);
        if (!probe) {
            return TRIOMESH_STATUS_NOT_FOUND;
        }
        std::vector<uint32_t> selected;
        if (!select_valid_faces(probe->indices, face_indices, face_count, selected)) {
            return TRIOMESH_STATUS_INVALID_ARGUMENT;
        }
        return transact_object(engine, object_id,
                               [&](std::vector<triomesh_vertex> &vertices, std::vector<uint32_t> &indices) {
                                   const Vec3 normal = group_normal(vertices, indices, selected);
                                   return split_faces(vertices, indices, selected,
                                                      [normal, distance](Vec3 point) {
                                                          return add3(point, scale3(normal, distance));
                                                      });
                               },
                               out_face_count);
    } catch (...) {
        return TRIOMESH_STATUS_INTERNAL_ERROR;
    }
}

triomesh_status triomesh_engine_inset_faces(
    triomesh_engine_handle *engine,
    uint64_t object_id,
    const uint32_t *face_indices,
    uint32_t face_count,
    float amount,
    uint32_t *out_face_count) {
    if (!engine || object_id == 0 || !std::isfinite(amount) || !(amount > 0.0f) || amount >= 0.95f) {
        return TRIOMESH_STATUS_INVALID_ARGUMENT;
    }
    try {
        std::lock_guard<std::mutex> lock(engine->mutex);
        const triomesh_engine_handle::Object *probe = find_object(engine, object_id);
        if (!probe) {
            return TRIOMESH_STATUS_NOT_FOUND;
        }
        std::vector<uint32_t> selected;
        if (!select_valid_faces(probe->indices, face_indices, face_count, selected)) {
            return TRIOMESH_STATUS_INVALID_ARGUMENT;
        }
        return transact_object(engine, object_id,
                               [&](std::vector<triomesh_vertex> &vertices, std::vector<uint32_t> &indices) {
                                   std::unordered_set<uint32_t> unique;
                                   Vec3 sum{0.0f, 0.0f, 0.0f};
                                   for (const uint32_t triangle : selected) {
                                       for (int corner = 0; corner < 3; ++corner) {
                                           const uint32_t index = indices[triangle * 3 + static_cast<uint32_t>(corner)];
                                           if (unique.insert(index).second) {
                                               sum = add3(sum, from_vertex(vertices[index]));
                                           }
                                       }
                                   }
                                   if (unique.size() < 3) {
                                       return TRIOMESH_STATUS_INVALID_ARGUMENT;
                                   }
                                   const Vec3 centroid = scale3(sum, 1.0f / static_cast<float>(unique.size()));
                                   const float keep = 1.0f - amount;
                                   return split_faces(vertices, indices, selected,
                                                      [centroid, keep](Vec3 point) {
                                                          return add3(centroid, scale3(sub3(point, centroid), keep));
                                                      });
                               },
                               out_face_count);
    } catch (...) {
        return TRIOMESH_STATUS_INTERNAL_ERROR;
    }
}

triomesh_status triomesh_engine_bevel_faces(
    triomesh_engine_handle *engine,
    uint64_t object_id,
    const uint32_t *face_indices,
    uint32_t face_count,
    float amount,
    uint32_t *out_face_count) {
    if (!engine || object_id == 0 || !std::isfinite(amount) || !(amount > 0.0f) || amount >= 0.95f) {
        return TRIOMESH_STATUS_INVALID_ARGUMENT;
    }
    try {
        std::lock_guard<std::mutex> lock(engine->mutex);
        const triomesh_engine_handle::Object *probe = find_object(engine, object_id);
        if (!probe) {
            return TRIOMESH_STATUS_NOT_FOUND;
        }
        std::vector<uint32_t> selected;
        if (!select_valid_faces(probe->indices, face_indices, face_count, selected)) {
            return TRIOMESH_STATUS_INVALID_ARGUMENT;
        }
        /* Face bevel = inset then extrude along the group normal, as one
         * transaction: both stages run on the same working copy and commit
         * together or not at all. */
        return transact_object(engine, object_id,
                               [&](std::vector<triomesh_vertex> &vertices, std::vector<uint32_t> &indices) {
                                   std::unordered_set<uint32_t> unique;
                                   Vec3 sum{0.0f, 0.0f, 0.0f};
                                   for (const uint32_t triangle : selected) {
                                       for (int corner = 0; corner < 3; ++corner) {
                                           const uint32_t index = indices[triangle * 3 + static_cast<uint32_t>(corner)];
                                           if (unique.insert(index).second) {
                                               sum = add3(sum, from_vertex(vertices[index]));
                                           }
                                       }
                                   }
                                   if (unique.size() < 3) {
                                       return TRIOMESH_STATUS_INVALID_ARGUMENT;
                                   }
                                   const Vec3 centroid = scale3(sum, 1.0f / static_cast<float>(unique.size()));
                                   const float keep = 1.0f - amount;
                                   triomesh_status status = split_faces(
                                       vertices, indices, selected,
                                       [centroid, keep](Vec3 point) {
                                           return add3(centroid, scale3(sub3(point, centroid), keep));
                                       });
                                   if (status != TRIOMESH_STATUS_OK) {
                                       return status;
                                   }
                                   const Vec3 normal = group_normal(vertices, indices, selected);
                                   return split_faces(vertices, indices, selected,
                                                      [normal, amount](Vec3 point) {
                                                          return add3(point, scale3(normal, amount));
                                                      });
                               },
                               out_face_count);
    } catch (...) {
        return TRIOMESH_STATUS_INTERNAL_ERROR;
    }
}

triomesh_status triomesh_engine_subdivide_faces(
    triomesh_engine_handle *engine,
    uint64_t object_id,
    const uint32_t *face_indices,
    uint32_t face_count,
    uint32_t *out_face_count) {
    if (!engine || object_id == 0) {
        return TRIOMESH_STATUS_INVALID_ARGUMENT;
    }
    try {
        std::lock_guard<std::mutex> lock(engine->mutex);
        const triomesh_engine_handle::Object *probe = find_object(engine, object_id);
        if (!probe) {
            return TRIOMESH_STATUS_NOT_FOUND;
        }
        std::vector<uint32_t> selected;
        if (!select_valid_faces(probe->indices, face_indices, face_count, selected)) {
            return TRIOMESH_STATUS_INVALID_ARGUMENT;
        }
        const std::unordered_set<uint32_t> selected_set(selected.begin(), selected.end());
        return transact_object(engine, object_id,
                               [&](std::vector<triomesh_vertex> &vertices, std::vector<uint32_t> &indices) {
                                   std::unordered_map<uint64_t, uint32_t> midpoint;
                                   midpoint.reserve(indices.size());
                                   const auto middle = [&](uint32_t first, uint32_t second) {
                                       const uint64_t key = edge_key(first, second);
                                       const auto it = midpoint.find(key);
                                       if (it != midpoint.end()) {
                                           return it->second;
                                       }
                                       const Vec3 a = from_vertex(vertices[first]);
                                       const Vec3 b = from_vertex(vertices[second]);
                                       const Vec3 point = scale3(add3(a, b), 0.5f);
                                       const Vec3 na = {vertices[first].nx, vertices[first].ny, vertices[first].nz};
                                       const Vec3 nb = {vertices[second].nx, vertices[second].ny, vertices[second].nz};
                                       const Vec3 direction = unit3(add3(na, nb));
                                       vertices.push_back({point.x, point.y, point.z, direction.x, direction.y, direction.z});
                                       const uint32_t created = static_cast<uint32_t>(vertices.size() - 1);
                                       midpoint.emplace(key, created);
                                       return created;
                                   };
                                   std::vector<uint32_t> new_indices;
                                   new_indices.reserve(indices.size() + selected.size() * 9);
                                   const uint32_t total = static_cast<uint32_t>(indices.size() / 3);
                                   for (uint32_t triangle = 0; triangle < total; ++triangle) {
                                       const uint32_t a = indices[triangle * 3];
                                       const uint32_t b = indices[triangle * 3 + 1];
                                       const uint32_t c = indices[triangle * 3 + 2];
                                       if (selected_set.find(triangle) == selected_set.end()) {
                                           new_indices.insert(new_indices.end(), {a, b, c});
                                           continue;
                                       }
                                       const uint32_t ab = middle(a, b);
                                       const uint32_t bc = middle(b, c);
                                       const uint32_t ca = middle(c, a);
                                       new_indices.insert(new_indices.end(),
                                                          {a, ab, ca, ab, b, bc, ca, bc, c, ab, bc, ca});
                                   }
                                   indices = std::move(new_indices);
                                   return TRIOMESH_STATUS_OK;
                               },
                               out_face_count);
    } catch (...) {
        return TRIOMESH_STATUS_INTERNAL_ERROR;
    }
}

triomesh_status triomesh_engine_subdivide_mesh(
    triomesh_engine_handle *engine,
    uint64_t object_id,
    uint32_t *out_face_count) {
    if (!engine || object_id == 0) {
        return TRIOMESH_STATUS_INVALID_ARGUMENT;
    }
    try {
        std::lock_guard<std::mutex> lock(engine->mutex);
        const triomesh_engine_handle::Object *probe = find_object(engine, object_id);
        if (!probe) {
            return TRIOMESH_STATUS_NOT_FOUND;
        }
        const uint32_t total = static_cast<uint32_t>(probe->indices.size() / 3);
        std::vector<uint32_t> all(total);
        for (uint32_t i = 0; i < total; ++i) {
            all[i] = i;
        }
        /* Reuse the face subdivision path on a copy of the selection. The
         * mutex is already held, so call the transactional core directly. */
        const std::unordered_set<uint32_t> selected_set(all.begin(), all.end());
        return transact_object(engine, object_id,
                               [&](std::vector<triomesh_vertex> &vertices, std::vector<uint32_t> &indices) {
                                   std::unordered_map<uint64_t, uint32_t> midpoint;
                                   midpoint.reserve(indices.size());
                                   const auto middle = [&](uint32_t first, uint32_t second) {
                                       const uint64_t key = edge_key(first, second);
                                       const auto it = midpoint.find(key);
                                       if (it != midpoint.end()) {
                                           return it->second;
                                       }
                                       const Vec3 a = from_vertex(vertices[first]);
                                       const Vec3 b = from_vertex(vertices[second]);
                                       const Vec3 point = scale3(add3(a, b), 0.5f);
                                       const Vec3 na = {vertices[first].nx, vertices[first].ny, vertices[first].nz};
                                       const Vec3 nb = {vertices[second].nx, vertices[second].ny, vertices[second].nz};
                                       const Vec3 direction = unit3(add3(na, nb));
                                       vertices.push_back({point.x, point.y, point.z, direction.x, direction.y, direction.z});
                                       const uint32_t created = static_cast<uint32_t>(vertices.size() - 1);
                                       midpoint.emplace(key, created);
                                       return created;
                                   };
                                   std::vector<uint32_t> new_indices;
                                   new_indices.reserve(indices.size() * 4);
                                   for (uint32_t triangle = 0; triangle < total; ++triangle) {
                                       const uint32_t a = indices[triangle * 3];
                                       const uint32_t b = indices[triangle * 3 + 1];
                                       const uint32_t c = indices[triangle * 3 + 2];
                                       if (selected_set.find(triangle) == selected_set.end()) {
                                           new_indices.insert(new_indices.end(), {a, b, c});
                                           continue;
                                       }
                                       const uint32_t ab = middle(a, b);
                                       const uint32_t bc = middle(b, c);
                                       const uint32_t ca = middle(c, a);
                                       new_indices.insert(new_indices.end(),
                                                          {a, ab, ca, ab, b, bc, ca, bc, c, ab, bc, ca});
                                   }
                                   indices = std::move(new_indices);
                                   return TRIOMESH_STATUS_OK;
                               },
                               out_face_count);
    } catch (...) {
        return TRIOMESH_STATUS_INTERNAL_ERROR;
    }
}

triomesh_status triomesh_engine_bevel_object_edge(
    triomesh_engine_handle *engine,
    uint64_t object_id,
    uint32_t edge_start,
    uint32_t edge_end,
    float amount) {
    if (!engine || object_id == 0 || !std::isfinite(amount) || !(amount > 0.0001f) || amount > 10.0f ||
        edge_start == edge_end) {
        return TRIOMESH_STATUS_INVALID_ARGUMENT;
    }
    try {
        std::lock_guard<std::mutex> lock(engine->mutex);
        triomesh_engine_handle::Object *probe = find_object(engine, object_id);
        if (!probe) {
            return TRIOMESH_STATUS_NOT_FOUND;
        }
        if (edge_start >= probe->vertices.size() || edge_end >= probe->vertices.size()) {
            return TRIOMESH_STATUS_INVALID_ARGUMENT;
        }
        return transact_object(engine, object_id,
                               [&](std::vector<triomesh_vertex> &vertices, std::vector<uint32_t> &indices) {
                                   return bevel_edge_inplace(vertices, indices, edge_start, edge_end, amount);
                               },
                               nullptr);
    } catch (...) {
        return TRIOMESH_STATUS_INTERNAL_ERROR;
    }
}

triomesh_status triomesh_engine_move_object_vertex(
    triomesh_engine_handle *engine,
    uint64_t object_id,
    uint32_t vertex_index,
    float x,
    float y,
    float z) {
    if (!engine || object_id == 0 || !std::isfinite(x) || !std::isfinite(y) || !std::isfinite(z)) {
        return TRIOMESH_STATUS_INVALID_ARGUMENT;
    }
    try {
        std::lock_guard<std::mutex> lock(engine->mutex);
        triomesh_engine_handle::Object *probe = find_object(engine, object_id);
        if (!probe) {
            return TRIOMESH_STATUS_NOT_FOUND;
        }
        if (vertex_index >= probe->vertices.size()) {
            return TRIOMESH_STATUS_INVALID_ARGUMENT;
        }
        return transact_object(engine, object_id,
                               [&](std::vector<triomesh_vertex> &vertices, std::vector<uint32_t> &indices) {
                                   /* Connected-vertex handling: every index
                                    * sharing the target's quantized position
                                    * moves together, preserving split-vertex
                                    * seams (e.g. cube corners). */
                                   const std::vector<uint32_t> classes = position_classes(vertices);
                                   const uint32_t target = classes[vertex_index];
                                   for (size_t i = 0; i < vertices.size(); ++i) {
                                       if (classes[i] == target) {
                                           vertices[i].x = x;
                                           vertices[i].y = y;
                                           vertices[i].z = z;
                                       }
                                   }
                                   (void)indices;
                                   return TRIOMESH_STATUS_OK;
                               },
                               nullptr);
    } catch (...) {
        return TRIOMESH_STATUS_INTERNAL_ERROR;
    }
}

triomesh_status triomesh_engine_smooth_object(
    triomesh_engine_handle *engine,
    uint64_t object_id,
    float strength) {
    if (!engine || object_id == 0 || !std::isfinite(strength) || strength <= 0.0f || strength > 1.0f) {
        return TRIOMESH_STATUS_INVALID_ARGUMENT;
    }
    try {
        std::lock_guard<std::mutex> lock(engine->mutex);
        if (!find_object(engine, object_id)) {
            return TRIOMESH_STATUS_NOT_FOUND;
        }
        return transact_object(engine, object_id,
                               [&](std::vector<triomesh_vertex> &vertices, std::vector<uint32_t> &indices) {
                                   smooth_inplace(vertices, indices, strength);
                                   return TRIOMESH_STATUS_OK;
                               },
                               nullptr);
    } catch (...) {
        return TRIOMESH_STATUS_INTERNAL_ERROR;
    }
}

triomesh_status triomesh_engine_inflate_object(
    triomesh_engine_handle *engine,
    uint64_t object_id,
    float distance) {
    if (!engine || object_id == 0 || !std::isfinite(distance) || std::fabs(distance) > 10.0f) {
        return TRIOMESH_STATUS_INVALID_ARGUMENT;
    }
    try {
        std::lock_guard<std::mutex> lock(engine->mutex);
        if (!find_object(engine, object_id)) {
            return TRIOMESH_STATUS_NOT_FOUND;
        }
        return transact_object(engine, object_id,
                               [&](std::vector<triomesh_vertex> &vertices, std::vector<uint32_t> &indices) {
                                   recompute_normals(vertices, indices);
                                   for (triomesh_vertex &vertex : vertices) {
                                       vertex.x += vertex.nx * distance;
                                       vertex.y += vertex.ny * distance;
                                       vertex.z += vertex.nz * distance;
                                   }
                                   return TRIOMESH_STATUS_OK;
                               },
                               nullptr);
    } catch (...) {
        return TRIOMESH_STATUS_INTERNAL_ERROR;
    }
}

triomesh_status triomesh_engine_recalculate_normals(
    triomesh_engine_handle *engine,
    uint64_t object_id) {
    if (!engine || object_id == 0) {
        return TRIOMESH_STATUS_INVALID_ARGUMENT;
    }
    try {
        std::lock_guard<std::mutex> lock(engine->mutex);
        triomesh_engine_handle::Object *object = find_object(engine, object_id);
        if (!object) {
            return TRIOMESH_STATUS_NOT_FOUND;
        }
        recompute_normals(object->vertices, object->indices);
        const triomesh_status validation = validate_detailed(object->vertices, object->indices, nullptr);
        if (validation != TRIOMESH_STATUS_OK) {
            return validation;
        }
        object->revision += 1;
        object->bvh = Bvh{};
        object->bvh_revision = std::numeric_limits<uint64_t>::max();
        return TRIOMESH_STATUS_OK;
    } catch (...) {
        return TRIOMESH_STATUS_INTERNAL_ERROR;
    }
}

triomesh_status triomesh_engine_sculpt_object(
    triomesh_engine_handle *engine,
    uint64_t object_id,
    const triomesh_sculpt_params *params) {
    if (!engine || object_id == 0 || !params) {
        return TRIOMESH_STATUS_INVALID_ARGUMENT;
    }
    const Vec3 center{params->center_x, params->center_y, params->center_z};
    const Vec3 delta{params->delta_x, params->delta_y, params->delta_z};
    if (!finite3(center) || !finite3(delta) || !std::isfinite(params->radius) ||
        !(params->radius > 0.0f) || params->radius > 1000.0f || !std::isfinite(params->strength) ||
        params->strength < 0.0f || params->strength > 8.0f) {
        return TRIOMESH_STATUS_INVALID_ARGUMENT;
    }
    try {
        std::lock_guard<std::mutex> lock(engine->mutex);
        if (!find_object(engine, object_id)) {
            return TRIOMESH_STATUS_NOT_FOUND;
        }
        const float radius = params->radius;
        const float strength = params->strength;
        return transact_object(engine, object_id,
                               [&](std::vector<triomesh_vertex> &vertices, std::vector<uint32_t> &indices) {
                                   std::vector<char> referenced(vertices.size(), 0);
                                   for (const uint32_t index : indices) {
                                       referenced[index] = 1;
                                   }
                                   const Vec3 scaled_delta = scale3(delta, strength);
                                   for (size_t i = 0; i < vertices.size(); ++i) {
                                       if (!referenced[i]) {
                                           continue;
                                       }
                                       const Vec3 point = from_vertex(vertices[i]);
                                       const float distance = length3(sub3(point, center));
                                       if (distance >= radius) {
                                           continue;
                                       }
                                       const float t = distance / radius;
                                       const float falloff = 1.0f - t * t * (3.0f - 2.0f * t);
                                       const Vec3 moved = add3(point, scale3(scaled_delta, falloff));
                                       if (!finite3(moved)) {
                                           return TRIOMESH_STATUS_INVALID_ARGUMENT;
                                       }
                                       vertices[i].x = moved.x;
                                       vertices[i].y = moved.y;
                                       vertices[i].z = moved.z;
                                   }
                                   return TRIOMESH_STATUS_OK;
                               },
                               nullptr);
    } catch (...) {
        return TRIOMESH_STATUS_INTERNAL_ERROR;
    }
}

triomesh_status triomesh_engine_face_group(
    triomesh_engine_handle *engine,
    uint64_t object_id,
    uint32_t seed_triangle,
    uint32_t **out_groups,
    uint32_t *out_count) {
    if (!engine || object_id == 0 || !out_groups || !out_count) {
        return TRIOMESH_STATUS_INVALID_ARGUMENT;
    }
    *out_groups = nullptr;
    *out_count = 0;
    try {
        std::lock_guard<std::mutex> lock(engine->mutex);
        const triomesh_engine_handle::Object *object = find_object(engine, object_id);
        if (!object) {
            return TRIOMESH_STATUS_NOT_FOUND;
        }
        const uint32_t face_count = static_cast<uint32_t>(object->indices.size() / 3);
        if (seed_triangle >= face_count) {
            return TRIOMESH_STATUS_INVALID_ARGUMENT;
        }
        Vec3 seed_normal{0.0f, 0.0f, 0.0f};
        if (!triangle_normal_at(object->vertices, object->indices, seed_triangle, seed_normal)) {
            return TRIOMESH_STATUS_INVALID_MESH;
        }
        const EdgeFaceMap edge_faces = build_edge_face_map(object->indices);
        std::vector<char> visited(face_count, 0);
        std::vector<uint32_t> group;
        std::vector<uint32_t> stack;
        stack.push_back(seed_triangle);
        while (!stack.empty()) {
            const uint32_t current = stack.back();
            stack.pop_back();
            if (visited[current]) {
                continue;
            }
            visited[current] = 1;
            group.push_back(current);
            const uint32_t ids[3] = {object->indices[current * 3], object->indices[current * 3 + 1], object->indices[current * 3 + 2]};
            for (int corner = 0; corner < 3; ++corner) {
                const auto it = edge_faces.find(edge_key(ids[corner], ids[(corner + 1) % 3]));
                if (it == edge_faces.end()) {
                    continue;
                }
                for (const uint32_t neighbour : it->second) {
                    if (neighbour == current || visited[neighbour]) {
                        continue;
                    }
                    Vec3 neighbour_normal{0.0f, 0.0f, 0.0f};
                    if (!triangle_normal_at(object->vertices, object->indices, neighbour, neighbour_normal)) {
                        continue;
                    }
                    if (dot3(neighbour_normal, seed_normal) > 0.98f) {
                        stack.push_back(neighbour);
                    }
                }
            }
        }
        std::sort(group.begin(), group.end());
        uint32_t *allocated = static_cast<uint32_t *>(
            std::malloc(group.size() * sizeof(uint32_t)));
        if (!allocated && !group.empty()) {
            return TRIOMESH_STATUS_INTERNAL_ERROR;
        }
        std::copy(group.begin(), group.end(), allocated);
        *out_groups = allocated;
        *out_count = static_cast<uint32_t>(group.size());
        return TRIOMESH_STATUS_OK;
    } catch (...) {
        return TRIOMESH_STATUS_INTERNAL_ERROR;
    }
}

void triomesh_engine_release_uint32s(uint32_t *values) {
    std::free(values);
}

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
    float *out_distance) {
    if (!engine || object_id == 0 || !out_triangle || !out_distance) {
        return TRIOMESH_STATUS_INVALID_ARGUMENT;
    }
    const Vec3 origin{origin_x, origin_y, origin_z};
    const Vec3 direction{direction_x, direction_y, direction_z};
    if (!valid_ray(origin, direction)) {
        return TRIOMESH_STATUS_INVALID_ARGUMENT;
    }
    try {
        std::lock_guard<std::mutex> lock(engine->mutex);
        const triomesh_engine_handle::Object *object = find_object(engine, object_id);
        if (!object) {
            return TRIOMESH_STATUS_NOT_FOUND;
        }
        const Bvh &bvh = object_bvh(*object);
        float best_t = std::numeric_limits<float>::max();
        uint32_t best_triangle = 0;
        bool found = false;
        std::vector<uint32_t> stack;
        if (!bvh.nodes.empty()) {
            stack.push_back(0);
        }
        while (!stack.empty()) {
            const uint32_t node_index = stack.back();
            stack.pop_back();
            const BvhNode &node = bvh.nodes[node_index];
            if (!ray_box(node, origin, direction)) {
                continue;
            }
            if (node.count > 0) {
                for (uint32_t i = node.start; i < node.start + node.count; ++i) {
                    const uint32_t triangle = bvh.triangles[i];
                    const Vec3 a = from_vertex(object->vertices[object->indices[triangle * 3]]);
                    const Vec3 b = from_vertex(object->vertices[object->indices[triangle * 3 + 1]]);
                    const Vec3 c = from_vertex(object->vertices[object->indices[triangle * 3 + 2]]);
                    const float t = ray_triangle(origin, direction, a, b, c);
                    if (t > 0.0f && t < best_t) {
                        best_t = t;
                        best_triangle = triangle;
                        found = true;
                    }
                }
            } else {
                stack.push_back(node.left);
                stack.push_back(node.right);
            }
        }
        if (!found) {
            return TRIOMESH_STATUS_NOT_FOUND;
        }
        *out_triangle = best_triangle;
        *out_distance = best_t;
        return TRIOMESH_STATUS_OK;
    } catch (...) {
        return TRIOMESH_STATUS_INTERNAL_ERROR;
    }
}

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
    float *out_distance) {
    if (!engine || object_id == 0 || !out_vertex || !out_distance ||
        !std::isfinite(max_radial_distance) || max_radial_distance < 0.0f) {
        return TRIOMESH_STATUS_INVALID_ARGUMENT;
    }
    const Vec3 origin{origin_x, origin_y, origin_z};
    const Vec3 direction{direction_x, direction_y, direction_z};
    if (!valid_ray(origin, direction)) {
        return TRIOMESH_STATUS_INVALID_ARGUMENT;
    }
    try {
        std::lock_guard<std::mutex> lock(engine->mutex);
        const triomesh_engine_handle::Object *object = find_object(engine, object_id);
        if (!object) {
            return TRIOMESH_STATUS_NOT_FOUND;
        }
        const Vec3 unit_direction = unit3(direction);
        float best_radial = max_radial_distance;
        float best_along = 0.0f;
        uint32_t best_vertex = 0;
        bool found = false;
        for (size_t i = 0; i < object->vertices.size(); ++i) {
            const Vec3 point = from_vertex(object->vertices[i]);
            const float along = dot3(sub3(point, origin), unit_direction);
            if (!(along > 0.0f)) {
                continue;
            }
            const Vec3 closest = add3(origin, scale3(unit_direction, along));
            const float radial = length3(sub3(point, closest));
            if (radial < best_radial) {
                best_radial = radial;
                best_along = along;
                best_vertex = static_cast<uint32_t>(i);
                found = true;
            }
        }
        if (!found) {
            return TRIOMESH_STATUS_NOT_FOUND;
        }
        *out_vertex = best_vertex;
        *out_distance = best_along;
        return TRIOMESH_STATUS_OK;
    } catch (...) {
        return TRIOMESH_STATUS_INTERNAL_ERROR;
    }
}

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
    float *out_distance) {
    if (!engine || object_id == 0 || !out_start || !out_end || !out_distance ||
        !std::isfinite(max_radial_distance) || max_radial_distance < 0.0f) {
        return TRIOMESH_STATUS_INVALID_ARGUMENT;
    }
    const Vec3 origin{origin_x, origin_y, origin_z};
    const Vec3 direction{direction_x, direction_y, direction_z};
    if (!valid_ray(origin, direction)) {
        return TRIOMESH_STATUS_INVALID_ARGUMENT;
    }
    try {
        std::lock_guard<std::mutex> lock(engine->mutex);
        const triomesh_engine_handle::Object *object = find_object(engine, object_id);
        if (!object) {
            return TRIOMESH_STATUS_NOT_FOUND;
        }
        const Vec3 unit_direction = unit3(direction);
        const EdgeFaceMap edge_faces = build_edge_face_map(object->indices);
        float best_radial = max_radial_distance;
        float best_along = 0.0f;
        uint32_t best_start = 0;
        uint32_t best_end = 0;
        bool found = false;
        for (const auto &entry : edge_faces) {
            const uint32_t start = static_cast<uint32_t>(entry.first >> 32);
            const uint32_t end = static_cast<uint32_t>(entry.first & 0xffffffffu);
            const Vec3 a = from_vertex(object->vertices[start]);
            const Vec3 b = from_vertex(object->vertices[end]);
            const Vec3 segment = sub3(b, a);
            const float segment_len2 = dot3(segment, segment);
            if (!(segment_len2 > 0.0f)) {
                continue;
            }
            const Vec3 offset = sub3(origin, a);
            const float b_dot = dot3(unit_direction, segment);
            const float c_dot = segment_len2;
            const float d_dot = dot3(unit_direction, offset);
            const float e_dot = dot3(segment, offset);
            const float denominator = c_dot - b_dot * b_dot;
            float segment_t;
            if (std::fabs(denominator) < 1e-12f) {
                segment_t = e_dot / c_dot;
            } else {
                segment_t = (e_dot - b_dot * d_dot) / denominator;
            }
            segment_t = std::min(std::max(segment_t, 0.0f), 1.0f);
            const Vec3 point = add3(a, scale3(segment, segment_t));
            const float along = dot3(sub3(point, origin), unit_direction);
            if (!(along > 0.0f)) {
                continue;
            }
            const Vec3 closest = add3(origin, scale3(unit_direction, along));
            const float radial = length3(sub3(point, closest));
            if (radial < best_radial) {
                best_radial = radial;
                best_along = along;
                best_start = start;
                best_end = end;
                found = true;
            }
        }
        if (!found) {
            return TRIOMESH_STATUS_NOT_FOUND;
        }
        *out_start = best_start;
        *out_end = best_end;
        *out_distance = best_along;
        return TRIOMESH_STATUS_OK;
    } catch (...) {
        return TRIOMESH_STATUS_INTERNAL_ERROR;
    }
}

}  // extern "C"
