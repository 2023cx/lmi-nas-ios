import SwiftUI
import UIKit
import Combine

// MARK: - NAS 系统页（P0：电源与重启 / 服务管理 / 网络与共享 / 日志 / 恢复出厂设置）

private extension View {
    /// 与总览卡片一致的白底圆角面板
    func nasPanel() -> some View {
        self
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
            .background(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(Color.palCard)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .stroke(Color.palLine, lineWidth: 0.6)
            )
    }
}

private func nasBanner(_ text: String, color: Color,
                       icon: String = "info.circle.fill") -> some View {
    HStack(alignment: .top, spacing: 8) {
        Image(systemName: icon)
            .font(.system(size: 13))
            .foregroundColor(color)
            .padding(.top, 1)
        Text(text)
            .font(.system(size: 12.5))
            .foregroundColor(color)
            .lineSpacing(2)
            .fixedSize(horizontal: false, vertical: true)
        Spacer(minLength: 0)
    }
    .padding(12)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(color.opacity(0.09), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
}

private struct NasPill: View {
    let title: String
    var tint: Color = .palBlue
    var filled = false
    var icon: String? = nil
    var disabled = false
    let act: () -> Void

    var body: some View {
        Button(action: act) {
            HStack(spacing: 5) {
                if let icon {
                    Image(systemName: icon).font(.system(size: 11, weight: .semibold))
                }
                Text(title).font(.system(size: 12.5, weight: .medium))
            }
            .foregroundColor(filled ? .white : tint)
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(filled ? tint : tint.opacity(0.12), in: Capsule())
        }
        .buttonStyle(CardButtonStyle())
        .disabled(disabled)
        .opacity(disabled ? 0.45 : 1)
    }
}

private struct NasKV: View {
    let k: String
    let v: String
    var color: Color = .palText

    var body: some View {
        HStack(spacing: 12) {
            Text(k).font(.system(size: 13)).foregroundColor(.palMuted)
            Spacer(minLength: 8)
            Text(v)
                .font(.system(size: 13, weight: .medium))
                .foregroundColor(color)
                .multilineTextAlignment(.trailing)
        }
        .padding(.vertical, 5)
    }
}

private struct NasDot: View {
    let on: Bool

    var body: some View {
        Circle()
            .fill(on ? Color.palOk : Color.gray.opacity(0.45))
            .frame(width: 8, height: 8)
            .frame(width: 15, height: 15)
            .background((on ? Color.palOk : Color.gray).opacity(0.14), in: Circle())
    }
}

// MARK: - 电源与重启

struct NasPowerView: View {
    @EnvironmentObject var app: AppState
    @State private var status: ServerStatus?
    @State private var err: String?
    @State private var notice: String?
    @State private var busy = false
    @State private var pending: String?    // "reboot" / "shutdown"

    var body: some View {
        ScrollView {
            VStack(spacing: 12) {
                deviceCard
                if let notice { nasBanner(notice, color: .palOk, icon: "checkmark.circle.fill") }
                if let err { nasBanner(err, color: .palBad, icon: "exclamationmark.triangle.fill") }
                powerCard(action: "reboot", title: "重启系统", icon: "arrow.clockwise.circle.fill",
                          detail: "立即重启 NAS。重启后会先回到 Android，需要重新进入 Linux 才能回到 NAS；共享与所有连接会断开约 1 分钟。",
                          button: "重启 NAS")
                powerCard(action: "shutdown", title: "关机", icon: "power.circle.fill",
                          detail: "立即关机并断开所有连接。关机后需要按手机电源键重新开机，开机会先进入 Android。",
                          button: "关闭 NAS")
                Text("操作会立即执行且不可撤销，请确认后继续。")
                    .font(.system(size: 11.5))
                    .foregroundColor(.palMuted)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 4)
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, 28)
        }
        .background(Color.palBg.ignoresSafeArea())
        .navigationTitle("电源与重启")
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
        .refreshable { await load() }
        .alert(pending == "reboot" ? "重启 NAS？" : "关闭 NAS？",
               isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } })) {
            Button("取消", role: .cancel) { pending = nil }
            Button(role: .destructive) {
                let act = pending == "reboot" ? "reboot" : "shutdown"
                pending = nil
                Task { await run(act) }
            } label: {
                Text(pending == "reboot" ? "重启" : "关机")
            }
        } message: {
            Text(pending == "reboot"
                 ? "NAS 会立即重启，所有共享与连接断开约 1 分钟；重启后会先回到 Android，需要重新进入 Linux 才能回到 NAS。"
                 : "NAS 会立即关机并失去连接；需要按手机电源键重新开机，开机会先进入 Android。")
        }
    }

    private var deviceCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("当前设备").font(.system(size: 13, weight: .bold)).foregroundColor(.palText)
            NasKV(k: "主机", v: status?.host ?? app.server?.host ?? "—")
            NasKV(k: "运行时长", v: Fmt.uptime(status?.uptime))
            NasKV(k: "内核", v: status?.kernel ?? "—")
            NasKV(k: "电量", v: status?.battery?.cap.map { "\($0)%" } ?? "—")
        }
        .nasPanel()
    }

    private func powerCard(action: String, title: String, icon: String,
                           detail: String, button: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: icon).font(.system(size: 17)).foregroundColor(.palBad)
                Text(title).font(.system(size: 15, weight: .semibold)).foregroundColor(.palText)
            }
            Text(detail)
                .font(.system(size: 12))
                .foregroundColor(.palMuted)
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)
            Button {
                pending = action
            } label: {
                HStack(spacing: 6) {
                    if busy { ProgressView().tint(.white).scaleEffect(0.8) }
                    Text(button).font(.system(size: 14, weight: .semibold))
                }
                .foregroundColor(.white)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 11)
                .background(Color.palBad, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
            .buttonStyle(CardButtonStyle())
            .disabled(busy)
            .opacity(busy ? 0.55 : 1)
        }
        .nasPanel()
    }

    @MainActor private func load() async {
        guard let api = app.api else { return }
        do {
            status = try await api.status()
            if notice == nil { err = nil }
        } catch {
            if notice == nil { err = error.localizedDescription }
        }
    }

    @MainActor private func run(_ action: String) async {
        guard let api = app.api, !busy else { return }
        busy = true
        notice = nil
        err = nil
        defer { busy = false }
        do {
            let r = try await api.power(action: action)
            let base = r.msg ?? (action == "reboot" ? "已发送重启指令" : "已发送关机指令")
            notice = base + "。连接会随即断开，请稍后重连。"
        } catch {
            err = error.localizedDescription
        }
    }
}

