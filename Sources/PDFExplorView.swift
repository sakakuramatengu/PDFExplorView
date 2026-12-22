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
    @StateObject private var settings = DisplaySettings()
    @AppStorage("pdfexplorview.lastTab.v1") private var selectedTab = "browse"
    @State private var showPicker = false
    @State private var browseQuery = ""
    @State private var historyQuery = ""
    @State private var historyFilter = "all"

    var body: some View {
        Group {
            if let item = store.reader {
                PDFReaderView(item: item, values: settings.values,
                              onClose: { store.closeReader() }, onPage: { index in
                    store.updatePage(readerID: item.id, pageIndex: index)
                })
                .id(item.id)
            } else {
                TabView(selection: $selectedTab) {
                    BrowserScreen(store: store, settings: settings, query: $historyQuery,
                                  filter: $historyFilter, isHistory: true, chooseRoot: { showPicker = true },
                                  openLocation: { record in
                        browseQuery = ""
                        store.openLocation(record)
                        selectedTab = "browse"
                    })
                    .tabItem { Label("閲覧履歴", systemImage: "clock.arrow.circlepath") }.tag("history")

                    NavigationStack {
                        VStack(spacing: 12) {
                            Image(systemName: "star").font(.system(size: 32)).foregroundStyle(.secondary)
                            Text("お気に入り")
                            Text("ファイル・フォルダのお気に入りはVer1.3で追加予定です。")
                                .font(.footnote).multilineTextAlignment(.center).foregroundStyle(.secondary)
                        }.padding(24).navigationTitle("お気に入り")
                    }
                    .tabItem { Label("お気に入り", systemImage: "star") }.tag("favorite")

                    BrowserScreen(store: store, settings: settings, query: $browseQuery,
                                  filter: $historyFilter, isHistory: false, chooseRoot: { showPicker = true },
                                  openLocation: { _ in })
                    .tabItem { Label("ブラウズ", systemImage: "folder") }.tag("browse")

                    SettingsScreen(store: store, settings: settings, chooseRoot: { showPicker = true })
                        .tabItem { Label("設定", systemImage: "gearshape") }.tag("settings")
                }
            }
        }
        .preferredColorScheme(settings.colorScheme)
        .task { store.restoreIfNeeded() }
        .sheet(isPresented: $showPicker) {
            FolderPicker { url in
                showPicker = false
                if let url {
                    browseQuery = ""
                    selectedTab = "browse"
                    store.selectRoot(url)
                }
            }
        }
        .alert("読み込みエラー", isPresented: Binding(
            get: { store.errorMessage != nil },
            set: { if !$0 { store.errorMessage = nil } }
        )) {
            Button("OK", role: .cancel) { store.errorMessage = nil }
        } message: { Text(store.errorMessage ?? "") }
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
        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) { onResult(nil) }
    }
}
