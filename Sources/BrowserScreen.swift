import SwiftUI
import UIKit

private struct BrowserRow: Identifiable {
    let entry: FolderEntry
    let record: ReadingRecord?
    let latest: Date?
    var favorite: FavoriteRecord? = nil
    var matchCount: Int? = nil
    var filterParent: String? = nil
    var imageBook = false
    var id: URL { entry.url }
}

private struct RowAnchor: Equatable {
    let id: String
    let y: CGFloat
}

private struct RowOffsetKey: PreferenceKey {
    static var defaultValue: RowAnchor? = nil
    static func reduce(value: inout RowAnchor?, nextValue: () -> RowAnchor?) {
        guard let next = nextValue() else { return }
        if value == nil || next.y < value!.y { value = next }
    }
}

private struct RowsKey: Equatable {
    let revision: UUID
    let context: String
    let query: String
    let filter: String
    let sort: String
    let searchRevision: UUID
}

private final class BrowserRowsCache {
    var key: RowsKey?
    var rows: [BrowserRow] = []
    var visibleAnchor: String?
}

@MainActor
struct BrowserScreen: View {
    @ObservedObject var store: FolderStore
    @ObservedObject var settings: DisplaySettings
    @Binding var query: String
    @Binding var filter: String
    let isHistory: Bool
    let isFavorites: Bool
    let isActive: Bool
    let chooseRoot: () -> Void
    let openLocation: (ReadingRecord) -> Void
    let openFolder: (FolderEntry, Bool) -> Void
    @State private var batch: BatchMark?
    @State private var selecting = false
    @State private var selected: Set<URL> = []
    @State private var management: ManagementRequest?
    @State private var downloadRequest: DownloadRequest?
    @State private var statsEntry: FolderEntry?
    @State private var editing: FolderEntry?
    @State private var renameText = ""
    @State private var deleteRequest: DeleteRequest?
    @State private var dragMove: BrowserMoveDrag?
    private struct DeleteRequest: Identifiable {
        let id = UUID()
        let items: [FolderEntry]
    }
    @AppStorage("pdfexplorview.favoriteSort.v1") private var favoriteSort = "added"
    private var isBrowse: Bool { !isHistory && !isFavorites }
    private struct BatchMark: Identifiable {
        let id = UUID()
        let entry: FolderEntry
        let state: ReadStatus
    }
    @State private var results: [FolderEntry] = []
    @State private var searchRevision = UUID()
    @State private var managementRevision = UUID()
    @State private var cachedRows = BrowserRowsCache()
    @State private var searching = false
    @State private var browseStatus = "all"
    @State private var browseType = "all"
    @State private var recursiveSearch = true
    @State private var historySort = "date"
    @State private var flatFilter = false
    @State private var inventory: FilterInventory?
    @State private var inventoryKey = ""
    @State private var filterLoading = false
    @State private var selectedTags: Set<String> = []
    @State private var tagAND = true
    @State private var showTagFilter = false
    @State private var tagTarget: FolderEntry?
    @State private var showTags = false
    private var filtering: Bool { isBrowse && !store.excludesRecursiveFilters && (browseStatus != "all" || browseType != "all" || !selectedTags.isEmpty) }
    private var filterTaskKey: String { filtering && isActive ? store.currentFolderKey + "|" + store.listingRevision.uuidString + "|" + managementRevision.uuidString : "" }
    private var effectiveFilter: String { isBrowse ? (filtering ? browseStatus + "|" + browseType + "|" + selectedTags.sorted().joined(separator: "|") + String(tagAND) + "|" + String(flatFilter) : "all") : filter }
    private var effectiveSort: String { isHistory ? historySort : isFavorites ? favoriteSort : config.sort.rawValue }
    @State private var showListSettings = false
    @State private var showRootManagement = false
    @State private var positionReady = false
    @State private var anchorContext = ""
    @State private var restoreToken = UUID()

    private var config: DisplayValues { settings.values }
    private var contextKey: String {
        let rootKey = store.currentFolderKey.components(separatedBy: "/").first ?? ""
        if isHistory { return "history/" + rootKey }
        if isFavorites { return "favorite/" + rootKey }
        return "browse/" + store.currentFolderKey
    }
    private var searchKey: String { store.currentFolderKey + "|" + query.trimmingCharacters(in: .whitespacesAndNewlines) + "|" + String(isActive) + "|" + managementRevision.uuidString + "|" + String(recursiveSearch) + "|" + store.listingRevision.uuidString + "|" + String(filtering) }
    private var rows: [BrowserRow] {
        let key = RowsKey(revision: store.rowsRevision, context: contextKey, query: query,
                          filter: effectiveFilter, sort: effectiveSort, searchRevision: searchRevision)
        if cachedRows.key == key { return cachedRows.rows }
        let result = buildRows()
        cachedRows.key = key
        cachedRows.rows = result
        return result
    }

    private func buildRows() -> [BrowserRow] {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if isHistory {
            let history = store.viewedRecords.filter { record in
                (filter == "all" || (filter == "read" ? record.status == .read : record.status == .reading)) &&
                BrowserSearch.matches(text, in: record.name + " " + record.parentName)
            }.compactMap { record in
                store.entry(for: record).map { BrowserRow(entry: $0, record: record, latest: record.viewedAt) }
            }
            if historySort == "date" { return history }
            return history.sorted { ordered($0, $1, by: historySort) }
        }
        if isFavorites {
            let list = store.favorites.filter { item in
                (filter == "all" || (filter == "folder" ? item.isFolder : !item.isFolder)) &&
                BrowserSearch.matches(text, in: item.name + " " + item.parentName)
            }.compactMap { item -> BrowserRow? in
                guard let entry = store.entry(for: item) else { return nil }
                return BrowserRow(entry: entry, record: store.record(for: entry), latest: store.lastViewed(for: entry), favorite: item)
            }
            return list.sorted { a, b in
                if favoriteSort == "added", let ad = a.favorite?.addedAt, let bd = b.favorite?.addedAt, ad != bd { return ad > bd }
                if favoriteSort == "date" {
                    let ad = a.latest ?? .distantPast, bd = b.latest ?? .distantPast
                    if ad != bd { return ad > bd }
                }
                return ordered(a, b, by: favoriteSort)
            }
        }
        if filtering { return filteredRows(text) }
        let items = text.isEmpty ? store.entries : recursiveSearch ? results : store.entries.filter { BrowserSearch.matches(text, in: $0.name) }
        let data = items.map { BrowserRow(entry: $0, record: store.record(for: $0), latest: store.lastViewed(for: $0)) }
        if (text.isEmpty || !recursiveSearch) && config.sort == .name { return data }
        return data.sorted { ordered($0, $1, by: config.sort.rawValue) }
    }

