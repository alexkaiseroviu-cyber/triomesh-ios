import MetalKit
import SwiftUI
import simd

enum ViewportPalette {
    static let floor = SIMD4<Float>(62.0 / 255.0, 64.0 / 255.0, 68.0 / 255.0, 1)
    static let selection = SIMD4<Float>(231.0 / 255.0, 57.0 / 255.0, 94.0 / 255.0, 1)
    static let axisX = SIMD4<Float>(206.0 / 255.0, 116.0 / 255.0, 116.0 / 255.0, 1)
    static let axisY = SIMD4<Float>(116.0 / 255.0, 188.0 / 255.0, 102.0 / 255.0, 1)
    static let axisZ = SIMD4<Float>(70.0 / 255.0, 120.0 / 255.0, 183.0 / 255.0, 1)
    static let activeTransform = SIMD4<Float>(214.0 / 255.0, 220.0 / 255.0, 228.0 / 255.0, 1)
    static let measurement = SIMD4<Float>(67.0 / 255.0, 130.0 / 255.0, 235.0 / 255.0, 1)
}

/// Render-side description of one scene object.
/// `mesh` holds engine-generated geometry copied out of a validated C ABI snapshot.
struct RenderObjectState: Identifiable {
    let id: UUID
    var modelMatrix: simd_float4x4
    var kind: PrimitiveKind
    var color: SIMD4<Float>
    var surface: SIMD4<Float>
    var mesh: EngineMeshData
    var highlightIndices: [UInt32]
    var highlightLines: [UInt32]
}

/// Layout mirror of `ViewportUniforms` in Shaders.metal.
struct ViewportUniforms {
    var modelMatrix: simd_float4x4
    var viewProjectionMatrix: simd_float4x4
    var cameraPosition: SIMD4<Float>
    var baseColor: SIMD4<Float>
    var selection: SIMD4<Float>
    var light: SIMD4<Float>
    var surface: SIMD4<Float>
}

/// Immutable GPU mesh built from engine snapshot data. Shared between objects
/// of the same primitive kind.
final class RenderMesh {
    let vertexBuffer: MTLBuffer
    let indexBuffer: MTLBuffer
    let indexCount: Int
    let edgeIndexBuffer: MTLBuffer?
    let edgeIndexCount: Int

    init?(device: MTLDevice, mesh: EngineMeshData, buildEdges: Bool = false) {
        let vertexByteCount = mesh.vertices.count * MemoryLayout<triomesh_vertex>.stride
        let indexByteCount = mesh.indices.count * MemoryLayout<UInt32>.stride
        guard vertexByteCount > 0,
              indexByteCount > 0,
              let vertexBuffer = device.makeBuffer(bytes: mesh.vertices, length: vertexByteCount),
              let indexBuffer = device.makeBuffer(bytes: mesh.indices, length: indexByteCount) else {
            return nil
        }

        self.vertexBuffer = vertexBuffer
        self.indexBuffer = indexBuffer
        self.indexCount = mesh.indices.count

        if buildEdges, mesh.indices.count >= 3 {
            var uniqueEdges = Set<UInt64>()
            var edgeIndices: [UInt32] = []
            edgeIndices.reserveCapacity(mesh.indices.count * 2)

            func appendEdge(_ first: UInt32, _ second: UInt32) {
                guard first < UInt32(mesh.vertices.count),
                      second < UInt32(mesh.vertices.count),
                      first != second else { return }
                let low = min(first, second)
                let high = max(first, second)
                let key = (UInt64(low) << 32) | UInt64(high)
                if uniqueEdges.insert(key).inserted {
                    edgeIndices.append(low)
                    edgeIndices.append(high)
                }
            }

            for triangle in stride(from: 0, to: mesh.indices.count - 2, by: 3) {
                let a = mesh.indices[triangle]
                let b = mesh.indices[triangle + 1]
                let c = mesh.indices[triangle + 2]
                appendEdge(a, b)
                appendEdge(b, c)
                appendEdge(c, a)
            }

            if !edgeIndices.isEmpty {
                let edgeByteCount = edgeIndices.count * MemoryLayout<UInt32>.stride
                let edgeBuffer = device.makeBuffer(bytes: edgeIndices, length: edgeByteCount)
                self.edgeIndexBuffer = edgeBuffer
                self.edgeIndexCount = edgeBuffer == nil ? 0 : edgeIndices.count
            } else {
                self.edgeIndexBuffer = nil
                self.edgeIndexCount = 0
            }
        } else {
            self.edgeIndexBuffer = nil
            self.edgeIndexCount = 0
        }
    }
}

