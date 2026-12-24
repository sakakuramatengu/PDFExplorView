import SwiftUI

struct ManagementRequest: Identifiable {
    let id = UUID()
    let items: [FolderEntry]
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
    @State private var loading = true
    @State private var error: String?
    @State private var revision = UUID()
    @State private var initialized = false
    private var taskKey: String { relative + "|" + revision.uuidString }
    var body: some View {
        NavigationStack {
            List {
                Section {
                    breadcrumbs
                    if !relative.isEmpty {
                        Button { navigate(relative.components(separatedBy: "/").dropLast().joined(separator: "/")) } label: {
                            Label("上のフォルダへ", systemImage: "arrow.up")
                        }
                    }
                    if loading { ProgressView() }
                    ForEach(folders) { folder in
                        Button { if let target = store.relativePath(for: folder) { navigate(target) } } label: {
                            Label(folder.name, systemImage: "folder")
                        }.disabled(!store.canMove(request.items, to: store.relativePath(for: folder) ?? ""))
                    }
                    Button { name = ""; newFolder = true } label: {
                        Label("新規フォルダ作成", systemImage: "folder.badge.plus")
                    }.disabled(loading)
                } header: { Text("移動先") }
                if !store.recentMoveDestinations.isEmpty { recentSection }
            }
            .disabled(working)
            .safeAreaInset(edge: .bottom) {
                Button { execute() } label: {
                    if working { ProgressView().frame(maxWidth: .infinity) }
                    else { Text("ここに\(request.items.count)件を移動").frame(maxWidth: .infinity) }
                }
                .buttonStyle(.borderedProminent)
                .disabled(working || loading || !store.canMove(request.items, to: relative))
                .padding().background(.regularMaterial)
            }
            .navigationTitle("移動先を選択")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("キャンセル") { dismiss() }.disabled(working) } }
            .task(id: taskKey) { await load() }
            .onAppear {
                guard !initialized else { return }
                initialized = true
                let previous = store.recentMoveDestinations.first ?? store.currentRelativeFolder
                navigate(store.canMove(request.items, to: previous) ? previous : "")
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
        .interactiveDismissDisabled(working)
    }

    private var breadcrumbs: some View {
        let parts = relative.isEmpty ? [] : relative.components(separatedBy: "/")
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 7) {
                Button { navigate("") } label: { Label(store.rootName ?? "ルート", systemImage: "house") }
                    .buttonStyle(.borderless)
                ForEach(Array(parts.enumerated()), id: \.offset) { index, part in
                    Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.secondary)
                    Button(part) { navigate(parts.prefix(index + 1).joined(separator: "/")) }
                        .buttonStyle(.borderless)
                }
            }.padding(.vertical, 3)
        }
    }

    private var recentSection: some View {
        Section("最近の移動先") {
            ForEach(store.recentMoveDestinations, id: \.self) { target in
                Button { navigate(target) } label: {
                    Label(target.isEmpty ? (store.rootName ?? "ルート") : target.replacingOccurrences(of: "/", with: " / "), systemImage: "clock")
                        .lineLimit(2)
                }.disabled(!store.canMove(request.items, to: target))
            }
        }
    }

    private func navigate(_ target: String) {
        guard !working, store.canMove(request.items, to: target) else { return }
        if target != relative {
            folders = []
            loading = true
            relative = target
        }
    }

    private func load() async {
        let target = relative
        loading = true
        do {
            let next = try await store.managementFolders(target)
            guard !Task.isCancelled, relative == target else { return }
            folders = next
            loading = false
        } catch {
            guard !Task.isCancelled, relative == target else { return }
            folders = []
            if !target.isEmpty {
                // A previous destination may have been renamed/deleted externally.
                navigate("")
            } else {
                loading = false
                self.error = error.localizedDescription
            }
        }
    }

    private func execute() {
        working = true
        Task {
            defer { working = false }
            do {
                try await store.manageMove(request.items, destination: relative)
                completed()
                dismiss()
            } catch { self.error = error.localizedDescription }
        }
    }
}
