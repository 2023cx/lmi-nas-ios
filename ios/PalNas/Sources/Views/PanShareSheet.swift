import SwiftUI
import UIKit

/// 百度网盘分享转存：分步流程 —— 粘贴链接 → 解析弹窗确认内容 → 选择直接转存或设置定时任务。
struct PanShareSheet: View {
    @EnvironmentObject var app: AppState
    @Environment(\.dismiss) private var dismiss
    var onDone: () -> Void

    enum FlowStep: Equatable {
        case input
        case direct
        case auto
        case success
    }

    @State private var link = ""
    @State private var pwd = ""
    @State private var name = ""
    @State private var dir = "/"
    @State private var dirHistory: [String] = []
    @State private var dirTouched = false
    @State private var interval = 60
    @State private var inspecting = false
    @State private var submitting = false
    @State private var result: PanShareInspect?
    @State private var flow: FlowStep = .input
    @State private var showChoice = false
    @State private var showDirPicker = false
    @State private var showTaskList = false
    @State private var message: String?
    @State private var messageIsError = false
    @State private var directResult: PanShareTransfer?
    @State private var autoResult: PanAutoTask?
    @State private var autoInterval = 60

    private let intervalChoices = [10, 30, 60, 360, 1440]

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 14) {
                    heroCard
                    switch flow {
                    case .input:
                        inputCard
                        if let message {
                            messageBanner
                        }
                    case .direct:
                        if let r = result {
                            shareSummaryCard(r)
                            directCard
                        }
                        if let message {
                            messageBanner
                        }
                    case .auto:
                        if let r = result {
                            shareSummaryCard(r)
                            autoOptionsCard
                        }
                        if let message {
                            messageBanner
                        }
                    case .success:
                        successCard
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
                .padding(.bottom, 10)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(Color.palBg.ignoresSafeArea())
            .navigationTitle("分享转存")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button(flow == .input ? "取消" : "完成") {
                        if flow != .input {
                            onDone()
                        }
                        dismiss()
                    }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button {
                        showTaskList = true
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "clock.arrow.circlepath")
                            Text("任务")
                        }
                        .font(.system(size: 13, weight: .medium))
                    }
                    .accessibilityLabel("自动转存任务")
                }
            }
            .sheet(isPresented: $showChoice) {
                if let r = result {
                    choiceSheet(r)
                        .environmentObject(app)
                }
            }
            .sheet(isPresented: $showDirPicker) {
                PanDirPickerSheet(initialDir: dir) { picked in
                    dir = panNormalizeDir(picked)
                    dirTouched = true
                }
                .environmentObject(app)
            }
            .sheet(isPresented: $showTaskList) {
                PanAutoTaskListSheet {
                    onDone()
                }
                .environmentObject(app)
            }
            .task {
                await loadDirHistory()
            }
        }
    }

    // MARK: - 顶部说明

    private var heroSubtitle: String {
        switch flow {
        case .input:
            return "粘贴分享链接并解析，然后选择直接转存或设置定时任务"
        case .direct:
            return "确认保存目录，只执行这一次转存"
        case .auto:
            return "设置保存目录和检查间隔，NAS 后台自动追更新增文件"
        case .success:
            return "处理完成"
        }
    }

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
                    Image(systemName: "link.badge.plus")
                        .font(.system(size: 21, weight: .semibold))
                        .foregroundColor(.white)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text("百度网盘分享")
                        .font(.system(size: 17, weight: .bold))
                        .foregroundColor(.white)
                    Text(heroSubtitle)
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

    // MARK: - 第一步：输入链接

    private var canInspect: Bool {
        !inspecting && !link.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var inputCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("粘贴分享链接")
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

            PillButton(title: "解析分享链接", primary: true, busy: inspecting) {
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

    // MARK: - 解析结果弹窗

    private func choiceSheet(_ r: PanShareInspect) -> some View {
        let files = r.files ?? []
        let shown = Array(files.prefix(8))
        return NavigationStack {
            ScrollView {
                VStack(spacing: 14) {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack(alignment: .top, spacing: 10) {
                            ZStack {
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .fill(Color.palBlue.opacity(0.10))
                                    .frame(width: 40, height: 40)
                                Image(systemName: "shippingbox.fill")
                                    .font(.system(size: 16))
                                    .foregroundColor(Color.palBlue)
                            }
                            VStack(alignment: .leading, spacing: 3) {
                                Text(r.title ?? "百度网盘分享")
                                    .font(.system(size: 15, weight: .semibold))
                                    .foregroundColor(Color.palText)
                                    .lineLimit(2)
                                Text("识别成功 · 根目录共 \(r.total ?? files.count) 项")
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
                            Text("还有 \(files.count - shown.count) 项未展开，转存时会一并处理")
                                .font(.system(size: 11))
                                .foregroundColor(Color.palMuted)
                        }
                    }
                    .cardBackground(padding: 14)

                    VStack(alignment: .leading, spacing: 12) {
                        Text("你想怎么处理这个分享？")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundColor(Color.palText)

                        PillButton(title: "直接转存", primary: true) {
                            showChoice = false
                            chooseFlow(.direct)
                        }
                        PillButton(title: "设置定时任务", primary: false) {
                            showChoice = false
                            chooseFlow(.auto)
                        }

                        Button {
                            showChoice = false
                        } label: {
                            Text("取消，返回修改链接")
                                .font(.system(size: 13, weight: .medium))
                                .foregroundColor(Color.palMuted)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 6)
                        }
                        .buttonStyle(CardButtonStyle())
                    }
                    .cardBackground(padding: 14)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
            }
            .background(Color.palBg.ignoresSafeArea())
            .navigationTitle("识别到分享内容")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("取消") {
                        showChoice = false
                    }
                }
            }
        }
    }

    private func chooseFlow(_ step: FlowStep) {
        message = nil
        messageIsError = false
        flow = step
    }

    // MARK: - 分享摘要

    private func shareSummaryCard(_ r: PanShareInspect) -> some View {
        let files = r.files ?? []
        return HStack(alignment: .top, spacing: 10) {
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
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundColor(Color.palText)
                    .lineLimit(2)
                Text("已识别 · 根目录共 \(r.total ?? files.count) 项")
                    .font(.system(size: 11.5))
                    .foregroundColor(Color.palOk)
            }
            Spacer(minLength: 0)
            Button("重新选择") {
                message = nil
                showChoice = true
            }
            .font(.system(size: 11.5, weight: .medium))
            .foregroundColor(Color.palBlue)
            .buttonStyle(CardButtonStyle())
        }
        .cardBackground(padding: 14)
    }

    // MARK: - 第二步 A：直接转存

    private var directCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("直接转存")
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(Color.palText)
            Text("只执行这一次转存，不会创建定时任务。")
                .font(.system(size: 11.5))
                .foregroundColor(Color.palMuted)

            directoryPickerButton

            dirQuickChips

            Text("目标：\(panNormalizeDir(dir))")
                .font(.system(size: 11, design: .monospaced))
                .foregroundColor(Color.palMuted)
                .lineLimit(1)
                .truncationMode(.middle)

            PillButton(title: "确认直接转存", primary: true, busy: submitting) {
                Task { await directTransfer() }
            }
            .opacity(submitting ? 0.72 : 1)
            .disabled(submitting)
        }
        .cardBackground(padding: 14)
    }

    // MARK: - 第二步 B：设置定时任务

    private var autoOptionsCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("设置定时任务")
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(Color.palText)
            Text("保存后 NAS 会按间隔检查分享更新，只转存分享里的新增文件，不转存文件夹，已转存过的自动跳过。")
                .font(.system(size: 11.5))
                .foregroundColor(Color.palMuted)
                .fixedSize(horizontal: false, vertical: true)

            directoryPickerButton

            dirQuickChips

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

            Text("目标：\(panNormalizeDir(dir)) · \(intervalLabel(interval))检查一次")
                .font(.system(size: 11, design: .monospaced))
                .foregroundColor(Color.palMuted)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)

            PillButton(title: "开启自动转存", primary: true, busy: submitting) {
                Task { await createAutoTask() }
            }
            .opacity(submitting ? 0.72 : 1)
            .disabled(submitting)
        }
        .cardBackground(padding: 14)
    }

    private var directoryPickerButton: some View {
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
    }

    private var dirQuickChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                quickDirChip("根目录", "/")
                ForEach(dirHistory, id: \.self) { p in
                    quickDirChip(p, p)
                }
            }
        }
    }

    private func quickDirChip(_ title: String, _ path: String) -> some View {
        let active = panNormalizeDir(dir) == panNormalizeDir(path)
        return Button {
            dir = panNormalizeDir(path)
            dirTouched = true
        } label: {
            Text(title)
                .font(.system(size: 11.5, weight: .medium))
                .lineLimit(1)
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

    // MARK: - 完成页

    @ViewBuilder
    private var successCard: some View {
        if let d = directResult {
            VStack(spacing: 14) {
                successHeader(title: "转存完成", subtitle: d.msg ?? "已转存到 \(d.dir ?? panNormalizeDir(dir))", icon: "checkmark.circle.fill", color: Color.palOk)
                VStack(spacing: 0) {
                    successInfoRow(icon: "folder.fill", label: "保存位置", value: d.dir ?? panNormalizeDir(dir))
                    Divider().overlay(Color.palLine)
                    successInfoRow(icon: "doc.on.doc.fill", label: "转存数量", value: "\(d.count ?? 0) 项")
                }
                .padding(.horizontal, 12)
                .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.palField))
                successActions
            }
            .cardBackground(padding: 16)
        } else if let a = autoResult {
            VStack(spacing: 14) {
                successHeader(title: "自动转存已开启", subtitle: "后台正在执行首次检查，结果可以在「自动转存任务」里查看", icon: "checkmark.circle.fill", color: Color.palBlue)
                VStack(spacing: 0) {
                    successInfoRow(icon: "shippingbox.fill", label: "任务名称", value: a.name ?? a.title ?? "百度网盘分享")
                    Divider().overlay(Color.palLine)
                    successInfoRow(icon: "folder.fill", label: "保存位置", value: a.dir ?? panNormalizeDir(dir))
                    Divider().overlay(Color.palLine)
                    successInfoRow(icon: "timer", label: "检查间隔", value: intervalLabel(autoInterval))
                }
                .padding(.horizontal, 12)
                .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.palField))
                successActions
            }
            .cardBackground(padding: 16)
        } else {
            Text("已完成")
                .font(.system(size: 13))
                .foregroundColor(Color.palMuted)
                .cardBackground(padding: 14)
        }
    }

    private func successHeader(title: String, subtitle: String, icon: String, color: Color) -> some View {
        VStack(spacing: 8) {
            ZStack {
                Circle()
                    .fill(color.opacity(0.12))
                    .frame(width: 68, height: 68)
                Image(systemName: icon)
                    .font(.system(size: 32))
                    .foregroundColor(color)
            }
            Text(title)
                .font(.system(size: 17, weight: .bold))
                .foregroundColor(Color.palText)
            Text(subtitle)
                .font(.system(size: 12.5))
                .foregroundColor(Color.palMuted)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var successActions: some View {
        VStack(spacing: 8) {
            PillButton(title: "查看自动转存任务", primary: false) {
                showTaskList = true
            }
            PillButton(title: "再处理一个链接", primary: true) {
                resetForAnother()
            }
        }
    }

    private func successInfoRow(icon: String, label: String, value: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 13))
                .foregroundColor(Color.palBlue)
                .frame(width: 20)
            Text(label)
                .font(.system(size: 12))
                .foregroundColor(Color.palMuted)
            Spacer(minLength: 10)
            Text(value)
                .font(.system(size: 12, weight: .medium, design: .monospaced))
                .foregroundColor(Color.palText)
                .lineLimit(2)
                .multilineTextAlignment(.trailing)
        }
        .padding(.vertical, 11)
    }

    // MARK: - 动作

    private func setMessage(_ text: String, _ isError: Bool) {
        message = text
        messageIsError = isError
    }

    private func mergeDirHistory(_ dirs: [String]) {
        var merged: [String] = []
        for raw in dirs + dirHistory {
            let p = panNormalizeDir(raw)
            if p != "/" && !merged.contains(p) {
                merged.append(p)
            }
        }
        dirHistory = Array(merged.prefix(12))
    }

    private func loadDirHistory() async {
        guard let api = app.api else { return }
        do {
            let r = try await api.panShareDirs()
            if r.ok == true {
                mergeDirHistory(r.dirs ?? [])
                if !dirTouched {
                    dir = panNormalizeDir(dirHistory.first ?? "/")
                }
            }
        } catch {
            // 历史目录不是关键数据，加载失败时保留根目录可用
        }
    }

    private func resetForAnother() {
        link = ""
        pwd = ""
        name = ""
        dir = panNormalizeDir(dirHistory.first ?? "/")
        dirTouched = false
        interval = 60
        result = nil
        directResult = nil
        autoResult = nil
        message = nil
        messageIsError = false
        inspecting = false
        submitting = false
        flow = .input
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
                let files = r.files ?? []
                if files.isEmpty {
                    setMessage("分享里没有可转存的文件", true)
                } else {
                    result = r
                    if let dirs = r.dirs { mergeDirHistory(dirs) }
                    if !dirTouched {
                        dir = panNormalizeDir(r.dir_suggest ?? dirHistory.first ?? "/")
                    }
                    showChoice = true
                }
            } else {
                setMessage(r.error ?? "解析分享失败，请检查链接或提取码", true)
            }
        } catch {
            setMessage(error.localizedDescription, true)
        }
        inspecting = false
    }

    private func directTransfer() async {
        guard let r = result, let token = r.share_token, !token.isEmpty else {
            setMessage("请先解析分享链接", true)
            return
        }
        guard let api = app.api else {
            setMessage("还没有连接 NAS，请先在设置里配置服务器。", true)
            return
        }
        let target = panNormalizeDir(dir)
        submitting = true
        message = nil
        do {
            let t = try await api.panShareTransfer(token: token, dir: target)
            if t.ok == true {
                directResult = t
                autoResult = nil
                result = nil
                message = nil
                flow = .success
                await loadDirHistory()
                onDone()
            } else {
                setMessage(t.error ?? "转存失败，请稍后重试", true)
            }
        } catch {
            setMessage(error.localizedDescription, true)
        }
        submitting = false
    }

    private func createAutoTask() async {
        let url = link.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !url.isEmpty else {
            setMessage("请先粘贴百度网盘分享链接或分享文案", true)
            flow = .input
            return
        }
        guard let api = app.api else {
            setMessage("还没有连接 NAS，请先在设置里配置服务器。", true)
            return
        }
        let target = panNormalizeDir(dir)
        let chosenInterval = interval
        submitting = true
        message = nil
        do {
            let r = try await api.panAutoSave(
                url: url,
                pwd: pwd.trimmingCharacters(in: .whitespacesAndNewlines),
                dir: target,
                name: name.trimmingCharacters(in: .whitespacesAndNewlines),
                interval: chosenInterval,
                enabled: true
            )
            if r.ok == true {
                autoResult = r.task
                directResult = nil
                autoInterval = chosenInterval
                result = nil
                message = nil
                flow = .success
                await loadDirHistory()
                onDone()
            } else {
                setMessage(r.error ?? "创建自动转存任务失败，请稍后重试", true)
            }
        } catch {
            setMessage(error.localizedDescription, true)
        }
        submitting = false
    }

    private func intervalLabel(_ m: Int) -> String {
        if m >= 1440 && m % 1440 == 0 { return "每 \(m / 1440) 天" }
        if m >= 60 && m % 60 == 0 { return "每 \(m / 60) 小时" }
        return "每 \(m) 分钟"
    }
}

