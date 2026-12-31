import Foundation
import simd

/// Column-major 4x4 matrix helpers for the Metal viewport.
/// All matrices are right-handed with a 0..1 Metal depth range.
enum StudioMath {
    static func perspectiveProjection(fovYRadians fov: Float,
                                      aspect: Float,
                                      nearZ: Float,
                                      farZ: Float) -> simd_float4x4 {
        let yScale = 1.0 / tan(fov * 0.5)
        let xScale = yScale / aspect
        let zScale = farZ / (nearZ - farZ)
        let zOffset = nearZ * farZ / (nearZ - farZ)
        return simd_float4x4(
            SIMD4<Float>(xScale, 0, 0, 0),
            SIMD4<Float>(0, yScale, 0, 0),
            SIMD4<Float>(0, 0, zScale, -1),
            SIMD4<Float>(0, 0, zOffset, 0)
        )
    }

    static func lookAt(eye: SIMD3<Float>, center: SIMD3<Float>, up: SIMD3<Float>) -> simd_float4x4 {
        let forward = simd_normalize(center - eye)
        let right = simd_normalize(simd_cross(forward, up))
        let adjustedUp = simd_cross(right, forward)
        return simd_float4x4(
            SIMD4<Float>(right.x, adjustedUp.x, -forward.x, 0),
            SIMD4<Float>(right.y, adjustedUp.y, -forward.y, 0),
            SIMD4<Float>(right.z, adjustedUp.z, -forward.z, 0),
            SIMD4<Float>(-simd_dot(right, eye), -simd_dot(adjustedUp, eye), simd_dot(forward, eye), 1)
        )
    }

    static func translationMatrix(_ offset: SIMD3<Float>) -> simd_float4x4 {
        simd_float4x4(
            SIMD4<Float>(1, 0, 0, 0),
            SIMD4<Float>(0, 1, 0, 0),
            SIMD4<Float>(0, 0, 1, 0),
            SIMD4<Float>(offset.x, offset.y, offset.z, 1)
        )
    }

    static func scaleMatrix(_ scale: SIMD3<Float>) -> simd_float4x4 {
        simd_float4x4(
            SIMD4<Float>(scale.x, 0, 0, 0),
            SIMD4<Float>(0, scale.y, 0, 0),
            SIMD4<Float>(0, 0, scale.z, 0),
            SIMD4<Float>(0, 0, 0, 1)
        )
    }

    static func rotationXMatrix(_ radians: Float) -> simd_float4x4 {
        let c = cos(radians)
        let s = sin(radians)
        return simd_float4x4(
            SIMD4<Float>(1, 0, 0, 0),
            SIMD4<Float>(0, c, s, 0),
            SIMD4<Float>(0, -s, c, 0),
            SIMD4<Float>(0, 0, 0, 1)
        )
    }

    static func rotationYMatrix(_ radians: Float) -> simd_float4x4 {
        let c = cos(radians)
        let s = sin(radians)
        return simd_float4x4(
            SIMD4<Float>(c, 0, -s, 0),
            SIMD4<Float>(0, 1, 0, 0),
            SIMD4<Float>(s, 0, c, 0),
            SIMD4<Float>(0, 0, 0, 1)
        )
    }

    static func rotationZMatrix(_ radians: Float) -> simd_float4x4 {
        let c = cos(radians)
        let s = sin(radians)
        return simd_float4x4(
            SIMD4<Float>(c, s, 0, 0),
            SIMD4<Float>(-s, c, 0, 0),
            SIMD4<Float>(0, 0, 1, 0),
            SIMD4<Float>(0, 0, 0, 1)
        )
    }

    /// Model matrix: translate, then rotate (Z * Y * X order), then scale the engine-space mesh.
    static func modelMatrix(position: SIMD3<Float>,
                            rotationDegrees: SIMD3<Float>,
                            scale: SIMD3<Float>) -> simd_float4x4 {
        let rotation = rotationZMatrix(rotationDegrees.z * .pi / 180)
            * rotationYMatrix(rotationDegrees.y * .pi / 180)
            * rotationXMatrix(rotationDegrees.x * .pi / 180)
        return translationMatrix(position) * rotation * scaleMatrix(scale)
    }

