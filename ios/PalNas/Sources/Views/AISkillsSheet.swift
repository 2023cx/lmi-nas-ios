import SwiftUI
import UniformTypeIdentifiers

/// 新建 / 导入 / 编辑共用的草稿
struct AISkillDraft: Identifiable {
    let id = UUID()
    var name: String
    var text: String
    var isNew: Bool
    var resettable: Bool = false
    var note: String = ""
}

/// 技能管理：列表 → 点开编辑 / 新建 / 从「文件」导入 / 左滑删除
struct AISkillsSheet: View {
    @EnvironmentObject var app: AppState
    @Environment(\.dismiss) private var dismiss

    @State private var items: [AISkillItem] = []
    @State private var loading = true
    @State private var error: String?
    @State private var draft: AISkillDraft?
    @State private var picking = false
    @State private var busyName: String?

    private static let template = """
    ==== 新技能 ====
    name: 换成技能名（小写字母/数字/-/_）
    title: 显示名，例如 下载任务
    triggers: 关键词1,关键词2

    [BRIEF]
    一两句话说清这个功能怎么用、最容易踩什么坑。这段会自动注入对话。
    [/BRIEF]

    ==== 详细说明书 ====
    服务名、端口、目录、接口、常见故障和修法写在这里。模型要细节时会来取全文。
    """

