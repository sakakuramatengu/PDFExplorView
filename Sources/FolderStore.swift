import Foundation
import Combine
import PDFKit
import UIKit

// Keeps the user-authorized root accessible while browsing or reading a PDF.
// Each successful start has exactly one matching stop.
// Immutable URL lease; background jobs retain it until their I/O completes.
final class FolderAccess: @unchecked Sendable {
    let url: URL
    init(_ url: URL) throws {
        guard url.startAccessingSecurityScopedResource() else {
            throw FolderError.accessDenied
        }
        self.url = url
    }
    deinit { url.stopAccessingSecurityScopedResource() }

    func bookmark() throws -> Data {
        try url.bookmarkData(options: .minimalBookmark,
                             includingResourceValuesForKeys: nil, relativeTo: nil)
    }
}

enum FolderError: LocalizedError {
    case accessDenied, notDirectory, unreadablePDF, lockedPDF, emptyPDF, noResult, invalidPath
    var errorDescription: String? {
        switch self {
        case .accessDenied: return "フォルダへのアクセスが許可されませんでした。フォルダを選択し直してください。"
        case .notDirectory: return "選択した場所はフォルダではありません。"
        case .unreadablePDF: return "PDFを開けませんでした。ファイルが読み取れることを確認してください。"
        case .lockedPDF: return "パスワード付きPDFは今回の検証版では未対応です。"
        case .emptyPDF: return "PDFに表示できるページがありません。"
        case .noResult: return "ファイルを読み取れませんでした。"
        case .invalidPath: return "保存されたPDFの場所が見つからないか、ルート外の場所です。"
        }
    }
}

struct FolderEntry: Identifiable {
    let url: URL
    let isFolder: Bool
    let byteSize: Int?
    init(url: URL, isFolder: Bool, byteSize: Int? = nil) {
        self.url = url
        self.isFolder = isFolder
        self.byteSize = byteSize
    }
    var id: URL { url }
    var name: String { url.lastPathComponent }
}

struct ReaderItem: Identifiable {
    let id = UUID()
    let name: String
    let relativePath: String
    let initialPage: Int
    let document: PDFDocument?
    let imageBook: ImageBook?
    var pageCount: Int { document?.pageCount ?? imageBook?.count ?? 0 }
    // Scope remains retained by the reader, even if the store releases its root.
    let access: FolderAccess
    var cacheLease: ReaderCacheLease? = nil
}

enum FileReader {
    // Coordinate with the system file provider when reading directory contents
    // or opening a document. No write, move, copy or import is performed.
    static func coordinated<T>(_ url: URL, read: (URL) throws -> T) throws -> T {
        var coordinationError: NSError?
        var result: Result<T, Error>?
        let coordinator = NSFileCoordinator(filePresenter: nil)
        coordinator.coordinate(readingItemAt: url, options: [], error: &coordinationError) { actualURL in
            result = Result { try read(actualURL) }
        }
        if let coordinationError { throw coordinationError }
        guard let result else { throw FolderError.noResult }
        return try result.get()
    }

    static func entries(at url: URL) throws -> [FolderEntry] {
        try coordinated(url) { actualURL in
            guard try actualURL.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true else {
                throw FolderError.notDirectory
            }
            let keys: Set<URLResourceKey> = [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]
            let children = try FileManager.default.contentsOfDirectory(
                at: actualURL, includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles]
            )
            return children.compactMap { child -> FolderEntry? in
                // Ignore symbolic links rather than traversing outside the chosen root.
                guard let values = try? child.resourceValues(forKeys: keys),
                      values.isSymbolicLink != true else { return nil }
                if values.isDirectory == true {
                    return FolderEntry(url: child, isFolder: true)
                }
                if BookFormat.isFile(child), values.isRegularFile != false {
                    return FolderEntry(url: child, isFolder: false, byteSize: values.fileSize)
                }
                return nil
            }.sorted { lhs, rhs in
                if lhs.isFolder != rhs.isFolder { return lhs.isFolder }
                let order = lhs.name.localizedStandardCompare(rhs.name)
                if order == .orderedSame { return lhs.url.absoluteString < rhs.url.absoluteString }
                return order == .orderedAscending
            }
        }
    }

    static func pdf(at url: URL) throws -> PDFDocument {
        try coordinated(url) { actualURL in
            guard let doc = PDFDocument(url: actualURL) else { throw FolderError.unreadablePDF }
            guard !doc.isLocked else { throw FolderError.lockedPDF }
            guard doc.pageCount > 0 else { throw FolderError.emptyPDF }
            return doc
        }
    }
}

struct RegisteredRoot: Codable, Identifiable {
    let id: String
    var name: String
    var bookmark: Data
    var lightweightNAS: Bool? = nil
}

@MainActor
final class FolderStore: ObservableObject {
    @Published private(set) var rootName: String?
    @Published private(set) var path: [URL] = []
    // Separate directory-list identity from reading metadata revisions.
    private(set) var listingRevision = UUID()
    @Published private(set) var entries: [FolderEntry] = [] {
        didSet {
            listingRevision = UUID()
            rowsRevision = UUID()
        }
    }
    @Published private(set) var isBusy = false
    @Published private(set) var status = "ルートフォルダを選択してください。"
    @Published var errorMessage: String?
    @Published private(set) var reader: ReaderItem?
    @Published var passwordRequest: BookPasswordRequest?
    func submitPassword(_ request: BookPasswordRequest, password: String, save: Bool) {
        passwordRequest = nil
        open(relativePath: request.relative, url: request.url, newPath: request.path, restoring: request.restoring, nextVolume: request.next, password: password, savePassword: save)
    }
    func hasSavedPassword(_ relative: String) -> Bool {
        guard let rootIdentity else { return false }
        return BookPasswords.contains(rootIdentity + "/" + relative)
    }
    func forgetPassword(_ relative: String) {
        guard let rootIdentity else { return }
        if BookPasswords.remove(rootIdentity + "/" + relative) {
            actionMessage = "保存したパスワードを削除しました。"
        } else { errorMessage = "保存パスワードを削除できませんでした。" }
    }

    func showPasswordFolder(rootID: String, relative: String) {
        guard !isBusy, reader == nil,
              let item = registeredRoots.first(where: { $0.id == rootID }),
              let parts = RelativePDFPath.components(relative), !parts.isEmpty else { return }
        let parent = Array(parts.dropLast())
        if rootIdentity == rootID, let target = pathForFolder(parent) {
            forwardPaths.removeAll()
            load(target)
        } else {
            requestedRootID = rootID
            restoreBookmark(item.bookmark, identity: rootID, reopenReader: false, targetFolder: parent)
        }
    }
    @Published private(set) var readingHistory = RootReadingHistory() {
        didSet {
            rowsRevision = UUID()
            viewedCache = nil
            folderDateCache = nil
            favoriteCache = nil
            totalsCache = nil
        }
    }
    private(set) var rowsRevision = UUID()
    private var viewedCache: [ReadingRecord]?
    private var folderDateCache: [String: Date]?
    private var favoriteCache: [String: FavoriteRecord]?
    private var totalsCache: [String: ReadingTotals]?
    private var statsChildrenCache: [String: [FolderEntry]]?
    private let writer = ReadingWriter()
    private var backgroundWrite: UIBackgroundTaskIdentifier = .invalid
    private var lastFavoriteRefresh = Date.distantPast
    @Published private(set) var forwardPaths: [[URL]] = []
    @Published private(set) var assetRevision = UUID()
    @Published private(set) var favoritesBusy = false
    @Published private(set) var missingFavorites: Set<UUID> = []
    @Published private(set) var inventory: LibraryInventory? {
        didSet { totalsCache = nil; statsChildrenCache = nil }
    }
    @Published private(set) var inventoryBusy = false
    @Published private(set) var inventoryError: String?
    @Published var actionMessage: String?
    private let favoriteIO = DispatchQueue(label: "PDFExplorView.favorites", qos: .utility, attributes: .concurrent)
    private let inventoryIO = DispatchQueue(label: "PDFExplorView.inventory", qos: .utility, attributes: .concurrent)

    var favorites: [FavoriteRecord] { readingHistory.favorites ?? [] }
    var currentFolderEntry: FolderEntry? { path.last.map { FolderEntry(url: $0, isFolder: true) } }

    func relativePath(for entry: FolderEntry) -> String? {
        relativeComponents(for: entry.url)?.joined(separator: "/")
    }

    func favorite(for entry: FolderEntry) -> FavoriteRecord? {
        guard let relative = relativePath(for: entry) else { return nil }
        return favoriteIndex()[favoriteKey(relative, folder: entry.isFolder)]
    }
    private func favoriteKey(_ path: String, folder: Bool) -> String { (folder ? "D|" : "F|") + path }
    private func favoriteIndex() -> [String: FavoriteRecord] {
        if let favoriteCache { return favoriteCache }
        var map: [String: FavoriteRecord] = [:]
        for item in favorites { map[favoriteKey(item.relativePath, folder: item.isFolder)] = item }
        favoriteCache = map
        return map
    }
    func favorite(forPDF relative: String) -> FavoriteRecord? {
        favoriteIndex()[favoriteKey(relative, folder: false)] ?? favoriteIndex()[favoriteKey(relative, folder: true)]
    }
    func entry(for favorite: FavoriteRecord) -> FolderEntry? {
        let parts = favorite.relativePath.components(separatedBy: "/")
        guard !favorite.relativePath.isEmpty,
              let folderPath = pathForFolder(favorite.isFolder ? parts : Array(parts.dropLast())),
              let parent = folderPath.last else { return nil }
        if favorite.isFolder { return FolderEntry(url: parent, isFolder: true) }
        guard RelativePDFPath.components(favorite.relativePath) != nil, let name = parts.last else { return nil }
        return FolderEntry(url: parent.appendingPathComponent(name), isFolder: false, byteSize: favorite.byteSize)
    }

    func removeFavorite(_ favorite: FavoriteRecord) {
        readingHistory.favorites = favorites.filter { $0.id != favorite.id }
        missingFavorites.remove(favorite.id)
        saveHistory()
    }

    func toggleFavorite(_ entry: FolderEntry) {
        guard let access = root, let identity = rootIdentity, let relative = relativePath(for: entry), !relative.isEmpty else { return }
        if let existing = favorite(for: entry) { removeFavorite(existing); return }
        guard !favoritesBusy else { return }
        favoritesBusy = true
        favoriteIO.async {
            let result = Result { try LibraryFiles.register(relative, root: access.url, folder: entry.isFolder) }
            DispatchQueue.main.async {
                guard self.rootIdentity == identity, self.root === access else { return }
                self.favoritesBusy = false
                switch result {
                case .success(let item):
                    if self.favorite(for: entry) == nil {
                        self.readingHistory.favorites = self.favorites + [item]
                        self.saveHistory()
                    }
                case .failure(let error): self.errorMessage = error.localizedDescription
                }
            }
        }
    }

