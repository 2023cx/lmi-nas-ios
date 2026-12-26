import SwiftUI

/// 对话任务引擎：只负责提交任务和轮询结果，生命周期放在 App 层。
/// 聊天框关闭、切到别的 App、甚至网络短暂中断都不会取消 NAS 上正在跑的任务。
@MainActor
final class AIChatEngine: ObservableObject {
    @Published private(set) var streaming = false
    @Published private(set) var streamText = ""
    @Published private(set) var streamThink = ""
    @Published private(set) var stage = ""
    @Published private(set) var activeSessionID: UUID?
    /// 每完成/失败/停止一次自增，AIView 用它从本地存储重新加载会话
    @Published private(set) var completionSeq = 0
    @Published var error: String?

    private var api: PalAPI?
    private var jobID: String?
    private var pollTask: Task<Void, Never>?

    func attach(api: PalAPI) {
        self.api = api
        if !streaming { resumeIfNeeded() }
    }

    func start(api: PalAPI, sessionID: UUID, messages: [[String: Any]],
               temperature: Double, maxTokens: Int, clientActions: [String]) {
        guard !streaming else { return }
        self.api = api
        pollTask?.cancel()
        streaming = true
        streamText = ""
        streamThink = ""
        stage = "提交任务…"
        activeSessionID = sessionID
        jobID = nil
        error = nil

        pollTask = Task { @MainActor [weak self] in
            do {
                let r = try await api.aiChatStart(messages: messages,
                                                  temperature: temperature,
                                                  maxTokens: maxTokens,
                                                  clientActions: clientActions)
                guard let self, !Task.isCancelled else { return }
                self.jobID = r.id
                AIStore.savePendingJob(AIPendingJob(
                    id: r.id, sessionID: sessionID,
                    created: Date().timeIntervalSince1970))
                await self.poll(jobID: r.id)
            } catch {
                guard let self, !Task.isCancelled else { return }
                self.fail((error as? PalError)?.message ?? error.localizedDescription)
            }
        }
    }

    private func resumeIfNeeded() {
        guard !streaming, self.api != nil, let pending = AIStore.loadPendingJob() else { return }
        streaming = true
        streamText = ""
        streamThink = ""
        stage = "恢复中…"
        activeSessionID = pending.sessionID
        jobID = pending.id
        error = nil
        pollTask = Task { @MainActor [weak self] in
            await self?.poll(jobID: pending.id)
        }
    }

    private func poll(jobID: String) async {
        // 1400 * 0.7s 是「前台有效轮询时间」，App 挂起期间不会消耗次数
        for _ in 0..<1400 {
            if Task.isCancelled { return }
            guard self.jobID == jobID, let api else { return }
            do {
                let j = try await api.aiChatJob(jobID)
                guard !Task.isCancelled, self.jobID == jobID else { return }
                if let c = j.content { streamText = c }
                if let r = j.reasoning { streamThink = r }
                if let st = j.stage, !st.isEmpty { stage = st }
                switch j.status {
                case "done":
                    finish(times: j.timings, cancelled: false)
                    return
                case "cancelled":
                    finish(times: nil, cancelled: true)
                    return
                case "error":
                    fail(j.error ?? "推理服务出错")
                    return
                default:
                    break
                }
            } catch {
                let msg = (error as? PalError)?.message ?? error.localizedDescription
                if msg.contains("没有这个对话任务") || msg.contains("404") {
                    fail("服务端任务已失效，请重新发送")
                    return
                }
                // 切后台、切 Wi-Fi 或短暂断网时继续重试，不打断服务端任务
                stage = "连接中断，正在重连…"
            }
            try? await Task.sleep(nanoseconds: 700_000_000)
        }
        if !Task.isCancelled, streaming, self.jobID == jobID {
            fail("等待回复超时，请重试")
        }
    }

    func stop() {
        guard streaming else { return }
        let jid = jobID
        let client = api
        finish(times: nil, cancelled: true)
        if let jid {
            Task { try? await client?.aiChatCancel(jid) }
        }
    }

    private func finish(times: AIChatTimes?, cancelled: Bool) {
        let got = streamText.trimmingCharacters(in: .whitespacesAndNewlines)
        let think = streamThink.trimmingCharacters(in: .whitespacesAndNewlines)
        let body = got.isEmpty ? think : got
        var meta: [String] = []
        if cancelled {
            meta.append("已停止")
        } else if let t = times {
            if let tps = t.predicted_per_second { meta.append(String(format: "%.2f tok/s", tps)) }
            if let n = t.predicted_n { meta.append("\(n) tok") }
        }
        let sid = activeSessionID
        let thinking = (got.isEmpty || think.isEmpty) ? nil : think
        let metaText = meta.isEmpty ? nil : meta.joined(separator: " · ")

        streaming = false
        activeSessionID = nil
        jobID = nil
        stage = ""
        pollTask = nil
        AIStore.savePendingJob(nil)
        if let sid, !body.isEmpty {
            AIStore.appendAssistant(sessionID: sid, content: body,
                                    thinking: thinking, meta: metaText)
        }
        streamText = ""
        streamThink = ""
        completionSeq += 1
    }

    private func fail(_ message: String) {
        streaming = false
        activeSessionID = nil
        jobID = nil
        stage = ""
        pollTask = nil
        streamText = ""
        streamThink = ""
        AIStore.savePendingJob(nil)
        error = message
        completionSeq += 1
    }
}