import SwiftUI
import WebKit

struct WorkWebBrowser: View {
    let startURL: URL
    let onImport: (String, String, Bool) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var web = WKWebView(frame: .zero, configuration: WKWebViewConfiguration())
    @State private var message = ""
    @State private var loading = true
    @State private var currentURL: URL?
    private var canImportPage: Bool {
        guard let url = currentURL, url.scheme == "https", let host = url.host else { return false }
        return ["ja.wikipedia.org", "en.wikipedia.org"].contains(host) && url.path.hasPrefix("/wiki/") && !url.path.contains(":")
    }
    private var isGoogleSearch: Bool {
        guard let url = currentURL, url.scheme == "https", let host = url.host?.lowercased() else { return false }
        return ["www.google.com", "google.com", "www.google.co.jp", "google.co.jp"].contains(host) && url.path == "/search"
    }
    private func selectOverview(automatic: Bool = false) {
        guard isGoogleSearch, !loading, let url = currentURL, web.url == url else { return }
        // Local selection only. No network requests, hidden text, or automatic import.
        let script = #"""
        (() => {
          const sel = window.getSelection();
          if (!sel) return false;
          if (!sel.isCollapsed) return true;
          const visible = e => {
            const s = getComputedStyle(e);
            return e.getClientRects().length > 0 && s.visibility === 'visible' &&
              s.display !== 'none' && s.userSelect !== 'none' && !e.closest('[hidden],[aria-hidden="true"]');
          };
          const label = /^(AI による概要|AIによる概要|AI Overview|AI Overviews)$/i;
          const headings = Array.from(document.querySelectorAll('h1,h2,h3,[role="heading"],span,div'))
            .filter(e => e.childElementCount <= 2 && visible(e) && label.test(e.innerText.trim()));
          for (const heading of headings) {
            let node = heading.parentElement;
            for (let depth = 0; node && depth < 7; depth++, node = node.parentElement) {
              if (node.matches('body,main,[role="main"],#search,#rso')) break;
              if (!visible(node)) continue;
              const text = node.innerText.trim();
              if (text.length < 100 || text.length > 5000) continue;
              if (/関連する質問|他の人はこちらも検索|People also ask|Related searches/.test(text)) break;
              if (node.querySelectorAll('h3').length > 1) break;
              const range = document.createRange();
              range.selectNodeContents(node);
              sel.removeAllRanges();
              sel.addRange(range);
              return !sel.isCollapsed;
            }
          }
          return false;
        })()
        """#
        web.evaluateJavaScript(script) { result, error in
            guard web.url == url else { return }
            if error == nil, (result as? Bool) == true {
                message = "概要を選択しました。範囲を確認して取り込んでください。"
            } else if !automatic {
                message = "概要を選択できませんでした。表示後に再試行するか、手動で選択してください。"
            }
        }
    }
    private func importSelection() {
        web.evaluateJavaScript("window.getSelection().toString()") { result, _ in
            let excerpt = (result as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !excerpt.isEmpty else { message = "概要の文章を長押しして範囲を選択するか、コピー後にクリップボードのボタンを押してください。"; return }
            onImport(web.url?.absoluteString ?? startURL.absoluteString, String(excerpt.prefix(5000)), true)
        }
    }
    private func importPage() {
        guard canImportPage, let url = currentURL, web.url == url else { return }
        let script = """
        (() => {
          const root = document.querySelector('.mw-parser-output');
          if (!root) return '';
          const heading = Array.from(root.querySelectorAll('h2')).find(h => /あらすじ|ストーリー|物語|^Plot$|^Synopsis$/i.test(h.innerText));
          let p = [];
          if (heading) {
            for (let n = (heading.closest('.mw-heading') || heading).nextElementSibling; n; n = n.nextElementSibling) {
              if (n.matches('h2,.mw-heading2')) break;
              if (n.matches('p')) p.push(n.innerText);
              else if (n.matches('div,section')) p.push(...Array.from(n.querySelectorAll('p')).map(x=>x.innerText));
            }
          }
          if (!p.length) p = Array.from(root.querySelectorAll('p')).slice(0,12).map(x=>x.innerText);
          return (document.title + '\\n' + p.join('\\n')).slice(0,5000);
        })()
        """
        web.evaluateJavaScript(script) { result, error in
            guard error == nil, web.url == url, let body = result as? String, body.count >= 120 else { message = "十分な本文を取得できません。"; return }
            onImport(url.absoluteString, body, false)
        }
    }
    var body: some View {
        NavigationStack {
            VStack(spacing: 2) {
                WorkWebView(web: web, startURL: startURL, loading: $loading, message: $message, currentURL: $currentURL)
                if loading { ProgressView("読み込み中") }
                HStack {
                    Button { web.goBack() } label: { Image(systemName: "chevron.left") }
                    Button { web.reload() } label: { Image(systemName: "arrow.clockwise") }
                    Button { web.goForward() } label: { Image(systemName: "chevron.right") }
                    Spacer()
                    if let url = currentURL { Link(destination: url) { Image(systemName: "safari") } }
                    Button { onImport(web.url?.absoluteString ?? startURL.absoluteString, "", true) } label: {
                        Image(systemName: "doc.on.clipboard")
                    }.accessibilityLabel("コピーした文章を貼り付ける")
                }.padding(.horizontal)
                if !message.isEmpty { Text(message).font(.caption) }
                HStack {
                    if isGoogleSearch {
                        Button("概要を選択") { selectOverview() }.buttonStyle(.bordered).disabled(loading)
                    }
                    Button("選択した文章を取り込む") { importSelection() }.buttonStyle(.borderedProminent).disabled(loading)
                }
                if canImportPage { Button("このページの概要を取り込む") { importPage() }.buttonStyle(.borderedProminent).disabled(loading); Text("Wikipedia / CC BY-SA 4.0・抜粋").font(.caption2) }
            }
            .onChange(of: currentURL) { _ in
                if isGoogleSearch { selectOverview(automatic: true) }
            }
            .navigationTitle("作品情報検索").navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("閉じる") { dismiss() } }

        }
    }
}
private struct WorkWebView: UIViewRepresentable {
    let web: WKWebView
    let startURL: URL
    @Binding var loading: Bool
    @Binding var message: String
    @Binding var currentURL: URL?
    func makeUIView(context: Context) -> WKWebView {
        web.navigationDelegate = context.coordinator
        web.uiDelegate = context.coordinator
        web.load(URLRequest(url: startURL))
        return web
    }
    func updateUIView(_ uiView: WKWebView, context: Context) {}
    func makeCoordinator() -> Coordinator { Coordinator(self) }
    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
        var parent: WorkWebView
        init(_ parent: WorkWebView) { self.parent = parent }
        func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) { parent.loading = true; parent.message = ""; parent.currentURL = nil }
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { parent.loading = false; parent.currentURL = webView.url }
        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { parent.loading = false; parent.message = error.localizedDescription }
        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { parent.loading = false; parent.message = error.localizedDescription }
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
