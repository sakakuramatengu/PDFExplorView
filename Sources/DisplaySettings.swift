import UIKit
import SwiftUI

enum BrowserLayout: String, Codable, CaseIterable, Identifiable {
    case list, cover
    var id: String { rawValue }
    var title: String { self == .list ? "リスト" : "表紙一覧" }
}

enum BrowseSort: String, Codable, CaseIterable, Identifiable {
    case name, date, nameDesc, oldest, sizeLarge, sizeSmall
    var id: String { rawValue }
    var title: String {
        switch self {
        case .name: return "名前・昇順"
        case .nameDesc: return "名前・降順"
        case .date: return "最終閲覧日時・新しい順"
        case .oldest: return "最終閲覧日時・古い順"
        case .sizeLarge: return "容量・大きい順"
        case .sizeSmall: return "容量・小さい順"
        }
    }
}

enum ReaderMode: String, Codable, CaseIterable, Identifiable {
    case vertical, horizontal, spread
    var id: String { rawValue }
    var title: String {
        switch self {
        case .vertical: return "縦スクロール"
        case .horizontal: return "横ページ送り"
        case .spread: return "見開き"
        }
    }
}

struct DisplayValues: Codable {
    var layout: BrowserLayout = .list
    var columns = 4
    var compact = true
    var listThumbnails: Bool? = nil // missing in older releases = lightweight list
    var count = true
    var folderDate = true
    var fileDate = true
    var size = true
    var status = true
    var page = true
    var detail = true
    var scroll = true
    var sort: BrowseSort = .name
    var theme = "auto"
    var font = "normal"
    var readerMode: ReaderMode = .vertical
    var rightBinding = true
    var paperBlack = false
    var gap = "small"
}

@MainActor
final class DisplaySettings: ObservableObject {
    private let key = "pdfexplorview.display.v1"
    @Published var values: DisplayValues {
        didSet {
            if let data = try? JSONEncoder().encode(values) { UserDefaults.standard.set(data, forKey: key) }
        }
    }
    init() {
        if let data = UserDefaults.standard.data(forKey: "pdfexplorview.display.v1"),
           let saved = try? JSONDecoder().decode(DisplayValues.self, from: data) {
            values = saved
        } else { values = DisplayValues() }
    }
    var colorScheme: ColorScheme? {
        switch values.theme {
        case "light": return .light
        case "dark": return .dark
        default: return nil
        }
    }
}

