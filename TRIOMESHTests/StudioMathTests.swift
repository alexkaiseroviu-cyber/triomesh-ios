import XCTest
import simd
@testable import TRIOMESH

final class StudioMathTests: XCTestCase {
    func testPerspectiveMapsNearAndFarPlanesToDepthRange() {
        let near: Float = 0.05
        let far: Float = 500
        let projection = StudioMath.perspectiveProjection(
            fovYRadians: 42 * Float.pi / 180,
            aspect: 1.6,
            nearZ: near,
            farZ: far
        )

        func depth(of point: SIMD3<Float>) -> Float {
            let clip = projection * SIMD4<Float>(point.x, point.y, point.z, 1)
            return clip.z / clip.w
        }

        XCTAssertEqual(depth(of: SIMD3(0, 0, -near)), 0, accuracy: 0.0001)
        XCTAssertEqual(depth(of: SIMD3(0, 0, -far)), 1, accuracy: 0.0001)
        XCTAssertLessThan(depth(of: SIMD3(0, 0, -10)), depth(of: SIMD3(0, 0, -100)))
    }

    func testLookAtProducesOrthonormalBasisLookingAtTarget() {
        let eye = SIMD3<Float>(3, 2, 5)
        let center = SIMD3<Float>(0, 0.2, 0)
        let view = StudioMath.lookAt(eye: eye, center: center, up: SIMD3<Float>(0, 1, 0))

        let centerInView = view * SIMD4<Float>(center.x, center.y, center.z, 1)
        XCTAssertEqual(centerInView.x, 0, accuracy: 0.0001)
        XCTAssertEqual(centerInView.y, 0, accuracy: 0.0001)
        XCTAssertLessThan(centerInView.z, 0)

        let xAxis = SIMD4<Float>(view.columns.0.x, view.columns.0.y, view.columns.0.z, 0)
        let yAxis = SIMD4<Float>(view.columns.1.x, view.columns.1.y, view.columns.1.z, 0)
        let zAxis = SIMD4<Float>(view.columns.2.x, view.columns.2.y, view.columns.2.z, 0)
        XCTAssertEqual(simd_length(xAxis), 1, accuracy: 0.0001)
        XCTAssertEqual(simd_length(yAxis), 1, accuracy: 0.0001)
        XCTAssertEqual(simd_length(zAxis), 1, accuracy: 0.0001)
        XCTAssertLessThan(abs(simd_dot(xAxis, yAxis)), 0.0001)
        XCTAssertLessThan(abs(simd_dot(yAxis, zAxis)), 0.0001)
    }

    func testModelMatrixComposesTranslationRotationScale() {
        let model = StudioMath.modelMatrix(
            position: SIMD3(2, -1, 3),
            rotationDegrees: SIMD3(0, 90, 0),
            scale: SIMD3(2, 2, 2)
        )

        let origin = model * SIMD4<Float>(0, 0, 0, 1)
        XCTAssertEqual(origin.x, 2, accuracy: 0.0001)
        XCTAssertEqual(origin.y, -1, accuracy: 0.0001)
        XCTAssertEqual(origin.z, 3, accuracy: 0.0001)

        let localX = model * SIMD4<Float>(1, 0, 0, 1)
        XCTAssertEqual(localX.x - origin.x, 0, accuracy: 0.0001)
        XCTAssertEqual(localX.y - origin.y, 0, accuracy: 0.0001)
        XCTAssertEqual(localX.z - origin.z, -2, accuracy: 0.0001)
    }

    func testOrbitEyeStaysAtCameraDistance() {
        let target = SIMD3<Float>(0, 0.2, 0)
        let eye = StudioMath.orbitEye(azimuth: 0.6, elevation: 0.35, distance: 9.5, target: target)
        XCTAssertEqual(simd_distance(eye, target), 9.5, accuracy: 0.0001)
    }

