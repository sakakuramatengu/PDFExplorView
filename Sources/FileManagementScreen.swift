import SwiftUI

struct ManagementRequest: Identifiable {
    let id = UUID()
    let items: [FolderEntry]
    let rename: Bool
}

@MainActor
struct FileManagementScreen: View {
    @ObservedObject var store: FolderStore
    let request: ManagementRequest
    let completed: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var relative = ""
    @State private var folders: [FolderEntry] = []
    @State private var name = ""
    @State private var newFolder = false
    @State private var working = false
    @State private var error: String?
    @State private var revision = UUID()
    var body: some View {
        NavigationStack {
            List {
                if request.rename {
                    TextField("新しい名称", text: $name)
                } else {
                    Text(relative.isEmpty ? (store.rootName ?? "ルート") : relative)
                    if !relative.isEmpty {
                        Button("上のフォルダへ") { relative = relative.components(separatedBy: "/").dropLast().joined(separator: "/") }
                    }
                    ForEach(folders) { folder in
                        Button { relative = store.relativePath(for: folder) ?? relative } label: {
                            Label(folder.name, systemImage: "folder")
                        }.disabled(request.items.contains { $0.isFolder && $0.url == folder.url })
                    }
                    Button("新規フォルダ作成") { name = ""; newFolder = true }
                }
                if working { ProgressView() }
                Button(request.rename ? "名称変更" : "ここに移動") { execute() }.disabled(working || (request.rename && name.isEmpty))
            }
            .disabled(working)
            .navigationTitle(request.rename ? "名称変更" : "移動先を選択")
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("キャンセル") { dismiss() }.disabled(working) } }
            .task(id: relative + revision.uuidString) {
                guard !request.rename else { return }
                do { folders = try await store.managementFolders(relative) }
                catch { self.error = error.localizedDescription }
            }
            .onAppear {
                if request.rename, let item = request.items.first {
                    name = item.isFolder ? item.name : (item.name as NSString).deletingPathExtension
                }
            }
            .alert("新規フォルダ", isPresented: $newFolder) {
                TextField("フォルダ名", text: $name)
                Button("作成") {
                    working = true
                    Task {
                        defer { working = false }
                        do { try await store.createManagementFolder(parent: relative, name: name); revision = UUID() }
                        catch { self.error = error.localizedDescription }
                    }
                }
                Button("キャンセル", role: .cancel) {}
            }
            .alert("変更エラー", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
                Button("閉じる") { error = nil }
            } message: { Text(error ?? "") }
        }
    }
    private func execute() {
        working = true
        Task {
            defer { working = false }
            do {
                if request.rename, let item = request.items.first, let old = store.relativePath(for: item) {
                    let parent = old.components(separatedBy: "/").dropLast().joined(separator: "/")
                    let target = item.isFolder ? name : name + "." + item.url.pathExtension
                    try await store.manageMove(request.items, destination: parent, rename: target)
                } else {
                    try await store.manageMove(request.items, destination: relative)
                }
                completed()
                dismiss()
            } catch { self.error = error.localizedDescription }
        }
    }
}