private struct DrawItem {
    var modelMatrix: simd_float4x4
    var baseColor: SIMD4<Float>
    var isSelected: Bool
    var surface: SIMD4<Float>
    var mesh: RenderMesh
    var highlightBuffer: MTLBuffer?
    var highlightCount: Int
    var lineBuffer: MTLBuffer?
    var lineCount: Int
}

/// MetalKit renderer. Owns the GPU pipeline; consumes engine-generated mesh
/// snapshots. Draw work runs on the MTKView render callback; scene updates are
/// swapped in atomically under a lock.
final class ViewportRenderer: NSObject, MTKViewDelegate {
    private let camera: StudioCamera
    private let device: MTLDevice
    private let commandQueue: MTLCommandQueue
    private let pipelineState: MTLRenderPipelineState
    private let gridPipelineState: MTLRenderPipelineState
    private let depthState: MTLDepthStencilState
    private let outlineDepthState: MTLDepthStencilState
    private let lock = NSLock()
    private var drawItems: [DrawItem] = []
    private var meshCache: [String: RenderMesh] = [:]
    private var gridMesh: RenderMesh?
    private var viewport = ViewportSettings.studio

    init?(device: MTLDevice, colorPixelFormat: MTLPixelFormat, camera: StudioCamera) {
        guard let commandQueue = device.makeCommandQueue(),
              let library = device.makeDefaultLibrary(),
              let pipelineState = Self.makePipeline(device: device, library: library, pixelFormat: colorPixelFormat, blending: false),
              let gridPipelineState = Self.makePipeline(device: device, library: library, pixelFormat: colorPixelFormat, blending: true) else {
            return nil
        }
        self.device = device
        self.commandQueue = commandQueue
        self.camera = camera
        self.pipelineState = pipelineState
        self.gridPipelineState = gridPipelineState

        let depthDescriptor = MTLDepthStencilDescriptor()
        depthDescriptor.depthCompareFunction = .less
        depthDescriptor.isDepthWriteEnabled = true
        guard let depthState = device.makeDepthStencilState(descriptor: depthDescriptor) else {
            return nil
        }
        self.depthState = depthState

        let outlineDepthDescriptor = MTLDepthStencilDescriptor()
        outlineDepthDescriptor.depthCompareFunction = .lessEqual
        outlineDepthDescriptor.isDepthWriteEnabled = false
        guard let outlineDepthState = device.makeDepthStencilState(descriptor: outlineDepthDescriptor) else {
            return nil
        }
        self.outlineDepthState = outlineDepthState

        super.init()
        gridMesh = Self.makeGridMesh(device: device)
    }

    private static func makePipeline(device: MTLDevice,
                                     library: MTLLibrary,
                                     pixelFormat: MTLPixelFormat,
                                     blending: Bool) -> MTLRenderPipelineState? {
        guard let vertexFunction = library.makeFunction(name: "triomesh_vertex_main"),
              let fragmentFunction = library.makeFunction(name: "triomesh_fragment_main") else {
            return nil
        }
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = vertexFunction
        descriptor.fragmentFunction = fragmentFunction
        descriptor.colorAttachments[0]?.pixelFormat = pixelFormat
        descriptor.colorAttachments[0]?.isBlendingEnabled = blending
        if blending {
            descriptor.colorAttachments[0]?.sourceRGBBlendFactor = .sourceAlpha
            descriptor.colorAttachments[0]?.destinationRGBBlendFactor = .oneMinusSourceAlpha
            descriptor.colorAttachments[0]?.sourceAlphaBlendFactor = .sourceAlpha
            descriptor.colorAttachments[0]?.destinationAlphaBlendFactor = .oneMinusSourceAlpha
        }
        descriptor.depthAttachmentPixelFormat = .depth32Float
        return try? device.makeRenderPipelineState(descriptor: descriptor)
    }

