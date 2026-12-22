import SwiftUI
import UIKit

// MARK: - AI 助手（原生）
//
// 功能与 Web 端对齐：流式对话、多会话、模型切换与下载、工具卡片（只读自动 / 写操作确认）、
// 权限开关、参数、导出、重新生成、停止生成。
// 服务端接口全部是 lmiweb :80 上的 /api/ai/*，鉴权沿用 Basic(server.token)。

struct AIView: View {
    @EnvironmentObject var app: AppState
    @Environment(\.dismiss) private var dismiss

    @State private var status: AIStatus?
    @State private var sessions: [AISession] = AIStore.loadSessions()
    @State private var currentID: UUID?
    @State private var params: AIParams = AIStore.loadParams()

    @State private var input = ""
    @State private var streaming = false
    @State private var streamText = ""
    @State private var streamThink = ""
    @State private var lastTimes: AIChatTimes?
    @State private var toolRuns: [String: AIToolRun] = [:]

    @State private var error: String?
    @State private var toast: String?
    @State private var pendingWrite: AIToolSpec?
    /// 一次提问里自动回灌的次数上限，防止模型来回搜/读停不下来
    @State private var autoRound = 0
    /// NAS 能下发系统策略（00-system.txt）时为 true：动作表交给后端注入
    @State private var policyOK = false

    @State private var showModels = false
    @State private var showPerms = false
    @State private var showParams = false
    @State private var showSkills = false
    @State private var showSessions = false

    @State private var chatTask: Task<Void, Never>?
    @State private var pollTask: Task<Void, Never>?

    // MARK: 会话访问

    private var index: Int {
        if let i = sessions.firstIndex(where: { $0.id == currentID }) { return i }
        return 0
    }

    private var session: AISession {
        sessions.isEmpty ? AISession() : sessions[index]
    }

