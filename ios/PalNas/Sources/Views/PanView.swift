import SwiftUI

struct PanView: View {
    @EnvironmentObject var app: AppState

    @State private var status: PanStatus?
    @State private var path = "/"
    @State private var files: [PanFile] = []
    @State private var loading = false
    @State private var didLoad = false
    @State private var error: String?
    @State private var query = ""
    @State private var searching = false
    @State private var showTasks = false
    @State private var showSetup = false
    @State private var showShare = false
    @State private var showDup = false
    @State private var pendingDelete: PanFile?
    @State private var pendingRename: PanFile?
    @State private var renameText = ""
    @State private var openedRowKey: String?
    @State private var toast: String?

    private var loggedIn: Bool {
        status?.logged_in == true && status?.token_valid == true
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 12) {
                    statusCard

                    if loggedIn {
                        pathBar
                    }

                    if let error, status != nil {
                        errorBanner(error)
                    }

                    if loggedIn {
                        if loading && files.isEmpty {
                            ProgressView("读取网盘目录…").padding(.top, 40)
                        } else if files.isEmpty {
                            EmptyHint(icon: "cloud", text: searching ? "没搜到文件" : "这个目录是空的")
                        } else {
                            fileList
                        }
                    }
                }
                .padding(.horizontal, 14)
                .padding(.bottom, 24)
            }
            .background(Color.palBg.ignoresSafeArea())
            .navigationTitle("网盘")
            .navigationBarTitleDisplayMode(.large)
            .searchable(text: $query, prompt: "全盘搜索百度网盘")
            .onSubmit(of: .search) {
                Task { await search() }
            }
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button {
                        showSetup = true
                    } label: {
                        Image(systemName: loggedIn ? "person.crop.circle" : "questionmark.circle")
                    }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button {
                        showTasks = true
                        Task { await loadTasks() }
                    } label: {
                        Image(systemName: "arrow.down.circle")
                    }
                    .disabled(!loggedIn)
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button {
                        showDup = true
                    } label: {
                        Image(systemName: "doc.on.doc")
                    }
                    .accessibilityLabel("剧集查重")
                    .disabled(!loggedIn)
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button {
                        showShare = true
                    } label: {
                        Image(systemName: "arrow.triangle.2.circlepath")
                    }
                    .accessibilityLabel("自动转存")
                    .disabled(!loggedIn)
                }
            }
            .refreshable { await load() }
            .task { if status == nil { await load() } }
            .sheet(isPresented: $showSetup) {
                PanSetupSheet {
                    Task { await load() }
                }
                .environmentObject(app)
            }
            .sheet(isPresented: $showTasks) {
                TaskSheet()
                    .environmentObject(app)
            }
            .sheet(isPresented: $showShare) {
                PanShareSheet { Task { await load() } }
                    .environmentObject(app)
            }
            .sheet(isPresented: $showDup) {
                DupScanSheet()
                    .environmentObject(app)
            }
            .alert("删除\(pendingDelete?.isDir == true ? "文件夹" : "文件")？", isPresented: Binding(
                get: { pendingDelete != nil },
                set: { if !$0 { pendingDelete = nil } }
            ), presenting: pendingDelete) { f in
                Button("删除", role: .destructive) {
                    pendingDelete = nil
                    Task { await delete(f) }
                }
                Button("取消", role: .cancel) { pendingDelete = nil }
            } message: { f in
                Text(f.isDir
                     ? "将把文件夹「\(f.name ?? "")」及其中全部内容移入百度网盘回收站，可在百度网盘回收站中恢复。"
                     : "将把文件「\(f.name ?? "")」移入百度网盘回收站，可在百度网盘回收站中恢复。")
            }
            .alert("重命名\(pendingRename?.isDir == true ? "文件夹" : "文件")", isPresented: Binding(
                get: { pendingRename != nil },
                set: { if !$0 { pendingRename = nil } }
            ), presenting: pendingRename) { f in
                TextField("新名称", text: $renameText)
                Button("确定") {
                    let target = f
                    pendingRename = nil
                    Task { await rename(target, to: renameText) }
                }
                Button("取消", role: .cancel) { pendingRename = nil }
            } message: { f in
                Text("原名称：\(f.name ?? "")")
            }
            .overlay(alignment: .bottom) {
                if let toast {
                    Text(toast)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundColor(.white)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 9)
                        .background(Capsule().fill(Color.black.opacity(0.75)))
                        .padding(.bottom, 22)
                        .transition(.opacity)
                }
            }
        }
    }

    /// 只有成功读到网盘状态后，才区分「未配置 / 未登录 / 已登录」；
    /// 读不到状态（NAS 或网盘服务不可达）时单独显示连接失败卡片，不能误报成「还没配置」。
    @ViewBuilder
    private var statusCard: some View {
        if let s = status {
            if loggedIn {
                accountCard
            } else {
                setupCard(s)
            }
        } else if loading || !didLoad {
            loadingCard
        } else {
            connectionCard(error ?? "请确认手机已连上 NAS 所在网络，并确认网盘服务正在运行。")
        }
    }

    private var loadingCard: some View {
        HStack(spacing: 10) {
            ProgressView()
            Text("正在读取百度网盘状态…")
                .font(.system(size: 13))
                .foregroundColor(Color.palMuted)
            Spacer(minLength: 0)
        }
        .cardBackground(padding: 14)
    }

    private func connectionCard(_ message: String) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                ZStack {
                    Circle()
                        .fill(Color.palBad.opacity(0.12))
                        .frame(width: 36, height: 36)
                    Image(systemName: "wifi.exclamationmark")
                        .font(.system(size: 15))
                        .foregroundColor(Color.palBad)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text("连不上 NAS 上的网盘服务")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundColor(Color.palText)
                    Text("这不是百度网盘账号的问题，请确认 NAS 已开机、手机和 NAS 在同一网络，且网盘服务（端口 8084）正在运行。")
                        .font(.system(size: 11.5))
                        .foregroundColor(Color.palMuted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            Text(message)
                .font(.system(size: 12))
                .foregroundColor(Color.palBad)
                .fixedSize(horizontal: false, vertical: true)
            PillButton(title: "重试", primary: true) {
                Task { await load() }
            }
        }
        .cardBackground(padding: 14)
    }

    private func errorBanner(_ message: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.circle.fill")
                .foregroundColor(Color.palBad)
            Text(message)
                .font(.system(size: 12.5))
                .foregroundColor(Color.palBad)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.palBad.opacity(0.08))
        )
    }

    private var accountCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                ZStack {
                    Circle()
                        .fill(Color.palOk.opacity(0.12))
                        .frame(width: 36, height: 36)
                    Image(systemName: "cloud.fill")
                        .font(.system(size: 15))
                        .foregroundColor(Color.palOk)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(status?.baidu_name?.isEmpty == false ? status!.baidu_name! : "百度网盘已登录")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundColor(Color.palText)
                    Text("授权有效期至 \(status?.token_expire?.isEmpty == false ? status!.token_expire! : "—")"
                         + " · 下载到 \(status?.download_root ?? "/home/data/files/网盘下载")")
                        .font(.system(size: 11.5))
                        .foregroundColor(Color.palMuted)
                        .lineLimit(2)
                }
                Spacer(minLength: 0)
                Button {
                    showSetup = true
                } label: {
                    Text("账号")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(Color.palBlue)
                }
                .buttonStyle(.plain)
            }
        }
        .cardBackground(padding: 14)
    }

    private func setupCard(_ s: PanStatus) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                ZStack {
                    Circle()
                        .fill(Color.palWarn.opacity(0.12))
                        .frame(width: 36, height: 36)
                    Image(systemName: "cloud")
                        .font(.system(size: 15))
                        .foregroundColor(Color.palWarn)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(s.configured == true ? "百度网盘需要登录" : "百度网盘还没有配置")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundColor(Color.palText)
                    Text(s.configured == true
                         ? "应用凭证已保存，扫码登录后就能浏览和下载"
                         : "先填写百度开放平台的应用凭证，再扫码登录")
                        .font(.system(size: 11.5))
                        .foregroundColor(Color.palMuted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            PillButton(title: s.configured == true ? "扫码登录" : "开始配置", primary: true) {
                showSetup = true
            }
        }
        .cardBackground(padding: 14)
    }

    private var pathBar: some View {
        HStack(spacing: 8) {
            Button {
                Task { await go(parentOf(path)) }
            } label: {
                Image(systemName: "chevron.left")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(path == "/" ? Color.palLine : Color.palBlue)
            }
            .disabled(path == "/")

            Text(searching ? "搜索结果" : path)
                .font(.system(size: 12, design: .monospaced))
                .foregroundColor(Color.palMuted)
                .lineLimit(1)
                .truncationMode(.head)
            Spacer(minLength: 0)
            if searching {
                Button("返回目录") {
                    searching = false
                    query = ""
                    Task { await load() }
                }
                .font(.system(size: 12))
            }
        }
        .padding(.horizontal, 4)
    }

    private var fileList: some View {
        VStack(spacing: 0) {
            ForEach(Array(files.enumerated()), id: \.offset) { idx, f in
                SwipeFileRow(
                    file: f,
                    isLast: idx == files.count - 1,
                    openedKey: $openedRowKey,
                    onTap: { handleTap(f) },
                    onDownload: { Task { await download(f) } },
                    onRename: {
                        openedRowKey = nil
                        renameText = f.name ?? ""
                        pendingRename = f
                    },
                    onDelete: { pendingDelete = f }
                )
            }
        }
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color.white))
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private func handleTap(_ f: PanFile) {
        if openedRowKey != nil { openedRowKey = nil }
        if f.isDir {
            Task { await go(f.path ?? "/") }
        } else {
            showToast("向左滑动文件可下载、重命名或删除")
        }
    }

    private func parentOf(_ p: String) -> String {
        let parent = (p as NSString).deletingLastPathComponent
        return parent.isEmpty ? "/" : parent
    }

    // MARK: - 数据

    private func load() async {
        guard let api = app.api else {
            status = nil
            error = "还没有连接 NAS，请先在设置里配置服务器。"
            didLoad = true
            return
        }
        loading = true
        do {
            // 必须先读状态，确认已登录后再拉目录；未配置/未登录时发 /api/list 会返回错误，
            // 之前并发请求会把「未登录」误显示成页面底部的红色报错。
            let s = try await api.panStatus()
            status = s
            error = nil
            if s.logged_in == true && s.token_valid == true {
                do {
                    let list = try await api.panList(path)
                    files = list.files ?? []
                } catch {
                    files = []
                    self.error = error.localizedDescription
                }
            } else {
                files = []
                searching = false
                query = ""
            }
        } catch {
            // 状态没读到时保留 status=nil，由页面顶部的「连不上网盘服务」卡片说明原因，
            // 不再同时显示误导性的「百度网盘还没有配置」和底部红条。
            self.error = error.localizedDescription
        }
        loading = false
        didLoad = true
    }

    private func go(_ p: String) async {
        path = p
        files = []
        openedRowKey = nil
        await load()
    }

    private func search() async {
        guard loggedIn, let api = app.api else { return }
        let key = query.trimmingCharacters(in: .whitespaces)
        guard !key.isEmpty else { return }
        loading = true
        do {
            let r = try await api.panSearch(key)
            files = r.files ?? []
            searching = true
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
        loading = false
    }

    private func download(_ f: PanFile) async {
        guard let api = app.api else { return }
        do {
            let r = try await api.panStart([f])
            if f.isDir {
                showToast("正在展开文件夹「\(f.name ?? "")」，文件将陆续加入下载…")
                showTasks = true
            } else {
                showToast("已加入下载：\(f.name ?? "")（\(r.started ?? 0) 个任务）")
            }
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func rename(_ f: PanFile, to newName: String) async {
        guard let api = app.api, let p = f.path, !p.isEmpty else { return }
        let nm = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        if nm.isEmpty {
            error = "新名称不能为空"
            return
        }
        if nm.contains("/") || nm.contains("\\") {
            error = "新名称不能包含斜杠"
            return
        }
        if nm == (f.name ?? "") { return }
        do {
            _ = try await api.panRename(path: p, newname: nm)
            error = nil
            showToast("已重命名为：\(nm)")
            await load()
        } catch {
            self.error = "重命名失败：\(error.localizedDescription)"
        }
    }

    private func delete(_ f: PanFile) async {
        guard let api = app.api, let p = f.path, !p.isEmpty else { return }
        do {
            _ = try await api.panDelete([p])
            showToast("已移入回收站：\(f.name ?? "")")
            await load()
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func loadTasks() async {
        // 任务列表在 sheet 里自己拉，这里只负责把面板打开
    }

    private func showToast(_ s: String) {
        withAnimation { toast = s }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.2) {
            withAnimation { toast = nil }
        }
    }
}

struct TaskSheet: View {
    @EnvironmentObject var app: AppState
    @Environment(\.dismiss) private var dismiss

    @State private var items: [PanTask] = []
    @State private var loading = false

    var body: some View {
        NavigationStack {
            Group {
                if items.isEmpty && loading {
                    ProgressView("读取下载任务…")
                } else if items.isEmpty {
                    EmptyHint(icon: "arrow.down.circle", text: "没有正在进行的下载")
                } else {
                    List(items) { t in
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text(t.name ?? "")
                                    .font(.system(size: 13.5, weight: .medium))
                                    .lineLimit(1)
                                Spacer()
                                Text(stateText(t.state))
                                    .font(.system(size: 11))
                                    .foregroundColor(stateColor(t.state))
                            }
                            Bar(value: t.progress)
                                .animation(.easeInOut(duration: 0.25), value: t.progress)
                            HStack {
                                Text("\(Fmt.bytes(t.done)) / \(Fmt.bytes(t.total))")
                                Spacer()
                                if let s = t.speed, s > 0 {
                                    Text(Fmt.bytes(Int64((s * 1024).rounded())) + "/s")
                                } else if t.state == "downloading" {
                                    Text("0 KB/s")
                                }
                            }
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundColor(Color.palMuted)
                            if let e = t.error, !e.isEmpty {
                                Text(e)
                                    .font(.system(size: 11))
                                    .foregroundColor(Color.palBad)
                            }
                        }
                        .padding(.vertical, 4)
                        .listRowBackground(Color.white)
                    }
                    .listStyle(.plain)
                }
            }
            .navigationTitle("下载任务")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
            .task {
                await load(showSpinner: true)
                // 页面停留期间每秒刷新一次，进度和速度不用退出重进才更新
                while !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: 1_000_000_000)
                    if Task.isCancelled { break }
                    await load(showSpinner: false)
                }
            }
            .refreshable { await load(showSpinner: false) }
        }
    }

    private func stateText(_ s: String?) -> String {
        switch s {
        case "done": return "已完成"
        case "error": return "失败"
        case "downloading": return "下载中"
        case "queued": return "排队中"
        default: return s ?? ""
        }
    }

    private func stateColor(_ s: String?) -> Color {
        switch s {
        case "done": return Color.palOk
        case "error": return Color.palBad
        case "downloading": return Color.palBlue
        default: return Color.palMuted
        }
    }

    private func load(showSpinner: Bool) async {
        guard let api = app.api else { return }
        if showSpinner { loading = true }
        if let t = try? await api.panTasks() {
            items = t.tasks ?? []
        }
        if showSpinner { loading = false }
    }
}