    var body: some View {
        NavigationStack {
            List {
                if let error {
                    Section {
                        Text(error).font(.system(size: 12.5)).foregroundColor(.palBad)
                    }
                }
                if loading {
                    Section { HStack { ProgressView(); Text("读取中…").font(.system(size: 13)) } }
                } else if items.isEmpty {
                    Section {
                        Text("还没有技能文件。点右上角「＋」新建，或用「导入」把现成的 txt 放进来。")
                            .font(.system(size: 12.5)).foregroundColor(.palMuted)
                    }
                } else {
                    Section {
                        ForEach(items) { it in
                            Button { open(it) } label: { row(it) }
                                .swipeActions(edge: .trailing) {
                                    if !(it.policy ?? false) {
                                        Button(role: .destructive) {
                                            Task { await remove(it) }
                                        } label: { Label("删除", systemImage: "trash") }
                                    }
                                }
                        }
                    } header: {
                        Text("共 \(items.count) 份")
                    } footer: {
                        Text("命中 triggers 关键词时，摘要会自动注入对话；模型要知道细节时会取全文。文件存在 NAS 的系统分区（/usr/local/share/pal/ai-skills），恢复出厂不会丢。")
                            .font(.system(size: 11.5))
                    }
                }
            }
            .navigationTitle("AI 技能")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Menu {
                        Button {
                            draft = AISkillDraft(name: "", text: Self.template, isNew: true)
                        } label: { Label("新建技能", systemImage: "plus") }
                        Button { picking = true } label: {
                            Label("从文件导入", systemImage: "square.and.arrow.down")
                        }
                    } label: {
                        Image(systemName: "plus.circle").font(.system(size: 17))
                    }
                }
            }
            .fileImporter(isPresented: $picking,
                          allowedContentTypes: [.text, UTType(filenameExtension: "md") ?? .plainText]) { r in
                switch r {
                case .success(let url): Task { await importFile(url) }
                case .failure(let e): error = "选文件失败：\(e.localizedDescription)"
                }
            }
            .sheet(item: $draft) { d in
                AISkillEditor(draft: d) { Task { await load() } }
                    .environmentObject(app)
            }
            .task { await load() }
        }
    }

    private func row(_ it: AISkillItem) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: it.policy ?? false ? "text.badge.checkmark"
                  : ((it.builtin ?? false) ? "book.closed" : "doc.text"))
                .font(.system(size: 15))
                .foregroundColor((it.policy ?? false) ? .palWarn : .palBlue)
                .frame(width: 22)
                .padding(.top, 1)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(it.title ?? it.name)
                        .font(.system(size: 14, weight: .medium))
                        .foregroundColor(.primary)
                    if it.policy ?? false {
                        tag("规则", .palWarn)
                    } else if it.builtin ?? false {
                        tag("系统", .palBlue)
                    } else {
                        tag("自建", .palOk)
                    }
                    if busyName == it.name { ProgressView().scaleEffect(0.7) }
                }
                Text(sub(it))
                    .font(.system(size: 11.5))
                    .foregroundColor(.palMuted)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right")
                .font(.system(size: 11, weight: .semibold))
                .foregroundColor(.palMuted.opacity(0.6))
                .padding(.top, 3)
        }
        .contentShape(Rectangle())
    }

    private func tag(_ t: String, _ c: Color) -> some View {
        Text(t)
            .font(.system(size: 10, weight: .semibold))
            .foregroundColor(c)
            .padding(.horizontal, 5).padding(.vertical, 2)
            .background(c.opacity(0.12), in: Capsule())
    }

    private func sub(_ it: AISkillItem) -> String {
        var s = it.name
        if let b = it.bytes {
            s += " · " + (b > 1024 ? String(format: "%.1f KB", Double(b) / 1024) : "\(b) B")
        }
        let trig = (it.triggers ?? "").trimmingCharacters(in: .whitespaces)
        s += trig.isEmpty ? " · 无关键词（只按需调用）" : " · " + trig
        return s
    }

    @MainActor
    private func load() async {
        guard let api = app.api else { loading = false; return }
        loading = true
        defer { loading = false }
        do {
            let r = try await api.aiSkills()
            items = r.items ?? []
            error = nil
        } catch {
            self.error = "读取失败：\(error.localizedDescription)"
        }
    }

    private func open(_ it: AISkillItem) {
        guard busyName == nil else { return }
        busyName = it.name
        Task { @MainActor in
            defer { busyName = nil }
            guard let api = app.api else { return }
            do {
                let r = try await api.aiSkill(it.name)
                draft = AISkillDraft(name: r.name ?? it.name,
                                     text: r.text ?? "",
                                     isNew: false,
                                     resettable: r.resettable ?? false,
                                     note: (r.policy ?? false)
                                        ? "这是系统规则，改它等于改所有对话的行为。段名用 [IDENTITY] / [ACTIONS] / [RULES] / [LIMITS]。"
                                        : "开头保留 name: / title: / triggers: 三行；[BRIEF] 块会自动注入对话，越短越好。")
            } catch {
                self.error = "打开失败：\(error.localizedDescription)"
            }
        }
    }

    @MainActor
    private func remove(_ it: AISkillItem) async {
        guard let api = app.api else { return }
        do {
            _ = try await api.aiDeleteSkill(it.name)
            await load()
        } catch {
            self.error = "删除失败：\(error.localizedDescription)"
        }
    }

    @MainActor
    private func importFile(_ url: URL) async {
        let need = url.startAccessingSecurityScopedResource()
        defer { if need { url.stopAccessingSecurityScopedResource() } }
        do {
            let data = try Data(contentsOf: url)
            guard data.count <= 65536 else {
                error = "文件 \(data.count / 1024) KB，超过 64 KB 上限"
                return
            }
            var text = String(data: data, encoding: .utf8) ?? String(decoding: data, as: UTF8.self)
            text = text.replacingOccurrences(of: "\r\n", with: "\n")
            guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                error = "文件是空的"
                return
            }

            let base = url.deletingPathExtension().lastPathComponent
            var name = base.lowercased()
                .replacingOccurrences(of: "[^a-z0-9_-]+", with: "-", options: .regularExpression)
                .trimmingCharacters(in: CharacterSet(charactersIn: "-"))
            if name.count > 32 { name = String(name.prefix(32)) }
            if name.range(of: "^[a-z0-9][a-z0-9_-]{1,31}$", options: .regularExpression) == nil {
                name = "import-" + String(Int(Date().timeIntervalSince1970), radix: 36)
            }

            let head = text.range(of: "(?im)^\\s*name\\s*:\\s*([A-Za-z0-9_-]+)",
                                  options: .regularExpression)
            var note = ""
            if let head {
                let line = String(text[head])
                if let colon = line.firstIndex(of: ":") {
                    let v = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                    if !v.isEmpty { name = v.lowercased() }
                }
            } else {
                // 没头部就补一份，否则后端会拒（文件在、技能不生效，最容易踩的坑）
                let brief = String(text.prefix(380)).trimmingCharacters(in: .whitespacesAndNewlines)
                text = """
                ==== 导入：\(base) ====
                name: \(name)
                title: \(base)
                triggers:

                [BRIEF]
                \(brief)
                [/BRIEF]

                \(text)
                """
                note = "已自动补 name / title / triggers，检查一下再保存。triggers 留空就只能等模型主动调用。"
            }
            draft = AISkillDraft(name: name, text: text, isNew: true, note: note)
            error = nil
        } catch {
            self.error = "读文件失败：\(error.localizedDescription)"
        }
    }
}

