import SwiftUI
import UIKit
import UniformTypeIdentifiers
import simd
import ModelIO
import ARKit
import SceneKit

private enum StudioPalette {
    // Graphite Studio — TRIOMESH's professional, restrained modeling UI.
    static let chromeTop = Color(hex: 0x191B1F)
    static let chromeBottom = Color(hex: 0x22262B)
    static let divider = Color(hex: 0x30353B)
    static let panel = Color(hex: 0x191B1F)
    static let input = Color(hex: 0x22262B)
    static let viewport = Color(hex: 0x111214)
    static let accent = Color(hex: 0x4C8DFF)
    static let hover = Color(hex: 0x70A5FF)
    static let pressed = Color(hex: 0x3269C7)
    static let textPrimary = Color(hex: 0xF4F5F7)
    static let textBody = Color(hex: 0xDDE1E5)
    static let textSecondary = Color(hex: 0xA6ADB7)
    static let disabled = Color(hex: 0x656B73)
    static let success = Color(hex: 0x45B881)
    static let warning = Color(hex: 0x9AA5B4)
    static let error = Color(hex: 0xE35D6A)
}

private extension Color {
    init(hex: UInt32) {
        self.init(
            red: Double((hex >> 16) & 0xFF) / 255.0,
            green: Double((hex >> 8) & 0xFF) / 255.0,
            blue: Double(hex & 0xFF) / 255.0
        )
    }
}
private extension UTType {
    static let triomeshProject = UTType(exportedAs: "com.triomesh.project", conformingTo: .json)
}

struct Vector3Value: Codable, Equatable {
    var x: Float
    var y: Float
    var z: Float

    static let zero = Vector3Value(x: 0, y: 0, z: 0)
    static let one = Vector3Value(x: 1, y: 1, z: 1)

    func value(at axis: Int) -> Float {
        switch axis {
        case 0: x
        case 1: y
        default: z
        }
    }

    mutating func set(_ value: Float, at axis: Int) {
        switch axis {
        case 0: x = value
        case 1: y = value
        default: z = value
        }
    }

    var isFinite: Bool {
        x.isFinite && y.isFinite && z.isFinite
    }
}

enum PrimitiveKind: String, CaseIterable, Codable, Identifiable {
    case box
    case sphere
    case cone

    var id: String { rawValue }

    var title: String {
        switch self {
        case .box: "Cube"
        case .sphere: "Sphere"
        case .cone: "Cone"
        }
    }

    var symbol: String {
        switch self {
        case .box: "cube"
        case .sphere: "circle"
        case .cone: "triangle"
        }
    }
}

struct ObjectMaterial: Codable, Equatable {
    var red: Float
    var green: Float
    var blue: Float
    var roughness: Float
    var metallic: Float

    static let titanium = ObjectMaterial(red: 210.0 / 255.0, green: 211.0 / 255.0, blue: 216.0 / 255.0, roughness: 0.45, metallic: 0)

    var isValid: Bool {
        [red, green, blue, roughness, metallic].allSatisfy { $0.isFinite && (0...1).contains($0) }
    }

    var color: SIMD4<Float> { SIMD4(red, green, blue, 1) }
    var surface: SIMD4<Float> { SIMD4(roughness, metallic, 0, 0) }
}

struct StoredMesh: Codable, Equatable {
    var xyzn: [Float]
    var indices: [UInt32]

    var isValid: Bool {
        xyzn.count >= 18 && xyzn.count.isMultiple(of: 6) && xyzn.count <= 1_800_000
            && xyzn.allSatisfy(\.isFinite)
            && indices.count >= 3 && indices.count.isMultiple(of: 3) && indices.count <= 240_000
            && indices.allSatisfy { Int($0) * 6 < xyzn.count }
    }

    init(_ mesh: EngineMeshData) {
        var packed: [Float] = []
        packed.reserveCapacity(mesh.vertices.count * 6)
        for vertex in mesh.vertices {
            packed.append(contentsOf: [vertex.x, vertex.y, vertex.z, vertex.nx, vertex.ny, vertex.nz])
        }
        xyzn = packed
        indices = mesh.indices
    }

    func engineMesh() -> EngineMeshData? {
        guard isValid else { return nil }
        var vertices: [triomesh_vertex] = []
        vertices.reserveCapacity(xyzn.count / 6)
        var offset = 0
        while offset + 5 < xyzn.count {
            vertices.append(triomesh_vertex(
                x: xyzn[offset], y: xyzn[offset + 1], z: xyzn[offset + 2],
                nx: xyzn[offset + 3], ny: xyzn[offset + 4], nz: xyzn[offset + 5]
            ))
            offset += 6
        }
        return EngineMeshData(vertices: vertices, indices: indices)
    }
}

struct SceneObject: Identifiable, Codable, Equatable {
    var id: UUID
    var name: String
    var kind: PrimitiveKind
    var position: Vector3Value
    var rotation: Vector3Value
    var scale: Vector3Value
    var material: ObjectMaterial
    var mesh: StoredMesh?

    init(
        id: UUID = UUID(),
        name: String,
        kind: PrimitiveKind,
        position: Vector3Value = .zero,
        rotation: Vector3Value = .zero,
        scale: Vector3Value = .one,
        material: ObjectMaterial = .titanium,
        mesh: StoredMesh? = nil
    ) {
        self.id = id
        self.name = name
        self.kind = kind
        self.position = position
        self.rotation = rotation
        self.scale = scale
        self.material = material
        self.mesh = mesh
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, kind, position, rotation, scale, material, mesh
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        kind = try container.decode(PrimitiveKind.self, forKey: .kind)
        position = try container.decode(Vector3Value.self, forKey: .position)
        rotation = try container.decode(Vector3Value.self, forKey: .rotation)
        scale = try container.decode(Vector3Value.self, forKey: .scale)
        material = try container.decodeIfPresent(ObjectMaterial.self, forKey: .material) ?? .titanium
        mesh = try container.decodeIfPresent(StoredMesh.self, forKey: .mesh)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(name, forKey: .name)
        try container.encode(kind, forKey: .kind)
        try container.encode(position, forKey: .position)
        try container.encode(rotation, forKey: .rotation)
        try container.encode(scale, forKey: .scale)
        try container.encode(material, forKey: .material)
        try container.encodeIfPresent(mesh, forKey: .mesh)
    }
}

enum LightingPreset: String, Codable, CaseIterable, Identifiable {
    case studio
    case soft
    case dramatic
    case flat

    var id: String { rawValue }

    var title: String {
        switch self {
        case .studio: "Studio"
        case .soft: "Soft"
        case .dramatic: "Dramatic"
        case .flat: "Flat"
        }
    }

    var ambient: Float {
        switch self {
        case .studio: 0.30
        case .soft: 0.55
        case .dramatic: 0.08
        case .flat: 1
        }
    }

    var key: Float {
        switch self {
        case .studio: 1
        case .soft: 0.45
        case .dramatic: 1.25
        case .flat: 0
        }
    }
}

enum ViewportBackground: String, Codable, CaseIterable, Identifiable {
    case ink
    case graphite
    case paper

    var id: String { rawValue }

    var title: String { rawValue.uppercased() }

    var clear: SIMD3<Float> {
        switch self {
        case .ink: SIMD3(0, 0, 0)
        case .graphite: SIMD3(0.11, 0.11, 0.12)
        case .paper: SIMD3(0.945, 0.925, 0.88)
        }
    }

    var gridColor: SIMD4<Float> {
        switch self {
        case .ink: ViewportPalette.floor
        case .graphite: SIMD4(0.35, 0.36, 0.38, 1)
        case .paper: SIMD4(0.22, 0.24, 0.27, 1)
        }
    }
}

enum SelectionTarget: String, CaseIterable, Identifiable {
    case object
    case face
    case edge
    case vertex

    var id: String { rawValue }

    var title: String {
        switch self {
        case .object: "OBJ"
        case .face: "FACE"
        case .edge: "EDGE"
        case .vertex: "VERT"
        }
    }
}

struct MeshEdge: Equatable {
    var start: Int
    var end: Int
}

struct CatalogEntry: Identifiable, Equatable {
    var id: String { url.path }
    var name: String
    var url: URL
}

struct StoredAsset: Codable {
    var name: String
    var kind: PrimitiveKind
    var material: ObjectMaterial
    var mesh: StoredMesh
}

enum MaterialChannel: String, CaseIterable, Identifiable {
    case red = "R"
    case green = "G"
    case blue = "B"
    case roughness = "ROUGH"
    case metallic = "METAL"

    var id: String { rawValue }
}

struct ViewportSettings: Codable, Equatable {
    static let opacityRange: ClosedRange<Float> = 0.08...1
    static let ambientRange: ClosedRange<Float> = 0...1
    static let keyRange: ClosedRange<Float> = 0...1.5

    var gridOpacity: Float
    var ambient: Float
    var keyIntensity: Float
    var preset: LightingPreset?
    var wireframe: Bool
    var background: ViewportBackground
    var snapEnabled: Bool

    static let studio = ViewportSettings(
        gridOpacity: 0.55,
        ambient: LightingPreset.studio.ambient,
        keyIntensity: LightingPreset.studio.key,
        preset: .studio,
        wireframe: false,
        background: .ink,
        snapEnabled: false
    )

    var isValid: Bool {
        gridOpacity.isFinite && Self.opacityRange.contains(gridOpacity)
            && ambient.isFinite && Self.ambientRange.contains(ambient)
            && keyIntensity.isFinite && Self.keyRange.contains(keyIntensity)
    }

    func applying(_ preset: LightingPreset) -> ViewportSettings {
        var copy = self
        copy.preset = preset
        copy.ambient = preset.ambient
        copy.keyIntensity = preset.key
        return copy
    }

    mutating func matchPreset() {
        preset = LightingPreset.allCases.first {
            abs($0.ambient - ambient) < 0.0001 && abs($0.key - keyIntensity) < 0.0001
        }
    }

    private enum CodingKeys: String, CodingKey {
        case gridOpacity, ambient, keyIntensity, preset, wireframe, background, snapEnabled
    }

