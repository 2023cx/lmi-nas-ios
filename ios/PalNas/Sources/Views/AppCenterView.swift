import SwiftUI

// MARK: - 应用中心（原生；对齐安卓 AppsView / AppDetail）

private let appHintColor = Color(hex: 0x9AA3AF)
private let appLineColor = Color(hex: 0xEDF1F7)
private let appSoftColor = Color(hex: 0xF6F8FC)

private func appErrText(_ e: Error) -> String {
    if let pe = e as? PalError { return pe.message }
    return e.localizedDescription
}

private func listStatusText(_ a: PalApp) -> String {
    if !a.isInstalled {
        if let s = a.size, !s.isEmpty { return "未安装 · \(s)" }
        return "未安装"
    }
    if !a.isService { return "已安装 · 命令行工具，需在终端手动运行" }
    let port = a.port ?? 0
    switch a.state ?? "stopped" {
    case "running": return "● 运行中" + (port > 0 ? "  ·  :\(port)" : "")
    case "starting": return "◐ 正在启动…"
    case "unhealthy": return "▲ 已启动，但端口 \(port) 未监听"
    default: return "○ 已停止"
    }
}

private func detailStatusText(_ a: PalApp) -> String {
    if !a.isInstalled { return "未安装" }
    if !a.isService { return "已安装 · 命令行工具" }
    let port = a.port ?? 0
    switch a.state ?? "stopped" {
    case "running": return "● 运行中" + (port > 0 ? " · :\(port)" : "")
    case "starting": return "◐ 正在启动…"
    case "unhealthy": return "▲ 已启动，端口 \(port) 未监听"
    default: return "○ 已停止"
    }
}

private func appStatusColor(_ a: PalApp) -> Color {
    if !a.isInstalled { return appHintColor }
    if !a.isService { return .palMuted }
    switch a.state ?? "stopped" {
    case "running": return .palOk
    case "starting", "unhealthy": return .palWarn
    default: return .palMuted
    }
}

struct AppIconBadge: View {
    let appId: String
    let name: String
    var box: CGFloat = 46
    var iconSize: CGFloat = 30

    private var initial: String {
        let t = name.trimmingCharacters(in: .whitespaces)
        return t.first.map { String($0).uppercased() } ?? "?"
    }

    private var fallbackColors: (UInt32, UInt32) {
        let palette: [UInt32] = [0x6366F1, 0x0EA5E9, 0x10B981, 0xF59E0B, 0xEF4444, 0x8B5CF6]
        var h = 0
        for u in appId.unicodeScalars { h = (h &* 31 &+ Int(u.value)) & 0x7fffffff }
        return (palette[h % palette.count], palette[(h / 7) % palette.count])
    }

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: box * 0.26, style: .continuous)
                .fill(appSoftColor)
            if let asset = HomeShortcutItem.appBadgeAsset(appId) {
                Image(asset)
                    .resizable()
                    .scaledToFit()
                    .frame(width: iconSize, height: iconSize)
            } else {
                let c = fallbackColors
                Text(initial)
                    .font(.system(size: iconSize * 0.5, weight: .bold))
                    .foregroundColor(.white)
                    .frame(width: iconSize, height: iconSize)
                    .background(
                        LinearGradient(colors: [Color(hex: c.0), Color(hex: c.1)],
                                       startPoint: .topLeading, endPoint: .bottomTrailing),
                        in: RoundedRectangle(cornerRadius: iconSize * 0.3, style: .continuous))
            }
        }
        .frame(width: box, height: box)
    }
}

private extension View {
    func appCard(padding: CGFloat = 14, vertical: CGFloat? = nil) -> some View {
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        return self
            .padding(.horizontal, padding)
            .padding(.vertical, vertical ?? padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(shape.fill(Color.white))
            .overlay(shape.stroke(appLineColor, lineWidth: 0.8))
    }
}

private struct PrimaryActionStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12.5, weight: .medium))
            .foregroundColor(.white)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(Color.palBlue, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .opacity(configuration.isPressed ? 0.7 : 1)
    }
}

private struct GhostActionStyle: ButtonStyle {
    let color: Color
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12.5, weight: .medium))
            .foregroundColor(color)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(Color.white, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(Color.palLine, lineWidth: 0.8))
            .opacity(configuration.isPressed ? 0.6 : 1)
    }
}