// MARK: - 自动转存任务列表

private struct PanGlassBackdrop: View {
    var body: some View {
        ZStack {
            Color(red: 0.93, green: 0.955, blue: 1.0)
                .ignoresSafeArea()
            LinearGradient(colors: [
                Color(red: 0.88, green: 0.93, blue: 1.0),
                Color(red: 0.97, green: 0.96, blue: 1.0),
                Color(red: 0.90, green: 0.98, blue: 0.99)
            ], startPoint: .topLeading, endPoint: .bottomTrailing)
                .ignoresSafeArea()
            Circle()
                .fill(Color.palBlue.opacity(0.20))
                .frame(width: 330, height: 330)
                .blur(radius: 90)
                .offset(x: -130, y: -290)
            Circle()
                .fill(Color(red: 0.55, green: 0.44, blue: 0.98).opacity(0.15))
                .frame(width: 300, height: 300)
                .blur(radius: 95)
                .offset(x: 150, y: 140)
            Circle()
                .fill(Color(red: 0.18, green: 0.78, blue: 0.88).opacity(0.13))
                .frame(width: 260, height: 260)
                .blur(radius: 90)
                .offset(x: -110, y: 390)
        }
    }
}

private struct PanGlassCardModifier: ViewModifier {
    var radius: CGFloat = 22
    var padding: CGFloat = 15

