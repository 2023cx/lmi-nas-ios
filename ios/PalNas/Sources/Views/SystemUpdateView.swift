import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// 系统更新（iOS）：与安卓端 UpdateView 同流程。
/// 版本号取自 nas.fush.top 的 check.php；App 不下包，只给浏览器的下载链接；
/// 用户下完在「文件」里选包，校验 sha256 后分片推给 NAS → 安装 → NAS 自动重启。
struct SystemUpdateView: View {
    @EnvironmentObject var app: AppState
    @StateObject private var engine = UpdateEngine()

    @State private var picking = false
    @State private var confirmInstall = false
    @State private var showBase = false
    @State private var baseDraft = ""
    @State private var copied = false

    var body: some View {
        ScrollView {
            VStack(spacing: 12) {
                warnCard
                versionCard
                if engine.hasNewer && !engine.downloadURL.isEmpty { downloadCard }
                importCard
                if engine.running { progressCard }
                if let r = engine.result { resultCard(r) }
                noteCard
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, 28)
        }
        .background(Color.palBg.ignoresSafeArea())
        .navigationTitle("系统更新")
        .navigationBarTitleDisplayMode(.inline)
        .task { if let s = app.server { await engine.refresh(server: s) } }
        .fileImporter(isPresented: $picking,
                      allowedContentTypes: [.data],
                      allowsMultipleSelection: false) { res in
            switch res {
            case .success(let urls):
                guard let u = urls.first else { return }
                Task {
                    if await engine.stage(u) { confirmInstall = true }
                }
            case .failure(let e):
                engine.noteError("选文件失败：\(e.localizedDescription)")
            }
        }
        .sheet(isPresented: $showBase) { baseSheet }
    }

    // MARK: - 提醒

    private var warnCard: some View {
        panel(Color.palWarn.opacity(0.09), Color.palWarn.opacity(0.30)) {
            Label("更新前请先备份", systemImage: "exclamationmark.triangle.fill")
                .font(.system(size: 13, weight: .bold))
                .foregroundColor(Color.palWarn)
            Text("安装完成后 NAS 会自动重启一次（约 1 分钟）。"
                 + "更新只覆盖系统文件、不动 /home 里的资料，但重要数据请先自行备份到电脑或另一台设备。")
                .font(.system(size: 12))
                .foregroundColor(Color.palWarn)
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: - 版本

    private var versionCard: some View {
        panel {
            Text("可用更新")
                .font(.system(size: 13, weight: .bold))
                .foregroundColor(Color.palText)

            HStack(spacing: 8) {
                Text("NAS 当前版本")
                    .font(.system(size: 12))
                    .foregroundColor(Color.palMuted)
                Text(engine.localVersion.isEmpty ? "未知" : engine.localVersion)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(Color.palText)
                Spacer(minLength: 8)
                if engine.checking {
                    ProgressView().scaleEffect(0.7)
                }
            }

            statusLine

            if let notes = engine.release?.notes, !notes.isEmpty {
                Text(notes)
                    .font(.system(size: 12))
                    .foregroundColor(Color.palMuted)
                    .lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let meta = sizeLine {
                Text(meta)
                    .font(.system(size: 11.5))
                    .foregroundColor(Color.palMuted)
            }
            if let sha = shaLine {
                Text(sha)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundColor(Color.palMuted.opacity(0.85))
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            HStack(spacing: 8) {
                pill("重新检查", icon: "arrow.clockwise", disabled: engine.checking) {
                    Task { if let s = app.server { await engine.refresh(server: s) } }
                }
                pill("更新源", tint: .palMuted, icon: "link") {
                    baseDraft = engine.base
                    showBase = true
                }
                Spacer(minLength: 0)
            }
            .padding(.top, 2)

            Text(engine.base)
                .font(.system(size: 10.5))
                .foregroundColor(Color.palMuted.opacity(0.8))
                .lineLimit(1)
                .truncationMode(.middle)
        }
    }

    @ViewBuilder
    private var statusLine: some View {
        if engine.checking {
            Text("正在查询更新服务器…")
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundColor(Color.palMuted)
        } else if let e = engine.checkError {
            Text("查不到更新信息：\(e)")
                .font(.system(size: 12.5, weight: .medium))
                .foregroundColor(Color.palBad)
                .fixedSize(horizontal: false, vertical: true)
        } else if engine.hasNewer {
            Text("发现新版本 \(engine.release?.latest ?? "")")
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundColor(Color.palBlue)
        } else if let latest = engine.release?.latest, !latest.isEmpty {
            Text(engine.localVersion.isEmpty ? "服务器最新 \(latest)" : "已是最新（\(engine.localVersion)）")
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundColor(Color.palOk)
        } else {
            Text("服务器还没发布任何版本")
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundColor(Color.palMuted)
        }
    }

    private var sizeLine: String? {
        guard let r = engine.release else { return nil }
        var parts: [String] = []
        if let b = r.bytes, b > 0 { parts.append("包大小 \(Fmt.bytes(b))") }
        if let p = r.published, !p.isEmpty { parts.append("发布于 \(p)") }
        return parts.isEmpty ? nil : parts.joined(separator: "  ·  ")
    }

    private var shaLine: String? {
        guard let s = engine.release?.sha256, !s.isEmpty else {
            return engine.release == nil ? nil : "（服务器没提供校验值）"
        }
        return "sha256 " + UpdateEngine.abbrevSHA(s)
    }

    // MARK: - ① 浏览器下载

    private var downloadCard: some View {
        panel {
            Text("① 用浏览器下载更新包")
                .font(.system(size: 13, weight: .bold))
                .foregroundColor(Color.palText)
            Text("点下面的链接会交给浏览器下载（App 不下载）。下完再回到这里做第 2 步。")
                .font(.system(size: 12))
                .foregroundColor(Color.palMuted)
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)

            Text(engine.downloadURL)
                .font(.system(size: 11.5))
                .foregroundColor(Color.palBlue)
                .textSelection(.enabled)
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(10)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color.palBlue.opacity(0.06))
                )

            HStack(spacing: 8) {
                pill(copied ? "已复制" : "复制链接", tint: .palMuted, icon: "doc.on.doc") { copyLink() }
                pill("用浏览器打开", filled: true, icon: "safari") { openLink() }
                Spacer(minLength: 0)
            }
        }
    }

    private func copyLink() {
        UIPasteboard.general.string = engine.downloadURL
        copied = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) { copied = false }
    }

