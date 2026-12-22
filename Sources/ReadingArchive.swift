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
struct ReadingRecord: Codable, Identifiable {
    let relativePath: String
    var pageIndex: Int = 0
    var pageCount: Int = 0
    var viewedAt: Date?
    var status: ReadStatus = .unread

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
    var readerWasOpen: Bool?
    var resumePath: String? { readerWasOpen == true ? lastOpened : nil }

    mutating func closedReader() {
        readerWasOpen = false
    }

    mutating func opened(_ path: String, pageCount: Int, now: Date = Date()) -> Int {
        var record = records[path] ?? ReadingRecord(relativePath: path)
        record.pageCount = max(1, pageCount)
        record.pageIndex = min(max(0, record.pageIndex), record.pageCount - 1)
        record.viewedAt = now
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
        record.viewedAt = now
        if record.status != .read {
            record.status = ReadingStorage.autoRead && pageIndex == pageCount - 1 ? .read : .reading
        }
        records[path] = record
        lastOpened = path
        readerWasOpen = true
    }

    mutating func mark(_ path: String, status: ReadStatus) {
        var record = records[path] ?? ReadingRecord(relativePath: path)
        record.status = status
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
        guard let last = parts.last, parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." && !$0.contains("\0") }),
              (last as NSString).pathExtension.lowercased() == "pdf" else { return nil }
        return parts
    }
}
