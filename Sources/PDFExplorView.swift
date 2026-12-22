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

    var body: some View {
        NavigationStack {
            List {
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
                                    Text(entry.name)
                                        .foregroundStyle(Color.primary)
                                        .multilineTextAlignment(.leading)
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
                if store.isBusy {
                    Section {
                        HStack {
                            ProgressView()
                            Text("読み込み中…")
                        }
                    }
                }
            }
            .navigationTitle("PDFExplorView")
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button {
                        showDiagnostics = true
                    } label: {
                        Image(systemName: "gearshape")
                    }
                    .accessibilityLabel("動作確認設定")
                }
            }
            .task { store.restoreIfNeeded() }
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
            .sheet(item: $store.reader) { item in
                PDFReaderView(item: item)
            }
            .alert("読み込みエラー", isPresented: Binding(
                get: { store.errorMessage != nil },
                set: { if !$0 { store.errorMessage = nil } }
            )) {
                Button("OK", role: .cancel) { store.errorMessage = nil }
            } message: {
                Text(store.errorMessage ?? "")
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

struct PDFReaderView: View {
    let item: ReaderItem
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Text(item.name).font(.subheadline).lineLimit(2)
                    .padding(.horizontal).padding(.top, 6)
                Text("全 \(item.document.pageCount) ページ").font(.caption)
                    .foregroundStyle(.secondary).padding(.bottom, 6)
                PDFCanvas(document: item.document)
            }
            .navigationTitle("PDF閲覧")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("閉じる") { dismiss() }
                }
            }
        }
    }
}

struct PDFCanvas: UIViewRepresentable {
    let document: PDFDocument

    func makeUIView(context: Context) -> PDFView {
        let view = PDFView()
        view.backgroundColor = .secondarySystemBackground
        view.displayMode = .singlePageContinuous
        view.displayDirection = .vertical
        view.document = document
        view.autoScales = true
        return view
    }

    func updateUIView(_ view: PDFView, context: Context) {
        if view.document !== document {
            view.document = document
            view.autoScales = true
        }
    }
}

struct DiagnosticsView: View {
    @AppStorage("testCounter") private var counter = 0
    @AppStorage("testToggle") private var enabled = false

    var body: some View {
        Form {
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