    init(gridOpacity: Float, ambient: Float, keyIntensity: Float, preset: LightingPreset?, wireframe: Bool, background: ViewportBackground, snapEnabled: Bool) {
        self.gridOpacity = gridOpacity
        self.ambient = ambient
        self.keyIntensity = keyIntensity
        self.preset = preset
        self.wireframe = wireframe
        self.background = background
        self.snapEnabled = snapEnabled
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        gridOpacity = try container.decode(Float.self, forKey: .gridOpacity)
        ambient = try container.decode(Float.self, forKey: .ambient)
        keyIntensity = try container.decode(Float.self, forKey: .keyIntensity)
        preset = try container.decodeIfPresent(LightingPreset.self, forKey: .preset) ?? nil
        wireframe = try container.decode(Bool.self, forKey: .wireframe)
        background = try container.decodeIfPresent(ViewportBackground.self, forKey: .background) ?? .ink
        snapEnabled = try container.decodeIfPresent(Bool.self, forKey: .snapEnabled) ?? false
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(gridOpacity, forKey: .gridOpacity)
        try container.encode(ambient, forKey: .ambient)
        try container.encode(keyIntensity, forKey: .keyIntensity)
        try container.encodeIfPresent(preset, forKey: .preset)
        try container.encode(wireframe, forKey: .wireframe)
        try container.encode(background, forKey: .background)
        try container.encode(snapEnabled, forKey: .snapEnabled)
    }
}

struct ProjectMetadata: Codable {
    var selectedObjectID: UUID?
    var viewport: ViewportSettings?

    init(selectedObjectID: UUID?, viewport: ViewportSettings? = nil) {
        self.selectedObjectID = selectedObjectID
        self.viewport = viewport
    }

    private enum CodingKeys: String, CodingKey {
        case selectedObjectID
        case viewport
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        selectedObjectID = try container.decodeIfPresent(UUID.self, forKey: .selectedObjectID)
        viewport = try container.decodeIfPresent(ViewportSettings.self, forKey: .viewport)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodeIfPresent(selectedObjectID, forKey: .selectedObjectID)
        try container.encodeIfPresent(viewport, forKey: .viewport)
    }
}

struct ProjectScene: Codable {
    var objects: [SceneObject]
}

struct TriomeshProject: Codable {
    static let currentVersion = 1

    var format: String
    var version: Int
    var metadata: ProjectMetadata
    var scene: ProjectScene

    var objects: [SceneObject] {
        get { scene.objects }
        set { scene.objects = newValue }
    }

    var selectedObjectID: UUID? {
        get { metadata.selectedObjectID }
        set { metadata.selectedObjectID = newValue }
    }

    init(format: String, version: Int, objects: [SceneObject], selectedObjectID: UUID?, viewport: ViewportSettings? = nil) {
        self.format = format
        self.version = version
        self.metadata = ProjectMetadata(selectedObjectID: selectedObjectID, viewport: viewport)
        self.scene = ProjectScene(objects: objects)
    }

    static var empty: TriomeshProject {
        TriomeshProject(
            format: "triomesh-project",
            version: currentVersion,
            objects: [],
            selectedObjectID: nil
        )
    }

    func validated() throws -> TriomeshProject {
        guard format == "triomesh-project", version == Self.currentVersion else {
            throw ProjectError.unsupportedVersion
        }
        guard objects.count <= 10_000 else {
            throw ProjectError.tooManyObjects
        }

        var seen = Set<UUID>()
        for object in objects {
            guard seen.insert(object.id).inserted,
                  !object.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  object.name.count <= 128,
                  object.position.isFinite,
                  object.rotation.isFinite,
                  object.scale.isFinite,
                  object.scale.x > 0, object.scale.y > 0, object.scale.z > 0,
                  object.scale.x <= 100, object.scale.y <= 100, object.scale.z <= 100,
                  object.material.isValid,
                  object.mesh?.isValid ?? true else {
                throw ProjectError.invalidScene
            }
        }
        if let viewport = metadata.viewport, !viewport.isValid {
            throw ProjectError.invalidScene
        }
        return self
    }
}

enum ProjectError: LocalizedError {
    case unsupportedVersion
    case tooManyObjects
    case invalidScene
    case unreadableFile

    var errorDescription: String? {
        switch self {
        case .unsupportedVersion:
            "This project uses an unsupported TRIOMESH file version."
        case .tooManyObjects:
            "This project exceeds the supported object limit."
        case .invalidScene:
            "The project contains invalid object data."
        case .unreadableFile:
            "The selected file could not be read."
        }
    }
}

struct TriomeshProjectDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.triomeshProject, .json] }
    static var writableContentTypes: [UTType] { [.triomeshProject] }

    var project: TriomeshProject

    init(project: TriomeshProject) {
        self.project = project
    }

    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else {
            throw ProjectError.unreadableFile
        }
        project = try JSONDecoder().decode(TriomeshProject.self, from: data).validated()
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(project.validated())
        return FileWrapper(regularFileWithContents: data)
    }
}

enum TransformChannel: String, CaseIterable, Identifiable {
    case position = "POSITION"
    case rotation = "ROTATION"
    case scale = "SCALE"

    var id: String { rawValue }

    var range: ClosedRange<Double> {
        switch self {
        case .position: -10...10
        case .rotation: -180...180
        case .scale: 0.1...5
        }
    }

    var suffix: String {
        switch self {
        case .position: "m"
        case .rotation: "°"
        case .scale: "×"
        }
    }
}

@MainActor
final class WorkspaceScene: ObservableObject {
    let camera = StudioCamera()

    @Published private(set) var objects: [SceneObject] = []
    @Published private(set) var selectedID: UUID?
    @Published private(set) var canUndo = false
    @Published private(set) var canRedo = false
    @Published private(set) var lastSavedAt: Date?
    @Published private(set) var autosaveError: String?
    @Published private(set) var renderObjects: [RenderObjectState] = []
    @Published private(set) var cameraRevision = 0
    @Published private(set) var isEngineReady = false
    @Published private(set) var viewport = ViewportSettings.studio
    @Published private(set) var selectionTarget: SelectionTarget = .object
    @Published private(set) var selectedTriangles: [Int] = []
    @Published private(set) var selectedVertex: Int?
    @Published private(set) var selectedEdge: MeshEdge?
    @Published private(set) var sculptEnabled = false
    /// Contextual feedback for the last modeling operation (success/failure).
    @Published private(set) var statusMessage: String?

    private let engine = TriomeshEngine()
    private var engineObjectIDs: [UUID: UInt64] = [:]
    private var meshCache: [PrimitiveKind: EngineMeshData] = [:]
    private var nextObjectID = 1
    private var undoStack: [WorkspaceSnapshot] = []
    private var redoStack: [WorkspaceSnapshot] = []
    private var isContinuousEdit = false
    private var autosaveTask: Task<Void, Never>?

    private struct WorkspaceSnapshot {
        let objects: [SceneObject]
        let selectedID: UUID?
        let viewport: ViewportSettings
        let selectedTriangles: [Int]
        let selectedVertex: Int?
        let selectedEdge: MeshEdge?
    }

    private var autosaveURL: URL {
        let directory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("TRIOMESH", isDirectory: true)
        return directory.appendingPathComponent("Autosave.triomesh")
    }

    var selectedObject: SceneObject? {
        objects.first { $0.id == selectedID }
    }

    init() {
        isEngineReady = engine != nil
        if let project = loadAutosave() {
            apply(project, registerUndo: false)
        } else {
            addPrimitive(.box, registerUndo: false)
        }
    }

    private func enginePrimitive(for kind: PrimitiveKind) -> EnginePrimitive {
        EnginePrimitive(kind)
    }

    private func engineMesh(for kind: PrimitiveKind) -> EngineMeshData? {
        if let cached = meshCache[kind] {
            return cached
        }
        guard let engine,
              let mesh = engine.primitiveBuffers(enginePrimitive(for: kind)) else {
            return nil
        }
        meshCache[kind] = mesh
        return mesh
    }

    private func meshData(for object: SceneObject) -> EngineMeshData? {
        if let stored = object.mesh {
            return stored.engineMesh()
        }
        return engineMesh(for: object.kind)
    }

    private func modelMatrix(for object: SceneObject) -> simd_float4x4 {
        StudioMath.modelMatrix(
            position: SIMD3(object.position.x, object.position.y, object.position.z),
            rotationDegrees: SIMD3(object.rotation.x, object.rotation.y, object.rotation.z),
            scale: SIMD3(object.scale.x, object.scale.y, object.scale.z)
        )
    }

    private func syncEngineMirror() {
        guard let engine else { return }
        for (id, engineID) in engineObjectIDs where !objects.contains(where: { $0.id == id }) {
            engine.removeObject(engineID)
            engineObjectIDs.removeValue(forKey: id)
        }
        for object in objects {
            if let engineID = engineObjectIDs[object.id] {
                // Phase 3: the engine owns editable geometry. Push the
                // stored snapshot only when it diverged (import/undo/redo);
                // engine-side edits are pulled back by applyEngineEdit.
                if let stored = object.mesh, let mesh = stored.engineMesh(),
                   let current = engine.meshBuffers(objectID: engineID),
                   (current.vertices.count != mesh.vertices.count
                    || current.indices.count != mesh.indices.count
                    || current.vertices.first?.x != mesh.vertices.first?.x
                    || current.indices != mesh.indices) {
                    try? engine.setMesh(objectID: engineID, mesh: mesh)
                }
                continue
            }
            if let stored = object.mesh, let mesh = stored.engineMesh(),
               let engineID = try? engine.createMeshObject(name: object.name, mesh: mesh) {
                engineObjectIDs[object.id] = engineID
            } else if let engineID = engine.addPrimitive(enginePrimitive(for: object.kind), name: object.name) {
                engineObjectIDs[object.id] = engineID
            }
        }
    }

    /// Phase 3 transaction commit path: run an engine operation, pull the
    /// validated snapshot back into the stored project mesh, and report
    /// the outcome. On engine failure nothing changes and no undo entry
    /// is recorded. `registerUndo` is false inside continuous gestures
    /// (the gesture start already captured one snapshot).
    private func applyEngineEdit(objectIndex: Int, registerUndo: Bool = true, _ operation: (TriomeshEngine, UInt64) throws -> Void) {
        guard let engine, let engineID = engineObjectIDs[objects[objectIndex].id] else {
            statusMessage = EngineError.unavailable.message
            return
        }
        let revisionBefore = engine.meshRevision(objectID: engineID)
        do {
            try operation(engine, engineID)
        } catch let error as EngineError {
            statusMessage = error.message
            return
        } catch {
            statusMessage = EngineError.internalError.message
            return
        }
        // Defensive: a successful call must have committed (revision bump).
        // Check before touching Swift state or undo history.
        if let revisionBefore, let revisionAfter = engine.meshRevision(objectID: engineID), revisionAfter == revisionBefore {
            statusMessage = EngineError.transactionConflict.message
            return
        }
        guard let edited = engine.meshBuffers(objectID: engineID) else {
            statusMessage = EngineError.internalError.message
            return
        }
        if registerUndo {
            registerUndoSnapshot()
        }
        objects[objectIndex].mesh = StoredMesh(edited)
        statusMessage = "Operation applied."
        refreshScene()
    }

    private func resetEngineMirror() {
        engine?.reset()
        engineObjectIDs.removeAll()
    }