/// 网盘文件行：点击打开文件夹（文件只提示），向左滑动露出「下载 / 重命名 / 删除」按钮。
/// 滑动不会自动触发操作，必须点击按钮；同一列表同时只展开一行。
private struct SwipeFileRow: View {
    let file: PanFile
    let isLast: Bool
    @Binding var openedKey: String?
    let onTap: () -> Void
    let onDownload: () -> Void
    let onRename: () -> Void
    let onDelete: () -> Void

    @State private var offset: CGFloat = 0
    private let actionWidth: CGFloat = 220

    private var key: String { file.path ?? "\(file.id)" }

    var body: some View {
        ZStack(alignment: .trailing) {
            HStack(spacing: 4) {
                Spacer(minLength: 0)
                actionButton("下载", icon: "arrow.down.to.line", color: Color.palBlue) {
                    close()
                    onDownload()
                }
                actionButton("重命名", icon: "pencil", color: Color.palWarn) {
                    close()
                    onRename()
                }
                actionButton("删除", icon: "trash.fill", color: Color.palBad) {
                    close()
                    onDelete()
                }
            }
            .padding(.horizontal, 4)

            VStack(spacing: 0) {
                Button {
                    if openedKey == key {
                        close()
                    } else {
                        onTap()
                    }
                } label: {
                    rowContent
                }
                .buttonStyle(.plain)
                if !isLast {
                    Divider().overlay(Color.palLine).padding(.leading, 60)
                }
            }
            .background(Color.white)
            .offset(x: offset)
            .simultaneousGesture(
                DragGesture(minimumDistance: 18, coordinateSpace: .local)
                    .onChanged { value in
                        guard abs(value.translation.width) > abs(value.translation.height) else { return }
                        if openedKey != key && openedKey != nil {
                            openedKey = nil
                        }
                        let base: CGFloat = (openedKey == key) ? -actionWidth : 0
                        offset = min(0, max(-actionWidth, base + value.translation.width))
                    }
                    .onEnded { value in
                        guard abs(value.translation.width) > abs(value.translation.height) else { return }
                        withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
                            if offset < -actionWidth * 0.38 || value.translation.width < -50 {
                                offset = -actionWidth
                                openedKey = key
                            } else {
                                offset = 0
                                if openedKey == key { openedKey = nil }
                            }
                        }
                    }
            )
        }
        .clipped()
        .onChange(of: openedKey) { newValue in
            if newValue != key && offset != 0 {
                withAnimation(.spring(response: 0.25, dampingFraction: 0.9)) {
                    offset = 0
                }
            }
        }
    }

    private var rowContent: some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill((file.isDir ? Color.palBlue : Color.palMuted).opacity(0.10))
                    .frame(width: 34, height: 34)
                Image(systemName: file.isDir ? "folder.fill" : "doc.fill")
                    .font(.system(size: 14))
                    .foregroundColor(file.isDir ? Color.palBlue : Color.palMuted)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(file.name ?? "")
                    .font(.system(size: 13.5))
                    .foregroundColor(Color.palText)
                    .lineLimit(1)
                Text(file.isDir ? "文件夹" : Fmt.bytes(file.size))
                    .font(.system(size: 11))
                    .foregroundColor(Color.palMuted)
            }
            Spacer(minLength: 6)
            if file.isDir {
                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(Color.palLine)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }

    private func actionButton(_ title: String, icon: String, color: Color,
                              action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 3) {
                Image(systemName: icon)
                    .font(.system(size: 15, weight: .semibold))
                Text(title)
                    .font(.system(size: 11, weight: .semibold))
            }
            .foregroundColor(.white)
            .frame(width: 68, height: 48)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(color))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
    }

    private func close() {
        withAnimation(.spring(response: 0.24, dampingFraction: 0.9)) {
            offset = 0
        }
        if openedKey == key { openedKey = nil }
    }
}

