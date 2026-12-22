import SwiftUI
import UIKit
import UniformTypeIdentifiers
import PDFKit

@main
struct PDFExplorViewApp: App {
    var body: some Scene { WindowGroup { ContentView() } }
}

@MainActor
struct ContentView: View {
    @StateObject private var store = FolderStore()
    @State private var showPicker = false
    @State private var showDiagnostics = false
    @State private var showingHistory = false

    var body: some View {
        Group {
            if let item = store.reader {
                PDFReaderView(item: item, onClose: { store.closeReader() }, onPage: { index in
                    store.updatePage(readerID: item.id, pageIndex: index)
                })
                .id(item.id)
            } else {
                browser
            }
        }
        .task { store.restoreIfNeeded() }
        .alert("読み込みエラー", isPresented: Binding(
            get: { store.errorMessage != nil },
            set: { if !$0 { store.errorMessage = nil } }
        )) {
            Button("OK", role: .cancel) { store.errorMessage = nil }
        } message: {
            Text(store.errorMessage ?? "")
        }
    }

    private var browser: some View {
        NavigationStack {
            List {
                if showingHistory {
                    Section("最終閲覧順") {
                        if store.viewedRecords.isEmpty {
                            Text("閲覧履歴はありません").foregroundStyle(.secondary)
                        }
                        ForEach(store.viewedRecords) { record in
                            Button {
                                store.openHistory(record.relativePath)
                            } label: {
                                HStack(spacing: 12) {
                                    Image(systemName: "doc.richtext").foregroundStyle(Color.red)
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(record.name).foregroundStyle(Color.primary)
                                        if !record.parentName.isEmpty {
                                            Text(record.parentName).font(.caption).foregroundStyle(.secondary)
                                        }
                                        ReadingMetadata(record: record)
                                    }
                                    Spacer(minLength: 4)
                                }
                            }
                            .buttonStyle(.plain)
                            .disabled(store.isBusy)
                            .contextMenu {
                                Button("既読にする") { store.mark(record.relativePath, as: .read) }
                                Button("未読にする") { store.mark(record.relativePath, as: .unread) }
                            }
                        }
                    }
                } else {
                    Section("フォルダ接続") {
                        LabeledContent("ルート", value: store.rootName ?? "未指定")
                        Text(store.status).font(.footnote)
                            .foregroundStyle(.secondary)
                        Button {
                            showPicker = true
                        } label: {
                            Label("ルートフォルダを選択", systemImage: "folder.badge.plus")
                        }
                        .disabled(store.isBusy)
                        if store.rootName != nil {
                            Button {
                                store.reload()
                            } label: {
                                Label("一覧を更新", systemImage: "arrow.clockwise")
                            }
                            .disabled(store.isBusy)
                        }
                    }
                    if let rootName = store.rootName {
                        Section {
                            if store.path.count > 1 {
                                Button {
                                    store.goUp()
                                } label: {
                                    Label("上のフォルダへ", systemImage: "chevron.left")
                                }
                                .disabled(store.isBusy)
                            }
                            Text(store.path.map { $0.lastPathComponent }.joined(separator: " / "))
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .accessibilityLabel("現在のフォルダ: " + store.path.map { $0.lastPathComponent }.joined(separator: " / "))
                        } header: { Text("現在の場所") }
                        Section {
                            if store.entries.isEmpty && !store.isBusy {
                                Text("フォルダ・PDFがありません").foregroundStyle(.secondary)
                            }
                            ForEach(store.entries) { entry in
                                Button {
                                    if entry.isFolder {
                                        store.enter(entry)
                                    } else {
                                        store.openPDF(entry)
                                    }
                                } label: {
                                    HStack(spacing: 12) {
                                        Image(systemName: entry.isFolder ? "folder.fill" : "doc.richtext")
                                            .foregroundStyle(entry.isFolder ? Color.accentColor : Color.red)
                                        VStack(alignment: .leading, spacing: 4) {
                                            Text(entry.name)
                                                .foregroundStyle(Color.primary)
                                                .multilineTextAlignment(.leading)
                                            if !entry.isFolder {
                                                ReadingMetadata(record: store.record(for: entry))
                                            }
                                        }
                                        Spacer()
                                        if entry.isFolder {
                                            Image(systemName: "chevron.right")
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                        }
                                    }
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .disabled(store.isBusy)
                                .contextMenu {
                                    if !entry.isFolder {
                                        Button("既読にする") { store.mark(entry, as: .read) }
                                        Button("未読にする") { store.mark(entry, as: .unread) }
                                    }
                                }
                            }
                        } header: {
                            Text("\(store.path.last?.lastPathComponent ?? rootName) — \(store.entries.count) 件")
                        }
                    } else if !store.isBusy {
                        Section {
                            Text("「ルートフォルダを選択」から、このiPhone内のChromeフォルダを選択してください。PDFをコピーせず、選択したフォルダ内を読み取ります。")
                                .font(.footnote)
                        }
                    }
                } // Folder display
                if store.isBusy {
                    Section {
                        HStack {
                            ProgressView()
                            Text("読み込み中…")
                        }
                    }
                }
            }
            .navigationTitle(showingHistory ? "閲覧履歴" : "PDFExplorView")
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button {
                        showingHistory.toggle()
                    } label: {
                        Label(showingHistory ? "フォルダ" : "履歴",
                              systemImage: showingHistory ? "folder" : "clock.arrow.circlepath")
                    }
                    .disabled(store.isBusy)
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button {
                        showDiagnostics = true
                    } label: {
                        Image(systemName: "gearshape")
                    }
                    .accessibilityLabel("動作確認設定")
                }
            }
            .sheet(isPresented: $showPicker) {
                FolderPicker { url in
                    showPicker = false
                    if let url { store.selectRoot(url) }
                }
            }
            .sheet(isPresented: $showDiagnostics) {
                NavigationStack {
                    DiagnosticsView()
                        .toolbar {
                            ToolbarItem(placement: .confirmationAction) {
                                Button("閉じる") { showDiagnostics = false }
                            }
                        }
                }
            }

        }
    }
}