    func body(content: Content) -> some View {
        content
            .padding(padding)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: radius, style: .continuous))
            .background(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .fill(Color.white.opacity(0.30))
            )
            .overlay(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .stroke(
                        LinearGradient(colors: [Color.white.opacity(0.95), Color.white.opacity(0.24)],
                                       startPoint: .topLeading, endPoint: .bottomTrailing),
                        lineWidth: 1
                    )
            )
            .shadow(color: Color(red: 0.16, green: 0.25, blue: 0.45).opacity(0.10),
                    radius: 20, x: 0, y: 10)
    }
}

private extension View {
    func panGlassCard(radius: CGFloat = 22, padding: CGFloat = 15) -> some View {
        modifier(PanGlassCardModifier(radius: radius, padding: padding))
    }

    func panGlassField(minHeight: CGFloat = 44) -> some View {
        self
            .font(.system(size: 13.5))
            .foregroundColor(Color.palText)
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .frame(minHeight: minHeight, alignment: .leading)
            .background(Color.white.opacity(0.52), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(Color.white.opacity(0.88), lineWidth: 0.8)
            )
    }
}

struct PanAutoTaskListSheet: View {
    @EnvironmentObject var app: AppState
    @Environment(\.dismiss) private var dismiss
    var onChanged: () -> Void = {}

