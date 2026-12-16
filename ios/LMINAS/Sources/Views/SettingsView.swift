import SwiftUI

struct SettingsView: View {
    @EnvironmentObject var app: AppState
    @Environment(\.dismiss) private var dismiss

    @State private var acc: AccountInfo?
    @State private var newUser = ""
    @State private var newPass = ""
    @State private var confirmPass = ""
    @State private var busy = false
    @State private var msg: String?
    @State private var err: String?
    @State private var confirmForget = false
    @State private var showParse = false

    private var backupCard: some View {
        NavigationLink {
            BackupView()
        } label: {
            HStack(spacing: 11) {
                Image(systemName: "icloud.and.arrow.up")
                    .font(.system(size: 16))
                    .foregroundColor(Color.lmiBlue)
                VStack(alignment: .leading, spacing: 2) {
                    Text("相册自动备份")
                        .font(.system(size: 14))
                        .foregroundColor(Color.lmiText)
                    Text(LmiBackup.shared.enabled ? "已开启，只传新增照片" : "把手机照片增量传到 NAS")
                        .font(.system(size: 11))
                        .foregroundColor(Color.lmiMuted)
                }
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(Color.lmiMuted)
            }
            .tappableCard()
        }
        .buttonStyle(CardButtonStyle())
    }

    private var parseCard: some View {
        Button {
            showParse = true
        } label: {
            HStack(spacing: 11) {
                Image(systemName: "arrow.down.circle")
                    .font(.system(size: 16))
                    .foregroundColor(Color.lmiBlue)
                VStack(alignment: .leading, spacing: 2) {
                    Text("链接下载")
                        .font(.system(size: 14))
                        .foregroundColor(Color.lmiText)
                    Text("B站 / 抖音 / 快手 / 小红书，选清晰度下载进影音库")
                        .font(.system(size: 11))
                        .foregroundColor(Color.lmiMuted)
                        .lineLimit(1)
                }
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(Color.lmiMuted)
            }
            .tappableCard()
        }
        .buttonStyle(CardButtonStyle())
    }

