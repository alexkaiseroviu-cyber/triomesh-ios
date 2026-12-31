import XCTest
import simd
@testable import TRIOMESH

@MainActor
final class WorkspaceSceneTests: XCTestCase {
    private func makeEmptyProjectData() throws -> Data {
        try JSONEncoder().encode(TriomeshProject.empty)
    }

    private func makeWorkspace() throws -> WorkspaceScene {
        let workspace = WorkspaceScene()
        try workspace.importProject(from: try makeEmptyProjectData())
        return workspace
    }

    func testProjectValidationRejectsUnsupportedVersions() {
        var project = TriomeshProject.empty
        project.version = 99
        XCTAssertThrowsError(try project.validated())
    }

    func testProjectValidationRejectsInvalidObjects() {
        var project = TriomeshProject.empty
        var object = SceneObject(name: "Cube", kind: .box)
        object.scale = Vector3Value(x: 0, y: 1, z: 1)
        project.objects = [object]
        XCTAssertThrowsError(try project.validated())

        project = TriomeshProject.empty
        var rotated = SceneObject(name: "Cube", kind: .box)
        rotated.rotation = Vector3Value(x: .nan, y: 0, z: 0)
        project.objects = [rotated]
        XCTAssertThrowsError(try project.validated())
    }

    func testAddSelectDeleteAndUndoRedoRoundTrip() throws {
        let workspace = try makeWorkspace()
        try XCTSkipUnless(workspace.isEngineReady, "Native engine unavailable in this environment.")

        workspace.addPrimitive(.box)
        workspace.addPrimitive(.sphere)
        XCTAssertEqual(workspace.objects.count, 2)
        XCTAssertEqual(workspace.selectedID, workspace.objects.last?.id)
        XCTAssertEqual(workspace.renderObjects.count, 2)

        let firstID = try XCTUnwrap(workspace.objects.first?.id)
        workspace.select(firstID)
        XCTAssertEqual(workspace.selectedID, firstID)

        workspace.deleteSelected()
        XCTAssertEqual(workspace.objects.count, 1)
        XCTAssertEqual(workspace.renderObjects.count, 1)

        workspace.undo()
        XCTAssertEqual(workspace.objects.count, 2)
        XCTAssertEqual(workspace.selectedID, firstID)

        workspace.redo()
        XCTAssertEqual(workspace.objects.count, 1)
        XCTAssertEqual(workspace.selectedID, workspace.objects.first?.id)
    }

    func testFirstPrimitiveAddedToEmptyWorkspaceStartsAtWorldOrigin() throws {
        let workspace = try makeWorkspace()
        try XCTSkipUnless(workspace.isEngineReady, "Native engine unavailable in this environment.")

        workspace.addPrimitive(.box)

        let first = try XCTUnwrap(workspace.objects.first)
        XCTAssertEqual(first.position.x, 0, accuracy: 0.0001)
        XCTAssertEqual(first.position.y, 0, accuracy: 0.0001)
        XCTAssertEqual(first.position.z, 0, accuracy: 0.0001)
        XCTAssertEqual(workspace.renderObjects.first?.modelMatrix.columns.3.x ?? .nan, 0, accuracy: 0.0001)
        XCTAssertEqual(workspace.renderObjects.first?.modelMatrix.columns.3.y ?? .nan, 0, accuracy: 0.0001)
        XCTAssertEqual(workspace.renderObjects.first?.modelMatrix.columns.3.z ?? .nan, 0, accuracy: 0.0001)
    }

