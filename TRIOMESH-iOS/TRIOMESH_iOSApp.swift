import SwiftUI

@main
struct TRIOMESH_iOSApp: App {
    var body: some Scene {
        WindowGroup {
            ContentView()
                .preferredColorScheme(.dark)
        }
    }
}

// MARK: - Edge dock

/// Transparent edge dock and notch pill, adapted from the A.V.I.R.A. edge/notch bar design.
/// Attach in `ContentView.body` with `.triomeshEdgeDock(workspace)`.
extension View {
    func triomeshEdgeDock(_ workspace: WorkspaceScene) -> some View {
        modifier(TriomeshEdgeDock(workspace: workspace))
    }
}

private struct TriomeshEdgeDock: ViewModifier {
    @ObservedObject var workspace: WorkspaceScene
    @State private var isOpen = false

    func body(content: Content) -> some View {
        content
            .safeAreaInset(edge: .top, spacing: 0) { pill }
            .overlay(alignment: .leading) { dock }
    }

    private var pill: some View {
        let selected = workspace.objects.first { $0.id == workspace.selectedID }?.name
        return Text("\(workspace.objects.count) objects · \(selected ?? "no selection")")
            .font(.caption2.weight(.semibold))
            .lineLimit(1)
            .padding(.vertical, 4)
            .accessibilityIdentifier("triomesh.dock.pill")
    }

    private var dock: some View {
        ViewThatFits(in: .vertical) {
            items
            ScrollView(showsIndicators: false) { items }
        }
        .shadow(color: .black.opacity(0.7), radius: 3)
    }

    private var items: some View {
        VStack(spacing: 0) {
            if isOpen {
                ForEach(PrimitiveKind.allCases) { kind in
                    button("add.\(kind.rawValue)", "Dock: add \(kind.title)", kind.symbol) { workspace.addPrimitive(kind) }
                }
                button("undo", "Dock: undo", "arrow.uturn.backward", enabled: workspace.canUndo) { workspace.undo() }
                button("redo", "Dock: redo", "arrow.uturn.forward", enabled: workspace.canRedo) { workspace.redo() }
                button("duplicate", "Dock: duplicate", "plus.square.on.square", enabled: workspace.selectedID != nil) { workspace.duplicateSelected() }
                button("delete", "Dock: delete", "trash", enabled: workspace.selectedID != nil) { workspace.deleteSelected() }
                button("frame", "Dock: frame selection", "scope", enabled: workspace.selectedID != nil) { workspace.frameSelection() }
                button("reset", "Dock: reset view", "viewfinder") { workspace.resetCamera() }
                button("sculpt", "Dock: sculpt", "scribble.variable", selected: workspace.sculptEnabled) { workspace.setSculpt(!workspace.sculptEnabled) }
            }
            button("toggle", isOpen ? "Close edge dock" : "Open edge dock", isOpen ? "chevron.compact.left" : "chevron.compact.right") {
                isOpen.toggle()
            }
        }
    }

    private func button(
        _ id: String,
        _ label: String,
        _ symbol: String,
        enabled: Bool = true,
        selected: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 18, weight: selected ? .bold : .regular))
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .opacity(enabled ? 1 : 0.35)
        .disabled(!enabled)
        .accessibilityLabel(label)
        .accessibilityIdentifier("triomesh.dock.\(id)")
        .accessibilityAddTraits(selected ? .isSelected : [])
        .hoverEffect(.highlight)
    }
}
