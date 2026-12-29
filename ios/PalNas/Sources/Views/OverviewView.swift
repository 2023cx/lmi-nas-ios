import SwiftUI

private enum OverviewSheet: String, Identifiable {
    case docker, clash, ai, parse, apps, picker
    var id: String { rawValue }
}

private extension View {
    func overviewPanel(horizontal: CGFloat = 18, vertical: CGFloat = 15) -> some View {
        let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)
        return self
            .padding(.horizontal, horizontal)
            .padding(.vertical, vertical)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(shape.fill(Color.palCard)
                .shadow(color: Color.palText.opacity(0.045), radius: 10, y: 4))
            .overlay(shape.stroke(Color.palLine.opacity(0.75), lineWidth: 0.6))
    }
}

struct OverviewView: View {
    @EnvironmentObject var app: AppState
    @Environment(\.openURL) private var openURL
    @Binding var tab: Int
    @StateObject private var shortcuts = ShortcutStore()
    @State private var serviceShortcuts: [HomeShortcutItem] = []
    @State private var status: ServerStatus?
    @State private var loading = false
    @State private var error: String?
    @State private var sheet: OverviewSheet?
    @State private var confirmRemove: HomeShortcutItem?
    // 电池保养：开关与阈值（草稿态，保存/切换后以服务端为准）
    @State private var careOverride: Bool?
    @State private var careLowDraft: Int?
    @State private var careHighDraft: Int?
    @State private var careBusy = false
    @State private var careNotice: String?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 12) {
                    header
                    if let error {
                        Label(error, systemImage: "wifi.exclamationmark")
                            .font(.footnote)
                            .foregroundColor(.palBad)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(12)
                            .background(Color.palBad.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
                    }
                    if let s = status {
                        OverviewHost(status: s, fallback: app.server?.host ?? "NAS", stale: error != nil)
                        resourceCard(s)
                        batteryCareCard(s)
                        aiCard
                        appsCard
                        entryCard
                        serviceCard(s)
                        infoCard(s)
                    } else if error == nil {
                        OverviewLoadingView()
                    }
                }
                .frame(maxWidth: 620)
                .padding(.horizontal, 16)
                .padding(.bottom, 12)
                .frame(maxWidth: .infinity)
            }
            .background(LinearGradient(colors: [.palBg, Color(red: 0.92, green: 0.945, blue: 0.985), .palBg],
                                       startPoint: .top, endPoint: .center).ignoresSafeArea())
            .navigationTitle("概览")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar(.hidden, for: .navigationBar)
            .toolbarBackground(Color.white, for: .tabBar)
            .toolbarBackground(.visible, for: .tabBar)
            .refreshable { await load() }
            .task { await load() }
            .sheet(item: $sheet) { destination in
                switch destination {
                case .docker: DockerView().environmentObject(app)
                case .clash: ClashView().environmentObject(app)
                case .ai: AIView().environmentObject(app)
                case .parse: ParseView().environmentObject(app)
                case .apps: AppCenterView().environmentObject(app)
                case .picker:
                    ShortcutPickerView(store: shortcuts, serviceItems: serviceShortcuts) { item in
                        openShortcut(item)
                    }
                    .presentationDetents([.fraction(0.8)])
                    .presentationDragIndicator(.hidden)
                }
            }
            .onChange(of: sheet) { newValue in
                if newValue == nil { Task { await reloadServices() } }
            }
            .alert("移除快捷入口", isPresented: Binding(
                get: { confirmRemove != nil },
                set: { if !$0 { confirmRemove = nil } })) {
                Button("取消", role: .cancel) { confirmRemove = nil }
                Button("移除", role: .destructive) {
                    if let item = confirmRemove {
                        shortcuts.remove(item.id)
                        confirmRemove = nil
                    }
                }
            } message: {
                Text("把「\(confirmRemove?.label ?? "")」从首页拿掉？")
            }
        }
    }

    private var header: some View {
        HStack(spacing: 6) {
            Text("概览")
                .font(.system(size: 29, weight: .bold))
                .accessibilityAddTraits(.isHeader)
                .padding(.leading, 4)
            Spacer()
            NavigationLink {
                SettingsView().toolbar(.visible, for: .navigationBar)
            } label: {
                headerIcon("gearshape")
            }
            .accessibilityLabel("设置")
            Button { Task { await load() } } label: {
                headerIcon("arrow.clockwise")
                    .overlay { if loading { ProgressView().tint(.palBlue) } }
            }
            .disabled(loading)
            .accessibilityLabel(loading ? "正在刷新" : "刷新")
        }
        .foregroundColor(.palText)
        .buttonStyle(CardButtonStyle())
    }

    private func headerIcon(_ symbol: String) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 20, weight: .medium))
            .opacity(symbol == "arrow.clockwise" && loading ? 0 : 1)
            .frame(width: 38, height: 38)
            .background(Color.white.opacity(0.9), in: Circle())
            .overlay(Circle().stroke(Color.palLine, lineWidth: 0.7))
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
    }

    private func resourceCard(_ s: ServerStatus) -> some View {
        VStack(spacing: 13) {
            if let mem = s.mem {
                let ratio = Double(mem.used ?? 0) / Double(max(mem.total ?? 1, 1))
                usage("内存", icon: "cpu", used: mem.used, total: mem.total, ratio: ratio,
                      tint: ratio > 0.85 ? .palWarn : .palBlue)
            }
            if let disk = s.disk?.home {
                let ratio = (disk.pct ?? 0) / 100
                usage("数据盘", icon: "externaldrive", used: disk.used, total: disk.total, ratio: ratio,
                      tint: ratio > 0.9 ? .palBad : (ratio > 0.75 ? .palWarn : .teal))
            }
            if s.mem != nil || s.disk?.home != nil { Divider() }
            HStack(spacing: 0) {
                stat("负载", String(format: "%.2f", s.load?.first ?? 0), "waveform.path.ecg", .palBlue)
                Divider().frame(height: 36)
                stat("温度", s.temp.map { String(format: "%.0f°C", $0) } ?? "—", "thermometer", .orange)
                Divider().frame(height: 36)
                stat("电量", s.battery?.cap.map { "\($0)%" } ?? "—", "battery.100", .mint)
                Divider().frame(height: 36)
                let charging = (s.battery?.status ?? "").caseInsensitiveCompare("Charging") == .orderedSame
                stat(charging ? "充电" : "放电",
                     s.battery?.power_w.map { String(format: "%.1fW", $0) } ?? "—",
                     "bolt", charging ? .indigo : .palMuted)
            }
            .padding(.horizontal, -7)
        }
        .overviewPanel()
    }

    private func usage(_ title: String, icon: String, used: Int64?, total: Int64?, ratio: Double, tint: Color) -> some View {
        VStack(spacing: 7) {
            HStack(spacing: 7) {
                Image(systemName: icon).foregroundColor(tint).frame(width: 18)
                Text(title).fontWeight(.semibold)
                Spacer(minLength: 2)
                HStack(spacing: 4) {
                    Text(Fmt.bytes(used)).fontWeight(.semibold)
                    Text("/ " + Fmt.bytes(total)).foregroundColor(.palMuted)
                }
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            }
            .font(.system(size: 14))
            .foregroundColor(.palText)
            GeometryReader { proxy in
                Capsule().fill(Color.palLine.opacity(0.7))
                    .overlay(alignment: .leading) {
                        Capsule().fill(LinearGradient(colors: [tint, tint.opacity(0.72)], startPoint: .leading, endPoint: .trailing))
                            .frame(width: proxy.size.width * CGFloat(min(1, max(0, ratio))))
                    }
            }
            .frame(height: 6.5)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(title))
        .accessibilityValue(Text("已用 \(Fmt.bytes(used))，共 \(Fmt.bytes(total))"))
    }

    /// 电池保养卡：总开关 + 最低/最高阈值（总开关打开后阈值才执行；电量 ≤ low 恢复充电，≥ high 停止充电）
    private func batteryCareCard(_ s: ServerStatus) -> some View {
        let b = s.battery
        let care = careOverride ?? (b?.care ?? false)
        let phase = b?.care_phase ?? "off"
        let low = careLowDraft ?? (b?.care_low ?? 10)
        let high = careHighDraft ?? (b?.care_high ?? 100)
        let drafting = careLowDraft != nil || careHighDraft != nil
        var phaseText = "已关闭（阈值不执行，正常充电）"
        if care {
            switch phase {
            case "drain": phaseText = "已打开 · 放电中（已停充）"
            case "charge": phaseText = "已打开 · 充电中"
            default: phaseText = "已打开 · 等待尾插"
            }
        }
        let usbMissing = care && !(b?.usb_present ?? true)
        let lowMax = max(1, min(95, high - 5))
        let highMin = min(100, low + 5)
        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: "battery.75").foregroundColor(.palBlue).frame(width: 18)
                Text("电池保养").fontWeight(.semibold).foregroundColor(.palText)
                Spacer(minLength: 2)
                Text("总开关").font(.system(size: 11.5)).foregroundColor(.palMuted)
                Toggle("", isOn: Binding(
                    get: { care },
                    set: { v in
                        careOverride = v
                        careNotice = nil
                        if !v {
                            careLowDraft = nil
                            careHighDraft = nil
                        }
                        Task { await careSet(on: v) }
                    }))
                .labelsHidden()
                .disabled(careBusy)
            }
            .font(.system(size: 14))

            Text("总开关：\(phaseText)" + (usbMissing ? " · 尾插未连接" : ""))
                .font(.system(size: 12))
                .foregroundColor(.palMuted)

            HStack(spacing: 10) {
                Text("最低电量").font(.system(size: 13)).foregroundColor(.palText)
                Text("≤ 此值恢复充电").font(.system(size: 11.5)).foregroundColor(.palMuted)
                Spacer(minLength: 2)
                Stepper(value: Binding(get: { low }, set: { careLowDraft = $0 }),
                        in: 1...lowMax, step: 5) {
                    Text("\(low)%")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(.palText)
                        .monospacedDigit()
                }
                .disabled(!care || careBusy)
            }
            .opacity(care ? 1 : 0.45)
            HStack(spacing: 10) {
                Text("最高电量").font(.system(size: 13)).foregroundColor(.palText)
                Text("≥ 此值停止充电").font(.system(size: 11.5)).foregroundColor(.palMuted)
                Spacer(minLength: 2)
                Stepper(value: Binding(get: { high }, set: { careHighDraft = $0 }),
                        in: highMin...100, step: 5) {
                    Text("\(high)%")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(.palText)
                        .monospacedDigit()
                }
                .disabled(!care || careBusy)
            }
            .opacity(care ? 1 : 0.45)
            Text(care
                 ? "电量降到或低于 \(low)% 自动恢复充电；充到或高于 \(high)% 自动停止充电（两者至少相差 5%）。"
                 : "总开关已关闭，下面的阈值设置不执行；打开总开关后生效，设备正常充电。")
                .font(.system(size: 11.5))
                .foregroundColor(.palMuted)
                .fixedSize(horizontal: false, vertical: true)
            if let careNotice {
                Text(careNotice)
                    .font(.system(size: 11.5))
                    .foregroundColor(careNotice.hasPrefix("设置失败") ? .palBad : .palMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if drafting && care {
                Button {
                    Task { await careSet(on: nil, low: low, high: high) }
                } label: {
                    Text("保存阈值")
                        .font(.system(size: 13, weight: .semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 9)
                        .background(Capsule().fill(Color.palBlue.opacity(0.12)))
                        .foregroundColor(.palBlue)
                }
                .buttonStyle(.plain)
                .disabled(careBusy)
            }
        }
        .overviewPanel()
    }

    @MainActor private func careSet(on: Bool?, low: Int? = nil, high: Int? = nil) async {
        guard let api = app.api else { return }
        careBusy = true
        defer { careBusy = false }
        do {
            let r = try await api.batteryCare(on: on, low: low, high: high)
            careOverride = nil
            careLowDraft = nil
            careHighDraft = nil
            careNotice = r.msg
            await load()
        } catch {
            careOverride = nil
            careNotice = "设置失败：\(error.localizedDescription)"
        }
    }

    private func stat(_ title: String, _ value: String, _ icon: String, _ tint: Color) -> some View {
        VStack(spacing: 6) {
            Text(value)
                .font(.system(size: 19, weight: .semibold, design: .rounded))
                .foregroundColor(.palText)
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.65)
            HStack(spacing: 4) {
                Image(systemName: icon).foregroundColor(tint)
                Text(title).foregroundColor(.palMuted)
            }
            .font(.system(size: 11.5))
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(title))
        .accessibilityValue(Text(value))
    }

    private var aiCard: some View {
        Button { sheet = .ai } label: {
            HStack(spacing: 12) {
                EntryTile(symbol: "sparkles", from: 0x6366F1, to: 0x0EA5E9, size: 42)
                VStack(alignment: .leading, spacing: 3) {
                    Text("AI 助手")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundColor(.palText)
                    Text("本地模型 · 离线可用 · 可查状态/动文件")
                        .font(.system(size: 11))
                        .foregroundColor(.palMuted)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Text("›")
                    .font(.system(size: 20))
                    .foregroundColor(.palMuted)
            }
            .tappableCard(padding: 14)
        }
        .buttonStyle(CardButtonStyle())
        .accessibilityLabel("AI 助手")
    }

    private var appsCard: some View {
        Button { sheet = .apps } label: {
            HStack(spacing: 12) {
                EntryTile(symbol: "square.grid.2x2.fill", from: 0x22C55E, to: 0x0EA5E9, size: 42)
                VStack(alignment: .leading, spacing: 3) {
                    Text("应用中心")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundColor(.palText)
                    Text("装 / 卸软件 · 启停服务 · Alpine 官方源")
                        .font(.system(size: 11))
                        .foregroundColor(.palMuted)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Text("›")
                    .font(.system(size: 20))
                    .foregroundColor(.palMuted)
            }
            .tappableCard(padding: 14)
        }
        .buttonStyle(CardButtonStyle())
        .accessibilityLabel("应用中心")
    }

    private var entryCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 0) {
                Text("快捷入口")
                    .font(.system(size: 12))
                    .foregroundColor(.palMuted)
                Spacer(minLength: 4)
                Button { sheet = .picker } label: {
                    Text("管理")
                        .font(.system(size: 11))
                        .foregroundColor(.palBlue)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 5)

            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 4), spacing: 10) {
                ForEach(entryItems) { item in
                    ShortcutTileView(item: item) { openShortcut(item) }
                        .onLongPressGesture(minimumDuration: 0.45) {
                            confirmRemove = item
                        }
                }
                Button { sheet = .picker } label: {
                    VStack(spacing: 7) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 16, style: .continuous)
                                .fill(Color(hex: 0xF0F2F5))
                            RoundedRectangle(cornerRadius: 16, style: .continuous)
                                .stroke(Color(hex: 0xD6DBE3), lineWidth: 1)
                            Image(systemName: "plus")
                                .font(.system(size: 19, weight: .medium))
                                .foregroundColor(Color(hex: 0x8A93A2))
                        }
                        .frame(width: 52, height: 52)
                        Text("添加")
                            .font(.system(size: 12))
                            .foregroundColor(.palMuted)
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity)
                    .contentShape(Rectangle())
                }
                .buttonStyle(CardButtonStyle())
                .accessibilityLabel("添加快捷入口")
            }
            .padding(.horizontal, 1)
        }
        .overviewPanel(horizontal: 12, vertical: 13)
    }

    private var entryItems: [HomeShortcutItem] {
        shortcuts.ids.map { id in
            if let builtin = HomeShortcutItem.builtin(id) { return builtin }
            if let svc = serviceShortcuts.first(where: { $0.id == id }) { return svc }
            return HomeShortcutItem(id: id, label: id, desc: "", page: -1,
                                    symbol: "?", iconAsset: nil, from: 0x6366F1, to: 0x0EA5E9, url: nil)
        }
    }

    private func openShortcut(_ item: HomeShortcutItem) {
        if let url = item.url {
            openURL(url)
            return
        }
        switch item.id {
        case "file": tab = 1
        case "photo": tab = 2
        case "video": tab = 3
        case "cloud": tab = 4
        case "link": sheet = .parse
        case "docker": sheet = .docker
        case "mihomo": sheet = .clash
        default: break
        }
    }

    private func reloadServices() async {
        guard let api = app.api, let host = app.server?.host, !host.isEmpty else { return }
        let r = try? await api.appsList()
        let items = HomeShortcutItem.services(apps: r?.apps ?? [], host: host)
        serviceShortcuts = items
        shortcuts.dropMissing(available: Set(items.map { $0.id }))
    }

    private func heading(_ title: String) -> some View {
        Text(title).font(.system(size: 16, weight: .bold))
            .foregroundColor(.palText).accessibilityAddTraits(.isHeader)
    }

    private func serviceCard(_ s: ServerStatus) -> some View {
        let services = [("smbd", "SMB 共享"), ("nmbd", "网络邻居"), ("gui", "桌面 GUI"),
                        ("console", "控制台"), ("timesync", "时间同步")]
        return VStack(alignment: .leading, spacing: 9) {
            heading("服务")
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 14, alignment: .leading), count: 2), spacing: 8) {
                ForEach(services, id: \.0) { item in
                    let on = s.services?[item.0] ?? false
                    let color = on ? Color(red: 0.09, green: 0.71, blue: 0.49) : Color.gray.opacity(0.45)
                    HStack(spacing: 7) {
                        Circle().fill(color).frame(width: 7, height: 7)
                            .frame(width: 12, height: 12).background(color.opacity(0.12), in: Circle())
                        Text(item.1).font(.system(size: 13.2)).foregroundColor(on ? .palText : .palMuted)
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityValue(on ? "运行中" : "未运行")
                }
            }
        }
        .overviewPanel(vertical: 13)
    }

    private func infoCard(_ s: ServerStatus) -> some View {
        let http = s.ports?.http ?? app.server?.port ?? 80
        let ports = "控制台 \(http) · 相册 \(s.ports?.album ?? 0) · 影音 \(s.ports?.video ?? 0) · 网盘 \(s.ports?.pan ?? 0)"
        return VStack(spacing: 0) {
            info("内核", "square.3.layers.3d", s.kernel ?? "—")
            Divider()
            info("架构", "cube", s.machine ?? "—")
            Divider()
            info("端口", "terminal", ports)
        }
        .overviewPanel(vertical: 3)
    }

    private func info(_ title: String, _ icon: String, _ value: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon).frame(width: 17).accessibilityHidden(true)
            Text(title).fixedSize()
            Spacer(minLength: 0)
            Text(value).foregroundColor(.palText)
                .multilineTextAlignment(.trailing)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.vertical, 5)
        }
        .foregroundColor(.palMuted)
        .font(.system(size: 12.8))
        .frame(minHeight: 32)
        .accessibilityElement(children: .combine)
    }

    @MainActor private func load() async {
        guard let api = app.api, !loading else { return }
        loading = true
        defer { loading = false }
        do {
            status = try await api.status()
            error = nil
        } catch {
            if !Task.isCancelled { self.error = error.localizedDescription }
        }
        await reloadServices()
    }
}

