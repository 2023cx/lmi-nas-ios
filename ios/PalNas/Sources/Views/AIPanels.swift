import SwiftUI

// MARK: - 模型选择 / 下载

struct AIModelSheet: View {
    @EnvironmentObject var app: AppState
    @Environment(\.dismiss) private var dismiss

    let status: AIStatus?
    let onSwitch: (String) -> Void
    let onDownload: (String) -> Void

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(status?.modelList ?? []) { m in
                        row(m)
                    }
                } footer: {
                    Text("同一时间只跑一个模型。切换需要重新加载，通常 8–60 秒；磁盘吃紧时先删掉不再用的权重。")
                }
            }
            .navigationTitle("模型")
            .navigationBarTitleDisplayMode(.inline)
            .scrollContentBackground(.hidden)
            .background(Color.palBg)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
    }

    @ViewBuilder
    private func row(_ m: AIModelEntry) -> some View {
        let dl = status?.downloads?[m.id]
        let job = status?.install?[m.id]
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(m.name)
                        .font(.system(size: 14.5, weight: .medium))
                        .foregroundColor(.palText)
                    Text(subtitle(m))
                        .font(.system(size: 11.5))
                        .foregroundColor(.palMuted)
                }
                Spacer(minLength: 6)
                trailing(m, dl: dl, job: job)
            }
            if let dl, let pct = dl.pct, pct > 0, pct < 100, !m.installed {
                Bar(value: Double(pct) / 100, tint: .palBlue).frame(height: 5)
            }
        }
        .padding(.vertical, 3)
    }

    private func subtitle(_ m: AIModelEntry) -> String {
        var bits: [String] = []
        if m.bytes > 0 { bits.append(Fmt.bytes(m.bytes)) }
        if m.active { bits.append("当前在用") }
        if !m.installed {
            if let dl = status?.downloads?[m.id], let pct = dl.pct { bits.append("下载中 \(pct)%") }
            else if let j = status?.install?[m.id], j.done == false { bits.append("准备下载…") }
            else { bits.append("未下载") }
        }
        if let j = status?.install?[m.id], j.done == true, j.ok == false, !m.installed {
            bits.append("上次失败")
        }
        return bits.joined(separator: " · ")
    }

    @ViewBuilder
    private func trailing(_ m: AIModelEntry, dl: AIDownloadInfo?, job: AIInstallInfo?) -> some View {
        if m.installed {
            if m.active {
                Text("使用中")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(.palOk)
                    .padding(.horizontal, 10).padding(.vertical, 5)
                    .background(Color.palOk.opacity(0.12), in: Capsule())
            } else {
                Button("切换") { onSwitch(m.id) }
                    .font(.system(size: 12.5, weight: .medium))
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
            }
        } else if dl != nil || job?.done == false {
            Text("下载中")
                .font(.system(size: 12))
                .foregroundColor(.palMuted)
        } else {
            Button(job?.done == true && job?.ok == false ? "重试" : "下载") { onDownload(m.id) }
                .font(.system(size: 12.5, weight: .medium))
                .buttonStyle(.bordered)
                .controlSize(.small)
        }
    }
}

// MARK: - 权限

struct AIPermsSheet: View {
    @EnvironmentObject var app: AppState
    @Environment(\.dismiss) private var dismiss

    @State private var perms: [String: Bool] = [:]
    @State private var defs: [AIPermDef] = []
    @State private var error: String?
    @State private var loading = true
    @State private var saving = false

    private let groups: [(String, String)] = [
        ("read", "只读 · 查看信息"),
        ("write", "写操作 · 改变状态"),
        ("danger", "危险 · 会中断服务或丢数据"),
    ]

    var body: some View {
        NavigationStack {
            List {
                if let error {
                    Section {
                        Text(error).font(.system(size: 12.5)).foregroundColor(.palBad)
                    }
                }
                ForEach(groups.indices, id: \.self) { gi in
                    let group = groups[gi].0
                    let title = groups[gi].1
                    let items = defs.filter { $0.group == group }
                    if !items.isEmpty {
                        Section {
                            ForEach(items) { d in
                                row(d)
                            }
                        } header: {
                            Text(title)
                        }
                    }
                }
                Section {
                    Text("开关立即生效，存在 NAS 的 /etc/lmi-ai-perms.json。写操作即使打开，也仍需在对话里点「确认执行」。")
                        .font(.system(size: 11.5))
                        .foregroundColor(.palMuted)
                }
            }
            .navigationTitle("AI 权限")
            .navigationBarTitleDisplayMode(.inline)
            .scrollContentBackground(.hidden)
            .background(Color.palBg)
            .overlay { if loading { ProgressView() } }
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
            .task { await load() }
        }
    }