    private func rebuildRenderObjects() {
        var items: [RenderObjectState] = []
        items.reserveCapacity(objects.count)
        for object in objects {
            guard let mesh = meshData(for: object) else { continue }
            var highlight: [UInt32] = []
            var highlightLines: [UInt32] = []
            if object.id == selectedID {
                if let vertex = selectedVertex {
                    let count = mesh.indices.count / 3
                    for triangle in 0..<count {
                        let corners = [mesh.indices[triangle * 3], mesh.indices[triangle * 3 + 1], mesh.indices[triangle * 3 + 2]]
                        for edge in 0..<3 where Int(corners[edge]) == vertex || Int(corners[(edge + 1) % 3]) == vertex {
                            highlightLines.append(corners[edge])
                            highlightLines.append(corners[(edge + 1) % 3])
                        }
                    }
                } else if let edge = selectedEdge {
                    highlightLines = [UInt32(edge.start), UInt32(edge.end)]
                } else {
                    highlight = selectedTriangles.flatMap { triangle -> [UInt32] in
                        let start = triangle * 3
                        guard start >= 0, start + 2 < mesh.indices.count else { return [] }
                        return [mesh.indices[start], mesh.indices[start + 1], mesh.indices[start + 2]]
                    }
                }
            }
            items.append(RenderObjectState(
                id: object.id,
                modelMatrix: modelMatrix(for: object),
                kind: object.kind,
                color: object.material.color,
                surface: object.material.surface,
                mesh: mesh,
                highlightIndices: highlight,
                highlightLines: highlightLines
            ))
        }
        renderObjects = items
    }

    private func registerUndoSnapshot() {
        guard !isContinuousEdit else { return }
        undoStack.append(WorkspaceSnapshot(objects: objects, selectedID: selectedID, viewport: viewport, selectedTriangles: selectedTriangles, selectedVertex: selectedVertex, selectedEdge: selectedEdge))
        if undoStack.count > 100 {
            undoStack.removeFirst(undoStack.count - 100)
        }
        redoStack.removeAll(keepingCapacity: true)
        updateHistoryAvailability()
    }

    private func updateHistoryAvailability() {
        canUndo = !undoStack.isEmpty
        canRedo = !redoStack.isEmpty
    }

    private func refreshScene() {
        syncEngineMirror()
        rebuildRenderObjects()
        updateHistoryAvailability()
        scheduleAutosave()
    }

    private func apply(_ project: TriomeshProject, registerUndo: Bool) {
        if registerUndo {
            registerUndoSnapshot()
        }
        objects = project.objects
        selectedID = project.selectedObjectID.flatMap { id in
            objects.contains(where: { $0.id == id }) ? id : nil
        } ?? objects.last?.id
        nextObjectID = objects.count + 1
        viewport = project.metadata.viewport ?? .studio
        selectedTriangles = []
        selectedVertex = nil
        selectedEdge = nil
        resetEngineMirror()
        refreshScene()
    }

    func currentProject() -> TriomeshProject {
        TriomeshProject(
            format: "triomesh-project",
            version: TriomeshProject.currentVersion,
            objects: objects,
            selectedObjectID: selectedID,
            viewport: viewport
        )
    }

    func importProject(from data: Data) throws {
        let project = try JSONDecoder().decode(TriomeshProject.self, from: data).validated()
        apply(project, registerUndo: true)
    }

    func addPrimitive(_ kind: PrimitiveKind) {
        addPrimitive(kind, registerUndo: true)
    }

    private func addPrimitive(_ kind: PrimitiveKind, registerUndo: Bool) {
        if registerUndo {
            registerUndoSnapshot()
        }

        let id = UUID()
        let placementIndex = max(0, objects.count - 1)
        let column = objects.isEmpty ? 0 : Float((placementIndex % 3) - 1)
        let row = objects.isEmpty ? 0 : Float(placementIndex / 3)
        let object = SceneObject(
            id: id,
            name: "\(kind.title) \(nextObjectID)",
            kind: kind,
            position: Vector3Value(x: column * 2, y: row * 2, z: 0)
        )
        objects.append(object)
        selectedID = id
        nextObjectID += 1
        refreshScene()
    }

    func select(_ id: UUID) {
        clearComponents()
        applyViewportSelection(id)
    }

    /// Selects the picked object, or clears the selection when the viewport tap misses.
    func applyViewportSelection(_ id: UUID?) {
        if let id, !objects.contains(where: { $0.id == id }) { return }
        guard selectedID != id else { return }
        selectedID = id
        scheduleAutosave()
    }

    /// Casts a world-space ray and selects the closest primitive bounds hit.
    /// An invalid ray leaves the selection unchanged. A miss clears it.
    @discardableResult
    func pickObject(rayOrigin: SIMD3<Float>, rayDirection: SIMD3<Float>) -> UUID? {
        let directionLength = simd_length(rayDirection)
        guard rayOrigin.x.isFinite, rayOrigin.y.isFinite, rayOrigin.z.isFinite,
              rayDirection.x.isFinite, rayDirection.y.isFinite, rayDirection.z.isFinite,
              directionLength > 0.00001 else {
            return selectedID
        }
        let ray = ViewportRay(origin: rayOrigin, direction: rayDirection / directionLength)
        if selectionTarget == .vertex || selectionTarget == .edge {
            var closestVertex: (id: UUID, index: Int, distance: Float)?
            var closestEdge: (id: UUID, edge: MeshEdge, distance: Float)?
            for object in objects {
                let model = modelMatrix(for: object)
                guard let determinant = simd_determinant(model).isFinite ? simd_determinant(model) : nil,
                      abs(determinant) > 0.0000001 else { continue }
                let inverse = simd_inverse(model)
                let localOrigin4 = inverse * SIMD4<Float>(ray.origin, 1)
                let localDirection4 = inverse * SIMD4<Float>(ray.direction, 0)
                let localOrigin = SIMD3<Float>(localOrigin4.x, localOrigin4.y, localOrigin4.z)
                let localDirection = SIMD3<Float>(localDirection4.x, localDirection4.y, localDirection4.z)
                guard localOrigin.x.isFinite, localDirection.x.isFinite else { continue }
                if let engineID = engineObjectIDs[object.id], let engine {
                    if selectionTarget == .vertex,
                       let hit = engine.pickVertex(objectID: engineID, origin: localOrigin, direction: localDirection, maxRadialDistance: 0.35) {
                        if closestVertex == nil || hit.distance < closestVertex!.distance {
                            closestVertex = (object.id, hit.index, hit.distance)
                        }
                    }
                    if selectionTarget == .edge,
                       let hit = engine.pickEdge(objectID: engineID, origin: localOrigin, direction: localDirection, maxRadialDistance: 0.35) {
                        if closestEdge == nil || hit.distance < closestEdge!.distance {
                            closestEdge = (object.id, MeshEdge(start: hit.start, end: hit.end), hit.distance)
                        }
                    }
                    continue
                }
                guard let mesh = meshData(for: object) else { continue }
                if selectionTarget == .vertex, let hit = MeshEditing.closestVertex(mesh: mesh, model: model, ray: ray) {
                    if closestVertex == nil || hit.distance < closestVertex!.distance {
                        closestVertex = (object.id, hit.index, hit.distance)
                    }
                }
                if selectionTarget == .edge, let hit = MeshEditing.closestEdge(mesh: mesh, model: model, ray: ray) {
                    if closestEdge == nil || hit.distance < closestEdge!.distance {
                        closestEdge = (object.id, MeshEdge(start: hit.start, end: hit.end), hit.distance)
                    }
                }
            }
            if selectionTarget == .vertex, let closestVertex {
                applyViewportSelection(closestVertex.id)
                clearComponents()
                selectedVertex = closestVertex.index
                refreshScene()
                return closestVertex.id
            }
            if selectionTarget == .edge, let closestEdge {
                applyViewportSelection(closestEdge.id)
                clearComponents()
                selectedEdge = closestEdge.edge
                refreshScene()
                return closestEdge.id
            }
            applyViewportSelection(nil)
            clearComponents()
            refreshScene()
            return nil
        }
        if selectionTarget == .face {
            var closest: (id: UUID, triangles: [Int], distance: Float)?
            for object in objects {
                let model = modelMatrix(for: object)
                if let engineID = engineObjectIDs[object.id], let engine {
                    let determinant = simd_determinant(model)
                    guard determinant.isFinite, abs(determinant) > 0.0000001 else { continue }
                    let inverse = simd_inverse(model)
                    let localOrigin4 = inverse * SIMD4<Float>(ray.origin, 1)
                    let localDirection4 = inverse * SIMD4<Float>(ray.direction, 0)
                    let localOrigin = SIMD3<Float>(localOrigin4.x, localOrigin4.y, localOrigin4.z)
                    let localDirection = SIMD3<Float>(localDirection4.x, localDirection4.y, localDirection4.z)
                    guard localOrigin.x.isFinite, localDirection.x.isFinite,
                          let hit = engine.pickTriangle(objectID: engineID, origin: localOrigin, direction: localDirection) else {
                        continue
                    }
                    if closest == nil || hit.distance < closest!.distance {
                        let group = (try? engine.faceGroup(objectID: engineID, seedTriangle: hit.triangle)) ?? [hit.triangle]
                        closest = (object.id, group, hit.distance)
                    }
                    continue
                }
                guard let mesh = meshData(for: object),
                      let hit = MeshEditing.closestTriangle(mesh: mesh, model: model, ray: ray) else {
                    continue
                }
                if closest == nil || hit.distance < closest!.distance {
                    closest = (object.id, MeshEditing.faceGroup(mesh: mesh, triangle: hit.triangle), hit.distance)
                }
            }
            if let closest {
                applyViewportSelection(closest.id)
                clearComponents()
                selectedTriangles = closest.triangles
                refreshScene()
                return closest.id
            }
            applyViewportSelection(nil)
            clearComponents()
            refreshScene()
            return nil
        }
        // Phase 3: object picking tests the actual mesh triangles (BVH in
        // the engine) instead of primitive bounds, so imported/edited
        // geometry picks where it renders. Bounds remain as a fallback
        // when the engine has no mesh for an object.
        var closestMeshHit: (id: UUID, distance: Float)?
        if let engine {
            for object in objects {
                guard let engineID = engineObjectIDs[object.id] else { continue }
                let model = modelMatrix(for: object)
                let determinant = simd_determinant(model)
                guard determinant.isFinite, abs(determinant) > 0.0000001 else { continue }
                let inverse = simd_inverse(model)
                let localOrigin4 = inverse * SIMD4<Float>(ray.origin, 1)
                let localDirection4 = inverse * SIMD4<Float>(ray.direction, 0)
                let localOrigin = SIMD3<Float>(localOrigin4.x, localOrigin4.y, localOrigin4.z)
                let localDirection = SIMD3<Float>(localDirection4.x, localDirection4.y, localDirection4.z)
                guard localOrigin.x.isFinite, localDirection.x.isFinite,
                      let hit = engine.pickTriangle(objectID: engineID, origin: localOrigin, direction: localDirection) else {
                    continue
                }
                if closestMeshHit == nil || hit.distance < closestMeshHit!.distance {
                    closestMeshHit = (object.id, hit.distance)
                }
            }
        }
        if let closestMeshHit {
            clearComponents()
            applyViewportSelection(closestMeshHit.id)
            return closestMeshHit.id
        }
        let candidates = objects.map { object in
            PickCandidate(
                id: object.id,
                kind: object.kind,
                modelMatrix: modelMatrix(for: object)
            )
        }
        let hit = ViewportPicking.closestObject(ray: ray, objects: candidates)
        clearComponents()
        applyViewportSelection(hit)
        return hit
    }