struct AppToastView: View {
    let text: String
    var body: some View {
        Text(text)
            .font(.system(size: 12.5, weight: .medium))
            .foregroundColor(.white)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(Color.palText.opacity(0.9), in: Capsule())
            .padding(.top, 8)
    }
}

struct AppJobOverlay: View {
    let title: String
    let state: String
    let stateColor: Color
    let log: String
    let done: Bool
    let onClose: () -> Void

    var body: some View {
        ZStack {
            Color.black.opacity(0.35).ignoresSafeArea()
            VStack(alignment: .leading, spacing: 0) {
                Text(title)
                    .font(.system(size: 16, weight: .bold))
                    .foregroundColor(.palText)
                Text(state)
                    .font(.system(size: 12))
                    .foregroundColor(stateColor)
                    .padding(.top, 4)
                if !done {
                    ProgressView()
                        .progressViewStyle(.linear)
                        .tint(Color.palBlue)
                        .padding(.top, 12)
                }
                ScrollView {
                    Text(log.isEmpty ? "等待输出…" : log)
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundColor(.palMuted)
                        .lineSpacing(2.5)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(10)
                }
                .frame(maxHeight: 160)
                .background(appSoftColor, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .padding(.top, 10)
                HStack {
                    Spacer()
                    Button("关闭", action: onClose)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundColor(done ? .palBlue : .palMuted)
                        .disabled(!done)
                        .padding(.top, 12)
                }
            }
            .padding(20)
            .background(Color.white, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .padding(.horizontal, 28)
        }
    }
}

// MARK: - 应用列表

struct AppCenterView: View {
    @EnvironmentObject var app: AppState
    @Environment(\.dismiss) private var dismiss

    @State private var apps: [PalApp] = []
    @State private var query = ""
    @State private var onlyInstalled = false
    @State private var loading = false
    @State private var loadedOnce = false
    @State private var loadError: String?
    @State private var toast: String?

    private var shownApps: [PalApp] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let filtered = apps.filter { a in
            if onlyInstalled && !a.isInstalled { return false }
            if q.isEmpty { return true }
            let hay = [a.name, a.id, a.cat ?? "", a.desc ?? "", a.hint ?? ""].joined(separator: " ").lowercased()
            return hay.contains(q)
        }
        // 已安装排前面，其余保持目录顺序（和安卓一样）
        return filtered.enumerated().sorted { x, y in
            if x.element.isInstalled != y.element.isInstalled {
                return x.element.isInstalled && !y.element.isInstalled
            }
            return x.offset < y.offset
        }.map { $0.element }
    }

    private var installedCount: Int { apps.filter { $0.isInstalled }.count }

    var body: some View {
        NavigationStack {
            ZStack {
                Color.palBg.ignoresSafeArea()
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        header
                        searchBox
                        filterRow
                        if let loadError, apps.isEmpty {
                            errorBanner(loadError)
                        }
                        if apps.isEmpty && loading {
                            ProgressView().tint(Color.palBlue)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 40)
                        } else if shownApps.isEmpty {
                            Text("没有匹配的应用")
                                .font(.system(size: 12))
                                .foregroundColor(appHintColor)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 40)
                        } else {
                            LazyVStack(spacing: 10) {
                                ForEach(shownApps) { a in
                                    appRow(a)
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 14)
                    .padding(.bottom, 36)
                    .frame(maxWidth: 620)
                    .frame(maxWidth: .infinity)
                }
                .refreshable { await load(showToast: true) }
            }
            .navigationTitle("应用中心")
            .navigationBarTitleDisplayMode(.inline)
            .tint(.palBlue)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
            .overlay(alignment: .top) {
                if let toast { AppToastView(text: toast) }
            }
            .task {
                if !loadedOnce { await load() }
            }
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text("Alpine 官方仓库")
                    .font(.system(size: 12))
                    .foregroundColor(.palMuted)
                Spacer(minLength: 6)
                Text("\(shownApps.count) / \(apps.count) · 已装 \(installedCount)")
                    .font(.system(size: 11.5))
                    .foregroundColor(appHintColor)
                    .monospacedDigit()
            }
            Text("装 / 卸软件 · 启停服务 · 日志")
                .font(.system(size: 11.5))
                .foregroundColor(appHintColor)
        }
        .padding(.bottom, 14)
    }

    private var searchBox: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 14))
                .foregroundColor(appHintColor)
            TextField("搜索应用名称、说明", text: $query)
                .font(.system(size: 13.5))
                .foregroundColor(.palText)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            if !query.isEmpty {
                Button { query = "" } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 15))
                        .foregroundColor(appHintColor)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 44)
        .background(Color.white, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
            .stroke(Color.palLine, lineWidth: 0.8))
        .padding(.bottom, 10)
    }

    private var filterRow: some View {
        HStack(spacing: 8) {
            filterPill(onlyInstalled ? "已安装 ✓" : "已安装", on: onlyInstalled) {
                onlyInstalled.toggle()
            }
            filterPill("刷新", on: false) {
                Task { await load(showToast: true) }
            }
            Spacer(minLength: 0)
        }
        .padding(.bottom, 14)
    }

    private func filterPill(_ text: String, on: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(text)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundColor(on ? .palBlue : .palMuted)
                .padding(.horizontal, 14)
                .padding(.vertical, 7)
                .background(on ? Color(hex: 0xEEF3FF) : Color.white,
                            in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .stroke(on ? Color(hex: 0xBFD3FF) : Color.palLine, lineWidth: 0.8))
        }
        .buttonStyle(.plain)
    }

    private func errorBanner(_ text: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 12))
                .foregroundColor(.palBad)
            Text(text)
                .font(.system(size: 12.5))
                .foregroundColor(.palBad)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(11)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous)
            .fill(Color.palBad.opacity(0.08)))
        .padding(.bottom, 10)
    }

    private func appRow(_ a: PalApp) -> some View {
        NavigationLink {
            AppDetailView(app: a) {
                Task { await load() }
            }
            .environmentObject(app)
        } label: {
            HStack(spacing: 12) {
                AppIconBadge(appId: a.id, name: a.name, box: 46, iconSize: 30)
                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: 7) {
                        Text(a.name)
                            .font(.system(size: 14.5, weight: .bold))
                            .foregroundColor(.palText)
                            .lineLimit(1)
                        if let cat = a.cat, !cat.isEmpty {
                            Text(cat)
                                .font(.system(size: 10, weight: .medium))
                                .foregroundColor(.palBlue)
                                .lineLimit(1)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(appSoftColor, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        }
                        Spacer(minLength: 0)
                    }
                    Text(listStatusText(a))
                        .font(.system(size: 11.5, weight: .bold))
                        .foregroundColor(appStatusColor(a))
                        .lineLimit(1)
                        .padding(.top, 3)
                    if !a.isInstalled {
                        Text("点开查看详情并安装 · \(a.size ?? "")")
                            .font(.system(size: 10.5))
                            .foregroundColor(appHintColor)
                            .lineLimit(1)
                            .padding(.top, 2)
                    }
                }
                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(appHintColor)
            }
            .padding(.leading, 14)
            .padding(.trailing, 10)
            .padding(.vertical, 12)
            .background(Color.white, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(appLineColor, lineWidth: 0.8))
            .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(CardButtonStyle())
    }

    @MainActor private func load(showToast: Bool = false) async {
        guard let api = app.api, !loading else { return }
        loading = true
        defer {
            loading = false
            loadedOnce = true
        }
        do {
            let r = try await api.appsList()
            apps = r.apps ?? []
            loadError = nil
        } catch {
            let msg = appErrText(error)
            if showToast { flash("读取失败：\(msg)") } else { loadError = msg }
        }
    }

    @MainActor private func flash(_ s: String) {
        toast = s
        Task {
            try? await Task.sleep(nanoseconds: 1_800_000_000)
            if toast == s { toast = nil }
        }
    }
}

