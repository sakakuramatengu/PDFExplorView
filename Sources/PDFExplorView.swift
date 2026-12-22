import SwiftUI

@main
struct PDFExplorViewApp: App {
    var body: some Scene { WindowGroup { ContentView() } }
}

struct ContentView: View {
    @AppStorage("testCounter") private var counter = 0
    @AppStorage("testToggle") private var enabled = false
    var body: some View {
        NavigationStack {
            Form {
                Section("アプリ情報") {
                    LabeledContent("アプリ名", value: "PDFExplorView")
                    LabeledContent("バージョン", value: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.2")
                    Label("起動成功", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                }
                Section("設定保存テスト") {
                    Toggle("テスト設定", isOn: $enabled)
                    LabeledContent("カウンター", value: String(counter))
                    Button("カウンターを増やす") { counter += 1 }
                    Button("カウンターを減らす") { if counter > 0 { counter -= 1 } }
                    Button("リセット", role: .destructive) { counter = 0; enabled = false }
                }
                Section { Text("アプリを完全終了して再起動し、設定とカウンターが保持されるか確認してください。PDF閲覧機能は未実装です。").font(.footnote) }
            }.navigationTitle("PDFExplorView")
        }
    }
}