    private static func makeGridMesh(device: MTLDevice) -> RenderMesh? {
        var vertices: [triomesh_vertex] = []
        var indices: [UInt32] = []
        let extent: Float = 10
        let step: Float = 1

        func appendLine(_ start: SIMD3<Float>, _ end: SIMD3<Float>) {
            let base = UInt32(vertices.count)
            vertices.append(contentsOf: [
                triomesh_vertex(x: start.x, y: start.y, z: start.z, nx: 0, ny: 1, nz: 0),
                triomesh_vertex(x: end.x, y: end.y, z: end.z, nx: 0, ny: 1, nz: 0)
            ])
            indices.append(contentsOf: [base, base + 1])
        }

        var value: Float = -extent
        while value <= extent {
            appendLine(SIMD3(value, 0, -extent), SIMD3(value, 0, extent))
            appendLine(SIMD3(-extent, 0, value), SIMD3(extent, 0, value))
            value += step
        }
        return RenderMesh(device: device, mesh: EngineMeshData(vertices: vertices, indices: indices))
    }

    func cameraState() -> (eye: SIMD3<Float>, viewMatrix: simd_float4x4) {
        camera.state()
    }

    func orbit(dxPixels: Float, dyPixels: Float) {
        camera.orbit(dxPixels: dxPixels, dyPixels: dyPixels)
    }

    func zoom(byScale scale: Float) {
        camera.zoom(byScale: scale)
    }

    func resetCamera() {
        camera.reset()
    }

    /// Replaces the drawable scene. Called from the main thread; buffers already
    /// built for a primitive kind are reused.
    func updateScene(_ objects: [RenderObjectState], selectedID: UUID?, viewport: ViewportSettings) {
        var items: [DrawItem] = []
        items.reserveCapacity(objects.count)
        var usedSignatures: Set<String> = []
        usedSignatures.reserveCapacity(objects.count)

        lock.lock()
        for object in objects {
            let signature = meshSignature(object)
            usedSignatures.insert(signature)
            let mesh: RenderMesh
            if let cached = meshCache[signature] {
                mesh = cached
            } else if let built = RenderMesh(device: device, mesh: object.mesh, buildEdges: true) {
                meshCache[signature] = built
                mesh = built
            } else {
                continue
            }
            var highlightBuffer: MTLBuffer?
            var highlightCount = 0
            if !object.highlightIndices.isEmpty {
                highlightCount = object.highlightIndices.count
                highlightBuffer = device.makeBuffer(
                    bytes: object.highlightIndices,
                    length: highlightCount * MemoryLayout<UInt32>.stride
                )
            }
            var lineBuffer: MTLBuffer?
            var lineCount = 0
            if object.highlightLines.count >= 2 {
                lineCount = object.highlightLines.count
                lineBuffer = device.makeBuffer(
                    bytes: object.highlightLines,
                    length: lineCount * MemoryLayout<UInt32>.stride
                )
            }
            items.append(DrawItem(
                modelMatrix: object.modelMatrix,
                baseColor: object.color,
                isSelected: object.id == selectedID,
                surface: object.surface,
                mesh: mesh,
                highlightBuffer: highlightBuffer,
                highlightCount: highlightCount,
                lineBuffer: lineBuffer,
                lineCount: lineCount
            ))
        }
        meshCache = meshCache.filter { usedSignatures.contains($0.key) }
        drawItems = items
        self.viewport = viewport
        lock.unlock()
    }

