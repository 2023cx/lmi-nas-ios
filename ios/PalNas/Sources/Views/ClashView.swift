import SwiftUI

// MARK: - Mihomo（Clash.Meta 内核）原生管理页
// 拆成四个原生标签页：状态 / 订阅 / 节点 / 设置；节点明细与日志是独立的导航页。

private func clashErrText(_ e: Error) -> String {
    if let le = e as? PalError { return le.message }
    return e.localizedDescription
}

private extension View {
    func clashChrome(title: String, dismiss: @escaping () -> Void, refresh: @escaping () -> Void) -> some View {
        self
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("关闭") { dismiss() }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button { refresh() } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                }
            }
    }
}

struct ClashView: View {
    @EnvironmentObject var app: AppState
    @Environment(\.dismiss) private var dismiss

    @State private var tab = 0
    @State private var status: ClashStatus?
    @State private var groups: [ClashGroup] = []
    @State private var loadError: String?
    @State private var flash: String?
    @State private var subUrl = ""
    @State private var importing = false
    @State private var busy = false
    @State private var mode = "rule"
    @State private var applyText = ""
    @State private var showYaml = false
    @State private var updating = false
    @State private var confirmClear = false

    var body: some View {
        TabView(selection: $tab) {
            statusTab
                .tabItem { Label("状态", systemImage: "gauge") }
                .tag(0)
            subTab
                .tabItem { Label("订阅", systemImage: "link") }
                .tag(1)
            nodesTab
                .tabItem { Label("节点", systemImage: "network") }
                .tag(2)
            settingsTab
                .tabItem { Label("设置", systemImage: "gearshape") }
                .tag(3)
        }
        .tint(Color.palBlue)
        .sheet(isPresented: $showYaml) {
            ClashYamlSheet { text in
                Task { await importYaml(text) }
            }
        }
        .alert("清除配置", isPresented: $confirmClear) {
            Button("清除", role: .destructive) { Task { await clearConfig() } }
            Button("取消", role: .cancel) {}
        } message: {
            Text("清除订阅配置并停止代理？（不影响已安装的 mihomo 内核）")
        }
        .task {
            await load(force: true)
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 4_000_000_000)
                if !busy && !importing { await load(force: false) }
            }
        }
    }

    // MARK: - 状态页

    private var statusTab: some View {
        NavigationStack {
            List {
                banners
                if let s = status {
                    Section("内核") {
                        HStack {
                            Text("运行状态").foregroundColor(Color.palText)
                            Spacer(minLength: 8)
                            if s.running ?? false {
                                pill("运行中", color: .palOk)
                            } else {
                                pill("未运行", color: .palMuted)
                            }
                        }
                        row("内核版本", (s.version ?? "").isEmpty ? "mihomo" : (s.version ?? ""))
                        row("代理模式", (s.mode ?? "").isEmpty ? "—" : (s.mode ?? ""))
                        row("代理端口", "127.0.0.1:\(s.mixed_port ?? 7890)")
                        HStack {
                            Text("局域网代理").foregroundColor(Color.palText)
                            Spacer(minLength: 8)
                            let lan = s.allow_lan ?? false
                            pill(lan ? "已开启" : "未开启", color: lan ? .palOk : .palMuted)
                        }
                        if let ae = s.api_error, !ae.isEmpty {
                            Text("控制接口：" + ae)
                                .font(.system(size: 12))
                                .foregroundColor(Color.palBad)
                        }
                    }
                    if (s.allow_lan ?? false), let ip = s.lan_ip, !ip.isEmpty {
                        Section("局域网共享") {
                            Text("同网设备可设 HTTP 代理 \(ip):\(s.mixed_port ?? 7890)")
                                .font(.system(size: 13))
                                .foregroundColor(Color.palOk)
                        }
                    }
                    if !(s.running ?? false) {
                        Section {
                            Text((s.has_config ?? false)
                                 ? "代理未运行：点下方「启动」即可。"
                                 : "还没有订阅配置：到「订阅」页导入订阅或粘贴配置。")
                                .font(.system(size: 12.5))
                                .foregroundColor(Color.palMuted)
                        }
                    }
                } else {
                    Section {
                        HStack(spacing: 8) {
                            ProgressView()
                            Text("读取状态…").font(.system(size: 12.5)).foregroundColor(Color.palMuted)
                        }
                    }
                }
                Section("运行控制") {
                    HStack(spacing: 10) {
                        actionBtn("启动", primary: true) { Task { await act("start", "已启动") } }
                        actionBtn("停止") { Task { await act("stop", "已停止") } }
                        actionBtn("重启") { Task { await act("restart", "已重启") } }
                        Spacer(minLength: 0)
                    }
                    .padding(.vertical, 2)
                }
                Section {
                    Text("代理默认只监听本机 127.0.0.1:7890；要给同网设备用，到「设置」里打开局域网代理，在设备 Wi-Fi 里手动设 HTTP 代理 NAS_IP:7890。")
                        .font(.system(size: 12))
                        .foregroundColor(Color.palMuted)
                }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .background(Color.palBg.ignoresSafeArea())
            .clashChrome(title: "状态", dismiss: { dismiss() }, refresh: { Task { await load(force: true) } })
            .refreshable { await load(force: true) }
        }
    }

    // MARK: - 订阅页

    private var subTab: some View {
        NavigationStack {
            List {
                banners
                Section("订阅链接") {
                    TextField("https://…/sub?token=…", text: $subUrl)
                        .font(.system(size: 13))
                        .textInputAutocapitalization(.never)
                        .disableAutocorrection(true)
                        .keyboardType(.URL)
                    HStack {
                        Button(importing ? "导入中…" : "导入并启用") { Task { await importUrl() } }
                            .font(.system(size: 13, weight: .medium))
                            .disabled(importing || busy || subUrl.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        Spacer(minLength: 0)
                    }
                    Button("粘贴 Clash 配置 YAML…") { showYaml = true }
                        .font(.system(size: 13))
                        .disabled(importing || busy)
                    HStack {
                        Button(updating ? "更新中…" : "更新订阅") { Task { await updateSub() } }
                            .font(.system(size: 13))
                            .disabled(importing || busy || updating)
                        Spacer(minLength: 0)
                        Button("清除配置") { confirmClear = true }
                            .font(.system(size: 13))
                            .foregroundColor(Color.palBad)
                            .disabled(importing || busy)
                    }
                }
                Section("当前订阅") {
                    if let s = status {
                        let sub = s.subscription ?? ""
                        row("来源", sub.isEmpty ? "（未导入）" : sub)
                        row("更新时间", ((s.updated ?? 0) > 0) ? Fmt.date(s.updated) : "—")
                        if let t = s.sub_info, (t.total ?? 0) > 0 {
                            row("流量", trafficLine(t))
                        } else {
                            row("流量/到期", "订阅未提供")
                        }
                    } else {
                        Text("读取中…").font(.system(size: 12.5)).foregroundColor(Color.palMuted)
                    }
                }
                Section {
                    Text("导入后自动生成配置并启动；「更新订阅」用保存的链接重新拉取节点与流量信息。")
                        .font(.system(size: 12))
                        .foregroundColor(Color.palMuted)
                }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .background(Color.palBg.ignoresSafeArea())
            .clashChrome(title: "订阅", dismiss: { dismiss() }, refresh: { Task { await load(force: true) } })
            .refreshable { await load(force: true) }
        }
    }

    // MARK: - 节点页

    private var nodesTab: some View {
        NavigationStack {
            List {
                banners
                if groups.isEmpty {
                    Section {
                        Text((status?.running ?? false) ? "暂无分组" : "代理未启动，或还没导入订阅")
                            .font(.system(size: 13))
                            .foregroundColor(Color.palMuted)
                    }
                } else {
                    Section("代理分组（\(groups.count)）") {
                        ForEach(groups) { g in
                            NavigationLink {
                                ClashGroupDetail(groupName: g.name)
                                    .environmentObject(app)
                            } label: {
                                groupCell(g)
                            }
                        }
                    }
                    Section {
                        Text("点进分组可查看全部节点、切换当前节点并整组测速。")
                            .font(.system(size: 12))
                            .foregroundColor(Color.palMuted)
                    }
                }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .background(Color.palBg.ignoresSafeArea())
            .clashChrome(title: "节点", dismiss: { dismiss() }, refresh: { Task { await load(force: true) } })
            .refreshable { await load(force: true) }
        }
    }

    private func groupCell(_ g: ClashGroup) -> some View {
        let delay = g.delay ?? 0
        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 7) {
                Text(g.name)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(Color.palText)
                    .lineLimit(1)
                pill((g.now ?? "—") + (delay > 0 ? " · \(delay)ms" : ""),
                     color: delay > 0 ? .palOk : .palMuted)
            }
            Text("\(g.nodes?.count ?? 0) 个可选节点" + ((g.type ?? "").isEmpty ? "" : " · " + (g.type ?? "")))
                .font(.system(size: 11.5))
                .foregroundColor(Color.palMuted)
        }
        .padding(.vertical, 2)
    }

    // MARK: - 设置页

    private var settingsTab: some View {
        NavigationStack {
            List {
                banners
                Section("代理模式") {
                    Picker("模式", selection: Binding(get: { mode }, set: { v in
                        mode = v
                        Task { await setMode(v) }
                    })) {
                        Text("rule").tag("rule")
                        Text("global").tag("global")
                        Text("direct").tag("direct")
                    }
                    .pickerStyle(.segmented)
                    .disabled(busy)
                    .padding(.vertical, 2)
                    Text("rule：按订阅规则分流 · global：全部走代理 · direct：全部直连")
                        .font(.system(size: 11.5))
                        .foregroundColor(Color.palMuted)
                }
                Section {
                    let lan = status?.allow_lan ?? false
                    Toggle("开启局域网代理", isOn: Binding(get: { lan }, set: { v in
                        Task { await setLan(v) }
                    }))
                    .disabled(busy)
                    if lan, let ip = status?.lan_ip, !ip.isEmpty {
                        Text("已开启：同网设备可设 HTTP 代理 \(ip):\(status?.mixed_port ?? 7890)")
                            .font(.system(size: 12.5))
                            .foregroundColor(Color.palOk)
                    }
                } header: {
                    Text("局域网代理")
                } footer: {
                    Text("关闭时只监听本机 127.0.0.1；开启后监听 0.0.0.0，同网设备可在 Wi-Fi 里手动设 HTTP 代理。")
                        .font(.system(size: 12))
                }
                Section {
                    Button("让 MetaTube / 影音库走代理") { Task { await applyAll(true) } }
                        .font(.system(size: 13, weight: .medium))
                        .disabled(busy)
                    Button("恢复直连") { Task { await applyAll(false) } }
                        .font(.system(size: 13))
                        .foregroundColor(Color.palBad)
                        .disabled(busy)
                    if !applyText.isEmpty {
                        Text(applyText)
                            .font(.system(size: 11.5))
                            .foregroundColor(Color.palMuted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                } header: {
                    Text("旁路接入")
                } footer: {
                    Text("「让 MetaTube / 影音库走代理」会把影音库刮削的 HTTP 代理设为 http://127.0.0.1:7890，并给 metatube 容器写入 HTTP_PROXY/HTTPS_PROXY 后重启；「恢复直连」会移除这两处代理。")
                        .font(.system(size: 12))
                }
                Section("诊断") {
                    NavigationLink("查看 mihomo 日志") {
                        ClashLogPage().environmentObject(app)
                    }
                }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .background(Color.palBg.ignoresSafeArea())
            .clashChrome(title: "设置", dismiss: { dismiss() }, refresh: { Task { await load(force: true) } })
            .refreshable { await load(force: true) }
        }
    }

    // MARK: - 共用小组件

    @ViewBuilder private var banners: some View {
        if let e = loadError {
            Section {
                HStack(alignment: .top, spacing: 7) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 12))
                        .foregroundColor(Color.palBad)
                    Text(e)
                        .font(.system(size: 12.5))
                        .foregroundColor(Color.palBad)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        if let f = flash {
            Section {
                HStack(spacing: 7) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 12))
                        .foregroundColor(Color.palOk)
                    Text(f)
                        .font(.system(size: 12.5))
                        .foregroundColor(Color.palOk)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func row(_ key: String, _ value: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Text(key).foregroundColor(Color.palText)
            Spacer(minLength: 8)
            Text(value)
                .foregroundColor(Color.palMuted)
                .multilineTextAlignment(.trailing)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .font(.system(size: 13))
    }

    private func pill(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.system(size: 11, weight: .medium))
            .foregroundColor(color)
            .lineLimit(1)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(Capsule().fill(color.opacity(0.11)))
    }

    private func actionBtn(_ title: String, primary: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 13, weight: .medium))
                .foregroundColor(primary ? .white : .palText)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(primary ? Color.palBlue : Color.palField))
        }
        .buttonStyle(.plain)
        .disabled(busy)
    }

    private func trafficLine(_ t: ClashStatus.SubInfo) -> String {
        let used = (t.upload ?? 0) + (t.download ?? 0)
        var line = Fmt.bytes(used) + " / " + Fmt.bytes(t.total)
        if let exp = t.expire, exp > 0 {
            let expired = Double(exp) < Date().timeIntervalSince1970
            let day = String(Fmt.date(Double(exp)).prefix(10))
            line += (expired ? " · 已过期 " : " · 到期 ") + day
        }
        return line
    }

    // MARK: - 动作

    @MainActor private func flashMsg(_ s: String) {
        flash = s
        Task {
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            if flash == s { flash = nil }
        }
    }

    @MainActor private func load(force: Bool) async {
        guard let api = app.api else { return }
        do {
            let s = try await api.clashStatus()
            status = s
            groups = s.groups ?? []
            if force { loadError = nil }
            if !busy, let m = s.mode, !m.isEmpty { mode = m }
            if subUrl.trimmingCharacters(in: .whitespaces).isEmpty,
               let sub = s.subscription, !sub.isEmpty, !sub.hasPrefix("（") {
                subUrl = sub
            }
        } catch {
            if force || status == nil { loadError = clashErrText(error) }
        }
    }

    @MainActor private func importUrl() async {
        guard let api = app.api else { return }
        let url = subUrl.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !url.isEmpty else {
            loadError = "先填订阅链接，或点「粘贴 Clash 配置 YAML…」"
            return
        }
        importing = true
        defer { importing = false }
        do {
            let r = try await api.clashImport(url: url)
            importDone(r)
            await load(force: true)
        } catch {
            loadError = clashErrText(error)
        }
    }

    @MainActor private func importYaml(_ text: String) async {
        guard let api = app.api else { return }
        importing = true
        defer { importing = false }
        do {
            let r = try await api.clashImport(yaml: text)
            importDone(r)
            await load(force: true)
        } catch {
            loadError = clashErrText(error)
        }
    }

    @MainActor private func importDone(_ r: ClashResult?) {
        loadError = nil
        flashMsg("已导入并启动：\(r?.proxies ?? 0) 个代理 / \(r?.providers ?? 0) 个订阅源 / \(r?.groups ?? 0) 个分组 / \(r?.rules ?? 0) 条规则")
        tab = 2
    }

    @MainActor private func act(_ action: String, _ done: String) async {
        guard let api = app.api else { return }
        busy = true
        do {
            try await api.clashAction(action)
            loadError = nil
            flashMsg(done)
        } catch {
            loadError = clashErrText(error)
        }
        busy = false
        await load(force: true)
    }

    @MainActor private func setMode(_ v: String) async {
        guard let api = app.api else { return }
        busy = true
        do {
            try await api.clashMode(v)
            loadError = nil
            flashMsg("模式已切换：" + v)
        } catch {
            loadError = clashErrText(error)
        }
        busy = false
        await load(force: true)
    }

    @MainActor private func updateSub() async {
        guard let api = app.api else { return }
        updating = true
        defer { updating = false }
        do {
            let r = try await api.clashUpdate()
            loadError = nil
            flashMsg("订阅已更新：\(r?.proxies ?? 0) 个代理 / \(r?.groups ?? 0) 个分组")
            await load(force: true)
            tab = 2
        } catch {
            loadError = clashErrText(error)
        }
    }

    @MainActor private func clearConfig() async {
        guard let api = app.api else { return }
        busy = true
        do {
            try await api.clashClear()
            subUrl = ""
            applyText = ""
            loadError = nil
            flashMsg("配置已清除")
        } catch {
            loadError = clashErrText(error)
        }
        busy = false
        await load(force: true)
    }

    @MainActor private func setLan(_ on: Bool) async {
        guard let api = app.api else { return }
        busy = true
        do {
            try await api.clashSetLan(on)
            loadError = nil
            flashMsg(on ? "局域网代理已开启" : "局域网代理已关闭")
        } catch {
            loadError = clashErrText(error)
        }
        busy = false
        await load(force: true)
    }

    @MainActor private func applyAll(_ enable: Bool) async {
        guard let api = app.api else { return }
        busy = true
        applyText = enable ? "正在应用…" : "正在恢复直连…"
        do {
            let msgs = enable ? try await api.clashApply() : try await api.clashUnapply()
            applyText = msgs.joined(separator: "；")
            loadError = nil
            flashMsg(enable ? "已应用代理设置" : "已恢复直连设置")
        } catch {
            applyText = "失败：" + clashErrText(error)
        }
        busy = false
        await load(force: true)
    }
}

