import Foundation

/// Mirrors `triomesh_primitive_type` from the C ABI.
enum EnginePrimitive: UInt32 {
    case cube = 1
    case sphere = 2
    case cone = 3

    init(_ kind: PrimitiveKind) {
        switch kind {
        case .box: self = .cube
        case .sphere: self = .sphere
        case .cone: self = .cone
        }
    }
}

/// Swift-owned copy of a validated engine mesh snapshot.
/// The C buffers are copied out and released immediately; this value owns its own memory.
/// Snapshots are render/persistence views only — the C++ engine owns the
/// authoritative editable mesh (Phase 3).
struct EngineMeshData {
    var vertices: [triomesh_vertex]
    var indices: [UInt32]

    var indexCount: Int { indices.count }
}

/// Meaningful engine failure surfaced to the workspace. Operations never
/// report success for a mesh the engine rejected.
enum EngineError: Error, Equatable {
    case unavailable
    case invalidArgument
    case unsupportedVersion
    case internalError
    case notFound
    case invalidMesh
    case transactionConflict
    case limitExceeded

    init(_ status: triomesh_status) {
        switch status {
        case TRIOMESH_STATUS_INVALID_ARGUMENT: self = .invalidArgument
        case TRIOMESH_STATUS_UNSUPPORTED_VERSION: self = .unsupportedVersion
        case TRIOMESH_STATUS_INTERNAL_ERROR: self = .internalError
        case TRIOMESH_STATUS_NOT_FOUND: self = .notFound
        case TRIOMESH_STATUS_INVALID_MESH: self = .invalidMesh
        case TRIOMESH_STATUS_TRANSACTION_CONFLICT: self = .transactionConflict
        case TRIOMESH_STATUS_LIMIT_EXCEEDED: self = .limitExceeded
        default: self = .internalError
        }
    }

    var message: String {
        switch self {
        case .unavailable: "Native engine unavailable."
        case .invalidArgument: "Invalid modeling request."
        case .unsupportedVersion: "Unsupported engine version."
        case .internalError: "Native engine error."
        case .notFound: "Mesh not found in engine."
        case .invalidMesh: "The resulting mesh is invalid; no changes were applied."
        case .transactionConflict: "The mesh changed during the operation; no changes were applied."
        case .limitExceeded: "The mesh exceeds engine size limits."
        }
    }
}

/// Engine validation report mirrored for Swift callers.
struct EngineValidationReport {
    var vertexCount: Int
    var edgeCount: Int
    var faceCount: Int
    var boundaryEdgeCount: Int
    var nonManifoldEdgeCount: Int
    var degenerateFaceCount: Int
    var componentCount: Int
    var flags: UInt32

    var isManifoldClosed: Bool { boundaryEdgeCount == 0 && nonManifoldEdgeCount == 0 }
}

/// Swift wrapper around the native C engine handle.
/// Owns the handle for its lifetime; all engine memory leaving this class is copied.
///
/// Phase 3: persistent mesh objects in the engine are the authoritative
/// editable geometry. The `objectID`-based operations below mutate engine
/// meshes transactionally (validate → copy → edit → validate → commit);
/// on failure the engine mesh is unchanged and `EngineError` is thrown.
/// The legacy buffer-in/buffer-out operations are retained for ABI v2
/// compatibility and delegate to the same engine cores.
final class TriomeshEngine {
    private var handle: OpaquePointer?

    init?() {
        var created: OpaquePointer?
        guard triomesh_engine_create(&created) == TRIOMESH_STATUS_OK, let created else {
            return nil
        }
        handle = created
    }

    deinit {
        if let handle {
            triomesh_engine_destroy(handle)
        }
        handle = nil
    }

    var isAvailable: Bool { handle != nil }

    var abiVersion: UInt32 {
        var info = triomesh_engine_info()
        guard triomesh_engine_get_info(&info) == TRIOMESH_STATUS_OK else { return 0 }
        return info.abi_version
    }