    static func orbitEye(azimuth: Float, elevation: Float, distance: Float, target: SIMD3<Float>) -> SIMD3<Float> {
        let direction = SIMD3<Float>(
            sin(azimuth) * cos(elevation),
            sin(elevation),
            cos(azimuth) * cos(elevation)
        )
        return target + direction * distance
    }
}

/// Projection shared by the Metal viewport and object picking.
enum ViewportProjection {
    static let fieldOfViewRadians: Float = 42 * .pi / 180
    static let nearZ: Float = 0.05
    static let farZ: Float = 500
}

struct ViewportRay: Equatable {
    var origin: SIMD3<Float>
    var direction: SIMD3<Float>
}

struct PickCandidate {
    var id: UUID
    var kind: PrimitiveKind
    var modelMatrix: simd_float4x4
}

/// Object picking against each primitive's local bounds, transformed by its model matrix.
/// Bounds match the engine generators in `engine/src/engine.cpp`.
enum ViewportPicking {
    static func viewportRay(ndcX: Float,
                            ndcY: Float,
                            aspect: Float,
                            eye: SIMD3<Float>,
                            viewMatrix: simd_float4x4) -> ViewportRay? {
        guard ndcX.isFinite, ndcY.isFinite, aspect.isFinite, aspect > 0,
              eye.x.isFinite, eye.y.isFinite, eye.z.isFinite else {
            return nil
        }
        let tanHalf = tan(ViewportProjection.fieldOfViewRadians * 0.5)
        let rayView = SIMD3<Float>(ndcX * aspect * tanHalf, ndcY * tanHalf, -1)
        let inverseView = simd_inverse(viewMatrix)
        let direction = SIMD3<Float>(
            inverseView.columns.0.x * rayView.x + inverseView.columns.1.x * rayView.y + inverseView.columns.2.x * rayView.z,
            inverseView.columns.0.y * rayView.x + inverseView.columns.1.y * rayView.y + inverseView.columns.2.y * rayView.z,
            inverseView.columns.0.z * rayView.x + inverseView.columns.1.z * rayView.y + inverseView.columns.2.z * rayView.z
        )
        let length = simd_length(direction)
        guard length > 0.00001, direction.x.isFinite, direction.y.isFinite, direction.z.isFinite else {
            return nil
        }
        return ViewportRay(origin: eye, direction: direction / length)
    }

    static func closestObject(ray: ViewportRay, objects: [PickCandidate]) -> UUID? {
        guard ray.origin.x.isFinite, ray.origin.y.isFinite, ray.origin.z.isFinite,
              ray.direction.x.isFinite, ray.direction.y.isFinite, ray.direction.z.isFinite,
              simd_length(ray.direction) > 0.00001 else {
            return nil
        }
        var closest: (id: UUID, distance: Float)?
        for object in objects {
            guard let distance = distanceToBounds(ray: ray, kind: object.kind, modelMatrix: object.modelMatrix) else {
                continue
            }
            if closest == nil || distance < closest!.distance {
                closest = (object.id, distance)
            }
        }
        return closest?.id
    }

    /// Local AABB of an engine primitive before its model matrix is applied.
    static func localBounds(for kind: PrimitiveKind) -> (min: SIMD3<Float>, max: SIMD3<Float>) {
        switch kind {
        case .box:
            let half: Float = 0.8
            return (SIMD3(repeating: -half), SIMD3(repeating: half))
        case .sphere:
            let radius: Float = 0.9
            return (SIMD3(repeating: -radius), SIMD3(repeating: radius))
        case .cone:
            let radius: Float = 0.9
            let halfHeight: Float = 0.9
            return (SIMD3(-radius, -halfHeight, -radius), SIMD3(radius, halfHeight, radius))
        }
    }

