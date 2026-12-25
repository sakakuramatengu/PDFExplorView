import SwiftUI

enum PageProgress {
    static func percent(position: Int, total: Int) -> Int {
        guard total > 0 else { return 0 }
        return Int((Double(min(max(0, position), total)) / Double(total) * 100).rounded(.down))
    }
    static func percent(_ record: ReadingRecord) -> Int {
        if record.status == .read { return 100 }
        if record.status == .unread { return 0 }
        return percent(position: record.pageIndex + 1, total: record.pageCount)
    }
}

@MainActor
struct PageNavigationScreen: View {
    let current: Int
    let total: Int
    let previous: Int?
    let onJump: (Int) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var pageText = ""

    private var validPage: Int? {
        guard let value = Int(pageText.trimmingCharacters(in: .whitespacesAndNewlines)), value >= 1, value <= total else { return nil }
        return value
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("現在の位置") {
                    LabeledContent("ページ", value: "\(current + 1) / \(total)")
                    LabeledContent("進捗", value: "\(PageProgress.percent(position: current + 1, total: total))%")
                    ProgressView(value: Double(current + 1), total: Double(max(1, total)))
                    LabeledContent("残りページ", value: String(max(0, total - current - 1)))
                }
                Section("ページ番号を指定") {
                    TextField("1〜\(total)", text: $pageText).keyboardType(.numberPad)
                    if validPage == nil { Text("1〜\(total)の整数を入力してください。").font(.caption).foregroundStyle(.secondary) }
                    Button("指定ページへ移動") { if let page = validPage { go(page - 1) } }.disabled(validPage == nil)
                }
                Section("すばやく移動") {
                    Button("最初のページ") { go(0) }
                    ForEach([25, 50, 75], id: \.self) { percent in
                        let index = max(0, min(total - 1, Int((Double(total) * Double(percent) / 100).rounded(.up)) - 1))
                        Button { go(index) } label: {
                            LabeledContent("\(percent)%", value: "\(index + 1)ページ")
                        }
                    }
                    Button("最終ページ") { go(total - 1) }
                    if let previous, previous != current {
                        Button { go(previous) } label: {
                            LabeledContent("移動前のページに戻る", value: "\(previous + 1)ページ")
                        }
                    }
                }
                Section {
                    Text("進捗は現在のページ位置を示します。ページ移動だけで途中のページをすべて閲覧した扱いにはしません。").font(.caption).foregroundStyle(.secondary)
                }
            }
            .navigationTitle("ページ移動")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("閉じる") { dismiss() } } }
            .onAppear { pageText = String(current + 1) }
        }
    }
    private func go(_ index: Int) {
        guard index >= 0, index < total else { return }
        dismiss()
        onJump(index)
    }
}