    private func clearComponents() {
        selectedTriangles = []
        selectedVertex = nil
        selectedEdge = nil
    }

    func renameSelected(_ name: String) {
        guard let id = selectedID,
              let index = objects.firstIndex(where: { $0.id == id }) else { return }
        let cleaned = String(name.prefix(128))
        guard !cleaned.isEmpty, objects[index].name != cleaned else { return }

        registerUndoSnapshot()
        objects[index].name = cleaned
        scheduleAutosave()
    }

    func duplicateSelected() {
        guard let id = selectedID,
              let source = objects.first(where: { $0.id == id }) else { return }
        registerUndoSnapshot()

        var copy = source
        copy.id = UUID()
        copy.name = String((source.name + " Copy").prefix(128))
        copy.position.x += 1
        objects.append(copy)
        selectedID = copy.id
        nextObjectID += 1
        refreshScene()
    }

    func deleteSelected() {
        guard let id = selectedID else { return }
        registerUndoSnapshot()
        objects.removeAll { $0.id == id }
        selectedID = objects.last?.id
        clearComponents()
        refreshScene()
    }

    func transformValue(id: UUID, channel: TransformChannel, axis: Int) -> Float {
        guard let object = objects.first(where: { $0.id == id }) else { return 0 }
        switch channel {
        case .position: return object.position.value(at: axis)
        case .rotation: return object.rotation.value(at: axis)
        case .scale: return object.scale.value(at: axis)
        }
    }

    func setGridOpacity(_ value: Float) {
        guard value.isFinite else { return }
        let clamped = min(max(value, ViewportSettings.opacityRange.lowerBound), ViewportSettings.opacityRange.upperBound)
        guard abs(clamped - viewport.gridOpacity) > 0.00001 else { return }
        viewport.gridOpacity = clamped
    }

    func setAmbient(_ value: Float) {
        guard value.isFinite else { return }
        let clamped = min(max(value, ViewportSettings.ambientRange.lowerBound), ViewportSettings.ambientRange.upperBound)
        guard abs(clamped - viewport.ambient) > 0.00001 else { return }
        viewport.ambient = clamped
        viewport.matchPreset()
    }

    func setKeyIntensity(_ value: Float) {
        guard value.isFinite else { return }
        let clamped = min(max(value, ViewportSettings.keyRange.lowerBound), ViewportSettings.keyRange.upperBound)
        guard abs(clamped - viewport.keyIntensity) > 0.00001 else { return }
        viewport.keyIntensity = clamped
        viewport.matchPreset()
    }

    func applyLightingPreset(_ preset: LightingPreset) {
        let next = viewport.applying(preset)
        guard next != viewport else { return }
        registerUndoSnapshot()
        viewport = next
        scheduleAutosave()
    }

    func setWireframe(_ enabled: Bool) {
        guard viewport.wireframe != enabled else { return }
        registerUndoSnapshot()
        viewport.wireframe = enabled
        scheduleAutosave()
    }

    func setBackground(_ background: ViewportBackground) {
        guard viewport.background != background else { return }
        registerUndoSnapshot()
        viewport.background = background
        scheduleAutosave()
    }

    func setSnap(_ enabled: Bool) {
        guard viewport.snapEnabled != enabled else { return }
        registerUndoSnapshot()
        viewport.snapEnabled = enabled
        scheduleAutosave()
    }

    func setSelectionTarget(_ target: SelectionTarget) {
        selectionTarget = target
        clearComponents()
        refreshScene()
    }

    func setSculpt(_ enabled: Bool) {
        sculptEnabled = enabled
    }

    func frameSelection() {
        guard let object = selectedObject else { return }
        var radius: Float = 1
        if let mesh = meshData(for: object) {
            var extent: Float = 0.001
            for vertex in mesh.vertices {
                extent = max(extent, max(abs(vertex.x), max(abs(vertex.y), abs(vertex.z))))
            }
            radius = extent * max(object.scale.x, object.scale.y, object.scale.z)
        }
        camera.frame(center: SIMD3(object.position.x, object.position.y, object.position.z), radius: max(radius, Float(0.2)))
        cameraRevision += 1
    }

    func setMaterial(_ channel: MaterialChannel, value: Float) {
        guard value.isFinite, let index = objects.firstIndex(where: { $0.id == selectedID }) else { return }
        let clamped = min(max(value, 0), 1)
        switch channel {
        case .red: objects[index].material.red = clamped
        case .green: objects[index].material.green = clamped
        case .blue: objects[index].material.blue = clamped
        case .roughness: objects[index].material.roughness = clamped
        case .metallic: objects[index].material.metallic = clamped
        }
        if let renderIndex = renderObjects.firstIndex(where: { $0.id == objects[index].id }) {
            renderObjects[renderIndex].color = objects[index].material.color
            renderObjects[renderIndex].surface = objects[index].material.surface
        }
    }

    func materialValue(_ channel: MaterialChannel) -> Float {
        guard let material = selectedObject?.material else { return 0 }
        switch channel {
        case .red: return material.red
        case .green: return material.green
        case .blue: return material.blue
        case .roughness: return material.roughness
        case .metallic: return material.metallic
        }
    }

    func extrudeSelection() {
        guard !selectedTriangles.isEmpty,
              let index = objects.firstIndex(where: { $0.id == selectedID }) else { return }
        let triangles = selectedTriangles
        applyEngineEdit(objectIndex: index) { engine, engineID in
            try engine.extrude(objectID: engineID, triangles: triangles, distance: 0.3)
        }
        if statusMessage == "Operation applied." {
            selectedTriangles = triangles
        }
    }

    func insetSelection() {
        guard !selectedTriangles.isEmpty,
              let index = objects.firstIndex(where: { $0.id == selectedID }) else { return }
        let triangles = selectedTriangles
        applyEngineEdit(objectIndex: index) { engine, engineID in
            try engine.inset(objectID: engineID, triangles: triangles, amount: 0.3)
        }
        if statusMessage == "Operation applied." {
            selectedTriangles = triangles
        }
    }

    func bevelSelection() {
        guard !selectedTriangles.isEmpty,
              let index = objects.firstIndex(where: { $0.id == selectedID }) else { return }
        let triangles = selectedTriangles
        applyEngineEdit(objectIndex: index) { engine, engineID in
            try engine.bevelFaces(objectID: engineID, triangles: triangles, amount: 0.2)
        }
        if statusMessage == "Operation applied." {
            selectedTriangles = triangles
        }
    }

    func subdivideSelection() {
        guard let index = objects.firstIndex(where: { $0.id == selectedID }) else { return }
        applyEngineEdit(objectIndex: index) { engine, engineID in
            try engine.subdivide(objectID: engineID)
        }
        if statusMessage == "Operation applied." {
            clearComponents()
            refreshScene()
        }
    }

    func bevelSelectedEdge() {
        guard let edge = selectedEdge,
              let index = objects.firstIndex(where: { $0.id == selectedID }) else { return }
        applyEngineEdit(objectIndex: index) { engine, engineID in
            try engine.bevelEdge(objectID: engineID, start: edge.start, end: edge.end, amount: 0.08)
        }
        if statusMessage == "Operation applied." {
            clearComponents()
            refreshScene()
        }
    }

    func moveSelectedVertex(axis: Int, value: Float) {
        guard value.isFinite,
              let vertex = selectedVertex,
              let index = objects.firstIndex(where: { $0.id == selectedID }),
              let mesh = meshData(for: objects[index]),
              vertex < mesh.vertices.count else { return }
        var position = SIMD3<Float>(mesh.vertices[vertex].x, mesh.vertices[vertex].y, mesh.vertices[vertex].z)
        switch axis {
        case 0: position.x = value
        case 1: position.y = value
        default: position.z = value
        }
        guard let engine else { return }
        applyEngineEdit(objectIndex: index, registerUndo: !isContinuousEdit) { engine, engineID in
            try engine.moveVertex(objectID: engineID, index: vertex, to: position)
        }
    }

    func selectedVertexValue(_ axis: Int) -> Float {
        guard let vertex = selectedVertex,
              let object = selectedObject,
              let mesh = meshData(for: object),
              vertex < mesh.vertices.count else { return 0 }
        let point = mesh.vertices[vertex]
        switch axis {
        case 0: return point.x
        case 1: return point.y
        default: return point.z
        }
    }

    func smoothSelection() {
        guard let index = objects.firstIndex(where: { $0.id == selectedID }) else { return }
        applyEngineEdit(objectIndex: index) { engine, engineID in
            try engine.smooth(objectID: engineID, strength: 1.0)
        }
    }

    func inflateSelection() {
        guard let index = objects.firstIndex(where: { $0.id == selectedID }) else { return }
        applyEngineEdit(objectIndex: index) { engine, engineID in
            try engine.inflate(objectID: engineID, distance: 0.05)
        }
    }

