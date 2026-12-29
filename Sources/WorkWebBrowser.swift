import SwiftUI
import WebKit
import PhotosUI
import Vision
import UIKit

struct WorkWebBrowser: View {
    let startURL: URL
    let onImport: (String, String, Bool) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var web = WKWebView(frame: .zero, configuration: WKWebViewConfiguration())
    @State private var confirm = false
    @State private var message = ""
    @State private var loading = true
    @State private var screenshot: PhotosPickerItem?
    @State private var readingScreenshot = false
    private func importScreenshot(_ item: PhotosPickerItem) {
        readingScreenshot = true
        Task { @MainActor in
            defer { readingScreenshot = false; screenshot = nil }
            do {
                guard let data = try await item.loadTransferable(type: Data.self), let image = UIImage(data: data), let cg = image.cgImage else { message = "画像を読み込めません。"; return }
                let request = VNRecognizeTextRequest()
                request.recognitionLevel = .accurate
                request.recognitionLanguages = ["ja-JP", "en-US"]
                try VNImageRequestHandler(cgImage: cg, options: [:]).perform([request])
                let body = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
                guard body.count >= 30 else { message = "画像から十分な文章を認識できません。"; return }
                onImport(web.url?.absoluteString ?? startURL.absoluteString, String(body.prefix(5000)), false)
            } catch { message = "画像認識失敗: " + error.localizedDescription }
        }
    }
    private var isGoogle: Bool { (web.url ?? startURL).host?.lowercased().contains("google.") ?? false }
    private func importSelection() {
        web.evaluateJavaScript("window.getSelection().toString()") { result, _ in
            let excerpt = (result as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !excerpt.isEmpty else { message = "あらすじを長押しして選択してください。"; return }
            onImport(web.url?.absoluteString ?? startURL.absoluteString, String(excerpt.prefix(5000)), true)
        }
    }
    var body: some View {
        NavigationStack {
            VStack(spacing: 8) {
                WorkWebView(web: web, startURL: startURL, loading: $loading, message: $message)
                if loading { ProgressView("読み込み中") }
                if let url = web.url { Link("Safariで開く", destination: url).font(.caption) }
                HStack {
                    Button { web.goBack() } label: { Image(systemName: "chevron.left") }
                    Spacer()
                    Button { web.reload() } label: { Image(systemName: "arrow.clockwise") }
                    Spacer()
                    Button { web.goForward() } label: { Image(systemName: "chevron.right") }
                }.padding(.horizontal)
                if !message.isEmpty { Text(message).font(.caption) }
                Text("利用条件で許可された文章のみ取り込んでください。").font(.caption2)
                if isGoogle {
                    PhotosPicker(selection: $screenshot, matching: .images) { Text("スクリーンショットから分析する") }.buttonStyle(.borderedProminent).disabled(readingScreenshot)
                    Text("概要を表示してスクリーンショットを撮影し、画像を選択します。文字認識は端末内で実行します。").font(.caption2)
                    if readingScreenshot { ProgressView("画像認識中") }
                }
                Button("選択した文章で分析する") { importSelection() }.buttonStyle(.borderedProminent)
                Button("コピーした文章を貼り付ける") { onImport(web.url?.absoluteString ?? startURL.absoluteString, "", true) }.buttonStyle(.bordered)
                if !isGoogle { Button("表示ページからあらすじを抽出する") { confirm = true }.padding(.bottom, 8) }
            }
            .onChange(of: screenshot) { item in if let item { importScreenshot(item) } }
            .navigationTitle("作品情報検索").navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("閉じる") { dismiss() } }
            .confirmationDialog("作品概要を取り込みますか？", isPresented: $confirm, titleVisibility: .visible) {
                if !((web.url ?? startURL).host?.lowercased().contains("google.") ?? false) {
                Button("表示ページからあらすじを抽出する") {
                    let script = """
                    (() => {
                      const node = document.querySelector('main, article, [role=main]') || document.body;
                      if (!node) return document.title;
                      const copy = node.cloneNode(true);
                      copy.querySelectorAll('nav,header,footer,aside,script,style,form,[role=navigation],[hidden],[aria-hidden=true]').forEach(n => n.remove());
                      return (document.title + '\\n' + (copy.textContent || '')).slice(0, 6500);
                    })()
                    """
                    web.evaluateJavaScript(script) { result, error in
                        guard error == nil, let body = result as? String, !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                            message = "本文を取得できません。選択またはコピーをお試しください。"; return
                        }
                        onImport(web.url?.absoluteString ?? startURL.absoluteString, body, false)
                    }
                }
                }
                Button("選択した文章を取り込む") {
                    web.evaluateJavaScript("window.getSelection().toString()") { result, _ in
                        let excerpt = (result as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                        onImport(web.url?.absoluteString ?? startURL.absoluteString, String(excerpt.prefix(5000)), true)
                    }
                }
                Button("コピーした文章を貼り付ける") { onImport(web.url?.absoluteString ?? startURL.absoluteString, "", true) }
                Button("キャンセル", role: .cancel) {}
            } message: {
                Text("利用条件で許可されているページのみ取り込んでください。表示中の本文を端末内で分析します。閲覧制限の回避や一括収集は行いません。")
            }
        }
    }
}
private struct WorkWebView: UIViewRepresentable {
    let web: WKWebView
    let startURL: URL
    @Binding var loading: Bool
    @Binding var message: String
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
        func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) { parent.loading = true; parent.message = "" }
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { parent.loading = false }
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