// MARK: - 分组节点明细页

private struct ClashGroupDetail: View {
    let groupName: String
    @EnvironmentObject var app: AppState
    @State private var group: ClashGroup?
    @State private var loaded = false
    @State private var busy = false
    @State private var testing = false
    @State private var err: String?
    @State private var flash: String?

    var body: some View {
        List {
            if let err {
                Section {
                    Text(err).font(.system(size: 12.5)).foregroundColor(Color.palBad)
                }
            }
            if let flash {
                Section {
                    Text(flash).font(.system(size: 12.5)).foregroundColor(Color.palOk)
                }
            }
            if let g = group {
                let now = g.now ?? ""
                let nodes = g.nodes ?? []
                let nd = g.node_delays ?? [:]
                Section("分组") {
                    HStack(spacing: 8) {
                        Text("当前节点").foregroundColor(Color.palText)
                        Spacer(minLength: 8)
                        pill(now.isEmpty ? "—" : now, color: .palBlue)
                    }
                    HStack(spacing: 8) {
                        Text("类型").foregroundColor(Color.palText)
                        Spacer(minLength: 8)
                        Text(g.type ?? "—").foregroundColor(Color.palMuted)
                    }
                }
                .font(.system(size: 13))
                Section("节点（\(nodes.count)）") {
                    if nodes.isEmpty {
                        Text("这个分组没有可选节点")
                            .font(.system(size: 12.5))
                            .foregroundColor(Color.palMuted)
                    } else {
                        ForEach(nodes, id: \.self) { n in
                            nodeRow(n, now: now, delays: nd)
                        }
                    }
                }
                Section {
                    Button(testing ? "测速中…" : "测速本组节点") {
                        Task { await delay() }
                    }
                    .font(.system(size: 13, weight: .medium))
                    .disabled(busy || testing)
                } footer: {
                    Text("点节点即可切换当前使用节点；测速会测试本组全部节点的连接延迟。")
                        .font(.system(size: 12))
                }
            } else {
                Section {
                    Text(loaded ? "这个分组已不存在，可能订阅被更新或清除。" : "正在读取…")
                        .font(.system(size: 12.5))
                        .foregroundColor(Color.palMuted)
                }
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(Color.palBg.ignoresSafeArea())
        .navigationTitle(groupName)
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await load() }
        .task {
            await load()
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 3_000_000_000)
                if !busy && !testing { await load() }
            }
        }
    }

    private func nodeRow(_ node: String, now: String, delays: [String: Int]) -> some View {
        let cur = node == now
        let d = delays[node]
        return Button {
            if cur || busy { return }
            Task { await pick(node) }
        } label: {
            HStack(spacing: 8) {
                Text(node)
                    .font(.system(size: 13.5, weight: cur ? .semibold : .regular))
                    .foregroundColor(Color.palText)
                    .lineLimit(1)
                Spacer(minLength: 6)
                if let d {
                    pill(d > 0 ? "\(d) ms" : "超时", color: d > 0 ? .palOk : .palBad)
                } else {
                    pill("未测速", color: .palMuted)
                }
                if cur {
                    Image(systemName: "checkmark")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundColor(Color.palOk)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func pill(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.system(size: 11, weight: .medium))
            .foregroundColor(color)
            .lineLimit(1)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(Capsule().fill(color.opacity(0.11)))
    }

    @MainActor private func load() async {
        guard let api = app.api else { return }
        do {
            let s = try await api.clashStatus()
            group = (s.groups ?? []).first(where: { $0.name == groupName })
            loaded = true
            err = nil
        } catch {
            err = clashErrText(error)
        }
    }

    @MainActor private func pick(_ node: String) async {
        guard let api = app.api else { return }
        busy = true
        do {
            try await api.clashSelect(group: groupName, name: node)
            err = nil
            flash = "已切换到 " + node
        } catch {
            err = clashErrText(error)
        }
        busy = false
        await load()
    }

    @MainActor private func delay() async {
        guard let api = app.api else { return }
        testing = true
        do {
            let ds = try await api.clashDelay(group: groupName)
            let ok = ds.values.filter { $0 > 0 }.count
            err = nil
            flash = "测速完成：\(ok) / \(ds.count) 个节点可用"
        } catch {
            err = clashErrText(error)
        }
        testing = false
        await load()
    }
}

// MARK: - 日志页

private struct ClashLogPage: View {
    @EnvironmentObject var app: AppState
    @State private var log = ""
    @State private var loading = false
    @State private var err: String?

    var body: some View {
        ScrollView {
            if let err {
                Text(err)
                    .font(.system(size: 12.5))
                    .foregroundColor(Color.palBad)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(14)
            } else if loading && log.isEmpty {
                HStack(spacing: 8) {
                    ProgressView()
                    Text("读取日志…").font(.system(size: 12.5)).foregroundColor(Color.palMuted)
                }
                .padding(16)
            } else {
                Text(log.isEmpty ? "（暂无日志）" : log)
                    .font(.system(size: 11.5, design: .monospaced))
                    .foregroundColor(Color.palText)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(14)
                    .textSelection(.enabled)
            }
        }
        .background(Color.palBg.ignoresSafeArea())
        .navigationTitle("mihomo 日志")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button { Task { await load() } } label: {
                    Image(systemName: "arrow.clockwise")
                }
            }
        }
        .task { await load() }
    }

    @MainActor private func load() async {
        guard let api = app.api else { return }
        loading = true
        do {
            log = try await api.clashLogs()
            err = nil
        } catch {
            err = clashErrText(error)
        }
        loading = false
    }
}

