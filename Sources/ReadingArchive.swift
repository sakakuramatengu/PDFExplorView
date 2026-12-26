import Foundation

enum ReadStatus: String, Codable {
    case unread, reading, read

    var title: String {
        switch self {
        case .unread: return "未読"
        case .reading: return "閲覧中"
        case .read: return "既読"
        }
    }
}

// Relative paths distinguish identically named PDFs in different folders.
struct ImageVisit: Codable {
    var status: ReadStatus
    var viewedAt: Date?
}

struct ReadingRecord: Codable, Identifiable {
    var relativePath: String
    var pageIndex: Int = 0
    var pageCount: Int = 0
    var viewedAt: Date?
    var status: ReadStatus = .unread
    // Optional fields keep older JSON archives readable. Page visits live
    // inside the book record, never in the book/history counts.
    var imageNames: [String]?
    var imageVisits: [String: ImageVisit]?
    var imageDefaultStatus: ReadStatus?
    var currentImage: String?
    var historyHidden: Bool?
    var readingDays: Set<String>?
    var bookmarks: [PageBookmark]?

    mutating func registerView(_ now: Date) {
        var days = readingDays ?? []
        if let viewedAt { days.insert(ReadingDay.key(viewedAt)) }
        days.insert(ReadingDay.key(now))
        readingDays = days
        historyHidden = false
        viewedAt = now
    }

    var id: String { relativePath }
    var name: String { relativePath.components(separatedBy: "/").last ?? relativePath }
    var parentName: String { relativePath.components(separatedBy: "/").dropLast().joined(separator: " / ") }
}

struct RootReadingHistory: Codable {
    var records: [String: ReadingRecord] = [:]
    var lastOpened: String?

    // Optional so older Ver1.1 archives decode without losing reading history.
    // A missing value is treated as a closed reader.
    // Relative folder components; optional for migration from older releases.
    var lastFolder: [String]?
    var favorites: [FavoriteRecord]?
    var trackedFiles: [FavoriteRecord]?
    var readerWasOpen: Bool?
    var tagNames: Set<String>?
    var pathTags: [String: Set<String>]?
    var resumePath: String? { readerWasOpen == true ? lastOpened : nil }

    // Migrate history only when the destination does not already have a record.
    mutating func relocate(from old: String, to new: String, folder: Bool) {
        guard old != new else { return }
        if !folder {
            let oldParts = old.components(separatedBy: "/")
            let newParts = new.components(separatedBy: "/")
            let oldParent = oldParts.dropLast().joined(separator: "/")
            let newParent = newParts.dropLast().joined(separator: "/")
            if oldParent == newParent, let oldName = oldParts.last, let newName = newParts.last,
               var book = records[oldParent] {
                if let visit = book.imageVisits?.removeValue(forKey: oldName), book.imageVisits?[newName] == nil {
                    book.imageVisits?[newName] = visit
                }
                if let index = book.imageNames?.firstIndex(of: oldName) { book.imageNames?[index] = newName }
                if book.currentImage == oldName { book.currentImage = newName }
                records[oldParent] = book
            }
        }
        let prefix = old + "/"
        func destination(_ path: String) -> String? {
            if folder { return path == old ? new : (path.hasPrefix(prefix) ? new + "/" + String(path.dropFirst(prefix.count)) : nil) }
            return path == old ? new : nil
        }
        for path in Array(records.keys) {
            guard let target = destination(path), records[target] == nil, var record = records[path] else { continue }
            record.relativePath = target
            records[target] = record
            records.removeValue(forKey: path)
        }
        for path in Array((pathTags ?? [:]).keys) {
            guard let target = destination(path), let tags = pathTags?.removeValue(forKey: path) else { continue }
            pathTags?[target, default: []].formUnion(tags)
        }
        if let lastOpened, let target = destination(lastOpened) { self.lastOpened = target }
        if folder, let lastFolder {
            let folderPath = lastFolder.joined(separator: "/")
            if folderPath == old { self.lastFolder = new.components(separatedBy: "/") }
            else if let target = destination(folderPath) { self.lastFolder = target.components(separatedBy: "/") }
        }
    }

    mutating func configureImages(_ path: String, names: [String]) {
        guard var record = records[path] else { return }
        record.imageNames = names
        records[path] = record
    }

    mutating func visitImages(_ path: String, names: [String], current: String, now: Date = Date()) {
        guard var record = records[path] else { return }
        var visits = record.imageVisits ?? [:]
        if ReadingStorage.autoRead, let last = record.imageNames?.last, names.contains(last) {
            record.status = .read
        }
        if let previous = record.currentImage, var visit = visits[previous], visit.status == .reading {
            visit.status = .read
            visits[previous] = visit
        }
        for name in names {
            visits[name] = ImageVisit(status: name == current && record.status != .read ? .reading : .read, viewedAt: now)
        }
        record.currentImage = current
        record.imageVisits = visits
        records[path] = record
    }

    mutating func markImage(_ path: String, name: String, status: ReadStatus) {
        var record = records[path] ?? ReadingRecord(relativePath: path)
        var visits = record.imageVisits ?? [:]
        visits[name] = ImageVisit(status: status, viewedAt: visits[name]?.viewedAt)
        record.imageVisits = visits
        if record.currentImage == name && status != .reading { record.currentImage = nil }
        records[path] = record
    }

    mutating func closedReader() {
        readerWasOpen = false
    }