    func toggleReaderFavorite(_ item: ReaderItem) {
        guard reader?.id == item.id, let parts = RelativePDFPath.components(item.relativePath),
              let name = parts.last, let parent = pathForFolder(Array(parts.dropLast()))?.last else { return }
        toggleFavorite(FolderEntry(url: parent.appendingPathComponent(name), isFolder: item.imageBook?.isFolder == true))
    }

    private var trackingBusy = false
    private var lastNASTracking = Date.distantPast
    private var deferredTracking: Task<Void, Never>?
    @Published private(set) var lastListingMilliseconds: Int?
    private var rootAssetRevisions: [String: UUID] = [:]

    var lightweightNAS: Bool {
        guard let item = registeredRoots.first(where: { $0.id == rootIdentity }) else { return false }
        if let explicit = item.lightweightNAS { return explicit }
        let name = item.name.lowercased()
        let path = root?.url.path.lowercased() ?? ""
        return name == "pc書籍" || name.contains("nas") || path.contains("smb")
    }
    func setLightweightNAS(_ enabled: Bool) {
        guard let index = registeredRoots.firstIndex(where: { $0.id == rootIdentity }) else { return }
        registeredRoots[index].lightweightNAS = enabled
        saveRegisteredRoots()
        deferredTracking?.cancel()
        if !enabled { refreshTracking() }
    }
    func refreshTracking(force: Bool = false) {
        if lightweightNAS && !force {
            deferredTracking?.cancel()
            guard Date().timeIntervalSince(lastNASTracking) >= 120 else { return }
            let identity = rootIdentity
            deferredTracking = Task { [weak self] in
                try? await Task.sleep(nanoseconds: 8_000_000_000)
                guard !Task.isCancelled, let self, self.rootIdentity == identity, !self.isBusy, self.reader == nil else { return }
                self.runTracking(allowFullScan: false)
            }
            return
        }
        runTracking(allowFullScan: true)
    }
    func refreshExternalChanges() {
        deferredTracking?.cancel()
        refreshTracking(force: true)
        refreshFavorites(force: true)
    }
    private func runTracking(allowFullScan: Bool) {
        guard !trackingBusy, !isBusy, reader == nil, let access = root, let identity = rootIdentity else { return }
        trackingBusy = true
        lastNASTracking = Date()
        let revision = rowsRevision
        let history = readingHistory
        let old = history.trackedFiles ?? []
        favoriteIO.async {
            var tracked = old
            let known = Set(old.map { $0.relativePath })
            for relative in history.records.keys where !known.contains(relative) {
                if let item = (try? LibraryFiles.register(relative, root: access.url, folder: false, hashContent: false)) ?? (try? LibraryFiles.register(relative, root: access.url, folder: true, hashContent: false)) {
                    tracked.append(item)
                }
            }
            let direct = LibraryFiles.resolve(tracked, root: access.url, inventory: nil)
            let missing = direct.filter { $0.found == nil }.map { $0.original }
            let recovered = allowFullScan && !missing.isEmpty ? (try? LibraryFiles.scan(access.url)).map { LibraryFiles.resolve(missing, root: access.url, inventory: $0) } ?? [] : []
            let lookup = Dictionary(uniqueKeysWithValues: recovered.map { ($0.original.id, $0) })
            let resolved = direct.map { lookup[$0.original.id] ?? $0 }
            DispatchQueue.main.async {
                guard self.rootIdentity == identity, self.root === access else { return }
                self.trackingBusy = false
                // Never merge a stale scan over a user edit or active file operation.
                guard self.rowsRevision == revision, !self.isBusy, self.reader == nil else { return }
                var next = self.readingHistory
                var items: [FavoriteRecord] = []
                for result in resolved {
                    if let found = result.found, found.relativePath != result.original.relativePath {
                        guard next.records[found.relativePath] == nil else { items.append(result.original); continue }
                        if let originalID = result.original.resourceID, originalID == found.resourceID {
                            if !BookPasswords.relocate(identity + "/" + result.original.relativePath, to: identity + "/" + found.relativePath, folder: result.original.isFolder) {
                                self.errorMessage = "移動した書籍の保存パスワードを引き継げませんでした。"
                            }
                        }
                        next.relocate(from: result.original.relativePath, to: found.relativePath, folder: result.original.isFolder)
                        if let index = next.favorites?.firstIndex(where: { !$0.isFolder && $0.relativePath == result.original.relativePath }) {
                            next.favorites?[index].relativePath = found.relativePath
                        }
                        items.append(found)
                    } else { items.append(result.found ?? result.original) }
                }
                next.trackedFiles = items
                self.readingHistory = next
                self.saveHistory()
                if allowFullScan { self.refreshFavorites(force: true) }
            }
        }
    }

    func refreshFavorites(force: Bool = false) {
        guard !lightweightNAS || force else { return }
        guard force || Date().timeIntervalSince(lastFavoriteRefresh) >= 20 else { return }
        guard !favoritesBusy, reader == nil, let access = root, let identity = rootIdentity, !favorites.isEmpty else { return }
        let snapshot = favorites
        lastFavoriteRefresh = Date()
        favoritesBusy = true
        favoriteIO.async {
            let direct = LibraryFiles.resolve(snapshot, root: access.url, inventory: nil)
            let unresolved = direct.filter { $0.found == nil }.map { $0.original }
            let recovered: [FavoriteResolution]
            if !unresolved.isEmpty, let scan = try? LibraryFiles.scan(access.url) {
                recovered = LibraryFiles.resolve(unresolved, root: access.url, inventory: scan)
            } else { recovered = [] }
            let recovery = Dictionary(uniqueKeysWithValues: recovered.map { ($0.original.id, $0) })
            let resolved = direct.map { recovery[$0.original.id] ?? $0 }
            DispatchQueue.main.async {
                guard self.rootIdentity == identity, self.root === access else { return }
                self.favoritesBusy = false
                var next = self.favorites
                var changed = false
                var missing = self.missingFavorites
                // Folder relocations first so child PDF paths and history can follow.
                for result in resolved.sorted(by: { $0.original.isFolder && !$1.original.isFolder }) {
                    guard let index = next.firstIndex(where: { $0.id == result.original.id && $0 == result.original }) else { continue }
                    if let found = result.found {
                        // Do not migrate a record while its reader is active.
                        guard self.reader == nil || found.relativePath == result.original.relativePath else { continue }
                        missing.remove(found.id)
                        if found != result.original {
                            if let duplicate = next.firstIndex(where: { $0.id != found.id && $0.relativePath == found.relativePath && $0.isFolder == found.isFolder }) {
                                if duplicate != index {
                                    next.remove(at: index)
                                    changed = true
                                }
                            } else {
                                next[index] = found
                                changed = true
                            }
                            if let originalID = result.original.resourceID, originalID == found.resourceID, result.original.relativePath != found.relativePath {
                                if !BookPasswords.relocate(identity + "/" + result.original.relativePath, to: identity + "/" + found.relativePath, folder: found.isFolder) {
                                    self.errorMessage = "移動した書籍の保存パスワードを引き継げませんでした。"
                                }
                            }
                            self.readingHistory.relocate(from: result.original.relativePath, to: found.relativePath, folder: found.isFolder)
                        }
                    } else { missing.insert(result.original.id) }
                }
                self.missingFavorites = missing.intersection(Set(next.map { $0.id }))
                if changed {
                    self.readingHistory.favorites = next
                    self.saveHistory()
                    BrowserAssets.clear()
                    self.assetRevision = UUID()
                }
            }
        }
    }

    // Persist destinations per authorized root; never restore a path from a different library.
    private var moveHistoryKey: String? {
        rootIdentity.map { "pdfexplorview.moveDestinations.v1." + $0 }
    }
    var recentMoveDestinations: [String] {
        guard let key = moveHistoryKey else { return [] }
        return UserDefaults.standard.stringArray(forKey: key) ?? []
    }
    var currentRelativeFolder: String {
        path.last.flatMap { relativeComponents(for: $0)?.joined(separator: "/") } ?? ""
    }
    func rememberMoveDestination(_ relative: String) {
        guard let key = moveHistoryKey else { return }
        let next = [relative] + recentMoveDestinations.filter { $0 != relative }
        UserDefaults.standard.set(Array(next.prefix(10)), forKey: key)
    }

    func canMove(_ items: [FolderEntry], to destination: String) -> Bool {
        guard !items.isEmpty else { return false }
        return !items.contains { item in
            guard let source = relativePath(for: item), !source.isEmpty else { return true }
            return item.isFolder && (destination == source || destination.hasPrefix(source + "/"))
        }
    }

    // Resolve destination independently of the currently displayed source.
    func downloadDestination(_ id: String) async throws -> FolderAccess {
        guard let item = registeredRoots.first(where: { $0.id == id }), id != rootIdentity else { throw FolderError.invalidPath }
        return try await withCheckedThrowingContinuation { continuation in
            readIO.async {
                continuation.resume(with: Result {
                    var stale = false
                    let url = try URL(resolvingBookmarkData: item.bookmark, options: [.withoutUI], relativeTo: nil, bookmarkDataIsStale: &stale)
                    return try FolderAccess(url)
                })
            }
        }
    }

    func downloadFolders(_ access: FolderAccess, relative: String) async throws -> [FolderEntry] {
        try await withCheckedThrowingContinuation { continuation in
            readIO.async {
                continuation.resume(with: Result {
                    let url = try LibraryFiles.checkedURL(relative, root: access.url, folder: true)
                    return try FileReader.entries(at: url).filter { $0.isFolder }
                })
            }
        }
    }