    /// Phase 3 feature flags (0 when the engine predates Phase 3).
    var featureFlags: UInt32 {
        var info = triomesh_engine_info()
        guard triomesh_engine_get_info(&info) == TRIOMESH_STATUS_OK else { return 0 }
        return info.feature_flags
    }

    var supportsPersistentMeshes: Bool {
        featureFlags & TRIOMESH_FEATURE_PERSISTENT_MESHES != 0
    }

    /// Destroys and recreates the underlying engine, dropping every mirrored object.
    func reset() {
        if let handle {
            triomesh_engine_destroy(handle)
        }
        handle = nil
        var created: OpaquePointer?
        if triomesh_engine_create(&created) == TRIOMESH_STATUS_OK {
            handle = created
        }
    }

    /// Adds a primitive object to the engine scene and returns its stable engine ID.
    func addPrimitive(_ primitive: EnginePrimitive, name: String) -> UInt64? {
        guard let handle else { return nil }
        var objectID: UInt64 = 0
        let status = triomesh_engine_add_primitive(
            handle,
            triomesh_primitive_type(rawValue: primitive.rawValue) ?? TRIOMESH_PRIMITIVE_CUBE,
            name,
            &objectID
        )
        guard status == TRIOMESH_STATUS_OK, objectID != 0 else { return nil }
        return objectID
    }

    func removeObject(_ objectID: UInt64) {
        guard let handle, objectID != 0 else { return }
        _ = triomesh_engine_remove_object(handle, objectID)
    }

    func objectCount() -> UInt64? {
        guard let handle else { return nil }
        var count: UInt64 = 0
        guard triomesh_engine_get_object_count(handle, &count) == TRIOMESH_STATUS_OK else { return nil }
        return count
    }

    /// Copies a validated mesh snapshot for a scene object out of the engine.
    func meshBuffers(objectID: UInt64) -> EngineMeshData? {
        guard let handle, objectID != 0 else { return nil }
        var buffers = triomesh_mesh_buffers()
        guard triomesh_engine_get_mesh_buffers(handle, objectID, &buffers) == TRIOMESH_STATUS_OK else {
            return nil
        }
        return copyBuffers(buffers)
    }

    /// Copies a validated static primitive mesh snapshot out of the engine.
    func primitiveBuffers(_ primitive: EnginePrimitive) -> EngineMeshData? {
        guard let handle else { return nil }
        var buffers = triomesh_mesh_buffers()
        guard triomesh_engine_get_primitive_buffers(
            handle,
            triomesh_primitive_type(rawValue: primitive.rawValue) ?? TRIOMESH_PRIMITIVE_CUBE,
            &buffers
        ) == TRIOMESH_STATUS_OK else {
            return nil
        }
        return copyBuffers(buffers)
    }

    private func copyBuffers(_ buffers: triomesh_mesh_buffers) -> EngineMeshData? {
        var copied = buffers
        defer { triomesh_engine_release_mesh_buffers(&copied) }
        guard let vertexPointer = copied.vertices,
              let indexPointer = copied.indices,
              copied.vertex_count > 0,
              copied.index_count > 0,
              copied.index_count % 3 == 0 else {
            return nil
        }
        let vertices = Array(UnsafeBufferPointer(start: vertexPointer, count: Int(copied.vertex_count)))
        let indices = Array(UnsafeBufferPointer(start: indexPointer, count: Int(copied.index_count)))
        return EngineMeshData(vertices: vertices, indices: indices)
    }

    // MARK: - Legacy stateless edits (ABI v2, retained)

    func bevelEdge(_ mesh: EngineMeshData, start: Int, end: Int, amount: Float) -> EngineMeshData? {
        guard let handle else { return nil }
        return edit(mesh) { vertices, indices, buffers in
            triomesh_engine_bevel_edge(
                handle, vertices, UInt32(mesh.vertices.count), indices, UInt32(mesh.indices.count),
                UInt32(start), UInt32(end), amount, buffers
            )
        }
    }