    func testViewportPaletteMatchesApprovedViewportRoles() {
        XCTAssertEqual(ViewportPalette.floor.x, 62.0 / 255.0, accuracy: 0.0001)
        XCTAssertEqual(ViewportPalette.floor.y, 64.0 / 255.0, accuracy: 0.0001)
        XCTAssertEqual(ViewportPalette.floor.z, 68.0 / 255.0, accuracy: 0.0001)
        XCTAssertEqual(ViewportPalette.selection.x, 231.0 / 255.0, accuracy: 0.0001)
        XCTAssertEqual(ViewportPalette.selection.y, 57.0 / 255.0, accuracy: 0.0001)
        XCTAssertEqual(ViewportPalette.selection.z, 94.0 / 255.0, accuracy: 0.0001)
        XCTAssertEqual(ViewportPalette.axisX.x, 206.0 / 255.0, accuracy: 0.0001)
        XCTAssertEqual(ViewportPalette.axisY.y, 188.0 / 255.0, accuracy: 0.0001)
        XCTAssertEqual(ViewportPalette.axisZ.z, 183.0 / 255.0, accuracy: 0.0001)
        XCTAssertEqual(ViewportPalette.activeTransform.x, 214.0 / 255.0, accuracy: 0.0001)
        XCTAssertEqual(ViewportPalette.activeTransform.y, 220.0 / 255.0, accuracy: 0.0001)
        XCTAssertEqual(ViewportPalette.activeTransform.z, 228.0 / 255.0, accuracy: 0.0001)
        XCTAssertEqual(ViewportPalette.measurement.z, 235.0 / 255.0, accuracy: 0.0001)
    }

    func testTransformsUpdateRenderState() throws {
        let workspace = try makeWorkspace()
        try XCTSkipUnless(workspace.isEngineReady, "Native engine unavailable in this environment.")

        workspace.addPrimitive(.box)
        let id = try XCTUnwrap(workspace.objects.first?.id)
        XCTAssertEqual(workspace.renderObjects.first?.modelMatrix.columns.3.x ?? 0, 0, accuracy: 0.0001)

        workspace.beginContinuousEdit()
        workspace.setTransform(id: id, channel: .position, axis: 0, value: 3.5)
        XCTAssertEqual(workspace.renderObjects.first?.modelMatrix.columns.3.x ?? 0, 3.5, accuracy: 0.0001)
        XCTAssertEqual(workspace.transformValue(id: id, channel: .position, axis: 0), 3.5, accuracy: 0.0001)

        workspace.setTransform(id: id, channel: .scale, axis: 1, value: 2)
        XCTAssertEqual(workspace.transformValue(id: id, channel: .scale, axis: 1), 2, accuracy: 0.0001)
        workspace.endContinuousEdit()

        workspace.undo()
        XCTAssertEqual(workspace.transformValue(id: id, channel: .scale, axis: 1), 1, accuracy: 0.0001)
        XCTAssertEqual(workspace.transformValue(id: id, channel: .position, axis: 0), 0, accuracy: 0.0001)
    }

    func testImportReplacesSceneAndEngineMirror() throws {
        let workspace = try makeWorkspace()
        try XCTSkipUnless(workspace.isEngineReady, "Native engine unavailable in this environment.")

        workspace.addPrimitive(.box)
        workspace.addPrimitive(.cone)

        var project = TriomeshProject.empty
        project.objects = [SceneObject(name: "Imported", kind: .sphere)]
        project.metadata.selectedObjectID = project.objects.first?.id
        let data = try JSONEncoder().encode(project)

        try workspace.importProject(from: data)
        XCTAssertEqual(workspace.objects.count, 1)
        XCTAssertEqual(workspace.objects.first?.name, "Imported")
        XCTAssertEqual(workspace.renderObjects.count, 1)
        XCTAssertEqual(workspace.renderObjects.first?.kind, .sphere)

        workspace.undo()
        XCTAssertEqual(workspace.objects.count, 2)
    }

    func testEngineMirrorTracksSceneObjects() throws {
        let workspace = try makeWorkspace()
        try XCTSkipUnless(workspace.isEngineReady, "Native engine unavailable in this environment.")

        workspace.addPrimitive(.box)
        workspace.addPrimitive(.cone)
        workspace.deleteSelected()
        XCTAssertEqual(workspace.objects.count, 1)
        XCTAssertEqual(workspace.renderObjects.count, 1)

        workspace.resetCamera()
        XCTAssertEqual(workspace.cameraRevision, 1)
    }