    mutating func opened(_ path: String, pageCount: Int, now: Date = Date(), nextVolume: Bool = false,
                         restoring: Bool = false, selectedPage: Int? = nil) -> Int {
        var record = records[path] ?? ReadingRecord(relativePath: path)
        let finished = record.viewedAt != nil && record.pageCount > 0 && record.pageIndex >= record.pageCount - 1
        if let selectedPage {
            // An explicitly tapped image always opens at that image.
            record.pageIndex = selectedPage
        } else if !restoring && (record.status == .read || finished || (nextVolume && record.status != .reading)) {
            record.pageIndex = 0
        }
        record.pageCount = max(1, pageCount)
        record.pageIndex = min(max(0, record.pageIndex), record.pageCount - 1)
        record.registerView(now)
        if record.status != .read {
            record.status = ReadingStorage.autoRead && record.pageIndex == record.pageCount - 1 ? .read : .reading
        }
        records[path] = record
        lastOpened = path
        readerWasOpen = true
        return record.pageIndex
    }

    mutating func pageChanged(_ path: String, pageIndex: Int, pageCount: Int, now: Date = Date()) {
        guard pageCount > 0, pageIndex >= 0, pageIndex < pageCount else { return }
        var record = records[path] ?? ReadingRecord(relativePath: path)
        guard record.pageIndex != pageIndex || record.pageCount != pageCount || record.viewedAt == nil else { return }
        record.pageIndex = pageIndex
        record.pageCount = pageCount
        record.registerView(now)
        if record.status != .read {
            record.status = ReadingStorage.autoRead && pageIndex == pageCount - 1 ? .read : .reading
        }
        records[path] = record
        lastOpened = path
        readerWasOpen = true
    }

    mutating func markStatusOnly(_ path: String, status: ReadStatus) {
        var record = records[path] ?? ReadingRecord(relativePath: path)
        record.status = status
        record.imageDefaultStatus = status
        record.currentImage = nil
        record.imageVisits = record.imageVisits?.mapValues { ImageVisit(status: status, viewedAt: $0.viewedAt) }
        records[path] = record
    }

    mutating func mark(_ path: String, status: ReadStatus) {
        var record = records[path] ?? ReadingRecord(relativePath: path)
        record.status = status
        record.imageDefaultStatus = status
        record.currentImage = nil
        record.imageVisits = record.imageVisits?.mapValues { ImageVisit(status: status, viewedAt: $0.viewedAt) }
        if status == .unread {
            record.pageIndex = 0
            // Don't immediately reopen a book the user has explicitly reset.
            if lastOpened == path {
                lastOpened = nil
                closedReader()
            }
        }
        // A manual status change is not a viewing event.
        records[path] = record
    }
}

struct ReadingArchive: Codable {
    var roots: [String: RootReadingHistory] = [:]
    var tagMaster: [String: String]?
    var resolvedTags: [String: String] {
        if let tagMaster { return tagMaster }
        var result = TagDefaults.master
        for history in roots.values {
            for tag in (history.tagNames ?? []).union((history.pathTags ?? [:]).values.reduce(into: Set<String>()) { $0.formUnion($1) }) {
                if result[tag] == nil { result[tag] = "その他" }
            }
        }
        return result
    }
}

// Persistent app-local metadata only. The user's PDFs are never written or copied.
enum ReadingStorage {
    static let restoreSetting = "pdfexplorview.restoreLastPDF.v1"
    private static func archiveURL() throws -> URL {
        let directory = try FileManager.default.url(for: .applicationSupportDirectory,
            in: .userDomainMask, appropriateFor: nil, create: true)
        return directory.appendingPathComponent("PDFExplorView-reading-v1.json", isDirectory: false)
    }

    static func load() throws -> ReadingArchive {
        let url = try archiveURL()
        guard FileManager.default.fileExists(atPath: url.path) else { return ReadingArchive() }
        return try JSONDecoder().decode(ReadingArchive.self, from: Data(contentsOf: url))
    }

    static func save(_ archive: ReadingArchive) throws {
        // Atomic app-local metadata write, including the current page.
        let data = try JSONEncoder().encode(archive)
        try data.write(to: archiveURL(), options: .atomic)
    }

    static var autoRead: Bool {
        UserDefaults.standard.object(forKey: "pdfexplorview.autoRead.v1") as? Bool ?? true
    }

    static var shouldRestore: Bool {
        UserDefaults.standard.object(forKey: restoreSetting) as? Bool ?? true
    }
}

// Safety: stored paths are relative to an explicitly authorized root.
enum RelativePDFPath {
    static func components(_ path: String) -> [String]? {
        let parts = path.components(separatedBy: "/")
        guard !parts.isEmpty, parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." && !$0.contains("\0") }) else { return nil }
        return parts
    }
}

// Serial, coalescing writer. A page turn or folder navigation never waits
// for JSON encoding or an atomic disk write on the main thread.
final class ReadingWriter: @unchecked Sendable {
    private let lock = NSLock()
    private let queue = DispatchQueue(label: "PDFExplorView.historyWriter", qos: .userInitiated)
    private var pending: ReadingArchive?
    private var callbacks: [(Result<Void, Error>) -> Void] = []
    private var running = false

    func enqueue(_ snapshot: ReadingArchive, completion: @escaping (Result<Void, Error>) -> Void) {
        lock.lock()
        pending = snapshot
        callbacks.append(completion)
        let start = !running
        if start { running = true }
        lock.unlock()
        if start { queue.async { self.drain() } }
    }

    private func drain() {
        while true {
            lock.lock()
            guard let snapshot = pending else {
                running = false
                lock.unlock()
                return
            }
            pending = nil
            let done = callbacks
            callbacks.removeAll(keepingCapacity: true)
            lock.unlock()
            let result = Result { try ReadingStorage.save(snapshot) }
            DispatchQueue.main.async { for callback in done { callback(result) } }
        }
    }

    // A lifecycle background task can wait for pending writes without
    // blocking the main thread or the PDF view.
    func whenDrained(_ completion: @escaping () -> Void) {
        queue.async { DispatchQueue.main.async { completion() } }
    }
}


