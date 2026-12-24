import Foundation
import CryptoKit

struct FavoriteRecord: Codable, Identifiable, Equatable {
    let id: UUID
    var relativePath: String
    let isFolder: Bool
    let addedAt: Date
    var bookmark: Data?
    var resourceID: String?
    var byteSize: Int?
    var digest: String?
    var name: String { relativePath.components(separatedBy: "/").last ?? relativePath }
    var parentName: String { relativePath.components(separatedBy: "/").dropLast().joined(separator: " / ") }
}

// A scan is a snapshot of actual PDFs, not of old history entries.
struct LibraryInventory {
    var entries: [FolderEntry] = []
    var incomplete = false
    var scannedAt = Date()
}

struct ReadingTotals {
    var unread = 0
    var reading = 0
    var read = 0
    var total: Int { unread + reading + read }
    var rate: Double { total == 0 ? 0 : Double(read) / Double(total) }
    mutating func add(_ status: ReadStatus) {
        switch status {
        case .unread: unread += 1
        case .reading: reading += 1
        case .read: read += 1
        }
    }
    mutating func add(_ other: ReadingTotals) {
        unread += other.unread; reading += other.reading; read += other.read
    }
}

struct FavoriteResolution {
    let original: FavoriteRecord
    let found: FavoriteRecord?
}

enum LibraryFiles {
    private static let keys: Set<URLResourceKey> = [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .fileResourceIdentifierKey, .volumeIdentifierKey]

    static func relative(_ url: URL, root: URL) -> String? {
        let base = root.standardizedFileURL.pathComponents
        let full = url.standardizedFileURL.pathComponents
        guard full.count >= base.count, Array(full.prefix(base.count)) == base else { return nil }
        return full.dropFirst(base.count).joined(separator: "/")
    }

    static func checkedURL(_ relative: String, root: URL, folder: Bool) throws -> URL {
        var current = root
        if relative.isEmpty {
            guard folder else { throw FolderError.invalidPath }
            return current
        }
        let parts = relative.components(separatedBy: "/")
        for (index, part) in parts.enumerated() {
            guard !part.isEmpty, part != ".", part != "..", !part.contains("\0") else { throw FolderError.invalidPath }
            current = current.appendingPathComponent(part)
            let info = try current.resourceValues(forKeys: keys)
            guard info.isSymbolicLink != true else { throw FolderError.invalidPath }
            if index < parts.count - 1 || folder {
                guard info.isDirectory == true else { throw FolderError.invalidPath }
            } else {
                guard info.isRegularFile == true, current.pathExtension.lowercased() == "pdf" else { throw FolderError.invalidPath }
            }
        }
        return current
    }

    static func scan(_ folder: URL) throws -> LibraryInventory {
        var result = LibraryInventory()
        var pending = [folder]
        let scanKeys: Set<URLResourceKey> = [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey, .isPackageKey, .fileSizeKey]
        // Avoid holding a coordinated read on the root for a deep scan.
        while let next = pending.popLast() {
            do {
                let batch: ([FolderEntry], [URL], Bool) = try autoreleasepool {
                    try FileReader.coordinated(next) { actual in
                        var entries: [FolderEntry] = []
                        var directories: [URL] = []
                        var incomplete = false
                        let urls = try FileManager.default.contentsOfDirectory(at: actual, includingPropertiesForKeys: Array(scanKeys), options: [.skipsHiddenFiles])
                        for url in urls {
                            do {
                                let values = try url.resourceValues(forKeys: scanKeys)
                                if values.isSymbolicLink == true { continue }
                                let mapped = next.appendingPathComponent(url.lastPathComponent, isDirectory: values.isDirectory == true)
                                if values.isDirectory == true {
                                    entries.append(FolderEntry(url: mapped, isFolder: true))
                                    if values.isPackage != true { directories.append(mapped) }
                                } else if values.isRegularFile == true, url.pathExtension.lowercased() == "pdf" {
                                    entries.append(FolderEntry(url: mapped, isFolder: false, byteSize: values.fileSize))
                                }
                            } catch { incomplete = true }
                        }
                        return (entries, directories, incomplete)
                    }
                }
                result.entries.append(contentsOf: batch.0)
                pending.append(contentsOf: batch.1)
                result.incomplete = result.incomplete || batch.2
            } catch {
                if next == folder { throw error }
                result.incomplete = true
            }
        }
        result.scannedAt = Date()
        return result
    }

    private static func identity(_ value: Any?) -> String? {
        // Only encode resource-ID types whose representations are stable.
        if let number = value as? NSNumber { return "number:" + number.stringValue }
        if let data = value as? Data { return "data:" + data.base64EncodedString() }
        if let uuid = value as? UUID { return "uuid:" + uuid.uuidString }
        if let string = value as? String { return "string:" + string }
        return nil
    }

