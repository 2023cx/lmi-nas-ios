import SwiftUI
import UIKit

/// 百度网盘自动转存：粘贴分享链接 → 解析预览 → 选择保存目录和检查间隔 → 后台定时追更。
struct PanShareSheet: View {
    @EnvironmentObject var app: AppState
    @Environment(\.dismiss) private var dismiss
    var onDone: () -> Void

    @State private var link = ""
    @State private var pwd = ""
    @State private var name = ""
    @State private var dir = "/掌纳思转存"
    @State private var interval = 60
    @State private var inspecting = false
    @State private var creating = false
    @State private var result: PanShareInspect?
    @State private var message: String?
    @State private var messageIsError = false
    @State private var showDirPicker = false
    @State private var tasks: [PanAutoTask] = []
    @State private var loadingTasks = false
    @State private var tasksError: String?
    @State private var busyTaskID: String?
    @State private var deleteTarget: PanAutoTask?
    @State private var showDeleteConfirm = false

    private let intervalChoices = [10, 30, 60, 360, 1440]

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 14) {
                    heroCard
                    inputCard
                    if let r = result, r.ok == true {
                        resultCard(r)
                    }
                    optionsCard
                    if let message {
                        messageBanner
                    }
                    tasksSection
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
                .padding(.bottom, 10)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(Color.palBg.ignoresSafeArea())
            .navigationTitle("自动转存")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("完成") {
                        onDone()
                        dismiss()
                    }
                }
            }
            .sheet(isPresented: $showDirPicker) {
                PanDirPickerSheet(initialDir: dir) { picked in
                    dir = panNormalizeDir(picked)
                }
                .environmentObject(app)
            }
            .task {
                await loadTasks()
                while !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: 2_500_000_000)
                    await loadTasks(silent: true)
                }
            }
            .alert("删除自动转存任务？", isPresented: $showDeleteConfirm) {
                Button("取消", role: .cancel) { deleteTarget = nil }
                Button("删除", role: .destructive) {
                    if let t = deleteTarget {
                        Task { await removeTask(t) }
                    }
                }
            } message: {
                Text("只删除定时追更任务，已经转存到网盘的文件不会被删除。")
            }
        }
    }

    // MARK: - 顶部说明

    private var heroCard: some View {
        ZStack(alignment: .leading) {
            LinearGradient(colors: [Color.palBlue, Color.palBlueSoft],
                           startPoint: .topLeading,
                           endPoint: .bottomTrailing)
            HStack(spacing: 14) {
                ZStack {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(Color.white.opacity(0.18))
                        .frame(width: 48, height: 48)
                    Image(systemName: "arrow.triangle.2.circlepath")
                        .font(.system(size: 21, weight: .semibold))
                        .foregroundColor(.white)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text("百度网盘自动转存")
                        .font(.system(size: 17, weight: .bold))
                        .foregroundColor(.white)
                    Text("保存一次分享链接和目标目录，NAS 会定时检查更新，只转存新增文件，已转存过的自动跳过")
                        .font(.system(size: 12))
                        .foregroundColor(.white.opacity(0.86))
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .padding(16)
        }
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .shadow(color: Color.palBlue.opacity(0.22), radius: 12, y: 6)
    }

    // MARK: - 输入区

    private var canInspect: Bool {
        !inspecting && !link.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var inputCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("新建自动转存任务")
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(Color.palText)

            HStack {
                Text("分享链接")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundColor(Color.palMuted)
                Spacer(minLength: 0)
                Button {
                    if let s = UIPasteboard.general.string,
                       !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        link = s
                        if pwd.isEmpty, let p = panExtractPwd(s) {
                            pwd = p
                        }
                        result = nil
                        message = nil
                    }
                } label: {
                    Label("粘贴", systemImage: "doc.on.clipboard")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor(Color.palBlue)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .background(Capsule().fill(Color.palBlue.opacity(0.10)))
                }
                .buttonStyle(CardButtonStyle())
            }

            TextField("粘贴百度网盘分享链接或整段分享文案", text: $link, axis: .vertical)
                .lineLimit(3...6)
                .font(.system(size: 13))
                .foregroundColor(Color.palText)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .padding(11)
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.palField))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Color.palLine, lineWidth: 0.8))
                .onChange(of: link) { value in
                    if result != nil { result = nil }
                    if message != nil { message = nil }
                    if pwd.isEmpty, let p = panExtractPwd(value) {
                        pwd = p
                    }
                }

            HStack(spacing: 8) {
                Image(systemName: "key.fill")
                    .font(.system(size: 11))
                    .foregroundColor(Color.palMuted)
                TextField("提取码（选填，粘贴链接后自动识别）", text: $pwd)
                    .font(.system(size: 13, weight: .medium, design: .monospaced))
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .onChange(of: pwd) { value in
                        if value.count > 4 {
                            pwd = String(value.prefix(4))
                        }
                    }
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 10)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.palField))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Color.palLine, lineWidth: 0.8))

            PillButton(title: result == nil ? "解析分享链接" : "重新解析分享链接",
                       primary: true, busy: inspecting) {
                Task { await inspect() }
            }
            .opacity(inspecting ? 0.72 : (canInspect ? 1 : 0.55))
            .disabled(!canInspect)
        }
        .cardBackground(padding: 14)
    }

    private var messageBanner: some View {
        HStack(alignment: .top, spacing: 9) {
            Image(systemName: messageIsError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                .font(.system(size: 14))
                .foregroundColor(messageIsError ? Color.palBad : Color.palOk)
                .padding(.top, 1)
            Text(message ?? "")
                .font(.system(size: 12.5))
                .foregroundColor(messageIsError ? Color.palBad : Color.palText)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill((messageIsError ? Color.palBad : Color.palOk).opacity(0.08))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke((messageIsError ? Color.palBad : Color.palOk).opacity(0.18), lineWidth: 0.8)
        )
    }

    // MARK: - 解析结果

    private func resultCard(_ r: PanShareInspect) -> some View {
        let files = r.files ?? []
        let shown = Array(files.prefix(8))
        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color.palBlue.opacity(0.10))
                        .frame(width: 38, height: 38)
                    Image(systemName: "shippingbox.fill")
                        .font(.system(size: 15))
                        .foregroundColor(Color.palBlue)
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text(r.title ?? "百度网盘分享")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundColor(Color.palText)
                        .lineLimit(2)
                    Text("解析成功 · 根目录共 \(r.total ?? files.count) 项")
                        .font(.system(size: 11.5))
                        .foregroundColor(Color.palOk)
                }
                Spacer(minLength: 0)
            }

            if !shown.isEmpty {
                VStack(spacing: 0) {
                    ForEach(shown) { f in
                        HStack(spacing: 9) {
                            Image(systemName: f.isDir ? "folder.fill" : "doc.fill")
                                .font(.system(size: 13))
                                .foregroundColor(f.isDir ? Color.palBlue : Color.palMuted)
                                .frame(width: 22)
                            Text(f.name ?? "未命名")
                                .font(.system(size: 12.5))
                                .foregroundColor(Color.palText)
                                .lineLimit(1)
                            Spacer(minLength: 4)
                            Text(f.isDir ? "文件夹" : Fmt.bytes(f.size))
                                .font(.system(size: 11))
                                .foregroundColor(Color.palMuted)
                        }
                        .padding(.vertical, 7)
                        if f.id != (shown.last?.id ?? -1) {
                            Divider().overlay(Color.palLine)
                        }
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 2)
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.palField))
            }

            if files.count > shown.count {
                Text("还有 \(files.count - shown.count) 项未在预览中展开，创建后会在后台递归展开并转存")
                    .font(.system(size: 11))
                    .foregroundColor(Color.palMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .cardBackground(padding: 14)
    }

    // MARK: - 目录与检查设置

    private var optionsCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("保存与检查设置")
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(Color.palText)

            Button {
                showDirPicker = true
            } label: {
                HStack(spacing: 11) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .fill(Color.palBlue.opacity(0.10))
                            .frame(width: 36, height: 36)
                        Image(systemName: "folder.fill")
                            .font(.system(size: 15))
                            .foregroundColor(Color.palBlue)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(panDirName(dir))
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundColor(Color.palText)
                            .lineLimit(1)
                        Text(dir)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundColor(Color.palMuted)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    Spacer(minLength: 4)
                    Text("更改")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(Color.palBlue)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(Color.palLine)
                }
                .padding(11)
                .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.palField))
                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Color.palLine, lineWidth: 0.8))
                .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
            .buttonStyle(CardButtonStyle())

            HStack(spacing: 8) {
                quickDirChip("根目录", "/")
                quickDirChip("掌纳思转存", "/掌纳思转存")
                Spacer(minLength: 0)
            }

            Text("检查间隔")
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundColor(Color.palMuted)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(intervalChoices, id: \.self) { m in
                        intervalChip(m)
                    }
                }
            }

            TextField("任务名称（选填，默认使用分享标题）", text: $name)
                .font(.system(size: 13))
                .foregroundColor(Color.palText)
                .autocorrectionDisabled()
                .padding(11)
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.palField))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Color.palLine, lineWidth: 0.8))

            if result != nil {
                Divider().overlay(Color.palLine)
                PillButton(title: "开启自动转存", primary: true, busy: creating) {
                    Task { await createTask() }
                }
                .opacity(creating ? 0.72 : 1)
                .disabled(creating)

                Text("目标：\(panNormalizeDir(dir)) · \(intervalLabel(interval))检查一次")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundColor(Color.palMuted)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text("先点「解析分享链接」确认内容，再在这里开启自动转存。")
                    .font(.system(size: 11.5))
                    .foregroundColor(Color.palMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .cardBackground(padding: 14)
    }

    private func quickDirChip(_ title: String, _ path: String) -> some View {
        let active = panNormalizeDir(dir) == panNormalizeDir(path)
        return Button {
            dir = panNormalizeDir(path)
        } label: {
            Text(title)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundColor(active ? Color.white : Color.palBlue)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Capsule().fill(active ? Color.palBlue : Color.palBlue.opacity(0.10)))
        }
        .buttonStyle(CardButtonStyle())
    }

    private func intervalChip(_ m: Int) -> some View {
        let active = interval == m
        return Button {
            interval = m
        } label: {
            Text(intervalLabel(m))
                .font(.system(size: 11.5, weight: .medium))
                .foregroundColor(active ? Color.white : Color.palBlue)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Capsule().fill(active ? Color.palBlue : Color.palBlue.opacity(0.10)))
        }
        .buttonStyle(CardButtonStyle())
    }

    // MARK: - 任务列表

    private var tasksSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Label("自动转存任务", systemImage: "arrow.triangle.2.circlepath")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(Color.palText)
                Text("\(tasks.count)")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(Color.palBlue)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(Color.palBlue.opacity(0.10)))
                Spacer(minLength: 0)
                Button {
                    Task { await loadTasks() }
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(Color.palBlue)
                        .frame(width: 30, height: 30)
                        .background(Circle().fill(Color.palField))
                }
                .buttonStyle(CardButtonStyle())
                .disabled(loadingTasks)
            }

            if loadingTasks && tasks.isEmpty {
                VStack(spacing: 10) {
                    ProgressView()
                    Text("正在读取自动转存任务…")
                        .font(.system(size: 12.5))
                        .foregroundColor(Color.palMuted)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 28)
                .cardBackground(padding: 14)
            } else if let err = tasksError, tasks.isEmpty {
                HStack(alignment: .top, spacing: 9) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 13))
                        .foregroundColor(Color.palBad)
                    Text(err)
                        .font(.system(size: 12.5))
                        .foregroundColor(Color.palBad)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    Button("重试") { Task { await loadTasks() } }
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(Color.palBlue)
                }
                .padding(12)
                .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.palBad.opacity(0.07)))
            } else if tasks.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "tray")
                        .font(.system(size: 26))
                        .foregroundColor(Color.palMuted.opacity(0.55))
                    Text("还没有自动转存任务")
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundColor(Color.palText)
                    Text("在上面粘贴分享链接并开启后，任务会保存在 NAS 上，重启也不会丢失。")
                        .font(.system(size: 12))
                        .foregroundColor(Color.palMuted)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 24)
                .cardBackground(padding: 14)
            } else {
                ForEach(tasks) { t in
                    autoTaskCard(t)
                }
            }
        }
    }

    private func autoTaskCard(_ t: PanAutoTask) -> some View {
        let busy = busyTaskID == t.id
        let st = busy ? ("处理中…", Color.palBlue) : taskState(t)
        let enabled = t.enabled ?? true
        let targetDir = t.dir ?? "/掌纳思转存"
        let every = intervalLabel(t.interval ?? 60)
        var meta = "目标：\(targetDir) · \(every)检查"
        if enabled, let next = t.next_run, next > 0 {
            meta += " · 下次 \(shortClock(next))"
        } else if !enabled {
            meta += " · 已暂停"
        }
        let lastMsg = t.last_msg ?? "等待首次检查…"
        let isError = t.last_status == "error"
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color.palBlue.opacity(0.10))
                        .frame(width: 36, height: 36)
                    Image(systemName: "arrow.triangle.2.circlepath")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundColor(Color.palBlue)
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text(t.name ?? t.title ?? "未命名分享")
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundColor(Color.palText)
                        .lineLimit(2)
                    Text(meta)
                        .font(.system(size: 11))
                        .foregroundColor(Color.palMuted)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 4)
                Text(st.0)
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundColor(st.1)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Capsule().fill(st.1.opacity(0.10)))
                    .fixedSize()
            }

            Text(lastMsg)
                .font(.system(size: 11.5))
                .foregroundColor(isError ? Color.palBad : Color.palMuted)
                .fixedSize(horizontal: false, vertical: true)

            if let total = t.total_transferred, total > 0 {
                Text("累计自动转存 \(total) 个文件")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(Color.palOk)
            }

            HStack(spacing: 8) {
                taskActionChip("立即检查", color: Color.palBlue, disabled: busy) {
                    Task { await runTask(t) }
                }
                taskActionChip(enabled ? "暂停" : "启用",
                               color: enabled ? Color.palMuted : Color.palBlue,
                               disabled: busy) {
                    Task { await toggleTask(t) }
                }
                taskActionChip("删除", color: Color.palBad, disabled: busy) {
                    deleteTarget = t
                    showDeleteConfirm = true
                }
                if busy {
                    ProgressView()
                        .scaleEffect(0.75)
                }
                Spacer(minLength: 0)
            }
        }
        .cardBackground(padding: 14)
    }

    private func taskActionChip(_ title: String, color: Color, disabled: Bool,
                                action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundColor(color)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Capsule().fill(color.opacity(0.10)))
        }
        .buttonStyle(CardButtonStyle())
        .disabled(disabled)
    }

    private func taskState(_ t: PanAutoTask) -> (String, Color) {
        if t.enabled == false { return ("已暂停", Color.palMuted) }
        if t.running == true || t.last_status == "running" { return ("检查中…", Color.palBlue) }
        if t.last_status == "error" { return ("异常", Color.palBad) }
        if t.last_status == "success" { return ("自动运行中", Color.palOk) }
        return ("待检查", Color.palBlue)
    }

    private func intervalLabel(_ m: Int) -> String {
        if m >= 1440 && m % 1440 == 0 { return "每 \(m / 1440) 天" }
        if m >= 60 && m % 60 == 0 { return "每 \(m / 60) 小时" }
        return "每 \(m) 分钟"
    }

    private func shortClock(_ ts: Double) -> String {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return f.string(from: Date(timeIntervalSince1970: ts))
    }

    // MARK: - 动作

    private func setMessage(_ text: String, _ isError: Bool) {
        message = text
        messageIsError = isError
    }

    private func inspect() async {
        let url = link.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !url.isEmpty else {
            setMessage("请先粘贴百度网盘分享链接或分享文案", true)
            return
        }
        guard let api = app.api else {
            setMessage("还没有连接 NAS，请先在设置里配置服务器。", true)
            return
        }
        inspecting = true
        message = nil
        result = nil
        do {
            let r = try await api.panShareInspect(url: url,
                                                  pwd: pwd.trimmingCharacters(in: .whitespacesAndNewlines))
            if r.ok == true {
                result = r
                if dir.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    dir = panNormalizeDir(r.dir_suggest ?? "/掌纳思转存")
                }
                if (r.files ?? []).isEmpty {
                    setMessage("分享里没有可转存的文件", true)
                }
            } else {
                setMessage(r.error ?? "解析分享失败，请检查链接或提取码", true)
            }
        } catch {
            setMessage(error.localizedDescription, true)
        }
        inspecting = false
    }

    private func createTask() async {
        let url = link.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !url.isEmpty else {
            setMessage("请先粘贴百度网盘分享链接或分享文案", true)
            return
        }
        guard let api = app.api else {
            setMessage("还没有连接 NAS，请先在设置里配置服务器。", true)
            return
        }
        creating = true
        message = nil
        let target = panNormalizeDir(dir)
        do {
            let r = try await api.panAutoSave(
                url: url,
                pwd: pwd.trimmingCharacters(in: .whitespacesAndNewlines),
                dir: target,
                name: name.trimmingCharacters(in: .whitespacesAndNewlines),
                interval: interval,
                enabled: true
            )
            if r.ok == true {
                let title = r.task?.name ?? r.task?.title ?? "百度网盘分享"
                result = nil
                setMessage("已开启自动转存「\(title)」→ \(target)，\(intervalLabel(interval))检查一次；后台正在执行首次检查，结果会显示在下方任务列表。", false)
                onDone()
                await loadTasks(silent: true)
            } else {
                setMessage(r.error ?? "创建自动转存任务失败，请稍后重试", true)
            }
        } catch {
            setMessage(error.localizedDescription, true)
        }
        creating = false
    }

    private func loadTasks(silent: Bool = false) async {
        guard let api = app.api else {
            if !silent {
                tasksError = "还没有连接 NAS，请先在设置里配置服务器。"
                loadingTasks = false
            }
            return
        }
        if !silent && tasks.isEmpty {
            loadingTasks = true
            tasksError = nil
        }
        do {
            let r = try await api.panAutoTasks()
            if r.ok == false {
                if !silent { tasksError = r.error ?? "加载自动转存任务失败" }
            } else {
                tasks = r.tasks ?? []
                tasksError = nil
            }
        } catch {
            if !silent { tasksError = error.localizedDescription }
        }
        if !silent { loadingTasks = false }
    }

    private func runTask(_ t: PanAutoTask) async {
        guard busyTaskID == nil else { return }
        guard let api = app.api else {
            setMessage("还没有连接 NAS，请先在设置里配置服务器。", true)
            return
        }
        busyTaskID = t.id
        do {
            let r = try await api.panAutoRun(id: t.id)
            if r.ok == false {
                setMessage(r.error ?? "启动检查失败", true)
            } else {
                setMessage(r.msg ?? "已开始检查分享更新", false)
            }
            await loadTasks(silent: true)
        } catch {
            setMessage(error.localizedDescription, true)
        }
        busyTaskID = nil
    }

    private func toggleTask(_ t: PanAutoTask) async {
        guard busyTaskID == nil else { return }
        guard let api = app.api else {
            setMessage("还没有连接 NAS，请先在设置里配置服务器。", true)
            return
        }
        let next = !(t.enabled ?? true)
        busyTaskID = t.id
        do {
            let r = try await api.panAutoToggle(id: t.id, enabled: next)
            if r.ok == false {
                setMessage(r.error ?? "操作失败", true)
            } else {
                setMessage(next ? "已启用自动转存，后台会马上检查一次" : "已暂停自动检查，已有文件不受影响", false)
                await loadTasks(silent: true)
            }
        } catch {
            setMessage(error.localizedDescription, true)
        }
        busyTaskID = nil
    }

    private func removeTask(_ t: PanAutoTask) async {
        guard busyTaskID == nil else { return }
        guard let api = app.api else {
            setMessage("还没有连接 NAS，请先在设置里配置服务器。", true)
            return
        }
        busyTaskID = t.id
        deleteTarget = nil
        do {
            let r = try await api.panAutoDelete(id: t.id)
            if r.ok == false {
                setMessage(r.error ?? "删除失败", true)
            } else {
                tasks.removeAll { $0.id == t.id }
                setMessage("自动转存任务已删除，网盘里已经转存的文件不会被删除", false)
                onDone()
                await loadTasks(silent: true)
            }
        } catch {
            setMessage(error.localizedDescription, true)
        }
        busyTaskID = nil
    }
}

