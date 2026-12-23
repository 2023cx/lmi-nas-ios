import SwiftUI
import CoreImage
import UIKit

// 影音库 / 网盘的配置流程，对齐服务端网页端（安卓端这两个页面就是直接加载网页）：
//   影音：媒体目录增删 → 扫描 → 批量刮削 → 刮削设置
//   网盘：填写应用凭证 → 设备码扫码登录 → 浏览下载
// 苹果端是原生页面，这里用同一组服务端接口把流程补成原生的。

// MARK: - 表单小件

/// 「标签 + 输入框」两行式字段
struct FieldRow: View {
    let title: String
    var hint: String = ""
    @Binding var text: String
    var secure = false
    var keyboard: UIKeyboardType = .default
    var placeholder: String = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text(title)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(Color.palMuted)
                if !hint.isEmpty {
                    Text(hint)
                        .font(.system(size: 11))
                        .foregroundColor(Color.palMuted.opacity(0.8))
                }
            }
            Group {
                if secure {
                    SecureField(placeholder, text: $text)
                } else {
                    TextField(placeholder, text: $text)
                }
            }
            .keyboardType(keyboard)
            .textInputAutocapitalization(.never)
            .disableAutocorrection(true)
            .font(.system(size: 14))
            .foregroundColor(Color.palText)
            .padding(.horizontal, 12)
            .frame(height: 44)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.palField))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(Color.palLine, lineWidth: 0.5))
        }
    }
}

struct Pill: Identifiable {
    let id: String
    let title: String
}

/// 胶囊式单选
struct SegmentPills: View {
    let items: [Pill]
    @Binding var selection: String

    var body: some View {
        HStack(spacing: 8) {
            ForEach(items) { it in
                let on = it.id == selection
                Button {
                    withAnimation(.easeOut(duration: 0.15)) { selection = it.id }
                } label: {
                    Text(it.title)
                        .font(.system(size: 12.5, weight: on ? .semibold : .regular))
                        .foregroundColor(on ? .white : Color.palMuted)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .frame(maxWidth: .infinity)
                        .background(Capsule().fill(on ? Color.palBlue : Color.white))
                        .overlay(Capsule().stroke(Color.palLine, lineWidth: on ? 0 : 0.5))
                }
                .buttonStyle(.plain)
            }
        }
    }
}

struct PillButton: View {
    let title: String
    var primary = false
    var busy = false
    var tint: Color = .palBlue
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if busy {
                    ProgressView()
                        .scaleEffect(0.7)
                        .tint(primary ? .white : tint)
                }
                Text(title)
                    .font(.system(size: 13.5, weight: .semibold))
            }
            .foregroundColor(primary ? .white : tint)
            .frame(maxWidth: .infinity)
            .frame(height: 44)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(primary ? tint : tint.opacity(0.12))
            )
        }
        .buttonStyle(CardButtonStyle())
        .disabled(busy)
    }
}

struct NoteLine: View {
    let text: String
    var color: Color = .palMuted

    var body: some View {
        Text(text)
            .font(.system(size: 12))
            .foregroundColor(color)
            .fixedSize(horizontal: false, vertical: true)
    }
}

struct SetupTitle: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: 15, weight: .semibold))
            .foregroundColor(Color.palText)
    }
}

/// 二维码在本地用 CoreImage 生成，不依赖百度返回的图片地址
enum QRCode {
    static func image(for text: String, scale: CGFloat = 8) -> UIImage? {
        guard let f = CIFilter(name: "CIQRCodeGenerator") else { return nil }
        f.setValue(Data(text.utf8), forKey: "inputMessage")
        f.setValue("M", forKey: "inputCorrectionLevel")
        guard let out = f.outputImage else { return nil }
        let scaled = out.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        guard let cg = CIContext().createCGImage(scaled, from: scaled.extent) else { return nil }
        return UIImage(cgImage: cg)
    }
}

/// 扫描进度：拉一次状态，正在扫描就持续轮询到结束
final class ScanWatcher: ObservableObject {
    @Published var scan: ScanState?
    @Published var ffmpeg = true

    /// 只在「亲眼看到扫描从进行中变成结束」时回调一次，避免和页面的刷新互相触发
    var onFinished: (() -> Void)?

    private var task: Task<Void, Never>?

