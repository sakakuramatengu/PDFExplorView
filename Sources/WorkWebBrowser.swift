import SwiftUI
import WebKit

struct WorkWebBrowser: View {
    let startURL: URL
    let onImport: (String, String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var web = WKWebView(frame: .zero, configuration: WKWebViewConfiguration())
    @State private var confirm = false
    @State private var message = ""
    var body: some View {
        NavigationStack {
            VStack(spacing: 8) {
                WorkWebView(web: web, startURL: startURL)
                HStack {
                    Button { web.goBack() } label: { Image(systemName: "chevron.left") }
                    Spacer()
                    Button { web.reload() } label: { Image(systemName: "arrow.clockwise") }
                    Spacer()
                    Button { web.goForward() } label: { Image(systemName: "chevron.right") }
                }.padding(.horizontal)
                if !message.isEmpty { Text(message).font(.caption) }
                Button("このページから作品情報を取得する") { confirm = true }
                    .buttonStyle(.borderedProminent).padding(.bottom, 8)
            }
            .navigationTitle("作品情報検索").navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("閉じる") { dismiss() } }
            .confirmationDialog("作品概要を取り込みますか？", isPresented: $confirm, titleVisibility: .visible) {
                Button("選択した文章を取り込む") {
                    web.evaluateJavaScript("window.getSelection().toString()") { result, _ in
                        let excerpt = (result as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                        onImport(web.url?.absoluteString ?? "", String(excerpt.prefix(5000)))
                    }
                }
                Button("コピーした文章を貼り付ける") { onImport(web.url?.absoluteString ?? "", "") }
                Button("キャンセル", role: .cancel) {}
            } message: {
                Text("サイトの利用条件に従い、利用可能なあらすじだけを選択してください。ページ全体の自動収集は行いません。選択できない場合はコピーして次の画面で貼り付けます。")
            }
        }
    }
}
private struct WorkWebView: UIViewRepresentable {
    let web: WKWebView
    let startURL: URL
    func makeUIView(context: Context) -> WKWebView {
        web.navigationDelegate = context.coordinator
        web.uiDelegate = context.coordinator
        web.load(URLRequest(url: startURL))
        return web
    }
    func updateUIView(_ uiView: WKWebView, context: Context) {}
    func makeCoordinator() -> Coordinator { Coordinator() }
    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            let scheme = navigationAction.request.url?.scheme?.lowercased()
            decisionHandler(scheme == "https" || scheme == "http" ? .allow : .cancel)
        }
        func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
            if navigationAction.targetFrame == nil, navigationAction.request.url?.scheme == "https" { webView.load(navigationAction.request) }
            return nil
        }
    }
}