/// 编辑页：name 只在新建/导入时可改（改名要动文件头，容易和文件名打架）
private struct AISkillEditor: View {
    let draft: AISkillDraft
    let onSaved: () -> Void

    @EnvironmentObject var app: AppState
    @Environment(\.dismiss) private var dismiss

    @State private var name: String
    @State private var text: String
    @State private var saving = false
    @State private var resetting = false
    @State private var confirmReset = false
    @State private var error: String?
    @State private var notice: String?

    init(draft: AISkillDraft, onSaved: @escaping () -> Void) {
        self.draft = draft
        self.onSaved = onSaved
        _name = State(initialValue: draft.name)
        _text = State(initialValue: draft.text)
    }

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 8) {
                if let error {
                    Text(error)
                        .font(.system(size: 12))
                        .foregroundColor(.palBad)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let notice {
                    Text(notice)
                        .font(.system(size: 12))
                        .foregroundColor(.palOk)
                        .fixedSize(horizontal: false, vertical: true)
                }
                HStack(spacing: 8) {
                    Text("技能名").font(.system(size: 12)).foregroundColor(.palMuted)
                    TextField("album", text: $name)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .font(.system(size: 13, design: .monospaced))
                        .disabled(!draft.isNew)
                }
                if !draft.note.isEmpty {
                    Text(draft.note)
                        .font(.system(size: 11))
                        .foregroundColor(.palMuted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                TextEditor(text: $text)
                    .font(.system(size: 12, design: .monospaced))
                    .scrollContentBackground(.hidden)
                    .padding(6)
                    .background(Color.palCard, in: RoundedRectangle(cornerRadius: 10))
                    .overlay(RoundedRectangle(cornerRadius: 10)
                        .stroke(Color.palLine, lineWidth: 1))
            }
            .padding(14)
            .navigationTitle(draft.isNew ? "新建技能" : "编辑技能")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItemGroup(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                    if draft.resettable && !draft.isNew {
                        Button("重置") { confirmReset = true }
                            .disabled(saving || resetting)
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if saving || resetting {
                        ProgressView()
                    } else {
                        Button("保存") { Task { await save() } }
                    }
                }
            }
            .alert("恢复默认内容？", isPresented: $confirmReset) {
                Button("取消", role: .cancel) {}
                Button("重置", role: .destructive) { Task { await reset() } }
            } message: {
                Text("当前修改会丢失，恢复为随系统内置的默认内容。")
            }
        }
    }

    @MainActor
    private func reset() async {
        let nm = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !nm.isEmpty, let api = app.api else { return }
        resetting = true
        defer { resetting = false }
        do {
            let r = try await api.aiResetSkill(nm)
            text = r.text ?? text
            notice = "已恢复默认内容，下一句对话生效。"
            error = nil
            onSaved()
        } catch {
            self.error = "重置失败：\(error.localizedDescription)"
            notice = nil
        }
    }

    @MainActor
    private func save() async {
        let nm = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !nm.isEmpty else { error = "先填技能名"; return }
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            error = "内容不能为空"; return
        }
        guard let api = app.api else { return }
        saving = true
        defer { saving = false }
        do {
            _ = try await api.aiSaveSkill(name: nm, text: text)
            onSaved()
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }
}