    func testCameraStateIsConsistentAfterOrbitZoomAndReset() {
        let camera = StudioCamera()
        let initial = camera.state()
        XCTAssertEqual(simd_distance(initial.eye, SIMD3<Float>(0, 0.2, 0)), 9.5, accuracy: 0.001)

        camera.orbit(dxPixels: 100, dyPixels: 50)
        camera.zoom(byScale: 2)
        let moved = camera.state()
        XCTAssertEqual(simd_distance(moved.eye, SIMD3<Float>(0, 0.2, 0)), 4.75, accuracy: 0.001)

        camera.reset()
        let reset = camera.state()
        XCTAssertEqual(simd_distance(reset.eye, initial.eye), 0, accuracy: 0.0001)
    }

    func testCameraIgnoresInvalidZoom() {
        let camera = StudioCamera()
        camera.zoom(byScale: 0)
        camera.zoom(byScale: .nan)
        let state = camera.state()
        XCTAssertEqual(simd_distance(state.eye, SIMD3<Float>(0, 0.2, 0)), 9.5, accuracy: 0.001)
    }

    func testCenterRayHitsUnitCubeAndMissesOffsetCube() throws {
        let camera = StudioCamera()
        let state = camera.state()
        let ray = ViewportPicking.viewportRay(
            ndcX: 0,
            ndcY: 0,
            aspect: 1,
            eye: state.eye,
            viewMatrix: state.viewMatrix
        )
        let hitID = UUID()
        let missID = UUID()
        let hit = ViewportPicking.closestObject(
            ray: try XCTUnwrap(ray),
            objects: [
                PickCandidate(
                    id: hitID,
                    kind: .box,
                    modelMatrix: StudioMath.modelMatrix(
                        position: .zero,
                        rotationDegrees: .zero,
                        scale: SIMD3(repeating: 1)
                    )
                ),
                PickCandidate(
                    id: missID,
                    kind: .box,
                    modelMatrix: StudioMath.modelMatrix(
                        position: SIMD3(8, 0, 0),
                        rotationDegrees: .zero,
                        scale: SIMD3(repeating: 1)
                    )
                )
            ]
        )
        XCTAssertEqual(hit, hitID)
    }

    func testPickingUsesRotationAndPicksTheCloserBounds() {
        let ray = ViewportRay(origin: SIMD3(0.5, 0, 5), direction: SIMD3(0, 0, -1))
        let thin = StudioMath.modelMatrix(
            position: .zero,
            rotationDegrees: .zero,
            scale: SIMD3(0.2, 1, 1)
        )
        XCTAssertNil(ViewportPicking.closestObject(
            ray: ray,
            objects: [PickCandidate(id: UUID(), kind: .box, modelMatrix: thin)]
        ))

        let turned = StudioMath.modelMatrix(
            position: .zero,
            rotationDegrees: SIMD3(0, 90, 0),
            scale: SIMD3(0.2, 1, 1)
        )
        let turnedID = UUID()
        XCTAssertEqual(
            ViewportPicking.closestObject(
                ray: ray,
                objects: [PickCandidate(id: turnedID, kind: .box, modelMatrix: turned)]
            ),
            turnedID
        )

        let nearID = UUID()
        let farID = UUID()
        let winner = ViewportPicking.closestObject(
            ray: ViewportRay(origin: SIMD3(0, 0, 6), direction: SIMD3(0, 0, -1)),
            objects: [
                PickCandidate(
                    id: farID,
                    kind: .box,
                    modelMatrix: StudioMath.modelMatrix(position: .zero, rotationDegrees: .zero, scale: SIMD3(repeating: 1))
                ),
                PickCandidate(
                    id: nearID,
                    kind: .box,
                    modelMatrix: StudioMath.modelMatrix(position: SIMD3(0, 0, 2), rotationDegrees: .zero, scale: SIMD3(repeating: 1))
                )
            ]
        )
        XCTAssertEqual(winner, nearID)
    }