    func attach(_ api: PalAPI) {
        task?.cancel()
        task = Task { @MainActor [weak self] in
            guard let self else { return }
            var misses = 0
            var sawRunning = false
            while !Task.isCancelled {
                if let d = try? await api.videoScanStatus() {
                    misses = 0
                    let running = d.scan?.running == true
                    self.scan = d.scan
                    self.ffmpeg = d.ffmpeg ?? true
                    if running {
                        sawRunning = true
                    } else {
                        if sawRunning { self.onFinished?() }
                        break
                    }
                } else {
                    misses += 1
                    if misses >= 4 { break }
                }
                try? await Task.sleep(nanoseconds: 900_000_000)
            }
        }
    }

    func stop() {
        task?.cancel()
        task = nil
    }
}

// MARK: - 影音库设置

struct VideoSettingsSheet: View {
    @EnvironmentObject var app: AppState
    @Environment(\.dismiss) private var dismiss

    @StateObject private var watcher = ScanWatcher()

    @State private var roots: [String] = []
    @State private var newRoot = ""
    @State private var busy = false
    @State private var note: String = ""
    @State private var noteColor: Color = .palMuted

    @State private var scrape: ScrapeState?
    @State private var scrapeTask: Task<Void, Never>?

    @State private var provider = "auto"
    @State private var cookie = ""
    @State private var tmdbKey = ""
    @State private var metatubeUrl = "http://127.0.0.1:5800"
    @State private var proxy = ""
    @State private var interval = "1.5"
    @State private var tests: [ScrapeTestItem] = []
    @State private var testing = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    rootsCard
                    scrapeCard
                    scrapeConfigCard
                }
                .padding(14)
                .padding(.bottom, 20)
            }
            .background(Color.palBg.ignoresSafeArea())
            .navigationTitle("影音库设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
            .task { await bootstrap() }
            .onDisappear {
                watcher.stop()
                scrapeTask?.cancel()
            }
        }
    }

    // MARK: 媒体目录 + 扫描

    private var rootsCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            SetupTitle(text: "媒体目录")
            NoteLine(text: "扫描这些目录下的视频文件，可以有多层子目录。")

            if roots.isEmpty {
                NoteLine(text: "还没有媒体目录，先在下面添加一个", color: .palWarn)
            } else {
                VStack(spacing: 0) {
                    ForEach(roots, id: \.self) { p in
                        HStack(spacing: 10) {
                            Image(systemName: "folder.fill")
                                .font(.system(size: 12))
                                .foregroundColor(Color.palBlue)
                            Text(p)
                                .font(.system(size: 12.5, design: .monospaced))
                                .foregroundColor(Color.palText)
                                .lineLimit(2)
                            Spacer(minLength: 8)
                            Button {
                                Task { await removeRoot(p) }
                            } label: {
                                Image(systemName: "minus.circle.fill")
                                    .font(.system(size: 18))
                                    .foregroundColor(Color.palBad.opacity(0.8))
                            }
                            .disabled(busy)
                        }
                        .padding(.vertical, 8)
                        .rowHitTarget()
                        if p != roots.last {
                            Divider().overlay(Color.palLine)
                        }
                    }
                }
            }

            HStack(spacing: 8) {
                TextField("/home/data/video", text: $newRoot)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .disableAutocorrection(true)
                    .font(.system(size: 13.5, design: .monospaced))
                    .foregroundColor(Color.palText)
                    .padding(.horizontal, 12)
                    .frame(height: 42)
                    .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(Color.palField))
                    .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .stroke(Color.palLine, lineWidth: 0.5))
                    .submitLabel(.done)
                    .onSubmit { Task { await addRoot() } }
                Button {
                    Task { await addRoot() }
                } label: {
                    Text("添加")
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundColor(.white)
                        .padding(.horizontal, 18)
                        .frame(height: 42)
                        .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(Color.palBlue))
                }
                .buttonStyle(CardButtonStyle())
                .disabled(busy || newRoot.trimmingCharacters(in: .whitespaces).isEmpty)
            }

            scanBlock
        }
        .cardBackground(padding: 14)
    }

    @ViewBuilder
    private var scanBlock: some View {
        if let s = watcher.scan {
            if s.running == true {
                Bar(value: Double(s.percent ?? 0) / 100)
                HStack(spacing: 8) {
                    Text("扫描中 \(s.done ?? 0) / \(s.total ?? 0)")
                        .font(.system(size: 12, weight: .medium, design: .rounded))
                        .foregroundColor(Color.palBlue)
                    Spacer(minLength: 6)
                    if !watcher.ffmpeg {
                        Text("没装 ffmpeg，缩略图和时长会缺失")
                            .font(.system(size: 10.5))
                            .foregroundColor(Color.palWarn)
                    }
                }
                Text(s.current?.isEmpty == false ? s.current! : "枚举目录…")
                    .font(.system(size: 11))
                    .foregroundColor(Color.palMuted)
                    .lineLimit(1)
            } else if (s.total ?? 0) > 0 {
                NoteLine(text: "上次扫描：\(s.total ?? 0) 个文件 · 新增 \(s.added ?? 0) · 更新 \(s.updated ?? 0) · 移除 \(s.removed ?? 0)"
                          + ((s.errors ?? 0) > 0 ? " · 失败 \(s.errors ?? 0)" : ""))
            }
        }
        if !note.isEmpty {
            NoteLine(text: note, color: noteColor)
        }
        HStack(spacing: 10) {
            PillButton(title: "扫描新增", primary: true, busy: busy) { Task { await startScan(full: false) } }
            PillButton(title: "全量重扫", busy: busy) { Task { await startScan(full: true) } }
        }
    }

    // MARK: 批量刮削

    private var scrapeCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            SetupTitle(text: "海报与简介")
            NoteLine(text: "从豆瓣 / TMDB 拉取海报、简介和评分，结果写在视频同目录的 .nfo 里，Jellyfin、Kodi 都能直接读取。需要 NAS 能访问外网。")

            if let s = scrape {
                if s.running == true {
                    Bar(value: Double(s.percent ?? 0) / 100)
                    Text("刮削中 \(s.done ?? 0) / \(s.total ?? 0) · 成功 \(s.ok ?? 0) · 失败 \(s.fail ?? 0)")
                        .font(.system(size: 12, weight: .medium, design: .rounded))
                        .foregroundColor(Color.palBlue)
                    Text(s.current?.isEmpty == false ? "正在：\(s.current!)" : "准备中…")
                        .font(.system(size: 11))
                        .foregroundColor(Color.palMuted)
                        .lineLimit(1)
                    PillButton(title: "停止刮削", tint: .palWarn) { Task { await stopScrape() } }
                } else if (s.total ?? 0) > 0 {
                    NoteLine(text: (s.fail ?? 0) > 0
                             ? "上次刮削：成功 \(s.ok ?? 0) / 共 \(s.total ?? 0) 部，失败 \(s.fail ?? 0) 项"
                             : "上次刮削：\(s.total ?? 0) 部全部成功",
                             color: (s.fail ?? 0) > 0 ? .palWarn : .palOk)
                    ForEach((s.failed ?? []).prefix(8)) { f in
                        VStack(alignment: .leading, spacing: 1) {
                            Text(f.title ?? "")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundColor(Color.palText)
                                .lineLimit(1)
                            Text(f.error ?? "失败")
                                .font(.system(size: 11))
                                .foregroundColor(Color.palMuted)
                                .lineLimit(1)
                        }
                    }
                }
            }

            HStack(spacing: 10) {
                PillButton(title: "刮削缺少信息的", primary: true, busy: busy) { Task { await startScrape("missing") } }
                PillButton(title: "全部重新刮削", busy: busy) { Task { await startScrape("all") } }
            }
        }
        .cardBackground(padding: 14)
    }

    // MARK: 刮削设置

    private var scrapeConfigCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            SetupTitle(text: "刮削设置")
            NoteLine(text: "自动 = 豆瓣 → TMDB → MetaTube。豆瓣默认可用；NAS 连不上 api.themoviedb.org 时，在「HTTP 代理」里填代理地址即可走 TMDB 兜底。MetaTube 用于番号类影片，需要先在 Docker 里跑 metatube-server 容器。")

            SegmentPills(items: [
                Pill(id: "auto", title: "自动"),
                Pill(id: "douban", title: "豆瓣"),
                Pill(id: "tmdb", title: "TMDB"),
                Pill(id: "metatube", title: "MetaTube"),
            ], selection: $provider)

            FieldRow(title: "豆瓣 Cookie", text: $cookie, placeholder: "选填，被限流时填自己的")
            FieldRow(title: "TMDB Key", text: $tmdbKey, placeholder: "选填，TMDB v3 API Key")
            FieldRow(title: "MetaTube 地址", text: $metatubeUrl, keyboard: .URL,
                     placeholder: "默认 http://127.0.0.1:5800")
            FieldRow(title: "HTTP 代理", text: $proxy, keyboard: .URL, placeholder: "选填，http://192.168.1.2:7890")
            FieldRow(title: "每部间隔", hint: "秒", text: $interval, keyboard: .decimalPad, placeholder: "1.5")

            HStack(spacing: 10) {
                PillButton(title: "保存设置", primary: true, busy: busy) { Task { await saveScrapeConfig() } }
                PillButton(title: "测试连通性", busy: testing) { Task { await runTest() } }
            }

            if testing {
                NoteLine(text: "测试中，最多等 20 秒…")
            } else if !tests.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(tests) { t in
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: (t.ok == true) ? "checkmark.circle.fill" : "xmark.circle.fill")
                                .font(.system(size: 12))
                                .foregroundColor((t.ok == true) ? Color.palOk : Color.palBad)
                            Text(t.name ?? "")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundColor(Color.palText)
                            Spacer(minLength: 4)
                            Text("\(t.ms ?? 0)ms · \(t.detail ?? "")")
                                .font(.system(size: 11))
                                .foregroundColor(Color.palMuted)
                                .lineLimit(2)
                        }
                    }
                }
            }
        }
        .cardBackground(padding: 14)
    }

    // MARK: 动作

    private func say(_ s: String, _ c: Color) {
        note = s
        noteColor = c
    }

    @MainActor
    private func bootstrap() async {
        guard let api = app.api else { return }
        watcher.attach(api)
        if let r = try? await api.videoRoots() {
            roots = r.roots ?? []
        }
        if let c = (try? await api.scrapeConfig())?.config {
            provider = c.provider?.isEmpty == false ? c.provider! : "auto"
            cookie = c.cookie ?? ""
            tmdbKey = c.tmdb_key ?? ""
            metatubeUrl = c.metatube_url?.isEmpty == false ? c.metatube_url! : "http://127.0.0.1:5800"
            proxy = c.proxy ?? ""
            interval = c.interval ?? "1.5"
        }
        if let s = (try? await api.scrapeStatus())?.scrape {
            scrape = s
            if s.running == true { pollScrape() }
        }
    }

    @MainActor
    private func addRoot() async {
        guard let api = app.api else { return }
        let p = newRoot.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !p.isEmpty else { return }
        busy = true
        defer { busy = false }
        do {
            roots = try await api.videoRootAdd(p).roots ?? []
            newRoot = ""
            say("已添加目录，点「扫描新增」开始入库", .palOk)
        } catch {
            say(error.localizedDescription, .palBad)
        }
    }

    @MainActor
    private func removeRoot(_ p: String) async {
        guard let api = app.api else { return }
        busy = true
        defer { busy = false }
        if let r = try? await api.videoRootRemove(p) {
            roots = r.roots ?? []
            say("已移除目录", .palOk)
        }
    }

    @MainActor
    private func startScan(full: Bool) async {
        guard let api = app.api else { return }
        guard !roots.isEmpty else {
            say("先添加一个媒体目录", .palWarn)
            return
        }
        busy = true
        defer { busy = false }
        do {
            let d = try await api.videoScanStart(full: full)
            watcher.scan = d.scan
            say("", .palMuted)
            watcher.attach(api)
        } catch {
            say(error.localizedDescription, .palBad)
        }
    }

    @MainActor
    private func startScrape(_ mode: String) async {
        guard let api = app.api else { return }
        busy = true
        defer { busy = false }
        do {
            scrape = try await api.scrapeStart(mode: mode).scrape
            pollScrape()
        } catch {
            say(error.localizedDescription, .palBad)
        }
    }

    private func pollScrape() {
        scrapeTask?.cancel()
        scrapeTask = Task { @MainActor in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_100_000_000)
                guard let api = app.api else { return }
                guard let s = (try? await api.scrapeStatus())?.scrape else { continue }
                scrape = s
                if s.running != true { break }
            }
        }
    }

    @MainActor
    private func stopScrape() async {
        guard let api = app.api else { return }
        if let s = (try? await api.scrapeStop())?.scrape { scrape = s }
    }

    @MainActor
    private func saveScrapeConfig() async {
        guard let api = app.api else { return }
        busy = true
        defer { busy = false }
        do {
            _ = try await api.scrapeConfigSet(provider: provider,
                                              cookie: cookie.trimmingCharacters(in: .whitespaces),
                                              tmdbKey: tmdbKey.trimmingCharacters(in: .whitespaces),
                                              metatubeUrl: metatubeUrl.trimmingCharacters(in: .whitespaces),
                                              proxy: proxy.trimmingCharacters(in: .whitespaces),
                                              interval: interval.trimmingCharacters(in: .whitespaces))
            say("刮削设置已保存", .palOk)
        } catch {
            say("保存失败：\(error.localizedDescription)", .palBad)
        }
    }

    @MainActor
    private func runTest() async {
        guard let api = app.api else { return }
        testing = true
        defer { testing = false }
        do {
            tests = try await api.scrapeTest().results ?? []
        } catch {
            say("测试失败：\(error.localizedDescription)", .palBad)
        }
    }
}