    private static func distanceToBounds(ray: ViewportRay, kind: PrimitiveKind, modelMatrix: simd_float4x4) -> Float? {
        let determinant = simd_determinant(modelMatrix)
        guard determinant.isFinite, abs(determinant) > 0.0000001 else { return nil }
        let inverse = simd_inverse(modelMatrix)
        let localOrigin4 = inverse * SIMD4<Float>(ray.origin.x, ray.origin.y, ray.origin.z, 1)
        let localDirection4 = inverse * SIMD4<Float>(ray.direction.x, ray.direction.y, ray.direction.z, 0)
        guard localOrigin4.x.isFinite, localOrigin4.y.isFinite, localOrigin4.z.isFinite,
              localDirection4.x.isFinite, localDirection4.y.isFinite, localDirection4.z.isFinite else {
            return nil
        }
        let bounds = localBounds(for: kind)
        return slabDistance(
            origin: SIMD3(localOrigin4.x, localOrigin4.y, localOrigin4.z),
            direction: SIMD3(localDirection4.x, localDirection4.y, localDirection4.z),
            minimum: bounds.min,
            maximum: bounds.max
        )
    }

    /// Ray parameter `t` where `origin + t * direction` first enters the box.
    /// `direction` stays unnormalized so `t` matches the incoming ray.
    private static func slabDistance(origin: SIMD3<Float>,
                                     direction: SIMD3<Float>,
                                     minimum: SIMD3<Float>,
                                     maximum: SIMD3<Float>) -> Float? {
        var tMin: Float = 0
        var tMax: Float = .greatestFiniteMagnitude
        let origins = [origin.x, origin.y, origin.z]
        let directions = [direction.x, direction.y, direction.z]
        let minima = [minimum.x, minimum.y, minimum.z]
        let maxima = [maximum.x, maximum.y, maximum.z]
        for axis in 0..<3 {
            if abs(directions[axis]) < 0.0000001 {
                if origins[axis] < minima[axis] || origins[axis] > maxima[axis] {
                    return nil
                }
                continue
            }
            var enter = (minima[axis] - origins[axis]) / directions[axis]
            var exit = (maxima[axis] - origins[axis]) / directions[axis]
            if enter > exit {
                swap(&enter, &exit)
            }
            tMin = max(tMin, enter)
            tMax = min(tMax, exit)
            if tMin > tMax {
                return nil
            }
        }
        guard tMax >= 0 else { return nil }
        return tMin >= 0 ? tMin : 0
    }
}

struct MeshEditResult {
    var mesh: EngineMeshData
    var faceTriangles: [Int]
}

enum MeshEditing {
    private static let maximumIndexCount = 240_000

    static func objDocument(_ items: [(name: String, mesh: EngineMeshData, model: simd_float4x4)]) -> String {
        var lines = ["# TRIOMESH"]
        var offset = 1
        for item in items {
            let name = item.name
                .replacingOccurrences(of: "\n", with: " ")
                .replacingOccurrences(of: "\r", with: " ")
            lines.append("o \(name)")
            let normalMatrix = normalTransform(item.model)
            for vertex in item.mesh.vertices {
                let world = item.model * SIMD4<Float>(vertex.x, vertex.y, vertex.z, 1)
                lines.append(String(format: "v %.6f %.6f %.6f", world.x, world.y, world.z))
            }
            for vertex in item.mesh.vertices {
                let normal = normalize(normalMatrix * SIMD3<Float>(vertex.nx, vertex.ny, vertex.nz))
                lines.append(String(format: "vn %.6f %.6f %.6f", normal.x, normal.y, normal.z))
            }
            var index = 0
            while index + 2 < item.mesh.indices.count {
                let a = Int(item.mesh.indices[index]) + offset
                let b = Int(item.mesh.indices[index + 1]) + offset
                let c = Int(item.mesh.indices[index + 2]) + offset
                lines.append("f \(a)//\(a) \(b)//\(b) \(c)//\(c)")
                index += 3
            }
            offset += item.mesh.vertices.count
        }
        return lines.joined(separator: "\n")
    }