    /// 只渲染用户看得见的消息（工具结果回灌的 hidden 消息不上屏）
    private var messages: [AIMessage] { session.messages.filter { !$0.isHidden } }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                statusBar
                Divider().opacity(0.6)
                chatArea
            }
            .background(Color.lmiBg)
            .safeAreaInset(edge: .bottom) { composer }
            .overlay(alignment: .top) {
                if let toast {
                    Text(toast)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundColor(.white)
                        .padding(.horizontal, 14).padding(.vertical, 8)
                        .background(Color.lmiText.opacity(0.9), in: Capsule())
                        .padding(.top, 8)
                        .transition(.opacity)
                        .task(id: toast) {
                            try? await Task.sleep(nanoseconds: 1_800_000_000)
                            withAnimation(.easeOut(duration: 0.2)) { self.toast = nil }
                        }
                }
            }
            .navigationTitle("AI 助手")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
                ToolbarItem(placement: .navigationBarTrailing) { moreMenu }
            }
            .sheet(isPresented: $showModels) {
                AIModelSheet(status: status, onSwitch: switchModel, onDownload: download)
                    .environmentObject(app)
            }
            .sheet(isPresented: $showPerms) {
                AIPermsSheet().environmentObject(app)
            }
            .sheet(isPresented: $showParams) {
                AIParamsSheet(params: $params) { saved in
                    params = saved
                    AIStore.saveParams(saved)
                }
            }
            .sheet(isPresented: $showSkills) {
                AISkillsSheet().environmentObject(app)
            }
            .sheet(isPresented: $showSessions) {
                AISessionsSheet(sessions: $sessions, currentID: Binding(
                    get: { currentID ?? sessions.first?.id ?? UUID() },
                    set: { currentID = $0 }), streaming: streaming)
            }
            .alert("确认执行", isPresented: Binding(
                get: { pendingWrite != nil },
                set: { if !$0 { pendingWrite = nil } })) {
                Button("取消", role: .cancel) { pendingWrite = nil }
                Button("执行", role: .destructive) {
                    if let spec = pendingWrite {
                        pendingWrite = nil
                        execute(spec, confirm: true)
                    }
                }
            } message: {
                Text(confirmMessage)
            }
            .interactiveDismissDisabled(streaming)
            .task { await load() }
            .onAppear {
                if sessions.isEmpty { sessions = [AISession()] }
                if currentID == nil { currentID = sessions[0].id }
            }
            .onChange(of: sessions) { list in AIStore.saveSessions(list) }
            .onChange(of: params) { p in AIStore.saveParams(p) }
            .onDisappear {
                chatTask?.cancel()
                pollTask?.cancel()
            }
        }
    }

    // MARK: 状态条

    private var statusBar: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(status?.ready == true ? Color.lmiOk : Color.lmiMuted.opacity(0.5))
                .frame(width: 7, height: 7)
            Text(statusText)
                .font(.system(size: 12))
                .foregroundColor(.lmiMuted)
                .lineLimit(1)
            Spacer(minLength: 6)
            Button {
                showModels = true
            } label: {
                HStack(spacing: 4) {
                    Text(status?.currentName ?? "选择模型")
                        .font(.system(size: 12, weight: .medium))
                        .lineLimit(1)
                    Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold))
                }
                .foregroundColor(.lmiBlue)
                .padding(.horizontal, 9).padding(.vertical, 5)
                .background(Color.lmiBlue.opacity(0.1), in: Capsule())
            }
            .buttonStyle(CardButtonStyle())
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(Color.white.opacity(0.7))
    }

    private var statusText: String {
        guard let s = status else { return "正在连接推理服务…" }
        if s.installed == false { return "未安装：终端执行 lmi-ai.sh install" }
        if s.ready == true {
            var bits = ["已就绪"]
            if let t = s.threads { bits.append("\(t) 线程") }
            if let b = s.model_bytes, b > 0 { bits.append(Fmt.bytes(b)) }
            return bits.joined(separator: " · ")
        }
        return s.running == true ? "模型加载中…" : "未运行，首次对话会自动启动"
    }

    // MARK: 消息区

    private var chatArea: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 18) {
                    if let error {
                        Label(error, systemImage: "exclamationmark.triangle")
                            .font(.system(size: 12.5))
                            .foregroundColor(.lmiBad)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(10)
                            .background(Color.lmiBad.opacity(0.08),
                                        in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                    if messages.isEmpty && !streaming {
                        welcome
                    }
                    ForEach(messages) { m in
                        messageRow(m)
                    }
                    if streaming { streamingRow }
                    Color.clear.frame(height: 1).id("bottom")
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 14)
            }
            .scrollDismissesKeyboard(.interactively)
            .onChange(of: messages.count) { _ in scroll(proxy) }
            .onChange(of: streamText) { _ in scroll(proxy) }
            .onChange(of: streamThink) { _ in scroll(proxy) }
        }
    }

    private func scroll(_ proxy: ScrollViewProxy) {
        withAnimation(.easeOut(duration: 0.18)) { proxy.scrollTo("bottom", anchor: .bottom) }
    }

    private var welcome: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(greeting)
                .font(.system(size: 21, weight: .bold))
                .foregroundColor(.lmiText)
            Text("本地离线模型，数据不出门。可以问它状态、翻文件、装容器。")
                .font(.system(size: 13))
                .foregroundColor(.lmiMuted)
                .fixedSize(horizontal: false, vertical: true)
            VStack(spacing: 9) {
                suggestion("现在系统状态怎么样？", "cpu")
                suggestion("看一下 home 分区的目录结构", "folder")
                suggestion("用 Docker 装一个 nginx，映射到 8080", "shippingbox")
                suggestion("你是什么模型？占多少空间？", "sparkles")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, 18)
    }

    private var greeting: String {
        let h = Calendar.current.component(.hour, from: Date())
        if h < 6 { return "夜深了" }
        if h < 11 { return "早上好" }
        if h < 14 { return "中午好" }
        if h < 18 { return "下午好" }
        return "晚上好"
    }

    private func suggestion(_ text: String, _ icon: String) -> some View {
        Button {
            send(text)
        } label: {
            HStack(spacing: 9) {
                Image(systemName: icon)
                    .font(.system(size: 13))
                    .foregroundColor(.lmiBlue)
                    .frame(width: 18)
                Text(text)
                    .font(.system(size: 13.5))
                    .foregroundColor(.lmiText)
                    .multilineTextAlignment(.leading)
                Spacer(minLength: 4)
                Image(systemName: "arrow.up.forward")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundColor(.lmiMuted)
            }
            .padding(.horizontal, 12).padding(.vertical, 11)
            .tappableCard(padding: 0)
            .padding(.horizontal, 0)
        }
        .buttonStyle(CardButtonStyle())
    }

    @ViewBuilder
    private func messageRow(_ m: AIMessage) -> some View {
        if m.isUser {
            HStack(alignment: .bottom, spacing: 0) {
                Spacer(minLength: 48)
                Text(m.content)
                    .font(.system(size: 14.5))
                    .foregroundColor(.white)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 13).padding(.vertical, 10)
                    .background(Color.lmiBlue, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            }
        } else {
            VStack(alignment: .leading, spacing: 7) {
                aiLabel
                if let think = m.thinking, !think.isEmpty {
                    thinkingView(think)
                }
                AIAnswerBody(text: m.content,
                             toolRuns: $toolRuns,
                             onRun: run,
                             onInterpret: interpret)
                HStack(spacing: 10) {
                    if let meta = m.meta {
                        Text(meta)
                            .font(.system(size: 11))
                            .foregroundColor(.lmiMuted)
                            .monospacedDigit()
                    }
                    Button {
                        UIPasteboard.general.string = m.content
                        toast = "已复制"
                    } label: {
                        Image(systemName: "doc.on.doc").font(.system(size: 11))
                    }
                    .buttonStyle(.plain)
                    .foregroundColor(.lmiMuted)
                    Spacer(minLength: 0)
                }
            }
        }
    }

    private var aiLabel: some View {
        HStack(spacing: 6) {
            Image(systemName: "sparkles")
                .font(.system(size: 11, weight: .semibold))
                .foregroundColor(.lmiBlue)
                .frame(width: 20, height: 20)
                .background(Color.lmiBlue.opacity(0.12), in: Circle())
            Text("AI")
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundColor(.lmiMuted)
        }
    }

    private func thinkingView(_ text: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Label("思考过程", systemImage: "brain")
                .font(.system(size: 11, weight: .medium))
                .foregroundColor(.lmiMuted)
            Text(text)
                .font(.system(size: 12))
                .foregroundColor(.lmiMuted)
                .lineLimit(6)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.black.opacity(0.03), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private var streamingRow: some View {
        VStack(alignment: .leading, spacing: 7) {
            aiLabel
            if streamText.isEmpty {
                HStack(spacing: 7) {
                    ProgressView().scaleEffect(0.7)
                    Text(streamThink.isEmpty ? "正在加载模型…" : "思考中…")
                        .font(.system(size: 13))
                        .foregroundColor(.lmiMuted)
                }
                if !streamThink.isEmpty {
                    Text(streamThink)
                        .font(.system(size: 12))
                        .foregroundColor(.lmiMuted)
                        .lineLimit(5)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else {
                Text(streamText)
                    .font(.system(size: 15))
                    .foregroundColor(.lmiText)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    // MARK: 输入区

    private var composer: some View {
        VStack(spacing: 0) {
            Divider().opacity(0.5)
            HStack(alignment: .bottom, spacing: 8) {
                TextField("给 AI 发消息…", text: $input, axis: .vertical)
                    .lineLimit(1...5)
                    .font(.system(size: 14.5))
                    .padding(.horizontal, 13).padding(.vertical, 10)
                    .background(Color.lmiField, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .disabled(streaming)
                Button {
                    if streaming { stop() } else { send(input) }
                } label: {
                    Image(systemName: streaming ? "stop.fill" : "arrow.up")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundColor(.white)
                        .frame(width: 38, height: 38)
                        .background(buttonTint, in: Circle())
                }
                .buttonStyle(CardButtonStyle())
                .disabled(!streaming && input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
        }
        .background(.regularMaterial)
    }

    private var buttonTint: Color {
        if streaming { return .lmiBad }
        return input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? .lmiMuted.opacity(0.45) : .lmiBlue
    }

    // MARK: 菜单

    private var moreMenu: some View {
        Menu {
            Button { showModels = true } label: { Label("模型", systemImage: "cpu") }
            Button { showSessions = true } label: { Label("会话", systemImage: "bubble.left.and.bubble.right") }
            Button { showParams = true } label: { Label("参数设置", systemImage: "slider.horizontal.3") }
            Button { showPerms = true } label: { Label("权限管理", systemImage: "lock.shield") }
            Button { showSkills = true } label: { Label("技能", systemImage: "book") }
            Divider()
            ShareLink(item: exportText) {
                Label("导出对话", systemImage: "square.and.arrow.up")
            }
            Button { regenerate() } label: { Label("重新生成", systemImage: "arrow.clockwise") }
            Button(role: .destructive) { clearChat() } label: { Label("清空对话", systemImage: "trash") }
            Divider()
            Button { restartService() } label: { Label("重启推理服务", systemImage: "bolt.horizontal") }
        } label: {
            Image(systemName: "ellipsis.circle").font(.system(size: 17))
        }
    }

    private var confirmMessage: String {
        guard let spec = pendingWrite else { return "" }
        let args = spec.argsText == "{}" ? "无参数" : spec.argsText
        let head = AIToolCatalog.isDanger(spec.action)
            ? "这是危险操作，执行后可能无法恢复。"
            : "这会改变系统运行状态。"
        return "\(spec.action)\n\(args)\n\n\(head)"
    }

    // MARK: 动作

    @MainActor
    private func load() async {
        guard let api = app.api else { return }
        do {
            status = try await api.aiStatus()
            if error != nil { error = nil }
        } catch {
            self.error = error.localizedDescription
        }
        // 策略探测：拿到 policy.text 说明后端会注入动作表/规则，就不再塞本地 SPEC。
        // 老固件没这个字段、或请求失败，都保持 false，走内置提示词。
        if let t = try? await api.aiPolicyInfo(),
           let p = t["policy"] as? [String: Any],
           let text = p["text"] as? String, !text.isEmpty {
            policyOK = true
        }
    }

    private func send(_ text: String) {
        let body = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty, !streaming, app.api != nil else { return }
        if text == input { autoRound = 0 }      // 手动发新问题，计数器归零
        guard !sessions.isEmpty else { return }
        if text == input { input = "" }
        let i = index
        if sessions[i].messages.isEmpty { sessions[i].autoTitle(body) }
        sessions[i].messages.append(AIMessage(role: "user", content: body))
        start()
    }

    /// 工具结果回灌：作为 hidden 消息进上下文，界面上不出现「我发的」气泡。
    private func sendInternal(_ text: String) {
        let body = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty, !streaming, app.api != nil, !sessions.isEmpty else { return }
        let i = index
        var m = AIMessage(role: "user", content: body)
        m.hidden = true
        sessions[i].messages.append(m)
        start()
    }

    private func start() {
        guard let api = app.api, !streaming else { return }
        let payload = AISelfInfo.payload(session.messages, status: status, params: params,
                                          policyOK: policyOK)
        streaming = true
        streamText = ""
        streamThink = ""
        lastTimes = nil
        error = nil
        chatTask = Task { @MainActor in
            do {
                for try await ev in api.aiChat(messages: payload,
                                               temperature: params.temperature,
                                               maxTokens: params.maxTokens,
                                               clientActions: AIToolCatalog.all) {
                    switch ev {
                    case .content(let s): streamText += s
                    case .reasoning(let s): streamThink += s
                    case .finished(let t): lastTimes = t
                    }
                }
                finishStream(cancelled: false)
            } catch {
                if Task.isCancelled {
                    finishStream(cancelled: true)
                } else {
                    streaming = false
                    self.error = (error as? LmiError)?.message ?? error.localizedDescription
                    finishStream(cancelled: true)
                }
            }
        }
    }

    private func stop() {
        chatTask?.cancel()
    }

    private func finishStream(cancelled: Bool) {
        streaming = false
        let got = streamText.trimmingCharacters(in: .whitespacesAndNewlines)
        let think = streamThink.trimmingCharacters(in: .whitespacesAndNewlines)
        let body = got.isEmpty ? think : got
        streamText = ""
        streamThink = ""
        guard !body.isEmpty, !sessions.isEmpty else { lastTimes = nil; return }
        var meta: [String] = []
        if cancelled {
            meta.append("已停止")
        } else if let t = lastTimes {
            if let tps = t.predicted_per_second { meta.append(String(format: "%.2f tok/s", tps)) }
            if let n = t.predicted_n { meta.append("\(n) tok") }
        }
        let i = index
        sessions[i].messages.append(AIMessage(
            role: "assistant",
            content: body,
            meta: meta.isEmpty ? nil : meta.joined(separator: " · "),
            thinking: (got.isEmpty || think.isEmpty) ? nil : think))
        lastTimes = nil
    }

    private func regenerate() {
        guard !streaming, app.api != nil, !sessions.isEmpty else { return }
        let i = index
        while sessions[i].messages.last?.isUser == false { sessions[i].messages.removeLast() }
        guard !sessions[i].messages.isEmpty else {
            toast = "没有可重新生成的内容"
            return
        }
        // 去掉末尾的 assistant 后重新请求：start() 会用现有历史
        start()
    }

    private func clearChat() {
        guard !streaming, !sessions.isEmpty else { return }
        let i = index
        sessions[i].messages.removeAll()
        toolRuns.removeAll()
    }

    private func restartService() {
        guard let api = app.api else { return }
        Task { @MainActor in
            do {
                _ = try await api.aiService("restart")
                toast = "正在重启推理服务"
                startPolling(seconds: 120)
            } catch {
                self.error = (error as? LmiError)?.message ?? error.localizedDescription
            }
        }
    }

    private func switchModel(_ id: String) {
        guard let api = app.api else { return }
        showModels = false
        toast = "正在切换模型，通常 8–60 秒"
        Task { @MainActor in
            do {
                _ = try await api.aiUse(id)
                startPolling(seconds: 150)
            } catch {
                self.error = (error as? LmiError)?.message ?? error.localizedDescription
            }
        }
    }

    private func download(_ id: String) {
        guard let api = app.api else { return }
        Task { @MainActor in
            do {
                let r = try await api.aiInstall(id)
                toast = r.message ?? "已开始下载"
                startPolling(seconds: 900)
            } catch {
                self.error = (error as? LmiError)?.message ?? error.localizedDescription
            }
        }
    }

    private func startPolling(seconds: Int) {
        pollTask?.cancel()
        pollTask = Task { @MainActor in
            let deadline = Date().addingTimeInterval(Double(seconds))
            while Date() < deadline {
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                if Task.isCancelled { return }
                await load()
            }
        }
    }

    private func run(_ spec: AIToolSpec) {
        if AIToolCatalog.isWrite(spec.action) {
            pendingWrite = spec     // 写操作与危险动作都要人工确认
        } else {
            execute(spec, confirm: false)
        }
    }

    private func execute(_ spec: AIToolSpec, confirm: Bool) {
        guard let api = app.api else { return }
        let key = spec.action + "|" + spec.argsText
        toolRuns[key] = AIToolRun(running: true)
        Task { @MainActor in
            do {
                let args = (try? JSONSerialization.jsonObject(with: Data(spec.argsText.utf8))) as? [String: Any] ?? [:]
                let r = try await api.aiAct(spec.action, args: args, confirm: confirm)
                var run = AIToolRun()
                run.output = r.output ?? "已执行"
                toolRuns[key] = run
            } catch {
                var run = AIToolRun()
                run.error = (error as? LmiError)?.message ?? error.localizedDescription
                toolRuns[key] = run
            }
        }
    }

    private func interpret(_ spec: AIToolSpec) {
        let key = spec.action + "|" + spec.argsText
        guard let out = toolRuns[key]?.output, !out.isEmpty else { return }
        guard autoRound < 2 else {
            toast = "已经自动查了两轮了，想要更具体的结果就直接说"
            return
        }
        autoRound += 1
        // 联网结果要「照着答」：一刀切 1200 字会把搜索结果拦腰截断，模型只能含糊其辞
        if spec.action == "web_search" || spec.action == "web_fetch" {
            sendInternal("这是「联网查询」的结果，请直接回答我上一个问题：\n"
                 + "1) 只用在结果里出现的事实；结果里没有的，就明说没查到，不要编；\n"
                 + "2) 答案里带上用到的链接；\n"
                 + "3) 不要再输出动作，除非确实要抓某条正文；\n"
                 + "4) 回答要短，只给结论和一句依据，不要把搜索结果罗列一遍。\n\n"
                 + String(out.prefix(4000)))
            return
        }
        let text = "刚执行的动作 \(spec.action) 返回如下结果，请用一两句话解读：\n\(out.prefix(1200))"
        sendInternal(text)
    }

    private var exportText: String {
        var lines = ["# " + session.title, ""]
        for m in session.messages where !m.isHidden {
            lines.append(m.isUser ? "**我**" : "**AI**")
            lines.append(m.content)
            if let meta = m.meta { lines.append("_\(meta)_") }
            lines.append("")
        }
        return lines.joined(separator: "\n")
    }
}