@MainActor
struct SettingsScreen: View {
    @ObservedObject var store: FolderStore
    @ObservedObject var settings: DisplaySettings
    let chooseRoot: () -> Void
    let openFolder: (FolderEntry) -> Void
    let openPasswordFolder: (String, String) -> Void
    let isActive: Bool
    @AppStorage("pdfexplorview.restoreLastPDF.v1") private var resume = true
    @AppStorage("pdfexplorview.keepAwake.v1") private var keepAwake = false
    @AppStorage("pdfexplorview.autoRead.v1") private var autoRead = true
    @State private var passwordCount: Int?
    @State private var confirmPasswordRemoval = false
    @AppStorage("testCounter") private var counter = 0
    @AppStorage("testToggle") private var enabled = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack(spacing: 12) {
                        Image(systemName: "book.closed.fill").font(.title2)
                            .foregroundStyle(.white).frame(width: 48, height: 48)
                            .background(Color.accentColor, in: RoundedRectangle(cornerRadius: 12))
                        VStack(alignment: .leading, spacing: 3) {
                            Text("BookExView").font(.headline)
                            Text("Ver " + (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.3.2"))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                Section("基本設定") {
                    Button(action: chooseRoot) {
                        HStack {
                            Label("ルートフォルダ設定", systemImage: "folder")
                            Spacer()
                            Text(store.rootName ?? "未指定").foregroundStyle(.secondary).lineLimit(1)
                        }
                    }.disabled(store.isBusy)
                    NavigationLink("起動時の動作") {
                        Form {
                            Section("前回の状態を復元") {
                                Toggle("閲覧中に終了したPDFを復元", isOn: $resume)
                                Text("一覧で終了すると前回のタブとフォルダが開きます。復元OFFの場合も前回のフォルダが開きます。")
                                    .font(.footnote).foregroundStyle(.secondary)
                            }
                        }.navigationTitle("起動時の動作")
                    }
                    NavigationLink("外観設定") {
                        Form {
                            Picker("アプリの外観", selection: $settings.values.theme) {
                                Text("iPhoneに連動").tag("auto")
                                Text("ライト").tag("light")
                                Text("ダーク").tag("dark")
                            }
                            Picker("文字サイズ", selection: $settings.values.font) {
                                Text("小").tag("small")
                                Text("標準").tag("normal")
                                Text("大").tag("large")
                            }
                        }.navigationTitle("外観設定")
                    }
                }
                Section("表示・閲覧設定") {
                    NavigationLink("ファイル一覧設定") {
                        ListSettingsScreen(settings: settings)
                    }
                    NavigationLink("PDF閲覧設定") {
                        Form {
                            Section("閲覧方式") {
                                Picker("デフォルトの閲覧方式", selection: $settings.values.readerMode) {
                                    ForEach(ReaderMode.allCases) { Text($0.title).tag($0) }
                                }
                                Toggle("右綴じ", isOn: $settings.values.rightBinding)
                                Toggle("黒背景", isOn: $settings.values.paperBlack)
                                Picker("ページ間の余白", selection: $settings.values.gap) {
                                    Text("なし").tag("none")
                                    Text("小").tag("small")
                                    Text("標準").tag("normal")
                                }
                            }
                            Section("動作") {
                                Toggle("閲覧中のスリープ抑止", isOn: $keepAwake)
                                Toggle("最終ページで既読化", isOn: $autoRead)
                            }
                        }.navigationTitle("PDF閲覧設定")
                    }
                }
                Section("データ管理") {
                    NavigationLink("閲覧履歴管理・日別月別集計") { HistoryManagementScreen(store: store) }
                    NavigationLink("タグ管理") { TagEditor(store: store, path: nil) }
                    NavigationLink("CSV出力・キャッシュ管理") { CSVCacheScreen(store: store) }
                    NavigationLink("バックアップ・復元") {
                        BookBackupScreen(store: store, settings: settings)
                    }
                    NavigationLink("閲覧状況集計") {
                        ReadingStatsScreen(store: store, initialFolder: nil, openFolder: openFolder)
                    }.disabled(store.rootName == nil)
                    LabeledContent("お気に入り", value: "\(store.favorites.count)件")
                    LabeledContent("閲覧履歴", value: "\(store.viewedRecords.count)件")
                    Button("表紙・冊数キャッシュを更新") { store.reload() }.disabled(store.isBusy || store.rootName == nil)
                }
                Section("閲覧高速化") {
                    Text("閲覧方式は自動選択します。ZIP・CBZは対応する場合に直接読み込み、PDFは直接閲覧します。必要な圧縮書籍のみ一時保存し、閲覧終了時に削除します。画像は最大64MBを目安に保持し、次の3ページを優先度を抑えて先読みします。").font(.caption).foregroundStyle(.secondary)
                    Button("直近の閲覧計測結果をコピー") {
                        UIPasteboard.general.string = ReaderTiming.shared.report
                    }
                }
                Section("NAS・PC共有の高速化") {
                    Toggle("選択中ルートの軽量表示", isOn: Binding(get: { store.lightweightNAS }, set: { store.setLightweightNAS($0) }))
                        .disabled(store.rootIdentity == nil || store.isBusy)
                    Text("軽量表示ではフォルダ表紙と未取得の画像ページ数の自動取得を省略します。ファイル表紙は順次取得します。外部で移動・名称変更した書籍の全体追跡は下のボタンで実行できます。")
                        .font(.caption).foregroundStyle(.secondary)
                    LabeledContent("直近のフォルダ取得時間", value: store.lastListingMilliseconds.map { "\($0) ms" } ?? "未計測")
                    Button("外部変更を確認（全体追跡）") { store.refreshExternalChanges() }
                        .disabled(store.rootIdentity == nil || store.isBusy)
                }
                Section("パスワード管理") {
                    NavigationLink {
                        SavedPasswordsScreen(store: store, openFolder: openPasswordFolder, onCount: { passwordCount = $0 })
                    } label: {
                        LabeledContent("保存済みパスワード", value: passwordCount.map { "\($0)件" } ?? "取得できません")
                    }
                    Button("保存パスワードをすべて削除", role: .destructive) { confirmPasswordRemoval = true }
                        .disabled(passwordCount == 0 || store.isBusy)
                    Text("全ルートの保存パスワードが対象です。書籍・閲覧履歴・お気に入りは変更されません。").font(.caption).foregroundStyle(.secondary)
                }
                Section("その他") {
                    NavigationLink("動作確認設定") {
                        Form {
                            Toggle("テスト設定", isOn: $enabled)
                            LabeledContent("カウンター", value: String(counter))
                            Button("カウンターを増やす") { if counter < Int.max { counter += 1 } }
                            Button("カウンターを減らす") { if counter > 0 { counter -= 1 } }
                        }.navigationTitle("動作確認設定")
                    }
                }
            }
            .onAppear { passwordCount = BookPasswords.accounts()?.count }
            .onChange(of: isActive) { active in
                if active { passwordCount = BookPasswords.accounts()?.count }
            }
            .confirmationDialog("保存パスワードをすべて削除しますか？", isPresented: $confirmPasswordRemoval, titleVisibility: .visible) {
                Button("すべて削除", role: .destructive) {
                    let ok = BookPasswords.removeAll()
                    passwordCount = BookPasswords.accounts()?.count
                    if !ok { store.errorMessage = "保存パスワードを削除できませんでした。" }
                }
                Button("キャンセル", role: .cancel) {}
            }
            .navigationTitle("設定")
            .navigationBarTitleDisplayMode(.inline)
        }
    }
}