    @State private var tasks: [PanAutoTask] = []
    @State private var loading = false
    @State private var errorText: String?
    @State private var busyID: String?
    @State private var replacingID: String?
    @State private var alertText: String?
    @State private var deleteTarget: PanAutoTask?
    @State private var showDeleteConfirm = false
    @State private var editTarget: PanAutoTask?

    var body: some View {
        NavigationStack {
            ZStack {
                PanGlassBackdrop()
                ScrollView {
                    VStack(spacing: 14) {
                        summaryHeader
                        if loading && tasks.isEmpty {
                            loadingCard
                        } else if let err = errorText, tasks.isEmpty {
                            errorCard(err)
                        } else if tasks.isEmpty {
                            emptyCard
                        } else {
                            ForEach(tasks) { t in
                                taskCard(t)
                            }
                            if let err = errorText {
                                errorCard(err)
                            }
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.top, 10)
                    .padding(.bottom, 24)
                }
                .scrollDismissesKeyboard(.interactively)
                .refreshable { await loadTasks() }
            }
            .navigationTitle("自动转存任务")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(.ultraThinMaterial, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("关闭") { dismiss() }
                        .font(.system(size: 14, weight: .medium))
                        .foregroundColor(Color.palBlue)
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button {
                        Task { await loadTasks() }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundColor(Color.palBlue)
                            .frame(width: 32, height: 32)
                            .background(.ultraThinMaterial, in: Circle())
                            .overlay(Circle().stroke(Color.white.opacity(0.8), lineWidth: 0.8))
                    }
                    .disabled(loading)
                }
            }
            .task {
                await loadTasks()
                while !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: 2_500_000_000)
                    await loadTasks(silent: true)
                }
            }
            .sheet(item: $editTarget) { t in
                PanAutoTaskEditSheet(task: t) {
                    onChanged()
                    Task { await loadTasks(silent: true) }
                }
                .environmentObject(app)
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
            .alert("替换分享链接", isPresented: Binding(
                get: { alertText != nil },
                set: { if !$0 { alertText = nil } }
            )) {
                Button("好", role: .cancel) {}
            } message: {
                Text(alertText ?? "")
            }
        }
    }

    // MARK: - 顶部概览

    private var summaryHeader: some View {
        let total = tasks.count
        let active = tasks.filter { $0.enabled ?? true }.count
        let issues = tasks.filter { ($0.enabled ?? true) && $0.last_status == "error" }.count
        let files = tasks.reduce(0) { $0 + ($1.total_transferred ?? 0) }
        return VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(LinearGradient(colors: [Color.palBlue, Color.palBlueSoft],
                                             startPoint: .topLeading, endPoint: .bottomTrailing))
                        .frame(width: 46, height: 46)
                        .shadow(color: Color.palBlue.opacity(0.28), radius: 8, y: 4)
                    Image(systemName: "arrow.triangle.2.circlepath")
                        .font(.system(size: 18, weight: .bold))
                        .foregroundColor(.white)
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text("自动追更中心")
                        .font(.system(size: 16, weight: .bold))
                        .foregroundColor(Color.palText)
                    Text("\(active) 个任务自动运行中 · 共 \(total) 个任务")
                        .font(.system(size: 11.5))
                        .foregroundColor(Color.palMuted)
                }
                Spacer(minLength: 0)
            }
            HStack(spacing: 9) {
                statTile("累计文件", value: files, icon: "doc.on.doc.fill", color: Color.palBlue)
                statTile("运行中", value: active, icon: "bolt.fill", color: Color.palOk)
                statTile("待处理", value: issues, icon: "exclamationmark.triangle.fill",
                         color: issues > 0 ? Color.palBad : Color.palMuted)
            }
        }
        .panGlassCard(radius: 26, padding: 16)
    }

    private func statTile(_ title: String, value: Int, icon: String, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.system(size: 9.5, weight: .semibold))
                Text(title)
                    .font(.system(size: 10.5, weight: .medium))
            }
            .foregroundColor(Color.palMuted)
            Text("\(value)")
                .font(.system(size: 19, weight: .bold, design: .rounded))
                .foregroundColor(color)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 10)
        .padding(.vertical, 9)
        .background(Color.white.opacity(0.36), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(Color.white.opacity(0.78), lineWidth: 0.7)
        )
    }

    // MARK: - 空态 / 加载 / 错误

    private var loadingCard: some View {
        VStack(spacing: 10) {
            ProgressView()
            Text("正在读取自动转存任务…")
                .font(.system(size: 12.5))
                .foregroundColor(Color.palMuted)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 34)
        .panGlassCard(radius: 22, padding: 14)
    }

    private var emptyCard: some View {
        VStack(spacing: 10) {
            ZStack {
                Circle()
                    .fill(LinearGradient(colors: [Color.palBlue.opacity(0.16), Color.palBlueSoft.opacity(0.08)],
                                         startPoint: .topLeading, endPoint: .bottomTrailing))
                    .frame(width: 64, height: 64)
                Image(systemName: "tray")
                    .font(.system(size: 26, weight: .medium))
                    .foregroundColor(Color.palBlue.opacity(0.8))
            }
            Text("还没有自动转存任务")
                .font(.system(size: 14, weight: .semibold))
                .foregroundColor(Color.palText)
            Text("在分享页解析链接后选择「设置定时任务」即可添加。")
                .font(.system(size: 12))
                .foregroundColor(Color.palMuted)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 28)
        .panGlassCard(radius: 22, padding: 14)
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
            Button("重试") { Task { await loadTasks() } }
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(Color.palBlue)
        }
        .padding(12)
        .background(Color.palBad.opacity(0.07), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(Color.palBad.opacity(0.16), lineWidth: 0.7)
        )
    }

    // MARK: - 任务卡片

    private func taskCard(_ t: PanAutoTask) -> some View {
        let busy = busyID == t.id
        let st = busy ? ("处理中…", Color.palBlue) : taskState(t)
        let enabled = t.enabled ?? true
        let title = t.name ?? t.title ?? "未命名分享"
        let targetDir = t.dir ?? "/"
        let every = intervalLabel(t.interval ?? 60)
        let lastMsg = t.last_msg ?? "等待首次检查…"
        let isError = t.last_status == "error"
        var nextText = "等待首次检查"
        if enabled, let next = t.next_run, next > 0 {
            nextText = "下次 " + shortClock(next)
        } else if !enabled {
            nextText = "已暂停检查"
        }
        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 11) {
                ZStack {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(LinearGradient(colors: [Color.palBlue.opacity(0.20), Color.palBlueSoft.opacity(0.13)],
                                             startPoint: .topLeading, endPoint: .bottomTrailing))
                        .frame(width: 40, height: 40)
                        .overlay(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .stroke(Color.white.opacity(0.85), lineWidth: 0.8)
                        )
                    Image(systemName: "arrow.triangle.2.circlepath")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundColor(Color.palBlue)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text(title)
                        .font(.system(size: 15, weight: .bold))
                        .foregroundColor(Color.palText)
                        .lineLimit(2)
                    if let shareTitle = t.title, shareTitle != title, !shareTitle.isEmpty {
                        Text(shareTitle)
                            .font(.system(size: 11))
                            .foregroundColor(Color.palMuted)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 4)
                statusBadge(st.0, color: st.1)
            }

            HStack(spacing: 9) {
                Image(systemName: "folder.fill")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(Color.palBlue)
                    .frame(width: 20)
                VStack(alignment: .leading, spacing: 2) {
                    Text("保存目录")
                        .font(.system(size: 9.5, weight: .medium))
                        .foregroundColor(Color.palMuted)
                    Text(targetDir)
                        .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                        .foregroundColor(Color.palText)
                        .lineLimit(2)
                        .truncationMode(.middle)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 9)
            .background(Color.white.opacity(0.34), in: RoundedRectangle(cornerRadius: 13, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 13, style: .continuous)
                    .stroke(Color.white.opacity(0.76), lineWidth: 0.7)
            )

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 7) {
                    infoPill(icon: "clock.fill", text: "\(every)检查", color: Color.palBlue)
                    infoPill(icon: "hourglass", text: nextText, color: enabled ? Color.palMuted : Color.palMuted)
                    if let total = t.total_transferred, total > 0 {
                        infoPill(icon: "checkmark.seal.fill", text: "累计 \(total) 个文件", color: Color.palOk)
                    }
                    if busy {
                        ProgressView()
                            .scaleEffect(0.7)
                            .tint(st.1)
                    }
                }
            }

            HStack(alignment: .top, spacing: 8) {
                Image(systemName: isError ? "exclamationmark.triangle.fill" : "info.circle.fill")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(isError ? Color.palBad : st.1)
                    .padding(.top, 1)
                Text(lastMsg)
                    .font(.system(size: 11.5))
                    .foregroundColor(isError ? Color.palBad : Color.palMuted)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 4)
                if isError {
                    Button {
                        Task { await replaceLink(t) }
                    } label: {
                        HStack(spacing: 4) {
                            if replacingID == t.id {
                                ProgressView()
                                    .scaleEffect(0.62)
                                    .tint(.white)
                                Text("读取中")
                            } else {
                                Image(systemName: "doc.on.clipboard")
                                    .font(.system(size: 10, weight: .semibold))
                                Text("替换")
                            }
                        }
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundColor(.white)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(
                            LinearGradient(colors: [Color.palBlue, Color.palBlueSoft],
                                           startPoint: .leading, endPoint: .trailing),
                            in: Capsule()
                        )
                        .shadow(color: Color.palBlue.opacity(0.22), radius: 5, x: 0, y: 2)
                    }
                    .buttonStyle(CardButtonStyle())
                    .disabled(busyID != nil || (t.running ?? false))
                    .accessibilityLabel("从剪贴板替换分享链接")
                    .fixedSize()
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background((isError ? Color.palBad : st.1).opacity(0.075),
                        in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke((isError ? Color.palBad : st.1).opacity(0.13), lineWidth: 0.6)
            )

            HStack(spacing: 7) {
                actionPill("立即检查", icon: "arrow.clockwise", color: Color.palBlue, disabled: busy) {
                    Task { await runTask(t) }
                }
                actionPill("编辑", icon: "square.and.pencil", color: Color(red: 0.37, green: 0.32, blue: 0.85), disabled: busy) {
                    editTarget = t
                }
                actionPill(enabled ? "暂停" : "启用",
                           icon: enabled ? "pause.fill" : "play.fill",
                           color: enabled ? Color.palMuted : Color.palOk,
                           disabled: busy) {
                    Task { await toggleTask(t) }
                }
                Spacer(minLength: 0)
                iconAction("trash.fill", color: Color.palBad, disabled: busy) {
                    deleteTarget = t
                    showDeleteConfirm = true
                }
            }
        }
        .panGlassCard(radius: 24, padding: 15)
    }

    private func statusBadge(_ title: String, color: Color) -> some View {
        HStack(spacing: 5) {
            Circle()
                .fill(color)
                .frame(width: 5.5, height: 5.5)
                .shadow(color: color.opacity(0.55), radius: 3)
            Text(title)
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundColor(color)
                .lineLimit(1)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 5)
        .background(color.opacity(0.11), in: Capsule())
        .overlay(Capsule().stroke(color.opacity(0.18), lineWidth: 0.6))
        .fixedSize()
    }

    private func infoPill(icon: String, text: String, color: Color) -> some View {
        HStack(spacing: 4) {
            Image(systemName: icon)
                .font(.system(size: 9.5, weight: .semibold))
            Text(text)
                .font(.system(size: 10.5, weight: .medium))
                .lineLimit(1)
        }
        .foregroundColor(color)
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(color.opacity(0.085), in: Capsule())
        .overlay(Capsule().stroke(color.opacity(0.12), lineWidth: 0.5))
    }

    private func actionPill(_ title: String, icon: String, color: Color,
                            disabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.system(size: 10, weight: .semibold))
                Text(title)
                    .font(.system(size: 11.5, weight: .semibold))
                    .lineLimit(1)
            }
            .foregroundColor(color)
            .padding(.horizontal, 9)
            .padding(.vertical, 7)
            .background(color.opacity(0.11), in: Capsule())
            .overlay(Capsule().stroke(color.opacity(0.16), lineWidth: 0.6))
        }
        .buttonStyle(CardButtonStyle())
        .disabled(disabled)
    }

    private func iconAction(_ icon: String, color: Color, disabled: Bool,
                            action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundColor(color)
                .frame(width: 30, height: 30)
                .background(color.opacity(0.11), in: Circle())
                .overlay(Circle().stroke(color.opacity(0.16), lineWidth: 0.6))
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

    private func loadTasks(silent: Bool = false) async {
        guard let api = app.api else {
            if !silent {
                errorText = "还没有连接 NAS，请先在设置里配置服务器。"
                loading = false
            }
            return
        }
        if !silent && tasks.isEmpty {
            loading = true
            errorText = nil
        }
        do {
            let r = try await api.panAutoTasks()
            if r.ok == false {
                if !silent { errorText = r.error ?? "加载自动转存任务失败" }
            } else {
                tasks = r.tasks ?? []
                errorText = nil
            }
        } catch {
            if !silent { errorText = error.localizedDescription }
        }
        if !silent { loading = false }
    }

    private func runTask(_ t: PanAutoTask) async {
        guard busyID == nil else { return }
        guard let api = app.api else {
            errorText = "还没有连接 NAS，请先在设置里配置服务器。"
            return
        }
        busyID = t.id
        do {
            let r = try await api.panAutoRun(id: t.id)
            if r.ok == false { errorText = r.error ?? "启动检查失败" }
            await loadTasks(silent: true)
        } catch {
            errorText = error.localizedDescription
        }
        busyID = nil
    }

    private func replaceLink(_ t: PanAutoTask) async {
        guard busyID == nil, !(t.running ?? false) else { return }
        let raw = (UIPasteboard.general.string ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else {
            alertText = "剪贴板里没有内容，请先复制新的百度网盘分享链接和提取码。"
            return
        }
        let lower = raw.lowercased()
        let isBaidu = lower.contains("pan.baidu.com") || lower.contains("yun.baidu.com")
            || lower.contains("baidu.com/s/") || lower.contains("baidu.com/share/")
        guard isBaidu else {
            alertText = "剪贴板里没有识别到百度网盘分享链接，请复制新的分享链接后再试。"
            return
        }
        guard let api = app.api else {
            alertText = "还没有连接 NAS，请先在设置里配置服务器。"
            return
        }
        busyID = t.id
        replacingID = t.id
        let pastedPwd = panExtractPwd(raw) ?? ""
        do {
            let r = try await api.panAutoSave(
                id: t.id,
                url: raw,
                pwd: pastedPwd,
                dir: panNormalizeDir(t.dir ?? "/"),
                name: t.name ?? "",
                interval: t.interval ?? 60,
                enabled: true
            )
            if r.ok == true {
                if let updated = r.task,
                   let i = tasks.firstIndex(where: { $0.id == updated.id }) {
                    tasks[i] = updated
                }
                onChanged()
                await loadTasks(silent: true)
            } else {
                alertText = r.error ?? "替换链接失败，请检查新链接或提取码"
            }
        } catch {
            alertText = error.localizedDescription
        }
        replacingID = nil
        busyID = nil
    }

    private func toggleTask(_ t: PanAutoTask) async {
        guard busyID == nil else { return }
        guard let api = app.api else {
            errorText = "还没有连接 NAS，请先在设置里配置服务器。"
            return
        }
        let next = !(t.enabled ?? true)
        busyID = t.id
        do {
            let r = try await api.panAutoToggle(id: t.id, enabled: next)
            if r.ok == false { errorText = r.error ?? "操作失败" }
            await loadTasks(silent: true)
        } catch {
            errorText = error.localizedDescription
        }
        busyID = nil
    }

    private func removeTask(_ t: PanAutoTask) async {
        guard busyID == nil else { return }
        guard let api = app.api else {
            errorText = "还没有连接 NAS，请先在设置里配置服务器。"
            return
        }
        busyID = t.id
        deleteTarget = nil
        do {
            let r = try await api.panAutoDelete(id: t.id)
            if r.ok == false {
                errorText = r.error ?? "删除失败"
            } else {
                tasks.removeAll { $0.id == t.id }
                onChanged()
                await loadTasks(silent: true)
            }
        } catch {
            errorText = error.localizedDescription
        }
        busyID = nil
    }
}

// MARK: - 编辑自动转存任务

struct PanAutoTaskEditSheet: View {
    @EnvironmentObject var app: AppState
    @Environment(\.dismiss) private var dismiss

    let task: PanAutoTask
    var onSaved: () -> Void = {}

    @State private var name: String
    @State private var url: String
    @State private var pwd: String
    @State private var dir: String
    @State private var interval: Int
    @State private var enabled: Bool
    @State private var dirHistory: [String] = []
    @State private var showDirPicker = false
    @State private var saving = false
    @State private var errorText: String?

    private let intervalChoices = [10, 30, 60, 180, 360, 720, 1440]

    init(task: PanAutoTask, onSaved: @escaping () -> Void = {}) {
        self.task = task
        self.onSaved = onSaved
        _name = State(initialValue: task.name ?? task.title ?? "")
        _url = State(initialValue: task.url ?? "")
        _pwd = State(initialValue: task.pwd ?? "")
        _dir = State(initialValue: panNormalizeDir(task.dir ?? "/"))
        _interval = State(initialValue: task.interval ?? 60)
        _enabled = State(initialValue: task.enabled ?? true)
    }

    private var canSave: Bool {
        !saving && !url.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        NavigationStack {
            ZStack {
                PanGlassBackdrop()
                ScrollView {
                    VStack(spacing: 14) {
                        editHeader
                        basicCard
                        directoryCard
                        scheduleCard
                        if let errorText {
                            errorBanner(errorText)
                        }
                        saveButton
                    }
                    .padding(.horizontal, 14)
                    .padding(.top, 10)
                    .padding(.bottom, 24)
                }
                .scrollDismissesKeyboard(.interactively)
            }
            .navigationTitle("编辑任务")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(.ultraThinMaterial, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("取消") { dismiss() }
                        .font(.system(size: 14, weight: .medium))
                        .foregroundColor(Color.palMuted)
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("保存") {
                        Task { await save() }
                    }
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(Color.palBlue)
                    .disabled(!canSave)
                }
            }
            .sheet(isPresented: $showDirPicker) {
                PanDirPickerSheet(initialDir: dir) { picked in
                    dir = panNormalizeDir(picked)
                }
                .environmentObject(app)
            }
            .task { await loadDirs() }
        }
    }

    private var editHeader: some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(LinearGradient(colors: [Color(red: 0.37, green: 0.32, blue: 0.85), Color.palBlue],
                                         startPoint: .topLeading, endPoint: .bottomTrailing))
                    .frame(width: 44, height: 44)
                    .shadow(color: Color.palBlue.opacity(0.25), radius: 8, y: 4)
                Image(systemName: "square.and.pencil")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundColor(.white)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text("任务配置")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundColor(Color.palText)
                Text("修改后保存立即生效，启用状态下会马上检查一次分享")
                    .font(.system(size: 11))
                    .foregroundColor(Color.palMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .panGlassCard(radius: 22, padding: 14)
    }

    private var basicCard: some View {
        VStack(alignment: .leading, spacing: 11) {
            sectionTitle(icon: "text.badge.checkmark", title: "任务信息")
            fieldLabel("任务名称")
            TextField("例如：X-仙逆", text: $name)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .panGlassField()
            fieldLabel("分享链接")
            TextField("粘贴百度网盘分享链接或分享文案", text: $url, axis: .vertical)
                .lineLimit(2...4)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .panGlassField(minHeight: 54)
            fieldLabel("提取码（选填）")
            TextField("4 位提取码", text: $pwd)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .font(.system(size: 13.5, weight: .medium, design: .monospaced))
                .panGlassField()
                .onChange(of: pwd) { value in
                    if value.count > 4 { pwd = String(value.prefix(4)) }
                }
        }
        .panGlassCard(radius: 22, padding: 15)
    }

    private var directoryCard: some View {
        VStack(alignment: .leading, spacing: 11) {
            sectionTitle(icon: "folder.fill", title: "转存目录")
            Button {
                showDirPicker = true
            } label: {
                HStack(spacing: 11) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .fill(Color.palBlue.opacity(0.12))
                            .frame(width: 36, height: 36)
                        Image(systemName: "folder.fill")
                            .font(.system(size: 14))
                            .foregroundColor(Color.palBlue)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(panDirName(dir))
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundColor(Color.palText)
                            .lineLimit(1)
                        Text(panNormalizeDir(dir))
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
                .background(Color.white.opacity(0.46), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .stroke(Color.white.opacity(0.86), lineWidth: 0.8)
                )
                .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
            .buttonStyle(CardButtonStyle())

            if !dirHistory.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        editDirChip("根目录", "/")
                        ForEach(dirHistory, id: \.self) { p in
                            editDirChip(p, p)
                        }
                    }
                }
            }
            Text("自动转存只保存分享里的文件，不转存文件夹。")
                .font(.system(size: 11))
                .foregroundColor(Color.palMuted)
        }
        .panGlassCard(radius: 22, padding: 15)
    }

    private var scheduleCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            sectionTitle(icon: "clock.arrow.circlepath", title: "检查设置")
            fieldLabel("检查间隔")
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(intervalChoices, id: \.self) { m in
                        editIntervalChip(m)
                    }
                }
            }
            Divider().overlay(Color.white.opacity(0.7))
            Toggle(isOn: $enabled) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("启用自动检查")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(Color.palText)
                    Text("关闭后任务保留，但不再按间隔自动检查")
                        .font(.system(size: 11))
                        .foregroundColor(Color.palMuted)
                }
            }
            .tint(Color.palBlue)
        }
        .panGlassCard(radius: 22, padding: 15)
    }

    private func sectionTitle(icon: String, title: String) -> some View {
        HStack(spacing: 7) {
            Image(systemName: icon)
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(Color.palBlue)
            Text(title)
                .font(.system(size: 13.5, weight: .bold))
                .foregroundColor(Color.palText)
        }
    }

    private func fieldLabel(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 11.5, weight: .semibold))
            .foregroundColor(Color.palMuted)
    }

    private func editDirChip(_ title: String, _ path: String) -> some View {
        let active = panNormalizeDir(dir) == panNormalizeDir(path)
        return Button {
            dir = panNormalizeDir(path)
        } label: {
            Text(title)
                .font(.system(size: 11.5, weight: .medium))
                .lineLimit(1)
                .foregroundColor(active ? Color.white : Color.palBlue)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Capsule().fill(active ? Color.palBlue : Color.palBlue.opacity(0.10)))
        }
        .buttonStyle(CardButtonStyle())
    }

    private func editIntervalChip(_ m: Int) -> some View {
        let active = interval == m
        return Button {
            interval = m
        } label: {
            Text(intervalLabel(m))
                .font(.system(size: 11.5, weight: .medium))
                .lineLimit(1)
                .foregroundColor(active ? Color.white : Color.palBlue)
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(Capsule().fill(active ? Color.palBlue : Color.palBlue.opacity(0.10)))
        }
        .buttonStyle(CardButtonStyle())
    }

    private func errorBanner(_ text: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 12))
                .foregroundColor(Color.palBad)
            Text(text)
                .font(.system(size: 12))
                .foregroundColor(Color.palBad)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(11)
        .background(Color.palBad.opacity(0.08), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(Color.palBad.opacity(0.16), lineWidth: 0.7)
        )
    }

    private var saveButton: some View {
        Button {
            Task { await save() }
        } label: {
            HStack(spacing: 7) {
                if saving {
                    ProgressView()
                        .scaleEffect(0.75)
                        .tint(.white)
                } else {
                    Image(systemName: "checkmark.seal.fill")
                        .font(.system(size: 14, weight: .semibold))
                }
                Text(saving ? "正在保存…" : "保存修改")
                    .font(.system(size: 14.5, weight: .semibold))
            }
            .foregroundColor(.white)
            .frame(maxWidth: .infinity)
            .frame(height: 50)
            .background(
                LinearGradient(colors: [Color.palBlue, Color.palBlueSoft],
                               startPoint: .leading, endPoint: .trailing),
                in: RoundedRectangle(cornerRadius: 16, style: .continuous)
            )
            .shadow(color: Color.palBlue.opacity(0.30), radius: 14, x: 0, y: 7)
            .opacity(canSave ? 1 : 0.55)
        }
        .buttonStyle(CardButtonStyle())
        .disabled(!canSave)
    }

    private func intervalLabel(_ m: Int) -> String {
        if m >= 1440 && m % 1440 == 0 { return "每 \(m / 1440) 天" }
        if m >= 60 && m % 60 == 0 { return "每 \(m / 60) 小时" }
        return "每 \(m) 分钟"
    }

    private func loadDirs() async {
        guard let api = app.api else { return }
        do {
            let r = try await api.panShareDirs()
            if r.ok == true {
                var out: [String] = []
                for raw in r.dirs ?? [] {
                    let p = panNormalizeDir(raw)
                    if p != "/" && !out.contains(p) { out.append(p) }
                }
                dirHistory = Array(out.prefix(12))
            }
        } catch {
            // 历史目录加载失败不影响手动选择目录
        }
    }

    private func save() async {
        guard !saving else { return }
        let api: PalAPI
        if let a = app.api {
            api = a
        } else {
            errorText = "还没有连接 NAS，请先在设置里配置服务器。"
            return
        }
        let trimmedURL = url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedURL.isEmpty else {
            errorText = "请填写分享链接"
            return
        }
        saving = true
        errorText = nil
        do {
            let r = try await api.panAutoSave(
                id: task.id,
                url: trimmedURL,
                pwd: pwd.trimmingCharacters(in: .whitespacesAndNewlines),
                dir: panNormalizeDir(dir),
                name: name.trimmingCharacters(in: .whitespacesAndNewlines),
                interval: interval,
                enabled: enabled
            )
            if r.ok == true {
                saving = false
                onSaved()
                dismiss()
            } else {
                errorText = r.error ?? "保存修改失败，请稍后重试"
                saving = false
            }
        } catch {
            errorText = error.localizedDescription
            saving = false
        }
    }
}

// MARK: - 目录选择

struct PanDirPickerSheet: View {
    @EnvironmentObject var app: AppState
    @Environment(\.dismiss) private var dismiss

    let initialDir: String
    let pickerTitle: String
    let actionTitle: String
    let newFolderHint: String
    let onPick: (String) -> Void

    @State private var path: String
    @State private var folders: [PanFile] = []
    @State private var loading = false
    @State private var loadError: String?
    @State private var showNewFolder = false
    @State private var newFolderName = ""

    init(initialDir: String,
         title: String = "选择转存目录",
         actionTitle: String = "转存到这里",
         newFolderHint: String = "该文件夹会在转存时自动创建",
         onPick: @escaping (String) -> Void) {
        let d = panNormalizeDir(initialDir)
        self.initialDir = d
        self.pickerTitle = title
        self.actionTitle = actionTitle
        self.newFolderHint = newFolderHint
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
                            Text("可以选择当前目录，或新建一个文件夹。")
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
            .navigationTitle(pickerTitle)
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
                Text(newFolderHint)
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
                PillButton(title: actionTitle, primary: true) {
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