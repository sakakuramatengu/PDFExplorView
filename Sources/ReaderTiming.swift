import Foundation

// In-memory diagnostics only. No filenames, passwords or persistent log files.
final class ReaderTiming: @unchecked Sendable {
    static let shared = ReaderTiming()
    private let lock = NSLock()
    private var token = UUID()
    private var start = ProcessInfo.processInfo.systemUptime
    private var lines: [String] = []
    func begin() -> UUID {
        lock.lock(); defer { lock.unlock() }
        token = UUID()
        start = ProcessInfo.processInfo.systemUptime
        lines = []
        return token
    }
    func note(_ id: UUID, _ message: String) {
        lock.lock(); defer { lock.unlock() }
        guard token == id, lines.count < 20 else { return }
        let elapsed = ProcessInfo.processInfo.systemUptime - start
        lines.append(String(format: "%.2f秒 ", elapsed) + message)
    }
    var report: String {
        lock.lock(); defer { lock.unlock() }
        return lines.isEmpty ? "未計測" : "Ver3.0.12 閲覧計測（開始からの累積時間）\n" + lines.joined(separator: "\n")
    }
}