// MARK: - 剧集查重
struct DupScanSheet: View {
    @EnvironmentObject var app: AppState
    @Environment(\.dismiss) private var dismiss

    @State private var running = false
    @State private var scanned: Double = 0
    @State private var total: Double = 1
    @State private var current = ""
    @State private var errorText: String?
    @State private var shows: [DupShow]?
    @State private var startKey = 0
    @State private var toast: String?

    var body: some View {
        NavigationStack {
            Group {
                if running {
                    progressSection
                } else if let e = errorText {
                    scanErrorSection(e)
                } else if let shows, !shows.isEmpty {
                    resultList(shows)
                } else {
                    VStack(spacing: 14) {
                        Image(systemName: "doc.on.doc")
                            .font(.system(size: 44))
                            .foregroundColor(Color.palMuted)
                        Text("扫描网盘剧集目录，找出同一集存了多份的剧集文件夹，\n由你逐个点进去勾选要删的重复文件。")
                            .font(.system(size: 13))
                            .foregroundColor(Color.palMuted)
                            .multilineTextAlignment(.center)
                    }
                    .padding(.top, 120)
                }
            }
            .background(Color.palBg.ignoresSafeArea())
            .navigationTitle("剧集查重")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    if !running {
                        Button("重新扫描") { startKey += 1 }
                            .font(.system(size: 13.5))
                    }
                }
            }
            .overlay(alignment: .bottom) {
                if let toast {
                    Text(toast)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundColor(.white)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 9)
                        .background(Capsule().fill(Color.black.opacity(0.75)))
                        .padding(.bottom, 20)
                        .transition(.opacity)
                }
            }
        }
        .task(id: startKey) { await bootstrap() }
    }

    private var progressSection: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("正在扫描网盘目录…")
                .font(.system(size: 15, weight: .medium))
                .foregroundColor(Color.palText)
            ProgressView(value: scanned, total: max(total, 1))
            HStack {
                Text(current.isEmpty ? " " : current)
                    .font(.system(size: 11.5))
                    .foregroundColor(Color.palMuted)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer()
                Text("\(Int(scanned)) / \(Int(total))")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundColor(Color.palMuted)
            }
            Text("全盘扫描约需 1–3 分钟，期间可以关掉此页面，扫描会在 NAS 后台继续。")
                .font(.system(size: 11.5))
                .foregroundColor(Color.palMuted)
        }
        .padding(16)
        .cardBackground()
        .padding(.horizontal, 14)
        .padding(.top, 18)
    }

    private func scanErrorSection(_ msg: String) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.circle.fill")
                    .foregroundColor(Color.palBad)
                Text("扫描失败")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundColor(Color.palBad)
            }
            Text(msg)
                .font(.system(size: 12))
                .foregroundColor(Color.palMuted)
                .fixedSize(horizontal: false, vertical: true)
            Button("重试") { startKey += 1 }
                .font(.system(size: 13.5, weight: .medium))
        }
        .padding(16)
        .cardBackground()
        .padding(.horizontal, 14)
        .padding(.top, 18)
    }

    private func resultList(_ shows: [DupShow]) -> some View {
        List {
            Section {
                ForEach(shows) { show in
                    NavigationLink(value: show) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(show.name ?? "")
                                .font(.system(size: 14, weight: .medium))
                                .foregroundColor(Color.palText)
                                .lineLimit(1)
                            Text("\(show.dup_eps ?? 0) 集存在重复 · 重复文件合计 \(fmtBytes(show.size ?? 0))")
                                .font(.system(size: 11.5))
                                .foregroundColor(Color.palMuted)
                        }
                        .padding(.vertical, 3)
                    }
                }
            } header: {
                Text("共 \(shows.count) 部剧集有同集多份的情况，点进去勾选要删除的文件（移入回收站，可恢复）")
                    .font(.system(size: 11.5))
            }
        }
        .listStyle(.insetGrouped)
        .navigationDestination(for: DupShow.self) { show in
            DupShowDetailView(show: show) { t in toast = t }
        }
    }

    private func fmtBytes(_ n: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: n, countStyle: .file)
    }

    private func bootstrap() async {
        guard let api = app.api else { return }
        errorText = nil
        shows = nil
        running = false
        let force = startKey > 0
        let startedAt = Date().timeIntervalSince1970
        var misses = 0
        do {
            var st = try await api.panDupStatus()
            if force || st.result == nil {
                _ = try await api.panDupScan(force: force)
            }
            while !Task.isCancelled {
                if let e = st.error, !e.isEmpty {
                    errorText = e
                    return
                }
                running = st.running == true
                scanned = Double(st.scanned ?? 0)
                total = max(Double(st.total ?? 1), 1)
                current = st.current ?? ""
                if running {
                    misses = 0
                } else if st.running != true {
                    if force, let r = st.result, (st.finished_at ?? 0) <= startedAt {
                        // 强制重扫期间还挂着旧结果，等新一轮完成
                    } else if let r = st.result {
                        shows = r
                        return
                    } else {
                        misses += 1
                        if misses >= 3 {
                            errorText = "扫描似乎没有开始，请重试。"
                            return
                        }
                    }
                }
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                st = try await api.panDupStatus()
            }
        } catch {
            errorText = error.localizedDescription
        }
    }
}

