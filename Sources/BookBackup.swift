import Foundation
import SwiftUI
import UniformTypeIdentifiers
import CryptoKit

enum BookBackupError: LocalizedError {
    case invalid, unsupported, tooLarge, busy
    var errorDescription: String? {
        switch self {
        case .invalid: return "バックアップが破損しているか、内容が正しくありません。"
        case .unsupported: return "未対応のバックアップ形式です。"
        case .tooLarge: return "バックアップが容量上限（128MB）を超えています。"
        case .busy: return "処理中、または履歴の保存に問題があります。処理完了後に再試行してください。"
        }
    }
}

struct BookBackupPayload: Codable {
    let createdAt: Date
    var archive: ReadingArchive
    var roots: [RegisteredRoot]
    var activeRoot: String?
    var registry: [String: String]
    var display: DisplayValues
    var anchors: [String: String]
    var resume: Bool
    var autoRead: Bool
    var keepAwake: Bool
    var tab: String

    var recordCount: Int { archive.roots.values.reduce(0) { $0 + $1.records.count } }
    var favoriteCount: Int { archive.roots.values.reduce(0) { $0 + ($1.favorites?.count ?? 0) } }

    func validate() throws {
        let ids = roots.map(\.id)
        guard Set(ids).count == ids.count, roots.allSatisfy({ UUID(uuidString: $0.id) != nil && !$0.name.isEmpty && !$0.bookmark.isEmpty }),
              (3...6).contains(display.columns), ["auto","light","dark"].contains(display.theme),
              ["small","normal","large"].contains(display.font),
              ["none","small","normal"].contains(display.gap) else { throw BookBackupError.invalid }
        for (id, history) in archive.roots {
            guard UUID(uuidString: id) != nil else { throw BookBackupError.invalid }
            for path in (history.pathTags ?? [:]).keys { guard RelativePDFPath.components(path) != nil else { throw BookBackupError.invalid } }
            for (path, record) in history.records {
                guard RelativePDFPath.components(path) != nil, path == record.relativePath,
                      record.pageIndex >= 0, record.pageCount >= 0,
                      record.pageCount == 0 ? record.pageIndex == 0 : record.pageIndex < record.pageCount else { throw BookBackupError.invalid }
            }
            for item in (history.favorites ?? []) + (history.trackedFiles ?? []) {
                guard RelativePDFPath.components(item.relativePath) != nil else { throw BookBackupError.invalid }
            }
            if let path = history.lastOpened, RelativePDFPath.components(path) == nil { throw BookBackupError.invalid }
            if let folder = history.lastFolder, !folder.isEmpty, RelativePDFPath.components(folder.joined(separator: "/")) != folder { throw BookBackupError.invalid }
        }
    }

    func merging(_ incoming: Self) -> Self {
        var result = self
        result.archive.tagMaster = archive.resolvedTags.merging(incoming.archive.resolvedTags) { current, _ in current }
        for root in incoming.roots where !result.roots.contains(where: { $0.id == root.id }) { result.roots.append(root) }
        for (id, imported) in incoming.archive.roots {
            guard var existing = result.archive.roots[id] else { result.archive.roots[id] = imported; continue }
            existing.records.merge(imported.records) { current, incoming in
                var result = current
                result.readingDays = (current.readingDays ?? []).union(incoming.readingDays ?? [])
                var marks = current.bookmarks ?? []
                let ids = Set(marks.map(\.id))
                marks.append(contentsOf: (incoming.bookmarks ?? []).filter { !ids.contains($0.id) })
                result.bookmarks = marks
                return result
            }
            func union(_ a: [FavoriteRecord]?, _ b: [FavoriteRecord]?) -> [FavoriteRecord] {
                var rows = a ?? []
                var paths = Set(rows.map(\.relativePath))
                var ids = Set(rows.map(\.id))
                for item in b ?? [] where !paths.contains(item.relativePath) && !ids.contains(item.id) {
                    rows.append(item); paths.insert(item.relativePath); ids.insert(item.id)
                }
                return rows
            }
            existing.tagNames = (existing.tagNames ?? []).union(imported.tagNames ?? [])
            var tags = existing.pathTags ?? [:]
            for (path, values) in imported.pathTags ?? [:] { tags[path, default: []].formUnion(values) }
            existing.pathTags = tags
            existing.favorites = union(existing.favorites, imported.favorites)
            existing.trackedFiles = union(existing.trackedFiles, imported.trackedFiles)
            result.archive.roots[id] = existing
        }
        result.registry.merge(incoming.registry) { current, _ in current }
        result.anchors.merge(incoming.anchors) { current, _ in current }
        if result.activeRoot == nil { result.activeRoot = incoming.activeRoot }
        return result
    }
}

