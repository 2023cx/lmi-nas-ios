import SwiftUI
import WebKit

/// 链接下载：把 8086 的解析页装进 WKWebView（内核来自 link-downloader）。
/// 页面自己会带上 `?t=` 自动登录，所以这里只管地址和关闭按钮。
///
/// 另外还负责一件事：有些站（Cloudflare）要求先过一个「人机验证」。服务端跑不了 JS，
/// 就用这里的系统 WebView 打开一次，人过完验证，把 Cookie 交给服务端存住（`/api/clearance`），
/// 之后解析 / 下载都带着它。
struct ParseView: View {
    @EnvironmentObject var app: AppState
    @Environment(\.dismiss) private var dismiss

    @State private var loading = true
    @StateObject private var verify = VerifyCoordinator()

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "arrow.down.circle")
                    .font(.system(size: 15))
                    .foregroundColor(Color.palBlue)
                Text("链接下载")
                    .font(.system(size: 15, weight: .semibold))
                Spacer()
                Button("关闭") { dismiss() }
                    .font(.system(size: 14))
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)

            Divider()

            if let url = pageURL {
                ZStack {
                    ParseWeb(url: url, loading: $loading, verify: verify)
                    if loading {
                        // 首次要连 NAS 取页面，白屏那一两秒容易被当成「没点进去」
                        VStack(spacing: 10) {
                            ProgressView().tint(Color.palBlue)
                            Text("正在打开…")
                                .font(.system(size: 11.5))
                                .foregroundColor(Color.palMuted)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(Color.palBg)
                    }
                }
            } else {
                VStack(spacing: 8) {
                    Text("还没连上服务器")
                        .font(.system(size: 14))
                    Text("回到设置里重新连接一次即可")
                        .font(.system(size: 12))
                        .foregroundColor(Color.palMuted)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(Color.palBg.ignoresSafeArea())
        .sheet(item: $verify.target) { t in
            VerifySheet(target: t) { ok, msg in verify.finish(ok: ok, msg: msg) }
                .environmentObject(app)
        }
    }

    private var pageURL: URL? {
        guard let s = app.server, !s.host.isEmpty else { return nil }
        var c = URLComponents()
        c.scheme = "http"
        c.host = s.host
        c.port = s.linkPort
        c.queryItems = [URLQueryItem(name: "t", value: s.token)]
        return c.url
    }
}

// MARK: - 网页 ↔ 原生

struct VerifyTarget: Identifiable {
    let id = UUID()
    let url: String
    let ua: String
    let host: String
}

/// 收网页里 `window.webkit.messageHandlers.lmi.postMessage({action:'verify', url, ua, host})`
final class VerifyCoordinator: NSObject, ObservableObject, WKScriptMessageHandler {
    @Published var target: VerifyTarget?
    weak var web: WKWebView?

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let d = message.body as? [String: Any],
              (d["action"] as? String) == "verify",
              let url = d["url"] as? String, !url.isEmpty else { return }
        let t = VerifyTarget(url: url, ua: d["ua"] as? String ?? "", host: d["host"] as? String ?? "")
        DispatchQueue.main.async { self.target = t }
    }

    /// 回网页：让它自己重新解析（页面里那个 palVerifyDone 就是干这个的）
    func finish(ok: Bool, msg: String) {
        let safe = msg
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "'", with: "\\'")
            .replacingOccurrences(of: "\n", with: " ")
        let js = "window.palVerifyDone && window.palVerifyDone(\(ok ? "true" : "false"), '\(safe)')"
        web?.evaluateJavaScript(js)
        target = nil
    }
}

private struct ParseWeb: UIViewRepresentable {
    let url: URL
    @Binding var loading: Bool
    let verify: VerifyCoordinator

    func makeUIView(context: Context) -> WKWebView {
        let cfg = WKWebViewConfiguration()
        cfg.allowsInlineMediaPlayback = true
        cfg.userContentController.add(verify, name: "lmi")
        let w = WKWebView(frame: .zero, configuration: cfg)
        w.isOpaque = false
        w.backgroundColor = .clear
        w.scrollView.backgroundColor = .clear
        w.navigationDelegate = context.coordinator
        verify.web = w
        w.load(URLRequest(url: url))
        return w
    }

    func updateUIView(_ view: WKWebView, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(loading: $loading) }

    final class Coordinator: NSObject, WKNavigationDelegate {
        private let loading: Binding<Bool>

        init(loading: Binding<Bool>) {
            self.loading = loading
        }

        private func done() {
            DispatchQueue.main.async { self.loading.wrappedValue = false }
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            done()
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            done()
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            done()
        }
    }
}

