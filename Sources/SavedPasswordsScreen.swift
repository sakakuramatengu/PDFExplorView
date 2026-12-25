import SwiftUI

// Only Keychain account attributes are loaded. Secret values are never read
// or presented by this screen.
private struct SavedPasswordRow: Identifiable {
    let id: String
    var rootID: String { String(id.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false).first ?? "") }
    var relative: String {
        let parts = id.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false)
        return parts.count == 2 ? String(parts[1]) : id
    }
    var name: String { relative.components(separatedBy: "/").last ?? relative }
    var parent: String {
        let path = relative.components(separatedBy: "/").dropLast().joined(separator: "/")
        return path.isEmpty ? "ルート直下" : path
    }
}

@MainActor
struct SavedPasswordsScreen: View {
    @ObservedObject var store: FolderStore
    let openFolder: (String, String) -> Void
    let onCount: (Int?) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var rows: [SavedPasswordRow] = []
    @State private var failed = false
    @State private var query = ""
    @State private var selecting = false
    @State private var selected: Set<String> = []
    @State private var pending: Set<String> = []
    @State private var confirming = false
    private var filtered: [SavedPasswordRow] {
        rows.filter { query.isEmpty || $0.relative.localizedCaseInsensitiveContains(query) }
    }
    private var groups: [String] {
        Array(Set(filtered.map(\.rootID))).sorted { a, b in
            let x = rootName(a), y = rootName(b)
            return x == y ? a < b : x.localizedStandardCompare(y) == .orderedAscending
        }
    }
    private func rootName(_ id: String) -> String {
        store.registeredRoots.first(where: { $0.id == id })?.name ?? "登録解除済みルート (" + String(id.prefix(8)) + ")"
    }
    private func refresh() {
        let accounts = BookPasswords.accounts()
        failed = accounts == nil
        rows = (accounts ?? []).map { SavedPasswordRow(id: $0) }.sorted {
            $0.relative.localizedStandardCompare($1.relative) == .orderedAscending
        }
        selected.formIntersection(Set(rows.map(\.id)))
        onCount(accounts?.count)
    }
    private func ask(_ ids: Set<String>) {
        guard !ids.isEmpty else { return }
        pending = ids
        confirming = true
    }
    private func deletePending() {
        var ok = true
        for id in pending { if !BookPasswords.remove(id) { ok = false } }
        pending.removeAll()
        refresh()
        if !ok { store.errorMessage = "一部の保存パスワードを削除できませんでした。" }
    }
    var body: some View {
        List {
            if failed {
                Text("保存情報を取得できません。").foregroundStyle(.secondary)
                Button("再取得", action: refresh)
            } else if filtered.isEmpty {
                Text(rows.isEmpty ? "保存済みパスワードはありません。" : "一致するファイルはありません。").foregroundStyle(.secondary)
            }
            if selecting && !filtered.isEmpty {
                Button("表示中の項目をすべて選択") { selected.formUnion(filtered.map(\.id)) }
            }
            ForEach(groups, id: \.self) { rootID in
                Section(rootName(rootID)) {
                    ForEach(filtered.filter { $0.rootID == rootID }) { row in
                        rowView(row)
                    }
                }
            }
            Section {
                Text("合計 \(rows.count)件。パスワード自体は表示しません。書籍や閲覧履歴は削除されません。").font(.caption).foregroundStyle(.secondary)
            }
        }
        .navigationTitle("保存済みパスワード一覧")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $query, prompt: "ファイル名・パスで検索")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button(selecting ? "完了" : "選択") {
                    selecting.toggle()
                    selected.removeAll()
                }.disabled(rows.isEmpty)
            }
            ToolbarItem(placement: .bottomBar) {
                if selecting {
                    Button(role: .destructive) { ask(selected) } label: {
                        Label("\(selected.count)件削除", systemImage: "trash")
                    }.disabled(selected.isEmpty || store.isBusy)
                }
            }
        }
        .onAppear(perform: refresh)
        .refreshable { refresh() }
        .confirmationDialog("保存パスワードを\(pending.count)件削除しますか？", isPresented: $confirming, titleVisibility: .visible) {
            Button("削除", role: .destructive, action: deletePending)
            Button("キャンセル", role: .cancel) { pending.removeAll() }
        } message: { Text("ファイル本体は削除されません。") }
    }
    private func rowView(_ row: SavedPasswordRow) -> some View {
        HStack(spacing: 10) {
            if selecting {
                Button {
                    if selected.contains(row.id) { selected.remove(row.id) } else { selected.insert(row.id) }
                } label: {
                    Image(systemName: selected.contains(row.id) ? "checkmark.circle.fill" : "circle")
                }.buttonStyle(.borderless)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(row.name).font(.subheadline)
                Text(row.parent).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if !selecting {
                Menu {
                    Button {
                        dismiss()
                        openFolder(row.rootID, row.relative)
                    } label: { Label("保存先フォルダを開く", systemImage: "folder") }
                    .disabled(store.isBusy || !store.registeredRoots.contains(where: { $0.id == row.rootID }))
                    Button(role: .destructive) { ask([row.id]) } label: {
                        Label("保存パスワードを削除", systemImage: "trash")
                    }.disabled(store.isBusy)
                } label: { Image(systemName: "ellipsis.circle").padding(5) }
            }
        }
        .contentShape(Rectangle())
        .onTapGesture {
            if selecting {
                if selected.contains(row.id) { selected.remove(row.id) } else { selected.insert(row.id) }
            }
        }
    }
}