    func sculptStroke(rayOrigin: SIMD3<Float>, rayDirection: SIMD3<Float>, dx: Float, dy: Float, pressure: Float, altitude: Float) {
        guard let index = objects.firstIndex(where: { $0.id == selectedID }),
              let mesh = meshData(for: objects[index]),
              let hit = MeshEditing.closestVertex(mesh: mesh, model: modelMatrix(for: objects[index]), ray: ViewportRay(origin: rayOrigin, direction: rayDirection)) else {
            return
        }
        let view = camera.state().viewMatrix
        let right = SIMD3<Float>(view.columns.0.x, view.columns.1.x, view.columns.2.x)
        let up = SIMD3<Float>(view.columns.0.y, view.columns.1.y, view.columns.2.y)
        let worldDelta = (right * dx + up * dy) * 0.003 * max(pressure, 0.15) * (0.55 + altitude / .pi)
        let model = modelMatrix(for: objects[index])
        let determinant = simd_determinant(model)
        guard determinant.isFinite, abs(determinant) > 0.0000001 else { return }
        let localDelta4 = simd_inverse(model) * SIMD4<Float>(worldDelta, 0)
        let localDelta = SIMD3<Float>(localDelta4.x, localDelta4.y, localDelta4.z)
        let center = mesh.vertices[hit.index]
        let centerPoint = SIMD3<Float>(center.x, center.y, center.z)
        // Phase 3: brush deformation runs in the engine with smoothstep
        // falloff, pressure/altitude-shaped strength, normal
        // recalculation and validation. One undo entry per gesture is
        // guaranteed by beginContinuousEdit/endContinuousEdit.
        let pressureFactor = min(max(pressure, 0.15), 1.0)
        let altitudeFactor = min(max(altitude, 0.0), Float.pi) / Float.pi
        let strength = pressureFactor * (0.55 + 0.45 * altitudeFactor) * 2.0
        guard let engine, let engineID = engineObjectIDs[objects[index].id] else { return }
        do {
            try engine.sculpt(
                objectID: engineID,
                center: centerPoint,
                delta: localDelta,
                radius: 0.35,
                strength: strength
            )
            guard let edited = engine.meshBuffers(objectID: engineID) else { return }
            objects[index].mesh = StoredMesh(edited)
            refreshScene()
        } catch let error as EngineError {
            statusMessage = error.message
        } catch {
            statusMessage = EngineError.internalError.message
        }
    }

    func objectDocument() -> String? {
        var items: [(name: String, mesh: EngineMeshData, model: simd_float4x4)] = []
        for object in objects {
            guard let mesh = meshData(for: object) else { continue }
            items.append((object.name, mesh, modelMatrix(for: object)))
        }
        guard !items.isEmpty else { return nil }
        return MeshEditing.objDocument(items)
    }

    func materialDocument() -> String {
        MeshEditing.materialCSV(objects)
    }

    func importOBJ(_ text: String) throws {
        guard let mesh = MeshEditing.parseOBJ(text), StoredMesh(mesh).isValid else {
            throw ProjectError.invalidScene
        }
        // Phase 3: imported geometry must pass engine validation before it
        // is accepted into the workspace.
        if let engine {
            _ = try engine.validate(mesh: mesh)
        }
        registerUndoSnapshot()
        let object = SceneObject(
            name: "Imported \(nextObjectID)",
            kind: .box,
            material: .titanium,
            mesh: StoredMesh(mesh)
        )
        objects.append(object)
        selectedID = object.id
        clearComponents()
        nextObjectID += 1
        refreshScene()
    }

    func projectCatalog() -> [CatalogEntry] {
        var entries: [CatalogEntry] = []
        if FileManager.default.fileExists(atPath: autosaveURL.path) {
            entries.append(CatalogEntry(name: "Autosave", url: autosaveURL))
        }
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let files = (try? FileManager.default.contentsOfDirectory(at: documents, includingPropertiesForKeys: nil)) ?? []
        entries.append(contentsOf: files.filter { $0.pathExtension == "triomesh" }.map {
            CatalogEntry(name: $0.deletingPathExtension().lastPathComponent, url: $0)
        })
        return entries
    }

    func assetCatalog() -> [CatalogEntry] {
        let directory = assetDirectory()
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "json" }.map {
            CatalogEntry(name: $0.deletingPathExtension().lastPathComponent, url: $0)
        }
    }

    func saveSelectedAsset() throws {
        guard let object = selectedObject, let mesh = meshData(for: object) else {
            throw ProjectError.invalidScene
        }
        let asset = StoredAsset(name: object.name, kind: object.kind, material: object.material, mesh: StoredMesh(mesh))
        let directory = assetDirectory()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent("\(object.name.replacingOccurrences(of: "/", with: "-")).json")
        let data = try JSONEncoder().encode(asset)
        try data.write(to: url, options: .atomic)
    }

    func insertAsset(at url: URL) throws {
        let asset = try JSONDecoder().decode(StoredAsset.self, from: Data(contentsOf: url))
        guard asset.mesh.isValid, asset.material.isValid else { throw ProjectError.invalidScene }
        registerUndoSnapshot()
        let object = SceneObject(name: asset.name, kind: asset.kind, material: asset.material, mesh: asset.mesh)
        objects.append(object)
        selectedID = object.id
        clearComponents()
        nextObjectID += 1
        refreshScene()
    }

    func openProject(at url: URL) throws {
        try importProject(from: Data(contentsOf: url))
    }

    func exportUSDZ() -> URL? {
        let allocator = MDLMeshBufferDataAllocator()
        let asset = MDLAsset(bufferAllocator: allocator)
        var added = false
        for object in objects {
            guard let mesh = meshData(for: object) else { continue }
            var positions: [SIMD3<Float>] = []
            positions.reserveCapacity(mesh.vertices.count)
            let model = modelMatrix(for: object)
            for vertex in mesh.vertices {
                let world = model * SIMD4<Float>(vertex.x, vertex.y, vertex.z, 1)
                positions.append(SIMD3(world.x, world.y, world.z))
            }
            let vertexData = positions.withUnsafeBytes { Data($0) }
            let indexData = mesh.indices.withUnsafeBytes { Data($0) }
            let vertexBuffer = allocator.newBuffer(with: vertexData, type: .vertex)
            let indexBuffer = allocator.newBuffer(with: indexData, type: .index)
            let descriptor = MDLVertexDescriptor()
            descriptor.attributes[0] = MDLVertexAttribute(name: MDLVertexAttributePosition, format: .float3, offset: 0, bufferIndex: 0)
            descriptor.layouts[0] = MDLVertexBufferLayout(stride: MemoryLayout<SIMD3<Float>>.stride)
            let submesh = MDLSubmesh(
                indexBuffer: indexBuffer,
                indexCount: mesh.indices.count,
                indexType: .uInt32,
                geometryType: .triangles,
                material: nil
            )
            let mdlMesh = MDLMesh(
                vertexBuffer: vertexBuffer,
                vertexCount: positions.count,
                descriptor: descriptor,
                submeshes: [submesh]
            )
            mdlMesh.name = object.name
            asset.add(mdlMesh)
            added = true
        }
        guard added else { return nil }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("TRIOMESH.usdz")
        do {
            try asset.export(to: url)
            return url
        } catch {
            return nil
        }
    }

    private func assetDirectory() -> URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("TRIOMESH", isDirectory: true)
            .appendingPathComponent("Assets", isDirectory: true)
    }


    func beginContinuousEdit() {
        guard !isContinuousEdit else { return }
        registerUndoSnapshot()
        isContinuousEdit = true
    }

    func endContinuousEdit() {
        isContinuousEdit = false
        scheduleAutosave()
    }

    func setTransform(id: UUID, channel: TransformChannel, axis: Int, value: Float) {
        guard value.isFinite,
              let index = objects.firstIndex(where: { $0.id == id }) else { return }
        var snapped = value
        if viewport.snapEnabled {
            switch channel {
            case .position:
                snapped = (value / 0.5).rounded() * 0.5
            case .rotation:
                snapped = (value / 15).rounded() * 15
            case .scale:
                snapped = (value / 0.1).rounded() * 0.1
            }
        }

        switch channel {
        case .position:
            objects[index].position.set(snapped, at: axis)
        case .rotation:
            objects[index].rotation.set(snapped, at: axis)
        case .scale:
            objects[index].scale.set(max(0.1, min(snapped, 5)), at: axis)
        }

        let updated = objects[index]
        if let renderIndex = renderObjects.firstIndex(where: { $0.id == id }) {
            renderObjects[renderIndex].modelMatrix = StudioMath.modelMatrix(
                position: SIMD3(updated.position.x, updated.position.y, updated.position.z),
                rotationDegrees: SIMD3(updated.rotation.x, updated.rotation.y, updated.rotation.z),
                scale: SIMD3(updated.scale.x, updated.scale.y, updated.scale.z)
            )
        }
    }

    func undo() {
        guard let snapshot = undoStack.popLast() else { return }
        redoStack.append(WorkspaceSnapshot(objects: objects, selectedID: selectedID, viewport: viewport, selectedTriangles: selectedTriangles, selectedVertex: selectedVertex, selectedEdge: selectedEdge))
        restore(snapshot)
    }

    func redo() {
        guard let snapshot = redoStack.popLast() else { return }
        undoStack.append(WorkspaceSnapshot(objects: objects, selectedID: selectedID, viewport: viewport, selectedTriangles: selectedTriangles, selectedVertex: selectedVertex, selectedEdge: selectedEdge))
        restore(snapshot)
    }

    private func restore(_ snapshot: WorkspaceSnapshot) {
        objects = snapshot.objects
        selectedID = snapshot.selectedID
        viewport = snapshot.viewport
        selectedTriangles = snapshot.selectedTriangles
        selectedVertex = snapshot.selectedVertex
        selectedEdge = snapshot.selectedEdge
        nextObjectID = objects.count + 1
        resetEngineMirror()
        refreshScene()
    }

    func resetCamera() {
        camera.reset()
        cameraRevision += 1
    }

    private func loadAutosave() -> TriomeshProject? {
        guard let data = try? Data(contentsOf: autosaveURL),
              let project = try? JSONDecoder().decode(TriomeshProject.self, from: data),
              let validated = try? project.validated() else {
            return nil
        }
        return validated
    }

    private func scheduleAutosave() {
        autosaveTask?.cancel()
        autosaveTask = Task { [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(350))
            } catch {
                return
            }
            self?.persistAutosave()
        }
    }

    func flushAutosave() {
        autosaveTask?.cancel()
        autosaveTask = nil
        persistAutosave()
    }

    private func persistAutosave() {
        do {
            let directory = autosaveURL.deletingLastPathComponent()
            try FileManager.default.createDirectory(
                at: directory,
                withIntermediateDirectories: true
            )
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            let data = try encoder.encode(currentProject().validated())
            try data.write(to: autosaveURL, options: .atomic)
            lastSavedAt = Date()
            autosaveError = nil
        } catch {
            autosaveError = error.localizedDescription
        }
    }
}

struct ContentView: View {
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var workspace = WorkspaceScene()
    @State private var inspectorPresented = false
    @State private var isImporting = false
    @State private var isImportingOBJ = false
    @State private var isExporting = false
    @State private var exportDocument = TriomeshProjectDocument(project: .empty)
    @State private var shareItem: ShareItem?
    @State private var showProjects = false
    @State private var showAssets = false
    @State private var showAR = false
    @State private var projectEntries: [CatalogEntry] = []
    @State private var assetEntries: [CatalogEntry] = []
    @State private var showingAlert = false
    @State private var alertTitle = "TRIOMESH"
    @State private var alertMessage = ""

