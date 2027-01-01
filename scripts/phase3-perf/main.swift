import Foundation

// Phase 3 performance harness (Linux swiftc, links the real C++ engine).
// Measures the operations that were previously quadratic in Swift against
// their engine implementations, on identical fixtures. Run via
// scripts/phase3-perf/run.sh; output feeds docs/PHASE3_PERFORMANCE.md.

@inline(__always) func nowSeconds() -> Double {
    let t = DispatchTime.now().uptimeNanoseconds
    return Double(t) / 1_000_000_000.0
}

func measure(_ label: String, runs: Int, _ body: () -> Void) -> Double {
    var best = Double.greatestFiniteMagnitude
    for _ in 0..<runs {
        let start = nowSeconds()
        body()
        best = min(best, nowSeconds() - start)
    }
    print(String(format: "%-58s %10.3f ms (best of %d)", label, best * 1000.0, runs))
    return best
}

final class Perf {
    var engine: OpaquePointer?

    init() {
        var created: OpaquePointer?
        precondition(triomesh_engine_create(&created) == TRIOMESH_STATUS_OK)
        engine = created
    }

    deinit {
        if let engine { triomesh_engine_destroy(engine) }
    }

    func addPrimitive(_ primitive: triomesh_primitive_type, name: String) -> UInt64 {
        var id: UInt64 = 0
        precondition(triomesh_engine_add_primitive(engine, primitive, name, &id) == TRIOMESH_STATUS_OK)
        return id
    }

    func snapshot(_ id: UInt64) -> (vertices: Int, indices: Int) {
        var buffers = triomesh_mesh_buffers()
        precondition(triomesh_engine_get_mesh_buffers(engine, id, &buffers) == TRIOMESH_STATUS_OK)
        let result = (Int(buffers.vertex_count), Int(buffers.index_count))
        triomesh_engine_release_mesh_buffers(&buffers)
        return result
    }

    func faceGroup(_ id: UInt64, seed: UInt32) -> Int {
        var groups: UnsafeMutablePointer<UInt32>?
        var count: UInt32 = 0
        precondition(triomesh_engine_face_group(engine, id, seed, &groups, &count) == TRIOMESH_STATUS_OK)
        triomesh_engine_release_uint32s(groups)
        return Int(count)
    }

    func pick(_ id: UInt64) {
        var triangle: UInt32 = 0
        var distance: Float = 0
        _ = triomesh_engine_pick_triangle(engine, id, 0, 0, 5, 0, 0, -1, &triangle, &distance)
    }
}

// Grid mesh fixture: n x n quads in the XY plane (2n^2 triangles).
func gridMesh(size n: Int) -> (vertices: [triomesh_vertex], indices: [UInt32]) {
    var vertices: [triomesh_vertex] = []
    var indices: [UInt32] = []
    vertices.reserveCapacity((n + 1) * (n + 1))
    for y in 0...n {
        for x in 0...n {
            vertices.append(triomesh_vertex(x: Float(x), y: Float(y), z: 0, nx: 0, ny: 0, nz: 1))
        }
    }
    func idx(_ x: Int, _ y: Int) -> UInt32 { UInt32(y * (n + 1) + x) }
    indices.reserveCapacity(n * n * 6)
    for y in 0..<n {
        for x in 0..<n {
            let a = idx(x, y), b = idx(x + 1, y), c = idx(x + 1, y + 1), d = idx(x, y + 1)
            indices.append(contentsOf: [a, b, c, a, c, d])
        }
    }
    return (vertices, indices)
}

let perf = Perf()
let sphere = perf.addPrimitive(TRIOMESH_PRIMITIVE_SPHERE, name: "PerfSphere")
print("sphere:", perf.snapshot(sphere))
_ = measure("engine faceGroup (720 tris, seed 0)", runs: 21) { _ = perf.faceGroup(sphere, seed: 0) }
_ = measure("engine pickTriangle BVH (720 tris)", runs: 21) { perf.pick(sphere) }

for n in [32, 64, 128] {
    let grid = gridMesh(size: n)
    var id: UInt64 = 0
    let status = grid.vertices.withUnsafeBufferPointer { vPtr in
        grid.indices.withUnsafeBufferPointer { iPtr in
            triomesh_engine_create_mesh_object(perf.engine, "Grid", vPtr.baseAddress,
                                               UInt32(grid.vertices.count), iPtr.baseAddress,
                                               UInt32(grid.indices.count), &id)
        }
    }
    precondition(status == TRIOMESH_STATUS_OK, "grid create failed: \(status)")
    let triangles = grid.indices.count / 3
    print("grid \(n)x\(n): \(grid.vertices.count) verts, \(triangles) tris")
    _ = measure("engine faceGroup whole grid (\(triangles) tris)", runs: 5) { _ = perf.faceGroup(id, seed: 0) }
    _ = measure("engine pickTriangle BVH (\(triangles) tris)", runs: 21) { perf.pick(id) }
    let faces: [UInt32] = [0, 1]
    _ = measure("engine extrude 2 faces (\(triangles) tris)", runs: 5) {
        _ = faces.withUnsafeBufferPointer { ptr in
            triomesh_engine_extrude_faces(perf.engine, id, ptr.baseAddress, 2, 0.1, nil)
        }
    }
    _ = perf.snapshot(id)
}
print("done")
