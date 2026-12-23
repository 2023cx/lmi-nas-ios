import SwiftUI
import UIKit
import AVFoundation
import VLCKit

/// 内置播放内核：VLC 自己解封装（MKV / AVI / TS 随便）+ VideoToolbox 硬解 H.264、HEVC，
/// 直接拉 /media/<id> 原文件，不像 AVPlayer 那样挑容器、挑 hvc1 标记，也不用服务端先换壳。
final class VLCPlayerController: NSObject, ObservableObject {
    let player = VLCMediaPlayer()

    @Published var isPlaying = false
    @Published var position: Double = 0        // 0...1，进度条用
    @Published var current: Double = 0         // 秒
    @Published var total: Double = 0           // 秒
    @Published var failed: String?
    @Published var buffering = true
    /// 长按加速中（松手恢复常速）
    @Published var boosted = false

    /// VLC 在 HTTP 流上的 state 靠不住：画面明明已经在走了，状态可能一直停在
    /// opening / buffering，`.playing` 那条通知压根不来，于是缓冲圈一直转。
    /// 所以这里不认 state，只认「播放时间戳有没有往前推」。
    /// 续播：媒体长度一出来就跳到这里（秒）。只跳一次。
    var startAt: Double = 0
    private var startApplied = false

    private var ticker: Timer?
    private var lastTime: Double = -1
    private var lastAdvance = Date()
    private var wantPlay = false

    func attach(_ view: UIView) {
        player.drawable = view
    }

    func open(_ url: URL) {
        failed = nil
        buffering = true
        wantPlay = true
        lastTime = -1
        lastAdvance = Date()
        guard let media = VLCMedia(url: url) else {
            failed = "地址不正确"
            buffering = false
            return
        }
        // 局域网直连：缓存压小一点，起播快；开重连应对 Wi-Fi 抖动
        media.addOption(":network-caching=1200")
        media.addOption(":http-reconnect=true")
        player.media = media
        player.delegate = self
        player.play()
        startTicker()
    }

    func toggle() {
        if player.isPlaying {
            player.pause()
            wantPlay = false
            buffering = false
            isPlaying = false
        } else {
            player.play()
            wantPlay = true
            lastAdvance = Date()
            isPlaying = true
        }
    }

    func seek(to fraction: Double) {
        let f = max(0, min(1, fraction))
        player.position = f
        position = f
        current = total * f
        // 拖完会短暂 re-buffer，1.2 秒内先不弹圈，免得自己抖自己
        lastTime = -1
        lastAdvance = Date()
    }

    func skip(_ seconds: Double) {
        guard total > 0 else { return }
        seek(to: (current + seconds) / total)
    }

    /// 长按加速：按住时 2 倍速，松手回到常速。VLC 的 rate 是 Float，切换时立即生效
    func setBoost(_ on: Bool) {
        guard on != boosted else { return }
        boosted = on
        player.rate = on ? boostRate : 1.0
    }

    /// 临时加速的倍率（播放页「长按加速」用的）
    var boostRate: Float = 2.0

    // MARK: - 音量（播放页右侧上下滑用）

    @Published var volume: Double = 1.0

    /// 0...1；VLC 的 audio.volume 范围是 0...200，类型是 Int32
    func setVolume(_ v: Double) {
        let c = min(1, max(0, v))
        volume = c
        player.audio?.volume = Int32((c * 200).rounded())
    }

    func stop() {
        stopTicker()
        player.stop()
    }

    // MARK: - 进度 + 缓冲判定

    private func startTicker() {
        stopTicker()
        let t = Timer(timeInterval: 0.4, repeats: true) { [weak self] _ in
            self?.tick()
        }
        RunLoop.main.add(t, forMode: .common)
        ticker = t
    }

    private func stopTicker() {
        ticker?.invalidate()
        ticker = nil
    }