    var body: some View {
        VStack(spacing: 12) {
            header
            if horizontalSizeClass == .regular {
                HStack(spacing: 12) {
                    hierarchy.frame(width: 205)
                    viewportColumn
                    inspector.frame(width: 260)
                }
            } else {
                viewportColumn
                compactObjectStrip
            }
            footer
        }
        .padding(14)
        .background(StudioPalette.chromeTop.ignoresSafeArea())
        .preferredColorScheme(.dark)
        .dynamicTypeSize(.xSmall ... .accessibility2)
        .onChange(of: scenePhase) { _, phase in
            if phase != .active {
                workspace.flushAutosave()
            }
        }
        .onDisappear {
            workspace.flushAutosave()
        }
        .onOpenURL { url in
            handleOpenURL(url)
        }
        .sheet(isPresented: $inspectorPresented) {
            ScrollView(.vertical, showsIndicators: true) {
                inspector
                    .padding(14)
            }
            .background(StudioPalette.chromeTop.ignoresSafeArea())
            .presentationDetents([.large, .medium])
            .presentationDragIndicator(.visible)
        }
        .fileImporter(
            isPresented: $isImporting,
            allowedContentTypes: [.triomeshProject, .json],
            allowsMultipleSelection: false
        ) { result in
            importResult(result)
        }
        .fileExporter(
            isPresented: $isExporting,
            document: exportDocument,
            contentType: .triomeshProject,
            defaultFilename: "TRIOMESH-Project"
        ) { result in
            switch result {
            case .success:
                presentAlert("Project exported", "The TRIOMESH project was saved successfully.")
            case .failure(let error):
                presentAlert("Export failed", error.localizedDescription)
            }
        }
        .fileImporter(
            isPresented: $isImportingOBJ,
            allowedContentTypes: [UTType(filenameExtension: "obj") ?? .plainText],
            allowsMultipleSelection: false
        ) { result in
            importOBJResult(result)
        }
        .sheet(item: $shareItem) { item in
            ActivityView(items: item.items)
        }
        .sheet(isPresented: $showProjects) {
            CatalogSheet(title: "PROJECTS", entries: projectEntries) { entry in
                do {
                    try workspace.openProject(at: entry.url)
                    showProjects = false
                } catch {
                    presentAlert("Open failed", error.localizedDescription)
                }
            }
        }
        .sheet(isPresented: $showAssets) {
            CatalogSheet(title: "ASSETS", entries: assetEntries) { entry in
                do {
                    try workspace.insertAsset(at: entry.url)
                    showAssets = false
                } catch {
                    presentAlert("Insert failed", error.localizedDescription)
                }
            }
        }
        .sheet(isPresented: $showAR) {
            ARPreview(objects: workspace.renderObjects)
        }
        .alert(alertTitle, isPresented: $showingAlert) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(alertMessage)
        }
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("TRIOMESH")
                    .font(.system(size: 22, weight: .bold, design: .rounded))
                    .tracking(0.7)
                    .foregroundStyle(StudioPalette.textPrimary)
                    .accessibilityIdentifier("triomesh.header.title")
                Text("IOS · 3D MODELING STUDIO")
                    .font(.system(size: 9, weight: .semibold, design: .monospaced))
                    .tracking(1.15)
                    .foregroundStyle(StudioPalette.textBody)
            }

            Spacer(minLength: 4)

            Button {
                workspace.undo()
            } label: {
                Image(systemName: "arrow.uturn.backward")
                    .frame(width: 38, height: 38)
                    .foregroundStyle(workspace.canUndo ? StudioPalette.textBody : StudioPalette.disabled)
                    .background(StudioPalette.panel, in: RoundedRectangle(cornerRadius: 10))
            }
            .disabled(!workspace.canUndo)
            .accessibilityLabel("Undo")
            .accessibilityIdentifier("triomesh.action.undo")
            .keyboardShortcut("z", modifiers: .command)
            .hoverEffect(.highlight)

            Button {
                workspace.redo()
            } label: {
                Image(systemName: "arrow.uturn.forward")
                    .frame(width: 38, height: 38)
                    .foregroundStyle(workspace.canRedo ? StudioPalette.textBody : StudioPalette.disabled)
                    .background(StudioPalette.panel, in: RoundedRectangle(cornerRadius: 10))
            }
            .disabled(!workspace.canRedo)
            .accessibilityLabel("Redo")
            .accessibilityIdentifier("triomesh.action.redo")
            .keyboardShortcut("z", modifiers: [.command, .shift])
            .hoverEffect(.highlight)

            Menu {
                Button {
                    isImporting = true
                } label: {
                    Label("Open Project…", systemImage: "folder")
                }
                .keyboardShortcut("o", modifiers: .command)
                Button {
                    exportDocument = TriomeshProjectDocument(project: workspace.currentProject())
                    isExporting = true
                } label: {
                    Label("Save Project As…", systemImage: "square.and.arrow.down")
                }
                .keyboardShortcut("s", modifiers: [.command, .shift])
                Divider()
                Button {
                    workspace.resetCamera()
                } label: {
                    Label("Reset View", systemImage: "viewfinder")
                }
                .keyboardShortcut("r", modifiers: .command)
                Button {
                    workspace.frameSelection()
                } label: {
                    Label("Frame Selection", systemImage: "scope")
                }
                .keyboardShortcut("f", modifiers: .command)
                Divider()
                Button {
                    isImportingOBJ = true
                } label: {
                    Label("Import OBJ…", systemImage: "square.and.arrow.down")
                }
                Button {
                    shareText(workspace.objectDocument(), filename: "TRIOMESH.obj", empty: "Add an object before exporting OBJ.")
                } label: {
                    Label("Export OBJ…", systemImage: "cube")
                }
                Button {
                    shareText(workspace.materialDocument(), filename: "TRIOMESH-materials.csv", empty: "There are no materials to export.")
                } label: {
                    Label("Export Materials CSV…", systemImage: "tablecells")
                }
                Button {
                    if let url = workspace.exportUSDZ() {
                        shareItem = ShareItem(items: [url])
                    } else {
                        presentAlert("Export failed", "Add an object before exporting USDZ.")
                    }
                } label: {
                    Label("Export USDZ…", systemImage: "arkit")
                }
                Button {
                    showAR = true
                } label: {
                    Label("View in AR", systemImage: "camera.viewfinder")
                }
                Divider()
                Button {
                    projectEntries = workspace.projectCatalog()
                    showProjects = true
                } label: {
                    Label("Project Browser", systemImage: "folder")
                }
                Button {
                    do {
                        try workspace.saveSelectedAsset()
                        presentAlert("Asset saved", "The selected mesh is in the asset library.")
                    } catch {
                        presentAlert("Save failed", "Select an object with a mesh first.")
                    }
                } label: {
                    Label("Save Selected Asset", systemImage: "square.and.arrow.down")
                }
                Button {
                    assetEntries = workspace.assetCatalog()
                    showAssets = true
                } label: {
                    Label("Asset Library", systemImage: "shippingbox")
                }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 16, weight: .semibold))
                    .frame(width: 38, height: 38)
                    .background(StudioPalette.panel, in: RoundedRectangle(cornerRadius: 10))
            }
            .accessibilityLabel("Project actions")
            .accessibilityIdentifier("triomesh.action.menu")
            .hoverEffect(.highlight)

            if horizontalSizeClass != .regular {
                Button {
                    inspectorPresented = true
                } label: {
                    Image(systemName: "slider.horizontal.3")
                        .font(.system(size: 16, weight: .semibold))
                        .frame(width: 38, height: 38)
                        .background(StudioPalette.panel, in: RoundedRectangle(cornerRadius: 10))
                }
                .accessibilityLabel("Open object inspector")
                .accessibilityIdentifier("triomesh.action.inspector")
                .hoverEffect(.highlight)
            }
        }
        .foregroundStyle(.white)
    }

    private var viewportColumn: some View {
        VStack(spacing: 10) {
            MetalViewportView(workspace: workspace)
            .background(StudioPalette.viewport)
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(alignment: .topLeading) {
                Text(workspace.viewport.wireframe ? "WIREFRAME" : "SHADED")
                    .font(.system(size: 9, weight: .bold, design: .monospaced))
                    .tracking(1)
                    .foregroundStyle(StudioPalette.textSecondary)
                    .padding(12)
                    .allowsHitTesting(false)
            }
            .overlay(alignment: .topTrailing) {
                if let status = workspace.statusMessage {
                    Text(status.uppercased())
                        .font(.system(size: 9, weight: .bold, design: .monospaced))
                        .tracking(0.8)
                        .foregroundStyle(StudioPalette.textPrimary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(StudioPalette.panel, in: RoundedRectangle(cornerRadius: 6))
                        .padding(12)
                        .allowsHitTesting(false)
                        .accessibilityIdentifier("triomesh.status")
                }
            }
            .overlay(alignment: .bottom) {
                Text("TAP TO SELECT  ·  DRAG TO ORBIT  ·  PINCH TO ZOOM")
                    .font(.system(size: 9, weight: .semibold, design: .monospaced))
                    .tracking(0.8)
                    .foregroundStyle(StudioPalette.textSecondary)
                    .padding(.bottom, 12)
                    .allowsHitTesting(false)
            }
            .frame(minHeight: 168)

            viewportControls
            modelingRow
            toolbar
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var viewportControls: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                ForEach(LightingPreset.allCases) { preset in
                    Button {
                        workspace.applyLightingPreset(preset)
                    } label: {
                        Text(preset.title.uppercased())
                            .font(.system(size: 9, weight: .bold, design: .monospaced))
                            .lineLimit(1)
                            .frame(maxWidth: .infinity)
                            .frame(height: 28)
                            .foregroundStyle(workspace.viewport.preset == preset ? StudioPalette.textPrimary : StudioPalette.textSecondary)
                            .background(
                                workspace.viewport.preset == preset ? StudioPalette.accent : StudioPalette.panel,
                                in: RoundedRectangle(cornerRadius: 7)
                            )
                    }
                    .accessibilityLabel("\(preset.title) lighting")
                }
                Button {
                    workspace.setWireframe(!workspace.viewport.wireframe)
                } label: {
                    Text(workspace.viewport.wireframe ? "WIRE" : "SHADE")
                        .font(.system(size: 9, weight: .bold, design: .monospaced))
                        .frame(width: 52, height: 28)
                        .foregroundStyle(workspace.viewport.wireframe ? StudioPalette.textPrimary : StudioPalette.textSecondary)
                        .background(
                            workspace.viewport.wireframe ? StudioPalette.pressed : StudioPalette.panel,
                            in: RoundedRectangle(cornerRadius: 7)
                        )
                }
                .accessibilityLabel(workspace.viewport.wireframe ? "Wireframe on" : "Shaded")
                .accessibilityIdentifier("triomesh.toggle.wireframe")
            }

            viewportSlider(
                title: "GRID",
                value: workspace.viewport.gridOpacity,
                range: ViewportSettings.opacityRange,
                text: String(format: "%.0f", workspace.viewport.gridOpacity * 100)
            ) { workspace.setGridOpacity($0) }

            viewportSlider(
                title: "AMBIENT",
                value: workspace.viewport.ambient,
                range: ViewportSettings.ambientRange,
                text: String(format: "%.2f", workspace.viewport.ambient)
            ) { workspace.setAmbient($0) }

            viewportSlider(
                title: "KEY",
                value: workspace.viewport.keyIntensity,
                range: ViewportSettings.keyRange,
                text: String(format: "%.2f", workspace.viewport.keyIntensity)
            ) { workspace.setKeyIntensity($0) }
        }
        .padding(8)
        .background(StudioPalette.chromeBottom, in: RoundedRectangle(cornerRadius: 12))
    }

    private func viewportSlider(
        title: String,
        value: Float,
        range: ClosedRange<Float>,
        text: String,
        set: @escaping (Float) -> Void
    ) -> some View {
        HStack(spacing: 8) {
            Text(title)
                .font(.system(size: 9, weight: .bold, design: .monospaced))
                .foregroundStyle(StudioPalette.textSecondary)
                .frame(width: 58, alignment: .leading)
            Slider(
                value: Binding(
                    get: { Double(value) },
                    set: { set(Float($0)) }
                ),
                in: Double(range.lowerBound)...Double(range.upperBound),
                onEditingChanged: { editing in
                    if editing {
                        workspace.beginContinuousEdit()
                    } else {
                        workspace.endContinuousEdit()
                    }
                }
            )
            .tint(StudioPalette.accent)
            .accessibilityLabel(title)
            .accessibilityValue(text)
            Text(text)
                .font(.system(size: 9, weight: .medium, design: .monospaced))
                .foregroundStyle(.white)
                .frame(width: 32, alignment: .trailing)
                .monospacedDigit()
        }
    }

        private var modelingRow: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                ForEach(SelectionTarget.allCases) { target in
                    Button {
                        workspace.setSelectionTarget(target)
                    } label: {
                        Text(target.title)
                            .font(.system(size: 9, weight: .bold, design: .monospaced))
                            .frame(maxWidth: .infinity)
                            .frame(height: 28)
                            .foregroundStyle(workspace.selectionTarget == target ? StudioPalette.textPrimary : StudioPalette.textSecondary)
                            .background(
                                workspace.selectionTarget == target ? StudioPalette.accent : StudioPalette.panel,
                                in: RoundedRectangle(cornerRadius: 7)
                            )
                    }
                    .accessibilityLabel("\(target.title) selection")
                    .accessibilityIdentifier("triomesh.target.\(target.rawValue)")
                }
                Button {
                    workspace.setSnap(!workspace.viewport.snapEnabled)
                } label: {
                    Text(workspace.viewport.snapEnabled ? "SNAP" : "FREE")
                        .font(.system(size: 9, weight: .bold, design: .monospaced))
                        .frame(width: 48, height: 28)
                        .foregroundStyle(workspace.viewport.snapEnabled ? StudioPalette.textPrimary : StudioPalette.textSecondary)
                        .background(
                            workspace.viewport.snapEnabled ? StudioPalette.pressed : StudioPalette.panel,
                            in: RoundedRectangle(cornerRadius: 7)
                        )
                }
                .accessibilityLabel(workspace.viewport.snapEnabled ? "Snap on" : "Snap off")
                .accessibilityIdentifier("triomesh.toggle.snap")
                Button {
                    workspace.frameSelection()
                } label: {
                    Image(systemName: "scope")
                        .font(.system(size: 12, weight: .semibold))
                        .frame(width: 32, height: 28)
                        .foregroundStyle(StudioPalette.textPrimary)
                        .background(StudioPalette.panel, in: RoundedRectangle(cornerRadius: 7))
                }
                .disabled(workspace.selectedObject == nil)
                .accessibilityLabel("Frame selection")
            }
            HStack(spacing: 6) {
                ForEach(ViewportBackground.allCases) { background in
                    Button {
                        workspace.setBackground(background)
                    } label: {
                        Text(background.title)
                            .font(.system(size: 9, weight: .bold, design: .monospaced))
                            .frame(maxWidth: .infinity)
                            .frame(height: 28)
                            .foregroundStyle(workspace.viewport.background == background ? StudioPalette.textPrimary : StudioPalette.textSecondary)
                            .background(
                                workspace.viewport.background == background ? StudioPalette.accent : StudioPalette.panel,
                                in: RoundedRectangle(cornerRadius: 7)
                            )
                    }
                    .accessibilityLabel("\(background.title) background")
                }
                Button {
                    workspace.setSculpt(!workspace.sculptEnabled)
                } label: {
                    Text(workspace.sculptEnabled ? "SCULPT" : "ORBIT")
                        .font(.system(size: 9, weight: .bold, design: .monospaced))
                        .frame(width: 64, height: 28)
                        .foregroundStyle(workspace.sculptEnabled ? StudioPalette.textPrimary : StudioPalette.textSecondary)
                        .background(workspace.sculptEnabled ? StudioPalette.accent : StudioPalette.panel, in: RoundedRectangle(cornerRadius: 7))
                }
                .accessibilityLabel(workspace.sculptEnabled ? "Sculpt on" : "Orbit")
                .accessibilityIdentifier("triomesh.toggle.sculpt")
            }
        }
    }

    private var toolbar: some View {
        HStack(spacing: 7) {
            ForEach(PrimitiveKind.allCases) { kind in
                Button {
                    workspace.addPrimitive(kind)
                } label: {
                    Label(kind.title, systemImage: kind.symbol)
                        .font(.system(size: 11, weight: .semibold))
                        .frame(maxWidth: .infinity)
                        .frame(height: 42)
                        .foregroundStyle(StudioPalette.textPrimary)
                        .background(StudioPalette.accent, in: RoundedRectangle(cornerRadius: 9))
                }
                .accessibilityLabel("Add \(kind.title)")
                .accessibilityIdentifier("triomesh.add.\(kind.rawValue)")
            }

            Button(action: workspace.resetCamera) {
                Image(systemName: "viewfinder")
                    .font(.system(size: 15, weight: .semibold))
                    .frame(width: 42, height: 42)
                    .foregroundStyle(.white)
                    .background(StudioPalette.panel, in: RoundedRectangle(cornerRadius: 9))
            }
            .accessibilityLabel("Reset camera")
        }
        .padding(8)
        .background(StudioPalette.chromeBottom, in: RoundedRectangle(cornerRadius: 12))
    }

    private var hierarchy: some View {
        VStack(alignment: .leading, spacing: 10) {
            panelHeading("SCENE", detail: "\(workspace.objects.count) ITEMS")
            ScrollView {
                LazyVStack(spacing: 4) {
                    ForEach(workspace.objects) { item in
                        Button {
                            workspace.select(item.id)
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: item.kind.symbol)
                                    .frame(width: 18)
                                Text(item.name).lineLimit(1)
                                Spacer(minLength: 0)
                            }
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(workspace.selectedID == item.id ? .white : StudioPalette.textSecondary)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 10)
                            .background(
                                workspace.selectedID == item.id ? StudioPalette.pressed.opacity(0.28) : Color.clear,
                                in: RoundedRectangle(cornerRadius: 7)
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            Spacer(minLength: 0)
        }
        .padding(10)
        .background(StudioPalette.panel, in: RoundedRectangle(cornerRadius: 12))
    }

    private var inspector: some View {
        VStack(alignment: .leading, spacing: 12) {
            panelHeading("INSPECTOR", detail: "OBJECT")
            if let item = workspace.selectedObject {
                Text("NAME")
                    .font(.system(size: 9, weight: .bold, design: .monospaced))
                    .foregroundStyle(StudioPalette.textSecondary)

                TextField(
                    "Object name",
                    text: Binding(
                        get: { workspace.selectedObject?.name ?? item.name },
                        set: { workspace.renameSelected($0) }
                    ),
                    onEditingChanged: { editing in
                        if editing {
                            workspace.beginContinuousEdit()
                        } else {
                            workspace.endContinuousEdit()
                        }
                    }
                )
                .font(.system(size: 12))
                .textFieldStyle(.roundedBorder)
                .tint(StudioPalette.accent)
                .background(StudioPalette.input, in: RoundedRectangle(cornerRadius: 7))

                HStack {
                    Text("TYPE")
                    Spacer()
                    Text(item.kind.title.uppercased())
                        .foregroundStyle(StudioPalette.textBody)
                }
                .font(.system(size: 10, weight: .semibold, design: .monospaced))

                ForEach(MaterialChannel.allCases) { channel in
                    HStack(spacing: 8) {
                        Text(channel.rawValue)
                            .font(.system(size: 9, weight: .bold, design: .monospaced))
                            .foregroundStyle(StudioPalette.textSecondary)
                            .frame(width: 48, alignment: .leading)
                        Slider(
                            value: Binding(
                                get: { Double(workspace.materialValue(channel)) },
                                set: { workspace.setMaterial(channel, value: Float($0)) }
                            ),
                            in: 0...1,
                            onEditingChanged: { editing in
                                if editing {
                                    workspace.beginContinuousEdit()
                                } else {
                                    workspace.endContinuousEdit()
                                }
                            }
                        )
                        .tint(StudioPalette.accent)
                    }
                }

                HStack(spacing: 6) {
                    modelButton("EXTRUDE", action: workspace.extrudeSelection)
                    modelButton("INSET", action: workspace.insetSelection)
                }
                .disabled(workspace.selectedTriangles.isEmpty)
                modelButton("BEVEL", action: workspace.bevelSelection)
                    .disabled(workspace.selectedTriangles.isEmpty)
                modelButton("SUBDIV", action: workspace.subdivideSelection)
                    .disabled(workspace.selectedObject == nil)
                modelButton("EDGE", action: workspace.bevelSelectedEdge)
                    .disabled(workspace.selectedEdge == nil)
                HStack(spacing: 6) {
                    modelButton("SMOOTH", action: workspace.smoothSelection)
                    modelButton("INFLATE", action: workspace.inflateSelection)
                }
                .disabled(workspace.selectedObject == nil)
                if workspace.selectedVertex != nil {
                    ForEach(0..<3, id: \.self) { axis in
                        HStack(spacing: 8) {
                            Text(["VX", "VY", "VZ"][axis])
                                .font(.system(size: 9, weight: .bold, design: .monospaced))
                                .foregroundStyle(StudioPalette.textSecondary)
                                .frame(width: 28, alignment: .leading)
                            Slider(
                                value: Binding(
                                    get: { Double(workspace.selectedVertexValue(axis)) },
                                    set: { workspace.moveSelectedVertex(axis: axis, value: Float($0)) }
                                ),
                                in: -2...2,
                                onEditingChanged: { editing in
                                    if editing { workspace.beginContinuousEdit() } else { workspace.endContinuousEdit() }
                                }
                            )
                            .tint(StudioPalette.accent)
                        }
                    }
                }

                Divider().overlay(StudioPalette.divider)

                ForEach(TransformChannel.allCases) { channel in
                    transformControls(for: item, channel: channel)
                }

                Divider().overlay(StudioPalette.divider)

                HStack(spacing: 8) {
                    Button(action: workspace.duplicateSelected) {
                        Label("Duplicate", systemImage: "plus.square.on.square")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .tint(StudioPalette.accent)
                    .accessibilityIdentifier("triomesh.action.duplicate")
                    .keyboardShortcut("d", modifiers: .command)

                    Button(role: .destructive, action: workspace.deleteSelected) {
                        Image(systemName: "trash")
                            .frame(width: 38, height: 32)
                    }
                    .buttonStyle(.bordered)
                    .accessibilityLabel("Delete object")
                    .accessibilityIdentifier("triomesh.action.delete")
                }
                Spacer(minLength: 0)
            } else {
                ContentUnavailableView(
                    "No Selection",
                    systemImage: "cube.transparent",
                    description: Text("Select an object in the scene hierarchy.")
                )
                Spacer()
            }
        }
        .font(.system(size: 12))
        .buttonStyle(.plain)
        .padding(12)
        .background(StudioPalette.panel, in: RoundedRectangle(cornerRadius: 12))
    }

    private func transformControls(for item: SceneObject, channel: TransformChannel) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(channel.rawValue)
                .font(.system(size: 9, weight: .bold, design: .monospaced))
                .tracking(0.8)
                .foregroundStyle(StudioPalette.textSecondary)

            ForEach(0..<3, id: \.self) { axis in
                HStack(spacing: 8) {
                    Text(["X", "Y", "Z"][axis])
                        .font(.system(size: 9, weight: .bold, design: .monospaced))
                        .foregroundStyle(StudioPalette.textSecondary)
                        .frame(width: 12)

                    Slider(
                        value: Binding(
                            get: {
                                Double(workspace.transformValue(id: item.id, channel: channel, axis: axis))
                            },
                            set: {
                                workspace.setTransform(id: item.id, channel: channel, axis: axis, value: Float($0))
                            }
                        ),
                        in: channel.range,
                        onEditingChanged: { editing in
                            if editing {
                                workspace.beginContinuousEdit()
                            } else {
                                workspace.endContinuousEdit()
                            }
                        }
                    )
                    .tint(StudioPalette.accent)

                    let value = Double(workspace.transformValue(id: item.id, channel: channel, axis: axis))
                    Text((channel == .rotation ? String(format: "%.0f", value) : String(format: "%.2f", value)) + channel.suffix)
                    .font(.system(size: 9, weight: .medium, design: .monospaced))
                    .foregroundStyle(.white)
                    .frame(width: 48, alignment: .trailing)
                    .monospacedDigit()
                }
            }
        }
    }

    private var compactObjectStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 7) {
                ForEach(workspace.objects) { item in
                    Button {
                        workspace.select(item.id)
                    } label: {
                        Label(item.name, systemImage: item.kind.symbol)
                            .font(.system(size: 10, weight: .semibold))
                            .lineLimit(1)
                            .foregroundStyle(workspace.selectedID == item.id ? .white : StudioPalette.textSecondary)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 8)
                            .background(
                                workspace.selectedID == item.id ? StudioPalette.pressed.opacity(0.3) : StudioPalette.panel,
                                in: Capsule()
                            )
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private var footer: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(workspace.autosaveError == nil ? StudioPalette.success : StudioPalette.error)
                .frame(width: 6, height: 6)
            Text(workspace.autosaveError == nil
                 ? (workspace.lastSavedAt == nil ? "LOCAL AUTOSAVE READY" : "SAVED LOCALLY")
                 : "AUTOSAVE ERROR")
            Spacer()
            Text(workspace.isEngineReady ? "NATIVE ENGINE" : "ENGINE OFFLINE")
                .foregroundStyle(workspace.isEngineReady ? StudioPalette.textSecondary : StudioPalette.error)
            Text("·")
            Text("\(workspace.objects.count) OBJECT\(workspace.objects.count == 1 ? "" : "S")")
        }
        .font(.system(size: 9, weight: .medium, design: .monospaced))
        .tracking(0.7)
        .foregroundStyle(StudioPalette.textBody)
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(StudioPalette.chromeBottom, in: RoundedRectangle(cornerRadius: 9))
    }

    private func panelHeading(_ title: String, detail: String) -> some View {
        HStack {
            Text(title)
                .font(.system(size: 10, weight: .bold, design: .monospaced))
                .tracking(0.8)
            Spacer(minLength: 4)
            Text(detail)
                .font(.system(size: 8, weight: .medium, design: .monospaced))
                .foregroundStyle(StudioPalette.textSecondary)
        }
        .foregroundStyle(.white)
    }

    private func handleOpenURL(_ url: URL) {
        let hasAccess = url.startAccessingSecurityScopedResource()
        defer {
            if hasAccess {
                url.stopAccessingSecurityScopedResource()
            }
        }
        do {
            if url.pathExtension.lowercased() == "obj" {
                let text = try String(contentsOf: url, encoding: .utf8)
                try workspace.importOBJ(text)
                presentAlert("OBJ imported", "The OBJ file was imported successfully.")
            } else {
                try workspace.openProject(at: url)
                presentAlert("Project opened", "The TRIOMESH project was loaded successfully.")
            }
        } catch {
            presentAlert("Open failed", error.localizedDescription)
        }
    }

    private func importResult(_ result: Result<[URL], Error>) {
        do {
            let urls = try result.get()
            guard let url = urls.first else { return }
            let hasAccess = url.startAccessingSecurityScopedResource()
            defer {
                if hasAccess {
                    url.stopAccessingSecurityScopedResource()
                }
            }
            let data = try Data(contentsOf: url)
            try workspace.importProject(from: data)
            presentAlert("Project opened", "The TRIOMESH project was loaded successfully.")
        } catch {
            presentAlert("Import failed", error.localizedDescription)
        }
    }

    private func modelButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 9, weight: .bold, design: .monospaced))
                .frame(maxWidth: .infinity)
                .frame(height: 30)
                .foregroundStyle(StudioPalette.textPrimary)
                .background(StudioPalette.input, in: RoundedRectangle(cornerRadius: 7))
        }
        .accessibilityLabel(title.capitalized)
    }

    private func shareText(_ text: String?, filename: String, empty: String) {
        guard let text, !text.isEmpty else {
            presentAlert("Export failed", empty)
            return
        }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(filename)
        do {
            try text.data(using: .utf8)?.write(to: url, options: .atomic)
            shareItem = ShareItem(items: [url])
        } catch {
            presentAlert("Export failed", error.localizedDescription)
        }
    }

    private func importOBJResult(_ result: Result<[URL], Error>) {
        do {
            let urls = try result.get()
            guard let url = urls.first else { return }
            let hasAccess = url.startAccessingSecurityScopedResource()
            defer {
                if hasAccess { url.stopAccessingSecurityScopedResource() }
            }
            let text = try String(contentsOf: url, encoding: .utf8)
            try workspace.importOBJ(text)
        } catch {
            presentAlert("Import failed", error.localizedDescription)
        }
    }

    private func presentAlert(_ title: String, _ message: String) {
        alertTitle = title
        alertMessage = message
        showingAlert = true
    }
}