    static func parseOBJ(_ text: String) -> EngineMeshData? {
        var positions: [SIMD3<Float>] = []
        var normals: [SIMD3<Float>] = []
        var vertices: [triomesh_vertex] = []
        var indices: [UInt32] = []
        var weld: [String: UInt32] = [:]
        var suppliedNormals = false

        func vertexIndex(position: Int, normal: Int?) -> UInt32? {
            guard position >= 0, position < positions.count else { return nil }
            let key = "\(position)/\(normal ?? -1)"
            if let existing = weld[key] { return existing }
            let point = positions[position]
            let direction: SIMD3<Float>
            if let normal, normal >= 0, normal < normals.count {
                direction = normals[normal]
                suppliedNormals = true
            } else {
                direction = SIMD3<Float>(0, 1, 0)
            }
            vertices.append(triomesh_vertex(
                x: point.x, y: point.y, z: point.z,
                nx: direction.x, ny: direction.y, nz: direction.z
            ))
            let index = UInt32(vertices.count - 1)
            weld[key] = index
            return index
        }

        for rawLine in text.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { continue }
            let parts = line.split(whereSeparator: \.isWhitespace).map(String.init)
            guard let head = parts.first else { continue }
            if head == "v", parts.count >= 4,
               let x = Float(parts[1]), let y = Float(parts[2]), let z = Float(parts[3]),
               x.isFinite, y.isFinite, z.isFinite {
                positions.append(SIMD3(x, y, z))
            } else if head == "vn", parts.count >= 4,
                      let x = Float(parts[1]), let y = Float(parts[2]), let z = Float(parts[3]),
                      x.isFinite, y.isFinite, z.isFinite {
                normals.append(normalize(SIMD3(x, y, z)))
            } else if head == "f", parts.count >= 4 {
                var face: [UInt32] = []
                for token in parts.dropFirst() {
                    let components = token.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
                    guard let rawPosition = Int(components[0]) else { return nil }
                    let position = rawPosition < 0 ? positions.count + rawPosition : rawPosition - 1
                    var normal: Int?
                    if components.count >= 3, let rawNormal = Int(components[2]) {
                        normal = rawNormal < 0 ? normals.count + rawNormal : rawNormal - 1
                    }
                    guard let index = vertexIndex(position: position, normal: normal) else { return nil }
                    face.append(index)
                }
                guard face.count >= 3 else { continue }
                if face.count == 3 {
                    indices.append(contentsOf: face)
                } else {
                    for corner in 1..<(face.count - 1) {
                        indices.append(contentsOf: [face[0], face[corner], face[corner + 1]])
                    }
                }
            }
        }
        guard indices.count >= 3, indices.count.isMultiple(of: 3), indices.count <= maximumIndexCount else { return nil }
        if !suppliedNormals {
            recomputeNormals(&vertices, indices: indices)
        }
        return EngineMeshData(vertices: vertices, indices: indices)
    }

    static func materialCSV(_ objects: [SceneObject]) -> String {
        var lines = ["name,red,green,blue,roughness,metallic,kind"]
        for object in objects {
            lines.append([
                csvField(object.name),
                decimal(object.material.red),
                decimal(object.material.green),
                decimal(object.material.blue),
                decimal(object.material.roughness),
                decimal(object.material.metallic),
                object.kind.rawValue
            ].joined(separator: ","))
        }
        return lines.joined(separator: "\n")
    }

    static func closestTriangle(mesh: EngineMeshData, model: simd_float4x4, ray: ViewportRay) -> (triangle: Int, distance: Float)? {
        let determinant = simd_determinant(model)
        guard determinant.isFinite, abs(determinant) > 0.0000001 else { return nil }
        let inverse = simd_inverse(model)
        let origin4 = inverse * SIMD4<Float>(ray.origin, 1)
        let direction4 = inverse * SIMD4<Float>(ray.direction, 0)
        guard origin4.x.isFinite, direction4.x.isFinite else { return nil }
        let origin = SIMD3<Float>(origin4.x, origin4.y, origin4.z)
        let direction = SIMD3<Float>(direction4.x, direction4.y, direction4.z)
        var closest: (triangle: Int, distance: Float)?
        let triangleCount = mesh.indices.count / 3
        for triangle in 0..<triangleCount {
            let a = position(mesh, mesh.indices[triangle * 3])
            let b = position(mesh, mesh.indices[triangle * 3 + 1])
            let c = position(mesh, mesh.indices[triangle * 3 + 2])
            guard let distance = rayTriangle(origin: origin, direction: direction, a: a, b: b, c: c), distance > 0.0001 else {
                continue
            }
            if closest == nil || distance < closest!.distance {
                closest = (triangle, distance)
            }
        }
        return closest
    }

    static func closestVertex(mesh: EngineMeshData, model: simd_float4x4, ray: ViewportRay) -> (index: Int, distance: Float)? {
        var closest: (index: Int, distance: Float, radial: Float)?
        for index in mesh.vertices.indices {
            let vertex = mesh.vertices[index]
            let world = model * SIMD4<Float>(vertex.x, vertex.y, vertex.z, 1)
            let point = SIMD3<Float>(world.x, world.y, world.z)
            let along = simd_dot(point - ray.origin, ray.direction)
            guard along > 0.02 else { continue }
            let radial = simd_length(point - (ray.origin + ray.direction * along))
            guard radial < max(0.08, along * 0.03) else { continue }
            if closest == nil || radial < closest!.radial {
                closest = (index, along, radial)
            }
        }
        return closest.map { (index: $0.index, distance: $0.distance) }
    }

    static func closestEdge(mesh: EngineMeshData, model: simd_float4x4, ray: ViewportRay) -> (start: Int, end: Int, distance: Float)? {
        var closest: (start: Int, end: Int, distance: Float, radial: Float)?
        let triangleCount = mesh.indices.count / 3
        var seen = Set<UInt64>()
        for triangle in 0..<triangleCount {
            let corners = [mesh.indices[triangle * 3], mesh.indices[triangle * 3 + 1], mesh.indices[triangle * 3 + 2]]
            for edge in 0..<3 {
                let start = Int(corners[edge])
                let end = Int(corners[(edge + 1) % 3])
                let key = (UInt64(min(start, end)) << 32) | UInt64(max(start, end))
                guard seen.insert(key).inserted else { continue }
                let a4 = model * SIMD4<Float>(mesh.vertices[start].x, mesh.vertices[start].y, mesh.vertices[start].z, 1)
                let b4 = model * SIMD4<Float>(mesh.vertices[end].x, mesh.vertices[end].y, mesh.vertices[end].z, 1)
                guard let hit = raySegment(ray, SIMD3(a4.x, a4.y, a4.z), SIMD3(b4.x, b4.y, b4.z)) else { continue }
                if closest == nil || hit.radial < closest!.radial {
                    closest = (start, end, hit.distance, hit.radial)
                }
            }
        }
        return closest.map { (start: $0.start, end: $0.end, distance: $0.distance) }
    }

    private static func raySegment(_ ray: ViewportRay, _ a: SIMD3<Float>, _ b: SIMD3<Float>) -> (distance: Float, radial: Float)? {
        let segment = b - a
        let lengthSquared = simd_dot(segment, segment)
        guard lengthSquared > 0.0000001 else { return nil }
        let originOffset = ray.origin - a
        let bDot = simd_dot(ray.direction, segment)
        let cDot = simd_dot(segment, segment)
        let dDot = simd_dot(ray.direction, originOffset)
        let eDot = simd_dot(segment, originOffset)
        let denominator = cDot - bDot * bDot
        var segmentT: Float
        if abs(denominator) < 0.0000001 {
            segmentT = eDot / cDot
        } else {
            segmentT = (eDot - bDot * dDot) / denominator
        }
        segmentT = min(max(segmentT, 0), 1)
        let point = a + segment * segmentT
        let along = simd_dot(ray.direction, point - ray.origin)
        guard along > 0.02 else { return nil }
        let radial = simd_length(point - (ray.origin + ray.direction * along))
        guard radial < max(0.08, along * 0.035) else { return nil }
        return (along, radial)
    }

    static func faceGroup(mesh: EngineMeshData, triangle: Int) -> [Int] {
        let triangleCount = mesh.indices.count / 3
        guard triangle >= 0, triangle < triangleCount, let seedNormal = triangleNormal(mesh, triangle) else { return [] }
        var group: [Int] = []
        var visited = Set<Int>()
        var queue = [triangle]
        while let current = queue.popLast() {
            guard visited.insert(current).inserted else { continue }
            group.append(current)
            let currentPositions = trianglePositions(mesh, current)
            for other in 0..<triangleCount where !visited.contains(other) {
                guard let normal = triangleNormal(mesh, other), simd_dot(normal, seedNormal) > 0.98 else { continue }
                if sharesPosition(currentPositions, trianglePositions(mesh, other)) {
                    queue.append(other)
                }
            }
        }
        return group.sorted()
    }

    static func extrude(_ mesh: EngineMeshData, triangles: [Int], distance: Float) -> MeshEditResult? {
        guard distance.isFinite, abs(distance) > 0.00001, let normal = groupNormal(mesh, triangles) else { return nil }
        return splitFace(mesh, triangles: triangles) { position in
            position + normal * distance
        }
    }

    static func inset(_ mesh: EngineMeshData, triangles: [Int], amount: Float) -> MeshEditResult? {
        guard amount.isFinite, amount > 0.0001, amount < 0.95 else { return nil }
        let unique = uniqueCorners(mesh, triangles)
        guard unique.count >= 3 else { return nil }
        let centroid = unique.reduce(SIMD3<Float>(repeating: 0)) { partial, index in
            partial + position(mesh, index)
        } / Float(unique.count)
        return splitFace(mesh, triangles: triangles) { position in
            centroid + (position - centroid) * (1 - amount)
        }
    }

    static func bevel(_ mesh: EngineMeshData, triangles: [Int], amount: Float) -> MeshEditResult? {
        guard let inset = inset(mesh, triangles: triangles, amount: min(max(amount, 0.05), 0.75)) else { return nil }
        return extrude(inset.mesh, triangles: inset.faceTriangles, distance: amount)
    }

    static func subdivide(_ mesh: EngineMeshData) -> EngineMeshData? {
        let triangleCount = mesh.indices.count / 3
        guard triangleCount > 0, triangleCount * 4 * 3 <= maximumIndexCount else { return nil }
        var vertices = mesh.vertices
        var midpoint: [UInt64: UInt32] = [:]

        func middle(_ first: UInt32, _ second: UInt32) -> UInt32 {
            let key = edgeKey(first, second)
            if let existing = midpoint[key] { return existing }
            let a = vertices[Int(first)]
            let b = vertices[Int(second)]
            let point = SIMD3<Float>(a.x + b.x, a.y + b.y, a.z + b.z) * 0.5
            let direction = normalize(SIMD3<Float>(a.nx + b.nx, a.ny + b.ny, a.nz + b.nz))
            vertices.append(triomesh_vertex(x: point.x, y: point.y, z: point.z, nx: direction.x, ny: direction.y, nz: direction.z))
            let index = UInt32(vertices.count - 1)
            midpoint[key] = index
            return index
        }

        var indices: [UInt32] = []
        indices.reserveCapacity(mesh.indices.count * 4)
        var triangle = 0
        while triangle + 2 < mesh.indices.count {
            let a = mesh.indices[triangle]
            let b = mesh.indices[triangle + 1]
            let c = mesh.indices[triangle + 2]
            let ab = middle(a, b)
            let bc = middle(b, c)
            let ca = middle(c, a)
            indices.append(contentsOf: [a, ab, ca, ab, b, bc, ca, bc, c, ab, bc, ca])
            triangle += 3
        }
        return EngineMeshData(vertices: vertices, indices: indices)
    }

    private static func splitFace(_ mesh: EngineMeshData,
                                  triangles: [Int],
                                  relocate: (SIMD3<Float>) -> SIMD3<Float>) -> MeshEditResult? {
        let selected = Array(Set(triangles.filter { $0 >= 0 && ($0 + 1) * 3 <= mesh.indices.count })).sorted()
        guard !selected.isEmpty, mesh.indices.count + selected.count * 12 <= maximumIndexCount,
              let normal = groupNormal(mesh, selected) else { return nil }
        var vertices = mesh.vertices
        var indices = mesh.indices
        var remap: [UInt32: UInt32] = [:]
        for triangle in selected {
            for corner in 0..<3 {
                let index = indices[triangle * 3 + corner]
                if remap[index] != nil { continue }
                let point = relocate(position(mesh, index))
                guard point.x.isFinite else { return nil }
                vertices.append(triomesh_vertex(x: point.x, y: point.y, z: point.z, nx: normal.x, ny: normal.y, nz: normal.z))
                remap[index] = UInt32(vertices.count - 1)
            }
        }

        var edgeUses: [UInt64: Int] = [:]
        var directed: [UInt64: (UInt32, UInt32)] = [:]
        for triangle in selected {
            let corners = [indices[triangle * 3], indices[triangle * 3 + 1], indices[triangle * 3 + 2]]
            for edge in 0..<3 {
                let start = corners[edge]
                let end = corners[(edge + 1) % 3]
                let key = edgeKey(start, end)
                edgeUses[key, default: 0] += 1
                if directed[key] == nil { directed[key] = (start, end) }
            }
        }
        for (key, count) in edgeUses where count == 1 {
            guard let (start, end) = directed[key], let newStart = remap[start], let newEnd = remap[end] else { continue }
            indices.append(contentsOf: [start, end, newEnd, start, newEnd, newStart])
        }
        for triangle in selected {
            for corner in 0..<3 {
                let source = indices[triangle * 3 + corner]
                guard let replacement = remap[source] else { return nil }
                indices[triangle * 3 + corner] = replacement
            }
        }
        return MeshEditResult(mesh: EngineMeshData(vertices: vertices, indices: indices), faceTriangles: selected)
    }

    private static func uniqueCorners(_ mesh: EngineMeshData, _ triangles: [Int]) -> [UInt32] {
        var seen = Set<UInt32>()
        var corners: [UInt32] = []
        for triangle in triangles where triangle >= 0 && (triangle + 1) * 3 <= mesh.indices.count {
            for corner in 0..<3 {
                let index = mesh.indices[triangle * 3 + corner]
                if seen.insert(index).inserted { corners.append(index) }
            }
        }
        return corners
    }

    private static func groupNormal(_ mesh: EngineMeshData, _ triangles: [Int]) -> SIMD3<Float>? {
        var accumulated = SIMD3<Float>(repeating: 0)
        for triangle in triangles {
            guard let normal = triangleNormal(mesh, triangle) else { continue }
            accumulated += normal
        }
        return normalize(accumulated)
    }

    private static func triangleNormal(_ mesh: EngineMeshData, _ triangle: Int) -> SIMD3<Float>? {
        guard triangle >= 0, (triangle + 1) * 3 <= mesh.indices.count else { return nil }
        let a = position(mesh, mesh.indices[triangle * 3])
        let b = position(mesh, mesh.indices[triangle * 3 + 1])
        let c = position(mesh, mesh.indices[triangle * 3 + 2])
        return normalize(simd_cross(b - a, c - a))
    }

    private static func trianglePositions(_ mesh: EngineMeshData, _ triangle: Int) -> [SIMD3<Float>] {
        (0..<3).map { corner in
            let quantized = position(mesh, mesh.indices[triangle * 3 + corner]) * 10000
            return SIMD3(quantized.x.rounded(), quantized.y.rounded(), quantized.z.rounded())
        }
    }

    private static func sharesPosition(_ lhs: [SIMD3<Float>], _ rhs: [SIMD3<Float>]) -> Bool {
        for left in lhs where rhs.contains(where: { $0 == left }) { return true }
        return false
    }

    private static func position(_ mesh: EngineMeshData, _ index: UInt32) -> SIMD3<Float> {
        let vertex = mesh.vertices[Int(index)]
        return SIMD3(vertex.x, vertex.y, vertex.z)
    }

    private static func edgeKey(_ first: UInt32, _ second: UInt32) -> UInt64 {
        let low = UInt64(min(first, second))
        let high = UInt64(max(first, second))
        return (low << 32) | high
    }

    private static func rayTriangle(origin: SIMD3<Float>,
                                    direction: SIMD3<Float>,
                                    a: SIMD3<Float>,
                                    b: SIMD3<Float>,
                                    c: SIMD3<Float>) -> Float? {
        let edge1 = b - a
        let edge2 = c - a
        let p = simd_cross(direction, edge2)
        let determinant = simd_dot(edge1, p)
        if abs(determinant) < 0.0000001 { return nil }
        let inverse = 1 / determinant
        let offset = origin - a
        let u = simd_dot(offset, p) * inverse
        if u < 0 || u > 1 { return nil }
        let q = simd_cross(offset, edge1)
        let v = simd_dot(direction, q) * inverse
        if v < 0 || u + v > 1 { return nil }
        let distance = simd_dot(edge2, q) * inverse
        return distance > 0 ? distance : nil
    }

    private static func recomputeNormals(_ vertices: inout [triomesh_vertex], indices: [UInt32]) {
        var accumulated = Array(repeating: SIMD3<Float>(repeating: 0), count: vertices.count)
        var triangle = 0
        while triangle + 2 < indices.count {
            let a = Int(indices[triangle])
            let b = Int(indices[triangle + 1])
            let c = Int(indices[triangle + 2])
            let normal = simd_cross(
                SIMD3(vertices[b].x - vertices[a].x, vertices[b].y - vertices[a].y, vertices[b].z - vertices[a].z),
                SIMD3(vertices[c].x - vertices[a].x, vertices[c].y - vertices[a].y, vertices[c].z - vertices[a].z)
            )
            accumulated[a] += normal
            accumulated[b] += normal
            accumulated[c] += normal
            triangle += 3
        }
        for index in vertices.indices {
            let direction = normalize(accumulated[index])
            vertices[index].nx = direction.x
            vertices[index].ny = direction.y
            vertices[index].nz = direction.z
        }
    }

    private static func normalTransform(_ model: simd_float4x4) -> simd_float3x3 {
        let linear = simd_float3x3(columns: (
            SIMD3(model.columns.0.x, model.columns.0.y, model.columns.0.z),
            SIMD3(model.columns.1.x, model.columns.1.y, model.columns.1.z),
            SIMD3(model.columns.2.x, model.columns.2.y, model.columns.2.z)
        ))
        let determinant = simd_determinant(linear)
        guard determinant.isFinite, abs(determinant) > 0.0000001 else { return matrix_identity_float3x3 }
        return simd_transpose(simd_inverse(linear))
    }

    private static func normalize(_ value: SIMD3<Float>) -> SIMD3<Float> {
        let length = simd_length(value)
        guard length > 0.000001, length.isFinite else { return SIMD3(0, 1, 0) }
        return value / length
    }

    private static func csvField(_ value: String) -> String {
        guard value.contains(",") || value.contains("\"") || value.contains("\n") else { return value }
        return "\"\(value.replacingOccurrences(of: "\"", with: "\"\""))\""
    }

    private static func decimal(_ value: Float) -> String {
        String(format: "%.4f", value)
    }
}