private struct ShortcutTileView: View {
    let item: HomeShortcutItem
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 7) {
                ShortcutIconView(item: item, size: 52)
                Text(item.label)
                    .font(.system(size: 12))
                    .foregroundColor(.palText)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(CardButtonStyle())
        .accessibilityLabel(item.label)
    }
}

// Only the artwork is static. Host, uptime, network and timestamp are live labels.
private struct OverviewHost: View {
    let status: ServerStatus?
    let fallback: String
    var stale = false

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 12) {
                    Text(status?.host ?? fallback)
                        .font(.system(size: 26, weight: .semibold))
                        .lineLimit(2).minimumScaleFactor(0.7)
                    if let status {
                        HStack(spacing: 6) {
                            let accent = stale ? Color.orange : Color(red: 0.32, green: 0.94, blue: 0.72)
                            Circle().fill(accent).frame(width: 8, height: 8)
                                .overlay(Circle().stroke(accent.opacity(0.24), lineWidth: 5))
                            Text(stale ? "未更新" : "在线").fontWeight(.semibold).foregroundColor(accent)
                            Text("·  已运行 " + Fmt.uptime(status.uptime))
                        }
                        .font(.system(size: 13.5)).lineLimit(1).minimumScaleFactor(0.72)
                    } else {
                        Text("正在获取设备状态").font(.system(size: 13.5))
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 12)
                Image(decorative: "OverviewNAS").resizable().scaledToFit()
                    .frame(minWidth: 92, idealWidth: 148, maxWidth: 148, maxHeight: 106)
            }
            .padding(.leading, 20).padding(.trailing, 8)
            .frame(minHeight: 106)
            Group {
                if let status {
                    network(status)
                } else {
                    Label("请稍候", systemImage: "ellipsis").frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .font(.system(size: 12.5, weight: .medium))
            .padding(.vertical, 8)
            .frame(minHeight: 44)
            .overlay(alignment: .top) { Color.white.opacity(0.22).frame(height: 0.6) }
            .padding(.horizontal, 18)
            .background(Color.black.opacity(0.14))
        }
        .foregroundColor(.white)
        .background(Image(decorative: "OverviewSky").resizable())
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .shadow(color: Color.palBlue.opacity(0.18), radius: 12, y: 6)
    }

    private func network(_ status: ServerStatus) -> some View {
        let ssid = status.wifi?.ssid ?? ""
        let name = Label(ssid.isEmpty ? "有线 / 未知网络" : "Wi-Fi " + ssid,
                         systemImage: ssid.isEmpty ? "network" : "wifi")
        let timestamp = Text(status.time ?? "").monospacedDigit()
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 0) {
                name.fixedSize()
                Spacer(minLength: 8)
                timestamp.fixedSize()
            }
            VStack(alignment: .leading, spacing: 5) {
                name.fixedSize(horizontal: false, vertical: true)
                timestamp
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

private struct OverviewLoadingView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @State private var animating = false

    var body: some View {
        VStack(spacing: 12) {
            OverviewHost(status: nil, fallback: "正在连接 NAS")
            VStack(spacing: 15) {
                ForEach(0..<2) { _ in
                    VStack(spacing: 10) {
                        HStack {
                            Capsule().frame(width: 68, height: 12)
                            Spacer()
                            Capsule().frame(width: 118, height: 12)
                        }
                        Capsule().frame(height: 7)
                    }
                }
                Divider()
                HStack(spacing: 12) {
                    ForEach(0..<4) { _ in RoundedRectangle(cornerRadius: 10).frame(height: 44) }
                }
            }
            .foregroundColor(.palLine)
            .opacity(animating ? 0.4 : 0.8)
            .animation(animating ? .easeInOut(duration: 0.9).repeatForever(autoreverses: true) : nil, value: animating)
            .overviewPanel()
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("正在连接 NAS，获取设备状态")
        .onAppear { animating = scenePhase == .active && !reduceMotion }
        .onChange(of: scenePhase) { phase in animating = phase == .active && !reduceMotion }
        .onChange(of: reduceMotion) { reduced in animating = !reduced && scenePhase == .active }
    }
}