// MARK: - 目录选择

struct PanDirPickerSheet: View {
    @EnvironmentObject var app: AppState
    @Environment(\.dismiss) private var dismiss

    let initialDir: String
    let onPick: (String) -> Void

    @State private var path: String
    @State private var folders: [PanFile] = []
    @State private var loading = false
    @State private var loadError: String?
    @State private var showNewFolder = false
    @State private var newFolderName = ""

    init(initialDir: String, onPick: @escaping (String) -> Void) {
        let d = panNormalizeDir(initialDir)
        self.initialDir = d
        self.onPick = onPick
        _path = State(initialValue: d)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 12) {
                    pathCard
                    if let loadError {
                        errorCard(loadError)
                    }
                    if loading && folders.isEmpty {
                        VStack(spacing: 10) {
                            ProgressView()
                            Text("正在读取目录…")
                                .font(.system(size: 12.5))
                                .foregroundColor(Color.palMuted)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 44)
                        .cardBackground(padding: 14)
                    } else if folders.isEmpty {
                        VStack(spacing: 10) {
                            Image(systemName: "folder")
                                .font(.system(size: 30))
                                .foregroundColor(Color.palMuted.opacity(0.55))
                            Text("这里没有子文件夹")
                                .font(.system(size: 13.5, weight: .medium))
                                .foregroundColor(Color.palText)
                            Text("可以直接转存到当前目录，或新建一个文件夹。")
                                .font(.system(size: 12))
                                .foregroundColor(Color.palMuted)
                                .multilineTextAlignment(.center)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 30)
                        .cardBackground(padding: 14)
                    } else {
                        folderList
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
                .padding(.bottom, 8)
            }
            .scrollDismissesKeyboard(.interactively)
            .refreshable { await load() }
            .background(Color.palBg.ignoresSafeArea())
            .navigationTitle("选择转存目录")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button {
                        Task { await load() }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .disabled(loading)
                }
            }
            .safeAreaInset(edge: .bottom) {
                bottomBar
            }
            .task { await load() }
            .alert("新建文件夹", isPresented: $showNewFolder) {
                TextField("文件夹名称", text: $newFolderName)
                Button("取消", role: .cancel) { newFolderName = "" }
                Button("选择") { pickNewFolder() }
            } message: {
                Text("该文件夹会在转存时自动创建")
            }
        }
    }

    private var pathCard: some View {
        HStack(spacing: 10) {
            Button {
                Task { await go(panParentDir(path)) }
            } label: {
                Image(systemName: "chevron.left")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(path == "/" ? Color.palLine : Color.palBlue)
                    .frame(width: 30, height: 30)
                    .background(Circle().fill(Color.palField))
            }
            .buttonStyle(CardButtonStyle())
            .disabled(path == "/" || loading)

            VStack(alignment: .leading, spacing: 2) {
                Text(panDirName(path))
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundColor(Color.palText)
                    .lineLimit(1)
                Text(path)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundColor(Color.palMuted)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 0)

            if path != "/" {
                Button("根目录") {
                    Task { await go("/") }
                }
                .font(.system(size: 12, weight: .medium))
                .foregroundColor(Color.palBlue)
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .background(Capsule().fill(Color.palBlue.opacity(0.10)))
                .buttonStyle(CardButtonStyle())
            }
        }
        .cardBackground(padding: 12)
    }

    private func errorCard(_ text: String) -> some View {
        HStack(alignment: .top, spacing: 9) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 13))
                .foregroundColor(Color.palBad)
            Text(text)
                .font(.system(size: 12.5))
                .foregroundColor(Color.palBad)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Button("重试") {
                Task { await load() }
            }
            .font(.system(size: 12, weight: .semibold))
            .foregroundColor(Color.palBlue)
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.palBad.opacity(0.07)))
    }

    private var folderList: some View {
        VStack(spacing: 0) {
            ForEach(folders) { f in
                Button {
                    let next = f.path ?? panJoin(path, f.name ?? "")
                    Task { await go(next) }
                } label: {
                    HStack(spacing: 11) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .fill(Color.palBlue.opacity(0.10))
                                .frame(width: 34, height: 34)
                            Image(systemName: "folder.fill")
                                .font(.system(size: 14))
                                .foregroundColor(Color.palBlue)
                        }
                        Text(f.name ?? "未命名")
                            .font(.system(size: 13.5))
                            .foregroundColor(Color.palText)
                            .lineLimit(1)
                        Spacer(minLength: 4)
                        Image(systemName: "chevron.right")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundColor(Color.palLine)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                    .contentShape(Rectangle())
                }
                .buttonStyle(CardButtonStyle())
                if f.id != (folders.last?.id ?? -1) {
                    Divider().overlay(Color.palLine).padding(.leading, 58)
                }
            }
        }
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color.white))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Color.palLine.opacity(0.6), lineWidth: 0.6))
    }

    private var bottomBar: some View {
        VStack(spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "folder.fill")
                    .font(.system(size: 12))
                    .foregroundColor(Color.palBlue)
                Text(path)
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundColor(Color.palText)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 0)
            }
            HStack(spacing: 10) {
                PillButton(title: "新建文件夹", tint: .palBlue) {
                    newFolderName = ""
                    showNewFolder = true
                }
                .frame(width: 118)
                PillButton(title: "转存到这里", primary: true) {
                    onPick(panNormalizeDir(path))
                    dismiss()
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, 10)
        .padding(.bottom, 8)
        .background(
            Color.white
                .overlay(Rectangle().fill(Color.palLine.opacity(0.7)).frame(height: 0.6), alignment: .top)
                .ignoresSafeArea(edges: .bottom)
        )
    }

    private func load() async {
        guard let api = app.api else {
            loadError = "还没有连接 NAS，请先在设置里配置服务器。"
            folders = []
            loading = false
            return
        }
        loading = true
        loadError = nil
        do {
            let r = try await api.panList(panNormalizeDir(path))
            if r.ok == false {
                folders = []
                loadError = "读取目录失败，请检查百度网盘登录状态"
            } else {
                folders = (r.files ?? [])
                    .filter { $0.isDir }
                    .sorted { ($0.name ?? "") < ($1.name ?? "") }
            }
        } catch {
            folders = []
            loadError = error.localizedDescription
        }
        loading = false
    }

    private func go(_ target: String) async {
        let next = panNormalizeDir(target)
        if next == path && !folders.isEmpty { return }
        path = next
        folders = []
        await load()
    }

    private func pickNewFolder() {
        let name = newFolderName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name.count <= 50, !name.contains("/"), name != ".", name != ".." else {
            loadError = "文件夹名称不能为空、不能包含 /，且不能超过 50 个字"
            newFolderName = ""
            return
        }
        let target = panJoin(panNormalizeDir(path), name)
        onPick(target)
        dismiss()
    }
}