// MARK: - 应用详情

private enum AppActionKind { case start, stop, restart }

struct AppDetailView: View {
    @EnvironmentObject var app: AppState
    @Environment(\.openURL) private var openURL

    let onChanged: () -> Void
    @State private var info: PalApp

    @State private var actionBusy = false
    @State private var autoBusy = false
    @State private var logOpen = true
    @State private var logText = "读取中…"
    @State private var confirmRemove = false
    @State private var toast: String?

    @State private var showJob = false
    @State private var jobbing = false
    @State private var jobTitle = ""
    @State private var jobState = "正在提交…"
    @State private var jobColor: Color = .palMuted
    @State private var jobLog = ""
    @State private var jobDone = false
    @State private var jobTask: Task<Void, Never>?

    init(app initial: PalApp, onChanged: @escaping () -> Void = {}) {
        self.onChanged = onChanged
        _info = State(initialValue: initial)
    }

    var body: some View {
        ZStack {
            Color.palBg.ignoresSafeArea()
            ScrollView {
                VStack(spacing: 10) {
                    heroCard
                    opsCard
                    if info.isInstalled && info.isService { autostartCard }
                    if !(info.desc ?? "").isEmpty || !(info.hint ?? "").isEmpty {
                        descriptionCard
                    }
                    detailsCard
                    if info.isInstalled && info.isService && logOpen { logCard }
                }
                .padding(.horizontal, 14)
                .padding(.top, 14)
                .padding(.bottom, 28)
                .frame(maxWidth: 620)
                .frame(maxWidth: .infinity)
            }
            .refreshable { await refresh(flashAfter: false) }
            if showJob {
                AppJobOverlay(title: jobTitle, state: jobState, stateColor: jobColor,
                              log: jobLog, done: jobDone) {
                    showJob = false
                }
            }
        }
        .navigationTitle(info.name)
        .navigationBarTitleDisplayMode(.inline)
        .tint(.palBlue)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button("刷新") { Task { await refresh(flashAfter: true) } }
            }
        }
        .overlay(alignment: .top) {
            if let toast { AppToastView(text: toast) }
        }
        .alert("卸载 \(info.name)", isPresented: $confirmRemove) {
            Button("取消", role: .cancel) {}
            Button("卸载", role: .destructive) { remove() }
        } message: {
            Text("会先停止服务，再卸载软件包。配置和数据目录不会自动删除。")
        }
        .task { await refresh(flashAfter: false) }
        .onDisappear {
            jobTask?.cancel()
            onChanged()
        }
    }

    // MARK: 卡片

    private var heroCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 13) {
                AppIconBadge(appId: info.id, name: info.name, box: 58, iconSize: 38)
                VStack(alignment: .leading, spacing: 0) {
                    Text(info.name)
                        .font(.system(size: 17, weight: .bold))
                        .foregroundColor(.palText)
                        .lineLimit(2)
                        .minimumScaleFactor(0.8)
                    Text((info.cat ?? "").isEmpty ? "未分类" : (info.cat ?? ""))
                        .font(.system(size: 11))
                        .foregroundColor(.palMuted)
                        .padding(.top, 3)
                    Text(detailStatusText(info))
                        .font(.system(size: 12, weight: .bold))
                        .foregroundColor(appStatusColor(info))
                        .lineLimit(2)
                        .padding(.top, 6)
                }
                Spacer(minLength: 0)
            }
            if let port = info.port, port > 0, let s = app.server,
               let url = URL(string: "http://\(s.host):\(port)/") {
                Button { openURL(url) } label: {
                    Text(url.absoluteString)
                        .font(.system(size: 11.5))
                        .foregroundColor(.palBlue)
                        .padding(.top, 10)
                }
                .buttonStyle(.plain)
            }
        }
        .appCard(padding: 14, vertical: 13)
    }

    private var opsCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                if !info.isInstalled {
                    Button("安装") { install() }
                        .buttonStyle(PrimaryActionStyle())
                        .disabled(jobbing)
                } else if !info.isService {
                    Text("命令行工具")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundColor(.palMuted)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(Color(hex: 0xE9EDF3),
                                    in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                } else {
                    let up = ["running", "starting", "unhealthy"].contains(info.state ?? "stopped")
                    if up {
                        if info.hasWeb, let port = info.port, let s = app.server,
                           let url = URL(string: "http://\(s.host):\(port)/") {
                            Button("打开 :\(port)") { openURL(url) }
                                .buttonStyle(PrimaryActionStyle())
                        }
                        Button("停止") { act(.stop) }
                            .buttonStyle(GhostActionStyle(color: .palMuted))
                            .disabled(actionBusy)
                        Button("重启") { act(.restart) }
                            .buttonStyle(GhostActionStyle(color: .palMuted))
                            .disabled(actionBusy)
                    } else {
                        Button("启动") { act(.start) }
                            .buttonStyle(PrimaryActionStyle())
                            .disabled(actionBusy)
                    }
                    Button("日志") {
                        logOpen.toggle()
                        if logOpen { Task { await loadLog() } }
                    }
                    .buttonStyle(GhostActionStyle(color: .palMuted))
                }
            }
            if info.isInstalled {
                HStack(spacing: 10) {
                    Button("卸载") { confirmRemove = true }
                        .buttonStyle(GhostActionStyle(color: .palBad))
                        .disabled(jobbing)
                    Button("重新读取状态") { Task { await refresh(flashAfter: true) } }
                        .buttonStyle(GhostActionStyle(color: .palMuted))
                    Spacer(minLength: 0)
                }
            }
        }
        .appCard(padding: 14, vertical: 13)
    }

    private var autostartCard: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text("开机自启")
                    .font(.system(size: 13.5, weight: .bold))
                    .foregroundColor(.palText)
                Text("NAS 启动时自动拉起这个服务")
                    .font(.system(size: 11))
                    .foregroundColor(appHintColor)
            }
            Spacer(minLength: 0)
            Toggle("", isOn: Binding(
                get: { info.autostart ?? false },
                set: { on in setAutostart(on) }))
                .labelsHidden()
                .tint(Color.palBlue)
                .disabled(autoBusy)
        }
        .appCard(padding: 14, vertical: 13)
    }

    private var descriptionCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            sectionLabel("说明").padding(.bottom, 2)
            if let d = info.desc, !d.isEmpty {
                Text(d)
                    .font(.system(size: 12.5))
                    .foregroundColor(.palText)
                    .lineSpacing(4.5)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 8)
            }
            if let h = info.hint, !h.isEmpty {
                Text(h)
                    .font(.system(size: 11.5))
                    .foregroundColor(.palMuted)
                    .lineSpacing(4)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 6)
            }
        }
        .appCard(padding: 14, vertical: 13)
    }

    private var detailsCard: some View {
        let cat = info.cat ?? ""
        let port = info.port ?? 0
        return VStack(alignment: .leading, spacing: 0) {
            sectionLabel("详细信息").padding(.bottom, 2)
            infoRow("软件包", joinedPkgs)
            infoRow("体积", info.size ?? "-")
            infoRow("分类", cat.isEmpty ? "-" : cat)
            infoRow("服务端口", port > 0 ? "\(port)" : "无（命令行工具）")
            if info.isInstalled {
                infoRow("运行状态", detailStatusText(info))
                if let pid = info.pid, pid > 0 { infoRow("进程号", "\(pid)") }
            }
            infoRow("来源", "Alpine 官方仓库")
        }
        .appCard(padding: 14, vertical: 13)
    }

    private var logCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                sectionLabel("运行日志")
                Spacer(minLength: 6)
                Button("刷新日志") { Task { await loadLog() } }
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundColor(.palBlue)
                    .buttonStyle(.plain)
            }
            Text(logText)
                .font(.system(size: 10.5, design: .monospaced))
                .foregroundColor(.palMuted)
                .lineSpacing(3)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(appSoftColor, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .appCard(padding: 14, vertical: 13)
    }

    private var joinedPkgs: String {
        guard let pkg = info.pkg, !pkg.isEmpty else { return "-" }
        return pkg.joined(separator: " + ")
    }

    private func sectionLabel(_ s: String) -> some View {
        Text(s)
            .font(.system(size: 11, weight: .medium))
            .tracking(0.4)
            .foregroundColor(appHintColor)
    }

    private func infoRow(_ k: String, _ v: String) -> some View {
        HStack(alignment: .top, spacing: 0) {
            Text(k)
                .font(.system(size: 12))
                .foregroundColor(.palMuted)
                .frame(width: 76, alignment: .leading)
            Text(v.isEmpty ? "-" : v)
                .font(.system(size: 12.5))
                .foregroundColor(.palText)
                .multilineTextAlignment(.trailing)
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .padding(.vertical, 9)
    }

    // MARK: 数据 / 动作

    @MainActor private func refresh(flashAfter: Bool) async {
        guard let api = app.api else { return }
        do {
            let r = try await api.appsList()
            if let found = (r.apps ?? []).first(where: { $0.id == info.id }) {
                info = found
                if found.isInstalled && found.isService { await loadLog() }
            }
            if flashAfter { flash("已刷新") }
        } catch {
            if flashAfter { flash("刷新失败：\(appErrText(error))") }
        }
    }

    @MainActor private func loadLog() async {
        guard let api = app.api else { return }
        do {
            let r = try await api.appsLog(info.id, lines: 120)
            let raw = r.log ?? ""
            logText = raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? "（暂无日志输出）" : raw
        } catch {
            logText = "读取失败：\(appErrText(error))"
        }
    }

    private func act(_ kind: AppActionKind) {
        Task { await runAction(kind) }
    }

    @MainActor private func runAction(_ kind: AppActionKind) async {
        guard let api = app.api, !actionBusy else { return }
        actionBusy = true
        defer { actionBusy = false }
        do {
            let r: SimpleOK
            switch kind {
            case .start: r = try await api.appsStart(info.id)
            case .stop: r = try await api.appsStop(info.id)
            case .restart: r = try await api.appsRestart(info.id)
            }
            if r.ok == false {
                flash(r.error ?? "操作失败")
            } else {
                flash(kind == .start ? "已启动" : (kind == .stop ? "已停止" : "已重启"))
                await refresh(flashAfter: false)
                onChanged()
            }
        } catch {
            flash("失败：\(appErrText(error))")
        }
    }

    private func setAutostart(_ on: Bool) {
        Task { await saveAutostart(on) }
    }

    @MainActor private func saveAutostart(_ on: Bool) async {
        guard let api = app.api, !autoBusy else { return }
        autoBusy = true
        defer { autoBusy = false }
        do {
            let r = try await api.appsAutostart(info.id, on: on)
            if r.ok == false { throw PalError(r.error ?? "设置失败") }
            info.autostart = on
            flash(on ? "已设为开机自启" : "已取消开机自启")
            onChanged()
        } catch {
            flash("设置失败：\(appErrText(error))")
        }
    }

    private func install() {
        startJob(title: "安装 \(info.name)") { api in
            try await api.appsInstall(self.info.id)
        }
    }

    private func remove() {
        startJob(title: "卸载 \(info.name)") { api in
            try await api.appsRemove(self.info.id)
        }
    }

    private func startJob(title: String,
                          submit: @escaping (PalAPI) async throws -> AppsJobResponse) {
        guard let api = app.api, !jobbing else { return }
        jobbing = true
        jobTitle = title
        jobState = "正在提交…"
        jobColor = .palMuted
        jobLog = ""
        jobDone = false
        showJob = true
        jobTask?.cancel()
        jobTask = Task { @MainActor in
            do {
                let r = try await submit(api)
                guard let jid = r.job?.id, !jid.isEmpty else {
                    throw PalError(r.error ?? "操作失败")
                }
                if let t = r.job?.title, !t.isEmpty { jobTitle = t }
                jobState = "进行中…"
                jobColor = .palBlue
                await pollJob(jid, api: api)
            } catch {
                jobState = "失败：\(appErrText(error))"
                jobColor = .palBad
                jobDone = true
                jobbing = false
            }
        }
    }

    @MainActor private func pollJob(_ jid: String, api: PalAPI) async {
        while !Task.isCancelled {
            do {
                let r = try await api.appsJob(jid)
                guard let j = r.job else {
                    jobState = "连接中断"
                    jobColor = .palBad
                    jobDone = true
                    jobbing = false
                    return
                }
                if let t = j.title, !t.isEmpty { jobTitle = t }
                jobLog = j.log ?? ""
                if j.done == true {
                    let ok = j.ok ?? false
                    jobDone = true
                    jobbing = false
                    let err = (j.error ?? "").isEmpty ? "操作失败" : (j.error ?? "")
                    jobState = ok ? "完成" : "失败：\(err)"
                    jobColor = ok ? .palOk : .palBad
                    flash(ok ? "\(jobTitle) 完成" : "\(jobTitle) 失败")
                    await refresh(flashAfter: false)
                    onChanged()
                    return
                }
                jobState = "进行中…"
                jobColor = .palBlue
            } catch {
                jobState = "连接中断"
                jobColor = .palBad
                jobDone = true
                jobbing = false
                return
            }
            try? await Task.sleep(nanoseconds: 900_000_000)
        }
    }

    @MainActor private func flash(_ s: String) {
        toast = s
        Task {
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            if toast == s { toast = nil }
        }
    }
}