@MainActor
struct ListSettingsScreen: View {
    @ObservedObject var settings: DisplaySettings

    var body: some View {
        Form {
            Section("表示方式") {
                Picker("デフォルト表示", selection: $settings.values.layout) {
                    ForEach(BrowserLayout.allCases) { Text($0.title).tag($0) }
                }
                Picker("表紙一覧の列数", selection: $settings.values.columns) {
                    ForEach(3...6, id: \.self) { Text("\($0)列").tag($0) }
                }
                Toggle("コンパクト表示", isOn: $settings.values.compact)
                Toggle("リストでもPDF表紙を表示", isOn: Binding(
                    get: { settings.values.listThumbnails ?? false },
                    set: { settings.values.listThumbnails = $0 }
                ))
                Text("OFFは軽量表示です。表紙一覧では引き続き表紙を表示します。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Section("表示項目") {
                Toggle("冊数表示", isOn: $settings.values.count)
                Toggle("フォルダの最終閲覧日時表示", isOn: $settings.values.folderDate)
                Toggle("PDFの最終閲覧日時表示", isOn: $settings.values.fileDate)
                Toggle("ファイル容量表示", isOn: $settings.values.size)
                Toggle("既読・未読状態表示", isOn: $settings.values.status)
                Toggle("最終閲覧ページ／総ページ数表示", isOn: $settings.values.page)
                Toggle("スクロール位置の復元", isOn: $settings.values.scroll)
            }
        }
        .navigationTitle("ファイル一覧設定")
        .navigationBarTitleDisplayMode(.inline)
    }
}
