import SwiftUI

@MainActor
struct ReadingStatsScreen: View {
    @ObservedObject var store: FolderStore
    let initialFolder: FolderEntry?
    let openFolder: (FolderEntry) -> Void
    @State private var scope = ""
    @State private var sort = "name"
    @State private var initialized = false
    @State private var batch: BatchMark?
    private struct BatchMark: Identifiable {
        let id = UUID()
        let entry: FolderEntry
        let state: ReadStatus
    }

    private var name: String {
        scope.isEmpty ? (store.rootName ?? "ルート") : (scope.components(separatedBy: "/").last ?? scope)
    }

    var body: some View {
        let totals = store.totalsByFolder()
        let current = totals[scope] ?? ReadingTotals()
        Form {
            Section("集計対象") {
                LabeledContent("フォルダ", value: name)
                if !scope.isEmpty {
                    Text(scope).font(.caption).foregroundStyle(.secondary)
                    Button { scope = scope.components(separatedBy: "/").dropLast().joined(separator: "/") } label: {
                        Label("上のフォルダへ", systemImage: "chevron.up")
                    }
                    Button("ルート全体を表示") { scope = "" }
                }
            }
            if store.inventoryBusy && store.inventory == nil {
                Section { HStack { ProgressView(); Text("PDFを集計しています…") } }
            } else if store.inventory == nil {
                Section {
                    Text(store.inventoryError ?? "集計データがありません。").foregroundStyle(.secondary)
                    Button("集計する") { store.refreshInventory() }.disabled(store.rootName == nil || store.inventoryBusy)
                }
            } else {
                if !scope.isEmpty && totals[scope] == nil && !store.inventoryBusy {
                    Section { Text("集計対象のフォルダが見つかりません。上のフォルダへ戻るか再集計してください。").foregroundStyle(.orange) }
                }
                Section("PDF閲覧状況") {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("総PDF数").font(.caption).foregroundStyle(.secondary)
                        HStack(alignment: .firstTextBaseline) {
                            Text(current.total.formatted()).font(.system(size: 34, weight: .bold, design: .rounded))
                            Text("冊").foregroundStyle(.secondary)
                        }
                        summaryBar(current)
                        statRow("既読", current.read, total: current.total, color: .green)
                        statRow("閲覧中", current.reading, total: current.total, color: .accentColor)
                        statRow("未読", current.unread, total: current.total, color: .gray)
                        Divider()
                        HStack {
                            Text("読破率")
                            Spacer()
                            Text(current.rate.formatted(.percent.precision(.fractionLength(1))))
                                .font(.title2.bold()).foregroundStyle(.green).monospacedDigit()
                        }
                    }.padding(.vertical, 5)
                }
                Section("フォルダ別集計") {
                    Picker("並び順", selection: $sort) {
                        Text("名前順").tag("name")
                        Text("総冊数順").tag("total")
                        Text("未読数順").tag("unread")
                        Text("既読数順").tag("read")
                        Text("読破率順").tag("rate")
                    }
                    let folders = sortedFolders(totals)
                    if folders.isEmpty { Text("サブフォルダなし").foregroundStyle(.secondary) }
                    ForEach(folders, id: \.id) { folder in
                        if let path = store.relativePath(for: folder) {
                            let child = totals[path] ?? ReadingTotals()
                            HStack(spacing: 12) {
                            Button { openFolder(folder) } label: {
                                VStack(alignment: .leading, spacing: 5) {
                                    HStack(spacing: 8) {
                                        Image(systemName: "folder").foregroundStyle(Color.accentColor)
                                        Text(folder.name).lineLimit(1).foregroundStyle(Color.primary)
                                        Spacer(minLength: 4)
                                        Text("\(child.read)/\(child.total)冊")
                                            .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                                        Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.secondary)
                                    }
                                    summaryBar(child)
                                    Text("未読 \(child.unread) ・ 閲覧中 \(child.reading)")
                                        .font(.caption2).foregroundStyle(.secondary)
                                }.padding(.vertical, 3)
                            }.buttonStyle(.plain)
                            Menu {
                                Button("配下のPDFをすべて既読にする") { batch = BatchMark(entry: folder, state: .read) }
                                Button("配下のPDFをすべて未読にする") { batch = BatchMark(entry: folder, state: .unread) }
                            } label: {
                                Image(systemName: "ellipsis.circle").font(.title3).frame(width: 44, height: 44)
                            }.buttonStyle(.borderless).disabled(store.isBusy)
                            }
                        }
                    }
                }
                Section {
                    if let data = store.inventory {
                        if data.incomplete { Text("一部のフォルダを読み取れなかったため、表示された冊数は暫定値です。").foregroundStyle(.orange) }
                        Text("最終集計：\(data.scannedAt.formatted(.dateTime.month().day().hour().minute().second()))")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    if let error = store.inventoryError { Text("再集計失敗：\(error)").font(.footnote).foregroundStyle(.orange) }
                    Text("サブフォルダを含めて集計します。閲覧情報がないPDFは未読として数えます。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
        }
        .alert(item: $batch) { request in
            Alert(title: Text("配下のPDFをすべて" + request.state.title + "にする"),
                  message: Text("「" + request.entry.name + "」フォルダ配下のすべてのPDFを" + request.state.title + "にします。PDFファイル自体は変更されません。"),
                  primaryButton: .destructive(Text(request.state.title + "にする")) { store.markFolder(request.entry, as: request.state) },
                  secondaryButton: .cancel(Text("キャンセル")))
        }
        .navigationTitle("閲覧状況集計")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button { store.refreshInventory() } label: {
                    if store.inventoryBusy { ProgressView() }
                    else { Image(systemName: "arrow.clockwise") }
                }.disabled(store.inventoryBusy || store.rootName == nil).accessibilityLabel("再集計")
            }
        }
        .onAppear {
            if !initialized {
                if let initialFolder { scope = store.relativePath(for: initialFolder) ?? "" }
                initialized = true
            }
            store.refreshInventory()
        }
    }

