import SwiftUI
import UIKit

private struct BrowserRow: Identifiable {
    let entry: FolderEntry
    let record: ReadingRecord?
    let latest: Date?
    var favorite: FavoriteRecord? = nil
    var id: URL { entry.url }
}

private struct RowOffsetKey: PreferenceKey {
    static var defaultValue: [String: CGFloat] = [:]
    static func reduce(value: inout [String: CGFloat], nextValue: () -> [String: CGFloat]) {
        value.merge(nextValue(), uniquingKeysWith: { _, new in new })
    }
}

@MainActor
struct BrowserScreen: View {
    @ObservedObject var store: FolderStore
    @ObservedObject var settings: DisplaySettings
    @Binding var query: String
    @Binding var filter: String
    let isHistory: Bool
    let isFavorites: Bool
    let chooseRoot: () -> Void
    let openLocation: (ReadingRecord) -> Void
    let openFolder: (FolderEntry, Bool) -> Void
    @State private var batch: BatchMark?
    @State private var statsEntry: FolderEntry?
    @AppStorage("pdfexplorview.favoriteSort.v1") private var favoriteSort = "added"
    private var isBrowse: Bool { !isHistory && !isFavorites }
    private struct BatchMark: Identifiable {
        let id = UUID()
        let entry: FolderEntry
        let state: ReadStatus
    }
    @State private var results: [FolderEntry] = []
    @State private var searching = false
    @State private var showListSettings = false
    @State private var positionReady = false
    @State private var lastAnchor: String?
    @State private var anchorContext = ""
    @State private var restoreToken = UUID()
    @AppStorage("pdfexplorview.scrollAnchors.v1") private var anchorsData = Data()

