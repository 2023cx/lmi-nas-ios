import SwiftUI

struct ConnectView: View {
    @EnvironmentObject var app: AppState

    @State private var host = Store.lastHost
    @State private var port = "80"
    @State private var user = ""
    @State private var password = ""

    @State private var scanning = false
    @State private var found: [DiscoveredServer] = []
    @State private var busy = false
    @State private var error: String?
    @State private var showPassword = false
    @State private var scannedOnce = false

    var body: some View {
        ZStack {
            LinearGradient(colors: [Color(red: 0.969, green: 0.980, blue: 1.0),
                                    Color(red: 0.929, green: 0.949, blue: 0.984)],
                           startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea()

            ScrollView {
                VStack(spacing: 18) {
                    header

                    if scanning || !found.isEmpty { foundCard }

                    formCard

                    if let error {
                        HStack(spacing: 8) {
                            Image(systemName: "exclamationmark.circle.fill")
                                .foregroundColor(Color.lmiBad)
                            Text(error)
                                .font(.system(size: 12.5))
                                .foregroundColor(Color.lmiBad)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 4)
                    }

                    Button {
                        Task { await connect() }
                    } label: {
                        HStack(spacing: 8) {
                            if busy { ProgressView().tint(.white) }
                            Text(busy ? "连接中…" : "连接 NAS")
                                .font(.system(size: 16, weight: .semibold))
                        }
                        .frame(maxWidth: .infinity)
                        .frame(height: 50)
                        .foregroundColor(.white)
                        .background(
                            RoundedRectangle(cornerRadius: 16, style: .continuous)
                                .fill(Color.lmiBlue)
                        )
                        .opacity(busy ? 0.7 : 1)
                    }
                    .disabled(busy)

                    Text("首次连接会自动扫描同一 Wi-Fi 下的 NAS，也可以手动填写 IP。\n账号密码就是控制台（网页端）用的那一套。")
                        .font(.system(size: 11.5))
                        .foregroundColor(Color.lmiMuted)
                        .multilineTextAlignment(.center)
                        .lineSpacing(3)
                        .padding(.top, 2)
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 30)
            }
            .scrollDismissesKeyboard(.interactively)
        }
        .task {
            guard !scannedOnce else { return }
            scannedOnce = true
            if host.isEmpty { await scan() }
        }
    }

    private var header: some View {
        VStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .fill(Color.lmiBlue)
                    .frame(width: 68, height: 68)
                Image(systemName: "externaldrive.connected.to.line.below")
                    .font(.system(size: 30, weight: .light))
                    .foregroundColor(.white)
            }
            .padding(.top, 26)

            Text("LMI NAS")
                .font(.system(size: 27, weight: .semibold))
                .foregroundColor(Color.lmiText)
            Text("私有云 · 手机客户端")
                .font(.system(size: 12.5))
                .foregroundColor(Color.lmiMuted)
        }
    }

    private var foundCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                if scanning { ProgressView().scaleEffect(0.6) }
                Text(scanning ? "正在扫描局域网…" : "发现 \(found.count) 台设备")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundColor(Color.lmiMuted)
                Spacer()
                if !scanning {
                    Button("重新扫描") { Task { await scan() } }
                        .font(.system(size: 12))
                }
            }
            ForEach(found) { s in
                Button {
                    host = s.host
                    port = "\(s.port)"
                    error = nil
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "server.rack")
                            .foregroundColor(Color.lmiBlue)
                        Text(s.label)
                            .font(.system(size: 13.5, weight: .medium, design: .monospaced))
                            .foregroundColor(Color.lmiText)
                        Spacer()
                        Image(systemName: host == s.host ? "checkmark.circle.fill" : "circle")
                            .foregroundColor(host == s.host ? Color.lmiBlue : Color.lmiLine)
                    }
                    .padding(.vertical, 8)
                    .padding(.horizontal, 10)
                    .background(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(Color.lmiField)
                    )
                }
                .buttonStyle(.plain)
            }
        }
        .cardBackground()
    }

    private var formCard: some View {
        VStack(spacing: 14) {
            field("服务器地址") {
                HStack(spacing: 8) {
                    TextField("192.168.1.10", text: $host)
                        .keyboardType(.numbersAndPunctuation)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .font(.system(size: 15, design: .monospaced))
                    Text(":")
                        .foregroundColor(Color.lmiMuted)
                    TextField("80", text: $port)
                        .keyboardType(.numberPad)
                        .frame(width: 56)
                        .font(.system(size: 15, design: .monospaced))
                }
            }

            field("账号") {
                TextField("控制台账号", text: $user)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .font(.system(size: 15))
            }

            field("密码") {
                HStack {
                    if showPassword {
                        TextField("控制台密码", text: $password)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    } else {
                        SecureField("控制台密码", text: $password)
                    }
                    Button {
                        showPassword.toggle()
                    } label: {
                        Image(systemName: showPassword ? "eye.slash" : "eye")
                            .foregroundColor(Color.lmiMuted)
                    }
                }
                .font(.system(size: 15))
            }

            HStack(spacing: 6) {
                Image(systemName: "info.circle")
                    .font(.system(size: 11))
                Text("默认账号 admin / lmi2026，登录后建议在设置里改掉")
                    .font(.system(size: 11.5))
            }
            .foregroundColor(Color.lmiWarn)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .cardBackground()
    }

    @ViewBuilder
    private func field<C: View>(_ label: String, @ViewBuilder content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label)
                .font(.system(size: 12))
                .foregroundColor(Color.lmiMuted)
            content()
                .padding(.horizontal, 12)
                .frame(height: 46)
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(Color.lmiField)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .stroke(Color.lmiLine, lineWidth: 0.5)
                )
        }
    }

    // MARK: - 动作

    private func scan() async {
        guard !scanning else { return }
        scanning = true
        found = []
        let p = Int(port) ?? 80
        let hits = await Discovery.scan(port: p, me: nil) { s in
            Task { @MainActor in
                if !found.contains(s) { found.append(s) }
                if host.isEmpty { host = s.host; port = "\(s.port)" }
            }
        }
        await MainActor.run {
            found = hits
            scanning = false
            if hits.isEmpty && error == nil {
                error = "没扫到设备。确认手机和 NAS 在同一个 Wi-Fi，或手动填 IP。"
            }
        }
    }

    private func connect() async {
        let h = host.trimmingCharacters(in: .whitespacesAndNewlines)
        let u = user.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !h.isEmpty else { error = "请填写服务器地址"; return }
        guard !u.isEmpty else { error = "请填写账号"; return }
        guard !password.isEmpty else { error = "请填写密码"; return }

        busy = true
        error = nil
        var cfg = ServerConfig(host: h, port: Int(port) ?? 80, user: u, password: password)
        let api = LmiAPI(cfg)
        do {
            let st = try await api.status()
            if let p = st.ports {
                cfg.port = p.http ?? cfg.port
                cfg.albumPort = p.album ?? cfg.albumPort
                cfg.videoPort = p.video ?? cfg.videoPort
                cfg.panPort = p.pan ?? cfg.panPort
                cfg.parsePort = p.parse ?? cfg.parsePort
                cfg.linkPort = p.link ?? cfg.linkPort
            }
            app.save(cfg)
        } catch {
            self.error = error.localizedDescription
        }
        busy = false
    }
}