    static func resourceID(_ url: URL) -> String? {
        if let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
           let device = attrs[.systemNumber] as? NSNumber,
           let inode = attrs[.systemFileNumber] as? NSNumber {
            return "fs:" + device.stringValue + "/" + inode.stringValue
        }
        guard let info = try? url.resourceValues(forKeys: keys),
              let file = identity(info.fileResourceIdentifier), let volume = identity(info.volumeIdentifier) else { return nil }
        return volume + "/" + file
    }

    private static func sha256(_ url: URL) throws -> String {
        try FileReader.coordinated(url) { actual in
            let handle = try FileHandle(forReadingFrom: actual)
            defer { try? handle.close() }
            var hash = SHA256()
            while let chunk = try handle.read(upToCount: 1024 * 1024), !chunk.isEmpty { hash.update(data: chunk) }
            return hash.finalize().map { String(format: "%02x", $0) }.joined()
        }
    }

    static func register(_ relative: String, root: URL, folder: Bool, hashContent: Bool = true) throws -> FavoriteRecord {
        let url = try checkedURL(relative, root: root, folder: folder)
        let info = try url.resourceValues(forKeys: keys)
        return FavoriteRecord(id: UUID(), relativePath: relative, isFolder: folder, addedAt: Date(),
            bookmark: try? url.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil),
            resourceID: resourceID(url), byteSize: folder ? nil : info.fileSize,
            digest: folder || !hashContent ? nil : (try? sha256(url)))
    }

    private static func relocated(_ favorite: FavoriteRecord, url: URL, relative: String) -> FavoriteRecord {
        var result = favorite
        result.relativePath = relative
        result.resourceID = resourceID(url) ?? favorite.resourceID
        if let data = try? url.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil) { result.bookmark = data }
        return result
    }

    static func resolve(_ favorites: [FavoriteRecord], root: URL, inventory: LibraryInventory?) -> [FavoriteResolution] {
        var hashCache: [URL: String] = [:]
        // Never guess by filename alone. Bookmarks and filesystem identities are
        // preferred; exact-content fallback requires a unique match in a full scan.
        return favorites.map { favorite in
            func valid(_ url: URL, moved: Bool, fromBookmark: Bool) -> URL? {
                guard let rel = relative(url, root: root), let checked = try? checkedURL(rel, root: root, folder: favorite.isFolder) else { return nil }
                if let expected = favorite.resourceID, let actual = resourceID(checked) {
                    if expected == actual { return checked }
                    if let info = try? checked.resourceValues(forKeys: keys), let file = identity(info.fileResourceIdentifier), let volume = identity(info.volumeIdentifier), expected == volume + "/" + file { return checked }
                    guard !favorite.isFolder, let digest = favorite.digest, (try? sha256(checked)) == digest else { return nil }
                } else if !favorite.isFolder, let digest = favorite.digest, moved || !fromBookmark {
                    guard (try? sha256(checked)) == digest else { return nil }
                }
                return checked
            }
            let originalURL = favorite.relativePath.components(separatedBy: "/").reduce(root) { $0.appendingPathComponent($1) }
            if let bookmark = favorite.bookmark {
                var stale = false
                if let resolved = try? URL(resolvingBookmarkData: bookmark, options: [.withoutUI], relativeTo: nil, bookmarkDataIsStale: &stale),
                   let url = valid(resolved, moved: relative(resolved, root: root) != favorite.relativePath, fromBookmark: true),
                   let rel = relative(url, root: root) {
                    let found = rel == favorite.relativePath && !stale ? favorite : relocated(favorite, url: url, relative: rel)
                    return FavoriteResolution(original: favorite, found: found)
                }
            }
            if let url = valid(originalURL, moved: false, fromBookmark: false) {
                let found = favorite.bookmark == nil ? relocated(favorite, url: url, relative: favorite.relativePath) : favorite
                return FavoriteResolution(original: favorite, found: found)
            }
            guard let inventory, !inventory.incomplete else { return FavoriteResolution(original: favorite, found: nil) }
            let candidates = inventory.entries.filter { $0.isFolder == favorite.isFolder }
            if let expected = favorite.resourceID {
                let matches = candidates.filter { resourceID($0.url) == expected }
                if matches.count == 1, let url = matches.first?.url, let rel = relative(url, root: root) {
                    return FavoriteResolution(original: favorite, found: relocated(favorite, url: url, relative: rel))
                }
                if matches.count > 1 { return FavoriteResolution(original: favorite, found: nil) }
            }
            if !favorite.isFolder, let digest = favorite.digest, let size = favorite.byteSize {
                var matches: [URL] = []
                var failed = false
                for candidate in candidates where candidate.byteSize == size || candidate.byteSize == nil {
                    if hashCache[candidate.url] == nil {
                        do { hashCache[candidate.url] = try sha256(candidate.url) } catch { failed = true }
                    }
                    if hashCache[candidate.url] == digest { matches.append(candidate.url) }
                    if matches.count > 1 { break }
                }
                if !failed, matches.count == 1, let url = matches.first, let rel = relative(url, root: root) {
                    return FavoriteResolution(original: favorite, found: relocated(favorite, url: url, relative: rel))
                }
            }
            return FavoriteResolution(original: favorite, found: nil)
        }
    }
}