    private func row(_ d: AIPermDef) -> some View {
        Toggle(isOn: Binding(
            get: { perms[d.key] ?? !d.danger },
            set: { v in
                perms[d.key] = v
                Task { await save([d.key: v]) }
            })) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(d.label).font(.system(size: 14, weight: .medium))
                    if d.danger {
                        Text("危险")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundColor(.palBad)
                            .padding(.horizontal, 5).padding(.vertical, 2)
                            .background(Color.palBad.opacity(0.12), in: Capsule())
                    }
                }
                Text(d.desc)
                    .font(.system(size: 11.5))
                    .foregroundColor(.palMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .tint(d.danger ? .palBad : .palBlue)
        .disabled(saving)
    }

    @MainActor
    private func load() async {
        guard let api = app.api else { return }
        loading = true
        defer { loading = false }
        do {
            let r = try await api.aiPerms()
            defs = r.defs ?? []
            perms = r.perms ?? [:]
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }

    @MainActor
    private func save(_ patch: [String: Bool]) async {
        guard let api = app.api else { return }
        saving = true
        defer { saving = false }
        do {
            let r = try await api.aiSetPerms(patch)
            perms = r.perms ?? perms
            error = nil
        } catch {
            self.error = error.localizedDescription
            await load()
        }
    }
}

// MARK: - 参数

struct AIParamsSheet: View {
    @Environment(\.dismiss) private var dismiss

    @Binding var params: AIParams
    let onSaved: (AIParams) -> Void

    @State private var draft = AIParams()

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("温度")
                            Spacer()
                            Text(String(format: "%.2f", draft.temperature))
                                .foregroundColor(.palMuted).monospacedDigit()
                        }
                        Slider(value: $draft.temperature, in: 0...1.5, step: 0.05)
                            .tint(.palBlue)
                        Text("越低越确定，越高越发散。0.1–0.3 适合查状态、算数。")
                            .font(.system(size: 11.5)).foregroundColor(.palMuted)
                    }
                    Stepper(value: $draft.maxTokens, in: 128...2048, step: 128) {
                        HStack {
                            Text("最大长度")
                            Spacer()
                            Text("\(draft.maxTokens) tok").foregroundColor(.palMuted)
                        }
                    }
                } header: {
                    Text("生成参数")
                }

                Section {
                    TextEditor(text: $draft.system)
                        .frame(minHeight: 120)
                        .font(.system(size: 13.5))
                } header: {
                    Text("系统提示词")
                } footer: {
                    Text("留空则用默认人设。无论写什么，App 都会额外附上「当前运行的模型 + 可用动作」这些事实。")
                }

                Section {
                    Button("恢复默认") {
                        draft = AIParams()
                    }
                }
            }
            .navigationTitle("参数")
            .navigationBarTitleDisplayMode(.inline)
            .scrollContentBackground(.hidden)
            .background(Color.palBg)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        params = draft
                        onSaved(draft)
                        dismiss()
                    }.fontWeight(.semibold)
                }
            }
            .onAppear { draft = params }
        }
    }
}

// MARK: - 会话列表

struct AISessionsSheet: View {
    @Environment(\.dismiss) private var dismiss

    @Binding var sessions: [AISession]
    @Binding var currentID: UUID
    let streaming: Bool

    var body: some View {
        NavigationStack {
            List {
                ForEach(sessions) { s in
                    Button {
                        guard !streaming else { return }
                        currentID = s.id
                        dismiss()
                    } label: {
                        HStack(spacing: 10) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(s.title)
                                    .font(.system(size: 14.5, weight: s.id == currentID ? .semibold : .regular))
                                    .foregroundColor(.palText)
                                    .lineLimit(1)
                                Text("\(s.messages.count) 条 · " + Fmt.date(s.createdAt))
                                    .font(.system(size: 11.5))
                                    .foregroundColor(.palMuted)
                            }
                            Spacer(minLength: 4)
                            if s.id == currentID {
                                Image(systemName: "checkmark.circle.fill").foregroundColor(.palBlue)
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                .onDelete { idx in
                    guard !streaming else { return }
                    sessions.remove(atOffsets: idx)
                    if sessions.isEmpty { sessions = [AISession()] }
                    if !sessions.contains(where: { $0.id == currentID }) {
                        currentID = sessions[0].id
                    }
                }
            }
            .navigationTitle("会话")
            .navigationBarTitleDisplayMode(.inline)
            .scrollContentBackground(.hidden)
            .background(Color.palBg)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("完成") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        guard !streaming else { return }
                        let s = AISession()
                        sessions.insert(s, at: 0)
                        currentID = s.id
                        dismiss()
                    } label: {
                        Label("新建", systemImage: "plus")
                    }
                    .disabled(streaming)
                }
            }
        }
    }
}
