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
                        showShare = true
                    } label: {
                        Image(systemName: "link.badge.plus")
                    }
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
            ForEach(files) { f in
                Button {
                    if f.isDir {
                        Task { await go(f.path ?? "/") }
                    } else {
                        Task { await download(f) }
                    }
                } label: {
                    HStack(spacing: 12) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .fill((f.isDir ? Color.palBlue : Color.palMuted).opacity(0.10))
                                .frame(width: 34, height: 34)
                            Image(systemName: f.isDir ? "folder.fill" : "doc.fill")
                                .font(.system(size: 14))
                                .foregroundColor(f.isDir ? Color.palBlue : Color.palMuted)
                        }
                        VStack(alignment: .leading, spacing: 2) {
                            Text(f.name ?? "")
                                .font(.system(size: 13.5))
                                .foregroundColor(Color.palText)
                                .lineLimit(1)
                            Text(f.isDir ? "文件夹" : Fmt.bytes(f.size))
                                .font(.system(size: 11))
                                .foregroundColor(Color.palMuted)
                        }
                        Spacer(minLength: 6)
                        Image(systemName: f.isDir ? "chevron.right" : "arrow.down.to.line")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundColor(Color.palLine)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                if f.id != (files.last?.id ?? -1) {
                    Divider().overlay(Color.palLine).padding(.leading, 60)
                }
            }
        }
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color.white))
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
            showToast("已加入下载：\(f.name ?? "")（\(r.started ?? 0) 个任务）")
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
                                Text(t.state ?? "")
                                    .font(.system(size: 11))
                                    .foregroundColor(stateColor(t.state))
                            }
                            Bar(value: t.progress)
                            HStack {
                                Text("\(Fmt.bytes(t.done)) / \(Fmt.bytes(t.total))")
                                Spacer()
                                if let s = t.speed, s > 0 {
                                    Text(Fmt.bytes(Int64(s)) + "/s")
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
            .task { await load() }
            .refreshable { await load() }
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

    private func load() async {
        guard let api = app.api else { return }
        loading = true
        if let t = try? await api.panTasks() {
            items = t.tasks ?? []
        }
        loading = false
    }
}

struct PanShareSheet: View {
    @EnvironmentObject var app: AppState
    @Environment(\.dismiss) private var dismiss
    var onDone: () -> Void

    @State private var link = ""
    @State private var pwd = ""
    @State private var dir = "/掌纳思转存"
    @State private var inspecting = false
    @State private var transferring = false
    @State private var result: PanShareInspect?
    @State private var message: String?
    @State private var messageIsError = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("分享链接或整段分享文案")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundColor(Color.palMuted)
                        TextField("https://pan.baidu.com/s/...", text: $link, axis: .vertical)
                            .lineLimit(2...4)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .padding(11)
                            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.palBg))
                            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(Color.palLine, lineWidth: 1))

                        HStack(spacing: 10) {
                            VStack(alignment: .leading, spacing: 6) {
                                Text("提取码（可选）")
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundColor(Color.palMuted)
                                TextField("4 位提取码", text: $pwd)
                                    .textInputAutocapitalization(.never)
                                    .autocorrectionDisabled()
                                    .keyboardType(.asciiCapable)
                                    .padding(11)
                                    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.palBg))
                                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(Color.palLine, lineWidth: 1))
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }

                        Text("保存到网盘目录")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundColor(Color.palMuted)
                        TextField("/掌纳思转存", text: $dir)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .padding(11)
                            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.palBg))
                            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(Color.palLine, lineWidth: 1))

                        PillButton(title: inspecting ? "解析中…" : "解析链接", primary: true) {
                            Task { await inspect() }
                        }
                        .opacity(inspecting ? 0.55 : 1)
                        .disabled(inspecting)
                    }
                    .cardBackground(padding: 14)

                    if let message {
                        HStack(spacing: 8) {
                            Image(systemName: messageIsError ? "exclamationmark.circle.fill" : "checkmark.circle.fill")
                                .foregroundColor(messageIsError ? Color.palBad : Color.palOk)
                            Text(message)
                                .font(.system(size: 12.5))
                                .foregroundColor(messageIsError ? Color.palBad : Color.palText)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 0)
                        }
                        .padding(12)
                        .background(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .fill((messageIsError ? Color.palBad : Color.palOk).opacity(0.08))
                        )
                    }

                    if let r = result, r.ok == true {
                        VStack(alignment: .leading, spacing: 10) {
                            Text(r.title ?? "百度网盘分享")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundColor(Color.palText)
                                .lineLimit(3)
                            let files = r.files ?? []
                            Text("共 \(files.count) 项 · 将转存到 \(dir.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "/掌纳思转存" : dir)")
                                .font(.system(size: 11.5))
                                .foregroundColor(Color.palMuted)
                            if !files.isEmpty {
                                VStack(spacing: 0) {
                                    ForEach(files) { f in
                                        HStack(spacing: 10) {
                                            Image(systemName: (f.isDir ? "folder.fill" : "doc.fill"))
                                                .font(.system(size: 13))
                                                .foregroundColor(f.isDir ? Color.palBlue : Color.palMuted)
                                                .frame(width: 22)
                                            Text(f.name ?? "")
                                                .font(.system(size: 12.5))
                                                .foregroundColor(Color.palText)
                                                .lineLimit(1)
                                            Spacer(minLength: 4)
                                            Text(f.isDir ? "目录" : Fmt.bytes(f.size))
                                                .font(.system(size: 11))
                                                .foregroundColor(Color.palMuted)
                                        }
                                        .padding(.vertical, 7)
                                        if f.id != (files.last?.id ?? -1) {
                                            Divider().overlay(Color.palLine)
                                        }
                                    }
                                }
                                .padding(.horizontal, 10)
                                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.palBg))
                            }
                            PillButton(title: transferring ? "转存中…" : "转存到网盘", primary: true) {
                                Task { await transfer() }
                            }
                            .opacity(transferring ? 0.55 : 1)
                            .disabled(transferring)
                        }
                        .cardBackground(padding: 14)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
            }
            .background(Color.palBg.ignoresSafeArea())
            .navigationTitle("分享转存")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("完成") { dismiss() }
                }
            }
        }
    }

    private func setMessage(_ text: String, _ isError: Bool) {
        message = text
        messageIsError = isError
    }

    private func inspect() async {
        let url = link.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !url.isEmpty else {
            setMessage("请先粘贴百度网盘分享链接", true)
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
                    dir = r.dir_suggest ?? "/掌纳思转存"
                }
            } else {
                setMessage(r.error ?? "解析分享失败", true)
            }
        } catch {
            setMessage(error.localizedDescription, true)
        }
        inspecting = false
    }

    private func transfer() async {
        guard let r = result, let token = r.share_token, !token.isEmpty else {
            setMessage("请先解析分享链接", true)
            return
        }
        guard let api = app.api else {
            setMessage("还没有连接 NAS，请先在设置里配置服务器。", true)
            return
        }
        let target = dir.trimmingCharacters(in: .whitespacesAndNewlines)
        transferring = true
        message = nil
        do {
            let t = try await api.panShareTransfer(token: token,
                                                   dir: target.isEmpty ? "/掌纳思转存" : target)
            if t.ok == true {
                setMessage(t.msg ?? "已转存到 \(t.dir ?? target)", false)
                result = nil
                onDone()
            } else {
                setMessage(t.error ?? "转存失败", true)
            }
        } catch {
            setMessage(error.localizedDescription, true)
        }
        transferring = false
    }
}
