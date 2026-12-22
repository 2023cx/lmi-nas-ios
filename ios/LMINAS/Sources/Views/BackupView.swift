import SwiftUI
import Photos

/// 相册备份页（原生）：一眼看清「传了多少 / 还差多少 / 现在在传什么」
struct BackupView: View {
    @EnvironmentObject var app: AppState
    @ObservedObject private var engine = LmiBackup.shared

    @State private var auto = LmiBackup.shared.enabled
    @State private var wifi = LmiBackup.shared.wifiOnly
    @State private var denyHint = false
    @State private var showFailed = false

    var body: some View {
        ScrollView {
            VStack(spacing: 12) {
                heroCard
                if engine.running || engine.stopping || !engine.result.isEmpty {
                    liveCard
                }
                actionButton
                switchCard
                noteCard
            }
            .padding(.horizontal, 16)
            .padding(.top, 6)
            .padding(.bottom, 28)
        }
        .background(Color.lmiBg.ignoresSafeArea())
        .navigationTitle("相册备份")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await engine.summary() }
        .task { await engine.summary() }
        .alert("没有相册权限", isPresented: $denyHint) {
            Button("知道了", role: .cancel) {}
        } message: {
            Text("去 设置 → 隐私与安全性 → 照片，允许 掌纳思 访问相册后再回来。")
        }
    }

    // MARK: - 总览

    private var heroCard: some View {
        VStack(spacing: 13) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("已备份")
                        .font(.system(size: 11))
                        .foregroundColor(Color.lmiMuted)
                    HStack(alignment: .firstTextBaseline, spacing: 5) {
                        Text(engine.backedCount.formatted())
                            .font(.system(size: 30, weight: .bold, design: .rounded))
                            .foregroundColor(Color.lmiText)
                        Text("/ \(engine.totalCount.formatted()) 张")
                            .font(.system(size: 12))
                            .foregroundColor(Color.lmiMuted)
                    }
                }
                Spacer(minLength: 8)
                statusPill
            }

            Bar(value: engine.backedRatio,
                tint: engine.todoCount == 0 ? Color.lmiOk : Color.lmiBlue)

            HStack(spacing: 6) {
                Text(engine.todoCount > 0
                     ? "还有 \(engine.todoCount.formatted()) 张没备"
                     : "全部备完了")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(engine.todoCount > 0 ? Color.lmiBlue : Color.lmiOk)
                Spacer(minLength: 8)
                Text(engine.lastLine)
                    .font(.system(size: 11))
                    .foregroundColor(Color.lmiMuted)
                    .lineLimit(1)
                    .truncationMode(.head)
            }
        }
        .cardBackground()
    }

    private var statusPill: some View {
        HStack(spacing: 5) {
            Circle()
                .fill(pillColor)
                .frame(width: 6, height: 6)
            Text(pillText)
                .font(.system(size: 11, weight: .semibold))
                .foregroundColor(pillColor)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 5)
        .background(
            Capsule().fill(pillColor.opacity(0.10))
        )
    }

    private var pillText: String {
        if engine.stopping { return "正在停止" }
        if engine.running { return engine.phase.rawValue }
        if engine.result.isEmpty { return "空闲" }
        switch engine.phase {
        case .done: return "已完成"
        case .stopped: return "已停止"
        case .failed: return "出错了"
        default: return "空闲"
        }
    }

    private var pillColor: Color {
        if engine.stopping { return .lmiWarn }
        if engine.running { return .lmiBlue }
        switch engine.phase {
        case .done: return .lmiOk
        case .stopped: return .lmiMuted
        case .failed: return .lmiBad
        default: return .lmiMuted
        }
    }

    // MARK: - 本轮进度

    private var liveCard: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 8) {
                Text(engine.running ? "正在备份" : "上次结果")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(Color.lmiText)
                if engine.running {
                    ProgressView()
                        .scaleEffect(0.62, anchor: .leading)
                        .frame(width: 14, height: 14)
                }
                Spacer(minLength: 8)
                if engine.progressTotal > 0 {
                    Text("\(engine.doneNow) / \(engine.progressTotal)")
                        .font(.system(size: 12, weight: .medium, design: .rounded))
                        .foregroundColor(Color.lmiMuted)
                        .monospacedDigit()
                }
            }

            if engine.running || engine.stopping {
                Bar(value: engine.runRatio, tint: Color.lmiBlue)
                if !engine.current.isEmpty {
                    Text(engine.current)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundColor(Color.lmiMuted)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                if !engine.hint.isEmpty {
                    Text(engine.hint)
                        .font(.system(size: 11))
                        .foregroundColor(Color.lmiWarn)
                }
                HStack(spacing: 8) {
                    counter("新传", engine.uploaded, .lmiOk)
                    counter("跳过", engine.skipped, .lmiMuted)
                    counter("失败", engine.failed, engine.failed > 0 ? .lmiBad : .lmiMuted)
                    Spacer(minLength: 4)
                    Text([engine.speedText, engine.etaText]
                            .filter { !$0.isEmpty }.joined(separator: " · "))
                        .font(.system(size: 11))
                        .foregroundColor(Color.lmiMuted)
                        .monospacedDigit()
                }
                if !engine.detail.isEmpty {
                    Text(engine.detail)
                        .font(.system(size: 10.5))
                        .foregroundColor(Color.lmiMuted.opacity(0.85))
                }
            } else {
                Text(engine.result)
                    .font(.system(size: 12.5))
                    .foregroundColor(Color.lmiText)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if engine.failed > 0 || !engine.failedNames.isEmpty {
                failedBlock
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardBackground()
    }

    private func counter(_ label: String, _ value: Int, _ color: Color) -> some View {
        HStack(spacing: 3) {
            Text(label)
                .font(.system(size: 11))
                .foregroundColor(Color.lmiMuted)
            Text("\(value)")
                .font(.system(size: 12, weight: .semibold, design: .rounded))
                .foregroundColor(color)
                .monospacedDigit()
        }
    }

    private var failedBlock: some View {
        VStack(alignment: .leading, spacing: 5) {
            Button {
                withAnimation(.easeInOut(duration: 0.18)) { showFailed.toggle() }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 10))
                    Text(engine.failed > 0
                         ? "\(engine.failed) 张没成功，下次会自动重试"
                         : "\(engine.failedNames.count) 张没成功")
                        .font(.system(size: 11))
                    Spacer(minLength: 2)
                    Image(systemName: showFailed ? "chevron.up" : "chevron.down")
                        .font(.system(size: 9))
                }
                .foregroundColor(Color.lmiWarn)
                .rowHitTarget()
            }
            .buttonStyle(.plain)

            if showFailed {
                if !engine.failReason.isEmpty {
                    Text(engine.failReason)
                        .font(.system(size: 10.5))
                        .foregroundColor(Color.lmiBad)
                }
                ForEach(engine.failedNames.prefix(8), id: \.self) { n in
                    Text(n)
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundColor(Color.lmiMuted)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                if engine.failedNames.count > 8 {
                    Text("…另有 \(engine.failedNames.count - 8) 张")
                        .font(.system(size: 10.5))
                        .foregroundColor(Color.lmiMuted)
                }
            }
        }
        .padding(.top, 2)
    }

    // MARK: - 按钮

    private var actionButton: some View {
        Button {
            if engine.running || engine.stopping {
                engine.cancel()
            } else {
                Task { await runNow() }
            }
        } label: {
            HStack(spacing: 8) {
                Image(systemName: engine.running || engine.stopping ? "stop.fill" : "icloud.and.arrow.up")
                    .font(.system(size: 14, weight: .semibold))
                Text(engine.running || engine.stopping ? "停止备份" : "立即备份")
                    .font(.system(size: 15, weight: .semibold))
            }
            .foregroundColor(.white)
            .frame(maxWidth: .infinity)
            .frame(height: 48)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(buttonFill)
            )
            .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(CardButtonStyle())
        .disabled(app.server == nil)
        .opacity(app.server == nil ? 0.5 : 1)
    }

    private var buttonFill: LinearGradient {
        if engine.running || engine.stopping {
            return LinearGradient(colors: [Color.lmiBad, Color.lmiBad.opacity(0.86)],
                                  startPoint: .topLeading, endPoint: .bottomTrailing)
        }
        return LinearGradient(colors: [Color.lmiBlueSoft, Color.lmiBlue],
                              startPoint: .topLeading, endPoint: .bottomTrailing)
    }

    // MARK: - 开关

    private var switchCard: some View {
        VStack(spacing: 0) {
            Toggle(isOn: $auto) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("自动备份")
                        .font(.system(size: 14))
                        .foregroundColor(Color.lmiText)
                    Text("打开 App 或系统空闲时检查一次，只传新照片")
                        .font(.system(size: 11))
                        .foregroundColor(Color.lmiMuted)
                }
            }
            .tint(Color.lmiBlue)
            .padding(.vertical, 9)
            .onChange(of: auto) { on in
                if on && !engine.hasPermission {
                    Task {
                        let ok = await engine.requestPermission()
                        if !ok {
                            auto = false
                            denyHint = true
                            return
                        }
                        engine.enabled = true
                        await runNow()
                    }
                } else {
                    engine.enabled = on
                    if on { Task { await runNow() } }
                }
            }

            Divider().overlay(Color.lmiLine)

            Toggle(isOn: $wifi) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("只在 Wi-Fi 下备份")
                        .font(.system(size: 14))
                        .foregroundColor(Color.lmiText)
                    Text("关掉的话用移动网络也会传，注意流量")
                        .font(.system(size: 11))
                        .foregroundColor(Color.lmiMuted)
                }
            }
            .tint(Color.lmiBlue)
            .padding(.vertical, 9)
            .onChange(of: wifi) { on in
                engine.wifiOnly = on
            }
        }
        .cardBackground()
    }

    // MARK: - 说明

    private var noteCard: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text("备份到哪了")
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(Color.lmiBlue)
            Text("照片传到 NAS 的「手机备份 / \(LmiBackup.deviceName()) /」目录，原图不改动。")
                .font(.system(size: 11))
                .foregroundColor(Color.lmiMuted)
                .lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)
            Text("传之前会先比内容指纹，NAS 上已有的直接跳过，重复传也不会产生副本。")
                .font(.system(size: 11))
                .foregroundColor(Color.lmiMuted)
                .lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)
            HStack(alignment: .top, spacing: 5) {
                Image(systemName: "info.circle")
                    .font(.system(size: 10))
                    .foregroundColor(Color.lmiWarn)
                    .padding(.top, 2)
                Text("如果开了「优化 iPhone 存储空间」，相册里的原图存在 iCloud，"
                     + "备份时要先下载回来，会慢一些；改成「下载并保留原片」就快很多。")
                    .font(.system(size: 10.5))
                    .foregroundColor(Color.lmiWarn.opacity(0.95))
                    .lineSpacing(2.5)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.top, 2)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardBackground()
    }

    // MARK: - 动作

    private func runNow() async {
        guard let s = app.server else { return }
        if !engine.hasPermission {
            let ok = await engine.requestPermission()
            if !ok {
                denyHint = true
                return
            }
        }
        await engine.run(server: s)
    }
}