// MARK: - 路径与提取码辅助

private func panNormalizeDir(_ raw: String) -> String {
    var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    if s.isEmpty { return "/" }
    if !s.hasPrefix("/") { s = "/" + s }
    while s.contains("//") {
        s = s.replacingOccurrences(of: "//", with: "/")
    }
    if s.count > 1 && s.hasSuffix("/") {
        s.removeLast()
    }
    return s.isEmpty ? "/" : s
}

private func panDirName(_ raw: String) -> String {
    let s = panNormalizeDir(raw)
    if s == "/" { return "根目录" }
    let name = (s as NSString).lastPathComponent
    return name.isEmpty ? "根目录" : name
}

private func panJoin(_ dir: String, _ name: String) -> String {
    let d = panNormalizeDir(dir)
    let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
    if n.isEmpty { return d }
    return d == "/" ? "/" + n : d + "/" + n
}

private func panParentDir(_ raw: String) -> String {
    let s = panNormalizeDir(raw)
    if s == "/" { return "/" }
    let parent = (s as NSString).deletingLastPathComponent
    return parent.isEmpty ? "/" : panNormalizeDir(parent)
}

private func panExtractPwd(_ text: String) -> String? {
    let patterns = [
        "(?:\\?|&|\\\\?)pwd=([A-Za-z0-9]{4})",
        "提取码[:：]?\\s*([A-Za-z0-9]{4})",
    ]
    let ns = text as NSString
    let full = NSRange(location: 0, length: ns.length)
    for pattern in patterns {
        guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { continue }
        if let m = re.firstMatch(in: text, range: full), m.numberOfRanges > 1 {
            return ns.substring(with: m.range(at: 1))
        }
    }
    return nil
}