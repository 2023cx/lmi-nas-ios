import SwiftUI
import UIKit

// MARK: - AI 画图（本机 stable-diffusion.cpp / Realistic Vision V6.0 B1）
//
// 与安卓 AiImagePanel、网页「AI 画图」共用 palweb 的 /api/ai/img/* 接口：
// 状态 / 引擎启停 / 模型下载 / 提示词生成（异步任务 + 轮询）/ 历史缩略图 / 存到相册。
// 纯 CPU 推理，512×512 / 4–6 步约 2–3 分钟，所以生成走后台轮询，不阻塞界面。

struct AIImageSheet: View {
    @EnvironmentObject var app: AppState
    @Environment(\.dismiss) private var dismiss

    /// 从模型列表切换过来时，已下载但没启动就自动拉起图像引擎
    var autoStart: Bool = false

    @State private var status: AIImgStatus?
    @State private var prompt = ""
    @State private var steps = 6
    @State private var size = 512
    @State private var busy = false
    @State private var svcBusy = false
    @State private var progress = ""
    @State private var promptUsed = ""
    @State private var preview: UIImage?
    @State private var history: [String] = []
    @State private var toast: String?
    @State private var pollTask: Task<Void, Never>?

    private let stepChoices = [4, 6, 8]
    private let sizeChoices = [384, 512]

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    statusCard
                    actionRow
                    promptCard
                    optionsCard
                    generateButton
                    if !progress.isEmpty {
                        Text(progress)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundColor(.palBlue)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        if !promptUsed.isEmpty {
                            Text("实际英文提示词：\(promptUsed)")
                                .font(.system(size: 10.5))
                                .foregroundColor(.palMuted)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    previewCard
                    if !history.isEmpty { historyCard }
                }
                .padding(14)
            }
            .background(Color.palBg)
            .navigationTitle("AI 画图")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
            .overlay(alignment: .top) {
                if let toast {
                    Text(toast)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundColor(.white)
                        .padding(.horizontal, 14).padding(.vertical, 8)
                        .background(Color.palText.opacity(0.9), in: Capsule())
                        .padding(.top, 6)
                        .transition(.opacity)
                        .task(id: toast) {
                            try? await Task.sleep(nanoseconds: 1_800_000_000)
                            withAnimation(.easeOut(duration: 0.2)) { self.toast = nil }
                        }
                }
            }
        }
        .task {
            await loadStatus()
            if autoStart { await ensureEngineStarted() }
        }
        .onDisappear { pollTask?.cancel() }
    }

    // MARK: 卡片

    private var statusText: String {
        guard let s = status else { return "正在检查图像引擎…" }
        if s.engine != true { return "图像引擎未安装（stable-diffusion.cpp）" }
        for (_, dl) in s.downloads ?? [:] {
            if let pct = dl.pct, pct > 0, pct < 100 { return "正在下载模型 \(pct)%" }
        }
        if s.installed != true { return "模型未下载（约 1.6 GB）" }
        if s.ready == true {
            return "\(s.model ?? "Realistic Vision V6.0 B1") · 已就绪 · 端口 \(s.port ?? 8902)"
        }
        return "\(s.model ?? "Realistic Vision V6.0 B1") · 已下载，引擎未启动"
    }

    private var statusCard: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("模型状态")
                .font(.system(size: 11, weight: .medium))
                .foregroundColor(.palMuted)
            Text(statusText)
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(.palText)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(cardBg)
    }

    private var actionRow: some View {
        HStack(spacing: 10) {
            Button {
                toggleEngine()
            } label: {
                Text(status?.ready == true ? "停止引擎" : "启动引擎")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundColor(.white)
                    .padding(.horizontal, 14).padding(.vertical, 8)
                    .background(Color.palBlue, in: RoundedRectangle(cornerRadius: 8))
            }
            .disabled(svcBusy || status?.engine != true)

            if status?.installed != true {
                Button {
                    downloadModel()
                } label: {
                    Text("下载模型")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundColor(.white)
                        .padding(.horizontal, 14).padding(.vertical, 8)
                        .background(Color.purple, in: RoundedRectangle(cornerRadius: 8))
                }
                .disabled(status?.engine != true)
            }

            Button {
                saveToPhotos()
            } label: {
                Text("存到相册")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundColor(.palBlue)
                    .padding(.horizontal, 14).padding(.vertical, 8)
                    .background(cardBg)
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.palBlue.opacity(0.4), lineWidth: 1))
            }
            Spacer(minLength: 0)
        }
    }

    private var promptCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("画面描述")
                .font(.system(size: 11, weight: .medium))
                .foregroundColor(.palMuted)
            TextEditor(text: $prompt)
                .font(.system(size: 13.5))
                .frame(minHeight: 92)
                .scrollContentBackground(.hidden)
                .background(Color.clear)
                .overlay(alignment: .topLeading) {
                    if prompt.isEmpty {
                        Text("描述你想画的画面，例如：a cozy cabin by the sea at sunset, oil painting")
                            .font(.system(size: 13))
                            .foregroundColor(.palMuted.opacity(0.6))
                            .padding(.top, 8).padding(.leading, 4)
                            .allowsHitTesting(false)
                    }
                }
            Text("用英文描述效果更稳（SD1.5 的文本编码器不认中文）")
                .font(.system(size: 10.5))
                .foregroundColor(.palMuted)
        }
        .padding(12)
        .background(cardBg)
    }

    private var optionsCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text("步数")
                    .font(.system(size: 11.5))
                    .foregroundColor(.palMuted)
                ForEach(stepChoices, id: \.self) { v in
                    chip("\(v)", on: steps == v) { steps = v }
                }
                Spacer(minLength: 4)
                Text("尺寸")
                    .font(.system(size: 11.5))
                    .foregroundColor(.palMuted)
                ForEach(sizeChoices, id: \.self) { v in
                    chip("\(v)px", on: size == v) { size = v }
                }
            }
        }
        .padding(12)
        .background(cardBg)
    }

    private func chip(_ text: String, on: Bool, _ tap: @escaping () -> Void) -> some View {
        Button(action: tap) {
            Text(text)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundColor(on ? .white : .palMuted)
                .padding(.horizontal, 10).padding(.vertical, 5)
                .background(on ? Color.palBlue : Color.palBg,
                            in: RoundedRectangle(cornerRadius: 7))
                .overlay(RoundedRectangle(cornerRadius: 7)
                    .stroke(on ? Color.clear : Color.palMuted.opacity(0.25), lineWidth: 1))
        }
        .buttonStyle(.plain)
    }

    private var generateButton: some View {
        Button {
            generate()
        } label: {
            Text(busy ? "生成中…" : "生成图片")
                .font(.system(size: 14, weight: .bold))
                .foregroundColor(.white)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
                .background(
                    LinearGradient(colors: [Color(red: 0.39, green: 0.40, blue: 0.94),
                                            Color(red: 0.05, green: 0.58, blue: 0.91)],
                                   startPoint: .leading, endPoint: .trailing),
                    in: RoundedRectangle(cornerRadius: 10))
        }
        .disabled(busy || prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        .opacity(busy || prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? 0.55 : 1)
    }

    private var previewCard: some View {
        VStack(spacing: 0) {
            if let preview {
                Image(uiImage: preview)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: .infinity)
                    .frame(height: 240)
                    .background(Color(red: 0.95, green: 0.96, blue: 0.98))
                    .clipShape(RoundedRectangle(cornerRadius: 12))
            } else {
                VStack(spacing: 8) {
                    Image(systemName: "photo")
                        .font(.system(size: 28))
                        .foregroundColor(.palMuted.opacity(0.45))
                    Text("生成后在这里预览，可点「存到相册」保存")
                        .font(.system(size: 11.5))
                        .foregroundColor(.palMuted)
                }
                .frame(maxWidth: .infinity)
                .frame(height: 160)
                .background(Color(red: 0.95, green: 0.96, blue: 0.98),
                            in: RoundedRectangle(cornerRadius: 12))
            }
        }
    }

    private var historyCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("最近生成（点缩略图切换预览）")
                .font(.system(size: 11, weight: .medium))
                .foregroundColor(.palMuted)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(history, id: \.self) { u in
                        Button {
                            loadPreview(u)
                        } label: {
                            if let link = app.api?.imgURL(u) {
                                AsyncImage(url: link) { phase in
                                    switch phase {
                                    case .success(let img):
                                        img.resizable().scaledToFill()
                                    default:
                                        Color.palBg.overlay(
                                            Image(systemName: "photo")
                                                .foregroundColor(.palMuted.opacity(0.4)))
                                    }
                                }
                                .frame(width: 52, height: 52)
                                .clipShape(RoundedRectangle(cornerRadius: 6))
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    private var cardBg: some View {
        Color.palCard
            .overlay(RoundedRectangle(cornerRadius: 12)
                .stroke(Color.palMuted.opacity(0.16), lineWidth: 1))
    }

    // MARK: 动作

    @MainActor
    private func loadStatus() async {
        guard let api = app.api else { return }
        do {
            let s = try await api.imgStatus()
            status = s
            var urls: [String] = []
            for j in s.doneJobs {
                if let u = j.url, !urls.contains(u) { urls.append(u) }
                if urls.count >= 8 { break }
            }
            history = urls
            if preview == nil, let first = urls.first { loadPreview(first) }
        } catch {
            toast = "连不上 NAS：\(error.localizedDescription)"
        }
    }

    @MainActor
    private func loadPreview(_ raw: String) {
        guard let api = app.api, let link = api.imgURL(raw) else { return }
        Task {
            do {
                let (data, resp) = try await URLSession.shared.data(for: URLRequest(url: link))
                let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
                guard (200..<300).contains(code) else {
                    toast = "图片加载失败：服务器返回 \(code)"
                    return
                }
                guard let img = UIImage(data: data) else {
                    toast = "图片加载失败：返回内容不是图片"
                    return
                }
                preview = img
            } catch {
                toast = "图片加载失败：\(error.localizedDescription)"
            }
        }
    }

    @MainActor
    private func ensureEngineStarted() async {
        guard let api = app.api, status?.engine == true, status?.installed == true else { return }
        if status?.ready == true { return }
        if status?.running == true {
            startStatusPolling(seconds: 120)
            return
        }
        svcBusy = true
        defer { svcBusy = false }
        do {
            let r = try await api.imgService("start")
            toast = r.message ?? "正在启动图像引擎"
            startStatusPolling(seconds: 120)
        } catch {
            toast = (error as? PalError)?.message ?? error.localizedDescription
        }
    }

    private func toggleEngine() {
        guard let api = app.api else { return }
        let act = status?.ready == true ? "stop" : "start"
        svcBusy = true
        Task { @MainActor in
            do {
                let r = try await api.imgService(act)
                toast = r.message ?? (act == "start" ? "正在启动图像引擎" : "已停止图像引擎")
                startStatusPolling(seconds: 90)
            } catch {
                toast = (error as? PalError)?.message ?? error.localizedDescription
            }
            svcBusy = false
        }
    }

    private func downloadModel() {
        guard let api = app.api else { return }
        let id = status?.models?.first?.id ?? "realistic-vision-v60"
        Task { @MainActor in
            do {
                let r = try await api.imgInstall(id)
                toast = r.message ?? "已开始下载模型"
                startStatusPolling(seconds: 1800)
            } catch {
                toast = (error as? PalError)?.message ?? error.localizedDescription
            }
        }
    }

    private func generate() {
        guard let api = app.api else { return }
        let text = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !busy else { return }
        busy = true
        progress = "已提交，等待生成…"
        promptUsed = ""
        let st = steps, wh = size
        Task { @MainActor in
            do {
                let job = try await api.imgGen(prompt: text, steps: st, width: wh, height: wh)
                for _ in 0..<180 {
                    try await Task.sleep(nanoseconds: 2_500_000_000)
                    if Task.isCancelled { break }
                    let j = try await api.imgJob(job.id)
                    progress = j.stage ?? j.status
                    if j.status == "done", let u = j.url {
                        progress = "完成 · 耗时 \(max(0, (j.ms ?? 0) / 1000)) 秒"
                        promptUsed = j.prompt_en ?? ""
                        if !history.contains(u) {
                            history.insert(u, at: 0)
                            if history.count > 8 { history.removeLast() }
                        }
                        loadPreview(u)
                        await loadStatus()
                        break
                    }
                    if j.status == "error" {
                        progress = "失败：\(j.err ?? "生成失败")"
                        break
                    }
                }
            } catch {
                progress = "出错：\((error as? PalError)?.message ?? error.localizedDescription)"
            }
            busy = false
        }
    }

    private func startStatusPolling(seconds: Int) {
        pollTask?.cancel()
        pollTask = Task { @MainActor in
            let deadline = Date().addingTimeInterval(Double(seconds))
            while Date() < deadline, !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                if Task.isCancelled { return }
                await loadStatus()
            }
        }
    }

    private func saveToPhotos() {
        guard let preview else {
            toast = "还没有可保存的图片"
            return
        }
        PhotoSaver.shared.save(preview) { ok, err in
            DispatchQueue.main.async {
                self.toast = ok ? "已保存到相册"
                    : "保存失败：\(err?.localizedDescription ?? "请在设置中允许访问相册")"
            }
        }
    }
}

/// UIImageWriteToSavedPhotosAlbum 的回调需要 NSObject 目标
private final class PhotoSaver: NSObject {
    static let shared = PhotoSaver()
    private var onDone: ((Bool, Error?) -> Void)?

    func save(_ image: UIImage, _ done: @escaping (Bool, Error?) -> Void) {
        onDone = done
        UIImageWriteToSavedPhotosAlbum(
            image, self,
            #selector(image(_:didFinishSavingWithError:contextInfo:)), nil)
    }

    @objc private func image(_ image: UIImage,
                             didFinishSavingWithError error: Error?,
                             contextInfo: UnsafeMutableRawPointer?) {
        let cb = onDone
        onDone = nil
        cb?(error == nil, error)
    }
}