    func testViewportPickSelectsClosestObjectAndClearsOnMiss() throws {
        let workspace = try makeWorkspace()
        workspace.addPrimitive(.box)
        workspace.addPrimitive(.sphere)
        let near = try XCTUnwrap(workspace.objects.first)
        let far = try XCTUnwrap(workspace.objects.last)
        workspace.setTransform(id: near.id, channel: .position, axis: 0, value: 0)
        workspace.setTransform(id: near.id, channel: .position, axis: 1, value: 0)
        workspace.setTransform(id: near.id, channel: .position, axis: 2, value: 2)
        workspace.setTransform(id: far.id, channel: .position, axis: 0, value: 0)
        workspace.setTransform(id: far.id, channel: .position, axis: 1, value: 0)
        workspace.setTransform(id: far.id, channel: .position, axis: 2, value: 0)

        let hit = workspace.pickObject(rayOrigin: SIMD3(0, 0, 6), rayDirection: SIMD3(0, 0, -1))
        XCTAssertEqual(hit, near.id)
        XCTAssertEqual(workspace.selectedID, near.id)

        let miss = workspace.pickObject(rayOrigin: SIMD3(6, 0, 6), rayDirection: SIMD3(0, 0, -1))
        XCTAssertNil(miss)
        XCTAssertNil(workspace.selectedID)

        workspace.select(far.id)
        let unchanged = workspace.pickObject(rayOrigin: SIMD3(0, 0, 6), rayDirection: SIMD3(repeating: .nan))
        XCTAssertEqual(unchanged, far.id)
        XCTAssertEqual(workspace.selectedID, far.id)
    }

    func testViewportControlsUndoPersistenceAndLegacyProjects() throws {
        let workspace = try makeWorkspace()
        XCTAssertEqual(workspace.viewport, .studio)
        XCTAssertFalse(workspace.viewport.wireframe)

        workspace.beginContinuousEdit()
        workspace.setGridOpacity(0.2)
        workspace.endContinuousEdit()
        XCTAssertEqual(workspace.viewport.gridOpacity, 0.2, accuracy: 0.0001)
        XCTAssertEqual(workspace.viewport.preset, .studio)

        workspace.applyLightingPreset(.dramatic)
        XCTAssertEqual(workspace.viewport.preset, .dramatic)
        XCTAssertEqual(workspace.viewport.ambient, LightingPreset.dramatic.ambient, accuracy: 0.0001)
        XCTAssertEqual(workspace.viewport.keyIntensity, LightingPreset.dramatic.key, accuracy: 0.0001)
        XCTAssertEqual(workspace.viewport.gridOpacity, 0.2, accuracy: 0.0001)

        workspace.beginContinuousEdit()
        workspace.setAmbient(0.4)
        workspace.endContinuousEdit()
        XCTAssertNil(workspace.viewport.preset)
        XCTAssertEqual(workspace.viewport.keyIntensity, LightingPreset.dramatic.key, accuracy: 0.0001)

        workspace.setWireframe(true)
        XCTAssertTrue(workspace.viewport.wireframe)

        let data = try JSONEncoder().encode(workspace.currentProject().validated())
        let decoded = try JSONDecoder().decode(TriomeshProject.self, from: data).validated()
        XCTAssertEqual(decoded.metadata.viewport?.wireframe, true)
        XCTAssertEqual(decoded.metadata.viewport?.gridOpacity ?? -1, 0.2, accuracy: 0.0001)
        XCTAssertEqual(decoded.metadata.viewport?.ambient ?? -1, 0.4, accuracy: 0.0001)

        workspace.undo()
        XCTAssertFalse(workspace.viewport.wireframe)
        workspace.undo()
        XCTAssertEqual(workspace.viewport.preset, .dramatic)
        workspace.undo()
        XCTAssertEqual(workspace.viewport.preset, .studio)
        XCTAssertEqual(workspace.viewport.gridOpacity, 0.2, accuracy: 0.0001)
        workspace.undo()
        XCTAssertEqual(workspace.viewport, .studio)

        let legacy = Data("""
        {"format":"triomesh-project","version":1,"metadata":{"selectedObjectID":null},"scene":{"objects":[]}}
        """.utf8)
        let legacyProject = try JSONDecoder().decode(TriomeshProject.self, from: legacy).validated()
        XCTAssertNil(legacyProject.metadata.viewport)

        var invalid = ViewportSettings.studio
        invalid.gridOpacity = 4
        var project = TriomeshProject.empty
        project.metadata.viewport = invalid
        XCTAssertThrowsError(try project.validated())

        workspace.setGridOpacity(0.01)
        XCTAssertEqual(workspace.viewport.gridOpacity, 0.08, accuracy: 0.0001)
        workspace.setGridOpacity(.nan)
        XCTAssertEqual(workspace.viewport.gridOpacity, 0.08, accuracy: 0.0001)
        workspace.setKeyIntensity(9)
        XCTAssertEqual(workspace.viewport.keyIntensity, 1.5, accuracy: 0.0001)
    }