    private func meshSignature(_ object: RenderObjectState) -> String {
        var hash: UInt64 = 14695981039346656037
        let fnvPrime: UInt64 = 1099511628211
        @inline(__always) func mix(_ word: UInt32) {
            hash ^= UInt64(word)
            hash &*= fnvPrime
        }
        for index in object.mesh.indices {
            mix(index)
        }
        for vertex in object.mesh.vertices {
            mix(vertex.x.bitPattern)
            mix(vertex.y.bitPattern)
            mix(vertex.z.bitPattern)
            mix(vertex.nx.bitPattern)
            mix(vertex.ny.bitPattern)
            mix(vertex.nz.bitPattern)
        }
        return "\(object.id.uuidString)-\(object.mesh.vertices.count)-\(object.mesh.indices.count)-\(hash)"
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    func draw(in view: MTKView) {
        guard view.drawableSize.width > 0 && view.drawableSize.height > 0,
              let drawable = view.currentDrawable,
              let renderPassDescriptor = view.currentRenderPassDescriptor,
              let commandBuffer = commandQueue.makeCommandBuffer(),
              let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: renderPassDescriptor) else {
            return
        }
        defer {
            encoder.endEncoding()
            commandBuffer.present(drawable)
            commandBuffer.commit()
        }

        lock.lock()
        let items = drawItems
        let grid = gridMesh
        let settings = viewport
        lock.unlock()

        let drawableSize = view.drawableSize
        let aspect = drawableSize.height > 0 ? Float(drawableSize.width / drawableSize.height) : 1
        let cameraState = camera.state()
        let projection = StudioMath.perspectiveProjection(
            fovYRadians: ViewportProjection.fieldOfViewRadians,
            aspect: aspect,
            nearZ: ViewportProjection.nearZ,
            farZ: ViewportProjection.farZ
        )
        let viewProjection = projection * cameraState.viewMatrix
        let cameraPosition = SIMD4<Float>(cameraState.eye.x, cameraState.eye.y, cameraState.eye.z, 1)
        let light = SIMD4<Float>(settings.ambient, settings.keyIntensity, 0, 0)

        encoder.setRenderPipelineState(gridPipelineState)
        encoder.setDepthStencilState(depthState)

        if let grid {
            var floor = settings.background.gridColor
            floor.w = settings.gridOpacity
            var uniforms = ViewportUniforms(
                modelMatrix: matrix_identity_float4x4,
                viewProjectionMatrix: viewProjection,
                cameraPosition: cameraPosition,
                baseColor: floor,
                selection: SIMD4<Float>(0, 0, 1, 0),
                light: light,
                surface: SIMD4<Float>(1, 0, 0, 0)
            )
            encoder.setVertexBuffer(grid.vertexBuffer, offset: 0, index: 0)
            encoder.setVertexBytes(&uniforms, length: MemoryLayout<ViewportUniforms>.stride, index: 2)
            encoder.setFragmentBytes(&uniforms, length: MemoryLayout<ViewportUniforms>.stride, index: 2)
            encoder.drawIndexedPrimitives(
                type: .line,
                indexCount: grid.indexCount,
                indexType: .uint32,
                indexBuffer: grid.indexBuffer,
                indexBufferOffset: 0
            )
        }

        encoder.setRenderPipelineState(pipelineState)

        for item in items {
            if settings.wireframe {
                if let edgeIndexBuffer = item.mesh.edgeIndexBuffer, item.mesh.edgeIndexCount > 0 {
                    var uniforms = ViewportUniforms(
                        modelMatrix: item.modelMatrix,
                        viewProjectionMatrix: viewProjection,
                        cameraPosition: cameraPosition,
                        baseColor: item.isSelected ? ViewportPalette.selection : item.baseColor,
                        selection: SIMD4<Float>(0, 0, 0, 1),
                        light: light,
                        surface: item.surface
                    )
                    encoder.setDepthStencilState(outlineDepthState)
                    encoder.setVertexBuffer(item.mesh.vertexBuffer, offset: 0, index: 0)
                    encoder.setVertexBytes(&uniforms, length: MemoryLayout<ViewportUniforms>.stride, index: 2)
                    encoder.setFragmentBytes(&uniforms, length: MemoryLayout<ViewportUniforms>.stride, index: 2)
                    encoder.drawIndexedPrimitives(
                        type: .line,
                        indexCount: item.mesh.edgeIndexCount,
                        indexType: .uint32,
                        indexBuffer: edgeIndexBuffer,
                        indexBufferOffset: 0
                    )
                }
            } else {
                var uniforms = ViewportUniforms(
                    modelMatrix: item.modelMatrix,
                    viewProjectionMatrix: viewProjection,
                    cameraPosition: cameraPosition,
                    baseColor: item.baseColor,
                    selection: SIMD4<Float>(item.isSelected ? 1 : 0, 0, 0, 0),
                    light: light,
                    surface: item.surface
                )
                encoder.setDepthStencilState(depthState)
                encoder.setVertexBuffer(item.mesh.vertexBuffer, offset: 0, index: 0)
                encoder.setVertexBytes(&uniforms, length: MemoryLayout<ViewportUniforms>.stride, index: 2)
                encoder.setFragmentBytes(&uniforms, length: MemoryLayout<ViewportUniforms>.stride, index: 2)
                encoder.drawIndexedPrimitives(
                    type: .triangle,
                    indexCount: item.mesh.indexCount,
                    indexType: .uint32,
                    indexBuffer: item.mesh.indexBuffer,
                    indexBufferOffset: 0
                )

                if item.isSelected,
                   let edgeIndexBuffer = item.mesh.edgeIndexBuffer,
                   item.mesh.edgeIndexCount > 0 {
                    var outlineUniforms = ViewportUniforms(
                        modelMatrix: item.modelMatrix,
                        viewProjectionMatrix: viewProjection,
                        cameraPosition: cameraPosition,
                        baseColor: ViewportPalette.selection,
                        selection: SIMD4<Float>(0, 0, 0, 1),
                        light: light,
                        surface: item.surface
                    )
                    encoder.setDepthStencilState(outlineDepthState)
                    encoder.setVertexBuffer(item.mesh.vertexBuffer, offset: 0, index: 0)
                    encoder.setVertexBytes(&outlineUniforms, length: MemoryLayout<ViewportUniforms>.stride, index: 2)
                    encoder.setFragmentBytes(&outlineUniforms, length: MemoryLayout<ViewportUniforms>.stride, index: 2)
                    encoder.drawIndexedPrimitives(
                        type: .line,
                        indexCount: item.mesh.edgeIndexCount,
                        indexType: .uint32,
                        indexBuffer: edgeIndexBuffer,
                        indexBufferOffset: 0
                    )
                }
            }

            if let highlightBuffer = item.highlightBuffer, item.highlightCount >= 3 {
                var highlightUniforms = ViewportUniforms(
                    modelMatrix: item.modelMatrix,
                    viewProjectionMatrix: viewProjection,
                    cameraPosition: cameraPosition,
                    baseColor: ViewportPalette.selection,
                    selection: SIMD4<Float>(0, 0, 0, 1),
                    light: light,
                    surface: item.surface
                )
                encoder.setDepthStencilState(outlineDepthState)
                encoder.setVertexBuffer(item.mesh.vertexBuffer, offset: 0, index: 0)
                encoder.setVertexBytes(&highlightUniforms, length: MemoryLayout<ViewportUniforms>.stride, index: 2)
                encoder.setFragmentBytes(&highlightUniforms, length: MemoryLayout<ViewportUniforms>.stride, index: 2)
                encoder.drawIndexedPrimitives(
                    type: .triangle,
                    indexCount: item.highlightCount,
                    indexType: .uint32,
                    indexBuffer: highlightBuffer,
                    indexBufferOffset: 0
                )
            }

            if let lineBuffer = item.lineBuffer, item.lineCount >= 2 {
                var lineUniforms = ViewportUniforms(
                    modelMatrix: item.modelMatrix,
                    viewProjectionMatrix: viewProjection,
                    cameraPosition: cameraPosition,
                    baseColor: ViewportPalette.selection,
                    selection: SIMD4<Float>(0, 0, 0, 1),
                    light: light,
                    surface: item.surface
                )
                encoder.setDepthStencilState(outlineDepthState)
                encoder.setVertexBuffer(item.mesh.vertexBuffer, offset: 0, index: 0)
                encoder.setVertexBytes(&lineUniforms, length: MemoryLayout<ViewportUniforms>.stride, index: 2)
                encoder.setFragmentBytes(&lineUniforms, length: MemoryLayout<ViewportUniforms>.stride, index: 2)
                encoder.drawIndexedPrimitives(
                    type: .line,
                    indexCount: item.lineCount,
                    indexType: .uint32,
                    indexBuffer: lineBuffer,
                    indexBufferOffset: 0
                )
            }
        }
    }
}