// MARK: - 网盘配置（凭证 → 扫码 → 完成）

struct PanSetupSheet: View {
    @EnvironmentObject var app: AppState
    @Environment(\.dismiss) private var dismiss

    /// 登录状态变了（登录成功 / 退出 / 删凭证）时通知外层刷新
    var onChanged: () -> Void = {}

    @State private var status: PanStatus?
    @State private var step = 1          // 1 凭证  2 扫码  3 已登录
    @State private var cid = ""
    @State private var secret = ""
    @State private var busy = false
    @State private var note: String = ""
    @State private var noteColor: Color = .palMuted
    @State private var confirmDelete = false

    @State private var auth: PanAuthStart?
    @State private var authBusy = false
    @State private var pollMsg = ""
    @State private var pollState = ""    // pending / ok / error
    @State private var pollTask: Task<Void, Never>?
    @State private var qr: UIImage?

    private var loggedIn: Bool {
        status?.logged_in == true && status?.token_valid == true
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    stepHeader
                    switch step {
                    case 1: credentialsCard
                    case 2: authCard
                    default: accountCard
                    }
                }
                .padding(14)
                .padding(.bottom, 20)
            }
            .background(Color.palBg.ignoresSafeArea())
            .navigationTitle("百度网盘")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("关闭") { dismiss() }
                }
            }
            .task { await refresh(autoStep: true) }
            .onDisappear {
                pollTask?.cancel()
                onChanged()
            }
        }
    }

    /// 顶部三步指示条，和网页端一致
    private var stepHeader: some View {
        HStack(spacing: 8) {
            stepDot(1, "凭证配置")
            Rectangle().fill(Color.palLine).frame(height: 1)
            stepDot(2, "扫码登录")
            Rectangle().fill(Color.palLine).frame(height: 1)
            stepDot(3, "浏览下载")
        }
        .padding(.horizontal, 4)
    }

    private func stepDot(_ n: Int, _ label: String) -> some View {
        VStack(spacing: 5) {
            ZStack {
                Circle()
                    .fill(n <= step ? Color.palBlue : Color.palLine)
                    .frame(width: 22, height: 22)
                if n < step {
                    Image(systemName: "checkmark")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundColor(.white)
                } else {
                    Text("\(n)")
                        .font(.system(size: 11, weight: .semibold, design: .rounded))
                        .foregroundColor(.white)
                }
            }
            Text(label)
                .font(.system(size: 10.5, weight: n == step ? .semibold : .regular))
                .foregroundColor(n <= step ? Color.palText : Color.palMuted)
        }
        .fixedSize()
    }

    // MARK: 第一步：应用凭证

    private var credentialsCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            SetupTitle(text: "应用凭证")
            if status?.configured == true, let saved = status?.client_id, !saved.isEmpty {
                NoteLine(text: "已保存：\(saved)。沿用已保存的凭证可以直接进入下一步，要更换才重新填写。", color: .palOk)
            }
            FieldRow(title: "AppKey（client_id）", text: $cid, placeholder: "百度开放平台应用的 AppKey")
            FieldRow(title: "SecretKey（client_secret）", text: $secret, secure: true, placeholder: "对应的 SecretKey")
            HStack(spacing: 4) {
                Text("在 pan.baidu.com/union 创建应用后获得，凭证只保存在你的 NAS 上。")
                    .font(.system(size: 11.5))
                    .foregroundColor(Color.palMuted)
                Link("去申请", destination: URL(string: "https://pan.baidu.com/union")!)
                    .font(.system(size: 11.5, weight: .medium))
            }
            if !note.isEmpty {
                NoteLine(text: note, color: noteColor)
            }
            PillButton(title: (status?.configured == true && cid.isEmpty && secret.isEmpty)
                       ? "下一步，去扫码" : "保存凭证，下一步",
                       primary: true, busy: busy) {
                Task { await saveCredentials() }
            }

            if status?.configured == true {
                Divider().overlay(Color.palLine)
                if confirmDelete {
                    NoteLine(text: "会同时清除登录状态和未完成的下载任务。", color: .palBad)
                    HStack(spacing: 10) {
                        PillButton(title: "确认删除", primary: true, busy: busy, tint: .palBad) {
                            Task { await deleteConfig() }
                        }
                        PillButton(title: "取消", tint: .palMuted) { confirmDelete = false }
                    }
                } else {
                    PillButton(title: "删除已保存凭证", tint: .palBad) { confirmDelete = true }
                }
            }
        }
        .cardBackground(padding: 14)
    }

    // MARK: 第二步：扫码登录

    private var authCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            SetupTitle(text: "扫码登录")
            NoteLine(text: "用百度网盘 App 扫描二维码；或者打开授权页面，输入下面的授权码。")

            if authBusy && qr == nil {
                HStack(spacing: 10) {
                    ProgressView().scaleEffect(0.85)
                    Text(pollMsg.isEmpty ? "正在获取授权码…" : pollMsg)
                        .font(.system(size: 12.5))
                        .foregroundColor(Color.palMuted)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 30)
            } else {
                Group {
                    if let qr {
                        Image(uiImage: qr)
                            .interpolation(.none)
                            .resizable()
                            .scaledToFit()
                            .frame(width: 190, height: 190)
                            .padding(8)
                            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.white))
                    } else if let u = auth?.qrcode_url, let url = URL(string: u) {
                        AsyncImage(url: url) { phase in
                            if let img = phase.image {
                                img.resizable().scaledToFit()
                            } else {
                                ProgressView()
                            }
                        }
                        .frame(width: 190, height: 190)
                    }
                }
                .frame(maxWidth: .infinity)

                if let code = auth?.user_code, !code.isEmpty {
                    HStack(spacing: 10) {
                        Text(code)
                            .font(.system(size: 22, weight: .bold, design: .monospaced))
                            .foregroundColor(Color.palText)
                            .frame(maxWidth: .infinity)
                        Button {
                            UIPasteboard.general.string = code
                            if pollState == "pending" { pollMsg = "授权码已复制" }
                        } label: {
                            Label("复制", systemImage: "doc.on.doc")
                                .font(.system(size: 12, weight: .medium))
                        }
                        .buttonStyle(.bordered)
                    }
                    .padding(.vertical, 8)
                    .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.palField))
                }

                HStack(spacing: 8) {
                    Image(systemName: pollState == "error" ? "exclamationmark.circle.fill"
                          : (pollState == "ok" ? "checkmark.circle.fill" : "clock"))
                        .font(.system(size: 12))
                    Text(pollMsg)
                }
                .font(.system(size: 12.5))
                .foregroundColor(pollState == "error" ? Color.palBad
                                 : (pollState == "ok" ? Color.palOk : Color.palMuted))
                .frame(maxWidth: .infinity)

                HStack(spacing: 10) {
                    if let v = auth?.verification_url, !v.isEmpty, let url = URL(string: v) {
                        PillButton(title: "打开授权页面", primary: true) {
                            UIApplication.shared.open(url)
                        }
                    }
                    PillButton(title: "重新获取二维码", busy: authBusy) {
                        Task { await requestAuth() }
                    }
                }
            }
        }
        .cardBackground(padding: 14)
    }

    // MARK: 第三步：账号状态

    private var accountCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Image(systemName: "checkmark.seal.fill")
                    .font(.system(size: 22))
                    .foregroundColor(Color.palOk)
                VStack(alignment: .leading, spacing: 2) {
                    Text(status?.baidu_name?.isEmpty == false ? status!.baidu_name! : "百度网盘已登录")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundColor(Color.palText)
                    Text("授权有效期至 \(status?.token_expire?.isEmpty == false ? status!.token_expire! : "—")")
                        .font(.system(size: 11.5))
                        .foregroundColor(Color.palMuted)
                }
                Spacer(minLength: 0)
            }
            Divider().overlay(Color.palLine)
            KVCell(k: "下载目录", v: status?.download_root ?? "/home/data/files/网盘下载")
            if !note.isEmpty {
                NoteLine(text: note, color: noteColor)
            }
            HStack(spacing: 10) {
                PillButton(title: "重新授权", busy: busy) { Task { await reauth() } }
                PillButton(title: "退出登录", primary: true, busy: busy) { Task { await logout() } }
            }
        }
        .cardBackground(padding: 14)
    }

    // MARK: 动作

    private func say(_ s: String, _ c: Color) {
        note = s
        noteColor = c
    }

    @MainActor
    private func refresh(autoStep: Bool) async {
        guard let api = app.api else { return }
        status = try? await api.panStatus()
        guard autoStep, let s = status else { return }
        if s.logged_in == true && s.token_valid == true {
            step = 3
        } else if s.configured == true {
            step = 2
            await requestAuth()
        } else {
            step = 1
        }
    }

    @MainActor
    private func saveCredentials() async {
        guard let api = app.api else { return }
        let id = cid.trimmingCharacters(in: .whitespaces)
        let sec = secret.trimmingCharacters(in: .whitespaces)
        // 已配置且两框都留空 = 沿用已保存凭证
        let keep = status?.configured == true && id.isEmpty && sec.isEmpty
        if !keep && (id.isEmpty || sec.isEmpty) {
            say("AppKey 和 SecretKey 都要填", .palBad)
            return
        }
        busy = true
        defer { busy = false }
        if !keep {
            do {
                _ = try await api.panSaveConfig(id: id, secret: sec)
                cid = ""
                secret = ""
                say("凭证已保存到服务器", .palOk)
            } catch {
                say(error.localizedDescription, .palBad)
                return
            }
        }
        await refresh(autoStep: false)
        step = 2
        await requestAuth()
    }

    @MainActor
    private func requestAuth() async {
        guard let api = app.api else { return }
        pollTask?.cancel()
        authBusy = true
        qr = nil
        pollState = "pending"
        pollMsg = "正在获取授权码…"
        defer { authBusy = false }
        do {
            let r = try await api.panAuthStart()
            auth = r
            if let v = r.verification_url, !v.isEmpty {
                qr = QRCode.image(for: v)
            }
            pollMsg = "等待授权确认…（有效期 \(max(1, (r.expires_in ?? 300) / 60)) 分钟）"
            startPolling(after: r.interval ?? 5, limit: (r.expires_in ?? 300) + 30)
        } catch {
            pollState = "error"
            pollMsg = "\(error.localizedDescription)，点「重新获取二维码」重试"
        }
    }

    private func startPolling(after sec: Int, limit: Int) {
        pollTask?.cancel()
        let interval = max(2, sec)
        pollTask = Task { @MainActor in
            var waited = 0
            while !Task.isCancelled && waited < limit {
                try? await Task.sleep(nanoseconds: UInt64(interval) * 1_000_000_000)
                waited += interval
                guard let api = app.api else { return }
                guard let r = try? await api.panAuthPoll() else { continue }
                if r.state == "ok" {
                    pollState = "ok"
                    pollMsg = "登录成功"
                    try? await Task.sleep(nanoseconds: 700_000_000)
                    dismiss()
                    return
                }
                if r.state == "error" || r.state == "none" {
                    pollState = "error"
                    pollMsg = "\(r.msg ?? "授权失败")，点「重新获取二维码」重试"
                    return
                }
                if r.msg?.isEmpty == false { pollMsg = r.msg! }
            }
            if !Task.isCancelled {
                pollState = "error"
                pollMsg = "二维码已过期，点「重新获取二维码」重新获取"
            }
        }
    }

    @MainActor
    private func reauth() async {
        step = 2
        await requestAuth()
    }

    @MainActor
    private func logout() async {
        guard let api = app.api else { return }
        busy = true
        defer { busy = false }
        if let m = try? await api.panLogout(), m.ok == true {
            await refresh(autoStep: false)
            step = status?.configured == true ? 2 : 1
            say("", .palMuted)
        }
    }

    @MainActor
    private func deleteConfig() async {
        guard let api = app.api else { return }
        busy = true
        defer { busy = false }
        confirmDelete = false
        if let m = try? await api.panDeleteConfig(), m.ok == true {
            await refresh(autoStep: false)
            step = 1
            pollTask?.cancel()
            auth = nil
            qr = nil
            say("已删除凭证及登录信息", .palOk)
        }
    }
}