// MARK: - 粘贴 YAML 面板

private struct ClashYamlSheet: View {
    let onImport: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var err: String?

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 10) {
                Text("粘贴完整 Clash 配置（需包含 proxies 或 proxy-providers；proxy-groups / rules 可选）。")
                    .font(.system(size: 12))
                    .foregroundColor(Color.palMuted)
                    .fixedSize(horizontal: false, vertical: true)
                TextEditor(text: $text)
                    .font(.system(size: 12, design: .monospaced))
                    .padding(8)
                    .background(RoundedRectangle(cornerRadius: 10).fill(Color.palField))
                    .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.palLine, lineWidth: 0.5))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                if let err {
                    Text(err).font(.system(size: 12)).foregroundColor(Color.palBad)
                }
                Button("导入并启用") {
                    let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
                    if t.isEmpty {
                        err = "先把 Clash 配置粘贴进来"
                        return
                    }
                    dismiss()
                    onImport(t)
                }
                .font(.system(size: 13, weight: .medium))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 10)
                .background(RoundedRectangle(cornerRadius: 11).fill(Color.palBlue))
                .foregroundColor(.white)
            }
            .padding(16)
            .background(Color.palBg.ignoresSafeArea())
            .navigationTitle("粘贴 Clash 配置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("取消") { dismiss() }
                }
            }
        }
    }
}