final class ViewportPanGesture: UIPanGestureRecognizer {
    private(set) var pressure: Float = 0.65
    private(set) var altitude: Float = .pi / 2

    private func update(_ touches: Set<UITouch>) {
        guard let touch = touches.first else { return }
        if touch.type == .pencil, touch.maximumPossibleForce > 0 {
            pressure = Float(touch.force / touch.maximumPossibleForce)
            altitude = Float(touch.altitudeAngle)
        } else {
            pressure = 0.65
            altitude = .pi / 2
        }
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        update(touches)
        super.touchesBegan(touches, with: event)
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        update(touches)
        super.touchesMoved(touches, with: event)
    }
}

final class ViewportCoordinator: NSObject, UIPencilInteractionDelegate {
    var renderer: ViewportRenderer?
    weak var workspace: WorkspaceScene?

    @MainActor
    @objc func handlePan(_ gesture: UIPanGestureRecognizer) {
        guard let renderer, let view = gesture.view else { return }
        let translation = gesture.translation(in: view)
        if let workspace, workspace.sculptEnabled, workspace.selectedObject != nil, let selectedView = view as? MTKView {
            if gesture.state == .began {
                workspace.beginContinuousEdit()
            }
            let size = selectedView.bounds.size
            if size.width > 0, size.height > 0 {
                let location = gesture.location(in: selectedView)
                let ndcX = Float((location.x / size.width) * 2 - 1)
                let ndcY = Float(1 - (location.y / size.height) * 2)
                let cameraState = renderer.cameraState()
                let aspect = Float(size.width / size.height)
                if let ray = ViewportPicking.viewportRay(
                    ndcX: ndcX,
                    ndcY: ndcY,
                    aspect: aspect,
                    eye: cameraState.eye,
                    viewMatrix: cameraState.viewMatrix
                ) {
                    let stroke = gesture as? ViewportPanGesture
                    workspace.sculptStroke(
                        rayOrigin: ray.origin,
                        rayDirection: ray.direction,
                        dx: Float(translation.x),
                        dy: Float(-translation.y),
                        pressure: stroke?.pressure ?? 0.65,
                        altitude: stroke?.altitude ?? .pi / 2
                    )
                }
            }
            if gesture.state == .ended || gesture.state == .cancelled {
                workspace.endContinuousEdit()
            }
        } else {
            renderer.orbit(dxPixels: Float(translation.x), dyPixels: Float(translation.y))
        }
        gesture.setTranslation(.zero, in: view)
        view.setNeedsDisplay()
    }

