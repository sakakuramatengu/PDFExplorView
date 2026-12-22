import Foundation
import Combine
import PDFKit
import UIKit

// Keeps the user-authorized root accessible while browsing or reading a PDF.
// Each successful start has exactly one matching stop.
final class FolderAccess {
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
    let document: PDFDocument
    // Scope remains retained by the reader, even if the store releases its root.
    let access: FolderAccess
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
                if child.pathExtension.lowercased() == "pdf", values.isRegularFile != false {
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

@MainActor
final class FolderStore: ObservableObject {
    @Published private(set) var rootName: String?
    @Published private(set) var path: [URL] = []
    @Published private(set) var entries: [FolderEntry] = []
    @Published private(set) var isBusy = false
    @Published private(set) var status = "ルートフォルダを選択してください。"
    @Published var errorMessage: String?
    @Published private(set) var reader: ReaderItem?
    @Published private(set) var readingHistory = RootReadingHistory()
    @Published private(set) var forwardPaths: [[URL]] = []
    @Published private(set) var assetRevision = UUID()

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
        readingHistory.lastFolder = parts
        saveHistory()
    }

    func lastViewed(for entry: FolderEntry) -> Date? {
        guard entry.isFolder else { return record(for: entry)?.viewedAt }
        guard let parts = relativeComponents(for: entry.url) else { return nil }
        let prefix = parts.isEmpty ? "" : parts.joined(separator: "/") + "/"
        return readingHistory.records.values.lazy.filter { $0.relativePath.hasPrefix(prefix) }.compactMap { $0.viewedAt }.max()
    }

    func entry(for record: ReadingRecord) -> FolderEntry? {
        guard let parts = RelativePDFPath.components(record.relativePath), let name = parts.last,
              let parent = pathForFolder(Array(parts.dropLast()))?.last else { return nil }
        return FolderEntry(url: parent.appendingPathComponent(name), isFolder: false)
    }

    func openLocation(_ record: ReadingRecord) {
        guard let parts = RelativePDFPath.components(record.relativePath),
              let newPath = pathForFolder(Array(parts.dropLast())) else { return }
        forwardPaths.removeAll()
        load(newPath)
    }

    func thumbnail(for entry: FolderEntry) async -> UIImage? {
        guard let root, let components = relativeComponents(for: entry.url) else { return nil }
        return await BrowserAssets.thumbnail(entry: entry, root: root, components: components)
    }

    func count(for entry: FolderEntry) async -> Int? {
        guard entry.isFolder, let root, let components = relativeComponents(for: entry.url) else { return nil }
        return await BrowserAssets.count(entry: entry, root: root, components: components)
    }

    func search(_ query: String) async -> [FolderEntry] {
        guard let root, let folder = path.last else { return [] }
        return await BrowserAssets.search(query: query, root: root, folder: folder)
    }

    private var archive = ReadingArchive()
    private var rootIdentity: String?
    private var canSaveArchive = true
    private let identityKey = "pdfexplorview.rootIdentity.v1"
    private let rootRegistryKey = "pdfexplorview.rootRegistry.v1"

    init() {
        do {
            archive = try ReadingStorage.load()
        } catch {
            // Preserve undecodable existing metadata rather than silently replacing it.
            canSaveArchive = false
            errorMessage = "閲覧履歴を読み込めませんでした。今回は履歴の保存を停止しています。"
        }
    }

    var viewedRecords: [ReadingRecord] {
        readingHistory.records.values.filter { $0.viewedAt != nil }.sorted {
            ($0.viewedAt ?? .distantPast) > ($1.viewedAt ?? .distantPast)
        }
    }

    private func key(for url: URL) -> String? {
        guard let root else { return nil }
        let base = root.url.standardizedFileURL.pathComponents
        let full = url.standardizedFileURL.pathComponents
        guard full.count > base.count, Array(full.prefix(base.count)) == base else { return nil }
        let relative = full.dropFirst(base.count).joined(separator: "/")
        return RelativePDFPath.components(relative) == nil ? nil : relative
    }

    func record(for entry: FolderEntry) -> ReadingRecord? {
        guard !entry.isFolder, let key = key(for: entry.url) else { return nil }
        return readingHistory.records[key]
    }

    private func saveHistory() {
        guard let rootIdentity else { return }
        archive.roots[rootIdentity] = readingHistory
        guard canSaveArchive else { return }
        do {
            try ReadingStorage.save(archive)
        } catch {
            canSaveArchive = false
            errorMessage = "閲覧履歴の保存に失敗しました。"
        }
    }

    func mark(_ entry: FolderEntry, as state: ReadStatus) {
        guard !entry.isFolder, let key = key(for: entry.url) else { return }
        mark(key, as: state)
    }

    func mark(_ relativePath: String, as state: ReadStatus) {
        guard !isBusy, reader == nil, rootIdentity != nil, RelativePDFPath.components(relativePath) != nil else { return }
        readingHistory.mark(relativePath, status: state)
        saveHistory()
    }

    func updatePage(readerID: UUID, pageIndex: Int) {
        guard let item = reader, item.id == readerID else { return }
        let previous = readingHistory.records[item.relativePath]?.pageIndex
        guard previous != pageIndex else { return }
        readingHistory.pageChanged(item.relativePath, pageIndex: pageIndex, pageCount: item.document.pageCount)
        saveHistory()
    }

    func closeReader() {
        // Preserve the previous book, page and viewing time, but persist that
        // the user is now on the list before removing the reader view.
        readingHistory.closedReader()
        saveHistory()
        reader = nil
    }

    private let bookmarkKey = "pdfexplorview.rootBookmark.v1"
    private var root: FolderAccess?
    private var didAttemptRestore = false
    private let io = DispatchQueue(label: "PDFExplorView.fileReader", qos: .userInitiated)

    func restoreIfNeeded() {
        guard !didAttemptRestore else { return }
        didAttemptRestore = true
        guard let bookmark = UserDefaults.standard.data(forKey: bookmarkKey) else { return }
        guard !isBusy else { return }
        isBusy = true
        status = "保存済みフォルダを復元しています…"
        io.async {
            let result = Result {
                var stale = false
                let url = try URL(resolvingBookmarkData: bookmark, options: [.withoutUI],
                                  relativeTo: nil, bookmarkDataIsStale: &stale)
                let access = try FolderAccess(url)
                let entries = try FileReader.entries(at: access.url)
                // A stale bookmark can still resolve. Update it while access is active.
                let refreshed = stale ? try access.bookmark() : bookmark
                return (access, entries, refreshed)
            }
            DispatchQueue.main.async {
                self.finishRoot(result, restored: true)
            }
        }
    }

    func selectRoot(_ url: URL) {
        guard !isBusy else { return }
        didAttemptRestore = true
        do {
            // Acquire the URL directly after the system picker grants access.
            let access = try FolderAccess(url)
            isBusy = true
            io.async {
                let result = Result {
                    let entries = try FileReader.entries(at: access.url)
                    let bookmark = try access.bookmark()
                    return (access, entries, bookmark)
                }
                DispatchQueue.main.async {
                    self.finishRoot(result, restored: false)
                }
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func finishRoot(_ result: Result<(FolderAccess, [FolderEntry], Data), Error>, restored: Bool) {
        isBusy = false
        switch result {
        case .success(let (access, listed, bookmark)):
            root = access
            forwardPaths.removeAll()
            BrowserAssets.clear()
            assetRevision = UUID()
            rootName = access.url.lastPathComponent
            path = [access.url]
            entries = listed
            UserDefaults.standard.set(bookmark, forKey: bookmarkKey)
            status = restored ? "保存済みルートの復元成功" : "ルートへのアクセス成功・保存済み"

            let rootPath = access.url.standardizedFileURL.path
            var registry = UserDefaults.standard.dictionary(forKey: rootRegistryKey) as? [String: String] ?? [:]
            let existing = restored ? UserDefaults.standard.string(forKey: identityKey) : registry[rootPath]
            let identity = existing ?? UUID().uuidString
            registry[rootPath] = identity
            UserDefaults.standard.set(registry, forKey: rootRegistryKey)
            UserDefaults.standard.set(identity, forKey: identityKey)
            rootIdentity = identity
            readingHistory = archive.roots[identity] ?? RootReadingHistory()
            if restored && ReadingStorage.shouldRestore, let last = readingHistory.resumePath,
               RelativePDFPath.components(last) != nil {
                openHistory(last, restoring: true)
            } else {
                // The list is now the active screen. In particular, do not
                // leave a stale reopen flag when automatic reopening is disabled.
                readingHistory.closedReader()
                if restored, let saved = readingHistory.lastFolder, !saved.isEmpty,
                   let savedPath = pathForFolder(saved) {
                    load(savedPath, recoverAncestor: true)
                } else {
                    persistFolder()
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

    private func load(_ newPath: [URL], recoverAncestor: Bool = false) {
        guard !isBusy, let access = root, !newPath.isEmpty else { return }
        isBusy = true
        io.async {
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
                self.isBusy = false
                switch result {
                case .success(let (valid, listed)):
                    self.path = valid
                    self.entries = listed
                    self.persistFolder()
                    if recoverAncestor && valid.count != newPath.count {
                        self.status = "前回のフォルダが見つからないため上位フォルダを表示しました"
                    }
                case .failure(let error):
                    self.errorMessage = error.localizedDescription
                }
            }
        }
    }

    func openPDF(_ entry: FolderEntry) {
        guard !entry.isFolder, let relativePath = key(for: entry.url) else { return }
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

    private func open(relativePath: String, url: URL, newPath: [URL]?, restoring: Bool) {
        guard !isBusy, reader == nil, let access = root else { return }
        isBusy = true
        io.async {
            let result = Result {
                try withExtendedLifetime(access) { () throws -> (PDFDocument, [FolderEntry]?) in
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
                    let document = try FileReader.pdf(at: url)
                    return (document, listed)
                }
            }
            DispatchQueue.main.async {
                self.isBusy = false
                switch result {
                case .success(let (document, listed)):
                    if let newPath, let listed {
                        self.path = newPath
                        self.entries = listed
                        self.readingHistory.lastFolder = self.relativeComponents(for: self.path.last ?? url)
                    }
                    let page = self.readingHistory.opened(relativePath, pageCount: document.pageCount)
                    self.saveHistory()
                    self.reader = ReaderItem(name: url.lastPathComponent, relativePath: relativePath,
                                             initialPage: page, document: document, access: access)
                case .failure(let error):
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