    func moveVertex(_ mesh: EngineMeshData, index: Int, to position: SIMD3<Float>) -> EngineMeshData? {
        guard let handle else { return nil }
        return edit(mesh) { vertices, indices, buffers in
            triomesh_engine_move_vertex(
                handle, vertices, UInt32(mesh.vertices.count), indices, UInt32(mesh.indices.count),
                UInt32(index), position.x, position.y, position.z, buffers
            )
        }
    }

    func smooth(_ mesh: EngineMeshData) -> EngineMeshData? {
        guard let handle else { return nil }
        return edit(mesh) { vertices, indices, buffers in
            triomesh_engine_smooth_mesh(
                handle, vertices, UInt32(mesh.vertices.count), indices, UInt32(mesh.indices.count), buffers
            )
        }
    }

    func inflate(_ mesh: EngineMeshData, distance: Float) -> EngineMeshData? {
        guard let handle else { return nil }
        return edit(mesh) { vertices, indices, buffers in
            triomesh_engine_inflate_mesh(
                handle, vertices, UInt32(mesh.vertices.count), indices, UInt32(mesh.indices.count), distance, buffers
            )
        }
    }

    private func edit(
        _ mesh: EngineMeshData,
        _ operation: (UnsafePointer<triomesh_vertex>?, UnsafePointer<UInt32>?, UnsafeMutablePointer<triomesh_mesh_buffers>) -> triomesh_status
    ) -> EngineMeshData? {
        guard let handle else { return nil }
        var buffers = triomesh_mesh_buffers()
        let status = mesh.vertices.withUnsafeBufferPointer { vertices in
            mesh.indices.withUnsafeBufferPointer { indices in
                operation(vertices.baseAddress, indices.baseAddress, &buffers)
            }
        }
        guard status == TRIOMESH_STATUS_OK else { return nil }
        return copyBuffers(buffers)
    }

    // MARK: - Phase 3 persistent meshes

    private func requireHandle() throws -> OpaquePointer {
        guard let handle else { throw EngineError.unavailable }
        return handle
    }

    private func check(_ status: triomesh_status) throws {
        guard status == TRIOMESH_STATUS_OK else { throw EngineError(status) }
    }

    /// Creates a persistent engine mesh from imported/stored geometry.
    /// Throws without storing anything when the mesh is invalid.
    func createMeshObject(name: String, mesh: EngineMeshData) throws -> UInt64 {
        let handle = try requireHandle()
        var objectID: UInt64 = 0
        let status = mesh.vertices.withUnsafeBufferPointer { vertices in
            mesh.indices.withUnsafeBufferPointer { indices in
                triomesh_engine_create_mesh_object(
                    handle, name, vertices.baseAddress, UInt32(mesh.vertices.count),
                    indices.baseAddress, UInt32(mesh.indices.count), &objectID
                )
            }
        }
        try check(status)
        guard objectID != 0 else { throw EngineError.internalError }
        return objectID
    }

    /// Replaces a persistent mesh atomically (validated before commit).
    func setMesh(objectID: UInt64, mesh: EngineMeshData) throws {
        let handle = try requireHandle()
        let status = mesh.vertices.withUnsafeBufferPointer { vertices in
            mesh.indices.withUnsafeBufferPointer { indices in
                triomesh_engine_set_mesh_buffers(
                    handle, objectID, vertices.baseAddress, UInt32(mesh.vertices.count),
                    indices.baseAddress, UInt32(mesh.indices.count)
                )
            }
        }
        try check(status)
    }

    /// Validates a persistent engine mesh. Boundary/disconnected states are
    /// reported in the report, not thrown; structural defects throw.
    func validate(objectID: UInt64) throws -> EngineValidationReport {
        let handle = try requireHandle()
        var report = triomesh_validation_report()
        let status = triomesh_engine_validate_object(handle, objectID, &report)
        try check(status)
        return EngineValidationReport(
            vertexCount: Int(report.vertex_count),
            edgeCount: Int(report.edge_count),
            faceCount: Int(report.face_count),
            boundaryEdgeCount: Int(report.boundary_edge_count),
            nonManifoldEdgeCount: Int(report.non_manifold_edge_count),
            degenerateFaceCount: Int(report.degenerate_face_count),
            componentCount: Int(report.component_count),
            flags: report.flags
        )
    }