    @objc func handlePinch(_ gesture: UIPinchGestureRecognizer) {
        guard let renderer, let view = gesture.view else { return }
        renderer.zoom(byScale: Float(gesture.scale))
        gesture.scale = 1
        view.setNeedsDisplay()
    }

    @objc func handleDoubleTap(_ gesture: UITapGestureRecognizer) {
        guard let renderer, let view = gesture.view else { return }
        renderer.resetCamera()
        view.setNeedsDisplay()
    }

    @MainActor
    @objc func handleSingleTap(_ gesture: UITapGestureRecognizer) {
        guard let renderer, let view = gesture.view, let workspace else { return }
        let size = view.bounds.size
        guard size.width > 0, size.height > 0 else { return }
        let location = gesture.location(in: view)
        let ndcX = Float((location.x / size.width) * 2 - 1)
        let ndcY = Float(1 - (location.y / size.height) * 2)
        let cameraState = renderer.cameraState()
        guard let ray = ViewportPicking.viewportRay(
            ndcX: ndcX,
            ndcY: ndcY,
            aspect: Float(size.width / size.height),
            eye: cameraState.eye,
            viewMatrix: cameraState.viewMatrix
        ) else {
            return
        }
        workspace.pickObject(rayOrigin: ray.origin, rayDirection: ray.direction)
        view.setNeedsDisplay()
    }

    @MainActor
    @objc func handleScroll(_ gesture: UIPanGestureRecognizer) {
        guard let renderer, let view = gesture.view else { return }
        let translation = gesture.translation(in: view)
        let dy = Float(translation.y)
        let scale = exp(-dy * 0.005)
        let clampedScale = min(max(scale, 0.9), 1.1)
        renderer.zoom(byScale: clampedScale)
        gesture.setTranslation(.zero, in: view)
        view.setNeedsDisplay()
    }

    @MainActor
    func pencilInteractionDidTap(_ interaction: UIPencilInteraction) {
        guard let workspace else { return }
        workspace.setSculpt(!workspace.sculptEnabled)
        interaction.view?.setNeedsDisplay()
    }
}