    func download(_ items: [FolderEntry], destination: FolderAccess, destinationID: String,
                  relative: String, control: DownloadControl) async throws -> Int {
        guard !isBusy, reader == nil, let source = root, let sourceID = rootIdentity,
              sourceID != destinationID, !items.isEmpty else { throw FolderError.invalidPath }
        let candidates = items.compactMap { item in relativePath(for: item).map { ($0, item.isFolder, item.name) } }
        guard candidates.count == items.count, candidates.allSatisfy({ !$0.0.isEmpty }) else { throw FolderError.invalidPath }
        let selected = candidates.filter { candidate in
            !candidates.contains { $0.1 && $0.0 != candidate.0 && candidate.0.hasPrefix($0.0 + "/") }
        }
        let snapshot = readingHistory
        isBusy = true
        defer { isBusy = false }
        let outcome: ([(String, String, Bool)], String?) = await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                var completed: [(String, String, Bool)] = []
                do {
                    let parent = try LibraryFiles.checkedURL(relative, root: destination.url, folder: true)
                    let fm = FileManager.default
                    var names = Set<String>()
                    for (old, folder, name) in selected {
                        try control.check()
                        let from = try LibraryFiles.checkedURL(old, root: source.url, folder: folder)
                        let to = parent.appendingPathComponent(name, isDirectory: folder)
                        let fromPath = from.standardizedFileURL.resolvingSymlinksInPath().path
                        let toPath = to.standardizedFileURL.resolvingSymlinksInPath().path
                        guard fromPath != toPath, !toPath.hasPrefix(fromPath + "/"),
                              names.insert(name.lowercased()).inserted, !fm.fileExists(atPath: to.path) else {
                            throw NSError(domain: "BookExView", code: 41, userInfo: [NSLocalizedDescriptionKey: "同名項目またはコピー先が不正です: " + name])
                        }
                    }
                    for (old, folder, name) in selected {
                        try control.check()
                        let from = try LibraryFiles.checkedURL(old, root: source.url, folder: folder)
                        let to = parent.appendingPathComponent(name, isDirectory: folder)
                        let temp = parent.appendingPathComponent(".bookex-download-" + UUID().uuidString, isDirectory: folder)
                        defer { try? fm.removeItem(at: temp) }
                        var coordinationError: NSError?
                        var copyError: Error?
                        var committed = false
                        NSFileCoordinator(filePresenter: nil).coordinate(readingItemAt: from, options: [], writingItemAt: to, options: [], error: &coordinationError) { actual, target in
                            do {
                                try DownloadFiles.copy(actual, to: temp, control: control)
                                try control.check()
                                // moveItem fails rather than overwriting an existing item.
                                try fm.moveItem(at: temp, to: target)
                                committed = true
                            } catch { copyError = error }
                        }
                        if committed {
                            let new = relative.isEmpty ? name : relative + "/" + name
                            completed.append((old, new, folder))
                            control.finished()
                        }
                        if let copyError { throw copyError }
                        if let coordinationError { throw coordinationError }
                        if !committed { throw FolderError.noResult }
                    }
                    continuation.resume(returning: (completed, nil))
                } catch { continuation.resume(returning: (completed, error.localizedDescription)) }
            }
        }
        // Copy reading records as an initial snapshot, never overwrite existing destination metadata.
        var targetHistory = archive.roots[destinationID] ?? RootReadingHistory()
        for (old, new, folder) in outcome.0 {
            for (key, record) in snapshot.records {
                guard key == old || (folder && key.hasPrefix(old + "/")) else { continue }
                let target = new + String(key.dropFirst(old.count))
                if targetHistory.records[target] == nil {
                    var copy = record
                    copy.relativePath = target
                    targetHistory.records[target] = copy
                }
            }
        }
        if !outcome.0.isEmpty {
            archive.roots[destinationID] = targetHistory
            saveHistory()
        }
        if let error = outcome.1 {
            throw NSError(domain: "BookExView", code: 42, userInfo: [NSLocalizedDescriptionKey: "\(outcome.0.count)件保存済み。\n" + error])
        }
        return outcome.0.count
    }

    func managementFolders(_ relative: String) async throws -> [FolderEntry] {
        guard let access = root else { throw FolderError.invalidPath }
        return try await withCheckedThrowingContinuation { continuation in
            io.async {
                continuation.resume(with: Result {
                    let url = try LibraryFiles.checkedURL(relative, root: access.url, folder: true)
                    return try FileReader.entries(at: url).filter { $0.isFolder }
                })
            }
        }
    }

    private func validName(_ name: String) -> Bool {
        !name.isEmpty && name != "." && name != ".." && !name.contains("/") && !name.contains("\0") && !name.hasPrefix(".")
    }

    func createManagementFolder(parent: String, name: String) async throws {
        guard validName(name), let access = root, !isBusy else { throw FolderError.invalidPath }
        isBusy = true
        defer { isBusy = false }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            io.async {
                continuation.resume(with: Result {
                    let folder = try LibraryFiles.checkedURL(parent, root: access.url, folder: true)
                    let target = folder.appendingPathComponent(name, isDirectory: true)
                    try FileManager.default.createDirectory(at: target, withIntermediateDirectories: false)
                })
            }
        }
    }

    func manageRename(_ item: FolderEntry, name: String) async throws {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard validName(name), let old = relativePath(for: item) else { throw FolderError.invalidPath }
        let parent = old.components(separatedBy: "/").dropLast().joined(separator: "/")
        let ext = "." + item.url.pathExtension
        let target = item.isFolder ? name : (name.lowercased().hasSuffix(ext.lowercased()) ? String(name.dropLast(ext.count)) + ext : name + ext)
        guard item.isFolder || !String(target.dropLast(ext.count)).isEmpty else { throw FolderError.invalidPath }
        try await manageMove([item], destination: parent, rename: target)
    }

    func manageMove(_ items: [FolderEntry], destination: String, rename: String? = nil, returnTo: String? = nil) async throws {
        guard !isBusy, reader == nil, let access = root, !items.isEmpty,
              rename == nil || (items.count == 1 && validName(rename!)), canMove(items, to: destination) else { throw FolderError.invalidPath }
        let sources = items.compactMap { entry in relativePath(for: entry).map { ($0, entry.isFolder, entry.name) } }
        guard sources.count == items.count, sources.allSatisfy({ !$0.0.isEmpty }) else { throw FolderError.invalidPath }
        isBusy = true
        let origin = returnTo ?? currentRelativeFolder
        let outcome: ([(String, String, Bool)], String?) = await withCheckedContinuation { continuation in
            io.async {
                var moved: [(String, String, Bool)] = []
                do {
                    let parent = try LibraryFiles.checkedURL(destination, root: access.url, folder: true)
                    var plans: [(URL, URL, String, String, Bool)] = []
                    var targets = Set<String>()
                    for (old, folder, name) in sources {
                        let newName = rename ?? name
                        let new = destination.isEmpty ? newName : destination + "/" + newName
                        if old == new { continue }
                        guard !folder || !new.hasPrefix(old + "/"),
                              !sources.contains(where: { $0.0 != old && old.hasPrefix($0.0 + "/") }),
                              targets.insert(new.lowercased()).inserted else { throw FolderError.invalidPath }
                        let source = try LibraryFiles.checkedURL(old, root: access.url, folder: folder)
                        let target = parent.appendingPathComponent(newName, isDirectory: folder)
                        guard !FileManager.default.fileExists(atPath: target.path) else {
                            throw NSError(domain: "BookExView", code: 1, userInfo: [NSLocalizedDescriptionKey: "同名の項目があります: " + newName])
                        }
                        plans.append((source, target, old, new, folder))
                    }
                    for (source, target, old, new, folder) in plans {
                        var coordinationError: NSError?
                        var moveError: Error?
                        var didMove = false
                        let coordinator = NSFileCoordinator(filePresenter: nil)
                        coordinator.coordinate(writingItemAt: source, options: .forMoving, writingItemAt: target, options: [], error: &coordinationError) { from, to in
                            do { try FileManager.default.moveItem(at: from, to: to); didMove = true }
                            catch { moveError = error }
                        }
                        if didMove { moved.append((old, new, folder)) }
                        if let moveError { throw moveError }
                        if let coordinationError { throw coordinationError }
                        if !didMove { throw FolderError.noResult }
                    }
                    continuation.resume(returning: (moved, nil))
                } catch { continuation.resume(returning: (moved, error.localizedDescription)) }
            }
        }
        var history = readingHistory
        var passwordOK = true
        for (old, new, folder) in outcome.0 {
            if let identity = rootIdentity, !BookPasswords.relocate(identity + "/" + old, to: identity + "/" + new, folder: folder) { passwordOK = false }
            history.relocate(from: old, to: new, folder: folder)
            func mapped(_ value: String) -> String {
                if value == old { return new }
                if folder && value.hasPrefix(old + "/") { return new + String(value.dropFirst(old.count)) }
                return value
            }
            if var favorites = history.favorites {
                for i in favorites.indices { favorites[i].relativePath = mapped(favorites[i].relativePath) }
                history.favorites = favorites
            }
            if var tracked = history.trackedFiles {
                for i in tracked.indices { tracked[i].relativePath = mapped(tracked[i].relativePath) }
                history.trackedFiles = tracked
            }
        }
        readingHistory = history
        saveHistory()
        isBusy = false
        BrowserAssets.clear()
        assetRevision = UUID()
        forwardPaths.removeAll()
        if rename == nil && !outcome.0.isEmpty { rememberMoveDestination(destination) }
        // Reload the source view, not the destination. If the source folder
        // itself was moved, recover the nearest surviving ancestor.
        var saved = origin
        for (old, new, folder) in outcome.0 where folder {
            if saved == old { saved = new }
            else if saved.hasPrefix(old + "/") { saved = new + String(saved.dropFirst(old.count)) }
        }
        if let target = pathForFolder(saved.isEmpty ? [] : saved.components(separatedBy: "/")) { load(target, recoverAncestor: true) }
        if inventory != nil { refreshInventory() }
        if let error = outcome.1 {
            throw NSError(domain: "BookExView", code: 2, userInfo: [NSLocalizedDescriptionKey: "\(outcome.0.count)件移動済み。残りは未移動。\n" + error])
        }
        actionMessage = "\(outcome.0.count)件の変更が完了しました。" + (passwordOK ? "" : "\n保存パスワードの一部を引き継げませんでした。設定から確認してください。")
    }

    // Deletion is intentionally explicit and permanent: a provider might not
    // offer a recoverable trash. Only coordinates user-selected in-root URLs.
    func manageDelete(_ items: [FolderEntry]) async throws {
        guard !isBusy, reader == nil, let access = root, !items.isEmpty else { throw FolderError.invalidPath }
        let candidates = items.compactMap { entry in relativePath(for: entry).map { ($0, entry.isFolder) } }
        guard candidates.count == items.count, candidates.allSatisfy({ !$0.0.isEmpty }) else { throw FolderError.invalidPath }
        // A selected parent already includes its descendants.
        let sources = candidates.filter { candidate in
            !candidates.contains { $0.1 && $0.0 != candidate.0 && candidate.0.hasPrefix($0.0 + "/") }
        }
        let origin = currentRelativeFolder
        isBusy = true
        let outcome: ([(String, Bool)], String?) = await withCheckedContinuation { continuation in
            io.async {
                var deleted: [(String, Bool)] = []
                do {
                    let plans = try sources.map { old, folder in
                        (try LibraryFiles.checkedURL(old, root: access.url, folder: folder), old, folder)
                    }
                    for (source, old, folder) in plans {
                        var coordinationError: NSError?
                        var deletionError: Error?
                        var didDelete = false
                        NSFileCoordinator(filePresenter: nil).coordinate(writingItemAt: source, options: .forDeleting, error: &coordinationError) { actual in
                            do { try FileManager.default.removeItem(at: actual); didDelete = true }
                            catch { deletionError = error }
                        }
                        if didDelete { deleted.append((old, folder)) }
                        if let deletionError { throw deletionError }
                        if let coordinationError { throw coordinationError }
                        if !didDelete { throw FolderError.noResult }
                    }
                    continuation.resume(returning: (deleted, nil))
                } catch { continuation.resume(returning: (deleted, error.localizedDescription)) }
            }
        }
        var passwordOK = true
        if let identity = rootIdentity {
            for (old, folder) in outcome.0 {
                if !BookPasswords.removePath(identity + "/" + old, folder: folder) { passwordOK = false }
            }
        }
        // Remove metadata only for items the filesystem actually deleted.
        func removed(_ path: String) -> Bool {
            outcome.0.contains { old, folder in path == old || (folder && path.hasPrefix(old + "/")) }
        }
        var history = readingHistory
        history.records = history.records.filter { !removed($0.key) }
        history.favorites?.removeAll { removed($0.relativePath) }
        history.trackedFiles?.removeAll { removed($0.relativePath) }
        if let last = history.lastOpened, removed(last) { history.lastOpened = nil; history.closedReader() }
        readingHistory = history
        missingFavorites.formIntersection(Set(favorites.map { $0.id }))
        saveHistory()
        isBusy = false
        BrowserAssets.clear()
        assetRevision = UUID()
        forwardPaths.removeAll()
        if let target = pathForFolder(origin.isEmpty ? [] : origin.components(separatedBy: "/")) { load(target, recoverAncestor: true) }
        if inventory != nil { refreshInventory() }
        if let error = outcome.1 {
            throw NSError(domain: "BookExView", code: 3, userInfo: [NSLocalizedDescriptionKey: "\(outcome.0.count)件削除済み。残りは未削除。\n" + error])
        }
        actionMessage = "\(outcome.0.count)件を削除しました。" + (passwordOK ? "" : "\n保存パスワードの一部を削除できませんでした。設定から確認してください。")
    }

    func showParent(of entry: FolderEntry) {
        guard let parts = relativeComponents(for: entry.url), !parts.isEmpty,
              let newPath = pathForFolder(Array(parts.dropLast())) else { return }
        forwardPaths.removeAll()
        load(newPath)
    }

    // Image pages share one book identity per non-root containing folder.
    private nonisolated static func bookEntries(_ entries: [FolderEntry], root: URL) -> [FolderEntry] {
        var result: [FolderEntry] = []
        var imageFolders = Set<String>()
        for entry in entries where !entry.isFolder {
            let parent = entry.url.deletingLastPathComponent()
            if BookFormat.isImage(entry.url), parent.standardizedFileURL.path != root.standardizedFileURL.path {
                if imageFolders.insert(parent.standardizedFileURL.path).inserted {
                    result.append(FolderEntry(url: parent, isFolder: true))
                }
            } else { result.append(entry) }
        }
        return result
    }

    func markFolder(_ entry: FolderEntry, as state: ReadStatus) {
        guard entry.isFolder, !isBusy, reader == nil, let access = root, let relative = relativePath(for: entry) else { return }
        isBusy = true
        io.async {
            let result = Result { () throws -> [String] in
                let folder = try LibraryFiles.checkedURL(relative, root: access.url, folder: true)
                let scanned = try LibraryFiles.scan(folder)
                guard !scanned.incomplete else { throw FolderError.noResult }
                let pdfs = Self.bookEntries(scanned.entries, root: access.url)
                let paths = pdfs.compactMap { LibraryFiles.relative($0.url, root: access.url) }
                guard paths.count == pdfs.count, paths.allSatisfy({ RelativePDFPath.components($0) != nil }) else { throw FolderError.invalidPath }
                return paths
            }
            DispatchQueue.main.async {
                self.isBusy = false
                switch result {
                case .success(let paths):
                    var history = self.readingHistory
                    for path in paths { history.markStatusOnly(path, status: state) }
                    self.readingHistory = history
                    self.refreshTracking()
                    self.saveHistory { saved in
                        if saved {
                            self.actionMessage = "\(paths.count)冊を\(state.title)にしました。"
                        } else if self.errorMessage == nil {
                            self.errorMessage = "閲覧情報の保存が停止しているため、アプリ終了後に変更を保持できません。"
                        }
                    }
                case .failure(let error):
                    self.errorMessage = "全ファイルを確認できなかったため、一括変更を中止しました。\n" + error.localizedDescription
                }
            }
        }
    }

    func refreshInventory() {
        guard !inventoryBusy, let access = root, let identity = rootIdentity else { return }
        inventoryBusy = true
        inventoryError = nil
        inventoryIO.async {
            let result = Result { try LibraryFiles.scan(access.url) }
            DispatchQueue.main.async {
                guard self.rootIdentity == identity, self.root === access else { return }
                self.inventoryBusy = false
                switch result {
                case .success(let data): self.inventory = data
                case .failure(let error): self.inventoryError = error.localizedDescription
                }
            }
        }
    }

    // Totals are derived from actual files and live reading states. Missing
    // records don't inflate totals, and unvisited PDFs count as unread.
    func totalsByFolder() -> [String: ReadingTotals] {
        if let totalsCache { return totalsCache }
        var result: [String: ReadingTotals] = ["": ReadingTotals()]
        let scanned = inventory?.entries ?? []
        for entry in scanned where entry.isFolder {
            if let relative = relativePath(for: entry) { result[relative] = ReadingTotals() }
        }
        for entry in Self.bookEntries(scanned, root: root?.url ?? URL(fileURLWithPath: "/")) {
            guard let relative = relativePath(for: entry) else { continue }
            let state = readingHistory.records[relative]?.status ?? .unread
            var parts = relative.components(separatedBy: "/")
            if !entry.isFolder { parts.removeLast() }
            result["", default: ReadingTotals()].add(state)
            while !parts.isEmpty {
                result[parts.joined(separator: "/"), default: ReadingTotals()].add(state)
                parts.removeLast()
            }
        }
        totalsCache = result
        return result
    }

    func statsChildren(of relative: String) -> [FolderEntry] {
        if statsChildrenCache == nil {
            var map: [String: [FolderEntry]] = [:]
            for entry in inventory?.entries ?? [] where entry.isFolder {
                guard let path = relativePath(for: entry), !path.isEmpty else { continue }
                let parent = path.components(separatedBy: "/").dropLast().joined(separator: "/")
                map[parent, default: []].append(entry)
            }
            statsChildrenCache = map
        }
        return statsChildrenCache?[relative] ?? []
    }


    var currentFolderKey: String {
        (rootIdentity ?? "") + "/" + (relativeComponents(for: path.last ?? URL(fileURLWithPath: "/")) ?? []).joined(separator: "/")
    }

    var currentFolderName: String { path.last?.lastPathComponent ?? "ブラウズ" }

    private func relativeComponents(for url: URL) -> [String]? {
        guard let root else { return nil }
        let base = root.url.standardizedFileURL.pathComponents
        let full = url.standardizedFileURL.pathComponents
        guard full.count >= base.count, Array(full.prefix(base.count)) == base else { return nil }
        let result = Array(full.dropFirst(base.count))
        guard result.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." && !$0.contains("/") }) else { return nil }
        return result
    }

    private func pathForFolder(_ components: [String]) -> [URL]? {
        guard let root, components.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." && !$0.contains("/") }) else { return nil }
        var result = [root.url]
        for component in components {
            result.append(result.last!.appendingPathComponent(component, isDirectory: true))
        }
        return result
    }

    private func persistFolder() {
        guard let current = path.last, let parts = relativeComponents(for: current) else { return }
        guard readingHistory.lastFolder != parts else { return }
        readingHistory.lastFolder = parts
        saveHistory()
    }

    func lastViewed(for entry: FolderEntry) -> Date? {
        guard entry.isFolder else { return record(for: entry)?.viewedAt }
        guard let parts = relativeComponents(for: entry.url) else { return nil }
        if folderDateCache == nil {
            var index: [String: Date] = [:]
            let trackedFolders = Set((readingHistory.trackedFiles ?? []).filter { $0.isFolder }.map { $0.relativePath })
            // One pass over history; all ancestors get the latest date.
            for record in readingHistory.records.values {
                guard let date = record.viewedAt else { continue }
                var components = record.relativePath.components(separatedBy: "/")
                guard !components.isEmpty else { continue }
                if record.imageNames == nil && !trackedFolders.contains(record.relativePath) { components.removeLast() }
                while true {
                    let folder = components.joined(separator: "/")
                    if date > (index[folder] ?? .distantPast) { index[folder] = date }
                    if components.isEmpty { break }
                    components.removeLast()
                }
            }
            folderDateCache = index
        }
        return folderDateCache?[parts.joined(separator: "/")]
    }

    func entry(for record: ReadingRecord) -> FolderEntry? {
        guard let parts = RelativePDFPath.components(record.relativePath), let name = parts.last,
              let parent = pathForFolder(Array(parts.dropLast()))?.last else { return nil }
        let folder = (readingHistory.trackedFiles ?? []).contains { $0.relativePath == record.relativePath && $0.isFolder }
        return FolderEntry(url: parent.appendingPathComponent(name), isFolder: folder)
    }

    func openLocation(_ record: ReadingRecord) {
        guard let parts = RelativePDFPath.components(record.relativePath),
              let newPath = pathForFolder(Array(parts.dropLast())) else { return }
        forwardPaths.removeAll()
        load(newPath)
    }

    func thumbnail(for entry: FolderEntry) async -> UIImage? {
        guard let root, let components = relativeComponents(for: entry.url) else { return nil }
        return await BrowserAssets.thumbnail(entry: entry, root: root, components: components, revision: assetRevision, lightweight: lightweightNAS)
    }

    func imagePageCount(for entry: FolderEntry) async -> Int? {
        guard entry.isFolder, let root, let components = relativeComponents(for: entry.url) else { return nil }
        return await BrowserAssets.imagePageCount(entry: entry, root: root, components: components, revision: assetRevision, lightweight: lightweightNAS)
    }

    func count(for entry: FolderEntry) async -> Int? {
        guard entry.isFolder, let root, let components = relativeComponents(for: entry.url) else { return nil }
        return await BrowserAssets.count(entry: entry, root: root, components: components, revision: assetRevision, lightweight: lightweightNAS)
    }

    var excludesRecursiveFilters: Bool {
        let name = rootName?.lowercased() ?? ""
        let location = root?.url.path.lowercased() ?? ""
        return lightweightNAS || name == "pc書籍" || name.contains("nas") || location.contains("smb")
    }

    func filterInventory() async -> FilterInventory {
        guard !excludesRecursiveFilters, let root, let folder = path.last else {
            return FilterInventory(entries: [], incomplete: true)
        }
        return await BrowserAssets.filterInventory(root: root, folder: folder)
    }

    func search(_ query: String) async -> [FolderEntry] {
        guard let root, let folder = path.last else { return [] }
        return await BrowserAssets.search(query: query, root: root, folder: folder)
    }

    private var archive = ReadingArchive()
    @Published private(set) var registeredRoots: [RegisteredRoot] = []
    @Published private(set) var rootIdentity: String?
    private let registeredRootsKey = "pdfexplorview.registeredRoots.v1"
    private var requestedRootID: String?
    private func saveRegisteredRoots() {
        if let data = try? JSONEncoder().encode(registeredRoots) {
            UserDefaults.standard.set(data, forKey: registeredRootsKey)
        }
    }

    func renameRoot(_ id: String, name: String) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, let index = registeredRoots.firstIndex(where: { $0.id == id }) else { return }
        registeredRoots[index].name = name
        if rootIdentity == id { rootName = name }
        saveRegisteredRoots()
    }

    func reorderRoots(from offsets: IndexSet, to destination: Int) {
        let moving = offsets.sorted().map { registeredRoots[$0] }
        let remaining = registeredRoots.enumerated().filter { !offsets.contains($0.offset) }.map { $0.element }
        let target = max(0, min(remaining.count, destination - offsets.filter { $0 < destination }.count))
        registeredRoots = Array(remaining.prefix(target)) + moving + Array(remaining.dropFirst(target))
        saveRegisteredRoots()
    }

    func unregisterRoot(_ id: String) {
        guard !isBusy, reader == nil else { return }
        registeredRoots.removeAll { $0.id == id }
        saveRegisteredRoots()
        if requestedRootID == id { requestedRootID = nil }
        if rootIdentity == id || UserDefaults.standard.string(forKey: identityKey) == id {
            saveHistory()
            root = nil
            rootIdentity = nil
            rootName = nil
            path = []
            entries = []
            readingHistory = RootReadingHistory()
            forwardPaths = []
            inventory = nil
            inventoryBusy = false
            favoritesBusy = false
            trackingBusy = false
            missingFavorites = []
            UserDefaults.standard.removeObject(forKey: bookmarkKey)
            UserDefaults.standard.removeObject(forKey: identityKey)
            status = "ルートフォルダを選択してください。"
        }
    }

    func switchRoot(_ id: String) {
        guard reader == nil, let item = registeredRoots.first(where: { $0.id == id }) else { return }
        if canCancelRead { cancelRead() }
        guard !isBusy else { return }
        if rootIdentity == id, root != nil { requestedRootID = nil; return }
        requestedRootID = id
        restoreBookmark(item.bookmark, identity: id, reopenReader: false)
    }
    private var canSaveArchive = true
    private let identityKey = "pdfexplorview.rootIdentity.v1"
    private let rootRegistryKey = "pdfexplorview.rootRegistry.v1"

    init() {
        ReaderCacheLease.sweepAtLaunch()
        let defaults = UserDefaults.standard
        if let data = defaults.data(forKey: registeredRootsKey),
           let saved = try? JSONDecoder().decode([RegisteredRoot].self, from: data) {
            registeredRoots = saved
        } else if let bookmark = defaults.data(forKey: bookmarkKey),
                  let id = defaults.string(forKey: identityKey) {
            let registry = defaults.dictionary(forKey: rootRegistryKey) as? [String: String] ?? [:]
            let name = registry.first(where: { $0.value == id }).map { URL(fileURLWithPath: $0.key).lastPathComponent } ?? "保存済みフォルダ"
            registeredRoots = [RegisteredRoot(id: id, name: name, bookmark: bookmark)]
            saveRegisteredRoots()
        }
        do {
            archive = try ReadingStorage.load()
        } catch {
            // Preserve undecodable existing metadata rather than silently replacing it.
            canSaveArchive = false
            errorMessage = "閲覧履歴を読み込めませんでした。今回は履歴の保存を停止しています。"
        }
    }

    var viewedRecords: [ReadingRecord] {
        if let viewedCache { return viewedCache }
        let records = readingHistory.records.values.filter { $0.viewedAt != nil && $0.historyHidden != true }.sorted {
            ($0.viewedAt ?? .distantPast) > ($1.viewedAt ?? .distantPast)
        }
        viewedCache = records
        return records
    }

    private func key(for url: URL) -> String? {
        guard let root else { return nil }
        let base = root.url.standardizedFileURL.pathComponents
        let full = url.standardizedFileURL.pathComponents
        guard full.count > base.count, Array(full.prefix(base.count)) == base else { return nil }
        let relative = full.dropFirst(base.count).joined(separator: "/")
        return RelativePDFPath.components(relative) == nil ? nil : relative
    }

    var tagMaster: [String: String] { archive.resolvedTags }
    var tagNames: [String] { TagDefaults.sorted(Array(tagMaster.keys), custom: UserDefaults.standard.stringArray(forKey: "bookex.tagOrder") ?? []) }
    func moveTag(_ tag: String, offset: Int) {
        var order = tagNames
        let group = order.filter { tagMaster[$0] == tagMaster[tag] }
        guard let i = group.firstIndex(of: tag), group.indices.contains(i + offset),
              let a = order.firstIndex(of: tag), let b = order.firstIndex(of: group[i + offset]) else { return }
        order.swapAt(a, b)
        UserDefaults.standard.set(order, forKey: "bookex.tagOrder")
        objectWillChange.send()
    }
    var frequentTags: [String] {
        var counts: [String: Int] = [:]
        for (id, history) in archive.roots {
            let map = id == rootIdentity ? readingHistory.pathTags : history.pathTags
            for tags in (map ?? [:]).values { for tag in tags { counts[tag, default: 0] += 1 } }
        }
        return Array(tagNames.filter { counts[$0, default: 0] > 0 }.sorted { counts[$0, default: 0] > counts[$1, default: 0] }.prefix(12))
    }
    func tags(at path: String, inherited: Bool = false) -> Set<String> {
        let map = readingHistory.pathTags ?? [:]
        var result = map[path] ?? []
        if inherited {
            var parts = path.components(separatedBy: "/")
            while parts.count > 1 { parts.removeLast(); result.formUnion(map[parts.joined(separator: "/")] ?? []) }
        }
        return result
    }
    func setTags(_ tags: Set<String>, at path: String) {
        guard !isBusy, RelativePDFPath.components(path) != nil else { return }
        readingHistory.pathTags = readingHistory.pathTags ?? [:]
        readingHistory.pathTags?[path] = tags.intersection(Set(tagNames))
        saveHistory()
    }
    func editTag(_ old: String?, to new: String?, category: String = "その他") {
        guard !isBusy, canSaveArchive else { return }
        var master = tagMaster
        let clean = new?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let clean, clean.isEmpty || clean.count > 80 { return }
        if let old { master.removeValue(forKey: old) }
        if let clean { master[clean] = category }
        func update(_ history: inout RootReadingHistory) {
            var map = history.pathTags ?? [:]
            if let old {
                for path in Array(map.keys) where map[path]?.contains(old) == true {
                    map[path]?.remove(old)
                    if let clean { map[path]?.insert(clean) }
                }
            }
            history.pathTags = map
            history.tagNames = nil
        }
        if let rootIdentity { archive.roots[rootIdentity] = readingHistory }
        for id in Array(archive.roots.keys) {
            if var history = archive.roots[id] { update(&history); archive.roots[id] = history }
        }
        archive.tagMaster = master
        if let rootIdentity, let history = archive.roots[rootIdentity] { readingHistory = history }
        else { objectWillChange.send() }
        writer.enqueue(archive) { [weak self] result in
            if case .failure = result { self?.errorMessage = "タグ情報の保存に失敗しました。" }
        }
    }
    func changeHistory(_ paths: Set<String>, reset: Bool) {
        guard !isBusy, reader == nil else { return }
        var history = readingHistory
        for path in paths {
            guard var record = history.records[path] else { continue }
            record.historyHidden = true
            if reset {
                record.status = .unread
                record.pageIndex = 0
                record.imageVisits = nil
                record.imageDefaultStatus = .unread
                record.currentImage = nil
                if history.lastOpened == path { history.lastOpened = nil; history.closedReader() }
            }
            history.records[path] = record
        }
        readingHistory = history
        saveHistory()
    }

    func bookmarks(for path: String) -> [PageBookmark] { readingHistory.records[path]?.bookmarks ?? [] }
    func saveBookmarks(_ values: [PageBookmark], for path: String) {
        guard reader?.relativePath == path, var record = readingHistory.records[path] else { return }
        record.bookmarks = values
        readingHistory.records[path] = record
        saveHistory()
    }

    func readingCounts(monthly: Bool) -> [(String, Int)] {
        var counts: [String: Int] = [:]
        for record in readingHistory.records.values {
            var days = record.readingDays ?? []
            if let date = record.viewedAt { days.insert(ReadingDay.key(date)) }
            let periods = Set(days.map { monthly ? String($0.prefix(7)) : $0 })
            for period in periods { counts[period, default: 0] += 1 }
        }
        return counts.sorted { $0.key > $1.key }.map { ($0.key, $0.value) }
    }

    var canClearReaderCaches: Bool { !isBusy && reader == nil && pendingReads.isEmpty }
    func clearReaderCaches() {
        guard canClearReaderCaches else { return }
        BrowserAssets.clear()
        assetRevision = UUID()
        ReaderCacheLease.sweepAtLaunch()
    }

    func csvData(_ kind: String) async throws -> Data {
        guard !excludesRecursiveFilters, let access = root, let identity = rootIdentity else { throw FolderError.invalidPath }
        let history = readingHistory
        let name = rootName ?? ""
        let scanned: LibraryInventory
        if kind == "library" || kind == "status" || kind == "folders" {
            scanned = try await withCheckedThrowingContinuation { continuation in
                inventoryIO.async { continuation.resume(with: Result { try LibraryFiles.scan(access.url) }) }
            }
            guard !scanned.incomplete, rootIdentity == identity else { throw FolderError.noResult }
        } else { scanned = LibraryInventory() }
        var rows: [[String]] = []
        let date = ISO8601DateFormatter()
        if kind == "favorites" {
            rows = [["ルート","相対パス","種類","登録日時","タグ"]]
            for item in history.favorites ?? [] { rows.append([name,item.relativePath,item.isFolder ? "フォルダ" : "書籍",date.string(from: item.addedAt),(history.pathTags?[item.relativePath] ?? []).sorted().joined(separator: ";")]) }
        } else if kind == "folders" {
            rows = [["ルート","フォルダ","総冊数","既読","閲覧中","未読","タグ"]]
            var totals: [String: ReadingTotals] = ["": ReadingTotals()]
            for entry in Self.bookEntries(scanned.entries, root: access.url) {
                guard let path = LibraryFiles.relative(entry.url, root: access.url) else { continue }
                var parts = path.components(separatedBy: "/")
                if !entry.isFolder { parts.removeLast() }
                let state = history.records[path]?.status ?? .unread
                totals["", default: ReadingTotals()].add(state)
                while !parts.isEmpty { totals[parts.joined(separator: "/"), default: ReadingTotals()].add(state); parts.removeLast() }
            }
            for (path,t) in totals.sorted(by: { $0.key < $1.key }) { rows.append([name,path,String(t.total),String(t.read),String(t.reading),String(t.unread),(history.pathTags?[path] ?? []).sorted().joined(separator: ";")]) }
        } else {
            rows = [["ルート","ファイル名","フォルダ","種類","容量(バイト)","状態","ページ","総ページ","進捗(%)","最終閲覧日時","タグ"]]
            var books: [(String, Int?, Bool)] = []
            if kind == "history" { books = history.records.values.filter { $0.viewedAt != nil && $0.historyHidden != true }.map { ($0.relativePath,nil,$0.imageNames != nil) } }
            else { books = Self.bookEntries(scanned.entries, root: access.url).compactMap { entry in LibraryFiles.relative(entry.url, root: access.url).map { ($0,entry.byteSize,entry.isFolder) } } }
            for (path,bytes,folder) in books.sorted(by: { $0.0 < $1.0 }) {
                let rec = history.records[path]
                let state = rec?.status ?? .unread
                let total = rec?.pageCount ?? 0
                let position = state == .unread || total == 0 ? 0 : (rec?.pageIndex ?? 0) + 1
                let progress = state == .read ? 100 : PageProgress.percent(position: position, total: total)
                rows.append([name,(path as NSString).lastPathComponent,(path as NSString).deletingLastPathComponent,folder ? "画像フォルダ" : (path as NSString).pathExtension,bytes.map { String($0) } ?? "",state.title,String(position),String(total),String(progress),rec?.viewedAt.map { date.string(from: $0) } ?? "",(history.pathTags?[path] ?? []).sorted().joined(separator: ";")])
            }
        }
        return CSVExport.encode(rows)
    }

    func record(for entry: FolderEntry) -> ReadingRecord? {
        guard let key = key(for: entry.url) else { return nil }
        if !entry.isFolder, BookFormat.isImage(entry.url),
           let parent = self.key(for: entry.url.deletingLastPathComponent()) {
            guard let book = readingHistory.records[parent] else { return nil }
            let name = entry.name
            let visit = book.imageVisits?[name]
            let index = book.imageNames?.firstIndex(of: name)
            // Older records have no actual per-page visits; never infer
            // all earlier pages were read from the saved page index.
            return ReadingRecord(relativePath: key, pageIndex: index ?? 0,
                                 pageCount: index == nil ? 0 : (book.imageNames?.count ?? 0),
                                 viewedAt: visit?.viewedAt, status: visit?.status ?? book.imageDefaultStatus ?? .unread)
        }
        return readingHistory.records[key]
    }

    var canManageBackup: Bool {
        !isBusy && reader == nil && !trackingBusy && !favoritesBusy && !inventoryBusy && canSaveArchive
    }

    func backupSnapshot(display: DisplayValues) -> BookBackupPayload {
        var snapshot = archive
        if let rootIdentity { snapshot.roots[rootIdentity] = readingHistory }
        let defaults = UserDefaults.standard
        return BookBackupPayload(createdAt: Date(), archive: snapshot, roots: registeredRoots,
            activeRoot: rootIdentity ?? defaults.string(forKey: identityKey),
            registry: defaults.dictionary(forKey: rootRegistryKey) as? [String: String] ?? [:],
            display: display, anchors: ScrollAnchors.shared.snapshot(),
            resume: ReadingStorage.shouldRestore, autoRead: ReadingStorage.autoRead,
            keepAwake: defaults.object(forKey: "pdfexplorview.keepAwake.v1") as? Bool ?? false,
            tab: defaults.string(forKey: "pdfexplorview.lastTab.v1") ?? "browse")
    }

    func restoreBackup(_ incoming: BookBackupPayload, merge: Bool, settings: DisplaySettings,
                       completion: @escaping (Result<Void, Error>) -> Void) {
        guard canManageBackup else { completion(.failure(BookBackupError.busy)); return }
        let current = backupSnapshot(display: settings.values)
        let target = merge ? current.merging(incoming) : incoming
        do { try target.validate() } catch { completion(.failure(error)); return }
        isBusy = true
        deferredTracking?.cancel()
        // Drain queued history writes before saving the replacement.
        writer.whenDrained { [weak self] in
            guard let self else { completion(.failure(BookBackupError.busy)); return }
            self.io.async {
                let result = Result {
                    try BookBackupCodec.saveRecovery(current)
                    try ReadingStorage.save(target.archive)
                }
                DispatchQueue.main.async {
                    self.isBusy = false
                    switch result {
                    case .failure(let error): completion(.failure(error))
                    case .success:
                        self.root = nil
                        self.rootIdentity = nil
                        self.rootName = nil
                        self.requestedRootID = nil
                        self.path = []
                        self.entries = []
                        self.forwardPaths = []
                        self.inventory = nil
                        self.inventoryError = nil
                        self.missingFavorites = []
                        self.rootAssetRevisions.removeAll()
                        self.assetRevision = UUID()
                        self.archive = target.archive
                        self.readingHistory = RootReadingHistory()
                        self.registeredRoots = target.roots
                        self.saveRegisteredRoots()
                        let defaults = UserDefaults.standard
                        defaults.set(target.registry, forKey: self.rootRegistryKey)
                        defaults.removeObject(forKey: self.bookmarkKey)
                        defaults.removeObject(forKey: self.identityKey)
                        if let id = target.activeRoot, let item = target.roots.first(where: { $0.id == id }) {
                            defaults.set(id, forKey: self.identityKey)
                            defaults.set(item.bookmark, forKey: self.bookmarkKey)
                        }
                        settings.values = target.display
                        ScrollAnchors.shared.replace(target.anchors)
                        defaults.set(target.resume, forKey: ReadingStorage.restoreSetting)
                        defaults.set(target.autoRead, forKey: "pdfexplorview.autoRead.v1")
                        defaults.set(target.keepAwake, forKey: "pdfexplorview.keepAwake.v1")
                        // Stay on Settings after restore; avoid an unexpected reader launch.
                        self.status = "復元完了。必要に応じてルートを再接続してください。"
                        self.didAttemptRestore = true
                        completion(.success(()))
                        if let id = target.activeRoot ?? target.roots.first?.id { self.switchRoot(id) }
                    }
                }
            }
        }
    }

    private func saveHistory(completion: ((Bool) -> Void)? = nil) {
        guard let rootIdentity else { completion?(false); return }
        archive.roots[rootIdentity] = readingHistory
        if archive.tagMaster == nil { archive.tagMaster = archive.resolvedTags }
        guard canSaveArchive else { completion?(false); return }
        writer.enqueue(archive) { [weak self] result in
            guard let self else { return }
            switch result {
            case .success:
                completion?(true)
            case .failure:
                if self.canSaveArchive {
                    self.canSaveArchive = false
                    self.errorMessage = "閲覧情報の保存に失敗しました。"
                }
                completion?(false)
            }
        }
    }

    func flushHistoryForBackground() {
        guard backgroundWrite == .invalid else { return }
        backgroundWrite = UIApplication.shared.beginBackgroundTask(withName: "PDFExplorView save") { [weak self] in
            DispatchQueue.main.async { self?.endBackgroundWrite() }
        }
        writer.whenDrained { [weak self] in self?.endBackgroundWrite() }
    }

    private func endBackgroundWrite() {
        guard backgroundWrite != .invalid else { return }
        let task = backgroundWrite
        backgroundWrite = .invalid
        UIApplication.shared.endBackgroundTask(task)
    }

    func mark(_ entry: FolderEntry, as state: ReadStatus) {
        guard !entry.isFolder, let key = key(for: entry.url), !isBusy, reader == nil else { return }
        if BookFormat.isImage(entry.url), let parent = self.key(for: entry.url.deletingLastPathComponent()) {
            readingHistory.markImage(parent, name: entry.name, status: state)
            saveHistory()
        } else { mark(key, as: state) }
    }

    func mark(_ relativePath: String, as state: ReadStatus) {
        guard !isBusy, reader == nil, rootIdentity != nil, RelativePDFPath.components(relativePath) != nil else { return }
        readingHistory.mark(relativePath, status: state)
        saveHistory()
        refreshTracking()
    }

    func updatePage(readerID: UUID, pageIndex: Int) {
        guard let item = reader, item.id == readerID else { return }
        let previous = readingHistory.records[item.relativePath]?.pageIndex
        guard previous != pageIndex else { return }
        readingHistory.pageChanged(item.relativePath, pageIndex: pageIndex, pageCount: item.pageCount)
        saveHistory()
    }

    func updateImageVisits(readerID: UUID, indices: [Int], current: Int) {
        guard let item = reader, item.id == readerID, let book = item.imageBook, book.isFolder,
              book.pages.indices.contains(current) else { return }
        let names = indices.filter { book.pages.indices.contains($0) }.map { book.pages[$0].name }
        guard !names.isEmpty else { return }
        readingHistory.visitImages(item.relativePath, names: names, current: book.pages[current].name)
        saveHistory()
    }

    func closeReader() {
        // Preserve the previous book, page and viewing time, but persist that
        // the user is now on the list before removing the reader view.
        readingHistory.closedReader()
        saveHistory()
        reader?.imageBook?.releasePages()
        reader = nil
    }

    private let bookmarkKey = "pdfexplorview.rootBookmark.v1"
    private var root: FolderAccess?
    private var didAttemptRestore = false
    private let io = DispatchQueue(label: "PDFExplorView.fileReader", qos: .userInitiated)

    // Read-only requests use independent workers so an unresponsive provider
    // cannot block a later selection. Limit outstanding requests to avoid
    // accumulating blocked system calls. Writes retain the original serial queue.
    private let readIO = DispatchQueue(label: "PDFExplorView.providerReads", qos: .userInitiated, attributes: .concurrent)
    private var pendingReads: [UUID: String] = [:]
    @Published private(set) var readRequest: UUID?
    var canCancelRead: Bool { readRequest != nil }

    private var cacheTicket: ReaderCacheTicket?
    private func beginRead(_ message: String, group: String? = nil, timeout: Double = 15) -> UUID? {
        guard !isBusy else { return nil }
        let key = group ?? rootIdentity ?? "initial"
        guard pendingReads.values.filter({ $0 == key }).count < 3, pendingReads.count < 12 else {
            errorMessage = "以前の読み込みが応答していません。ファイルアプリで接続を確認し、必要ならBookExViewを再起動してください。"
            return nil
        }
        deferredTracking?.cancel()
        let token = UUID()
        pendingReads[token] = key
        readRequest = token
        isBusy = true
        status = message
        DispatchQueue.main.asyncAfter(deadline: .now() + timeout) { [weak self] in
            guard let self, self.readRequest == token else { return }
            let stage = self.status
            self.cancelRead()
            self.errorMessage = "読み込みが\(Int(timeout))秒以内に完了しませんでした。\n" + stage + "\n接続を確認して再試行するか、別のフォルダを選択してください。"
        }
        return token
    }

    func cancelRead() {
        guard readRequest != nil else { return }
        cacheTicket?.cancel()
        cacheTicket = nil
        readRequest = nil
        isBusy = false
        status = "読み込みを中止しました。"
    }

    private func finishRead(_ token: UUID) -> Bool {
        pendingReads.removeValue(forKey: token)
        guard readRequest == token else { return false }
        cacheTicket = nil
        readRequest = nil
        isBusy = false
        return true
    }

    private nonisolated func readStage(_ token: UUID, _ message: String) {
        DispatchQueue.main.async {
            guard self.readRequest == token else { return }
            self.status = message
        }
    }

    func retryRead() {
        guard !isBusy else { return }
        if let id = requestedRootID { switchRoot(id) }
        else if root != nil { reload() }
        else { didAttemptRestore = false; restoreIfNeeded() }
    }

    func restoreIfNeeded() {
        guard !didAttemptRestore else { return }
        didAttemptRestore = true
        let id = UserDefaults.standard.string(forKey: identityKey)
        if let item = registeredRoots.first(where: { $0.id == id }) ?? registeredRoots.first {
            requestedRootID = item.id
            restoreBookmark(item.bookmark, identity: item.id, reopenReader: true)
        } else if let bookmark = UserDefaults.standard.data(forKey: bookmarkKey) {
            restoreBookmark(bookmark, identity: id, reopenReader: true)
        }
    }

    private func restoreBookmark(_ bookmark: Data, identity: String?, reopenReader: Bool, targetFolder: [String]? = nil) {
        guard let token = beginRead("保存済みフォルダを復元しています…", group: identity) else { return }
        readIO.async {
            let result = Result {
                var stale = false
                let url = try URL(resolvingBookmarkData: bookmark, options: [.withoutUI],
                                  relativeTo: nil, bookmarkDataIsStale: &stale)
                self.readStage(token, "フォルダへのアクセス権を確認しています…")
                let access = try FolderAccess(url)
                self.readStage(token, "フォルダ一覧を取得しています…")
                let entries = try FileReader.entries(at: access.url)
                self.readStage(token, "フォルダの保存情報を確認しています…")
                // A stale bookmark can still resolve. Update it while access is active.
                let refreshed = stale ? try access.bookmark() : bookmark
                return (access, entries, refreshed)
            }
            DispatchQueue.main.async {
                guard self.finishRead(token) else { return }
                self.finishRoot(result, restored: true, identityOverride: identity, reopenReader: reopenReader, targetFolder: targetFolder)
            }
        }
    }

    func selectRoot(_ url: URL, relinkID: String? = nil) {
        if canCancelRead { cancelRead() }
        guard let token = beginRead("フォルダへのアクセス権を確認しています…", group: url.standardizedFileURL.path) else { return }
        didAttemptRestore = true
        requestedRootID = nil
        readIO.async {
            let result = Result {
                let access = try FolderAccess(url)
                self.readStage(token, "フォルダ一覧を取得しています…")
                let entries = try FileReader.entries(at: access.url)
                self.readStage(token, "フォルダの保存情報を作成しています…")
                let bookmark = try access.bookmark()
                return (access, entries, bookmark)
            }
            DispatchQueue.main.async {
                guard self.finishRead(token) else { return }
                if let relinkID, case .success(let (access, _, _)) = result {
                    let registry = UserDefaults.standard.dictionary(forKey: self.rootRegistryKey) as? [String: String] ?? [:]
                    if let other = registry[access.url.standardizedFileURL.path], other != relinkID,
                       self.registeredRoots.contains(where: { $0.id == other }) {
                        self.errorMessage = "このフォルダは別のルートとして登録済みです。登録を確認してください。"
                        return
                    }
                    // Old filesystem identities and bookmarks are not portable.
                    if var history = self.archive.roots[relinkID] {
                        history.favorites = history.favorites?.map { item in
                            var copy = item; copy.bookmark = nil; copy.resourceID = nil; return copy
                        }
                        history.trackedFiles = nil
                        self.archive.roots[relinkID] = history
                    }
                    if self.rootIdentity == relinkID { self.readingHistory = self.archive.roots[relinkID] ?? RootReadingHistory() }
                    UserDefaults.standard.set(registry.filter { $0.value != relinkID }, forKey: self.rootRegistryKey)
                }
                self.finishRoot(result, restored: false, identityOverride: relinkID)
            }
        }
    }

    private func finishRoot(_ result: Result<(FolderAccess, [FolderEntry], Data), Error>, restored: Bool, identityOverride: String? = nil, reopenReader: Bool = true, targetFolder: [String]? = nil) {
        isBusy = false
        switch result {
        case .success(let (access, listed, bookmark)):
            if let previous = rootIdentity { rootAssetRevisions[previous] = assetRevision }
            root = access
            deferredTracking?.cancel()
            lastNASTracking = .distantPast
            lastListingMilliseconds = nil
            trackingBusy = false
            favoritesBusy = false
            lastFavoriteRefresh = .distantPast
            missingFavorites = []
            inventory = nil
            inventoryBusy = false
            inventoryError = nil
            forwardPaths.removeAll()
            rootName = access.url.lastPathComponent
            path = [access.url]
            entries = listed
            UserDefaults.standard.set(bookmark, forKey: bookmarkKey)
            status = restored ? "保存済みルートの復元成功" : "ルートへのアクセス成功・保存済み"

            let rootPath = access.url.standardizedFileURL.path
            var registry = UserDefaults.standard.dictionary(forKey: rootRegistryKey) as? [String: String] ?? [:]
            let existing = identityOverride ?? registry[rootPath]
            let identity = existing ?? UUID().uuidString
            registry[rootPath] = identity
            UserDefaults.standard.set(registry, forKey: rootRegistryKey)
            UserDefaults.standard.set(identity, forKey: identityKey)
            rootIdentity = identity
            assetRevision = rootAssetRevisions[identity] ?? UUID()
            requestedRootID = nil
            if let index = registeredRoots.firstIndex(where: { $0.id == identity }) {
                registeredRoots[index].bookmark = bookmark
                rootName = registeredRoots[index].name
            } else {
                registeredRoots.append(RegisteredRoot(id: identity, name: access.url.lastPathComponent, bookmark: bookmark))
            }
            saveRegisteredRoots()
            readingHistory = archive.roots[identity] ?? RootReadingHistory()
            refreshFavorites()
            if let targetFolder, let target = pathForFolder(targetFolder) {
                readingHistory.closedReader()
                saveHistory()
                load(target)
            } else if restored && reopenReader && ReadingStorage.shouldRestore, let last = readingHistory.resumePath,
               RelativePDFPath.components(last) != nil {
                openHistory(last, restoring: true)
            } else {
                // The list is now the active screen. In particular, do not
                // leave a stale reopen flag when automatic reopening is disabled.
                readingHistory.closedReader()
                saveHistory()
                if let saved = readingHistory.lastFolder, !saved.isEmpty,
                   let savedPath = pathForFolder(saved) {
                    load(savedPath, recoverAncestor: true)
                } else {
                    persistFolder()
                    refreshTracking()
                }
            }
        case .failure(let error):
            // Keep the previous successful root/bookmark, even if a new selection fails.
            if restored { status = "ルートを復元できません。フォルダを選択し直してください。" }
            errorMessage = error.localizedDescription
        }
    }

    func reload() {
        BrowserAssets.clear()
        assetRevision = UUID()
        load(path)
        if !lightweightNAS {
            refreshFavorites(force: true)
            if inventory != nil { refreshInventory() }
        }
    }

    func enter(_ entry: FolderEntry) {
        guard entry.isFolder, let parts = relativeComponents(for: entry.url),
              let newPath = pathForFolder(parts) else { return }
        forwardPaths.removeAll()
        load(newPath)
    }

    func goUp() {
        guard !isBusy, path.count > 1 else { return }
        forwardPaths.append(path)
        load(Array(path.dropLast()))
    }

    func goForward() {
        guard !isBusy, let next = forwardPaths.popLast() else { return }
        load(next)
    }

    func goToAncestor(_ index: Int) {
        guard !isBusy, index >= 0, index < path.count - 1 else { return }
        forwardPaths.append(path)
        load(Array(path.prefix(index + 1)))
    }

    func navigateDuringDrag(_ relative: String) {
        guard let target = pathForFolder(relative.isEmpty ? [] : relative.components(separatedBy: "/")) else { return }
        load(target, refreshTrackingOnLoad: false)
    }

    private func load(_ newPath: [URL], recoverAncestor: Bool = false, refreshTrackingOnLoad: Bool = true) {
        guard let access = root, !newPath.isEmpty,
              let token = beginRead("フォルダ一覧を取得しています…") else { return }
        let started = Date()
        readIO.async {
            let result = Result { () throws -> ([URL], [FolderEntry]) in
                try withExtendedLifetime(access) {
                    var validPath = [access.url]
                    for folder in newPath.dropFirst() {
                        do {
                            let values = try folder.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                            guard values.isDirectory == true, values.isSymbolicLink != true else {
                                throw FolderError.invalidPath
                            }
                            validPath.append(folder)
                        } catch {
                            if recoverAncestor { break }
                            throw error
                        }
                    }
                    // If a saved subfolder was moved/deleted, recover the closest readable ancestor.
                    while let current = validPath.last {
                        do { return (validPath, try FileReader.entries(at: current)) }
                        catch {
                            if !recoverAncestor || validPath.count <= 1 { throw error }
                            validPath.removeLast()
                        }
                    }
                    throw FolderError.invalidPath
                }
            }
            DispatchQueue.main.async {
                guard self.finishRead(token) else { return }
                self.lastListingMilliseconds = Int(Date().timeIntervalSince(started) * 1000)
                switch result {
                case .success(let (valid, listed)):
                    self.status = "フォルダ一覧を取得しました。"
                    self.path = valid
                    self.entries = listed
                    self.persistFolder()
                    if refreshTrackingOnLoad { self.refreshTracking() }
                    if recoverAncestor && valid.count != newPath.count {
                        self.status = "前回のフォルダが見つからないため上位フォルダを表示しました"
                    }
                case .failure(let error):
                    self.errorMessage = error.localizedDescription
                }
            }
        }
    }

    private var nextBookCandidates: [FolderEntry] = []
    private var nextBookReaderID: UUID?
    private func prepareNextBooks(_ item: ReaderItem) {
        nextBookCandidates = []
        nextBookReaderID = item.id
        guard let access = root, let parts = RelativePDFPath.components(item.relativePath),
              let parent = pathForFolder(Array(parts.dropLast()))?.last else { return }
        readIO.async {
            let siblings = (try? FileReader.entries(at: parent)) ?? []
            var candidates = Self.bookEntries(siblings, root: access.url)
            for folder in siblings where folder.isFolder {
                if let children = try? FileReader.entries(at: folder.url),
                   children.contains(where: { !$0.isFolder && BookFormat.isImage($0.url) }) {
                    candidates.append(folder)
                }
            }
            let found = candidates
            DispatchQueue.main.async {
                guard self.reader?.id == item.id else { return }
                self.nextBookCandidates = found
            }
        }
    }

    func nextVolume(after item: ReaderItem) -> FolderEntry? {
        let candidates = nextBookReaderID == item.id && !nextBookCandidates.isEmpty ? nextBookCandidates : Self.bookEntries(entries, root: item.access.url) + entries.filter { $0.isFolder && readingHistory.records[key(for: $0.url) ?? ""] != nil }
        var seen = Set<String>()
        let books = candidates.filter { seen.insert($0.url.standardizedFileURL.path).inserted }.sorted {
            let order = $0.name.localizedStandardCompare($1.name)
            return order == .orderedSame ? $0.url.absoluteString < $1.url.absoluteString : order == .orderedAscending
        }
        guard let index = books.firstIndex(where: { key(for: $0.url) == item.relativePath }),
              index + 1 < books.count else { return nil }
        return books[index + 1]
    }

    func openNextVolume(after item: ReaderItem) {
        guard !isBusy, reader?.id == item.id, let next = nextVolume(after: item),
              let relative = key(for: next.url) else { return }
        closeReader()
        open(relativePath: relative, url: next.url, newPath: pathForFolder(Array(relative.components(separatedBy: "/").dropLast())), restoring: false, nextVolume: true)
    }

    func openFolderOrBook(_ entry: FolderEntry) {
        guard entry.isFolder, let relative = key(for: entry.url) else { return }
        open(relativePath: relative, url: entry.url, newPath: nil, restoring: false, folderFallback: entry)
    }

    func openPDF(_ entry: FolderEntry) {
        if !entry.isFolder, BookFormat.isImage(entry.url),
           let relative = key(for: entry.url.deletingLastPathComponent()) {
            let folder = entry.url.deletingLastPathComponent()
            open(relativePath: relative, url: folder, newPath: pathForFolder(relative.components(separatedBy: "/")), restoring: false, selectedImage: entry.name)
            return
        }
        guard let relativePath = key(for: entry.url) else { return }
        if path.last?.standardizedFileURL == entry.url.deletingLastPathComponent().standardizedFileURL {
            open(relativePath: relativePath, url: entry.url, newPath: nil, restoring: false)
        } else { openHistory(relativePath) }
    }

    func openHistory(_ relativePath: String, restoring: Bool = false) {
        guard !isBusy, let access = root, let parts = RelativePDFPath.components(relativePath) else { return }
        var folderPath = [access.url]
        var current = access.url
        for part in parts.dropLast() {
            current = current.appendingPathComponent(part, isDirectory: true)
            folderPath.append(current)
        }
        guard let name = parts.last else { return }
        let url = current.appendingPathComponent(name, isDirectory: false)
        open(relativePath: relativePath, url: url, newPath: folderPath, restoring: restoring)
    }

    private func open(relativePath: String, url: URL, newPath: [URL]?, restoring: Bool, nextVolume: Bool = false, password: String? = nil, savePassword: Bool = false, folderFallback: FolderEntry? = nil, selectedImage: String? = nil) {
        // Only archives that cannot use the indexed reader need a full temporary copy.
        // PDF and indexed ZIP/CBZ never start a full-copy job.
        let useCache = lightweightNAS && BookFormat.isArchive(url)
        guard reader == nil, let access = root,
              let token = beginRead("書籍を読み込んでいます…", timeout: useCache ? 180 : 15) else { return }
        let ticket = ReaderCacheTicket()
        cacheTicket = ticket
        let timing = ReaderTiming.shared.begin()
        let passwordKey = (rootIdentity ?? "") + "/" + relativePath
        let supplied = password ?? BookPasswords.get(passwordKey)
        readIO.async {
            let result = Result {
                try withExtendedLifetime(access) { () throws -> (PDFDocument?, ImageBook?, [FolderEntry]?, FavoriteRecord?, ReaderCacheLease?) in
                    // Reject symlinks in any component of saved paths.
                    if let newPath {
                        for folder in newPath.dropFirst() {
                            let values = try folder.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                            guard values.isDirectory == true, values.isSymbolicLink != true else {
                                throw FolderError.invalidPath
                            }
                        }
                    }
                    let values = try url.resourceValues(forKeys: [.isSymbolicLinkKey])
                    guard values.isSymbolicLink != true else { throw FolderError.invalidPath }
                    let listed: [FolderEntry]?
                    if let parent = newPath?.last {
                        listed = try FileReader.entries(at: parent)
                    } else {
                        listed = nil
                    }
                    let isDirectory = try url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true
                    ReaderTiming.shared.note(timing, "ファイル情報・フォルダ確認完了")
                    // Indexed ZIP/CBZ reads only the requested image data.
                    // Never compete with the reader by copying the whole archive.
                    if !isDirectory && ["zip", "cbz"].contains(url.pathExtension.lowercased()) {
                        do {
                            let indexed = try ImageBook.openIndexed(url)
                            try ticket.check()
                            indexed.timingID = timing
                            ReaderTiming.shared.note(timing, indexed.indexedMode + "：索引取得完了")
                            return (nil, indexed, listed, try? LibraryFiles.register(relativePath, root: access.url, folder: false, hashContent: false), nil)
                        } catch {
                            try ticket.check()
                            ReaderTiming.shared.note(timing, "直接アクセス対象外・従来方式へ切替")
                        }
                    }
                    var lease: ReaderCacheLease?
                    if useCache && !isDirectory {
                        do {
                            lease = try ReaderCacheLease.copy(url, ticket: ticket) { done, total in
                                let percent = total > 0 ? " \(Int(Double(done) / Double(total) * 100))%" : ""
                                self.readStage(token, "一時キャッシュ取得中…\(percent)  \(done / 1048576) MB")
                            }
                        } catch {
                            try ticket.check()
                            ReaderTiming.shared.note(timing, "一時保存失敗：直接参照へ切替")
                        }
                    }
                    try ticket.check()
                    ReaderTiming.shared.note(timing, lease == nil ? "従来方式：直接参照" : "従来方式：全体キャッシュ取得完了")
                    let input = lease?.url ?? url
                    self.readStage(token, "書籍を読み込んでいます…")
                    if !isDirectory && url.pathExtension.lowercased() == "pdf" {
                        return (try FileReader.pdf(at: input), nil, listed, try? LibraryFiles.register(relativePath, root: access.url, folder: false, hashContent: false), lease)
                    }
                    let book = try ImageBook.open(input, password: supplied)
                    book.cacheLease = lease
                    book.timingID = timing
                    ReaderTiming.shared.note(timing, "従来方式：書籍解析完了")
                    return (nil, book, listed, try? LibraryFiles.register(relativePath, root: access.url, folder: isDirectory, hashContent: false), lease)
                }
            }
            DispatchQueue.main.async {
                guard self.finishRead(token) else { return }
                switch result {
                case .success(let (document, book, listed, tracked, lease)):
                    if savePassword, let password { BookPasswords.set(password, key: passwordKey) }
                    self.status = "書籍を読み込みました。"
                    if let tracked, !(self.readingHistory.trackedFiles ?? []).contains(where: { $0.relativePath == relativePath }) {
                        self.readingHistory.trackedFiles = (self.readingHistory.trackedFiles ?? []) + [tracked]
                    }
                    if let newPath, let listed {
                        self.path = newPath
                        self.entries = listed
                        self.readingHistory.lastFolder = self.relativeComponents(for: self.path.last ?? url)
                    }
                    let selectedPage = selectedImage.flatMap { name in book?.pages.firstIndex(where: { $0.name == name }) }
                    let page = self.readingHistory.opened(relativePath, pageCount: document?.pageCount ?? book?.count ?? 0,
                                                          nextVolume: nextVolume, restoring: restoring, selectedPage: selectedPage)
                    if let book, book.isFolder {
                        self.readingHistory.configureImages(relativePath, names: book.pages.map { $0.name })
                    }
                    self.saveHistory()
                    let item = ReaderItem(name: url.lastPathComponent, relativePath: relativePath,
                                             initialPage: page, document: document, imageBook: book, access: access, cacheLease: lease)
                    ReaderTiming.shared.note(timing, "閲覧画面表示開始")
                    self.reader = item
                    self.prepareNextBooks(item)
                case .failure(let error):
                    if let issue = error as? BookError {
                        if issue == .noImages, let folderFallback { self.enter(folderFallback); return }
                        if issue == .password {
                            if supplied != nil { BookPasswords.remove(passwordKey) }
                            self.passwordRequest = BookPasswordRequest(relative: relativePath, url: url, path: newPath, next: nextVolume, retry: supplied != nil, restoring: restoring)
                            if restoring { self.readingHistory.closedReader(); self.saveHistory() }
                            return
                        }
                    }
                    if restoring {
                        // We are back at the list. Retain the reading record,
                        // but avoid reopening a missing document repeatedly.
                        self.readingHistory.closedReader()
                        self.saveHistory()
                        self.errorMessage = "前回のPDFを復元できませんでした。\n" + error.localizedDescription
                        if let saved = self.readingHistory.lastFolder, let savedPath = self.pathForFolder(saved) {
                            self.load(savedPath, recoverAncestor: true)
                        }
                    } else {
                        self.errorMessage = error.localizedDescription
                    }
                }
            }
        }
    }
}