    func testMaterialsSnapOBJAndFaceEdit() throws {
        let workspace = try makeWorkspace()
        let source = """
        v 0 0 0
        v 1 0 0
        v 1 1 0
        v 0 1 0
        f 1 2 3
        f 1 3 4
        """
        try workspace.importOBJ(source)
        let imported = try XCTUnwrap(workspace.objects.last)
        XCTAssertEqual(imported.mesh?.indices.count, 6)

        workspace.setSelectionTarget(.face)
        let picked = workspace.pickObject(rayOrigin: SIMD3(0.8, 0.2, 2), rayDirection: SIMD3(0, 0, -1))
        XCTAssertEqual(picked, imported.id)
        XCTAssertEqual(workspace.selectedTriangles, [0, 1])

        let before = try XCTUnwrap(workspace.objects.last?.mesh?.xyzn.count)
        workspace.extrudeSelection()
        let after = try XCTUnwrap(workspace.objects.last?.mesh?.xyzn.count)
        XCTAssertGreaterThan(after, before)
        workspace.undo()
        XCTAssertEqual(workspace.objects.last?.mesh?.xyzn.count, before)

        workspace.subdivideSelection()
        XCTAssertEqual(workspace.objects.last?.mesh?.indices.count, 24)
        workspace.undo()

        workspace.setSnap(true)
        workspace.setTransform(id: imported.id, channel: .position, axis: 0, value: 1.2)
        XCTAssertEqual(workspace.transformValue(id: imported.id, channel: .position, axis: 0), 1, accuracy: 0.0001)

        workspace.beginContinuousEdit()
        workspace.setMaterial(.metallic, value: 0.8)
        workspace.endContinuousEdit()
        XCTAssertEqual(workspace.materialValue(.metallic), 0.8, accuracy: 0.0001)
        XCTAssertTrue(workspace.materialDocument().contains("0.8000"))

        let exported = try XCTUnwrap(workspace.objectDocument())
        let parsed = try XCTUnwrap(MeshEditing.parseOBJ(exported))
        XCTAssertEqual(parsed.indices.count, 6)

        workspace.setBackground(.paper)
        XCTAssertEqual(workspace.viewport.background, .paper)
        workspace.undo()
        XCTAssertEqual(workspace.viewport.background, .ink)

        let legacy = Data("""
        {"format":"triomesh-project","version":1,"metadata":{"selectedObjectID":null,"viewport":{"ambient":0.3,"gridOpacity":0.55,"keyIntensity":1,"preset":"studio","wireframe":false}},"scene":{"objects":[{"id":"11111111-1111-1111-1111-111111111111","kind":"box","name":"Legacy","position":{"x":0,"y":0,"z":0},"rotation":{"x":0,"y":0,"z":0},"scale":{"x":1,"y":1,"z":1}}]}}
        """.utf8)
        let legacyProject = try JSONDecoder().decode(TriomeshProject.self, from: legacy).validated()
        XCTAssertEqual(legacyProject.metadata.viewport?.background, .ink)
        XCTAssertEqual(legacyProject.objects.first?.material, .titanium)
        XCTAssertNil(legacyProject.objects.first?.mesh)
    }

    func testEdgePickAndEngineBevel() throws {
        let workspace = try makeWorkspace()
        try workspace.importOBJ("""
        v 0 0 0
        v 1 0 0
        v 0.5 0.5 0.4
        v 0.5 -0.5 0.4
        f 1 2 3
        f 1 2 4
        """)
        workspace.setSelectionTarget(.edge)
        let picked = workspace.pickObject(rayOrigin: SIMD3(0.5, 0.02, 2), rayDirection: SIMD3(0, 0, -1))
        XCTAssertNotNil(picked)
        XCTAssertNotNil(workspace.selectedEdge)
        let before = try XCTUnwrap(workspace.objects.last?.mesh?.xyzn.count)
        workspace.bevelSelectedEdge()
        let after = try XCTUnwrap(workspace.objects.last?.mesh?.xyzn.count)
        XCTAssertGreaterThan(after, before)
        workspace.undo()
        XCTAssertEqual(workspace.objects.last?.mesh?.xyzn.count, before)
    }
}