/// SwiftUI bridge hosting the MetalKit viewport.
struct MetalViewportView: UIViewRepresentable {
    @ObservedObject var workspace: WorkspaceScene

    func makeCoordinator() -> ViewportCoordinator {
        let coordinator = ViewportCoordinator()
        coordinator.workspace = workspace
        return coordinator
    }

    func makeUIView(context: Context) -> MTKView {
        let view = MTKView(frame: .zero, device: MTLCreateSystemDefaultDevice())
        view.backgroundColor = .black
        view.clearColor = MTLClearColor(
            red: Double(workspace.viewport.background.clear.x),
            green: Double(workspace.viewport.background.clear.y),
            blue: Double(workspace.viewport.background.clear.z),
            alpha: 1
        )
        view.depthStencilPixelFormat = .depth32Float
        view.clearDepth = 1.0
        view.isPaused = true
        view.enableSetNeedsDisplay = true
        view.autoResizeDrawable = true

        view.isAccessibilityElement = true
        view.accessibilityIdentifier = "triomesh.viewport"
        view.accessibilityTraits = .allowsDirectInteraction
        view.accessibilityLabel = "3D Modeling Viewport"
        view.accessibilityHint = "Drag to orbit, pinch to zoom, double tap to reset view, tap to select."

        guard let device = view.device,
              let renderer = ViewportRenderer(
                  device: device,
                  colorPixelFormat: view.colorPixelFormat,
                  camera: workspace.camera
              ) else {
            return view
        }
        context.coordinator.renderer = renderer
        view.delegate = renderer

        let pan = ViewportPanGesture(target: context.coordinator, action: #selector(ViewportCoordinator.handlePan(_:)))
        view.addGestureRecognizer(pan)
        let pinch = UIPinchGestureRecognizer(target: context.coordinator, action: #selector(ViewportCoordinator.handlePinch(_:)))
        view.addGestureRecognizer(pinch)
        let doubleTap = UITapGestureRecognizer(target: context.coordinator, action: #selector(ViewportCoordinator.handleDoubleTap(_:)))
        doubleTap.numberOfTapsRequired = 2
        view.addGestureRecognizer(doubleTap)

        let singleTap = UITapGestureRecognizer(target: context.coordinator, action: #selector(ViewportCoordinator.handleSingleTap(_:)))
        singleTap.numberOfTapsRequired = 1
        singleTap.require(toFail: doubleTap)
        view.addGestureRecognizer(singleTap)

        let scrollPan = UIPanGestureRecognizer(target: context.coordinator, action: #selector(ViewportCoordinator.handleScroll(_:)))
        scrollPan.allowedScrollTypesMask = .all
        scrollPan.maximumNumberOfTouches = 0
        view.addGestureRecognizer(scrollPan)

        let pencilInteraction = UIPencilInteraction()
        pencilInteraction.delegate = context.coordinator
        view.addInteraction(pencilInteraction)

        renderer.updateScene(workspace.renderObjects, selectedID: workspace.selectedID, viewport: workspace.viewport)
        updateAccessibilityValue(for: view, workspace: workspace)
        view.setNeedsDisplay()
        return view
    }

    private func updateAccessibilityValue(for view: MTKView, workspace: WorkspaceScene) {
        let objectCount = workspace.renderObjects.count
        let selectedName = workspace.selectedObject?.name ?? "none"
        let targetTitle = workspace.selectionTarget.title
        let sculptMode = workspace.sculptEnabled ? "Sculpt" : "Orbit"
        view.accessibilityValue = "\(objectCount) objects, selected: \(selectedName), target: \(targetTitle), mode: \(sculptMode)"
    }

    func updateUIView(_ view: MTKView, context: Context) {
        guard let renderer = context.coordinator.renderer else { return }
        context.coordinator.workspace = workspace
        let clear = workspace.viewport.background.clear
        view.clearColor = MTLClearColor(red: Double(clear.x), green: Double(clear.y), blue: Double(clear.z), alpha: 1)
        renderer.updateScene(workspace.renderObjects, selectedID: workspace.selectedID, viewport: workspace.viewport)
        updateAccessibilityValue(for: view, workspace: workspace)
        view.setNeedsDisplay()
    }
}
