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
                })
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

                    SettingsScreen(store: store, settings: settings, chooseRoot: { showPicker = true }, openFolder: { openFolder($0, false) })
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
                if selectedTab == "favorite" { store.refreshFavorites(force: true) }
            } else {
                ScrollAnchors.shared.flush()
                store.flushHistoryForBackground()
            }
        }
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