// MARK: - 服务管理

struct NasServicesView: View {
    @EnvironmentObject var app: AppState
    @State private var status: ServerStatus?
    @State private var busyKey: String?
    @State private var notice: String?
    @State private var err: String?
    @State private var stopTarget: SvcItem?

    private struct SvcItem: Identifiable {
        let id: String
        let title: String
        let detail: String
        let on: Bool
        let canStop: Bool
    }

    private var items: [SvcItem] {
        let svc = status?.services ?? [:]
        let shareOn = (svc["smbd"] ?? false) && (svc["dufs"] ?? false)
        let guiOn = svc["gui"] ?? false
        let tsOn = svc["timesync"] ?? false
        return [
            SvcItem(id: "nas", title: "SMB / WebDAV 共享",
                    detail: shareOn ? "已运行" : "已停止", on: shareOn, canStop: true),
            SvcItem(id: "gui", title: "图形界面（palgui）",
                    detail: guiOn ? "运行中" : "未运行", on: guiOn, canStop: true),
            SvcItem(id: "palweb", title: "Web 控制台（本 App 连接）",
                    detail: "运行中", on: true, canStop: false),
            SvcItem(id: "timesync", title: "开机对时",
                    detail: tsOn ? "运行中" : "未运行", on: tsOn, canStop: true),
        ]
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 12) {
                if let notice { nasBanner(notice, color: .palOk, icon: "checkmark.circle.fill") }
                if let err { nasBanner(err, color: .palBad, icon: "exclamationmark.triangle.fill") }
                ForEach(items) { item in svcCard(item) }
                Text("「Web 控制台」也是本 App 的连接通道：重启后本页会短暂断连约 5 秒，属正常现象，稍等会自动恢复；停止操作不可撤销，可随时在本页重新启动。")
                    .font(.system(size: 11.5))
                    .foregroundColor(.palMuted)
                    .lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 4)
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, 28)
        }
        .background(Color.palBg.ignoresSafeArea())
        .navigationTitle("服务管理")
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
        .refreshable { await load() }
        .alert(stopTarget?.id == "nas" ? "停止共享服务？" : "停止服务？",
               isPresented: Binding(get: { stopTarget != nil }, set: { if !$0 { stopTarget = nil } })) {
            Button("取消", role: .cancel) { stopTarget = nil }
            Button("停止", role: .destructive) {
                if let t = stopTarget {
                    stopTarget = nil
                    Task { await run(t, "stop") }
                }
            }
        } message: {
            Text(stopTarget?.id == "nas"
                 ? "SMB / WebDAV 会立刻停止，手机与其他设备都会断开共享目录的访问；可随时在本页重新启动。"
                 : "停止后该服务不可用，可随时在本页重新启动。")
        }
    }

    private func svcCard(_ item: SvcItem) -> some View {
        let working = busyKey == item.id
        return VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 8) {
                NasDot(on: item.on)
                Text(item.title).font(.system(size: 14.5, weight: .semibold)).foregroundColor(.palText)
                Spacer(minLength: 6)
                Text(item.detail)
                    .font(.system(size: 11.5))
                    .foregroundColor(item.on ? .palOk : .palMuted)
            }
            HStack(spacing: 8) {
                if item.on {
                    NasPill(title: working ? "处理中…" : "重启", tint: .palBlue, filled: false,
                            icon: "arrow.clockwise", disabled: busyKey != nil) {
                        Task { await run(item, "restart") }
                    }
                    if item.canStop {
                        NasPill(title: "停止", tint: .palBad, filled: false,
                                icon: "stop.fill", disabled: busyKey != nil) {
                            stopTarget = item
                        }
                    }
                } else {
                    NasPill(title: working ? "处理中…" : "启动", tint: .palOk, filled: true,
                            icon: "play.fill", disabled: busyKey != nil) {
                        Task { await run(item, "start") }
                    }
                }
                Spacer(minLength: 0)
            }
        }
        .nasPanel()
    }

    @MainActor private func load() async {
        guard let api = app.api else { return }
        do {
            status = try await api.status()
            if notice == nil { err = nil }
        } catch {
            if notice == nil { err = error.localizedDescription }
        }
    }

    @MainActor private func run(_ item: SvcItem, _ act: String) async {
        guard let api = app.api, busyKey == nil else { return }
        busyKey = item.id
        notice = nil
        err = nil
        defer { busyKey = nil }
        do {
            let r = try await api.service(name: item.id, action: act)
            notice = r.msg ?? "已执行"
            // 重启 GUI / 控制台 / 对时需要一点时间，等一会再刷新状态
            if item.id == "gui" || item.id == "palweb" || (item.id == "timesync" && act != "stop") {
                try? await Task.sleep(nanoseconds: 2_500_000_000)
            }
            await load()
        } catch {
            err = error.localizedDescription
        }
    }
}