    private func sortedFolders(_ totals: [String: ReadingTotals]) -> [FolderEntry] {
        store.statsChildren(of: scope).sorted { a, b in
            let x = totals[store.relativePath(for: a) ?? ""] ?? ReadingTotals()
            let y = totals[store.relativePath(for: b) ?? ""] ?? ReadingTotals()
            switch sort {
            case "total": if x.total != y.total { return x.total > y.total }
            case "unread": if x.unread != y.unread { return x.unread > y.unread }
            case "read": if x.read != y.read { return x.read > y.read }
            case "rate": if x.rate != y.rate { return x.rate > y.rate }
            default: break
            }
            let order = a.name.localizedStandardCompare(b.name)
            return order == .orderedSame ? a.url.absoluteString < b.url.absoluteString : order == .orderedAscending
        }
    }

    private func summaryBar(_ totals: ReadingTotals) -> some View {
        GeometryReader { geometry in
            let full = CGFloat(max(1, totals.total))
            HStack(spacing: 0) {
                Rectangle().fill(Color.green).frame(width: geometry.size.width * CGFloat(totals.read) / full)
                Rectangle().fill(Color.accentColor).frame(width: geometry.size.width * CGFloat(totals.reading) / full)
                Spacer(minLength: 0)
            }.background(Color.gray.opacity(0.16)).clipShape(Capsule())
        }.frame(height: 8).accessibilityHidden(true)
    }

    private func statRow(_ label: String, _ value: Int, total: Int, color: Color) -> some View {
        HStack {
            Circle().fill(color).frame(width: 9, height: 9)
            Text(label)
            Spacer()
            Text("\(value.formatted())冊").fontWeight(.semibold).monospacedDigit()
            Text((total == 0 ? 0 : Double(value) / Double(total)).formatted(.percent.precision(.fractionLength(1))))
                .font(.caption.monospacedDigit()).foregroundStyle(.secondary).frame(width: 65, alignment: .trailing)
        }
    }
}
