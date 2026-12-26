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
    @State private var expanded: Set<String> = ["ジャンル","主人公の属性","ストーリー展開","恋愛・人間関係"]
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
                    Text(store.tags(at: path).sorted().joined(separator: "、"))
                    Toggle("選択済みのみ表示", isOn: $onlySelected)
                }
            }
            ForEach(categories, id: \.self) { group in
                let tags = store.tagNames.filter { tag in store.tagMaster[tag] == group && (query.isEmpty || tag.localizedCaseInsensitiveContains(query)) && (!onlySelected || path.map { store.tags(at: $0).contains(tag) } == true) }
                if !tags.isEmpty {
                    DisclosureGroup(group, isExpanded: Binding(get: { expanded.contains(group) || !query.isEmpty }, set: { if $0 { expanded.insert(group) } else { expanded.remove(group) } })) {
                        ForEach(tags, id: \.self) { tag in
                            if let path {
                                Button {
                                    var values = store.tags(at: path)
                                    if values.contains(tag) { values.remove(tag) } else { values.insert(tag) }
                                    store.setTags(values, at: path)
                                } label: {
                                    Label(tag, systemImage: store.tags(at: path).contains(tag) ? "checkmark.square.fill" : "square")
                                }.buttonStyle(.plain)
                            } else {
                                HStack {
                                    Text(tag)
                                    Spacer()
                                    Menu {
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
        .confirmationDialog("全ルートからタグと登録を削除しますか？", isPresented: $confirm) {
            Button("削除", role: .destructive) { if let deleting { store.editTag(deleting, to: nil) } }
        }
    }
}
