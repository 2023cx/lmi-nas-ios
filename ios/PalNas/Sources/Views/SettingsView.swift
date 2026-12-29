import SwiftUI

/// 设置：只放「入口」，每项点进去是独立页。
/// 相册备份在相册页右上角，链接下载在首页快捷入口，这里都不再重复。
struct SettingsView: View {
    @EnvironmentObject var app: AppState
    @State private var confirmLogout = false

    var body: some View {
        List {
            Section {
                NavigationLink {
                    ServerDetailView().environmentObject(app)
                } label: {
                    row("server.rack", "服务器", app.server?.display ?? "未连接")
                }
            } header: {
                Text("连接")
            }

            Section {
                NavigationLink {
                    ChangeAccountView()
                } label: {
                    row("key", "修改账号密码", app.server?.user)
                }
            } header: {
                Text("安全")
            } footer: {
                Text("改完相册、影音、网盘会重启几秒，App 会自动用新账号继续连接。")
            }

            Section {
                NavigationLink {
                    NasPowerView().environmentObject(app)
                } label: {
                    row("power", "电源与重启", "重启 / 关机")
                }
                NavigationLink {
                    BatteryCareView().environmentObject(app)
                } label: {
                    row("battery.75", "电池保养", "总开关 · 充满停充 / 低电恢复")
                }
                NavigationLink {
                    NasServicesView().environmentObject(app)
                } label: {
                    row("slider.horizontal.3", "服务管理", "共享 · GUI · 控制台 · 对时")
                }
                NavigationLink {
                    NasShareView().environmentObject(app)
                } label: {
                    row("network", "网络与共享", "WiFi · SMB / WebDAV")
                }
                NavigationLink {
                    NasLogsView().environmentObject(app)
                } label: {
                    row("doc.text", "日志", "7 类服务日志")
                }
            } header: {
                Text("NAS 设备")
            } footer: {
                Text("直接管理 NAS 的电源、电池保养、后台服务、共享设置与运行日志；修改共享密码会立即生效。")
            }

            Section {
                NavigationLink {
                    SystemUpdateView().environmentObject(app)
                } label: {
                    row("arrow.down.circle", "系统更新", "检查并安装")
                }
            } header: {
                Text("系统")
            } footer: {
                Text("从 nas.fush.top 取最新版本号，用浏览器下载更新包后在这里导入，装完 NAS 会自动重启。")
            }

            Section {
                NavigationLink {
                    NasFactoryResetView().environmentObject(app)
                } label: {
                    row("exclamationmark.triangle", "恢复出厂设置", "清空数据盘")
                }
            } header: {
                Text("危险操作")
            } footer: {
                Text("恢复出厂会清空 NAS 数据盘，且必须在本机 NAS 设置页确认；申请发出后 2 分钟内未确认会自动失效。")
            }

            Section {
                NavigationLink {
                    AboutView()
                } label: {
                    row("info.circle", "关于", version)
                }
            }

            Section {
                Button(role: .destructive) {
                    confirmLogout = true
                } label: {
                    Text("退出登录")
                        .font(.system(size: 15, weight: .medium))
                        .frame(maxWidth: .infinity)
                }
            } footer: {
                Text("退出会清除本机钥匙串里的账号密码并回到连接页，需要重新输入才能进入。")
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(Color.palBg)
        .navigationTitle("设置")
        .navigationBarTitleDisplayMode(.inline)
        .tint(.palBlue)
        .alert("退出登录？", isPresented: $confirmLogout) {
            Button("取消", role: .cancel) {}
            Button("退出", role: .destructive) {
                // server 置空后 RootView 会自动切回连接页
                app.forget()
            }
        } message: {
            Text("会清除本机保存的账号密码，并断开与 \(app.server?.display ?? "当前服务器") 的连接。")
        }
    }

    private var version: String {
        let v = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0.0"
        let b = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"
        return "\(v) (\(b))"
    }

    private func row(_ icon: String, _ title: String, _ value: String?) -> some View {
        HStack(spacing: 11) {
            Image(systemName: icon)
                .font(.system(size: 15))
                .foregroundColor(Color.palBlue)
                .frame(width: 22)
            Text(title)
                .font(.system(size: 14.5))
                .foregroundColor(Color.palText)
            Spacer(minLength: 8)
            if let value, !value.isEmpty {
                Text(value)
                    .font(.system(size: 13))
                    .foregroundColor(Color.palMuted)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        }
        .padding(.vertical, 2)
    }
}

// MARK: - 服务器

struct ServerDetailView: View {
    @EnvironmentObject var app: AppState

    var body: some View {
        List {
            if let s = app.server {
                Section("地址") {
                    KVCell(k: "主机", v: s.host)
                    KVCell(k: "控制台端口", v: "\(s.port)")
                    KVCell(k: "登录账号", v: s.user)
                }
                Section("服务端口") {
                    KVCell(k: "相册", v: "\(s.albumPort)")
                    KVCell(k: "影音", v: "\(s.videoPort)")
                    KVCell(k: "网盘", v: "\(s.panPort)")
                    KVCell(k: "链接下载", v: "\(s.linkPort)")
                }
                Section {
                    Text("密码只保存在本机钥匙串，不会上传。要换服务器请用设置页的「退出登录」再重新连接。")
                        .font(.system(size: 12))
                        .foregroundColor(Color.palMuted)
                }
            } else {
                Text("尚未连接").foregroundColor(Color.palMuted)
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(Color.palBg)
        .navigationTitle("服务器")
        .navigationBarTitleDisplayMode(.inline)
        .tint(.palBlue)
    }
}

// MARK: - 修改账号密码（不在设置页里常驻展开）

struct ChangeAccountView: View {
    @EnvironmentObject var app: AppState

    @State private var acc: AccountInfo?
    @State private var newUser = ""
    @State private var newPass = ""
    @State private var confirmPass = ""
    @State private var busy = false
    @State private var msg: String?
    @State private var err: String?
    @State private var loaded = false

    var body: some View {
        Form {
            if acc?.needs_change == true {
                Section {
                    Label("当前还是默认密码，建议改掉", systemImage: "exclamationmark.triangle.fill")
                        .font(.system(size: 12.5))
                        .foregroundColor(Color.palWarn)
                }
            }

            Section {
                TextField("3-32 位字母数字", text: $newUser)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                SecureField("至少 6 位", text: $newPass)
                SecureField("再输一次", text: $confirmPass)
            } header: {
                Text("新账号密码")
            } footer: {
                if let msg {
                    Text(msg).foregroundColor(Color.palOk)
                } else if let err {
                    Text(err).foregroundColor(Color.palBad)
                } else {
                    Text("改完相册、影音、网盘会重启几秒，App 会自动用新账号继续连接。")
                }
            }

            Section {
                Button {
                    Task { await save() }
                } label: {
                    HStack(spacing: 6) {
                        if busy { ProgressView() }
                        Text("保存并重启服务").fontWeight(.medium)
                    }
                    .frame(maxWidth: .infinity)
                }
                .disabled(busy || newPass.isEmpty || confirmPass.isEmpty)
            }
        }
        .scrollContentBackground(.hidden)
        .background(Color.palBg)
        .navigationTitle("账号密码")
        .navigationBarTitleDisplayMode(.inline)
        .tint(.palBlue)
        .task { await load() }
    }

    @MainActor
    private func load() async {
        guard !loaded, let api = app.api else { return }
        loaded = true
        acc = try? await api.account()
        if let u = acc?.user, newUser.isEmpty { newUser = u }
    }

    private func save() async {
        guard let api = app.api, var cfg = app.server else { return }
        let u = newUser.trimmingCharacters(in: .whitespaces)
        guard u.count >= 3 else { err = "账号至少 3 位"; msg = nil; return }
        guard newPass.count >= 6 else { err = "密码至少 6 位"; msg = nil; return }
        guard newPass == confirmPass else { err = "两次输入的密码不一致"; msg = nil; return }

        busy = true
        err = nil
        msg = nil
        do {
            _ = try await api.changeAccount(user: u, pass: newPass)
            cfg.user = u
            cfg.password = newPass
            app.save(cfg)
            msg = "已更新，正在等相册/影音/网盘重启…"
            newPass = ""
            confirmPass = ""
            // 服务端已换新密码，后续请求必须用新凭证
            let fresh = PalAPI(cfg)
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            if let st = try? await fresh.status() {
                msg = "已更新 · \(st.host ?? "") 正常"
                acc = try? await fresh.account()
            } else {
                msg = "已更新，服务可能还在重启，稍后刷新试试"
            }
        } catch {
            err = error.localizedDescription
        }
        busy = false
    }
}

// MARK: - 关于

struct AboutView: View {
    private var version: String {
        let v = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0.0"
        let b = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"
        return "\(v) (\(b))"
    }

    var body: some View {
        List {
            Section {
                KVCell(k: "客户端版本", v: version)
                KVCell(k: "协议", v: "局域网 HTTP · Basic / t 参数鉴权")
                KVCell(k: "最低系统", v: "iOS 16.0")
            }
            Section {
                Text("掌纳思 是跑在手机上的家庭服务器：控制台、相册、影音、网盘、链接下载全部原生对接，密码只存在本机钥匙串。")
                    .font(.system(size: 12.5))
                    .foregroundColor(Color.palMuted)
                    .lineSpacing(3)
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(Color.palBg)
        .navigationTitle("关于")
        .navigationBarTitleDisplayMode(.inline)
        .tint(.palBlue)
    }
}
