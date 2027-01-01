import XCTest
import simd
@testable import TRIOMESH

/// Phase 3: the C++ engine owns authoritative editable geometry.
/// These tests exercise persistent engine meshes through both the Swift
/// wrapper and the workspace, including transactional failure behaviour,
/// exact undo restoration, sculpt gestures and .triomesh v1 round-trips
/// after engine edits.
@MainActor
final class Phase3EngineTests: XCTestCase {
    private func makeWorkspace() throws -> WorkspaceScene {
        let workspace = WorkspaceScene()
        try workspace.importProject(from: JSONEncoder().encode(TriomeshProject.empty))
        return workspace
    }

    private func quadOBJ() -> String {
        """
        v 0 0 0
        v 1 0 0
        v 1 1 0
        v 0 1 0
        f 1 2 3
        f 1 3 4
        """
    }

    private func packed(_ mesh: EngineMeshData) -> [Float] {
        mesh.vertices.flatMap { [$0.x, $0.y, $0.z, $0.nx, $0.ny, $0.nz] }
    }

    private func tetraMesh() -> EngineMeshData {
        EngineMeshData(
            vertices: [
                triomesh_vertex(x: 0, y: 0, z: 0, nx: 0, ny: 0, nz: 1),
                triomesh_vertex(x: 1, y: 0, z: 0, nx: 0, ny: 0, nz: 1),
                triomesh_vertex(x: 0, y: 1, z: 0, nx: 0, ny: 0, nz: 1),
                triomesh_vertex(x: 0, y: 0, z: 1, nx: 0, ny: 0, nz: 1)
            ],
            indices: [0, 2, 1, 0, 1, 3, 0, 3, 2, 1, 2, 3]
        )
    }

    // MARK: - Engine wrapper / persistent meshes

    func testEngineReportsPhase3FeaturesAndABIVersion() throws {
        let engine = try XCTUnwrap(TriomeshEngine())
        XCTAssertEqual(engine.abiVersion, 2, "Phase 3 must preserve C ABI v2")
        XCTAssertTrue(engine.supportsPersistentMeshes, "Engine must advertise persistent meshes")
    }

    func testPersistentMeshLifecycleRevisionAndValidation() throws {
        let engine = try XCTUnwrap(TriomeshEngine())
        let objectID = try engine.createMeshObject(name: "Tetra", mesh: tetraMesh())
        let initialRevision = try XCTUnwrap(engine.meshRevision(objectID: objectID))

        let report = try engine.validate(objectID: objectID)
        XCTAssertEqual(report.vertexCount, 4)
        XCTAssertEqual(report.faceCount, 4)
        XCTAssertEqual(report.nonManifoldEdgeCount, 0)
        XCTAssertEqual(report.degenerateFaceCount, 0)
        XCTAssertTrue(report.isManifoldClosed)

        let before = try XCTUnwrap(engine.meshBuffers(objectID: objectID))
        try engine.extrude(objectID: objectID, triangles: [0], distance: 0.25)
        let afterRevision = try XCTUnwrap(engine.meshRevision(objectID: objectID))
        XCTAssertGreaterThan(afterRevision, initialRevision)
        let after = try XCTUnwrap(engine.meshBuffers(objectID: objectID))
        XCTAssertGreaterThan(after.vertices.count, before.vertices.count)
        XCTAssertNotEqual(packed(after), packed(before))
    }

    func testFailedTransactionLeavesEngineMeshUnchanged() throws {
        let engine = try XCTUnwrap(TriomeshEngine())
        let objectID = try engine.createMeshObject(name: "Tetra", mesh: tetraMesh())
        let revisionBefore = try XCTUnwrap(engine.meshRevision(objectID: objectID))
        let before = try XCTUnwrap(engine.meshBuffers(objectID: objectID))

        // Out-of-range face selection must throw and commit nothing.
        XCTAssertThrowsError(try engine.extrude(objectID: objectID, triangles: [999], distance: 0.3))
        // Out-of-range edge bevel must throw and commit nothing.
        XCTAssertThrowsError(try engine.bevelEdge(objectID: objectID, start: 0, end: 999, amount: 0.1))

        XCTAssertEqual(engine.meshRevision(objectID: objectID), revisionBefore)
        let after = try XCTUnwrap(engine.meshBuffers(objectID: objectID))
        XCTAssertEqual(packed(after), packed(before))
        XCTAssertEqual(after.indices, before.indices)
    }

    func testCreateMeshObjectRejectsInvalidGeometry() throws {
        let engine = try XCTUnwrap(TriomeshEngine())
        var bad = tetraMesh()
        bad.indices = [0, 1, 99]
        XCTAssertThrowsError(try engine.createMeshObject(name: "Bad", mesh: bad)) { error in
            XCTAssertEqual(error as? EngineError, .invalidMesh)
        }
        XCTAssertThrowsError(try engine.validate(mesh: bad))
    }

    func testEngineFaceGroupIsCoplanarAndComplete() throws {
        let engine = try XCTUnwrap(TriomeshEngine())
        let quad = EngineMeshData(
            vertices: [
                triomesh_vertex(x: 0, y: 0, z: 0, nx: 0, ny: 0, nz: 1),
                triomesh_vertex(x: 1, y: 0, z: 0, nx: 0, ny: 0, nz: 1),
                triomesh_vertex(x: 1, y: 1, z: 0, nx: 0, ny: 0, nz: 1),
                triomesh_vertex(x: 0, y: 1, z: 0, nx: 0, ny: 0, nz: 1)
            ],
            indices: [0, 1, 2, 0, 2, 3]
        )
        let objectID = try engine.createMeshObject(name: "Quad", mesh: quad)
        let group = try engine.faceGroup(objectID: objectID, seedTriangle: 0)
        XCTAssertEqual(Set(group), [0, 1])
    }