// MARK: - 网络与共享

struct NasShareView: View {
    @EnvironmentObject var app: AppState
    @State private var wifi: ServerStatus.Wifi?
    @State private var host: String?
    @State private var smb: NasShareInfo?
    @State private var dav: NasShareInfo?
    @State private var smbPwd = ""
    @State private var davPwd = ""
    @State private var busy: String?
    @State private var stopTarget: String?   // "smb" / "webdav"
    @State private var notice: String?
    @State private var err: String?

    var body: some View {
        ScrollView {
            VStack(spacing: 12) {
                networkCard
                if let notice { nasBanner(notice, color: .palOk, icon: "checkmark.circle.fill") }
                if let err { nasBanner(err, color: .palBad, icon: "exclamationmark.triangle.fill") }
                shareCard(title: "SMB 共享", target: "smb", info: smb, pwd: $smbPwd,
                          hint: "在电脑或手机文件管理器里输入上面的地址与账号密码即可访问共享目录。")
                shareCard(title: "WebDAV", target: "webdav", info: dav, pwd: $davPwd,
                          hint: "支持 WebDAV 的播放器 / 文件管理器填写上面的地址即可。")
                Text("修改共享密码会立即生效；账号是系统账号，不可在这里修改。")
                    .font(.system(size: 11.5))
                    .foregroundColor(.palMuted)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 4)
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, 28)
        }
        .background(Color.palBg.ignoresSafeArea())
        .navigationTitle("网络与共享")
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
        .refreshable { await load() }
        .alert(stopTarget == "smb" ? "停止 SMB 共享？" : "停止 WebDAV？",
               isPresented: Binding(get: { stopTarget != nil }, set: { if !$0 { stopTarget = nil } })) {
            Button("取消", role: .cancel) { stopTarget = nil }
            Button("停止", role: .destructive) {
                if let t = stopTarget {
                    stopTarget = nil
                    Task { await toggle(target: t, running: true) }
                }
            }
        } message: {
            Text(stopTarget == "smb"
                 ? "停止后电脑与其他设备会立刻断开 SMB 共享访问，可随时在本页重新启动。"
                 : "停止后 WebDAV 客户端会立刻断开，可随时在本页重新启动。")
        }
    }

    private var networkCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("网络").font(.system(size: 13, weight: .bold)).foregroundColor(.palText)
            NasKV(k: "Wi-Fi", v: (wifi?.ssid ?? "").isEmpty ? "未连接 / 有线" : (wifi?.ssid ?? ""))
            NasKV(k: "IP 地址", v: (wifi?.ip ?? "").isEmpty ? "—" : (wifi?.ip ?? ""))
            if let s = wifi?.signal, !s.isEmpty { NasKV(k: "信号", v: s) }
            if let r = wifi?.rate, !r.isEmpty { NasKV(k: "速率", v: r) }
            NasKV(k: "主机名", v: host ?? "—")
            Text("Wi-Fi 名称与密码需要在 NAS 本机「设置 → Wi-Fi」里修改。")
                .font(.system(size: 11.5))
                .foregroundColor(.palMuted)
                .padding(.top, 2)
        }
        .nasPanel()
    }

    @ViewBuilder
    private func shareCard(title: String, target: String, info: NasShareInfo?,
                           pwd: Binding<String>, hint: String) -> some View {
        let on = info?.running ?? false
        let changed = info?.changed ?? false
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                NasDot(on: on)
                Text(title).font(.system(size: 15, weight: .semibold)).foregroundColor(.palText)
                Spacer(minLength: 6)
                Text(on ? "运行中" : "未运行")
                    .font(.system(size: 11.5))
                    .foregroundColor(on ? .palOk : .palMuted)
            }
            NasKV(k: "地址", v: info?.addr ?? "—")
            if let p = info?.path, !p.isEmpty { NasKV(k: "目录", v: p) }
            NasKV(k: "账号", v: (info?.user ?? "nas") + "（系统账号，不可修改）")
            NasKV(k: "密码", v: changed ? "已修改" : "默认密码 · 建议修改",
                  color: changed ? .palText : .palWarn)
            Divider()
            SecureField("新密码（4-64 位）", text: pwd)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .font(.system(size: 14))
                .padding(10)
                .background(Color.palField, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            HStack(spacing: 8) {
                NasPill(title: busy == target + "-pwd" ? "应用中…" : "应用密码",
                        tint: .palBlue, filled: true, icon: "key.fill",
                        disabled: busy != nil) {
                    Task { await setPassword(target: target) }
                }
                NasPill(title: on ? "停止服务" : "启动服务",
                        tint: on ? .palBad : .palOk,
                        icon: on ? "stop.fill" : "play.fill",
                        disabled: busy != nil) {
                    if on {
                        stopTarget = target
                    } else {
                        Task { await toggle(target: target, running: false) }
                    }
                }
                Spacer(minLength: 0)
            }
            Text(hint)
                .font(.system(size: 11.5))
                .foregroundColor(.palMuted)
                .fixedSize(horizontal: false, vertical: true)
        }
        .nasPanel()
    }

    private func checkPwd(_ s: String) -> String? {
        if s.count < 4 || s.count > 64 { return "密码需 4-64 个字符" }
        if s.contains("\"") || s.contains("\\") || s.contains("\n") || s.contains("\r") {
            return "密码不能包含引号、反斜杠或换行"
        }
        return nil
    }

    @MainActor private func setPassword(target: String) async {
        guard let api = app.api, busy == nil else { return }
        let p = target == "smb" ? smbPwd : davPwd
        if let e = checkPwd(p) {
            notice = nil
            err = e
            return
        }
        busy = target + "-pwd"
        notice = nil
        err = nil
        defer { busy = nil }
        do {
            let r = try await api.nasConfigSet(action: "password", target: target, pass: p)
            if target == "smb" { smbPwd = "" } else { davPwd = "" }
            notice = r.msg ?? (target == "smb" ? "SMB 密码已更新" : "WebDAV 密码已更新")
            await load()
        } catch {
            err = error.localizedDescription
        }
    }

    @MainActor private func toggle(target: String, running: Bool) async {
        guard let api = app.api, busy == nil else { return }
        busy = target + "-svc"
        notice = nil
        err = nil
        defer { busy = nil }
        do {
            let r = try await api.nasConfigSet(action: running ? "stop" : "start", target: target)
            notice = r.msg ?? (running ? "已停止" : "正在启动")
            if !running { try? await Task.sleep(nanoseconds: 1_500_000_000) }
            await load()
        } catch {
            err = error.localizedDescription
        }
    }

    @MainActor private func load() async {
        guard let api = app.api else { return }
        do {
            let s = try await api.status()
            let c = try await api.nasConfig()
            wifi = s.wifi
            host = s.host
            smb = c.smb
            dav = c.webdav
            if notice == nil { err = nil }
        } catch {
            if notice == nil { err = error.localizedDescription }
        }
    }
}