    private var version: String {
        let v = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0.0"
        let b = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"
        return "\(v) (\(b))"
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                serverCard
                accountCard
                actionCard
                backupCard
                parseCard
                aboutCard
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 26)
        }
        .background(Color.lmiBg.ignoresSafeArea())
        .navigationTitle("设置")
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
        .sheet(isPresented: $showParse) { ParseView() }
        .alert("断开当前服务器？", isPresented: $confirmForget) {
            Button("取消", role: .cancel) {}
            Button("断开", role: .destructive) {
                app.forget()
                dismiss()
            }
        } message: {
            Text("会清除本机保存的账号密码，需要重新连接。")
        }
    }

    // MARK: - 卡片

    private var serverCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("服务器")
                .font(.system(size: 13, weight: .medium))
                .foregroundColor(Color.lmiMuted)
            if let s = app.server {
                KVCell(k: "地址", v: s.display)
                Divider().overlay(Color.lmiLine)
                KVCell(k: "相册 / 影音 / 网盘", v: "\(s.albumPort) / \(s.videoPort) / \(s.panPort)")
                Divider().overlay(Color.lmiLine)
                KVCell(k: "登录账号", v: acc?.user ?? s.user)
            }
        }
        .cardBackground()
    }

    private var accountCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("修改账号密码")
                .font(.system(size: 13, weight: .medium))
                .foregroundColor(Color.lmiMuted)

            if acc?.needs_change == true {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 11))
                    Text("当前还是默认密码，建议改掉")
                        .font(.system(size: 11.5))
                    Spacer(minLength: 0)
                }
                .foregroundColor(Color.lmiWarn)
            }

            labeled("新账号") {
                TextField("3-32 位字母数字", text: $newUser)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
            }
            labeled("新密码") {
                SecureField("至少 6 位", text: $newPass)
            }
            labeled("确认密码") {
                SecureField("再输一次", text: $confirmPass)
            }

            Button {
                Task { await saveAccount() }
            } label: {
                HStack(spacing: 6) {
                    if busy { ProgressView().tint(.white) }
                    Text("保存并重启服务")
                        .font(.system(size: 14, weight: .semibold))
                }
                .frame(maxWidth: .infinity)
                .frame(height: 44)
                .foregroundColor(.white)
                .background(
                    RoundedRectangle(cornerRadius: 13, style: .continuous)
                        .fill(Color.lmiBlue)
                )
                .opacity(busy ? 0.65 : 1)
            }
            .disabled(busy)

            if let msg {
                Text(msg)
                    .font(.system(size: 11.5))
                    .foregroundColor(Color.lmiOk)
            }
            if let err {
                Text(err)
                    .font(.system(size: 11.5))
                    .foregroundColor(Color.lmiBad)
            }

            Text("改完相册、影音、网盘会重启几秒；App 会自动用新账号继续连接。")
                .font(.system(size: 11))
                .foregroundColor(Color.lmiMuted)
        }
        .cardBackground()
    }

    private var actionCard: some View {
        VStack(spacing: 0) {
            Button {
                confirmForget = true
            } label: {
                HStack {
                    Image(systemName: "arrow.triangle.2.circlepath")
                        .foregroundColor(Color.lmiBlue)
                    Text("更换服务器 / 重新扫描")
                        .font(.system(size: 14))
                        .foregroundColor(Color.lmiText)
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(Color.lmiLine)
                }
                .padding(.vertical, 12)
                .rowHitTarget()
            }
            .buttonStyle(.plain)

            Divider().overlay(Color.lmiLine)

            Button {
                if let s = app.server {
                    let api = LmiAPI(s)
                    Task {
                        if let st = try? await api.status() {
                            msg = "连接正常 · \(st.host ?? s.host) · \(st.time ?? "")"
                            err = nil
                        } else {
                            err = "连不上 \(s.display)"
                            msg = nil
                        }
                    }
                }
            } label: {
                HStack {
                    Image(systemName: "bolt.horizontal.circle")
                        .foregroundColor(Color.lmiBlue)
                    Text("测试连接")
                        .font(.system(size: 14))
                        .foregroundColor(Color.lmiText)
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(Color.lmiLine)
                }
                .padding(.vertical, 12)
                .rowHitTarget()
            }
            .buttonStyle(.plain)
        }
        .cardBackground(padding: 14)
    }

    private var aboutCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("关于")
                .font(.system(size: 13, weight: .medium))
                .foregroundColor(Color.lmiMuted)
            KVCell(k: "客户端版本", v: version)
            Divider().overlay(Color.lmiLine)
            KVCell(k: "协议", v: "局域网 HTTP · Basic / t 参数鉴权")
            Divider().overlay(Color.lmiLine)
            Text("LMI NAS 是跑在手机上的家庭服务器：控制台、相册、影音、网盘四个服务全部原生对接，密码只存在本机 Keychain。")
                .font(.system(size: 11.5))
                .foregroundColor(Color.lmiMuted)
                .lineSpacing(3)
                .padding(.top, 4)
        }
        .cardBackground()
    }

    private func labeled<C: View>(_ label: String, @ViewBuilder content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(label)
                .font(.system(size: 11.5))
                .foregroundColor(Color.lmiMuted)
            content()
                .font(.system(size: 14))
                .padding(.horizontal, 12)
                .frame(height: 44)
                .background(
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .fill(Color.lmiField)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .stroke(Color.lmiLine, lineWidth: 0.5)
                )
        }
    }

    // MARK: - 动作

    private func load() async {
        guard let api = app.api else { return }
        acc = try? await api.account()
        if let u = acc?.user, newUser.isEmpty { newUser = u }
    }

    private func saveAccount() async {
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
            // 服务端已经换成新密码，之后的请求必须用新凭证
            let fresh = LmiAPI(cfg)
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            if let st = try? await fresh.status() {
                msg = "已更新 · \(st.host ?? "") 正常"
                acc = try? await fresh.account()
            } else {
                msg = "已更新，服务可能还在重启，稍后回来刷新"
            }
        } catch {
            err = error.localizedDescription
        }
        busy = false
    }
}