    private func tick() {
        let c = Double(player.time.intValue) / 1000.0
        let len = player.media?.length.intValue ?? 0
        if len > 0 { total = Double(len) / 1000.0 }

        // 续播：等长度已知后跳到上次的位置（只跳一次；startAt 为 0 时什么都不做）
        if !startApplied, startAt > 1, total > 0 {
            startApplied = true
            seek(to: startAt / total)
            return
        }

        // 时间往前走了 = 真在播，不管 VLC 报什么状态都把圈收掉
        let moved = lastTime < 0 ? c > 0 : c > lastTime + 0.05
        if moved {
            lastTime = c
            lastAdvance = Date()
            if buffering { buffering = false }
        }

        current = max(0, c)
        if total > 0 { position = min(1, max(0, current / total)) }

        let playing = player.isPlaying
        if playing != isPlaying { isPlaying = playing }

        switch player.state {
        case .error:
            stopTicker()
            buffering = false
            if failed == nil { failed = "播放内核打不开这条片子" }
            return
        case .stopped:
            // 播完 / 被停掉：收圈，别假装还在加载
            if wantPlay { buffering = false }
            return
        default:
            break
        }

        // 真卡住：时间 1.2 秒没动，且内核认为还在播，才重新出圈
        if wantPlay, playing, Date().timeIntervalSince(lastAdvance) > 1.2 {
            if !buffering { buffering = true }
        }
    }
}

extension VLCPlayerController: VLCMediaPlayerDelegate {
    func mediaPlayerStateChanged(_ aNotification: Notification) {
        let state = player.state
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            switch state {
            case .error:
                self.failed = "播放内核打不开这条片子"
                self.buffering = false
            case .playing:
                self.isPlaying = true
                self.buffering = false
            case .paused:
                self.isPlaying = false
                self.wantPlay = false
                self.buffering = false
            default:
                break
            }
            self.tick()
        }
    }

    func mediaPlayerTimeChanged(_ aNotification: Notification) {
        DispatchQueue.main.async { [weak self] in
            self?.tick()
        }
    }
}

/// VLC 需要一块已经挂在 window 上的 UIView 当画布。
/// 在 makeUIView 时视图还没进层级，直接给它 drawable 有可能黑屏，所以等 didMoveToWindow 再绑。
final class VLCVideoView: UIView {
    var onAttach: ((UIView) -> Void)?
    private var attached = false

    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard window != nil, !attached else { return }
        attached = true
        onAttach?(self)
    }
}

struct VLCSurface: UIViewRepresentable {
    let controller: VLCPlayerController

    func makeUIView(context: Context) -> UIView {
        let v = VLCVideoView()
        v.backgroundColor = .black
        v.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        v.onAttach = { [controller] view in
            controller.attach(view)
        }
        return v
    }

    func updateUIView(_ uiView: UIView, context: Context) {}
}

/// 播放页：VLC 画面 + 一套轻量控件（单击显隐控件、双击暂停/播放、按住左右两侧 2 倍速）
struct VLCPlayerScreen: View {
    let url: URL
    let title: String
    let onClose: () -> Void
    let onFallback: (String) -> Void

    @ObservedObject var controller: VLCPlayerController

    @State private var showControls = true
    @State private var dragging = false
    @State private var dragValue: Double = 0
    @State private var hideTask: Task<Void, Never>?

    // 手势：按下 -> 0.5 秒后算长按（加速）；短按算单击/双击；
    // 竖向滑：左侧调亮度、右侧调音量；横向滑：拖进度
    @State private var pressStart: Date?
    @State private var holdTask: Task<Void, Never>?
    @State private var pressBoosted = false
    @State private var lastTap: Date?
    @State private var tapTask: Task<Void, Never>?
    @State private var flashSymbol: String?
    @State private var flashTask: Task<Void, Never>?

    private enum DragMode { case none, brightness, volume, seek }
    @State private var dragMode: DragMode = .none
    @State private var dragBase: Double = 0          // 起调时的亮度/音量/播放位置
    @State private var swipeOrigin: CGPoint = .zero
    @State private var seekTarget: Double = 0

    // 顶部提示条（亮度 / 音量 / 进度）
    @State private var hudKind: String = ""          // brightness / volume / seek
    @State private var hudFrac: Double = 0
    @State private var hudText: String = ""
    @State private var hudTask: Task<Void, Never>?
    @State private var brightnessTouched = false
    @State private var brightnessBefore: CGFloat = 0.5

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            // 画面自己不吃触摸：VLC 的 UIView 挂在 SwiftUI 里会抢走手势，
            // 统一由上面那层透明视图接点击
            VLCSurface(controller: controller)
                .ignoresSafeArea()
                .allowsHitTesting(false)

            touchLayer

            // 双击后的短暂图标提示，让「暂停了没有」一眼看清
            if let s = flashSymbol {
                Image(systemName: s)
                    .font(.system(size: 44, weight: .semibold))
                    .foregroundColor(.white.opacity(0.9))
                    .shadow(color: .black.opacity(0.5), radius: 12)
                    .allowsHitTesting(false)
                    .transition(.opacity.combined(with: .scale(scale: 1.15)))
            }