private struct ShareItem: Identifiable {
    let id = UUID()
    let items: [Any]
}

private struct ActivityView: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

private struct CatalogSheet: View {
    let title: String
    let entries: [CatalogEntry]
    let open: (CatalogEntry) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List(entries) { entry in
                Button(entry.name) { open(entry) }
                    .font(.system(size: 15, weight: .semibold))
            }
            .overlay {
                if entries.isEmpty {
                    Text(title == "ASSETS" ? "No saved meshes yet." : "No project files yet.")
                        .font(.system(size: 13, weight: .medium, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle(title)
            .toolbar {
                Button("Close") { dismiss() }
            }
        }
    }
}

private struct ARPreview: UIViewControllerRepresentable {
    let objects: [RenderObjectState]

    func makeUIViewController(context: Context) -> ARPreviewController {
        ARPreviewController(objects: objects)
    }

    func updateUIViewController(_ controller: ARPreviewController, context: Context) {}
}

private final class ARPreviewController: UIViewController {
    private let objects: [RenderObjectState]
    private let sceneView = ARSCNView(frame: .zero)

    init(objects: [RenderObjectState]) {
        self.objects = objects
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        return nil
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        let close = UIButton(type: .system)
        close.setTitle("Close", for: .normal)
        close.setTitleColor(.white, for: .normal)
        close.addTarget(self, action: #selector(closePreview), for: .touchUpInside)
        close.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(close)
        NSLayoutConstraint.activate([
            close.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 12),
            close.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16)
        ])

        guard ARWorldTrackingConfiguration.isSupported else {
            let label = UILabel()
            label.text = "AR needs a device with world tracking."
            label.textColor = .white
            label.font = .monospacedSystemFont(ofSize: 13, weight: .medium)
            label.numberOfLines = 0
            label.textAlignment = .center
            label.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(label)
            NSLayoutConstraint.activate([
                label.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 24),
                label.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -24),
                label.centerYAnchor.constraint(equalTo: view.centerYAnchor)
            ])
            return
        }