/// 单部剧的重复集明细：每集一个分组，勾选要删的文件后移入回收站
struct DupShowDetailView: View {
    @EnvironmentObject var app: AppState
    let show: DupShow
    var showToast: (String) -> Void

    @State private var selected = Set<String>()
    @State private var confirming = false
    @State private var deleting = false
    @State private var eps: [DupEp] = []

    private var selectedSize: Int64 {
        epsFiles.reduce(0) { $0 + (selected.contains($1.path ?? "") ? ($1.size ?? 0) : 0) }
    }

    private var selectedCount: Int {
        epsFiles.filter { selected.contains($0.path ?? "") }.count
    }

    private var epsFiles: [DupFile] {
        eps.flatMap { $0.files ?? [] }
    }

    var body: some View {
        List {
            ForEach(eps) { ep in
                Section {
                    ForEach(ep.files ?? []) { f in
                        row(f)
                    }
                } header: {
                    HStack(spacing: 6) {
                        Text((ep.season ?? 1) > 1 ? "S\(ep.season ?? 1) 第 \(ep.ep ?? 0) 集" : "第 \(ep.ep ?? 0) 集")
                            .font(.system(size: 12.5, weight: .semibold))
                        Text("· \(ep.files?.count ?? 0) 份")
                            .font(.system(size: 11.5))
                            .foregroundColor(Color.palMuted)
                        Spacer()
                        Text("合计 \(fmtBytes((ep.files ?? []).reduce(0) { $0 + ($1.size ?? 0) }))")
                            .font(.system(size: 11.5))
                            .foregroundColor(Color.palMuted)
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle(show.name ?? "")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button(deleting ? "删除中…" : "删除") {
                    confirming = true
                }
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundColor(selectedCount > 0 ? Color.palBad : Color.palMuted.opacity(0.6))
                .disabled(selectedCount == 0 || deleting)
            }
        }
        .safeAreaInset(edge: .bottom) {
            if selectedCount > 0 {
                HStack {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 14))
                        .foregroundColor(Color.palBad)
                    Text("已勾选 \(selectedCount) 个 · \(fmtBytes(selectedSize))")
                        .font(.system(size: 13, weight: .medium))
                        .lineLimit(1)
                    Spacer()
                    Text("右上角「删除」移入回收站")
                        .font(.system(size: 11))
                        .foregroundColor(Color.palMuted)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(.ultraThinMaterial)
            }
        }
        .alert("删除所选 \(selectedCount) 个文件？", isPresented: $confirming) {
            Button("删除", role: .destructive) {
                Task { await doDelete() }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("文件将移入百度网盘回收站，可在回收站中恢复。")
        }
        .onAppear {
            if eps.isEmpty {
                eps = show.eps ?? []
                preselect()
            }
        }
    }

    private func row(_ f: DupFile) -> some View {
        let path = f.path ?? ""
        return Button {
            if !deleting {
                if selected.contains(path) { selected.remove(path) } else { selected.insert(path) }
            }
        } label: {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: selected.contains(path) ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 19))
                    .foregroundColor(selected.contains(path) ? Color.palBad : Color.palMuted.opacity(0.5))
                    .padding(.top, 1)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(f.name ?? "")
                            .font(.system(size: 13.5, weight: selected.contains(path) ? .medium : .regular))
                            .foregroundColor(Color.palText)
                            .lineLimit(1)
                        if f.junk == true {
                            Text("疑似副本")
                                .font(.system(size: 9.5, weight: .semibold))
                                .foregroundColor(.white)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1.5)
                                .background(Capsule().fill(Color.palBad))
                        }
                    }
                    HStack(spacing: 8) {
                        if let sub = f.sub, !sub.isEmpty {
                            Text(sub)
                                .font(.system(size: 11))
                                .foregroundColor(Color.palBlue)
                                .lineLimit(1)
                        }
                        Text(fmtBytes(f.size ?? 0))
                            .font(.system(size: 11))
                            .foregroundColor(Color.palMuted)
                    }
                }
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .listRowBackground(selected.contains(path) ? Color.palBad.opacity(0.06) : Color.clear)
    }

    /// 默认勾选：每一集保留体积最大的一份不勾，其余全部勾上等删
    private func preselect() {
        selected.removeAll()
        for ep in eps {
            let files = (ep.files ?? []).sorted { ($0.size ?? 0) > ($1.size ?? 0) }
            guard files.count > 1 else { continue }
            for f in files.dropFirst() {
                if let p = f.path { selected.insert(p) }
            }
        }
    }

    private func doDelete() async {
        guard let api = app.api else { return }
        deleting = true
        defer { deleting = false }
        do {
            let paths = Array(selected)
            let r = try await api.panDelete(paths)
            let ok = r.deleted ?? []
            let fail = r.failed ?? []
            if !ok.isEmpty {
                showToast("已移入回收站 \(ok.count) 个文件" + (fail.isEmpty ? "" : "，\(fail.count) 个失败"))
            }
            if !ok.isEmpty {
                let gone = Set(ok)
                eps = eps.map { ep -> DupEp in
                    var e = ep
                    e.files = (e.files ?? []).filter { !gone.contains($0.path ?? "") }
                    return e
                }.filter { ($0.files ?? []).count > 1 }
                if eps.isEmpty {
                    showToast("清理完成，这部剧没有重复集了")
                }
            }
            if !fail.isEmpty {
                showToast("\(fail.count) 个文件删除失败，请稍后重试")
            }
            preselect()
        } catch {
            showToast("删除失败：\(error.localizedDescription)")
        }
    }

    private func fmtBytes(_ n: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: n, countStyle: .file)
    }
}