    private func filteredRows(_ text: String) -> [BrowserRow] {
        guard inventoryKey == filterTaskKey, let inventory, let current = store.path.last else { return [] }
        let base = current.standardizedFileURL.path
        let root = store.path.first?.standardizedFileURL.path
        var folders: [String: FolderEntry] = [:]
        for entry in inventory.entries where entry.isFolder { folders[entry.url.standardizedFileURL.path] = entry }
        var seenImages = Set<String>()
        var matched: [BrowserRow] = []
        var counts: [String: Int] = [:]
        var direct: [BrowserRow] = []
        for file in inventory.entries where !file.isFolder {
            let parent = file.url.deletingLastPathComponent()
            let parentPath = parent.standardizedFileURL.path
            let image = BookFormat.isImage(file.url)
            let grouped = image && parentPath != root && parentPath != base
            let entry = grouped ? (folders[parentPath] ?? FolderEntry(url: parent, isFolder: true)) : file
            if browseType == "pdf" && file.url.pathExtension.lowercased() != "pdf" { continue }
            if browseType == "archive" && !BookFormat.isArchive(file.url) { continue }
            if browseType == "image" && !image { continue }
            let relative = store.relativePath(for: entry) ?? entry.name
            let actualTags = store.tags(at: relative, inherited: true)
            guard selectedTags.isEmpty || (tagAND ? selectedTags.isSubset(of: actualTags) : !selectedTags.isDisjoint(with: actualTags)) else { continue }
            guard BrowserSearch.matches(text, in: relative + " " + file.name) else { continue }
            let record = image && parentPath != root ? store.record(for: FolderEntry(url: parent, isFolder: true)) : store.record(for: entry)
            let status = record?.status ?? .unread
            if browseStatus == "read" && status != .read { continue }
            if browseStatus == "reading" && status != .reading { continue }
            if browseStatus == "unread" && status != .unread { continue }
            if grouped && !seenImages.insert(parentPath).inserted { continue }
            let parentLabel = (relative as NSString).deletingLastPathComponent
            let row = BrowserRow(entry: entry, record: record, latest: store.lastViewed(for: entry), filterParent: parentLabel.isEmpty ? "ルート直下" : parentLabel, imageBook: grouped)
            matched.append(row)
            var ancestor = entry.url.deletingLastPathComponent().standardizedFileURL
            if grouped { ancestor = entry.url.standardizedFileURL }
            if !grouped && ancestor.path == base { direct.append(row) }
            while ancestor.path.hasPrefix(base + "/") {
                counts[ancestor.path, default: 0] += 1
                ancestor = ancestor.deletingLastPathComponent()
            }
        }
        var result: [BrowserRow]
        if flatFilter && browseType != "folder" {
            result = matched
        } else {
            result = flatFilter ? [] : (browseType == "folder" ? [] : direct)
            for (path, count) in counts {
                guard let entry = folders[path] else { continue }
                if !flatFilter && entry.url.deletingLastPathComponent().standardizedFileURL.path != base { continue }
                let relative = store.relativePath(for: entry) ?? entry.name
                let parent = (relative as NSString).deletingLastPathComponent
                result.append(BrowserRow(entry: entry, record: store.record(for: entry), latest: store.lastViewed(for: entry), matchCount: count, filterParent: flatFilter ? (parent.isEmpty ? "ルート直下" : parent) : nil))
            }
        }
        return result.sorted { ordered($0, $1, by: config.sort.rawValue) }
    }