    /// Validates caller-supplied geometry without storing it.
    func validate(mesh: EngineMeshData) throws -> EngineValidationReport {
        var report = triomesh_validation_report()
        let status = mesh.vertices.withUnsafeBufferPointer { vertices in
            mesh.indices.withUnsafeBufferPointer { indices in
                triomesh_engine_validate_buffers(
                    vertices.baseAddress, UInt32(mesh.vertices.count),
                    indices.baseAddress, UInt32(mesh.indices.count), &report
                )
            }
        }
        try check(status)
        return EngineValidationReport(
            vertexCount: Int(report.vertex_count),
            edgeCount: Int(report.edge_count),
            faceCount: Int(report.face_count),
            boundaryEdgeCount: Int(report.boundary_edge_count),
            nonManifoldEdgeCount: Int(report.non_manifold_edge_count),
            degenerateFaceCount: Int(report.degenerate_face_count),
            componentCount: Int(report.component_count),
            flags: report.flags
        )
    }

    func meshRevision(objectID: UInt64) -> UInt64? {
        guard let handle, objectID != 0 else { return nil }
        var revision: UInt64 = 0
        guard triomesh_engine_get_mesh_revision(handle, objectID, &revision) == TRIOMESH_STATUS_OK else {
            return nil
        }
        return revision
    }

    private func faceOperation(
        objectID: UInt64,
        triangles: [Int],
        _ operation: (OpaquePointer, UInt64, UnsafePointer<UInt32>?, UInt32, UnsafeMutablePointer<UInt32>?) -> triomesh_status
    ) throws {
        let handle = try requireHandle()
        let faces = triangles.map { UInt32(bitPattern: Int32($0)) }
        var outFaceCount: UInt32 = 0
        let status = faces.withUnsafeBufferPointer { pointer in
            operation(handle, objectID, pointer.baseAddress, UInt32(faces.count), &outFaceCount)
        }
        try check(status)
    }

    func extrude(objectID: UInt64, triangles: [Int], distance: Float) throws {
        try faceOperation(objectID: objectID, triangles: triangles) { handle, id, faces, count, out in
            triomesh_engine_extrude_faces(handle, id, faces, count, distance, out)
        }
    }

    func inset(objectID: UInt64, triangles: [Int], amount: Float) throws {
        try faceOperation(objectID: objectID, triangles: triangles) { handle, id, faces, count, out in
            triomesh_engine_inset_faces(handle, id, faces, count, amount, out)
        }
    }

    func bevelFaces(objectID: UInt64, triangles: [Int], amount: Float) throws {
        try faceOperation(objectID: objectID, triangles: triangles) { handle, id, faces, count, out in
            triomesh_engine_bevel_faces(handle, id, faces, count, amount, out)
        }
    }

    func subdivide(objectID: UInt64, triangles: [Int]) throws {
        try faceOperation(objectID: objectID, triangles: triangles) { handle, id, faces, count, out in
            triomesh_engine_subdivide_faces(handle, id, faces, count, out)
        }
    }

    func subdivide(objectID: UInt64) throws {
        let handle = try requireHandle()
        var outFaceCount: UInt32 = 0
        try check(triomesh_engine_subdivide_mesh(handle, objectID, &outFaceCount))
    }

    func bevelEdge(objectID: UInt64, start: Int, end: Int, amount: Float) throws {
        let handle = try requireHandle()
        try check(triomesh_engine_bevel_object_edge(handle, objectID, UInt32(start), UInt32(end), amount))
    }

