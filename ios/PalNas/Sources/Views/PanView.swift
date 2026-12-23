import SwiftUI

struct PanView: View {
    @EnvironmentObject var app: AppState

    @State private var status: PanStatus?
    @State private var path = "/"
    @State private var files: [PanFile] = []
    @State private var loading = false
    @State private var error: String?
    @State private var query = ""
    @State private var searching = false
    @State private var showTasks = false
    @State private var showSetup = false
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

                    if let error {
                        HStack(spacing: 8) {
                            Image(systemName: "exclamationmark.circle.fill")
                                .foregroundColor(Color.palBad)
                            Text(error)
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

                    if loading && files.isEmpty {
                        ProgressView("读取网盘目录…").padding(.top, 40)
                    } else if loggedIn && files.isEmpty {
                        EmptyHint(icon: "cloud", text: searching ? "没搜到文件" : "这个目录是空的")
                    } else {
                        fileList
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

    /// 没登录时整张卡片变成「去配置」的引导；登录后显示账号和下载目录
    private var statusCard: some View {
        Group {
            if loggedIn {
                accountCard
            } else {
                setupCard
            }
        }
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

    private var setupCard: some View {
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
                    Text(status?.configured == true ? "百度网盘需要登录" : "百度网盘还没有配置")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundColor(Color.palText)
                    Text(status?.configured == true
                         ? "应用凭证已保存，扫码登录后就能浏览和下载"
                         : "先填写百度开放平台的应用凭证，再扫码登录")
                        .font(.system(size: 11.5))
                        .foregroundColor(Color.palMuted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            PillButton(title: status?.configured == true ? "扫码登录" : "开始配置", primary: true) {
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
        guard let api = app.api else { return }
        loading = true
        do {
            async let s = api.panStatus()
            async let l = api.panList(path)
            status = try await s
            // 没登录就不去拉目录了（服务端会报「未登录百度网盘」）
            if status?.logged_in == true && status?.token_valid == true {
                let list = try await l
                files = list.files ?? []
            } else {
                files = []
            }
            searching = false
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
        loading = false
    }

    private func go(_ p: String) async {
        path = p
        files = []
        await load()
    }

    private func search() async {
        guard let api = app.api, !query.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        loading = true
        do {
            let r = try await api.panSearch(query)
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