    private func ordered(_ a: BrowserRow, _ b: BrowserRow, by sort: String) -> Bool {
        if a.entry.isFolder != b.entry.isFolder { return a.entry.isFolder }
        if sort == "date" || sort == "oldest" {
            if (a.latest == nil) != (b.latest == nil) { return a.latest != nil }
            if let ad = a.latest, let bd = b.latest, ad != bd { return sort == "date" ? ad > bd : ad < bd }
        }
        if sort == "sizeLarge" || sort == "sizeSmall" {
            if (a.entry.byteSize == nil) != (b.entry.byteSize == nil) { return a.entry.byteSize != nil }
            if let av = a.entry.byteSize, let bv = b.entry.byteSize, av != bv { return sort == "sizeLarge" ? av > bv : av < bv }
        }
        let order = a.entry.name.localizedStandardCompare(b.entry.name)
        if order == .orderedSame { return a.entry.url.absoluteString < b.entry.url.absoluteString }
        return sort == "nameDesc" ? order == .orderedDescending : order == .orderedAscending
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                header
                if isBrowse {
                    HStack {
                        Menu {
                            ForEach(store.registeredRoots) { item in
                                Button {
                                    ScrollAnchors.shared.flush()
                                    store.switchRoot(item.id)
                                } label: {
                                    if store.rootIdentity == item.id { Label(item.name, systemImage: "checkmark") }
                                    else { Text(item.name) }
                                }
                            }
                            Divider()
                            Button { chooseRoot() } label: { Label("ルートを追加", systemImage: "folder.badge.plus") }
                            Button { showRootManagement = true } label: { Label("登録ルートを管理", systemImage: "gearshape") }
                        } label: {
                            HStack {
                                Image(systemName: "folder")
                                Text(store.rootName ?? "ルートフォルダを選択").lineLimit(1)
                                Image(systemName: "chevron.down").font(.caption)
                            }
                        }
                        Spacer()
                        Button { chooseRoot() } label: { Image(systemName: "plus.circle") }
                    }
                    .padding(.horizontal, 12).padding(.vertical, 8)
                    .disabled(store.isBusy && !store.canCancelRead)
                }
                if store.isBusy {
                    VStack(spacing: 6) {
                        HStack {
                            ProgressView()
                            if store.canCancelRead { Text(store.status).font(.caption) }
                        }
                        if store.canCancelRead {
                            HStack {
                                Button("キャンセル") { store.cancelRead() }
                                Button("別のフォルダを選択") { store.cancelRead(); chooseRoot() }
                            }.buttonStyle(.bordered).font(.caption)
                        }
                    }.padding(8)
                }
                if isBrowse { browseFilters }
                if filtering { filterModeBar }
                if isHistory {
                    Picker("閲覧状態", selection: $filter) {
                        Text("すべて").tag("all")
                        Text("閲覧中").tag("reading")
                        Text("既読").tag("read")
                    }.pickerStyle(.segmented).padding(.horizontal, 12).padding(.bottom, 6)
                }
                if isFavorites {
                    Picker("お気に入り種類", selection: $filter) {
                        Text("すべて").tag("all")
                        Text("フォルダ").tag("folder")
                        Text("ファイル").tag("file")
                    }.pickerStyle(.segmented).padding(.horizontal, 12).padding(.bottom, 6)
                    if store.favoritesBusy { HStack { ProgressView().scaleEffect(0.75); Text("お気に入りを確認中…").font(.caption) }.padding(5) }
                }
                if store.rootName == nil && !store.isBusy {
                    Spacer()
                    Button(action: chooseRoot) { Label("ルートフォルダを選択", systemImage: "folder.badge.plus") }.buttonStyle(.borderedProminent)
                    Button("保存済みフォルダを再試行") { store.retryRead() }.buttonStyle(.bordered)
                    Spacer()
                } else if isActive {
                    itemList
                } else {
                    // TabView can keep inactive tabs mounted. Do not build
                    // their rows or launch asset tasks when not selected.
                    Color.clear
                }
            }
            .navigationBarHidden(true)
            .sheet(isPresented: $showRootManagement) {
                RootManagementScreen(store: store)
            }
            .onChange(of: store.rootIdentity) { _ in
                if isBrowse { query = ""; browseStatus = "all"; browseType = "all"; flatFilter = false; selectedTags = [] }
                cachedRows.key = nil
                cachedRows.visibleAnchor = nil
                results = []
                dragMove = nil
                selecting = false
                selected.removeAll()
                editing = nil
                resetPosition()
            }
            .sheet(isPresented: $showListSettings) {
                NavigationStack {
                    ListSettingsScreen(settings: settings)
                        .toolbar { ToolbarItem(placement: .confirmationAction) { Button("閉じる") { showListSettings = false } } }
                }
            }
            .sheet(item: $downloadRequest) { request in
                DownloadScreen(store: store, items: request.items)
            }
            .sheet(item: $management) { request in
                FileManagementScreen(store: store, request: request) { selecting = false; selected.removeAll(); managementRevision = UUID() }
            }
            .sheet(item: $statsEntry) { entry in
                NavigationStack {
                    ReadingStatsScreen(store: store, initialFolder: entry, openFolder: { folder in
                        statsEntry = nil
                        openFolder(folder, false)
                    })
                        .toolbar { ToolbarItem(placement: .confirmationAction) { Button("閉じる") { statsEntry = nil } } }
                }
            }
            .alert(item: $batch) { request in batchAlert(request) }
            .confirmationDialog("削除の確認", isPresented: Binding(get: { deleteRequest != nil }, set: { if !$0 { deleteRequest = nil } }), titleVisibility: .visible, presenting: deleteRequest) { request in
                Button("\(request.items.count)件を完全に削除", role: .destructive) { performDelete(request.items) }
                Button("キャンセル", role: .cancel) {}
            } message: { request in
                Text(deleteMessage(request.items))
            }
            .onChange(of: store.currentFolderKey) { _ in
                selecting = false; selected.removeAll(); editing = nil
                cachedRows.key = nil
                cachedRows.visibleAnchor = nil
                resetPosition()
            }
            .onChange(of: store.listingRevision) { _ in
                if isBrowse {
                    cachedRows.visibleAnchor = nil
                    resetPosition()
                }
            }
            .onChange(of: query) { _ in editing = nil; selected.removeAll() }
            .onChange(of: effectiveFilter) { _ in selected.removeAll(); editing = nil; resetPosition() }
            .onChange(of: effectiveSort) { _ in resetPosition() }
            .onChange(of: flatFilter) { _ in selected.removeAll(); resetPosition() }
            .onChange(of: recursiveSearch) { _ in selected.removeAll(); cachedRows.key = nil; searchRevision = UUID(); resetPosition() }
            .onDisappear { ScrollAnchors.shared.flush() }
            .onChange(of: isActive) { active in
                if active { resetPosition() } else { editing = nil; dragMove = nil; ScrollAnchors.shared.flush() }
            }
            .sheet(item: $tagTarget) { entry in
                if let path = store.relativePath(for: entry) { NavigationStack { TagEditor(store: store, path: path).toolbar { Button("閉じる") { tagTarget = nil } } } }
            }
            .sheet(isPresented: $showTags) { NavigationStack { TagEditor(store: store, path: nil).toolbar { Button("閉じる") { showTags = false } } } }
            .sheet(isPresented: $showTagFilter) {
                NavigationStack {
                    List {
                        Picker("一致条件", selection: $tagAND) { Text("AND").tag(true); Text("OR").tag(false) }.pickerStyle(.segmented)
                        ForEach(store.tagNames, id: \.self) { tag in
                            Button {
                                if selectedTags.contains(tag) { selectedTags.remove(tag) } else { selectedTags.insert(tag) }
                            } label: { Label(tag, systemImage: selectedTags.contains(tag) ? "checkmark.square.fill" : "square") }
                        }
                    }.navigationTitle("タグ絞り込み").toolbar { Button("閉じる") { showTagFilter = false } }
                }
            }
            .onChange(of: store.rootIdentity) { _ in selectedTags = [] }
            .sheet(isPresented: $showHistoryManagement) { NavigationStack { HistoryManagementScreen(store: store) } }
            .task(id: searchKey) { await updateSearch() }
            .task(id: filterTaskKey) { await updateFilterInventory() }
        }
    }

    private func batchAlert(_ request: BatchMark) -> Alert {
        let title = "配下のPDFをすべて" + request.state.title + "にする"
        let message = "「" + request.entry.name + "」フォルダ配下のすべてのPDFを" + request.state.title + "にします。PDFファイル自体は変更されません。"
        return Alert(title: Text(title), message: Text(message),
                     primaryButton: .destructive(Text(request.state.title + "にする")) {
                         store.markFolder(request.entry, as: request.state)
                     },
                     secondaryButton: .cancel(Text("キャンセル")))
    }

    private func updateSearch() async {
        guard isBrowse, isActive else { return }
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        results = []
        searchRevision = UUID()
        if q.isEmpty || !recursiveSearch || filtering { searching = false; return }
        searching = true
        try? await Task.sleep(nanoseconds: 250_000_000)
        guard !Task.isCancelled else { return }
        let found: [FolderEntry] = await store.search(q)
        guard !Task.isCancelled else { return }
        results = found
        searchRevision = UUID()
        searching = false
    }

    private func updateFilterInventory() async {
        let key = filterTaskKey
        inventory = nil
        inventoryKey = ""
        searchRevision = UUID()
        filterLoading = !key.isEmpty
        guard !key.isEmpty else { return }
        let found = await store.filterInventory()
        guard !Task.isCancelled, filterTaskKey == key else { return }
        inventory = found
        inventoryKey = key
        filterLoading = false
        searchRevision = UUID()
        resetPosition()
    }

    private var filterModeBar: some View {
        VStack(spacing: 4) {
            Picker("絞り込み表示", selection: $flatFilter) {
                Text("フォルダ階層").tag(false)
                Text("書籍一覧").tag(true)
            }.pickerStyle(.segmented)
            if filterLoading {
                HStack {
                    ProgressView().scaleEffect(0.7)
                    Text("配下を確認中…")
                    Spacer()
                    Button("キャンセル") { browseStatus = "all"; browseType = "all" }
                }.font(.caption)
            } else if inventory?.incomplete == true {
                Text("一部のフォルダを確認できませんでした。結果は不完全です。").font(.caption).foregroundStyle(.orange)
            }
        }.padding(.horizontal, 12).padding(.bottom, 6)
    }

    private var header: some View {
        VStack(spacing: 7) {
            HStack(spacing: 10) {
                if isBrowse {
                    Button { dragMove = nil; query = ""; store.goUp() } label: { Image(systemName: "chevron.left").frame(width: 28, height: 36).contentShape(Rectangle()) }
                        .disabled(store.path.count <= 1 || store.isBusy).accessibilityLabel("戻る")
                    Button { dragMove = nil; query = ""; store.goForward() } label: { Image(systemName: "chevron.right").frame(width: 28, height: 36).contentShape(Rectangle()) }
                        .disabled(store.forwardPaths.isEmpty || store.isBusy).accessibilityLabel("進む")
                    Menu {
                        ForEach(Array(store.path.enumerated()), id: \.offset) { index, url in
                            Button(url.lastPathComponent) { dragMove = nil; query = ""; store.goToAncestor(index) }
                        }
                        Button("ルートフォルダ変更", action: chooseRoot)
                    } label: {
                        HStack(spacing: 3) {
                            Text(store.path.count == 1 ? (store.rootName ?? store.currentFolderName) : store.currentFolderName).font(.headline).lineLimit(1)
                            Image(systemName: "chevron.down").font(.caption2)
                        }.foregroundStyle(Color.primary)
                    }.frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    Text(isFavorites ? "お気に入り" : "閲覧履歴").font(.title2.bold()).frame(maxWidth: .infinity, alignment: .leading)
                }
                Button {
                    if isHistory { settings.values.detail.toggle() } else { settings.values.count.toggle() }
                } label: {
                    let on = isHistory ? config.detail : config.count
                    Text((isHistory ? "詳細 " : "冊数 ") + (on ? "ON" : "OFF"))
                        .font(.caption2.weight(.semibold)).lineLimit(1)
                        .padding(.horizontal, 7).frame(minHeight: 36).contentShape(Rectangle())
                        .foregroundStyle(on ? Color.accentColor : Color.secondary)
                        .background(Color.accentColor.opacity(on ? 0.10 : 0.04), in: Capsule())
                }
                Button { settings.values.layout = config.layout == .list ? .cover : .list } label: {
                    Image(systemName: config.layout == .list ? "square.grid.2x2" : "list.bullet").font(.body).frame(width: 34, height: 36).contentShape(Rectangle())
                }.accessibilityLabel("表示切替")
                if isBrowse { Button(selecting ? "取消" : "選択") { selecting.toggle(); selected.removeAll() }.disabled(store.isBusy) }
                moreMenu
            }.padding(.horizontal, 12)
            if isBrowse && store.rootName != nil && query.isEmpty {
                dragBreadcrumbs
            }
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField(isHistory ? "閲覧履歴を検索" : isFavorites ? "お気に入りを検索" : "検索", text: $query)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                if !query.isEmpty {
                    Button { query = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                        .accessibilityLabel("検索をクリア")
                }
            }.padding(8).background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 10))
            .padding(.horizontal, 12)
        }.padding(.vertical, 6)
    }

    private var browseFilters: some View {
        HStack {
            if !store.excludesRecursiveFilters {
            Menu {
                Picker("閲覧状態", selection: $browseStatus) {
                    Text("すべて").tag("all")
                    Text("未読").tag("unread")
                    Text("閲覧中").tag("reading")
                    Text("既読").tag("read")
                }
            } label: {
                Label(["all":"全状態","unread":"未読","reading":"閲覧中","read":"既読"][browseStatus] ?? "全状態", systemImage: "line.3.horizontal.decrease.circle")
            }
            Spacer()
            Menu {
                Picker("種類", selection: $browseType) {
                    Text("すべて").tag("all")
                    Text("フォルダ").tag("folder")
                    Text("PDF").tag("pdf")
                    Text("圧縮書籍").tag("archive")
                    Text("画像").tag("image")
                }
            } label: {
                Label(["all":"全種類","folder":"フォルダ","pdf":"PDF","archive":"圧縮書籍","image":"画像"][browseType] ?? "全種類", systemImage: "doc")
            }
            Spacer()
            }
            if !store.excludesRecursiveFilters {
                Button { showTagFilter = true } label: { Label(selectedTags.isEmpty ? "タグ" : "タグ\(selectedTags.count)", systemImage: "tag") }
            }
            if !filtering {
            Menu {
                Button("現在のフォルダのみ") { recursiveSearch = false }
                Button("サブフォルダを含む") { recursiveSearch = true }
            } label: { Label(recursiveSearch ? "配下検索" : "直下検索", systemImage: "magnifyingglass") }
            }
            if filtering {
                Button { browseStatus = "all"; browseType = "all"; flatFilter = false; selectedTags = [] } label: { Image(systemName: "xmark.circle") }.accessibilityLabel("絞り込み解除")
            }
        }.font(.caption).padding(.horizontal, 12).padding(.bottom, 6)
    }

    @State private var showHistoryManagement = false
    private var moreMenu: some View {
        Menu {
            if isHistory {
                Button("閲覧履歴管理・日別月別集計") { showHistoryManagement = true }
                Picker("並び替え", selection: $historySort) {
                    Text("最終閲覧日時・新しい順").tag("date")
                    Text("最終閲覧日時・古い順").tag("oldest")
                    Text("名前・昇順").tag("name")
                    Text("名前・降順").tag("nameDesc")
                }
            }
            if isFavorites {
                Picker("並び替え", selection: $favoriteSort) {
                    Text("登録日時順").tag("added")
                    Text("名前順").tag("name")
                    Text("名前・降順").tag("nameDesc")
                    Text("最終閲覧日時・古い順").tag("oldest")
                    Text("最終閲覧日時順").tag("date")
                }
            }
            if isBrowse {
                Button("タグ管理") { showTags = true }
                Picker("並び替え", selection: $settings.values.sort) {
                    ForEach(BrowseSort.allCases) { Text($0.title).tag($0) }
                }
            }
            if !isHistory {
                Toggle("フォルダ閲覧日時", isOn: $settings.values.folderDate)
                Toggle("PDF閲覧日時", isOn: $settings.values.fileDate)
            }
            if isBrowse, let folder = store.currentFolderEntry {
                Divider()
                if store.path.count > 1 {
                    Button(store.favorite(for: folder) == nil ? "このフォルダをお気に入りに登録" : "このフォルダのお気に入りを解除") {
                        store.toggleFavorite(folder)
                    }.disabled(store.favoritesBusy || store.isBusy)
                }
                Button("このフォルダの閲覧状況") { statsEntry = folder }
                Button("このフォルダを既読にする") { batch = BatchMark(entry: folder, state: .read) }.disabled(store.isBusy)
                Button("このフォルダを未読にする") { batch = BatchMark(entry: folder, state: .unread) }.disabled(store.isBusy)
            }
            Picker("表紙の列数", selection: $settings.values.columns) {
                ForEach(3...6, id: \.self) { Text("\($0)列").tag($0) }
            }
            Button("一覧を更新") { if isFavorites { store.refreshFavorites(force: true) } else { store.reload() } }.disabled(store.isBusy || store.rootName == nil)
            Button("表示項目の設定") { showListSettings = true }
        } label: { Image(systemName: "ellipsis.circle").font(.title3).frame(width: 34, height: 36).contentShape(Rectangle()) }
    }

    // A single typed reset key replaces a chain of independent onChange
    // modifiers. The scroll view is also compiled independently of its rows.
    private struct ScrollResetKey: Equatable {
        let context: String
        let layout: String
        let columns: Int
        let sort: String
        let favoriteSort: String
        let filter: String
        let query: String
        let busy: Bool
        let searchRevision: UUID
    }

    private var scrollResetKey: ScrollResetKey {
        ScrollResetKey(context: contextKey, layout: config.layout.rawValue,
                       columns: config.columns, sort: config.sort.rawValue,
                       favoriteSort: favoriteSort, filter: filter, query: query,
                       busy: store.isBusy, searchRevision: searchRevision)
    }

    private var viewportKey: String {
        // Recreate the browse viewport after a directory listing is committed,
        // not when a thumbnail or reading record changes.
        isBrowse ? contextKey + "|" + store.listingRevision.uuidString : contextKey
    }

    private var itemList: some View {
        let items: [BrowserRow] = rows
        return VStack(spacing: 0) {
            listSummary(items)
            if selecting {
                HStack {
                    Button("全選択") { selected = Set(items.map { $0.id }) }
                    Spacer()
                    Button("\(selected.count)件を移動") {
                        let chosen = items.filter { selected.contains($0.id) }.map { $0.entry }
                        beginMove(chosen)
                    }.disabled(selected.isEmpty || store.isBusy)
                    Button {
                        downloadRequest = DownloadRequest(items: items.filter { selected.contains($0.id) }.map { $0.entry })
                    } label: { Image(systemName: "arrow.down.to.line") }
                    .disabled(selected.isEmpty || store.isBusy)
                    .accessibilityLabel("ダウンロード")
                    Button(role: .destructive) {
                        deleteRequest = DeleteRequest(items: items.filter { selected.contains($0.id) }.map { $0.entry })
                    } label: { Image(systemName: "trash") }
                    .disabled(selected.isEmpty || store.isBusy)
                    .accessibilityLabel("選択項目を削除")
                }.padding(.horizontal, 14)
            }
            GeometryReader { geometry in
                scrollArea(items, width: geometry.size.width)
                    .id(viewportKey)
            }
        }
    }

    private func listSummary(_ items: [BrowserRow]) -> some View {
        let folders = items.filter { $0.entry.isFolder }.count
        let countText = isHistory ? "\(items.count)件" : "\(items.count)件 ・ \(folders)フォルダ"
        return HStack {
            Text(countText).font(.caption).foregroundStyle(Color.secondary)
            Spacer()
            if !isFavorites && store.favoritesBusy {
                ProgressView().scaleEffect(0.7).accessibilityLabel("お気に入り処理中")
            }
            if searching && isBrowse { ProgressView().scaleEffect(0.7) }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 4)
    }

    private func scrollArea(_ items: [BrowserRow], width: CGFloat) -> some View {
        ScrollViewReader { proxy in
            scrollBody(items, width: width)
                .coordinateSpace(name: "browserScroll")
                .onChange(of: scrollResetKey) { _ in resetPosition() }
                .task(id: restoreToken) { await restorePosition(proxy, items: items) }
                .onPreferenceChange(RowOffsetKey.self) { anchor in recordPosition(anchor) }
                .overlay(alignment: .top) {
                    if isBrowse && dragMove != nil { dragScrollEdge(proxy, items: items, down: false) }
                }
                .overlay(alignment: .bottom) {
                    if isBrowse && dragMove != nil { dragScrollEdge(proxy, items: items, down: true) }
                }
        }
    }

    private func dragScrollEdge(_ proxy: ScrollViewProxy, items: [BrowserRow], down: Bool) -> some View {
        BrowserDragScrollEdge(down: down, scroll: {
            guard !store.isBusy, !items.isEmpty else { return }
            let index = items.firstIndex { $0.id.absoluteString == cachedRows.visibleAnchor } ?? 0
            let step = config.layout == .cover ? max(3, config.columns) : 1
            let next = min(items.count - 1, max(0, index + (down ? step : -step)))
            withAnimation(.easeOut(duration: 0.15)) { proxy.scrollTo(items[next].id.absoluteString, anchor: .top) }
        })
        .frame(height: 14)
    }

    private func scrollBody(_ items: [BrowserRow], width: CGFloat) -> some View {
        ScrollView {
            if items.isEmpty && !store.isBusy && !searching {
                Text(isFavorites && store.favorites.isEmpty ? "長押しメニューからお気に入りを登録できます。" : "項目がありません")
                    .foregroundStyle(Color.secondary)
                    .padding(.top, 40)
            }
            scrollRows(items, width: width)
        }
    }

    @ViewBuilder
    private func scrollRows(_ items: [BrowserRow], width: CGFloat) -> some View {
        if config.layout == .cover {
            coverRows(items, width: width)
        } else {
            listRows(items, width: width)
        }
    }

    private func coverRows(_ items: [BrowserRow], width: CGFloat) -> some View {
        let columns: [GridItem] = Array(repeating: GridItem(.flexible(), spacing: 5),
                                        count: min(6, max(3, config.columns)))
        let cellWidth = gridCellWidth(width)
        return LazyVGrid(columns: columns, alignment: .leading, spacing: config.compact ? 5 : 10) {
            ForEach(items) { row in cell(row, grid: true, availableWidth: cellWidth) }
        }
        .padding(.horizontal, 9)
    }

    @ViewBuilder
    private func listRows(_ items: [BrowserRow], width: CGFloat) -> some View {
        let cellWidth = max(0, width - 24)
        if items.count <= 20 {
            VStack(spacing: 0) { listCells(items, width: cellWidth) }
                .padding(.horizontal, 12)
        } else {
            LazyVStack(spacing: 0) { listCells(items, width: cellWidth) }
                .padding(.horizontal, 12)
        }
    }

    private func listCells(_ items: [BrowserRow], width: CGFloat) -> some View {
        ForEach(items) { row in
            cell(row, grid: false, availableWidth: width)
            Divider().padding(.leading, 40)
        }
    }

    private func restorePosition(_ proxy: ScrollViewProxy, items: [BrowserRow]) async {
        guard isActive, !store.isBusy, !items.isEmpty else { return }
        let ctx = contextKey
        let viewport = viewportKey
        anchorContext = ctx
        positionReady = false
        let token = restoreToken
        let saved = config.scroll && query.isEmpty ? ScrollAnchors.shared.anchor(for: ctx) : nil
        let target = saved.flatMap { id in items.contains(where: { $0.id.absoluteString == id }) ? id : nil }
            ?? items.first?.id.absoluteString
        if let target {
            await Task.yield()
            guard !Task.isCancelled, token == restoreToken, ctx == contextKey,
                  viewport == viewportKey, !store.isBusy else { return }
            proxy.scrollTo(target, anchor: .top)
        }
        try? await Task.sleep(nanoseconds: 120_000_000)
        guard !Task.isCancelled, token == restoreToken, viewport == viewportKey,
              ctx == contextKey, !store.isBusy else { return }
        positionReady = true
    }

    private func recordPosition(_ anchor: RowAnchor?) {
        cachedRows.visibleAnchor = anchor?.id
        guard isActive, config.scroll, positionReady, anchorContext == contextKey,
              query.isEmpty, !store.isBusy, let anchor else { return }
        ScrollAnchors.shared.record(anchor.id, for: contextKey)
    }

    private func gridCellWidth(_ width: CGFloat) -> CGFloat {
        let columns = CGFloat(min(6, max(3, config.columns)))
        return max(0, (width - 18 - (columns - 1) * 5) / columns)
    }

    private func resetPosition() {
        positionReady = false
        restoreToken = UUID()
    }

    private func cell(_ row: BrowserRow, grid: Bool, availableWidth: CGFloat) -> some View {
        let missing = row.favorite.map { store.missingFavorites.contains($0.id) } ?? false
        let favorite = row.favorite ?? store.favorite(for: row.entry)
        return decoratedCell(row, grid: grid, availableWidth: availableWidth, missing: missing, favorite: favorite)
            .id(row.id.absoluteString)
            .background { anchorMarker(row) }
    }

    @ViewBuilder
    private func decoratedCell(_ row: BrowserRow, grid: Bool, availableWidth: CGFloat, missing: Bool, favorite: FavoriteRecord?) -> some View {
        let content = BrowserCell(store: store, row: row, config: config, grid: grid, isHistory: isHistory,
                           missing: missing, isFavorite: favorite != nil, assetRevision: store.assetRevision,
                           assetsActive: isActive && !store.isBusy, lightweightNAS: store.lightweightNAS, availableWidth: availableWidth,
                           editing: editing?.id == row.id, renameText: $renameText,
                           saveName: { commitRename(row.entry) }, cancelName: { editing = nil },
                           editTags: isBrowse && !selecting && !missing && row.entry.isFolder ? { tagTarget = row.entry } : nil) {
            guard editing == nil else { return }
            dragMove = nil
            if selecting { if selected.contains(row.id) { selected.remove(row.id) } else { selected.insert(row.id) } }
            else { activateRow(row, missing: missing) }
        }
        .overlay(alignment: .topTrailing) {
            if selecting { Image(systemName: selected.contains(row.id) ? "checkmark.circle.fill" : "circle").foregroundStyle(Color.accentColor).padding(5).allowsHitTesting(false) }
        }
        .disabled(store.isBusy)
        .contentShape(Rectangle())
        if editing != nil {
            content
        } else if isBrowse && !missing {
            let draggable = content
                .contextMenu { contextActions(row, missing: missing, favorite: favorite) }
                .onDrag { startDrag(row) }
            if row.entry.isFolder, let target = store.relativePath(for: row.entry) {
                draggable.modifier(BrowserDropTarget(
                    enabled: { canDrop(target) },
                    hover: { guard canDrop(target) else { return }; query = ""; store.navigateDuringDrag(target) },
                    receive: { finishDrag($0, destination: target) }
                ))
            } else { draggable }
        } else {
            content.contextMenu { contextActions(row, missing: missing, favorite: favorite) }
        }
    }

    private var rootKey: String { store.currentFolderKey.components(separatedBy: "/").first ?? "" }

    // Always keep the path available as a drop destination, not just a menu.
    private var dragBreadcrumbs: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 5) {
                ForEach(Array(store.path.enumerated()), id: \.offset) { index, url in
                    let target = store.relativePath(for: FolderEntry(url: url, isFolder: true)) ?? ""
                    if index > 0 { Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.secondary) }
                    Button {
                        dragMove = nil; store.goToAncestor(index)
                    } label: {
                        if index == 0 { Label("ルート", systemImage: "house") }
                        else { Text(url.lastPathComponent) }
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(index == store.path.count - 1 ? Color.primary : Color.accentColor)
                    .font(.caption)
                    .padding(.vertical, 6).padding(.horizontal, 4)
                    .modifier(BrowserDropTarget(
                        enabled: { canDrop(target) },
                        hover: index == store.path.count - 1 ? nil : { if canDrop(target) { store.navigateDuringDrag(target) } },
                        receive: { finishDrag($0, destination: target) }
                    ))
                }
            }
        }.padding(.horizontal, 12)
    }

    private func selectedEntries(for row: BrowserRow) -> [FolderEntry] {
        if selecting && selected.contains(row.id) {
            return rows.filter { selected.contains($0.id) }.map { $0.entry }
        }
        return [row.entry]
    }

    private func startDrag(_ row: BrowserRow) -> NSItemProvider {
        guard !store.isBusy, editing == nil else { return NSItemProvider() }
        let items = selectedEntries(for: row)
        let move = BrowserMoveDrag(items: items, sourceFolder: store.currentRelativeFolder, rootKey: rootKey)
        preserveAnchor(excluding: items)
        dragMove = move
        return move.provider()
    }

    private func canDrop(_ destination: String) -> Bool {
        guard isActive, !store.isBusy, let move = dragMove, move.rootKey == rootKey,
              store.canMove(move.items, to: destination) else { return false }
        return true
    }

    private func finishDrag(_ token: String, destination: String) {
        guard let move = dragMove, move.token == token, canDrop(destination) else { return }
        dragMove = nil
        Task {
            do {
                try await store.manageMove(move.items, destination: destination, returnTo: move.sourceFolder)
                selecting = false; selected.removeAll()
            } catch { store.errorMessage = error.localizedDescription }
            managementRevision = UUID()
        }
    }

    private func preserveAnchor(excluding items: [FolderEntry]) {
        guard config.scroll, query.isEmpty,
              let current = ScrollAnchors.shared.anchor(for: contextKey) else { return }
        let all = rows
        let excluded = Set(items.map { $0.id })
        guard let index = all.firstIndex(where: { $0.id.absoluteString == current }), excluded.contains(all[index].id) else { return }
        let next = all.dropFirst(index).first { !excluded.contains($0.id) }
            ?? all.prefix(index).last { !excluded.contains($0.id) }
        if let next { ScrollAnchors.shared.record(next.id.absoluteString, for: contextKey) }
    }

    private func beginMove(_ items: [FolderEntry]) {
        guard !items.isEmpty else { return }
        preserveAnchor(excluding: items)
        dragMove = nil
        management = ManagementRequest(items: items)
    }

    private func beginRename(_ item: FolderEntry) {
        dragMove = nil
        renameText = item.isFolder ? item.name : (item.name as NSString).deletingPathExtension
        editing = item
    }

    private func commitRename(_ item: FolderEntry) {
        guard editing?.id == item.id, !store.isBusy,
              !renameText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let name = renameText
        preserveAnchor(excluding: [item])
        editing = nil
        Task {
            do { try await store.manageRename(item, name: name) }
            catch { store.errorMessage = error.localizedDescription }
            managementRevision = UUID()
        }
    }

    private func deleteMessage(_ items: [FolderEntry]) -> String {
        let names = items.prefix(3).map { $0.name }.joined(separator: "、")
        let more = items.count > 3 ? " ほか" : ""
        return names + more + "\nファイル・フォルダ本体（配下のすべてのファイルを含む）と閲覧情報を削除します。アプリから復元はできません。"
    }

    private func performDelete(_ items: [FolderEntry]) {
        deleteRequest = nil
        preserveAnchor(excluding: items)
        Task {
            do {
                try await store.manageDelete(items)
                selecting = false; selected.removeAll()
            } catch { store.errorMessage = error.localizedDescription }
            managementRevision = UUID()
        }
    }

    private func activateRow(_ row: BrowserRow, missing: Bool) {
        guard !missing else {
            store.errorMessage = "保存場所を確認できません。お気に入り一覧を更新してください。"
            return
        }
        guard !isFavorites || !store.favoritesBusy else { return }
        if let record = row.record, isHistory {
            store.openHistory(record.relativePath)
        } else if row.imageBook {
            store.openPDF(row.entry)
        } else if row.entry.isFolder {
            if !filtering { query = "" }
            store.enter(row.entry)
        } else { store.openPDF(row.entry) }
    }

    @ViewBuilder
    private func contextActions(_ row: BrowserRow, missing: Bool, favorite: FavoriteRecord?) -> some View {
        if !missing && (!isFavorites || !store.favoritesBusy) {
            Button("タグを編集") { tagTarget = row.entry }
            if isBrowse && !selecting {
                Button { beginMove([row.entry]) } label: { Label("移動", systemImage: "folder") }
                Button { downloadRequest = DownloadRequest(items: [row.entry]) } label: { Label("ダウンロード・コピー", systemImage: "arrow.down.to.line") }
                    .disabled(store.isBusy)
                Button { beginRename(row.entry) } label: { Label("名称変更", systemImage: "pencil") }
                Button {
                    UIPasteboard.general.string = row.entry.isFolder ? row.entry.name : (row.entry.name as NSString).deletingPathExtension
                } label: { Label(row.entry.isFolder ? "フォルダ名をコピー" : "ファイル名をコピー", systemImage: "doc.on.doc") }
                Button(role: .destructive) { deleteRequest = DeleteRequest(items: [row.entry]) } label: { Label("削除", systemImage: "trash") }
            }
            if row.entry.isFolder {
                folderActions(row)
            } else {
                fileActions(row)
            }
        }
        if let favorite {
            Button { store.removeFavorite(favorite) } label: { Label("お気に入りを解除", systemImage: "star.slash") }
        } else {
            Button { store.toggleFavorite(row.entry) } label: { Label("お気に入りに登録", systemImage: "star") }
                .disabled(store.favoritesBusy)
        }
    }

    @ViewBuilder
    private func folderActions(_ row: BrowserRow) -> some View {
        Button("フォルダを開く") { if isFavorites { openFolder(row.entry, false) } else { query = ""; store.enter(row.entry) } }
        Button("画像フォルダを読む") { store.openPDF(row.entry) }
        Button("閲覧状況集計") { statsEntry = row.entry }
        Button("既読にする（配下すべて）") { batch = BatchMark(entry: row.entry, state: .read) }
        Button("未読にする（配下すべて）") { batch = BatchMark(entry: row.entry, state: .unread) }
    }

    @ViewBuilder
    private func fileActions(_ row: BrowserRow) -> some View {
        if BookFormat.isArchive(row.entry.url), let relative = store.relativePath(for: row.entry), store.hasSavedPassword(relative) {
            Button("保存パスワードを削除") { if let relative = store.relativePath(for: row.entry) { store.forgetPassword(relative) } }
        }
        Button("既読にする") { store.mark(row.entry, as: .read) }
        Button("未読にする") { store.mark(row.entry, as: .unread) }
        if let record = row.record, isHistory {
            Button("保存先フォルダを開く") { openLocation(record) }
        } else if isFavorites {
            Button("保存先フォルダを開く") { openFolder(row.entry, true) }
        }
    }

    @ViewBuilder
    private func anchorMarker(_ row: BrowserRow) -> some View {
        if isActive && (config.scroll || isBrowse) && query.isEmpty {
            GeometryReader { geometry in
                let y = geometry.frame(in: .named("browserScroll")).minY
                let anchor: RowAnchor? = y >= -12 ? RowAnchor(id: row.id.absoluteString, y: y) : nil
                Color.clear.preference(key: RowOffsetKey.self, value: anchor)
            }
        }
    }
}