// MARK: - 验证窗口

private struct VerifySheet: View {
    let target: VerifyTarget
    let onDone: (Bool, String) -> Void

    @EnvironmentObject var app: AppState
    @State private var ua = ""
    @State private var sent = false
    @State private var err = ""

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text(err.isEmpty ? "过完人机验证后自动继续" : err)
                    .font(.system(size: 12))
                    .foregroundColor(err.isEmpty ? Color.palMuted : Color.red)
                    .lineLimit(2)
                Spacer()
                Button("取消") { onDone(false, "已取消") }
                    .font(.system(size: 13))
                Button("完成") { handOver() }
                    .font(.system(size: 13, weight: .semibold))
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)

            Divider()

            VerifyWeb(url: target.url) { w in
                if ua.isEmpty {
                    ua = (w.value(forKey: "userAgent") as? String) ?? target.ua
                }
                // 挑战一过就会写 cf_clearance；但系统里可能留着上次失效的旧 Cookie，
                // 只看到 Cookie 就交会瞬间把还在验证的页面关掉。要等页面真的离开挑战页。
                self.waitChallenge(w)
            }
        }
        .background(Color.palBg.ignoresSafeArea())
    }

    private func waitChallenge(_ w: WKWebView, attempt: Int = 0) {
        guard !sent, attempt < 120 else { return }
        WKWebsiteDataStore.default().httpCookieStore.getAllCookies { list in
            let has = list.contains(where: { $0.name == "cf_clearance" })
            DispatchQueue.main.async {
                guard !sent else { return }
                if !has {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                        self.waitChallenge(w, attempt: attempt + 1)
                    }
                    return
                }
                let probe = "(function(){try{var t=(document.title||'').toLowerCase();var bt=['just a moment','请稍候','请稍等','checking your browser','attention required','请完成安全验证','验证您是人类'];for(var i=0;i<bt.length;i++){if(t.indexOf(bt[i])>=0)return 1;}if(document.querySelector('#challenge-form,#challenge-running,#challenge-stage,#cf-challenge-running,#cf-please-wait,#challenge-error-text'))return 1;var sc=document.scripts||[];for(var j=0;j<sc.length;j++){if((sc[j].src||'').indexOf('/cdn-cgi/challenge-platform/')>=0)return 1;}if((document.documentElement.innerHTML||'').indexOf('__cf_chl')>=0)return 1;return 0;}catch(e){return 1;}})()"
                w.evaluateJavaScript(probe) { result, _ in
                    let blocked = ((result as? NSNumber)?.intValue ?? 1) != 0
                    if blocked {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                            self.waitChallenge(w, attempt: attempt + 1)
                        }
                    } else {
                        self.handOver()
                    }
                }
            }
        }
    }

    private func handOver() {
        guard !sent, let server = app.server else { return }
        sent = true
        WKWebsiteDataStore.default().httpCookieStore.getAllCookies { list in
            let items: [[String: String]] = list.map { c in
                let dom = c.domain.isEmpty ? target.host : c.domain
                return ["name": c.name, "value": c.value, "domain": dom,
                        "path": c.path.isEmpty ? "/" : c.path]
            }
            if items.isEmpty {
                DispatchQueue.main.async {
                    sent = false
                    err = "还没拿到 Cookie：等网页真的打开了再点「完成」"
                }
                return
            }
            let useUa = ua.isEmpty ? target.ua : ua
            Task {
                do {
                    _ = try await PalAPI(server).saveClearance(host: target.host, ua: useUa, cookies: items)
                    await MainActor.run { onDone(true, "") }
                } catch {
                    await MainActor.run {
                        sent = false
                        err = "通行证没存上：\(error.localizedDescription)"
                    }
                }
            }
        }
    }
}

private struct VerifyWeb: UIViewRepresentable {
    let url: String
    let onLoaded: (WKWebView) -> Void

    func makeUIView(context: Context) -> WKWebView {
        let cfg = WKWebViewConfiguration()
        cfg.allowsInlineMediaPlayback = true
        let w = WKWebView(frame: .zero, configuration: cfg)
        w.navigationDelegate = context.coordinator
        if let u = URL(string: url) { w.load(URLRequest(url: u)) }
        return w
    }

    func updateUIView(_ view: WKWebView, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(onLoaded: onLoaded) }

    final class Coordinator: NSObject, WKNavigationDelegate {
        private let onLoaded: (WKWebView) -> Void

        init(onLoaded: @escaping (WKWebView) -> Void) {
            self.onLoaded = onLoaded
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            onLoaded(webView)
        }
    }
}
