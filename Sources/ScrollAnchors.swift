import Foundation

// Non-observable on purpose: scrolling must not invalidate the TabView.
// Keep existing stored anchors and write only after a short pause.
@MainActor
final class ScrollAnchors {
    static let shared = ScrollAnchors()
    private let key = "pdfexplorview.scrollAnchors.v1"
    private var values: [String: String]
    private var dirty = false
    private var pending: Task<Void, Never>?

    private init() {
        if let data = UserDefaults.standard.data(forKey: key),
           let saved = try? JSONDecoder().decode([String: String].self, from: data) {
            values = saved
        } else { values = [:] }
    }

    func anchor(for context: String) -> String? { values[context] }
    func snapshot() -> [String: String] { values }
    func replace(_ restored: [String: String]) {
        pending?.cancel()
        values = restored
        dirty = true
        flush()
    }

    func record(_ anchor: String, for context: String) {
        guard values[context] != anchor else { return }
        values[context] = anchor
        dirty = true
        pending?.cancel()
        pending = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 650_000_000)
            guard !Task.isCancelled else { return }
            self.flush()
        }
    }

    func flush() {
        pending?.cancel()
        pending = nil
        guard dirty else { return }
        if let data = try? JSONEncoder().encode(values) {
            UserDefaults.standard.set(data, forKey: key)
            dirty = false
        }
    }
}
