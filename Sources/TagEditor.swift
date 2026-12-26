import SwiftUI
@MainActor
struct TagEditor: View {
    @ObservedObject var store: FolderStore
    let path: String?
    @State private var name = ""
    @State private var editing: String?
    @State private var deleting: String?
    @State private var confirm = false
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            Form {
                Section(editing == nil ? "タグ作成" : "タグ名称変更") {
                    TextField("タグ名", text: $name)
                    Button("保存") { store.editTag(editing, to: name); editing = nil; name = "" }
                        .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || name.count > 80)
                }
                Section(path ?? "タグ一覧") {
                    ForEach(store.tagNames, id: \.self) { tag in
                        HStack {
                            if let path {
                                Toggle(tag, isOn: Binding(get: { store.tags(at: path).contains(tag) }, set: { enabled in
                                    var tags = store.tags(at: path)
                                    if enabled { tags.insert(tag) } else { tags.remove(tag) }
                                    store.setTags(tags, at: path)
                                }))
                            } else { Text(tag) }
                            Menu {
                                Button("名称変更") { editing = tag; name = tag }
                                Button("削除", role: .destructive) { deleting = tag; confirm = true }
                            } label: { Image(systemName: "ellipsis.circle") }
                        }
                    }
                }
                Text("フォルダのタグは配下の書籍の絞り込みにも適用されます。元ファイルは変更しません。").font(.caption)
            }.navigationTitle("タグ管理").toolbar { Button("閉じる") { dismiss() } }
            .confirmationDialog("タグとその登録を削除しますか？", isPresented: $confirm) {
                Button("削除", role: .destructive) { if let deleting { store.editTag(deleting, to: nil) } }
            }
        }
    }
}
