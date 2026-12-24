import Foundation
import SwiftUI

struct DownloadRequest: Identifiable {
    let id = UUID()
    let items: [FolderEntry]
}

final class DownloadControl: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    private var count = 0
    private var bytes: Int64 = 0
    func cancel() { lock.lock(); cancelled = true; lock.unlock() }
    func check() throws {
        lock.lock(); let value = cancelled; lock.unlock()
        if value { throw CancellationError() }
    }
    func finished() { lock.lock(); count += 1; lock.unlock() }
    func add(_ n: Int) { lock.lock(); bytes += Int64(n); lock.unlock() }
    func snapshot() -> (Int, Int64) { lock.lock(); defer { lock.unlock() }; return (count, bytes) }
}

enum DownloadFiles {
    static func copy(_ source: URL, to target: URL, control: DownloadControl) throws {
        try control.check()
        let values = try source.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey])
        guard values.isSymbolicLink != true else { throw FolderError.invalidPath }
        let fm = FileManager.default
        if values.isDirectory == true {
            try fm.createDirectory(at: target, withIntermediateDirectories: false)
            for child in try fm.contentsOfDirectory(at: source, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) {
                try copy(child, to: target.appendingPathComponent(child.lastPathComponent), control: control)
            }
        } else {
            guard values.isRegularFile == true else { throw FolderError.invalidPath }
            guard fm.createFile(atPath: target.path, contents: nil) else { throw FolderError.noResult }
            let input = try FileHandle(forReadingFrom: source)
            defer { try? input.close() }
            let output = try FileHandle(forWritingTo: target)
            defer { try? output.close() }
            while true {
                try control.check()
                guard let data = try input.read(upToCount: 1024 * 1024), !data.isEmpty else { break }
                try output.write(contentsOf: data)
                control.add(data.count)
            }
            try output.synchronize()
        }
    }
}

@MainActor
struct DownloadScreen: View {
    @ObservedObject var store: FolderStore
    let items: [FolderEntry]
    @Environment(\.dismiss) private var dismiss
    @State private var rootID = ""
    @State private var access: FolderAccess?
    @State private var relative = ""
    @State private var folders: [FolderEntry] = []
    @State private var loading = false
    @State private var working = false
    @State private var message = ""
    @State private var control = DownloadControl()
    @State private var generation = UUID()
    @State private var confirm = false
    var body: some View {
        NavigationStack {
            List {
                Section("コピー先ルート") {
                    ForEach(store.registeredRoots.filter { $0.id != store.rootIdentity }) { item in
                        Button {
                            rootID = item.id
                            access = nil
                            relative = ""
                            load()
                        } label: {
                            HStack {
                                Text(item.name)
                                Spacer()
                                if rootID == item.id { Image(systemName: "checkmark") }
                            }
                        }.disabled(working)
                    }
                    Text("オフラインで読むにはiPhone内のルートを選択してください。").font(.caption)
                }
                if !rootID.isEmpty {
                    Section("保存先フォルダ") {
                        Text(relative.isEmpty ? "ルート" : relative)
                        if !relative.isEmpty {
                            Button("上のフォルダ") {
                                relative = relative.components(separatedBy: "/").dropLast().joined(separator: "/")
                                load()
                            }.disabled(working)
                        }
                        ForEach(folders) { folder in
                            Button {
                                relative = relative.isEmpty ? folder.name : relative + "/" + folder.name
                                load()
                            } label: { Label(folder.name, systemImage: "folder") }.disabled(working || loading)
                        }
                        if loading { ProgressView("読み込み中") }
                    }
                }
                Section("保存") {
                    Text("\(items.count)件・原本は削除しません。同名項目は上書きしません。")
                    Button("ここにダウンロード") { confirm = true }
                        .disabled(access == nil || loading || working || store.isBusy)
                    if working {
                        TimelineView(.periodic(from: .now, by: 0.5)) { _ in
                            let progress = control.snapshot()
                            VStack(alignment: .leading) {
                                ProgressView()
                                Text("\(progress.0)件完了・" + ByteCountFormatter.string(fromByteCount: progress.1, countStyle: .file))
                            }
                        }
                        Button("中止", role: .destructive) { control.cancel() }
                    }
                    if !message.isEmpty { Text(message).font(.caption) }
                }
            }
            .navigationTitle("ダウンロード・コピー")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("閉じる") { generation = UUID(); dismiss() }.disabled(working) } }
            .interactiveDismissDisabled(working)
            .confirmationDialog("選択先にコピーしますか？", isPresented: $confirm, titleVisibility: .visible) {
                Button("コピー開始") { start() }
                Button("キャンセル", role: .cancel) {}
            }
        }
    }
    private func load() {
        let token = UUID()
        generation = token
        let id = rootID, path = relative
        let existing = access
        loading = true
        folders = []
        message = ""
        Task {
            do {
                let resolved: FolderAccess
                if let existing { resolved = existing }
                else { resolved = try await store.downloadDestination(id) }
                let listed = try await store.downloadFolders(resolved, relative: path)
                guard generation == token else { return }
                access = resolved
                folders = listed
                loading = false
            } catch {
                guard generation == token else { return }
                access = nil
                loading = false
                message = error.localizedDescription
            }
        }
        Task {
            try? await Task.sleep(nanoseconds: 15_000_000_000)
            guard generation == token, loading else { return }
            generation = UUID()
            loading = false
            access = nil
            message = "接続が応答しません。保存先を選択し直してください。"
        }
    }
    private func start() {
        guard let access, !working else { return }
        control = DownloadControl()
        working = true
        message = ""
        Task {
            do {
                let count = try await store.download(items, destination: access, destinationID: rootID, relative: relative, control: control)
                message = "\(count)件の保存が完了しました。"
            } catch { message = error.localizedDescription }
            working = false
        }
    }
}
