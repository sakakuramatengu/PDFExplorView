import SwiftUI
import UIKit
@MainActor
struct TagEditor: View {
    @ObservedObject var store: FolderStore
    let path: String?
    @State private var isbnQuery = ""
    @State private var searchISBN = false
    @State private var browserURL: URL?
    @State private var browserRequest: BrowserRequest?
    @State private var browserAfterCandidates = false
    @State private var manualAfterCandidates = false
    private struct BrowserRequest: Identifiable { let id = UUID(); let url: URL }
    @State private var manualURL = ""
    @State private var selectedExcerpt = false
    @State private var fallbackMetadata: TagInference.Work?
    @State private var browserAfterResult = false
    @State private var name = ""
    @State private var category = "その他"
    @State private var editing: String?
    @State private var deleting: String?
    @State private var confirm = false
    @State private var query = ""
    @State private var onlySelected = false
    @AppStorage("bookex.tagExpanded") private var expandedText = "ジャンル|主人公の属性"
    @AppStorage("bookex.tagNetworkConfirmed.v2") private var skipWarning = false
    @State private var networkWarning = false
    @State private var lookup = false
    @State private var titleQuery = ""
    @State private var lookupMessage = ""
    @State private var suggested: Set<String> = []
    @State private var overview = ""
    @State private var showResult = false
    @State private var candidates: [TagInference.Work] = []
    @State private var showCandidates = false
    @State private var showManual = false
    @State private var showManualMethods = false
    @State private var manual = ""
    @State private var manualTitle = ""
    @State private var sourceWork: TagInference.Work?
    @State private var alternate = false
    @State private var forceSearch = false
    @State private var aiDiagnostic = ""
    @State private var pendingWork: TagInference.Work?
    @State private var showOptions = false
    @State private var showSourceDetails = false
    @State private var inferredTags: Set<String> = []
    @State private var extraTags: Set<String> = []
    @State private var factTags: Set<String> = []
    @State private var analysisProgress = ""
    @State private var addTagQuery = ""
    @State private var showAddTags = false
    private var expanded: Set<String> { Set(expandedText.components(separatedBy: "|")) }
    private func toggle(_ tag: String, path: String) {
        var values = store.tags(at: path)
        if values.contains(tag) { values.remove(tag) } else { values.insert(tag) }
        store.setTags(values, at: path)
    }
    private func chips(_ tags: [String], path: String) -> some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 112), spacing: 6)], spacing: 6) {
            ForEach(tags, id: \.self) { tag in
                let active = store.tags(at: path).contains(tag)
                Button { toggle(tag, path: path) } label: {
                    HStack(spacing: 3) {
                        if active { Image(systemName: "checkmark") }
                        Text(tag).font(.caption).fixedSize(horizontal: false, vertical: true)
                    }.frame(maxWidth: .infinity, minHeight: 36)
                    .padding(.horizontal, 3)
                    .background(active ? Color.accentColor.opacity(0.18) : Color.secondary.opacity(0.09))
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                }.buttonStyle(.plain)
            }
        }
    }
    private func searchURL(_ suffix: String) -> URL? {
        var url = URLComponents(string: "https://www.google.com/search")
        url?.queryItems = [URLQueryItem(name: "q", value: TagInference.clean(titleQuery) + suffix)]
        return url?.url
    }
    private var webSearchURL: URL? { searchURL(" 漫画 あらすじ") }
    private var publisherSearchURL: URL? { searchURL(" 漫画 出版社 公式") }
    private func selectSuggestion(_ tag: String) {
        if TagInference.statusTags.contains(tag) { suggested.subtract(TagInference.statusTags) }
        suggested.insert(tag)
    }
    private func searchWork() {
        lookup = true; lookupMessage = ""; analysisProgress = ""
        let title = searchISBN ? (TagInference.isbn(isbnQuery) ?? "") : TagInference.clean(titleQuery)
        if !searchISBN { titleQuery = title }
        searchISBN = false
        let force = forceSearch
        forceSearch = false
        if !force, let work = sourceWork, TagInference.matches(work.title, title), TagInference.sufficient(work) { lookup = false; analyze(work); return }
        sourceWork = nil; fallbackMetadata = nil
        Task {
            defer { lookup = false }
            do {
                candidates = try await TagInference.search(title, alternate: alternate, force: force)
                if candidates.allSatisfy({ !TagInference.sufficient($0) }), candidates.count == 1, let work = candidates.first {
                    openFallback(work)
                } else if candidates.count == 1, let work = candidates.first, TagInference.sufficient(work) { analyze(work) } else { showCandidates = true }
            } catch {
                lookupMessage = error.localizedDescription
                if TagInference.isbn(title) == nil { openFallback(nil) }
            }
        }
    }
    private func openFallback(_ work: TagInference.Work?) {
        fallbackMetadata = work
        if let work { titleQuery = TagInference.clean(work.title) }
        manual = ""; manualURL = ""; selectedExcerpt = false
        lookupMessage = "あらすじ未取得。検索結果から作品紹介ページを開くか、概要を選択してください。"
        if let url = webSearchURL { browserRequest = BrowserRequest(url: url) }
    }
    private func importedWork(_ text: String, source: String, link: String) -> TagInference.Work {
        var work = TagInference.Work(title: titleQuery, overview: text, source: source, url: link)
        if let meta = fallbackMetadata, TagInference.matches(meta.title, titleQuery) {
            work.status = meta.status; work.format = meta.format
            work.bibliographicDetail = meta.bibliographicDetail; work.editions = meta.editions
            work.supplementalURL = meta.url.isEmpty ? nil : meta.url
        }
        return work
    }
    private func analyze(_ work: TagInference.Work) {
        lookup = true; sourceWork = work
        let tags = store.tagNames
        let master = store.tagMaster
        analysisProgress = "分析準備中"
        Task {
            defer { lookup = false }
            let result = await TagInference.analyze(work, tags: tags, master: master) { analysisProgress = $0 }
            overview = result.overview; suggested = Set(result.tags); extraTags = Set(result.additional); factTags = TagInference.facts(work, tags: tags); inferredTags = suggested.union(extraTags); lookupMessage = result.method
            showSourceDetails = false
            showResult = true
        }
    }
    @Environment(\.dismiss) private var dismiss
    var categories: [String] { TagDefaults.categories + Set(store.tagMaster.values).subtracting(TagDefaults.categories).sorted() }
    var body: some View {
        Form {
            if path == nil {
                Section(editing == nil ? "タグ作成" : "タグ名称変更") {
                    Toggle("ネット通信の確認を省略", isOn: $skipWarning)
                    Button("作品情報キャッシュを削除") { TagInference.clearCache(); lookupMessage = "キャッシュ削除済み" }
                    if !lookupMessage.isEmpty { Text(lookupMessage) }
                    TextField("タグ名", text: $name)
                    TextField("分類（既存または新規）", text: $category)
                    Picker("既存分類", selection: $category) {
                        ForEach(Array(Set(categories + [category])).sorted(), id: \.self) { Text($0).tag($0) }
                    }
                    Button("保存") {
                        store.editTag(editing, to: name, category: category.isEmpty ? "その他" : category)
                        editing = nil; name = ""
                    }.disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || name.count > 80)
                }
            }
            if let path {
                Section("選択済み") {
                    if store.tags(at: path).isEmpty { Text("未選択").foregroundStyle(.secondary) } else { chips(store.tagNames.filter { store.tags(at: path).contains($0) }, path: path) }
                    if !store.frequentTags.isEmpty && !onlySelected && query.isEmpty {
                        Text("よく使うタグ").font(.caption).foregroundStyle(.secondary)
                        chips(store.frequentTags, path: path)
                    }
                }
                Section("作品情報・タグ推定") {
                    TextField("作品名", text: $titleQuery)
                    TextField("ISBN（10桁または13桁）", text: $isbnQuery).keyboardType(.asciiCapable).autocorrectionDisabled()
                    Button("ISBNで検索する") { searchISBN = true; alternate = false; if skipWarning { searchWork() } else { networkWarning = true } }.disabled(lookup || TagInference.isbn(isbnQuery) == nil)
                    if !isbnQuery.isEmpty && TagInference.isbn(isbnQuery) == nil { Text("ISBNの桁数・チェック数字を確認してください。").font(.caption).foregroundStyle(.secondary) }
                    Button { searchISBN = false; alternate = false; if skipWarning { searchWork() } else { networkWarning = true } } label: {
                        Label("作品情報を自動取得・推定", systemImage: "sparkles").frame(maxWidth: .infinity)
                    }.buttonStyle(.borderedProminent).disabled(lookup || titleQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    Button { showManualMethods = true } label: {
                        Label("作品情報を手動取得（Google AI等）", systemImage: "magnifyingglass").frame(maxWidth: .infinity)
                    }.buttonStyle(.bordered).disabled(lookup || titleQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    Text("自動取得は既存の書誌・作品情報源を使用します。Google AI概要は自動収集せず、手動取得から検索できます。").font(.caption).foregroundStyle(.secondary)
                    if lookup { ProgressView(analysisProgress.isEmpty ? "作品情報を取得中" : analysisProgress) }
                    DisclosureGroup("詳細オプション", isExpanded: $showOptions) {
                    Button("作品情報を再取得する") { forceSearch = true; alternate = false; if skipWarning { searchWork() } else { networkWarning = true } }.disabled(lookup || titleQuery.isEmpty)
                    if let work = sourceWork, work.source != "国立国会図書館", TagInference.matches(work.title, titleQuery) { Button("取得済みのあらすじで再分析") { analyze(work) }.disabled(lookup) }
                    Button("AIの動作状況を確認する") { aiDiagnostic = TagInference.aiStatus() }
                    if !aiDiagnostic.isEmpty { Text(aiDiagnostic).font(.caption); Button("AI診断をコピー") { UIPasteboard.general.string = aiDiagnostic } }
                    Button("別の情報源から検索する") { alternate = true; if skipWarning { searchWork() } else { networkWarning = true } }.disabled(lookup || titleQuery.isEmpty)
                    if let webURL = webSearchURL { Button("アプリ内ブラウザであらすじを探す") { browserRequest = BrowserRequest(url: webURL) } }
                    if let url = publisherSearchURL { Button("出版社・公式作品ページを探す") { browserRequest = BrowserRequest(url: url) } }
                    Button("作品概要を手入力する") { showManual = true }.disabled(lookup)
                    }
                    if !lookupMessage.isEmpty {
                        Text(lookupMessage).font(.caption)
                        if let webURL = webSearchURL { Button("アプリ内ブラウザで作品情報を探す") { browserRequest = BrowserRequest(url: webURL) } }
                        if let url = publisherSearchURL { Button("出版社・公式作品ページを探す") { browserRequest = BrowserRequest(url: url) } }
                        Button("あらすじを入力して分析する") { showManual = true }.disabled(lookup)
                        Button("詳細をコピー") { UIPasteboard.general.string = lookupMessage }
                    }
                }
                Section {
                    Toggle("選択済みのみ表示", isOn: $onlySelected)
                }
            }
            ForEach(categories, id: \.self) { group in
                let tags = store.tagNames.filter { tag in store.tagMaster[tag] == group && (query.isEmpty || tag.localizedCaseInsensitiveContains(query)) && (!onlySelected || path.map { store.tags(at: $0).contains(tag) } == true) }
                if !tags.isEmpty {
                    DisclosureGroup(group, isExpanded: Binding(get: { expanded.contains(group) || !query.isEmpty }, set: { value in var groups = expanded; if value { groups.insert(group) } else { groups.remove(group) }; expandedText = groups.sorted().joined(separator: "|") })) {
                        if let path { chips(tags, path: path) }
                        else {
                            ForEach(tags, id: \.self) { tag in
                                HStack {
                                    Text(tag)
                                    Spacer()
                                    Menu {
                                        Button("上へ移動") { store.moveTag(tag, offset: -1) }
                                        Button("下へ移動") { store.moveTag(tag, offset: 1) }
                                        Button("名称・分類変更") { editing = tag; name = tag; category = group }
                                        Button("削除", role: .destructive) { deleting = tag; confirm = true }
                                    } label: { Image(systemName: "ellipsis.circle") }
                                }
                            }
                        }
                    }
                }
            }
        }.searchable(text: $query, prompt: "タグ検索")
        .navigationTitle(path == nil ? "タグ管理" : "タグ選択")
        .onAppear {
            if titleQuery.isEmpty, let path {
                titleQuery = (path as NSString).lastPathComponent
                if ["pdf","zip","cbz","rar","cbr","jpg","jpeg","png","webp"].contains((titleQuery as NSString).pathExtension.lowercased()) { titleQuery = (titleQuery as NSString).deletingPathExtension }
                titleQuery = TagInference.clean(titleQuery)
            }
        }
        .confirmationDialog("作品情報をネットから取得しますか？", isPresented: $networkWarning, titleVisibility: .visible) {
            Button("取得・推定する") { searchWork() }
            Button("取得する・次回から確認しない") { skipWarning = true; searchWork() }
            Button("キャンセル", role: .cancel) { forceSearch = false; searchISBN = false }
        } message: {
            Text("検索作品名またはISBNをWikipedia、AniListまたは国立国会図書館に送信します。あらすじが取得できない場合はGoogle検索を開き、作品名を送信します。書籍ファイル、履歴、フォルダパスは送信しません。AI分析は端末内で行います。")
        }
        .confirmationDialog("作品情報の取得方法", isPresented: $showManualMethods, titleVisibility: .visible) {
            if let url = webSearchURL { Button("Googleで検索（AI概要を含む）") { browserRequest = BrowserRequest(url: url) } }
            Button("クリップボード・直接入力") { manual = ""; manualURL = ""; showManual = true }
            Button("キャンセル", role: .cancel) {}
        } message: { Text("Googleへ検索作品名を送信します。表示された概要は選択・コピーまたはスクリーンショットで取り込めます。") }
        .sheet(isPresented: $showCandidates, onDismiss: {
            if browserAfterCandidates { browserAfterCandidates = false; openFallback(fallbackMetadata) }
            else if manualAfterCandidates { manualAfterCandidates = false; showManual = true }
            else if let work = pendingWork { pendingWork = nil; analyze(work) }
        }) {
            NavigationStack {
                List {
                    if candidates.contains(where: { !TagInference.sufficient($0) }) {
                        Button("Googleであらすじを探す") { fallbackMetadata = candidates.count == 1 ? candidates.first : nil; browserAfterCandidates = true; showCandidates = false }
                        Button("あらすじを手入力する") { manualAfterCandidates = true; showCandidates = false }
                    }
                    ForEach(candidates) { work in
                    Button { if !TagInference.sufficient(work) { fallbackMetadata = work; titleQuery = TagInference.clean(work.title); browserAfterCandidates = true } else { pendingWork = work }; showCandidates = false } label: {
                        VStack(alignment: .leading) {
                            Text(work.title).font(.headline)
                            Text(work.source).font(.caption)
                            if !TagInference.sufficient(work) { Text("あらすじ不足・別情報源を推奨").font(.caption).foregroundStyle(.secondary) }
                            if let detail = work.bibliographicDetail { Text(detail).font(.caption).foregroundStyle(.secondary) }
                            Text(work.overview).lineLimit(3).font(.caption)
                        }
                    }
                    if let editions = work.editions, editions.count > 1 {
                        DisclosureGroup("各巻の書誌情報（\(editions.count)件）") { ForEach(editions, id: \.self) { Text($0).font(.caption) } }
                    }
                } }.navigationTitle("作品候補").toolbar { Button("キャンセル") { pendingWork = nil; showCandidates = false } }
                .onAppear { pendingWork = nil }
            }
        }
        .sheet(item: $browserRequest, onDismiss: {
            if !manualURL.isEmpty {
                if manual.isEmpty { showManual = true }
                else {
                    let raw = manual, link = manualURL, title = titleQuery
                    manualURL = ""
                    if selectedExcerpt { selectedExcerpt = false; analyze(importedWork(raw, source: "Webページ（選択文章）", link: link)); return }
                    lookup = true; analysisProgress = "あらすじ抽出中"
                    Task {
                        do {
                            manual = try await TagInference.extractSynopsis(raw, title: title)
                            manualURL = ""
                            analyze(importedWork(manual, source: "Wikipedia（CC BY-SA 4.0・端末内要約）", link: link))
                        } catch {
                            lookup = false; lookupMessage = error.localizedDescription
                            manualURL = link; showManual = true
                        }
                    }
                }
            }
        }) { request in
            WorkWebBrowser(startURL: request.url) { link, excerpt, selected in
                selectedExcerpt = selected; manualURL = link; manual = excerpt; manualTitle = titleQuery; browserRequest = nil
            }
        }
        .sheet(isPresented: $showManual, onDismiss: {
            manualURL = ""
            if let work = pendingWork { pendingWork = nil; analyze(work) }
        }) {
            NavigationStack {
                Form {
                    Text("作品概要を確認・編集してください。必要ならブラウザでコピーした文章を貼り付けます。分析は端末内で行います。").font(.caption)
                    if !manualURL.isEmpty { Text(manualURL).font(.caption) }
                    PasteButton(payloadType: String.self) { values in
                        if let value = values.first { manual = String(value.prefix(5000)) }
                    }
                    TextEditor(text: $manual).frame(minHeight: 180)
                    Text("入力済み：\(manual.trimmingCharacters(in: .whitespacesAndNewlines).count)文字").font(.caption)
                    Button("端末内で分析") {
                        pendingWork = importedWork(String(manual.prefix(5000)), source: "手入力", link: manualURL)
                        showManual = false
                    }.disabled(manual.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }.navigationTitle("作品概要入力").toolbar { Button("キャンセル") { pendingWork = nil; showManual = false } }
                .onAppear { pendingWork = nil }
            }
        }
        .sheet(isPresented: $showResult, onDismiss: {
            if browserAfterResult { browserAfterResult = false; openFallback(sourceWork) }
        }) {
            NavigationStack {
                Form {
                    Section("推定タグ") {
                        if let work = sourceWork { Text(work.title).font(.headline) }
                        if inferredTags.isEmpty { Text("推定できるタグがありませんでした。").foregroundStyle(.secondary) }
                        if sourceWork?.source == "国立国会図書館" { Text("書誌情報のみです。あらすじを入力して分析してください。").font(.caption) }
                        Button("Googleであらすじを取得し直す") { browserAfterResult = true; showResult = false }.disabled(lookup)
                        if lookup { ProgressView(analysisProgress) }
                        ForEach(["作品の基本情報", "AI推定・有力候補", "AI推定・追加候補"], id: \.self) { group in
                            let groupTags = store.tagNames.filter { tag in
                                inferredTags.contains(tag) && (group == "作品の基本情報" ? factTags.contains(tag) : group == "AI推定・追加候補" ? extraTags.contains(tag) : !factTags.contains(tag) && !extraTags.contains(tag))
                            }
                            if !groupTags.isEmpty {
                                Text(group).font(.caption).foregroundStyle(.secondary)
                                LazyVGrid(columns: [GridItem(.adaptive(minimum: 112), spacing: 6)], spacing: 6) {
                                    ForEach(groupTags, id: \.self) { tag in
                                        Button {
                                            if suggested.contains(tag) { suggested.remove(tag) } else { selectSuggestion(tag) }
                                        } label: {
                                            HStack(spacing: 4) {
                                                if suggested.contains(tag) { Image(systemName: "checkmark") }
                                                Text(tag).font(.caption)
                                            }.frame(maxWidth: .infinity, minHeight: 36)
                                            .background(suggested.contains(tag) ? Color.accentColor.opacity(0.18) : Color.secondary.opacity(0.09))
                                            .clipShape(RoundedRectangle(cornerRadius: 8))
                                        }.buttonStyle(.plain).disabled(lookup)
                                    }
                                }
                            }
                        }
                        Button("AIで再推定する") { if let work = sourceWork { analyze(work) } }.disabled(lookup || sourceWork == nil)
                        DisclosureGroup("不足タグを手動追加", isExpanded: $showAddTags) {
                            TextField("タグ検索", text: $addTagQuery)
                            ForEach(store.tagNames.filter { !inferredTags.contains($0) && (addTagQuery.isEmpty || $0.localizedCaseInsensitiveContains(addTagQuery)) }, id: \.self) { tag in
                                Button(tag) { inferredTags.insert(tag); selectSuggestion(tag) }.disabled(lookup)
                            }
                        }
                        Text("\(suggested.count)件を選択中").font(.caption)
                        if let path, !store.tags(at: path).intersection(TagInference.statusTags).isEmpty { Text("登録済みの連載状況は維持します。変更はタグ選択画面で行ってください。").font(.caption) }
                        DisclosureGroup("推定根拠・診断") { Text(lookupMessage).font(.caption); Button("診断情報をコピー") { UIPasteboard.general.string = lookupMessage } }
                        Button("選択したタグを追加する") {
                            if let path {
                                let existing = store.tags(at: path)
                                var additions = suggested
                                if !existing.intersection(TagInference.statusTags).isEmpty {
                                    additions.subtract(TagInference.statusTags.subtracting(existing))
                                }
                                store.setTags(existing.union(additions), at: path)
                            }
                            showResult = false
                        }.buttonStyle(.borderedProminent).disabled(suggested.isEmpty || lookup)
                    }
                    Section("作品情報") {
                        Text(overview)
                        DisclosureGroup("取得した作品情報の詳細", isExpanded: $showSourceDetails) {
                            if let work = sourceWork {
                                Text("情報取得元: " + work.source)
                                if let url = URL(string: work.url), !work.url.isEmpty { Link("参照元を開く", destination: url) }
                                if let link = work.supplementalURL, let url = URL(string: link) { Link("補完情報の参照元を開く", destination: url) }
                                if work.source.contains("Wikipedia") { Text("Wikipedia contributors / CC BY-SA 4.0").font(.caption) }
                            }
                            Text(lookupMessage).font(.caption)
                            Button("診断情報をコピー") { UIPasteboard.general.string = lookupMessage }
                            if let work = sourceWork { Text("原文").font(.headline); Text(TagInference.plain(work.overview)) }
                        }
                    }
                }.navigationTitle("推定結果").toolbar { Button("キャンセル") { showResult = false }.disabled(lookup) }
            }
        }
        .confirmationDialog("全ルートからタグと登録を削除しますか？", isPresented: $confirm) {
            Button("削除", role: .destructive) { if let deleting { store.editTag(deleting, to: nil) } }
        }
    }
}