    func testPickingRejectsANonFiniteRay() {
        XCTAssertNil(ViewportPicking.viewportRay(
            ndcX: .nan,
            ndcY: 0,
            aspect: 1,
            eye: SIMD3(0, 0, 5),
            viewMatrix: matrix_identity_float4x4
        ))
        XCTAssertNil(ViewportPicking.closestObject(
            ray: ViewportRay(origin: SIMD3(0, 0, 5), direction: SIMD3(repeating: .nan)),
            objects: [PickCandidate(id: UUID(), kind: .sphere, modelMatrix: matrix_identity_float4x4)]
        ))
    }

    func testFaceExtrudeInsetSubdivisionAndOBJ() throws {
        let mesh = EngineMeshData(
            vertices: [
                triomesh_vertex(x: 0, y: 0, z: 0, nx: 0, ny: 0, nz: 1),
                triomesh_vertex(x: 1, y: 0, z: 0, nx: 0, ny: 0, nz: 1),
                triomesh_vertex(x: 1, y: 1, z: 0, nx: 0, ny: 0, nz: 1),
                triomesh_vertex(x: 0, y: 1, z: 0, nx: 0, ny: 0, nz: 1)
            ],
            indices: [0, 1, 2, 0, 2, 3]
        )
        let ray = ViewportRay(origin: SIMD3(0.8, 0.2, 3), direction: SIMD3(0, 0, -1))
        let hit = try XCTUnwrap(MeshEditing.closestTriangle(mesh: mesh, model: matrix_identity_float4x4, ray: ray))
        let group = MeshEditing.faceGroup(mesh: mesh, triangle: hit.triangle)
        XCTAssertEqual(group, [0, 1])

        let extruded = try XCTUnwrap(MeshEditing.extrude(mesh, triangles: group, distance: 0.3))
        XCTAssertGreaterThan(extruded.mesh.vertices.count, mesh.vertices.count)
        XCTAssertEqual(extruded.mesh.vertices[4].z, 0.3, accuracy: 0.0001)

        let inset = try XCTUnwrap(MeshEditing.inset(mesh, triangles: group, amount: 0.5))
        XCTAssertGreaterThan(inset.mesh.vertices.count, mesh.vertices.count)
        let inner = inset.mesh.vertices[4]
        XCTAssertGreaterThan(inner.x, 0)
        XCTAssertLessThan(inner.x, 1)

        let subdivided = try XCTUnwrap(MeshEditing.subdivide(mesh))
        XCTAssertEqual(subdivided.indices.count, mesh.indices.count * 4)

        let document = MeshEditing.objDocument([("Quad", mesh, matrix_identity_float4x4)])
        let parsed = try XCTUnwrap(MeshEditing.parseOBJ(document))
        XCTAssertEqual(parsed.indices.count, mesh.indices.count)
        XCTAssertEqual(parsed.vertices.count, mesh.vertices.count)

        let csv = MeshEditing.materialCSV([
            SceneObject(name: "Red, Panel", kind: .box, material: ObjectMaterial(red: 1, green: 0, blue: 0, roughness: 0.2, metallic: 1))
        ])
        XCTAssertTrue(csv.contains("\"Red, Panel\""))
        XCTAssertTrue(csv.contains("1.0000,0.0000,0.0000,0.2000,1.0000,box"))

        let vertex = try XCTUnwrap(MeshEditing.closestVertex(mesh: mesh, model: matrix_identity_float4x4, ray: ViewportRay(origin: SIMD3(0.04, 0.04, 2), direction: SIMD3(0, 0, -1))))
        XCTAssertEqual(vertex.index, 0)
        let edge = try XCTUnwrap(MeshEditing.closestEdge(mesh: mesh, model: matrix_identity_float4x4, ray: ViewportRay(origin: SIMD3(0.5, -0.03, 2), direction: SIMD3(0, 0, -1))))
        XCTAssertEqual(Set([edge.start, edge.end]), Set([0, 1]))
    }
}