    private func openLink() {
        guard let u = URL(string: engine.downloadURL) else { return }
        UIApplication.shared.open(u)
    }

    // MARK: - ② 导入

    private var importCard: some View {
        panel {
            Text("② 导入下载好的更新包")
                .font(.system(size: 13, weight: .bold))
                .foregroundColor(Color.palText)
            Text("在系统「文件」或「下载」里选 lmi-nas-*.tar.gz，选中后会自动校验并推送到 NAS。")
                .font(.system(size: 12))
                .foregroundColor(Color.palMuted)
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)

            pill("选择更新包", filled: true, icon: "folder", disabled: engine.running) {
                picking = true
            }
            .padding(.top, 2)

            // 推送失败时包还在内存里，不必重新去「文件」里选一遍
            if engine.hasStaged && engine.result != nil && !engine.running {
                pill("重试安装", tint: .palWarn, icon: "arrow.clockwise") {
                    Task { if let s = app.server { await engine.install(server: s) } }
                }
            }

            if !engine.stagedName.isEmpty {
                Text("已选择 \(engine.stagedName)（\(Fmt.bytes(engine.stagedSize))）"
                     + (engine.hasStaged ? "，校验通过" : ""))
                    .font(.system(size: 11.5))
                    .foregroundColor(engine.hasStaged ? Color.palOk : Color.palMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .alert("开始安装？", isPresented: $confirmInstall) {
            Button("取消", role: .cancel) { engine.clearResult() }
            Button("安装并重启") {
                Task { if let s = app.server { await engine.install(server: s) } }
            }
        } message: {
            Text("会把 \(engine.stagedName)（\(Fmt.bytes(engine.stagedSize))）推送到 NAS 并立即安装，"
                 + "完成后 NAS 自动重启约 1 分钟。期间 App 会连不上，属正常现象。")
        }
    }

    // MARK: - 进度 / 结果

    private var progressCard: some View {
        panel {
            Text("进行中")
                .font(.system(size: 13, weight: .bold))
                .foregroundColor(Color.palText)
            Text(engine.phaseText)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundColor(Color.palText)
                .fixedSize(horizontal: false, vertical: true)
            ProgressView(value: min(1, max(0, engine.progress)))
                .tint(Color.palBlue)
            Text("\(Int(engine.progress * 100))%")
                .font(.system(size: 11.5))
                .foregroundColor(Color.palMuted)
        }
    }

    private func resultCard(_ text: String) -> some View {
        let bad = engine.resultBad
        return panel(bad ? Color.palBad.opacity(0.07) : Color.palOk.opacity(0.08),
                     bad ? Color.palBad.opacity(0.28) : Color.palOk.opacity(0.28)) {
            Text(text)
                .font(.system(size: 12.5))
                .foregroundColor(bad ? Color.palBad : Color.palOk)
                .lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var noteCard: some View {
        Text("更新只写系统文件（用户态 P0）：不碰内核、引导、分区表和账号密钥，也不动 /home 里的照片和影片。"
             + "同一个包重复导入是安全的，装到一半失败不会把系统写坏。")
            .font(.system(size: 11.5))
            .foregroundColor(Color.palMuted)
            .lineSpacing(3)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 4)
            .padding(.top, 2)
    }

    // MARK: - 更新源

    private var baseSheet: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("https://nas.fush.top/api", text: $baseDraft)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                        .font(.system(size: 14))
                } header: {
                    Text("更新服务器地址")
                } footer: {
                    Text("填到 check.php 所在目录，例如 https://nas.fush.top/api。"
                         + "这里只用来查版本号和取下载链接，App 不会从这里下载。")
                }
                Section {
                    Button("恢复默认（\(UpdateEngine.defaultBase)）") {
                        baseDraft = UpdateEngine.defaultBase
                    }
                    .font(.system(size: 13))
                }
            }
            .navigationTitle("更新源")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { showBase = false }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        engine.setBase(baseDraft)
                        showBase = false
                        Task { if let s = app.server { await engine.refresh(server: s) } }
                    }
                    .fontWeight(.semibold)
                }
            }
        }
        .presentationDetents([.medium])
    }

    // MARK: - 小件

    private func panel<Content: View>(_ fill: Color = Color.palCard,
                                      _ stroke: Color = Color.palLine,
                                      @ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) { content() }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
            .background(
                RoundedRectangle(cornerRadius: 18, style: .continuous).fill(fill)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(stroke, lineWidth: 0.6)
            )
    }

    private func pill(_ title: String, tint: Color = .palBlue, filled: Bool = false,
                      icon: String? = nil, disabled: Bool = false,
                      action: @escaping () -> Void) -> some View {
        Button(action: action) {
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