// MARK: - 日志

struct NasLogsView: View {
    @EnvironmentObject var app: AppState
    @State private var source = "palgui"
    @State private var lines = 200
    @State private var auto = false
    @State private var text = ""
    @State private var path = ""
    @State private var err: String?
    @State private var loading = false
    @State private var copied = false

    private let ticker = Timer.publish(every: 2, on: .main, in: .common).autoconnect()
    private struct LogSource: Identifiable {
        let id: String
        let name: String
    }
    private let sources: [LogSource] = [
        LogSource(id: "palgui", name: "GUI（palgui）"),
        LogSource(id: "nas", name: "NAS 启动"),
        LogSource(id: "dufs", name: "WebDAV（dufs）"),
        LogSource(id: "samba", name: "Samba"),
        LogSource(id: "timesync", name: "对时"),
        LogSource(id: "kmsterm", name: "命令行（kmsterm）"),
        LogSource(id: "palweb", name: "Web 控制台"),
    ]

    var body: some View {
        ScrollView {
            VStack(spacing: 12) {
                controls
                if let err { nasBanner(err, color: .palBad, icon: "exclamationmark.triangle.fill") }
                logBox
                if !path.isEmpty {
                    Text(path)
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundColor(.palMuted)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 4)
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, 28)
        }
        .background(Color.palBg.ignoresSafeArea())
        .navigationTitle("日志")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: "\(source)-\(lines)") { await load() }
        .onReceive(ticker) { _ in
            if auto { Task { await load() } }
        }
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("日志源").font(.system(size: 13)).foregroundColor(.palMuted)
                Spacer()
                Picker("日志源", selection: $source) {
                    ForEach(sources) { s in Text(s.name).tag(s.id) }
                }
                .pickerStyle(.menu)
                .tint(.palBlue)
            }
            HStack {
                Text("行数").font(.system(size: 13)).foregroundColor(.palMuted)
                Spacer()
                Picker("行数", selection: $lines) {
                    ForEach([100, 200, 500, 1000], id: \.self) { n in Text("\(n) 行").tag(n) }
                }
                .pickerStyle(.menu)
                .tint(.palBlue)
            }
            HStack(spacing: 8) {
                NasPill(title: "刷新", icon: "arrow.clockwise", disabled: loading) {
                    Task { await load() }
                }
                NasPill(title: auto ? "自动刷新：开" : "自动刷新：关",
                        tint: auto ? .palOk : .palMuted, filled: auto,
                        icon: auto ? "pause.fill" : "play.fill") { auto.toggle() }
                NasPill(title: copied ? "已复制" : "复制", tint: .palMuted, icon: "doc.on.doc") {
                    UIPasteboard.general.string = text
                    copied = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { copied = false }
                }
                Spacer(minLength: 0)
            }
            .padding(.top, 2)
        }
        .nasPanel()
    }

    private var logBox: some View {
        ScrollViewReader { proxy in
            ScrollView {
                Text(text.isEmpty ? "（暂无日志）" : text)
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundColor(Color(red: 0.88, green: 0.92, blue: 0.98))
                    .lineSpacing(2)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
                    .id("logBottom")
            }
            .background(Color(red: 0.07, green: 0.09, blue: 0.13),
                        in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .frame(height: 460)
            .onChange(of: text) { _ in
                proxy.scrollTo("logBottom", anchor: .bottom)
            }
        }
    }

    @MainActor private func load() async {
        guard let api = app.api, !loading else { return }
        loading = true
        defer { loading = false }
        do {
            let r = try await api.logTail(name: source, lines: lines)
            text = r.text ?? ""
            path = r.path ?? ""
            err = nil
        } catch {
            if !Task.isCancelled { err = error.localizedDescription }
        }
    }
}