@MainActor
private struct BrowserCell: View {
    // The parent supplies a snapshot. A cell must not subscribe independently
    // to every unrelated store change.
    let store: FolderStore
    let row: BrowserRow
    let config: DisplayValues
    let grid: Bool
    let isHistory: Bool
    let missing: Bool
    let isFavorite: Bool
    let assetRevision: UUID
    let assetsActive: Bool
    let lightweightNAS: Bool
    let availableWidth: CGFloat
    let editing: Bool
    @Binding var renameText: String
    let saveName: () -> Void
    let cancelName: () -> Void
    let editTags: (() -> Void)?
    let open: () -> Void
    @State private var image: UIImage?
    @State private var count: Int?
    @State private var countFinished = false
    @State private var imagePageCount: Int?
    @State private var showingName = false
    private var entry: FolderEntry { row.entry }
    private var title: String { isHistory && !(row.record?.parentName.isEmpty ?? true) ? (row.record?.parentName ?? entry.name) : entry.name }
    private var size: CGFloat { config.font == "small" ? 13 : config.font == "large" ? 17 : 15 }

    // Use typed task IDs, instead of a long overloaded String concatenation
    // inside the SwiftUI body. Each subview is type-checked independently.
    private struct AssetRequest: Equatable {
        let url: URL
        let revision: UUID
        let enabled: Bool
    }