enum BookBackupCodec {
    private struct Envelope: Codable {
        let format: String
        let version: Int
        let sha256: String
        let payload: Data
    }
    static let limit = 128 * 1024 * 1024
    private static func digest(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }
    static func encode(_ value: BookBackupPayload) throws -> Data {
        try value.validate()
        let payload = try JSONEncoder().encode(value)
        let data = try JSONEncoder().encode(Envelope(format: "BookExView", version: 1, sha256: digest(payload), payload: payload))
        guard data.count <= limit else { throw BookBackupError.tooLarge }
        return data
    }
    static func decode(_ data: Data) throws -> BookBackupPayload {
        guard data.count <= limit else { throw BookBackupError.tooLarge }
        let envelope = try JSONDecoder().decode(Envelope.self, from: data)
        guard envelope.format == "BookExView", envelope.version == 1 else { throw BookBackupError.unsupported }
        guard digest(envelope.payload) == envelope.sha256 else { throw BookBackupError.invalid }
        let payload = try JSONDecoder().decode(BookBackupPayload.self, from: envelope.payload)
        try payload.validate()
        return payload
    }
    static func read(_ url: URL) throws -> Data {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        return try FileReader.coordinated(url) { actual in
            let handle = try FileHandle(forReadingFrom: actual)
            defer { try? handle.close() }
            var data = Data()
            while let chunk = try handle.read(upToCount: 1024 * 1024), !chunk.isEmpty {
                guard data.count + chunk.count <= limit else { throw BookBackupError.tooLarge }
                data.append(chunk)
            }
            return data
        }
    }
    static func recoveryURL() throws -> URL {
        let folder = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        return folder.appendingPathComponent("BookExView-before-restore.json")
    }
    static func saveRecovery(_ value: BookBackupPayload) throws {
        try encode(value).write(to: recoveryURL(), options: [.atomic, .completeFileProtection])
    }
}

struct BookBackupDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }
    var data: Data
    init(data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else { throw BookBackupError.invalid }
        self.data = data
    }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents: data) }
}

@MainActor
struct BookBackupScreen: View {
    @ObservedObject var store: FolderStore
    @ObservedObject var settings: DisplaySettings
    @AppStorage("bookexview.lastBackup.v1") private var lastBackup = 0.0
    @State private var document: BookBackupDocument?
    @State private var exporting = false
    @State private var importing = false
    @State private var working = false
    @State private var exportName = "BookExView_Backup"
    @State private var exportRecovery = false
    @State private var pending: BookBackupPayload?
    @State private var merge = true
    @State private var confirm = false
    @State private var message: String?
    @State private var relink: RegisteredRoot?
    @State private var hasRecovery = false