struct FolderPicker: UIViewControllerRepresentable {
    let onResult: (URL?) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onResult: onResult) }

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.folder], asCopy: false)
        picker.allowsMultipleSelection = false
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ controller: UIDocumentPickerViewController, context: Context) {}

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let onResult: (URL?) -> Void
        init(onResult: @escaping (URL?) -> Void) { self.onResult = onResult }
        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            onResult(urls.first)
        }
        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            onResult(nil)
        }
    }
}

struct ReadingMetadata: View {
    let record: ReadingRecord?

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 8) {
                Text(record?.status.title ?? "未読")
                    .foregroundStyle(record?.status == .read ? Color.green :
                        record?.status == .reading ? Color.accentColor : Color.secondary)
                if let record, record.status != .unread, record.pageCount > 0 {
                    Text("\(record.pageIndex + 1)/\(record.pageCount)ページ")
                        .foregroundStyle(.secondary)
                }
            }
            if let date = record?.viewedAt {
                Text(date.formatted(.dateTime.year().month(.twoDigits).day(.twoDigits).hour().minute()))
                    .foregroundStyle(.secondary)
            }
        }
        .font(.caption)
    }
}

struct DiagnosticsView: View {
    @AppStorage("pdfexplorview.restoreLastPDF.v1") private var restoreLastPDF = true
    @AppStorage("testCounter") private var counter = 0
    @AppStorage("testToggle") private var enabled = false

    var body: some View {
        Form {
            Section("閲覧設定") {
                Toggle("閲覧中に終了したPDFを復元", isOn: $restoreLastPDF)
            }
            Section("アプリ情報") {
                LabeledContent("アプリ名", value: "PDFExplorView")
                LabeledContent("バージョン", value: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "不明")
                Label("起動成功", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
            }
            Section("設定保存テスト（Ver0.2から引継ぎ）") {
                Toggle("テスト設定", isOn: $enabled)
                LabeledContent("カウンター", value: String(counter))
                Button("カウンターを増やす") { if counter < Int.max { counter += 1 } }
                Button("カウンターを減らす") { if counter > 0 { counter -= 1 } }
                Button("リセット", role: .destructive) { counter = 0; enabled = false }
            }
        }
        .navigationTitle("動作確認設定")
        .navigationBarTitleDisplayMode(.inline)
    }
}