    private var thumbnailRequest: AssetRequest {
        let show = grid || (!entry.isFolder && config.listThumbnails == true)
        return AssetRequest(url: entry.url, revision: assetRevision,
                            enabled: assetsActive && !missing && show && !(lightweightNAS && entry.isFolder))
    }

    private var countRequest: AssetRequest {
        let show = assetsActive && !missing && config.count && entry.isFolder && row.matchCount == nil
        return AssetRequest(url: entry.url, revision: assetRevision, enabled: show)
    }

    private var imageCountRequest: AssetRequest {
        AssetRequest(url: entry.url, revision: assetRevision,
                     enabled: assetsActive && !missing && entry.isFolder && row.matchCount == nil && (config.status || config.page) && !lightweightNAS)
    }

    var body: some View {
        decoratedContent
            .task(id: thumbnailRequest) { await loadThumbnail() }
            .task(id: countRequest) { await loadCount() }
            .task(id: imageCountRequest) {
                imagePageCount = nil
                guard imageCountRequest.enabled else { return }
                try? await Task.sleep(nanoseconds: 200_000_000)
                guard !Task.isCancelled else { return }
                let value = await store.imagePageCount(for: entry)
                if !Task.isCancelled { imagePageCount = value }
            }
            .accessibilityElement(children: .contain)
    }

