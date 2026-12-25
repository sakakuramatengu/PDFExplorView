import SwiftUI
import UniformTypeIdentifiers

struct PageBookmark: Codable, Identifiable {
    var id = UUID()
    var page: Int
    var note: String
}

enum ReadingDay {
    static func key(_ date: Date) -> String {
        let c = Calendar.current.dateComponents([.year,.month,.day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }
}

enum CSVExport {
    static func encode(_ rows: [[String]]) -> Data {
        let text = rows.map { row in row.map { value in
            // Prevent spreadsheet formula execution from user-controlled names.
            let safe = ["=","+","-","@","\t","\r"].contains(String(value.prefix(1))) ? "'" + value : value
            return "\"" + safe.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        }.joined(separator: ",") }.joined(separator: "\r\n")
        return Data(("\u{FEFF}" + text + "\r\n").utf8)
    }
}

struct CSVDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.commaSeparatedText] }
    var data: Data
    init(data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws { data = configuration.file.regularFileContents ?? Data() }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents: data) }
}

@MainActor
struct HistoryManagementScreen: View {
    @ObservedObject var store: FolderStore
    @State private var selected = Set<String>()
    @State private var monthly = false
    @State private var confirm = false
    @State private var reset = false
    @State private var all = false
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        List {
            Section("閲覧冊数") {
                Picker("集計単位", selection: $monthly) { Text("日別").tag(false); Text("月別").tag(true) }.pickerStyle(.segmented)
                ForEach(store.readingCounts(monthly: monthly), id: \.0) { row in
                    LabeledContent(row.0, value: "\(row.1)冊")
                }
                Text("同じ期間に同じ書籍を何度開いても1冊。旧版の過去履歴は最終閲覧日のみ反映します。履歴削除後も集計は保持します。").font(.caption)
            }
            Section("履歴管理（選択中のルート）") {
                Button("全選択") { selected = Set(store.viewedRecords.map(\.relativePath)) }
                Button("選択解除") { selected = [] }
                Button("選択した履歴を削除", role: .destructive) { reset = false; all = false; confirm = true }.disabled(selected.isEmpty)
                Button("選択した進捗をリセット", role: .destructive) { reset = true; all = false; confirm = true }.disabled(selected.isEmpty)
                Button("すべての履歴を削除", role: .destructive) { reset = false; all = true; confirm = true }.disabled(store.viewedRecords.isEmpty)
            }
            ForEach(store.viewedRecords) { record in
                Button {
                    if selected.contains(record.id) { selected.remove(record.id) } else { selected.insert(record.id) }
                } label: {
                    HStack {
                        Image(systemName: selected.contains(record.id) ? "checkmark.circle.fill" : "circle")
                        VStack(alignment: .leading) {
                            Text(record.name).foregroundStyle(.primary)
                            Text(record.parentName).font(.caption).foregroundStyle(.secondary)
                            if let date = record.viewedAt { Text(date.formatted()).font(.caption2).foregroundStyle(.secondary) }
                        }
                    }
                }
            }
        }.navigationTitle("閲覧履歴管理")
        .toolbar { ToolbarItem(placement: .cancellationAction) { Button("閉じる") { dismiss() } } }
        .confirmationDialog(reset ? "未読・1ページ目に戻しますか？" : "履歴一覧から削除しますか？", isPresented: $confirm, titleVisibility: .visible) {
            Button("実行", role: .destructive) {
                store.changeHistory(all ? Set(store.viewedRecords.map(\.relativePath)) : selected, reset: reset)
                selected = []
            }
        } message: { Text("書籍・お気に入り・しおりは変更しません。履歴削除のみの場合は既読状態と保存ページも維持します。") }
        .onChange(of: store.rootIdentity) { _ in selected = [] }
    }
}

@MainActor
struct CSVCacheScreen: View {
    @ObservedObject var store: FolderStore
    @State private var busy = false
    @State private var exporting = false
    @State private var document = CSVDocument(data: Data())
    @State private var name = "BookExView"
    @State private var size: Int64 = 0
    @State private var confirm = false
    var body: some View {
        Form {
            Section("CSV出力（選択中のルート）") {
                if store.excludesRecursiveFilters { Text("NASはCSV出力対象外です。") }
                else {
                    ForEach(["library","history","status","favorites","folders"], id: \.self) { kind in
                        Button(["library":"所蔵書籍一覧","history":"閲覧履歴","status":"既読・未読情報","favorites":"お気に入り","folders":"フォルダ別集計"][kind] ?? kind) {
                            busy = true
                            Task {
                                defer { busy = false }
                                do { document = CSVDocument(data: try await store.csvData(kind)); name = "BookExView-" + kind; exporting = true }
                                catch { store.errorMessage = "CSV出力に失敗しました。\\n" + error.localizedDescription }
                            }
                        }.disabled(busy || store.rootIdentity == nil || store.isBusy)
                    }
                }
                if busy { ProgressView("集計中") }
                Text("UTF-8 BOM付き。ファイルアプリで保存先を選択します。").font(.caption)
            }
            Section("キャッシュ") {
                LabeledContent("一時書籍キャッシュ", value: ByteCountFormatter.string(fromByteCount: size, countStyle: .file))
                Button("キャッシュを削除", role: .destructive) { confirm = true }.disabled(!store.canClearReaderCaches)
                Text("表紙・冊数のメモリキャッシュも削除します。メモリ使用量はOS管理のため表示対象外です。").font(.caption)
            }
        }.navigationTitle("CSV・キャッシュ")
        .task { refreshSize() }
        .confirmationDialog("キャッシュを削除しますか？", isPresented: $confirm) {
            Button("削除", role: .destructive) { store.clearReaderCaches(); refreshSize() }
        }
        .fileExporter(isPresented: $exporting, document: document, contentType: .commaSeparatedText, defaultFilename: name) { result in
            if case .failure(let error) = result { store.errorMessage = error.localizedDescription }
        }
    }
    private func refreshSize() {
        let urls = FileManager.default.enumerator(at: ReaderCacheLease.base, includingPropertiesForKeys: [.fileSizeKey,.isRegularFileKey])
        var total: Int64 = 0
        while let url = urls?.nextObject() as? URL {
            if let v = try? url.resourceValues(forKeys: [.fileSizeKey,.isRegularFileKey]), v.isRegularFile == true { total += Int64(v.fileSize ?? 0) }
        }
        size = total
    }
}
