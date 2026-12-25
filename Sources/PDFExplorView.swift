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
    @State private var favoriteQuery = ""
    @State private var favoriteFilter = "all"
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        Group {
            if let item = store.reader {
                PDFReaderView(item: item, values: settings.values,
                              isFavorite: store.favorite(forPDF: item.relativePath) != nil,
                              favoriteBusy: store.favoritesBusy,
                              onFavorite: { store.toggleReaderFavorite(item) },
                              onClose: { store.closeReader() }, nextName: store.nextVolume(after: item)?.name,
                              onNext: { store.openNextVolume(after: item) }, onPage: { index in
                    store.updatePage(readerID: item.id, pageIndex: index)
                }, onImagesViewed: { indices, current in
                    store.updateImageVisits(readerID: item.id, indices: indices, current: current)
                }, savedBookmarks: store.bookmarks(for: item.relativePath), onBookmarks: { store.saveBookmarks($0, for: item.relativePath) })
                .id(item.id)
            } else {
                TabView(selection: $selectedTab) {
                    BrowserScreen(store: store, settings: settings, query: $historyQuery,
                                  filter: $historyFilter, isHistory: true, isFavorites: false, isActive: selectedTab == "history" && scenePhase == .active, chooseRoot: { showPicker = true },
                                  openLocation: { record in
                        browseQuery = ""
                        store.openLocation(record)
                        selectedTab = "browse"
                    }, openFolder: openFolder)
                    .tabItem { Label("閲覧履歴", systemImage: "clock.arrow.circlepath") }.tag("history")

                    BrowserScreen(store: store, settings: settings, query: $favoriteQuery,
                                  filter: $favoriteFilter, isHistory: false, isFavorites: true, isActive: selectedTab == "favorite" && scenePhase == .active, chooseRoot: { showPicker = true },
                                  openLocation: { _ in }, openFolder: openFolder)
                    .tabItem { Label("お気に入り", systemImage: "star") }.tag("favorite")

                    BrowserScreen(store: store, settings: settings, query: $browseQuery,
                                  filter: $historyFilter, isHistory: false, isFavorites: false, isActive: selectedTab == "browse" && scenePhase == .active, chooseRoot: { showPicker = true },
                                  openLocation: { _ in }, openFolder: openFolder)
                    .tabItem { Label("ブラウズ", systemImage: "folder") }.tag("browse")

                    SettingsScreen(store: store, settings: settings, chooseRoot: { showPicker = true }, openFolder: { openFolder($0, false) }, openPasswordFolder: { rootID, relative in
                        browseQuery = ""
                        selectedTab = "browse"
                        store.showPasswordFolder(rootID: rootID, relative: relative)
                    }, isActive: selectedTab == "settings" && scenePhase == .active)
                        .tabItem { Label("設定", systemImage: "gearshape") }.tag("settings")
                }
            }
        }
        .preferredColorScheme(settings.colorScheme)
        .task { store.restoreIfNeeded() }
        .onChange(of: selectedTab) { tab in
            if tab == "favorite" { store.refreshFavorites(force: true) }
        }
        .onChange(of: scenePhase) { phase in
            if phase == .active {
                // Refresh when returning to favorites; otherwise allow the
                // UI to resume without forcing an expensive relocation scan.
                store.refreshTracking()
            } else {
                ScrollAnchors.shared.flush()
                store.flushHistoryForBackground()
            }
        }
        .sheet(isPresented: $showPicker) {
            RootSelectionScreen { url in
                showPicker = false
                if let url {
                    browseQuery = ""
                    selectedTab = "browse"
                    store.selectRoot(url)
                }
            }
        }
        .sheet(item: $store.passwordRequest) { request in
            BookPasswordScreen(request: request) { password, save in store.submitPassword(request, password: password, save: save) }
        }
        .alert(store.errorMessage != nil ? "読み込み・保存エラー" : "変更完了", isPresented: Binding(
            get: { store.errorMessage != nil || store.actionMessage != nil },
            set: { if !$0 { store.errorMessage = nil; store.actionMessage = nil } }
        )) {
            Button("OK", role: .cancel) { store.errorMessage = nil; store.actionMessage = nil }
        } message: { Text(store.errorMessage ?? store.actionMessage ?? "") }
    }

    private func openFolder(_ entry: FolderEntry, _ parent: Bool) {
        browseQuery = ""
        if parent { store.showParent(of: entry) } else { store.enter(entry) }
        selectedTab = "browse"
    }

}

@MainActor
struct RootSelectionScreen: View {
    let onResult: (URL?) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var showDocumentPicker = false
    var body: some View {
        NavigationStack {
            List {
                Section {
                    Button { showDocumentPicker = true } label: {
                        Label("iPhone・ファイルから選ぶ", systemImage: "folder")
                    }
                }
                Section("ネットワーク共有（NAS・PC）") {
                    Text("同じWi-Fiに接続し、iPhone標準の「ファイル」でNASまたはPCの共有フォルダに接続してください。専用サーバーアプリは不要です。")
                        .font(.footnote).foregroundStyle(.secondary)
                    VStack(alignment: .leading, spacing: 8) {
                        Text("1. 「ファイル」アプリ → ブラウズ → その他 → サーバへ接続")
                        Text("2. SMBアドレス（例：smb://192.168.1.10）を入力")
                        Text("3. 必要に応じてユーザー名とパスワードを入力")
                        Text("4. BookExViewへ戻り、接続先の共有フォルダを選択")
                    }.font(.subheadline)
                    Button { showDocumentPicker = true } label: {
                        Label("接続済みの共有フォルダを選ぶ", systemImage: "externaldrive.connected.to.line.below")
                    }
                    Text("共有フォルダの選択や書き込みはiOSと接続先の権限に依存します。選択できない場合は「ファイル」で接続を確認してください。")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .navigationTitle("ルートフォルダ")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("キャンセル") { dismiss() } } }
            .sheet(isPresented: $showDocumentPicker) {
                FolderPicker { url in
                    showDocumentPicker = false
                    if let url { onResult(url) }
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
        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) { onResult(nil) }
    }
}


