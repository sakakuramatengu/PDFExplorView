import SwiftUI
@MainActor
struct TagEditor: View {
    @ObservedObject var store: FolderStore
    let path: String?
    @State private var name = ""
    @State private var category = "その他"
    @State private var editing: String?
    @State private var deleting: String?
    @State private var confirm = false
    @State private var query = ""
    @State private var onlySelected = false
    @AppStorage("bookex.tagExpanded") private var expandedText = "ジャンル|主人公の属性"
    @AppStorage("bookex.tagNetworkConfirmed") private var skipWarning = false
    @State private var networkWarning = false
    @State private var lookup = false
    @State private var titleQuery = ""
    @State private var lookupMessage = ""
    @State private var suggested: Set<String> = []
    @State private var overview = ""
    @State private var showResult = false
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
    private func searchWork() {
        lookup = true
        lookupMessage = ""
        let title = titleQuery
        let tags = store.tagNames
        Task {
            defer { lookup = false }
            do {
                let result = try await TagInference.infer(title: title, tags: tags)
                overview = result.overview
                suggested = Set(result.tags)
                lookupMessage = result.method
                showResult = true
            } catch { lookupMessage = error.localizedDescription }
        }
    }
    @Environment(\.dismiss) private var dismiss
    var categories: [String] { TagDefaults.categories + Set(store.tagMaster.values).subtracting(TagDefaults.categories).sorted() }
    var body: some View {
        Form {
            if path == nil {
                Section(editing == nil ? "タグ作成" : "タグ名称変更") {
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
                    chips(store.tagNames.filter { store.tags(at: path).contains($0) }, path: path)
                    if !store.frequentTags.isEmpty && !onlySelected && query.isEmpty {
                        Text("よく使うタグ").font(.caption).foregroundStyle(.secondary)
                        chips(store.frequentTags, path: path)
                    }
                    TextField("検索する作品名", text: $titleQuery)
                    Button { if skipWarning { searchWork() } else { networkWarning = true } } label: {
                        Label("作品情報取得・AIタグ推定", systemImage: "sparkles")
                    }.disabled(lookup || titleQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    if lookup { ProgressView("作品情報を分析中") }
                    if !lookupMessage.isEmpty { Text(lookupMessage).font(.caption) }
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
                if !((titleQuery as NSString).pathExtension.isEmpty) { titleQuery = (titleQuery as NSString).deletingPathExtension }
            }
        }
        .confirmationDialog("作品情報をネットから取得しますか？", isPresented: $networkWarning, titleVisibility: .visible) {
            Button("取得・推定する") { searchWork() }
            Button("取得する・次回から確認しない") { skipWarning = true; searchWork() }
            Button("キャンセル", role: .cancel) {}
        } message: {
            Text("検索作品名をGoogle Booksに送信します。書籍ファイル、履歴、フォルダパスは送信しません。AI分析は端末内で行います。")
        }
        .sheet(isPresented: $showResult) {
            NavigationStack {
                Form {
                    Section("取得した作品情報") { Text(overview) }
                    Section("推定タグ（確認して選択）") {
                        ForEach(store.tagNames.filter { suggested.contains($0) || store.tags(at: path ?? "").contains($0) }, id: \.self) { tag in
                            Toggle(tag, isOn: Binding(get: { suggested.contains(tag) }, set: { if $0 { suggested.insert(tag) } else { suggested.remove(tag) } }))
                        }
                    }
                    Button("既存タグに追加") {
                        if let path { store.setTags(store.tags(at: path).union(suggested), at: path) }
                        showResult = false
                    }
                }.navigationTitle("推定結果").toolbar { Button("キャンセル") { showResult = false } }
            }
        }
        .confirmationDialog("全ルートからタグと登録を削除しますか？", isPresented: $confirm) {
            Button("削除", role: .destructive) { if let deleting { store.editTag(deleting, to: nil) } }
        }
    }
}