        sceneView.frame = view.bounds
        sceneView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.insertSubview(sceneView, at: 0)
        let scene = SCNScene()
        for object in objects {
            let source = SCNGeometrySource(vertices: object.mesh.vertices.map {
                SCNVector3($0.x, $0.y, $0.z)
            })
            let indexData = object.mesh.indices.withUnsafeBytes { Data($0) }
            let element = SCNGeometryElement(
                data: indexData,
                primitiveType: .triangles,
                primitiveCount: object.mesh.indices.count / 3,
                bytesPerIndex: MemoryLayout<UInt32>.size
            )
            let geometry = SCNGeometry(sources: [source], elements: [element])
            geometry.firstMaterial?.diffuse.contents = UIColor(
                red: CGFloat(object.color.x),
                green: CGFloat(object.color.y),
                blue: CGFloat(object.color.z),
                alpha: 1
            )
            let node = SCNNode(geometry: geometry)
            node.simdTransform = object.modelMatrix
            node.position.z -= 0.6
            scene.rootNode.addChildNode(node)
        }
        sceneView.scene = scene
        let configuration = ARWorldTrackingConfiguration()
        configuration.planeDetection = [.horizontal]
        sceneView.session.run(configuration)
    }

    @objc private func closePreview() {
        sceneView.session.pause()
        dismiss(animated: true)
    }
}
