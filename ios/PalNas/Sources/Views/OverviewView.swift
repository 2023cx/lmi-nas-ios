import SwiftUI

private enum OverviewSheet: String, Identifiable {
    case docker, clash, ai, parse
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
    @Binding var tab: Int
    @State private var status: ServerStatus?
    @State private var loading = false
    @State private var error: String?
    @State private var sheet: OverviewSheet?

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
                        aiCard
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
                }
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
                stat("充电", s.battery?.power_w.map { String(format: "%.1fW", $0) } ?? "—", "bolt", .indigo)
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
                ZStack {
                    Circle().fill(Color.palBlue.opacity(0.12)).frame(width: 42, height: 42)
                    Image(systemName: "sparkles")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundColor(.palBlue)
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text("AI 助手")
                        .font(.system(size: 15.5, weight: .semibold))
                        .foregroundColor(.palText)
                    Text("本地模型 · 查状态 / 翻文件 / 装容器")
                        .font(.system(size: 11.8))
                        .foregroundColor(.palMuted)
                        .lineLimit(1)
                }
                Spacer(minLength: 6)
                Text("问一问")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(.palBlue)
                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(.palMuted)
            }
            .tappableCard(padding: 14)
        }
        .buttonStyle(CardButtonStyle())
        .accessibilityLabel("AI 助手")
    }

    private var entryCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            heading("快捷入口").padding(.leading, 5)
            HStack(spacing: 0) {
                entry("文件", "OverviewFiles") { tab = 1 }
                entry("相册", "OverviewPhotos") { tab = 2 }
                entry("影音", "OverviewVideos") { tab = 3 }
                entry("网盘", "OverviewCloud") { tab = 4 }
                entry("Docker", "OverviewDocker") { sheet = .docker }
                entry("Mihomo", "OverviewMihomo") { sheet = .clash }
                entrySymbol("链接下载", "arrow.down.circle.fill") { sheet = .parse }
            }
        }
        .overviewPanel(horizontal: 13)
    }

    private func entry(_ title: String, _ asset: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 9) {
                Image(decorative: asset).resizable().scaledToFit().frame(maxWidth: 44, maxHeight: 44)
                Text(title).font(.system(size: 12.3, weight: .medium))
                    .foregroundColor(.palText).lineLimit(1).minimumScaleFactor(0.75)
            }
            .frame(maxWidth: .infinity, minHeight: 68)
            .contentShape(Rectangle())
        }
        .buttonStyle(CardButtonStyle())
    }

    private func entrySymbol(_ title: String, _ symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 9) {
                Image(systemName: symbol)
                    .font(.system(size: 30, weight: .regular))
                    .foregroundColor(Color.palBlue)
                    .frame(maxWidth: 40, maxHeight: 40)
                Text(title).font(.system(size: 12, weight: .medium))
                    .foregroundColor(.palText).lineLimit(1).minimumScaleFactor(0.7)
            }
            .frame(maxWidth: .infinity, minHeight: 68)
            .contentShape(Rectangle())
        }
        .buttonStyle(CardButtonStyle())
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
