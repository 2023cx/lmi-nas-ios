import SwiftUI

private enum OverviewSheet: String, Identifiable {
    case docker, clash
    var id: String { rawValue }
}

private struct OverviewLoadingView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @State private var animating = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 20) {
                HStack(alignment: .center, spacing: 14) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 17, style: .continuous)
                            .fill(LinearGradient(colors: [Color.lmiBlue, Color.lmiBlueSoft],
                                                 startPoint: .topLeading, endPoint: .bottomTrailing))
                            .frame(width: 60, height: 60)
                        Image(systemName: "server.rack")
                            .font(.system(size: 24, weight: .medium))
                            .foregroundColor(.white)
                    }
                    VStack(alignment: .leading, spacing: 7) {
                        Text("正在连接 NAS")
                            .font(.system(size: 19, weight: .semibold))
                            .foregroundColor(Color.lmiText)
                        Text("正在获取设备状态")
                            .font(.system(size: 13))
                            .foregroundColor(Color.lmiMuted)
                    }
                    Spacer(minLength: 0)
                }
                HStack(spacing: 6) {
                    ForEach(0..<3) { index in
                        Circle()
                            .fill(Color.lmiBlue.opacity(reduceMotion ? 0.5 : (animating ? 1 : 0.22)))
                            .frame(width: 6, height: 6)
                            .scaleEffect(reduceMotion ? 1 : (animating ? 1 : 0.75))
                            .animation(reduceMotion ? nil : .easeInOut(duration: 0.7)
                                .repeatForever(autoreverses: true).delay(Double(index) * 0.16), value: animating)
                    }
                    Text("请稍候")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor(Color.lmiMuted)
                        .padding(.leading, 3)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .cardBackground(padding: 20)

            VStack(alignment: .leading, spacing: 16) {
                skeleton(width: 74, height: 11)
                ForEach(0..<2) { _ in
                    VStack(alignment: .leading, spacing: 9) {
                        HStack {
                            skeleton(width: 46, height: 10)
                            Spacer()
                            skeleton(width: 94, height: 10)
                        }
                        skeleton(width: nil, height: 7)
                    }
                }
                HStack(spacing: 10) {
                    ForEach(0..<4) { _ in
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .fill(Color.lmiField)
                            .frame(maxWidth: .infinity)
                            .frame(height: 53)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .cardBackground(padding: 20)
            .opacity(reduceMotion ? 1 : (animating ? 0.65 : 1))
            .animation(reduceMotion ? nil : .easeInOut(duration: 1.2).repeatForever(autoreverses: true), value: animating)
        }
        .padding(.top, 8)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("正在连接 NAS，获取设备状态")
        .onAppear { animating = scenePhase == .active && !reduceMotion }
        .onChange(of: scenePhase) { phase in animating = phase == .active && !reduceMotion }
        .onChange(of: reduceMotion) { reduced in animating = !reduced && scenePhase == .active }
    }

    private func skeleton(width: CGFloat?, height: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: height / 2, style: .continuous)
            .fill(Color.lmiField)
            .frame(width: width, height: height)
    }
}

struct OverviewView: View {
    @EnvironmentObject var app: AppState
    @Binding var tab: Int