    func moveVertex(objectID: UInt64, index: Int, to position: SIMD3<Float>) throws {
        let handle = try requireHandle()
        try check(triomesh_engine_move_object_vertex(handle, objectID, UInt32(index), position.x, position.y, position.z))
    }

    func smooth(objectID: UInt64, strength: Float = 1.0) throws {
        let handle = try requireHandle()
        try check(triomesh_engine_smooth_object(handle, objectID, strength))
    }

    func inflate(objectID: UInt64, distance: Float) throws {
        let handle = try requireHandle()
        try check(triomesh_engine_inflate_object(handle, objectID, distance))
    }

    func recalculateNormals(objectID: UInt64) throws {
        let handle = try requireHandle()
        try check(triomesh_engine_recalculate_normals(handle, objectID))
    }

    /// One brush stamp in local space. `center`/`delta` are object-local;
    /// pressure/altitude shaping happens in the workspace before the call.
    func sculpt(
        objectID: UInt64,
        center: SIMD3<Float>,
        delta: SIMD3<Float>,
        radius: Float,
        strength: Float
    ) throws {
        let handle = try requireHandle()
        var params = triomesh_sculpt_params(
            center_x: center.x, center_y: center.y, center_z: center.z,
            delta_x: delta.x, delta_y: delta.y, delta_z: delta.z,
            radius: radius, strength: strength
        )
        try check(triomesh_engine_sculpt_object(handle, objectID, &params))
    }

    /// Adjacency-based coplanar face group (linear in face count).
    func faceGroup(objectID: UInt64, seedTriangle: Int) throws -> [Int] {
        let handle = try requireHandle()
        var groups: UnsafeMutablePointer<UInt32>?
        var count: UInt32 = 0
        let status = triomesh_engine_face_group(handle, objectID, UInt32(seedTriangle), &groups, &count)
        guard status == TRIOMESH_STATUS_OK, let groups else {
            throw EngineError(status == TRIOMESH_STATUS_OK ? .internalError : status)
        }
        defer { triomesh_engine_release_uint32s(groups) }
        return (0..<Int(count)).map { Int(groups[$0]) }
    }

    // MARK: Picking (local-space rays)

    func pickTriangle(objectID: UInt64, origin: SIMD3<Float>, direction: SIMD3<Float>) -> (triangle: Int, distance: Float)? {
        guard let handle, objectID != 0 else { return nil }
        var triangle: UInt32 = 0
        var distance: Float = 0
        let status = triomesh_engine_pick_triangle(
            handle, objectID, origin.x, origin.y, origin.z,
            direction.x, direction.y, direction.z, &triangle, &distance
        )
        guard status == TRIOMESH_STATUS_OK else { return nil }
        return (Int(triangle), distance)
    }

    func pickVertex(
        objectID: UInt64,
        origin: SIMD3<Float>,
        direction: SIMD3<Float>,
        maxRadialDistance: Float
    ) -> (index: Int, distance: Float)? {
        guard let handle, objectID != 0 else { return nil }
        var vertex: UInt32 = 0
        var distance: Float = 0
        let status = triomesh_engine_pick_vertex(
            handle, objectID, origin.x, origin.y, origin.z,
            direction.x, direction.y, direction.z, maxRadialDistance, &vertex, &distance
        )
        guard status == TRIOMESH_STATUS_OK else { return nil }
        return (Int(vertex), distance)
    }

    func pickEdge(
        objectID: UInt64,
        origin: SIMD3<Float>,
        direction: SIMD3<Float>,
        maxRadialDistance: Float
    ) -> (start: Int, end: Int, distance: Float)? {
        guard let handle, objectID != 0 else { return nil }
        var start: UInt32 = 0
        var end: UInt32 = 0
        var distance: Float = 0
        let status = triomesh_engine_pick_edge(
            handle, objectID, origin.x, origin.y, origin.z,
            direction.x, direction.y, direction.z, maxRadialDistance, &start, &end, &distance
        )
        guard status == TRIOMESH_STATUS_OK else { return nil }
        return (Int(start), Int(end), distance)
    }
}