    private var config: DisplayValues { settings.values }
    private var contextKey: String {
        let rootKey = store.currentFolderKey.components(separatedBy: "/").first ?? ""
        if isHistory { return "history/" + rootKey }
        if isFavorites { return "favorite/" + rootKey }
        return "browse/" + store.currentFolderKey
    }
    private var searchKey: String { store.currentFolderKey + "|" + query.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var rows: [BrowserRow] {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if isHistory {
            return store.viewedRecords.filter { record in
                (filter == "all" || (filter == "read" ? record.status == .read : record.status == .reading)) &&
                (text.isEmpty || (record.name + " " + record.parentName).localizedCaseInsensitiveContains(text))
            }.compactMap { record in
                store.entry(for: record).map { BrowserRow(entry: $0, record: record, latest: record.viewedAt) }
            }
        }
        if isFavorites {
            let list = store.favorites.filter { item in
                (filter == "all" || (filter == "folder" ? item.isFolder : !item.isFolder)) &&
                (text.isEmpty || (item.name + " " + item.parentName).localizedCaseInsensitiveContains(text))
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
                if a.entry.isFolder != b.entry.isFolder { return a.entry.isFolder }
                let order = a.entry.name.localizedStandardCompare(b.entry.name)
                return order == .orderedSame ? a.entry.url.absoluteString < b.entry.url.absoluteString : order == .orderedAscending
            }
        }
        let items = text.isEmpty ? store.entries : results
        let data = items.map { BrowserRow(entry: $0, record: store.record(for: $0), latest: store.lastViewed(for: $0)) }
        return data.sorted { a, b in
            if config.sort == .date {
                let da = a.latest ?? .distantPast, db = b.latest ?? .distantPast
                if da != db { return da > db }
            }
            if a.entry.isFolder != b.entry.isFolder { return a.entry.isFolder }
            return a.entry.name.localizedStandardCompare(b.entry.name) == .orderedAscending
        }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                header
                if store.isBusy {
                    ProgressView().padding(8)
                }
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
                    Spacer()
                } else { itemList }
            }
            .navigationBarHidden(true)
            .sheet(isPresented: $showListSettings) {
                NavigationStack {
                    ListSettingsScreen(settings: settings)
                        .toolbar { ToolbarItem(placement: .confirmationAction) { Button("閉じる") { showListSettings = false } } }
                }
            }
            .sheet(item: $statsEntry) { entry in
                NavigationStack {
                    ReadingStatsScreen(store: store, initialFolder: entry)
                        .toolbar { ToolbarItem(placement: .confirmationAction) { Button("閉じる") { statsEntry = nil } } }
                }
            }
            .alert(item: $batch) { request in
                Alert(title: Text("フォルダ内を一括\(request.state.title)化"),
                      message: Text("「\(request.entry.name)」内のPDFを、サブフォルダも含めてすべて\(request.state.title)にします。" + (request.state == .unread ? "\n保存ページは先頭に戻ります。" : "") + "\nPDF本体は変更しません。"),
                      primaryButton: .destructive(Text("実行")) { store.markFolder(request.entry, as: request.state) },
                      secondaryButton: .cancel(Text("キャンセル")))
            }
            .onAppear { if isFavorites { store.refreshFavorites() } }
            .task(id: searchKey) {
                guard isBrowse else { return }
                let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
                if q.isEmpty { results = []; searching = false; return }
                results = []; searching = true
                try? await Task.sleep(nanoseconds: 250_000_000)
                guard !Task.isCancelled else { return }
                let found = await store.search(q)
                guard !Task.isCancelled else { return }
                results = found
                searching = false
            }
        }
    }

    private var header: some View {
        VStack(spacing: 7) {
            HStack(spacing: 10) {
                if isBrowse {
                    Button { query = ""; store.goUp() } label: { Image(systemName: "chevron.left").frame(width: 20, height: 28) }
                        .disabled(store.path.count <= 1 || store.isBusy).accessibilityLabel("戻る")
                    Button { query = ""; store.goForward() } label: { Image(systemName: "chevron.right").frame(width: 20, height: 28) }
                        .disabled(store.forwardPaths.isEmpty || store.isBusy).accessibilityLabel("進む")
                    Menu {
                        ForEach(Array(store.path.enumerated()), id: \.offset) { index, url in
                            Button(url.lastPathComponent) { query = ""; store.goToAncestor(index) }
                        }
                        Button("ルートフォルダ変更", action: chooseRoot)
                    } label: {
                        HStack(spacing: 3) {
                            Text(store.currentFolderName).font(.headline).lineLimit(1)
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
                        .padding(.horizontal, 7).padding(.vertical, 6)
                        .foregroundStyle(on ? Color.accentColor : Color.secondary)
                        .background(Color.accentColor.opacity(on ? 0.10 : 0.04), in: Capsule())
                }
                Button { settings.values.layout = config.layout == .list ? .cover : .list } label: {
                    Image(systemName: config.layout == .list ? "square.grid.2x2" : "list.bullet").font(.body)
                }.accessibilityLabel("表示切替")
                Menu {
                    if isFavorites {
                        Picker("並び替え", selection: $favoriteSort) {
                            Text("登録日時順").tag("added")
                            Text("名前順").tag("name")
                            Text("最終閲覧日時順").tag("date")
                        }
                    }
                    if isBrowse {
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
                    Button("一覧を更新") { if isFavorites { store.refreshFavorites() } else { store.reload() } }.disabled(store.isBusy || store.rootName == nil)
                    Button("表示項目の設定") { showListSettings = true }
                } label: { Image(systemName: "ellipsis.circle").font(.title3) }
            }.padding(.horizontal, 12)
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

    private var itemList: some View {
        let items = rows
        return VStack(spacing: 0) {
            HStack {
                Text("\(items.count)件" + (isHistory ? "" : " ・ \(items.filter { $0.entry.isFolder }.count)フォルダ"))
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                if !isFavorites && store.favoritesBusy { ProgressView().scaleEffect(0.7).accessibilityLabel("お気に入り処理中") }
                if searching && isBrowse { ProgressView().scaleEffect(0.7) }
            }.padding(.horizontal, 14).padding(.vertical, 4)
            ScrollViewReader { proxy in
                ScrollView {
                    if items.isEmpty && !store.isBusy && !searching {
                        Text(isFavorites && store.favorites.isEmpty ? "長押しメニューからお気に入りを登録できます。" : "項目がありません").foregroundStyle(.secondary).padding(.top, 40)
                    }
                    if config.layout == .cover {
                        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 5), count: min(6, max(3, config.columns))), alignment: .leading, spacing: config.compact ? 5 : 10) {
                            ForEach(items) { row in cell(row, grid: true) }
                        }.padding(.horizontal, 9)
                    } else {
                        LazyVStack(spacing: 0) {
                            ForEach(items) { row in
                                cell(row, grid: false)
                                Divider().padding(.leading, 40)
                            }
                        }.padding(.horizontal, 12)
                    }
                }
                .coordinateSpace(name: "browserScroll")
                .onChange(of: contextKey) { _ in resetPosition() }
                .onChange(of: config.layout) { _ in resetPosition() }
                .onChange(of: config.columns) { _ in resetPosition() }
                .onChange(of: config.sort) { _ in resetPosition() }
                .onChange(of: favoriteSort) { _ in resetPosition() }
                .onChange(of: filter) { _ in resetPosition() }
                .onChange(of: query) { _ in resetPosition() }
                .onChange(of: store.isBusy) { busy in if !busy { resetPosition() } }
                .task(id: restoreToken) {
                    guard !store.isBusy, !items.isEmpty else { return }
                    let ctx = contextKey
                    anchorContext = ctx
                    positionReady = false
                    let token = restoreToken
                    if config.scroll && query.isEmpty,
                       let map = try? JSONDecoder().decode([String:String].self, from: anchorsData),
                       let saved = map[ctx], items.contains(where: { $0.id.absoluteString == saved }) {
                        await Task.yield()
                        guard !Task.isCancelled, token == restoreToken else { return }
                        proxy.scrollTo(saved, anchor: .top)
                    }
                    try? await Task.sleep(nanoseconds: 120_000_000)
                    guard !Task.isCancelled, token == restoreToken else { return }
                    positionReady = true
                }
                .onPreferenceChange(RowOffsetKey.self) { offsets in
                    guard config.scroll, positionReady, anchorContext == contextKey, query.isEmpty, !store.isBusy else { return }
                    let visible = offsets.filter { $0.value >= -12 }
                    guard let top = visible.min(by: { $0.value < $1.value })?.key, top != lastAnchor else { return }
                    lastAnchor = top
                    var map = (try? JSONDecoder().decode([String:String].self, from: anchorsData)) ?? [:]
                    map[contextKey] = top
                    if let data = try? JSONEncoder().encode(map) { anchorsData = data }
                }
            }
        }
    }

    private func resetPosition() {
        positionReady = false
        lastAnchor = nil
        restoreToken = UUID()
    }

    private func cell(_ row: BrowserRow, grid: Bool) -> some View {
        let missing = row.favorite.map { store.missingFavorites.contains($0.id) } ?? false
        return BrowserCell(store: store, row: row, config: config, grid: grid, isHistory: isHistory, missing: missing) {
            guard !missing else { store.errorMessage = "保存場所を確認できません。お気に入り一覧を更新してください。"; return }
            guard !isFavorites || !store.favoritesBusy else { return }
            if row.entry.isFolder {
                query = ""
                if isFavorites { openFolder(row.entry, false) }
                else { store.enter(row.entry) }
            } else if let record = row.record, isHistory {
                store.openHistory(record.relativePath)
            } else { store.openPDF(row.entry) }
        }
        .disabled(store.isBusy)
        .contextMenu {
            if !missing && (!isFavorites || !store.favoritesBusy) {
                if row.entry.isFolder {
                    Button("フォルダを開く") { query = ""; if isFavorites { openFolder(row.entry, false) } else { store.enter(row.entry) } }
                    Button("閲覧状況集計") { statsEntry = row.entry }
                    Button("既読にする（配下すべて）") { batch = BatchMark(entry: row.entry, state: .read) }
                    Button("未読にする（配下すべて）") { batch = BatchMark(entry: row.entry, state: .unread) }
                } else {
                    Button("既読にする") { store.mark(row.entry, as: .read) }
                    Button("未読にする") { store.mark(row.entry, as: .unread) }
                    if let record = row.record, isHistory {
                        Button("保存先フォルダを開く") { openLocation(record) }
                    } else if isFavorites {
                        Button("保存先フォルダを開く") { openFolder(row.entry, true) }
                    }
                }
            }
            if let favorite = row.favorite ?? store.favorite(for: row.entry) {
                Button { store.removeFavorite(favorite) } label: { Label("お気に入りを解除", systemImage: "star.slash") }
            } else {
                Button { store.toggleFavorite(row.entry) } label: { Label("お気に入りに登録", systemImage: "star") }
                    .disabled(store.favoritesBusy)
            }
        }
        .id(row.id.absoluteString)
        .background(GeometryReader { g in
            Color.clear.preference(key: RowOffsetKey.self, value: [row.id.absoluteString: g.frame(in: .named("browserScroll")).minY])
        })
    }
}

@MainActor
private struct BrowserCell: View {
    @ObservedObject var store: FolderStore
    let row: BrowserRow
    let config: DisplayValues
    let grid: Bool
    let isHistory: Bool
    let missing: Bool
    let open: () -> Void
    @State private var image: UIImage?
    @State private var count: Int?
    @State private var countFinished = false
    @GestureState private var showingName = false
    @State private var textWidth: CGFloat = 0
    @State private var titleWidth: CGFloat = 0
    private var entry: FolderEntry { row.entry }
    private var title: String { isHistory && !(row.record?.parentName.isEmpty ?? true) ? (row.record?.parentName ?? entry.name) : entry.name }
    private var size: CGFloat { config.font == "small" ? 13 : config.font == "large" ? 17 : 15 }

    var body: some View {
        cellContent
            .overlay(alignment: .top) { nameOverlay }
            .zIndex(showingName ? 10 : 0)
            .task(id: thumbnailTaskID) { await loadThumbnail() }
            .task(id: countTaskID) { await loadCount() }
            .accessibilityElement(children: .contain)
    }

    @ViewBuilder private var cellContent: some View {
        if grid { gridContent } else { listContent }
    }

    private var gridContent: some View {
        VStack(alignment: .leading, spacing: 3) {
            Button(action: open) { artwork.aspectRatio(2.0 / 3.0, contentMode: .fit) }
                .buttonStyle(.plain)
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
            Spacer(minLength: 0)
            Button(action: open) {
                Image(systemName: "chevron.right").font(.caption2)
                    .foregroundStyle(.secondary).frame(width: 18, height: 28)
            }.buttonStyle(.plain)
        }.padding(.vertical, config.compact ? 3 : 7)
    }

    @ViewBuilder private var nameOverlay: some View {
        if showingName {
            Text(title).font(.footnote).padding(9)
                .foregroundStyle(Color.primary)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
                .frame(maxWidth: 260)
                .fixedSize(horizontal: false, vertical: true).zIndex(10)
                .allowsHitTesting(false)
        }
    }

    private var thumbnailTaskID: String {
        [entry.url.absoluteString, store.assetRevision.uuidString, String(grid), String(missing)].joined(separator: "|")
    }

    private var countTaskID: String {
        [entry.url.absoluteString, store.assetRevision.uuidString, String(config.count), String(missing)].joined(separator: "|")
    }

    private func loadThumbnail() async {
        image = nil
        if !missing && (grid || !entry.isFolder) { image = await store.thumbnail(for: entry) }
    }

    private func loadCount() async {
        count = nil
        countFinished = false
        if !missing && config.count && entry.isFolder {
            let result = await store.count(for: entry)
            if !Task.isCancelled { count = result; countFinished = true }
        }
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
            if store.favorite(for: entry) != nil {
                Image(systemName: "star.fill").font(.system(size: grid ? 12 : 10))
                    .foregroundStyle(.orange).padding(3)
                    .background(.regularMaterial, in: Circle())
            }
        }
    }
    private var titleLine: some View {
        HStack(spacing: 2) {
            Button(action: open) {
                Text(title).font(.system(size: grid ? max(10, size - 4) : size))
                    .foregroundStyle(Color.primary).lineLimit(1).truncationMode(.tail)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(GeometryReader { g in Color.clear.onAppear { textWidth = g.size.width }.onChange(of: g.size.width) { textWidth = $0 } })
                    .background(Text(title).font(.system(size: grid ? max(10, size - 4) : size)).fixedSize()
                        .background(GeometryReader { g in Color.clear.onAppear { titleWidth = g.size.width }.onChange(of: g.size.width) { titleWidth = $0 } }).hidden())
            }.buttonStyle(.plain)
            if titleWidth > textWidth + 1 {
                Image(systemName: "info.circle").font(.system(size: grid ? 11 : 13)).foregroundStyle(.secondary)
                    .contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 0).updating($showingName) { _, state, _ in state = true })
                    .accessibilityLabel("押している間、名前の全文を表示")
            }
        }
    }
    private func dateText(_ date: Date?) -> String {
        date?.formatted(.dateTime.month(.twoDigits).day(.twoDigits).hour().minute()) ?? "未閲覧"
    }
    private var metadata: some View {
        VStack(alignment: .leading, spacing: 2) {
            if missing {
                Text("保存場所を確認できません").foregroundStyle(.orange).lineLimit(2)
            } else if isHistory, let record = row.record {
                Text(record.name + " ・ " + dateText(record.viewedAt)).lineLimit(1)
                    .onTapGesture(perform: open)
                if config.detail {
                    Text("\(record.pageIndex + 1)/\(record.pageCount)ページ ・ \(record.status.title)").lineLimit(1)
                    ProgressView(value: Double(record.status == .read ? record.pageCount : record.pageIndex + 1),
                                 total: Double(max(1, record.pageCount))).tint(.accentColor)
                }
            } else if entry.isFolder {
                if config.count { Text(count.map { "\($0)冊" } ?? (countFinished ? "—冊" : "…冊")).lineLimit(1) }
                if config.folderDate, let date = row.latest { Text(dateText(date)).lineLimit(1) }
                if let favorite = row.favorite, !favorite.parentName.isEmpty { Text(favorite.parentName).lineLimit(1) }
            } else {
                if let favorite = row.favorite, !favorite.parentName.isEmpty { Text(favorite.parentName).lineLimit(1) }
                let state = row.record?.status ?? .unread
                let sizeText = entry.byteSize.map { ByteCountFormatter.string(fromByteCount: Int64($0), countStyle: .file) }
                if config.fileDate || (config.size && sizeText != nil) {
                    Text([config.fileDate ? dateText(row.latest) : nil, config.size ? sizeText : nil].compactMap { $0 }.joined(separator: " ・ ")).lineLimit(1)
                }
                if config.status || (config.page && (row.record?.pageCount ?? 0) > 0 && state != .unread) {
                    HStack(spacing: 4) {
                        if config.status { Text(state.title).foregroundStyle(state == .read ? Color.green : state == .reading ? Color.accentColor : Color.secondary) }
                        if config.page, let record = row.record, record.pageCount > 0, state != .unread {
                            Text("\(record.pageIndex + 1)/\(record.pageCount)")
                        }
                    }.lineLimit(1)
                }
            }
        }.font(.system(size: grid ? 9 : max(10, size - 3))).foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .onTapGesture(perform: open)
    }
}
