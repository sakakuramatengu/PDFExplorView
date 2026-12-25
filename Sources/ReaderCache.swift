import Foundation

// A cancellation flag shared by the foreground request and its synchronous I/O.
final class ReaderCacheTicket: @unchecked Sendable {
    private let lock = NSLock()
    private var stopped = false
    func cancel() { lock.lock(); stopped = true; lock.unlock() }
    var cancelled: Bool { lock.lock(); defer { lock.unlock() }; return stopped }
    func check() throws { if cancelled { throw CancellationError() } }
}

// Only this app-owned temporary directory is ever removed. A lease keeps the
// file alive while a PDF document or image reader still needs it.
final class ReaderCacheLease: @unchecked Sendable {
    static var base: URL { FileManager.default.temporaryDirectory.appendingPathComponent("BookExView-ReaderCache-v1", isDirectory: true) }
    let directory: URL
    let url: URL
    private init(directory: URL, url: URL) { self.directory = directory; self.url = url }
    deinit { try? FileManager.default.removeItem(at: directory) }
    static func sweepAtLaunch() { try? FileManager.default.removeItem(at: base) }
    static func copy(_ source: URL, ticket: ReaderCacheTicket, progress: (Int64, Int64) -> Void) throws -> ReaderCacheLease {
        try ticket.check()
        let fm = FileManager.default
        let directory = base.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        let target = directory.appendingPathComponent("book").appendingPathExtension(source.pathExtension)
        let lease = ReaderCacheLease(directory: directory, url: target)
        try FileReader.coordinated(source) { actual in
            try ticket.check()
            let values = try actual.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey])
            guard values.isRegularFile == true, values.isSymbolicLink != true else { throw FolderError.invalidPath }
            let total = Int64(values.fileSize ?? 0)
            let free = try? directory.resourceValues(forKeys: [.volumeAvailableCapacityKey]).volumeAvailableCapacity
            if let free, Int64(free) < total + 128 * 1024 * 1024 {
                throw NSError(domain: "BookExView.Cache", code: 1, userInfo: [NSLocalizedDescriptionKey: "一時キャッシュの空き容量が不足しています。設定でNAS一時キャッシュをOFFにすると直接閲覧できます。"])
            }
            guard fm.createFile(atPath: target.path, contents: nil) else { throw CocoaError(.fileWriteUnknown) }
            let input = try FileHandle(forReadingFrom: actual)
            defer { try? input.close() }
            let output = try FileHandle(forWritingTo: target)
            defer { try? output.close() }
            var done: Int64 = 0
            var last = Date.distantPast
            while true {
                try ticket.check()
                guard let data = try input.read(upToCount: 4 * 1024 * 1024), !data.isEmpty else { break }
                try ticket.check()
                try output.write(contentsOf: data)
                done += Int64(data.count)
                if Date().timeIntervalSince(last) >= 0.25 {
                    progress(done, total); last = Date()
                }
            }
            try ticket.check()
            if total > 0 && done != total { throw CocoaError(.fileReadCorruptFile) }
            progress(done, total)
        }
        try ticket.check()
        return lease
    }
}
