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

/// Thread-safe orbit camera shared between gesture handling on the main thread
/// and the render loop.
final class StudioCamera {
    private let lock = NSLock()
    private var azimuth: Float = 0.6
    private var elevation: Float = 0.35
    private var distance: Float = 9.5
    private let target = SIMD3<Float>(0, 0.2, 0)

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
    }

    func state() -> (eye: SIMD3<Float>, viewMatrix: simd_float4x4) {
        lock.lock()
        defer { lock.unlock() }
        let eye = StudioMath.orbitEye(azimuth: azimuth, elevation: elevation, distance: distance, target: target)
        return (eye, StudioMath.lookAt(eye: eye, center: target, up: SIMD3<Float>(0, 1, 0)))
    }
}
