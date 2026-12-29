import SwiftUI
import Combine

/// 电池保养设置页（从概览页搬到 设置 → NAS 设备）。
/// 总开关关闭时阈值只保存不执行、设备正常充电；打开后按阈值循环：
/// 电量 ≤ 最低值恢复充电，≥ 最高值停止充电并放电。
struct BatteryCareView: View {
    @EnvironmentObject var app: AppState
    @State private var status: ServerStatus?
    @State private var careOverride: Bool?
    @State private var lowDraft: Int?
    @State private var highDraft: Int?
    @State private var busy = false
    @State private var notice: String?
    @State private var err: String?

    private let ticker = Timer.publish(every: 5, on: .main, in: .common).autoconnect()

    var body: some View {
        content
            .background(Color.palBg.ignoresSafeArea())
            .navigationTitle("电池保养")
            .navigationBarTitleDisplayMode(.inline)
            .task { await load() }
            .refreshable { await load() }
            .onReceive(ticker) { _ in Task { await load() } }
    }

    private var content: some View {
        let bat = status?.battery
        let care = careOverride ?? (bat?.care ?? false)
        let phase = bat?.care_phase ?? "off"
        let low = lowDraft ?? (bat?.care_low ?? 10)
        let high = highDraft ?? (bat?.care_high ?? 100)
        let drafting = lowDraft != nil || highDraft != nil
        var phaseText = "已关闭（阈值不执行，正常充电）"
        if care {
            switch phase {
            case "drain": phaseText = "已打开 · 放电中（已停充）"
            case "charge": phaseText = "已打开 · 充电中"
            default: phaseText = "已打开 · 等待尾插"
            }
        }
        let usbMissing = care && !(bat?.usb_present ?? true)
        let lowMax = max(1, min(95, high - 5))
        let highMin = min(100, low + 5)
        let capText = bat?.cap.map { "\($0)%" } ?? "—"

        return ScrollView {
            VStack(spacing: 12) {
                // 总开关与当前状态
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 8) {
                        Image(systemName: "battery.75").foregroundColor(.palBlue).frame(width: 18)
                        Text("电池保养").font(.system(size: 15, weight: .semibold)).foregroundColor(.palText)
                        Spacer(minLength: 2)
                        Text("总开关").font(.system(size: 11.5)).foregroundColor(.palMuted)
                        Toggle("", isOn: Binding(
                            get: { care },
                            set: { v in
                                careOverride = v
                                notice = nil
                                err = nil
                                if !v {
                                    lowDraft = nil
                                    highDraft = nil
                                }
                                Task { await careSet(on: v) }
                            }))
                        .labelsHidden()
                        .disabled(busy)
                    }
                    HStack(spacing: 6) {
                        Text("总开关：\(phaseText)" + (usbMissing ? " · 尾插未连接" : ""))
                            .font(.system(size: 12.5))
                            .foregroundColor(.palMuted)
                        Spacer(minLength: 4)
                        Text("当前电量 \(capText)")
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundColor(.palText)
                            .monospacedDigit()
                    }
                }
                .cardBackground()

                // 触发阈值
                VStack(alignment: .leading, spacing: 14) {
                    HStack(spacing: 6) {
                        Text("触发阈值")
                            .font(.system(size: 13, weight: .bold))
                            .foregroundColor(.palText)
                        if !care {
                            Text("总开关关闭时不执行")
                                .font(.system(size: 11.5))
                                .foregroundColor(.palMuted)
                        }
                    }
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("最低电量").font(.system(size: 13)).foregroundColor(.palText)
                            Text("电量降到或低于此值恢复充电").font(.system(size: 11)).foregroundColor(.palMuted)
                        }
                        Spacer(minLength: 2)
                        Stepper(value: Binding(get: { low }, set: { lowDraft = $0 }),
                                in: 1...lowMax, step: 5) {
                            Text("\(low)%")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundColor(.palText)
                                .monospacedDigit()
                        }
                        .disabled(!care || busy)
                    }
                    .opacity(care ? 1 : 0.45)
                    Divider()
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("最高电量").font(.system(size: 13)).foregroundColor(.palText)
                            Text("电量充到或高于此值停止充电").font(.system(size: 11)).foregroundColor(.palMuted)
                        }
                        Spacer(minLength: 2)
                        Stepper(value: Binding(get: { high }, set: { highDraft = $0 }),
                                in: highMin...100, step: 5) {
                            Text("\(high)%")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundColor(.palText)
                                .monospacedDigit()
                        }
                        .disabled(!care || busy)
                    }
                    .opacity(care ? 1 : 0.45)

                    if drafting && care {
                        Button {
                            Task { await careSet(on: nil, low: low, high: high) }
                        } label: {
                            HStack(spacing: 6) {
                                if busy { ProgressView().tint(.palBlue).scaleEffect(0.8) }
                                Text("保存阈值").font(.system(size: 13.5, weight: .semibold))
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                            .background(Capsule().fill(Color.palBlue.opacity(0.12)))
                            .foregroundColor(.palBlue)
                        }
                        .buttonStyle(CardButtonStyle())
                        .disabled(busy)
                    }
                }
                .cardBackground()

                if let notice {
                    banner(notice, color: .palOk, icon: "checkmark.circle.fill")
                }
                if let err {
                    banner(err, color: .palBad, icon: "exclamationmark.triangle.fill")
                }

                // 说明
                VStack(alignment: .leading, spacing: 8) {
                    Text("说明").font(.system(size: 13, weight: .bold)).foregroundColor(.palText)
                    Text("· 总开关关闭时，下面的阈值只保存、不执行，设备保持正常充电。")
                    Text("· 打开后：充电阶段电量到或高于最高电量就停止充电并放电。")
                    Text("· 放电阶段电量降到或低于最低电量就恢复充电，如此循环。")
                    Text("· 放电阶段设备靠电池运行，此时拔掉尾插不会立即断电。")
                    Text("· 阈值范围 1–100%，最高电量比最低电量至少高 5%。")
                }
                .font(.system(size: 12))
                .foregroundColor(.palMuted)
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .cardBackground()
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, 28)
        }
    }

    private func banner(_ text: String, color: Color, icon: String) -> some View {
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

    @MainActor private func load() async {
        guard let api = app.api else { return }
        do {
            status = try await api.status()
            if notice == nil && err != nil { err = nil }
        } catch {
            if status == nil && notice == nil { err = error.localizedDescription }
        }
    }

    @MainActor private func careSet(on: Bool?, low: Int? = nil, high: Int? = nil) async {
        guard let api = app.api, !busy else { return }
        busy = true
        err = nil
        defer { busy = false }
        do {
            let r = try await api.batteryCare(on: on, low: low, high: high)
            careOverride = nil
            lowDraft = nil
            highDraft = nil
            notice = r.msg
            await load()
        } catch {
            careOverride = nil
            notice = nil
            err = "设置失败：\(error.localizedDescription)"
        }
    }
}