// MARK: - 恢复出厂设置

struct NasFactoryResetView: View {
    @EnvironmentObject var app: AppState
    @State private var acc: AccountInfo?
    @State private var password = ""
    @State private var busy = false
    @State private var confirm = false
    @State private var notice: String?
    @State private var err: String?
    @State private var expiresAt: Date?
    @State private var now = Date()

    private let ticker = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    private var remaining: Int {
        guard let expiresAt else { return 0 }
        return max(0, Int(expiresAt.timeIntervalSince(now).rounded(.up)))
    }

    private var defaultPwd: Bool {
        acc?.needs_change == true
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 12) {
                warnCard
                accountCard
                if let notice { nasBanner(notice, color: .palOk, icon: "checkmark.circle.fill") }
                if let err { nasBanner(err, color: .palBad, icon: "exclamationmark.triangle.fill") }
                if expiresAt != nil { countdownCard }
                sendCard
                noteCard
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, 28)
        }
        .background(Color.palBg.ignoresSafeArea())
        .navigationTitle("恢复出厂设置")
        .navigationBarTitleDisplayMode(.inline)
        .task { await loadAccount() }
        .onReceive(ticker) { _ in now = Date() }
        .alert("发送恢复出厂申请？", isPresented: $confirm) {
            Button("取消", role: .cancel) {}
            Button("发送申请", role: .destructive) { Task { await send() } }
        } message: {
            Text("这只是向 NAS 发送申请，不会立刻清空。还需在 2 分钟内在手机 NAS 本机确认，才会真正执行恢复并重启。")
        }
    }

    private var warnCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("不可撤销，请先备份重要数据", systemImage: "exclamationmark.triangle.fill")
                .font(.system(size: 13, weight: .bold))
                .foregroundColor(.palBad)
            Text("恢复出厂会完整清空 NAS 数据盘：文件、相册、影音、应用数据和回收站；同时重置管理员、共享与 Wi-Fi 设置。Android、双系统引导和当前 NAS 版本会保留。")
                .font(.system(size: 12))
                .foregroundColor(.palBad)
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(Color.palBad.opacity(0.07), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous)
            .stroke(Color.palBad.opacity(0.35), lineWidth: 0.8))
    }

    private var accountCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("管理员账号").font(.system(size: 13, weight: .bold)).foregroundColor(.palText)
            NasKV(k: "账号", v: acc?.user ?? app.server?.user ?? "—")
            NasKV(k: "密码状态", v: defaultPwd ? "默认密码 · 必须先修改" : "已修改",
                  color: defaultPwd ? .palWarn : .palText)
            if defaultPwd {
                Text("当前仍是默认密码，服务端会拒绝恢复出厂申请。请先到「设置 → 修改账号密码」改掉再回来。")
                    .font(.system(size: 11.5))
                    .foregroundColor(.palWarn)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .nasPanel()
    }

    private var countdownCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: remaining > 0 ? "timer" : "xmark.circle.fill")
                    .foregroundColor(remaining > 0 ? .palWarn : .palMuted)
                Text(remaining > 0 ? "等待本机确认 · 剩余 \(remaining) 秒" : "申请已过期")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(remaining > 0 ? .palWarn : .palMuted)
            }
            Text(remaining > 0
                 ? "请在手机上打开 NAS 本机「设置 → 恢复出厂设置」，点确认后才会清空数据并重启回 NAS（REC）。超时未确认会自动失效，不会执行。"
                 : "本次申请已失效，没有任何数据被清空。需要的话重新输入密码再发送。")
                .font(.system(size: 12))
                .foregroundColor(.palMuted)
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)
        }
        .nasPanel()
    }

    private var sendCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("发送申请").font(.system(size: 13, weight: .bold)).foregroundColor(.palText)
            SecureField("当前管理员密码", text: $password)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .font(.system(size: 14))
                .padding(10)
                .background(Color.palField, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            Button {
                confirm = true
            } label: {
                HStack(spacing: 6) {
                    if busy { ProgressView().tint(.white).scaleEffect(0.8) }
                    Text("发送恢复出厂申请").font(.system(size: 14, weight: .semibold))
                }
                .foregroundColor(.white)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 11)
                .background(Color.palBad, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
            .buttonStyle(CardButtonStyle())
            .disabled(busy || password.isEmpty)
            .opacity(busy || password.isEmpty ? 0.5 : 1)
        }
        .nasPanel()
    }

    private var noteCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("说明").font(.system(size: 13, weight: .bold)).foregroundColor(.palText)
            Text("· App 只负责发送申请，不能远程一键清空。\n· 必须在手机 NAS 本机设置页确认，2 分钟内有效。\n· 确认后设备会自动重启进入 NAS（REC）执行恢复，再回到 NAS 系统。")
                .font(.system(size: 12))
                .foregroundColor(.palMuted)
                .lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)
        }
        .nasPanel()
    }

    @MainActor private func loadAccount() async {
        guard let api = app.api else { return }
        acc = try? await api.account()
    }

    @MainActor private func send() async {
        guard let api = app.api, !busy else { return }
        let pw = password
        guard !pw.isEmpty else {
            err = "请输入当前管理员密码"
            return
        }
        busy = true
        notice = nil
        err = nil
        defer { busy = false }
        do {
            let r = try await api.factoryRequest(password: pw)
            let sec = r.expires ?? 120
            expiresAt = Date().addingTimeInterval(TimeInterval(sec))
            now = Date()
            notice = "申请已发送：请在 \(sec) 秒内到手机 NAS 本机确认。"
            password = ""
        } catch {
            err = error.localizedDescription
        }
    }
}
