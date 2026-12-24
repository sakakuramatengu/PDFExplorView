import SwiftUI
import UniformTypeIdentifiers

// Only internal BookExView drag sessions are accepted. The provider contains
// a random session token (never a file URL or contents).
struct BrowserMoveDrag {
    static let type = UTType.data
    let token = UUID().uuidString
    let items: [FolderEntry]
    let sourceFolder: String
    let rootKey: String

    func provider() -> NSItemProvider {
        let result = NSItemProvider()
        result.registerDataRepresentation(forTypeIdentifier: Self.type.identifier, visibility: .ownProcess) { handler in
            handler(Data(token.utf8), nil)
            return nil
        }
        return result
    }
}

struct BrowserDropTarget: ViewModifier {
    let enabled: () -> Bool
    let hover: (() -> Void)?
    let receive: (String) -> Void
    @State private var highlighted = false
    @State private var hoverTask: Task<Void, Never>?

    func body(content: Content) -> some View {
        content
            .background(highlighted ? Color.accentColor.opacity(0.16) : Color.clear, in: RoundedRectangle(cornerRadius: 6))
            .onDrop(of: [BrowserMoveDrag.type], delegate: Delegate(enabled: enabled, enter: enter, exit: exit, receive: receive))
            .onDisappear { exit() }
    }
    private func enter() {
        highlighted = true
        hoverTask?.cancel()
        guard let hover else { return }
        hoverTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 750_000_000)
            guard !Task.isCancelled, enabled() else { return }
            hover()
        }
    }
    private func exit() {
        highlighted = false
        hoverTask?.cancel()
        hoverTask = nil
    }

    private struct Delegate: DropDelegate {
        let enabled: () -> Bool
        let enter: () -> Void
        let exit: () -> Void
        let receive: (String) -> Void
        func validateDrop(info: DropInfo) -> Bool { enabled() }
        func dropEntered(info: DropInfo) { if enabled() { enter() } }
        func dropExited(info: DropInfo) { exit() }
        func dropUpdated(info: DropInfo) -> DropProposal? {
            DropProposal(operation: enabled() ? .move : .forbidden)
        }
        func performDrop(info: DropInfo) -> Bool {
            exit()
            guard enabled(), let provider = info.itemProviders(for: [BrowserMoveDrag.type]).first else { return false }
            provider.loadDataRepresentation(forTypeIdentifier: BrowserMoveDrag.type.identifier) { data, _ in
                guard let data, let token = String(data: data, encoding: .utf8) else { return }
                DispatchQueue.main.async { receive(token) }
            }
            return true
        }
    }
}

// Explicit scroll zones supplement the system drag scrolling, for both layouts.
// They only occupy a narrow strip while a move session is present.
struct BrowserDragScrollEdge: View {
    let down: Bool
    let scroll: () -> Void
    @State private var task: Task<Void, Never>?
    @State private var active = false

    var body: some View {
        Rectangle().fill(active ? Color.accentColor.opacity(0.18) : Color.clear)
            .contentShape(Rectangle())
            .onDrop(of: [BrowserMoveDrag.type], delegate: EdgeDelegate(start: start, stop: stop))
            .onDisappear { stop() }
    }
    private func start() {
        active = true
        task?.cancel()
        task = Task { @MainActor in
            while !Task.isCancelled {
                scroll()
                try? await Task.sleep(nanoseconds: 230_000_000)
            }
        }
    }
    private func stop() {
        active = false
        task?.cancel()
        task = nil
    }
    private struct EdgeDelegate: DropDelegate {
        let start: () -> Void
        let stop: () -> Void
        func dropEntered(info: DropInfo) { start() }
        func dropExited(info: DropInfo) { stop() }
        func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: .move) }
        func performDrop(info: DropInfo) -> Bool { stop(); return false }
    }
}