    // MARK: - Workspace integration

    func testWorkspaceFaceOpsRoundTripThroughEngineWithExactUndo() throws {
        let workspace = try makeWorkspace()
        try XCTSkipUnless(workspace.isEngineReady, "Native engine unavailable in this environment.")
        try workspace.importOBJ(quadOBJ())

        workspace.setSelectionTarget(.face)
        let picked = workspace.pickObject(rayOrigin: SIMD3(0.8, 0.2, 2), rayDirection: SIMD3(0, 0, -1))
        XCTAssertNotNil(picked)
        XCTAssertEqual(Set(workspace.selectedTriangles), [0, 1], "Face pick must expand to the coplanar group via engine adjacency")

        let original = try XCTUnwrap(workspace.objects.last?.mesh)

        workspace.insetSelection()
        XCTAssertEqual(workspace.statusMessage, "Operation applied.")
        XCTAssertNotEqual(workspace.objects.last?.mesh?.xyzn, original.xyzn)
        workspace.undo()
        XCTAssertEqual(workspace.objects.last?.mesh, original, "Undo must restore exact pre-edit geometry")

        // Re-pick after undo: engine mirror must have been re-synced.
        workspace.setSelectionTarget(.face)
        _ = workspace.pickObject(rayOrigin: SIMD3(0.8, 0.2, 2), rayDirection: SIMD3(0, 0, -1))
        workspace.bevelSelection()
        XCTAssertNotEqual(workspace.objects.last?.mesh?.xyzn, original.xyzn)
        workspace.undo()
        XCTAssertEqual(workspace.objects.last?.mesh, original)
    }

    func testWorkspaceFailedBevelWithoutEdgeLeavesMeshUnchanged() throws {
        let workspace = try makeWorkspace()
        try XCTSkipUnless(workspace.isEngineReady, "Native engine unavailable in this environment.")
        // Primitives have no stored snapshot until first edited; use an
        // imported mesh so StoredMesh identity is directly observable.
        try workspace.importOBJ(quadOBJ())
        let original = try XCTUnwrap(workspace.objects.last?.mesh)
        XCTAssertNil(workspace.selectedEdge)
        workspace.bevelSelectedEdge()
        XCTAssertEqual(workspace.objects.last?.mesh, original, "Failed/no-op edit must not mutate geometry")
    }

    func testSculptGestureIsOneUndoEntryAndChangesGeometry() throws {
        let workspace = try makeWorkspace()
        try XCTSkipUnless(workspace.isEngineReady, "Native engine unavailable in this environment.")
        try workspace.importOBJ(quadOBJ())
        workspace.setSelectionTarget(.object)
        let original = try XCTUnwrap(workspace.objects.last?.mesh)

        workspace.beginContinuousEdit()
        for _ in 0..<3 {
            workspace.sculptStroke(
                rayOrigin: SIMD3(0, 0, 6), rayDirection: SIMD3(0, 0, -1),
                dx: 12, dy: 0, pressure: 0.8, altitude: Float.pi / 2
            )
        }
        workspace.endContinuousEdit()

        let sculpted = try XCTUnwrap(workspace.objects.last?.mesh)
        XCTAssertNotEqual(sculpted.xyzn, original.xyzn, "Sculpt strokes must deform engine geometry")

        workspace.undo()
        XCTAssertEqual(workspace.objects.last?.mesh, original, "One gesture must be exactly one undo entry")
    }

    func testEngineEditSurvivesTriomeshV1RoundTrip() throws {
        let workspace = try makeWorkspace()
        try XCTSkipUnless(workspace.isEngineReady, "Native engine unavailable in this environment.")
        try workspace.importOBJ(quadOBJ())

        workspace.setSelectionTarget(.face)
        _ = workspace.pickObject(rayOrigin: SIMD3(0.8, 0.2, 2), rayDirection: SIMD3(0, 0, -1))
        workspace.extrudeSelection()
        XCTAssertEqual(workspace.statusMessage, "Operation applied.")

        let edited = try XCTUnwrap(workspace.objects.last?.mesh)
        let project = try workspace.currentProject().validated()
        XCTAssertEqual(project.version, 1, ".triomesh format version must stay 1")
        let data = try JSONEncoder().encode(project)
        let decoded = try JSONDecoder().decode(TriomeshProject.self, from: data).validated()
        XCTAssertEqual(decoded.objects.last?.mesh, edited, "Persisted snapshot must equal engine-authoritative geometry")

        // A fresh workspace importing the v1 project must keep the mesh editable.
        let restored = try makeWorkspace()
        try restored.importProject(from: data)
        XCTAssertEqual(restored.objects.last?.mesh, edited)
        restored.setSelectionTarget(.face)
        _ = restored.pickObject(rayOrigin: SIMD3(0.8, 0.2, 2), rayDirection: SIMD3(0, 0, -1))
        restored.subdivideSelection()
        XCTAssertEqual(restored.objects.last?.mesh?.indices.count, edited.indices.count * 4)
    }

    func testImportedOBJIsValidatedAndEditableInEngine() throws {
        let workspace = try makeWorkspace()
        try XCTSkipUnless(workspace.isEngineReady, "Native engine unavailable in this environment.")
        try workspace.importOBJ(quadOBJ())
        workspace.smoothSelection()
        XCTAssertEqual(workspace.statusMessage, "Operation applied.")
        workspace.inflateSelection()
        XCTAssertEqual(workspace.statusMessage, "Operation applied.")
    }
}