    private func loadThumbnail() async {
        image = nil
        guard thumbnailRequest.enabled else { return }
        try? await Task.sleep(nanoseconds: lightweightNAS ? 700_000_000 : 140_000_000)
        guard !Task.isCancelled else { return }
        let result: UIImage? = await store.thumbnail(for: entry)
        if !Task.isCancelled { image = result }
    }

    private func loadCount() async {
        count = nil
        countFinished = false
        guard countRequest.enabled else { return }
        try? await Task.sleep(nanoseconds: lightweightNAS ? 1_500_000_000 : 350_000_000)
        guard !Task.isCancelled else { return }
        let result: Int? = await store.count(for: entry)
        if !Task.isCancelled {
            count = result
            countFinished = true
        }
    }

    private var decoratedContent: some View {
        rowContent
            .alert(entry.isFolder ? "フォルダ名" : "ファイル名", isPresented: $showingName) {
                Button("閉じる", role: .cancel) {}
            } message: {
                Text(title)
            }
    }

    @ViewBuilder
    private var rowContent: some View {
        if grid { gridContent } else { listContent }
    }

    private var gridContent: some View {
        VStack(alignment: .leading, spacing: 3) {
            Button(action: open) {
                artwork.aspectRatio(CGFloat(2) / CGFloat(3), contentMode: .fit)
            }.buttonStyle(.plain)
            titleLine
            metadata
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }

    private var listContent: some View {
        HStack(spacing: 9) {
            Button(action: open) {
                artwork.frame(width: thumbWidth, height: thumbHeight)
            }.buttonStyle(.plain)
            VStack(alignment: .leading, spacing: config.compact ? 2 : 4) {
                titleLine
                metadata
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            openArrow
        }
        .padding(.vertical, config.compact ? 3 : 7)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var openArrow: some View {
        Button(action: open) {
            Image(systemName: "chevron.right")
                .font(.caption2)
                .foregroundStyle(Color.secondary)
                .frame(width: 18, height: 28)
                .contentShape(Rectangle())
        }.buttonStyle(.plain)
    }

    private var thumbWidth: CGFloat {
        if entry.isFolder && !config.count && !config.folderDate { return config.compact ? 23 : 29 }
        if entry.isFolder && !config.count && row.latest == nil { return config.compact ? 23 : 29 }
        return config.compact ? 28 : 40
    }
    private var thumbHeight: CGFloat { thumbWidth * (entry.isFolder ? 1.10 : 1.32) }
    private var artwork: some View {
        ZStack {
            RoundedRectangle(cornerRadius: grid ? 5 : 3).fill(Color(uiColor: .secondarySystemBackground))
            if let image {
                Image(uiImage: image).resizable().scaledToFit()
            } else {
                Image(systemName: entry.isFolder ? "folder.fill" : "doc.richtext")
                    .resizable().scaledToFit().padding(grid ? 15 : 5)
                    .foregroundStyle(entry.isFolder ? Color.accentColor : Color.secondary)
            }
        }.clipped()
        .overlay(alignment: .topTrailing) {
            if isFavorite {
                Image(systemName: "star.fill").font(.system(size: grid ? 12 : 10))
                    .foregroundStyle(.orange).padding(3)
                    .background(.regularMaterial, in: Circle())
            }
        }
    }
    private var needsNameInfo: Bool {
        let fontSize = grid ? max(10, size - 4) : size
        let actualWidth = (title as NSString).size(withAttributes: [.font: UIFont.systemFont(ofSize: fontSize)]).width
        let space = grid ? availableWidth : availableWidth - thumbWidth - 42
        return actualWidth > max(0, space - 14)
    }

    @ViewBuilder
    private var titleLine: some View {
        if editing {
            InlineRenameEditor(name: $renameText, save: saveName, cancel: cancelName)
        } else {
            normalTitleLine
        }
    }

    private var normalTitleLine: some View {
        HStack(spacing: 2) {
            Button(action: open) {
                Text(title).font(.system(size: grid ? max(10, size - 4) : size))
                    .foregroundStyle(Color.primary).lineLimit(1).truncationMode(.tail)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
            }.buttonStyle(.plain)
            if needsNameInfo {
                Button { showingName = true } label: {
                    Image(systemName: "info.circle")
                        .font(.system(size: grid ? 11 : 13))
                        .foregroundStyle(.secondary)
                        .frame(width: grid ? 24 : 32, height: grid ? 24 : 32)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("名前の全文を表示")
            }
            if let editTags {
                let tagged = store.relativePath(for: entry).map { !store.tags(at: $0).isEmpty } ?? false
                Button(action: editTags) {
                    Image(systemName: tagged ? "tag.fill" : "tag")
                        .font(.system(size: grid ? 12 : 15))
                        .foregroundStyle(tagged ? Color.accentColor : Color.secondary)
                        .frame(width: grid ? 28 : 36, height: grid ? 28 : 44)
                        .contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityLabel(tagged ? "登録済みタグを編集" : "タグを登録")
            }
        }
    }
    private func dateText(_ date: Date?) -> String {
        date?.formatted(.dateTime.month(.twoDigits).day(.twoDigits).hour().minute()) ?? "未閲覧"
    }
    private var metadataFontSize: CGFloat {
        grid ? 9 : max(10, size - 3)
    }

    private var metadata: some View {
        VStack(alignment: .leading, spacing: 2) {
            metadataContent
        }
        .font(.system(size: metadataFontSize))
        .foregroundStyle(Color.secondary)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .onTapGesture { if !editing { open() } }
    }

    @ViewBuilder
    private var metadataContent: some View {
        if missing {
            Text("保存場所を確認できません").foregroundStyle(Color.orange).lineLimit(2)
        } else if isHistory, let record = row.record {
            historyMetadata(record)
        } else if entry.isFolder {
            folderMetadata
        } else {
            fileMetadata
        }
    }

    @ViewBuilder
    private func historyMetadata(_ record: ReadingRecord) -> some View {
        Text(record.name + " ・ " + dateText(record.viewedAt)).lineLimit(1)
            .onTapGesture(perform: open)
        if config.detail {
            Text("\(record.pageIndex + 1)/\(record.pageCount)ページ ・ \(record.status.title) ・ \(PageProgress.percent(record))%").lineLimit(1)
            historyProgress(record)
        }
    }

    private func historyProgress(_ record: ReadingRecord) -> some View {
        let value = Double(record.status == .read ? record.pageCount : record.status == .unread ? 0 : min(record.pageCount, record.pageIndex + 1))
        let total = Double(max(1, record.pageCount))
        return ProgressView(value: value, total: total).tint(Color.accentColor)
    }

    private var countLabel: String {
        if let count { return "\(count)冊" }
        return countFinished ? "—冊" : "…冊"
    }

    @ViewBuilder
    private var folderMetadata: some View {
        if let count = row.matchCount { Text("該当：\(count)冊").lineLimit(1) }
        else if config.count { Text(countLabel).lineLimit(1) }
        if config.folderDate, let date = row.latest { Text(dateText(date)).lineLimit(1) }
        if (imagePageCount ?? row.record?.imageNames?.count ?? row.record?.pageCount ?? 0) > 0 {
            HStack(spacing: 4) {
                if config.status { Text(fileState.title).foregroundStyle(stateColor) }
                if config.page, let total = imagePageCount ?? row.record?.imageNames?.count ?? row.record?.pageCount, total > 0 {
                    let position = fileState == .unread ? 0 : min(total, (row.record?.pageIndex ?? 0) + 1)
                    Text("\(position)/\(total) ・ \(PageProgress.percent(position: fileState == .read ? total : position, total: total))%")
                }
            }.lineLimit(1)
        }
        favoriteParent
    }

    @ViewBuilder
    private var favoriteParent: some View {
        if let parent = row.filterParent { Text(parent).lineLimit(2) }
        if let favorite = row.favorite, !favorite.parentName.isEmpty {
            Text(favorite.parentName).lineLimit(1)
        }
    }

    private var fileState: ReadStatus { row.record?.status ?? .unread }

    private var fileDateAndSize: String? {
        var parts: [String] = []
        if config.fileDate { parts.append(dateText(row.latest)) }
        if config.size, let bytes = entry.byteSize {
            let formatted = ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
            parts.append(formatted)
        }
        return parts.isEmpty ? nil : parts.joined(separator: " ・ ")
    }

    private var showPage: Bool {
        config.page && (row.record?.pageCount ?? 0) > 0 && (fileState != .unread || BookFormat.isImage(entry.url))
    }

    private var stateColor: Color {
        switch fileState {
        case .read: return .green
        case .reading: return .accentColor
        case .unread: return .secondary
        }
    }

    @ViewBuilder
    private var fileMetadata: some View {
        favoriteParent
        if let info = fileDateAndSize { Text(info).lineLimit(1) }
        if config.status || showPage { fileStatusLine }
    }

    private var fileStatusLine: some View {
        HStack(spacing: 4) {
            if config.status { Text(fileState.title).foregroundStyle(stateColor) }
            if showPage, let record = row.record {
                Text("\(record.pageIndex + 1)/\(record.pageCount) ・ \(PageProgress.percent(record))%")
            }
        }
        .lineLimit(1)
    }
}


@MainActor
private struct RootManagementScreen: View {
    @ObservedObject var store: FolderStore
    @Environment(\.dismiss) private var dismiss
    @State private var renameID: String?
    @State private var name = ""
    @State private var removeID: String?
    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(store.registeredRoots) { item in
                        HStack {
                            Text(item.name)
                            Spacer()
                            if store.rootIdentity == item.id { Image(systemName: "checkmark").foregroundColor(.accentColor) }
                            Button {
                                name = item.name
                                renameID = item.id
                            } label: { Image(systemName: "pencil") }.buttonStyle(.borderless)
                            Button(role: .destructive) {
                                removeID = item.id
                            } label: { Image(systemName: "minus.circle") }.buttonStyle(.borderless)
                        }
                    }.onMove { store.reorderRoots(from: $0, to: $1) }
                } footer: {
                    Text("登録解除しても実ファイル・閲覧履歴は削除されません。履歴とお気に入りは選択中のルート単位で表示します。")
                }
            }
            .navigationTitle("登録ルート管理")
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) { EditButton() }
                ToolbarItem(placement: .confirmationAction) { Button("閉じる") { dismiss() } }
            }
            .alert("登録名を変更", isPresented: Binding(get: { renameID != nil }, set: { if !$0 { renameID = nil } })) {
                TextField("登録名", text: $name)
                Button("保存") { if let id = renameID { store.renameRoot(id, name: name) }; renameID = nil }
                Button("キャンセル", role: .cancel) { renameID = nil }
            }
            .confirmationDialog("ルートの登録を解除しますか？", isPresented: Binding(get: { removeID != nil }, set: { if !$0 { removeID = nil } }), titleVisibility: .visible) {
                Button("登録解除", role: .destructive) { if let id = removeID { store.unregisterRoot(id) }; removeID = nil }
                Button("キャンセル", role: .cancel) { removeID = nil }
            } message: { Text("実ファイルや閲覧履歴は削除しません。") }
        }
    }
}