    @State private var status: ServerStatus?
    @State private var loading = false
    @State private var error: String?
    @State private var sheet: OverviewSheet?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 14) {
                    if let error {
                        HStack(spacing: 8) {
                            Image(systemName: "wifi.exclamationmark")
                                .foregroundColor(Color.lmiBad)
                            Text(error)
                                .font(.system(size: 12.5))
                                .foregroundColor(Color.lmiBad)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 0)
                        }
                        .padding(12)
                        .background(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .fill(Color.lmiBad.opacity(0.08))
                        )
                    }

                    if let s = status {
                        hostCard(s)
                        resourceCard(s)
                        entryCard
                        serviceCard(s)
                        infoCard(s)
                    } else if error == nil {
                        OverviewLoadingView()
                    }
                }
                .frame(maxWidth: .infinity, alignment: .topLeading)
                .padding(.horizontal, 16)
                .padding(.bottom, 24)
            }
            .background(Color.lmiBg.ignoresSafeArea())
            .navigationTitle("概览")
            .navigationBarTitleDisplayMode(.large)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    NavigationLink {
                        SettingsView()
                    } label: {
                        Image(systemName: "gearshape")
                    }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button {
                        Task { await load() }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                }
            }
            .refreshable { await load() }
            .task { await load() }
            .sheet(item: $sheet) { s in
                switch s {
                case .docker:
                    DockerView().environmentObject(app)
                case .clash:
                    ClashView().environmentObject(app)
                }
            }
        }
    }

    // MARK: - 卡片

    private func hostCard(_ s: ServerStatus) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                ZStack {
                    Circle().fill(Color.lmiOk.opacity(0.12)).frame(width: 44, height: 44)
                    Image(systemName: "server.rack")
                        .font(.system(size: 18))
                        .foregroundColor(Color.lmiOk)
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text(s.host ?? app.server?.host ?? "NAS")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundColor(Color.lmiText)
                    Text("在线 · 已运行 \(Fmt.uptime(s.uptime))")
                        .font(.system(size: 12))
                        .foregroundColor(Color.lmiMuted)
                }
                Spacer()
            }
            Divider().overlay(Color.lmiLine)
            HStack {
                Text(s.wifi?.ssid?.isEmpty == false ? "Wi-Fi \(s.wifi?.ssid ?? "")" : "有线 / 未知网络")
                    .font(.system(size: 12))
                    .foregroundColor(Color.lmiMuted)
                Spacer()
                Text(s.time ?? "")
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundColor(Color.lmiMuted)
            }
        }
        .cardBackground()
    }

    private func resourceCard(_ s: ServerStatus) -> some View {
        VStack(spacing: 14) {
            if let mem = s.mem {
                let used = Double(mem.used ?? 0), total = Double(max(mem.total ?? 1, 1))
                barRow("内存", value: used / total,
                       detail: "\(Fmt.bytes(mem.used)) / \(Fmt.bytes(mem.total))",
                       tint: used / total > 0.85 ? Color.lmiWarn : Color.lmiBlue)
            }
            if let disk = s.disk?.home {
                let pct = (disk.pct ?? 0) / 100
                barRow("数据盘", value: pct,
                       detail: "\(Fmt.bytes(disk.used)) / \(Fmt.bytes(disk.total))",
                       tint: pct > 0.9 ? Color.lmiBad : (pct > 0.75 ? Color.lmiWarn : Color.lmiBlue))
            }
            HStack(spacing: 10) {
                miniStat("负载", String(format: "%.2f", s.load?.first ?? 0))
                miniStat("温度", s.temp.map { String(format: "%.0f°C", $0) } ?? "—")
                miniStat("电量", (s.battery?.cap).map { "\($0)%" } ?? "—")
                miniStat("充电", s.battery?.power_w.map { String(format: "%.1fW", $0) } ?? "—")
            }
        }
        .cardBackground()
    }

    private var entryCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("快捷入口")
                .font(.system(size: 13, weight: .medium))
                .foregroundColor(Color.lmiMuted)
            HStack(spacing: 6) {
                entry("文件", "folder.fill", 1)
                entry("相册", "photo.stack.fill", 2)
                entry("影音", "play.rectangle.fill", 3)
                entry("网盘", "cloud.fill", 4)
                entry("Docker", "shippingbox.fill", 5)
                entry("Mihomo", "checkmark.shield.fill", 6)
            }
        }
        .cardBackground()
    }

    private func entry(_ title: String, _ icon: String, _ target: Int) -> some View {
        Button {
            if target == 5 { sheet = .docker }
            else if target == 6 { sheet = .clash }
            else { tab = target }
        } label: {
            VStack(spacing: 8) {
                ZStack {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(Color.lmiBlue.opacity(0.10))
                        .frame(height: 46)
                    Image(systemName: icon)
                        .font(.system(size: 19))
                        .foregroundColor(Color.lmiBlue)
                }
                Text(title)
                    .font(.system(size: 12))
                    .foregroundColor(Color.lmiText)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
        }
        .buttonStyle(.plain)
        .frame(maxWidth: .infinity)
    }

    private struct Svc: Identifiable {
        let id: String
        let label: String
    }

    private func serviceCard(_ s: ServerStatus) -> some View {
        let svcs = [
            Svc(id: "smbd", label: "SMB 共享"),
            Svc(id: "nmbd", label: "网络邻居"),
            Svc(id: "gui", label: "桌面 GUI"),
            Svc(id: "console", label: "控制台"),
            Svc(id: "timesync", label: "时间同步"),
        ]
        return VStack(alignment: .leading, spacing: 10) {
            Text("服务")
                .font(.system(size: 13, weight: .medium))
                .foregroundColor(Color.lmiMuted)
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                ForEach(svcs) { item in
                    let on = s.services?[item.id] ?? false
                    HStack(spacing: 7) {
                        Circle()
                            .fill(on ? Color.lmiOk : Color.lmiLine)
                            .frame(width: 7, height: 7)
                        Text(item.label)
                            .font(.system(size: 12))
                            .foregroundColor(on ? Color.lmiText : Color.lmiMuted)
                        Spacer(minLength: 0)
                    }
                }
            }
        }
        .cardBackground()
    }

    private func infoCard(_ s: ServerStatus) -> some View {
        VStack(spacing: 0) {
            KVCell(k: "内核", v: s.kernel ?? "—")
            Divider().overlay(Color.lmiLine)
            KVCell(k: "架构", v: s.machine ?? "—")
            Divider().overlay(Color.lmiLine)
            KVCell(k: "端口", v: "控制台 \(s.ports?.http ?? app.server?.port ?? 80) · 相册 \(s.ports?.album ?? 0) · 影音 \(s.ports?.video ?? 0) · 网盘 \(s.ports?.pan ?? 0)")
        }
        .cardBackground()
    }

    private func barRow(_ title: String, value: Double, detail: String, tint: Color) -> some View {
        VStack(spacing: 6) {
            HStack {
                Text(title)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundColor(Color.lmiText)
                Spacer()
                Text(detail)
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundColor(Color.lmiMuted)
            }
            Bar(value: value, tint: tint)
        }
    }

    private func miniStat(_ k: String, _ v: String) -> some View {
        VStack(spacing: 4) {
            Text(v)
                .font(.system(size: 15, weight: .medium, design: .rounded))
                .foregroundColor(Color.lmiText)
            Text(k)
                .font(.system(size: 11))
                .foregroundColor(Color.lmiMuted)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.lmiField)
        )
    }

    // MARK: - 数据

    private func load() async {
        guard let api = app.api else { return }
        loading = true
        do {
            status = try await api.status()
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
        loading = false
    }
}