/// Thread-safe orbit camera shared between gesture handling on the main thread
/// and the render loop.
final class StudioCamera {
    private let lock = NSLock()
    private var azimuth: Float = 0.6
    private var elevation: Float = 0.35
    private var distance: Float = 9.5
    private var target = SIMD3<Float>(0, 0.2, 0)

    private let minimumElevation: Float = -1.35
    private let maximumElevation: Float = 1.35
    private let minimumDistance: Float = 2.5
    private let maximumDistance: Float = 60

    func orbit(dxPixels: Float, dyPixels: Float) {
        lock.lock()
        defer { lock.unlock() }
        azimuth -= dxPixels * 0.008
        elevation = min(maximumElevation, max(minimumElevation, elevation + dyPixels * 0.008))
    }

    func zoom(byScale scale: Float) {
        guard scale.isFinite, scale > 0 else { return }
        lock.lock()
        defer { lock.unlock() }
        distance = min(maximumDistance, max(minimumDistance, distance / scale))
    }

    func reset() {
        lock.lock()
        defer { lock.unlock() }
        azimuth = 0.6
        elevation = 0.35
        distance = 9.5
        target = SIMD3<Float>(0, 0.2, 0)
    }

    func frame(center: SIMD3<Float>, radius: Float) {
        guard center.x.isFinite, center.y.isFinite, center.z.isFinite,
              radius.isFinite, radius > 0 else { return }
        lock.lock()
        defer { lock.unlock() }
        target = center
        let needed = radius / tan(ViewportProjection.fieldOfViewRadians * 0.5)
        distance = min(maximumDistance, max(minimumDistance, needed * 1.35))
    }

    func state() -> (eye: SIMD3<Float>, viewMatrix: simd_float4x4) {
        lock.lock()
        defer { lock.unlock() }
        let eye = StudioMath.orbitEye(azimuth: azimuth, elevation: elevation, distance: distance, target: target)
        return (eye, StudioMath.lookAt(eye: eye, center: target, up: SIMD3<Float>(0, 1, 0)))
    }
}