    var body: some View {
        Form {
            Section("バックアップ") {
                Button("バックアップファイルを作成") { makeExport(recovery: false) }.disabled(working || !store.canManageBackup)
                LabeledContent("最終バックアップ", value: lastBackup == 0 ? "未実施" : Date(timeIntervalSince1970: lastBackup).formatted(date: .numeric, time: .shortened))
                Text("閲覧履歴・お気に入り・ルート情報・表示設定・スクロール位置を保存します。書籍本体・保存済みパスワード・キャッシュは含みません。ファイルには書籍名やフォルダ情報が含まれます。").font(.caption)
            }
            Section("復元") {
                Button("バックアップファイルから復元") { importing = true }.disabled(working || !store.canManageBackup)
                if let pending {
                    Text(pending.createdAt.formatted(date: .numeric, time: .shortened))
                    LabeledContent("登録ルート", value: String(pending.roots.count))
                    LabeledContent("閲覧情報", value: String(pending.recordCount))
                    LabeledContent("お気に入り", value: String(pending.favoriteCount))
                    Picker("復元方式", selection: $merge) {
                        Text("統合復元").tag(true)
                        Text("上書き復元").tag(false)
                    }
                    Text(merge ? "同じルートID・書籍パスは現在の情報を優先します。現在の設定を維持します。" : "現在の閲覧情報・ルート・設定を置き換えます。書籍とKeychainは変更しません。").font(.caption)
                    Button("復元を実行", role: merge ? nil : .destructive) { confirm = true }.disabled(working || !store.canManageBackup)
                    Button("選択を解除") { self.pending = nil }
                }
                Text("復元前のデータはアプリ内に自動保存します。次の復元で更新されます。").font(.caption)
                Button("復元直前のバックアップを取り出す") { makeExport(recovery: true) }.disabled(!hasRecovery || working)
            }
            Section("ルートの再接続") {
                ForEach(store.registeredRoots) { item in
                    Button(item.name + " を再指定") { relink = item }.disabled(working || !store.canManageBackup)
                }
                Text("機種変更などで開けない場合は、元と同じ書籍構成のフォルダを指定してください。ルートIDと履歴を維持します。").font(.caption)
            }
            if working { ProgressView("処理中…") }
        }
        .navigationTitle("バックアップ・復元")
        .onAppear { refreshRecovery() }
        .fileExporter(isPresented: $exporting, document: document, contentType: .json, defaultFilename: exportName) { result in
            if case .success = result { if !exportRecovery { lastBackup = Date().timeIntervalSince1970 }; message = "保存しました。" }
            if case .failure(let error) = result { message = error.localizedDescription }
            document = nil
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.json]) { result in
            switch result {
            case .failure(let error): message = error.localizedDescription
            case .success(let url):
                working = true
                Task {
                    let result = await Task.detached { Result { try BookBackupCodec.decode(BookBackupCodec.read(url)) } }.value
                    working = false
                    switch result {
                    case .success(let value): pending = value; merge = true
                    case .failure(let error): pending = nil; message = error.localizedDescription
                    }
                }
            }
        }
        .confirmationDialog(merge ? "統合復元しますか？" : "現在のデータを上書きしますか？", isPresented: $confirm, titleVisibility: .visible) {
            Button("復元する", role: merge ? nil : .destructive) {
                guard let pending else { return }
                working = true
                store.restoreBackup(pending, merge: merge, settings: settings) { result in
                    working = false; refreshRecovery()
                    switch result {
                    case .success: self.pending = nil; message = "復元しました。必要に応じてルートを再接続してください。"
                    case .failure(let error): message = error.localizedDescription
                    }
                }
            }
            Button("キャンセル", role: .cancel) {}
        }
        .sheet(item: $relink) { item in
            FolderPicker { url in
                relink = nil
                if let url { store.selectRoot(url, relinkID: item.id) }
            }
        }
        .alert("バックアップ・復元", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
            Button("OK") { message = nil }
        } message: { Text(message ?? "") }
    }

    private func refreshRecovery() {
        hasRecovery = (try? BookBackupCodec.recoveryURL()).map { FileManager.default.fileExists(atPath: $0.path) } ?? false
    }
    private func makeExport(recovery: Bool) {
        let snapshot = store.backupSnapshot(display: settings.values)
        working = true
        Task {
            let result = await Task.detached { Result {
                if recovery { return try BookBackupCodec.read(BookBackupCodec.recoveryURL()) }
                return try BookBackupCodec.encode(snapshot)
            } }.value
            working = false
            switch result {
            case .success(let data):
                let formatter = DateFormatter(); formatter.dateFormat = "yyyyMMdd_HHmmss"
                exportName = (recovery ? "BookExView_BeforeRestore_" : "BookExView_Backup_") + formatter.string(from: Date())
                exportRecovery = recovery
                document = BookBackupDocument(data: data)
                exporting = true
            case .failure(let error): message = error.localizedDescription
            }
        }
    }
}