            if controller.buffering && controller.failed == nil {
                ProgressView()
                    .progressViewStyle(.circular)
                    .tint(.white)
                    .scaleEffect(1.3)
                    .allowsHitTesting(false)
            }

            if let f = controller.failed {
                failedPanel(f)
            }

            // 长按加速的角标
            if controller.boosted {
                VStack {
                    HStack {
                        Spacer()
                        HStack(spacing: 5) {
                            Image(systemName: "gauge.with.needle")
                                .font(.system(size: 11, weight: .semibold))
                            Text(String(format: "%.0f× 加速中", controller.boostRate))
                                .font(.system(size: 12, weight: .semibold))
                        }
                        .foregroundColor(.black.opacity(0.85))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(Capsule().fill(Color.white.opacity(0.92)))
                        .padding(.top, 54)
                        .padding(.trailing, 16)
                    }
                    Spacer()
                }
                .allowsHitTesting(false)
                .transition(.opacity)
            }

            // 亮度 / 音量 / 调进度 的提示条
            if !hudKind.isEmpty {
                VStack {
                    hudCapsule.padding(.top, 96)
                    Spacer()
                }
                .allowsHitTesting(false)
                .transition(.opacity)
            }

            // 常驻但淡入淡出：控件隐藏时让点击穿过去，避免占位挡住上面的手势层
            controls
                .opacity(showControls ? 1 : 0)
                .allowsHitTesting(showControls)
                .animation(.easeInOut(duration: 0.18), value: showControls)
        }
        .statusBarHidden(true)
        .onAppear {
            keepAwake(true)
            brightnessBefore = UIScreen.main.brightness
            controller.open(url)
            scheduleHide()
        }
        .onDisappear {
            keepAwake(false)
            endHold()
            tapTask?.cancel()
            flashTask?.cancel()
            hudTask?.cancel()
            if brightnessTouched { UIScreen.main.brightness = brightnessBefore }
            controller.stop()
        }
    }

    // MARK: - 手势层

    /// 单击显隐控件、双击暂停/播放、按住（左右两侧同样有效）临时 2 倍速、
    /// 左侧上下滑调亮度、右侧上下滑调音量、横向滑动调进度。
    ///
    /// 用 `DragGesture(minimumDistance: 0)` 自己判时长和方向，而不是把 Tap / LongPress 叠在一起：
    /// SwiftUI 的长按会在松手时连带触发单击，控制面板会在加速结束时莫名弹出来。
    private var touchLayer: some View {
        Color.clear
            .ignoresSafeArea()
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { v in
                        if pressStart == nil {
                            pressStart = Date()
                            swipeOrigin = v.startLocation
                            dragMode = .none
                            startHold()
                        }
                        let dx = v.translation.width, dy = v.translation.height
                        if dragMode == .none {
                            guard !pressBoosted, max(abs(dx), abs(dy)) > 20 else { return }
                            holdTask?.cancel()      // 手指挪动了就不算长按
                            holdTask = nil
                            let w = UIScreen.main.bounds.width
                            if abs(dy) > abs(dx) * 1.2 {
                                // 竖向：左 1/3 亮度，右 1/3 音量，中间不处理
                                if swipeOrigin.x < w / 3 {
                                    dragMode = .brightness
                                    dragBase = Double(UIScreen.main.brightness)
                                } else if swipeOrigin.x > w * 2 / 3 {
                                    dragMode = .volume
                                    dragBase = controller.volume
                                }
                            } else if abs(dx) > abs(dy) * 1.2 {
                                dragMode = .seek
                                dragBase = controller.current
                                seekTarget = controller.current
                            }
                            guard dragMode != .none else { return }
                        }
                        let w = Double(UIScreen.main.bounds.width)
                        let h = Double(UIScreen.main.bounds.height)
                        switch dragMode {
                        case .brightness:
                            let val = min(1, max(0.02, dragBase - Double(dy) / (h * 0.55)))
                            brightnessTouched = true
                            UIScreen.main.brightness = CGFloat(val)
                            showHud("brightness", frac: val, text: "\(Int((val * 100).rounded()))%")
                        case .volume:
                            let val = min(1, max(0, dragBase - Double(dy) / (h * 0.55)))
                            controller.setVolume(val)
                            showHud("volume", frac: val, text: "\(Int((val * 100).rounded()))%")
                        case .seek:
                            let total = max(controller.total, 0)
                            let raw = dragBase + Double(dx) / w * 120      // 整屏宽 = 120 秒
                            let t = total > 0 ? min(max(0, raw), total) : max(0, raw)
                            seekTarget = t
                            let d = t - dragBase
                            showHud("seek", frac: total > 0 ? t / total : 0,
                                    text: fmt(t) + (d >= 0 ? "  +" : "  -") + fmt(abs(d)))
                        case .none:
                            break
                        }
                    }
                    .onEnded { _ in
                        let held = pressStart.map { Date().timeIntervalSince($0) } ?? 1
                        let wasBoosted = pressBoosted
                        let mode = dragMode
                        dragMode = .none
                        endHold()
                        pressStart = nil
                        if mode == .seek {
                            if controller.total > 0 { controller.seek(to: seekTarget / controller.total) }
                            hideHud()
                            return
                        }
                        if mode == .brightness || mode == .volume {
                            hideHud()
                            return
                        }
                        guard !wasBoosted, held < 0.45 else { return }
                        handleTap()
                    }
            )
    }

    // MARK: - 顶部提示条（亮度 / 音量 / 进度）

    private var hudCapsule: some View {
        HStack(spacing: 10) {
            Image(systemName: hudIcon)
                .font(.system(size: 14, weight: .semibold))
                .frame(width: 18)
            if hudKind == "seek" {
                Text(hudText)
                    .font(.system(size: 14.5, weight: .semibold, design: .rounded))
                    .monospacedDigit()
            } else {
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.white.opacity(0.24)).frame(width: 96, height: 4)
                    Capsule().fill(Color(red: 0.48, green: 0.66, blue: 1.0))
                        .frame(width: 96 * CGFloat(min(1, max(0, hudFrac))), height: 4)
                }
                Text(hudText)
                    .font(.system(size: 12.5, weight: .medium))
                    .monospacedDigit()
                    .frame(width: 40, alignment: .trailing)
            }
        }
        .foregroundColor(.white)
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(Capsule().fill(Color.black.opacity(0.72)))
        .overlay(Capsule().stroke(Color.white.opacity(0.12), lineWidth: 1))
    }

    private var hudIcon: String {
        switch hudKind {
        case "brightness": return "sun.max.fill"
        case "volume": return "speaker.wave.2.fill"
        default: return "arrow.left.and.right"
        }
    }

    private func showHud(_ kind: String, frac: Double, text: String) {
        hudTask?.cancel()
        withAnimation(.easeOut(duration: 0.1)) {
            hudKind = kind
            hudFrac = frac
            hudText = text
        }
    }

    private func hideHud(after delay: UInt64 = 800_000_000) {
        hudTask?.cancel()
        hudTask = Task {
            try? await Task.sleep(nanoseconds: delay)
            guard !Task.isCancelled else { return }
            await MainActor.run { withAnimation(.easeIn(duration: 0.15)) { hudKind = "" } }
        }
    }

    /// 按住 0.5 秒 -> 2 倍速
    private func startHold() {
        holdTask?.cancel()
        holdTask = Task {
            try? await Task.sleep(nanoseconds: 500_000_000)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                guard pressStart != nil else { return }
                pressBoosted = true
                controller.setBoost(true)
                UIImpactFeedbackGenerator(style: .rigid).impactOccurred()
            }
        }
    }

    /// 松手 / 离开页面：结束加速并清掉待触发的长按
    private func endHold() {
        holdTask?.cancel()
        holdTask = nil
        if pressBoosted {
            pressBoosted = false
            controller.setBoost(false)
        }
    }

    /// 单击隔 0.28 秒没等到第二下才算单击，避免双击时面板先闪一下
    private func handleTap() {
        let now = Date()
        if let last = lastTap, now.timeIntervalSince(last) < 0.32 {
            lastTap = nil
            tapTask?.cancel()
            controller.toggle()
            flash(controller.isPlaying ? "play.fill" : "pause.fill")
            return
        }
        lastTap = now
        tapTask?.cancel()
        tapTask = Task {
            try? await Task.sleep(nanoseconds: 280_000_000)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                lastTap = nil
                toggleControls()
            }
        }
    }

    private func flash(_ symbol: String) {
        flashTask?.cancel()
        withAnimation(.easeOut(duration: 0.12)) { flashSymbol = symbol }
        flashTask = Task {
            try? await Task.sleep(nanoseconds: 620_000_000)
            guard !Task.isCancelled else { return }
            await MainActor.run { withAnimation(.easeIn(duration: 0.18)) { flashSymbol = nil } }
        }
    }

    // MARK: - 控件

    private var controls: some View {
        VStack {
            HStack(spacing: 10) {
                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(.white)
                        .frame(width: 32, height: 32)
                        .background(Circle().fill(Color.black.opacity(0.45)))
                }
                Text(title)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundColor(.white)
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 14)
            .padding(.top, 10)

            Spacer()

            HStack(spacing: 22) {
                Button { controller.skip(-15); scheduleHide() } label: {
                    Image(systemName: "gobackward.15")
                        .font(.system(size: 22))
                        .foregroundColor(.white)
                }
                Button { controller.toggle(); scheduleHide() } label: {
                    Image(systemName: controller.isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 30))
                        .foregroundColor(.white)
                        .frame(width: 52, height: 52)
                }
                Button { controller.skip(15); scheduleHide() } label: {
                    Image(systemName: "goforward.15")
                        .font(.system(size: 22))
                        .foregroundColor(.white)
                }
            }
            .padding(.bottom, 8)

            VStack(spacing: 4) {
                HStack(spacing: 8) {
                    Text(fmt(dragging ? controller.total * dragValue : controller.current))
                        .font(.system(size: 11, weight: .medium, design: .rounded))
                        .foregroundColor(.white.opacity(0.85))
                        .monospacedDigit()
                        .frame(width: 52, alignment: .leading)

                    Slider(
                        value: Binding(
                            get: { dragging ? dragValue : controller.position },
                            set: { v in
                                dragValue = v
                                if !dragging { controller.seek(to: v) }
                            }
                        ),
                        in: 0...1,
                        onEditingChanged: { editing in
                            if editing {
                                dragging = true
                                dragValue = controller.position
                            } else {
                                controller.seek(to: dragValue)
                                dragging = false
                                scheduleHide()
                            }
                        }
                    )
                    .tint(Color.palBlue)

                    Text(fmt(controller.total))
                        .font(.system(size: 11, weight: .medium, design: .rounded))
                        .foregroundColor(.white.opacity(0.55))
                        .monospacedDigit()
                        .frame(width: 52, alignment: .trailing)
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 10)
            }
            .padding(.bottom, 6)
        }
        .background(
            LinearGradient(colors: [.black.opacity(0.55), .clear, .clear, .black.opacity(0.7)],
                           startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea()
                .allowsHitTesting(false)   // 渐变背景不吃点击，否则点画面中间收不起控件
        )
    }

    private func failedPanel(_ text: String) -> some View {
        VStack(spacing: 12) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 30))
                .foregroundColor(Color.palWarn)
            Text("内置播放器打不开这条片子")
                .font(.system(size: 14, weight: .medium))
                .foregroundColor(.white)
            Text(text)
                .font(.system(size: 11.5))
                .foregroundColor(.white.opacity(0.5))
                .multilineTextAlignment(.center)
                .padding(.horizontal, 36)
            Button {
                onFallback(text)
            } label: {
                Text("换系统播放器再试")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundColor(.white)
                    .padding(.horizontal, 20)
                    .padding(.vertical, 10)
                    .background(Capsule().fill(Color.palBlue))
            }
            .padding(.top, 2)
        }
    }

    // MARK: - 小工具

    private func toggleControls() {
        withAnimation(.easeInOut(duration: 0.18)) { showControls.toggle() }
        if showControls { scheduleHide() }
    }

    private func scheduleHide() {
        hideTask?.cancel()
        hideTask = Task {
            try? await Task.sleep(nanoseconds: 4_500_000_000)
            if Task.isCancelled { return }
            if controller.isPlaying && !dragging {
                withAnimation(.easeInOut(duration: 0.2)) { showControls = false }
            }
        }
    }

    private func keepAwake(_ on: Bool) {
        UIApplication.shared.isIdleTimerDisabled = on
        if on {
            try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
            try? AVAudioSession.sharedInstance().setActive(true)
        } else {
            try? AVAudioSession.sharedInstance()
                .setActive(false, options: .notifyOthersOnDeactivation)
        }
    }

    private func fmt(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds > 0 else { return "0:00" }
        let s = Int(seconds.rounded())
        let h = s / 3600, m = (s % 3600) / 60, sec = s % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, sec)
                     : String(format: "%d:%02d", m, sec)
    }
}
