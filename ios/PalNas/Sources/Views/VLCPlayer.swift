import SwiftUI
import UIKit
import AVFoundation
import VLCKit

struct VLCSubtitleTrack: Identifiable, Equatable {
    let id: Int
    let name: String
}

/// 播放器控制按钮：按下时给缩放/透明度反馈，并把按下状态回传出去暂停自动隐藏。
private struct PlayerPressStyle: ButtonStyle {
    var onPressChange: (Bool) -> Void = { _ in }

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .contentShape(Rectangle())
            .opacity(configuration.isPressed ? 0.55 : 1.0)
            .scaleEffect(configuration.isPressed ? 0.92 : 1.0)
            .animation(.easeOut(duration: 0.08), value: configuration.isPressed)
            .onChange(of: configuration.isPressed) { pressed in
                onPressChange(pressed)
            }
    }
}

/// 内置播放内核：VLC 自己解封装（MKV / AVI / TS 随便）+ VideoToolbox 硬解 H.264、HEVC，
/// 直接拉 /media/<id> 原文件，不像 AVPlayer 那样挑容器、挑 hvc1 标记，也不用服务端先换壳。
final class VLCPlayerController: NSObject, ObservableObject, VLCPictureInPictureMediaControlling {
    var player = VLCMediaPlayer()

    @Published var isPlaying = false
    @Published var position: Double = 0        // 0...1，进度条用
    @Published var current: Double = 0         // 秒
    @Published var total: Double = 0           // 秒
    @Published var failed: String?
    @Published var buffering = true
    /// 长按加速中（松手恢复常速）
    @Published var boosted = false
    /// 当前选中的常速倍率（1.0 / 1.25 / 1.5 / 2.0 / 0.75）
    @Published var rate: Float = 1.0
    /// 内嵌字幕轨道
    @Published var subtitleTracks: [VLCSubtitleTrack] = []
    @Published var selectedSubtitleIndex: Int?
    /// 画中画
    @Published var pipActive = false
    @Published var pipAvailable = false
    @Published var pipRequested = false
    private var pipController: VLCPictureInPictureWindowControlling?

    /// VLC 在 HTTP 流上的 state 靠不住：画面明明已经在走了，状态可能一直停在
    /// opening / buffering，`.playing` 那条通知压根不来，于是缓冲圈一直转。
    /// 所以这里不认 state，只认「播放时间戳有没有往前推」。
    /// 续播：媒体长度一出来就跳到这里（秒）。只跳一次。
    var startAt: Double = 0
    /// 待执行的跳转目标（秒）。VLC 4 的 :start-time 会让播放时间从 0 重新计，
    /// 导致进度条归零、松手回常速时按 0 秒重播；这里改为显式 seek 并等内核时间落到目标附近再接管进度。
    private var pendingSeekTarget: Double?
    private var seekIssuedAt: Date?
    private var seekAttempts = 0

    private var ticker: Timer?
    private var lastTime: Double = -1
    private var lastAdvance = Date()
    private var wantPlay = false
    /// 当前播放地址与自动重试状态：网络抖动时 VLC 会直接进入 error 并报“打不开”，
    /// 这里先原地从当前进度自动重开 2 次，连续失败才把错误页亮出来。
    private var currentURL: URL?
    private var retryCount = 0
    private var retrying = false
    /// 连续失败时交给外部做整条链路恢复：重建本机代理监听、重新绑定/获取播放地址。
    /// 只重建 VLCMediaPlayer 无法从“本地代理端口已失效/连接卡死”里恢复。
    var refreshPlaybackURL: (@MainActor () async -> URL?)?
    /// VLC 的 drawable 是弱引用；切集时每次新建 controller 与画布，
    /// 这里仍保留当前画布并在每次 open 时重新绑定，覆盖首次进入画布晚于 onAppear 的情况。
    private weak var drawableView: UIView?
    /// SwiftUI 最初挂上来的画布，倍速换管线期间继续播旧画面作为遮挡层。
    private weak var originalView: UIView?
    /// 倍速切换过程中新建的画布（离屏/下层预热后替换显示）。
    private var tempViews: [UIView] = []
    private var frozenPlayer: VLCMediaPlayer?
    private var stagedCandidate: StagedCandidate?
    private var stagedRetryCount = 0
    /// 倍速切换预热耗时（秒）：新管线起播到接管画面的实测用时，
    /// 用于预测下一次切换时旧管线会走到哪里，让新管线直接奔预测落点去。
    private var stagedWarmupEstimate: Double = 1.0
    private var stagedStartedAt: Date?

    private final class StagedCandidate {
        let player: VLCMediaPlayer
        let view: UIView
        var target: Double
        var rate: Float
        let oldRate: Float
        var seekLanded = false
        var landedTime: Double = 0
        init(player: VLCMediaPlayer, view: UIView, target: Double, rate: Float, oldRate: Float) {
            self.player = player
            self.view = view
            self.target = target
            self.rate = rate
            self.oldRate = oldRate
        }
    }

    func attach(_ view: UIView) {
        originalView = view
        // 已经有临时画布在用时不要把当前播放器绑回 SwiftUI 的旧画布
        if let cur = drawableView, cur !== view, tempViews.contains(where: { $0 === cur }) { return }
        drawableView = view
        player.drawable = view
    }

    func attachPiP(_ pip: VLCPictureInPictureWindowControlling) {
        pipController = pip
        pip.stateChangeEventHandler = { [weak self] started in
            DispatchQueue.main.async {
                guard let self else { return }
                self.pipActive = started
                if started {
                    self.pipRequested = false
                }
            }
        }
        if !pipAvailable {
            pipAvailable = true
        }
    }

    @discardableResult
    func startPiP() -> Bool {
        guard let pip = pipController else { return false }
        pipRequested = true
        pip.startPictureInPicture()
        return true
    }

    /// 切集前先让旧画面停下来并立刻出缓冲圈，避免用户点了没反应、又重复点
    func prepareForSwitch() {
        stopTicker()
        cleanupStaging(restoreOriginal: true)
        wantPlay = false
        player.pause()
        isPlaying = false
        buffering = true
        lastAdvance = Date()
    }

    func open(_ url: URL) {
        retryCount = 0
        retrying = false
        start(url, at: startAt)
    }

    private func start(_ url: URL, at seekTime: Double, preserveProgress: Bool = false,
                       staged: Bool = false, drawableOverride: UIView? = nil) {
        stopTicker()
        wantPlay = false
        player.stop()
        currentURL = url
        startAt = seekTime
        retrying = false
        failed = nil
        if !staged {
            buffering = true
            isPlaying = false
        }
        wantPlay = true
        if !preserveProgress { total = 0 }
        // 预热管线是奔预测落点去的，不代表当前进度；预热期间进度显示继续跟旧管线走，别闪跳
        if !staged {
            current = seekTime > 1 ? seekTime : 0
            if preserveProgress, total > 0 {
                position = min(1, max(0, seekTime / total))
            } else if !preserveProgress {
                position = 0
            }
        }
        if !staged {
            subtitleTracks = []
            selectedSubtitleIndex = nil
        }
        pendingSeekTarget = seekTime > 1 ? seekTime : nil
        seekIssuedAt = nil
        seekAttempts = 0
        lastTime = -1
        lastAdvance = Date()
        guard let media = VLCMedia(url: url) else {
            failed = "地址不正确"
            buffering = false
            return
        }
        // 走 NAS/百度网盘转发会有轻微抖动：正常播放缓存给足一点；
        // 倍速切换是下层预热画布，缓存压短到 0.6 秒，尽快拿到首帧
        //（seek 点基本都在本机代理的缓存命中里，压低不增加 NAS/网盘压力）。
        // 主时钟用 audio：VLC 4 里正常倍速播放稳定、音频连续；
        // 动态改倍速会触发 VLC 4 音频主时钟漂移/输入时钟断音，所以倍速切换改为重建一条全新管线并带着目标倍速启动。
        if !url.isFileURL {
            media.addOption(staged ? ":network-caching=600" : ":network-caching=3000")
            media.addOption(":http-reconnect=true")
            media.addOption(":clock-master=audio")
        }
        let boundView = drawableOverride ?? drawableView
        if let v = boundView { player.drawable = v }
        player.media = media
        player.delegate = self
        player.rate = boosted ? boostRate : rate
        let startedPlayer = player
        player.play()
        // 首次进入或切集时 SwiftUI 画布可能比 onAppear 晚一步挂到 window；下一轮 runloop 再绑一次。
        // 只绑本次启动的播放器与画布，避免倍速切换时把新管线错绑到旧画布。
        DispatchQueue.main.async { [weak self, weak startedPlayer] in
            guard let self, let startedPlayer, self.player === startedPlayer, let v = boundView else { return }
            self.player.drawable = v
        }
        startTicker()
    }

    func toggle() {
        if player.isPlaying {
            pause()
        } else {
            play()
        }
    }

    func play() {
        player.play()
        wantPlay = true
        lastAdvance = Date()
        isPlaying = true
        buffering = true
    }

    func pause() {
        player.pause()
        wantPlay = false
        buffering = false
        isPlaying = false
    }

    func seek(to fraction: Double) {
        let f = max(0, min(1, fraction))
        pendingSeekTarget = nil
        seekIssuedAt = nil
        if let cand = stagedCandidate {
            cand.target = total * f
            cand.seekLanded = false
            cand.landedTime = 0
        }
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

    /// 倍速不热切换 VLC 的播放速率（VLC 4 在动态改倍速时会音画漂移或断音），
    /// 改为：旧管线照常播放，新管线在下面一层画布里静音预热，
    /// 预热目标不是切换瞬间的进度，而是「预计接管时旧管线会走到的前方位置」
    /// （按下时刻进度 + 实测预热耗时 × 旧倍速），新管线一就绪立刻无缝接管：
    /// 全程画面不停、声音不断，不再冻帧 1~2 秒。
    private func rebuildPipelineForRate() {
        let effective = boosted ? boostRate : rate
        guard let url = currentURL, wantPlay else {
            player.rate = effective
            return
        }
        // 旧倍速取当前真正在播的那条管线的速率（快速连点时长按标记已翻转，不能按 boosted 推）
        let oldEffective = frozenPlayer?.rate ?? player.rate
        var anchor = max(current, lastTime, 0)
        if pendingSeekTarget != nil { anchor = max(anchor, startAt) }
        if total > 0 { anchor = min(anchor, max(0, total - 0.5)) }
        anchor = max(0, anchor)
        var predicted = anchor + stagedWarmupEstimate * Double(oldEffective)
        if total > 0 { predicted = min(predicted, max(0, total - 0.5)) }
        stagedRetryCount = 0
        if let display = drawableView, display.superview != nil {
            cancelStagedCandidate()
            startStagedCandidate(url: url, at: predicted, rate: effective, oldRate: oldEffective, displayView: display)
        } else {
            directRebuild(url: url, at: anchor)
        }
    }

    private func directRebuild(url: URL, at pos: Double) {
        stopTicker()
        wantPlay = false
        retrying = false
        frozenPlayer?.delegate = nil
        frozenPlayer?.stop()
        frozenPlayer = nil
        let old = player
        old.delegate = nil
        old.stop()
        let fresh = VLCMediaPlayer()
        fresh.audio?.volume = Int32((volume * 200).rounded())
        player = fresh
        if let v = drawableView { fresh.drawable = v }
        fresh.delegate = self
        start(url, at: pos, preserveProgress: true)
    }

    private func startStagedCandidate(url: URL, at pos: Double, rate effective: Float, oldRate: Float, displayView: UIView) {
        guard let host = displayView.superview else {
            directRebuild(url: url, at: pos)
            return
        }
        if frozenPlayer == nil {
            let old = player
            old.delegate = nil
            // 旧管线不暂停：预热期间画面和声音照常播，新管线就绪瞬间才无缝接管
            frozenPlayer = old
        }
        let newView = UIView(frame: displayView.frame)
        newView.backgroundColor = .black
        newView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        newView.isUserInteractionEnabled = false
        host.insertSubview(newView, belowSubview: displayView)
        tempViews.append(newView)

        let fresh = VLCMediaPlayer()
        player = fresh
        fresh.delegate = self
        // 候选管线静音预热（音量清零），接管画面那一刻再套回用户音量出声
        fresh.audio?.volume = 0
        let cand = StagedCandidate(player: fresh, view: newView, target: pos, rate: effective, oldRate: oldRate)
        stagedCandidate = cand
        stagedStartedAt = Date()
        start(url, at: pos, preserveProgress: true, staged: true, drawableOverride: newView)
        // 预热期间用快节奏轮询，就绪判定最多差 0.15 秒
        startTicker(fast: true)
        _ = host
    }

    private func cancelStagedCandidate() {
        guard let cand = stagedCandidate else { return }
        cand.player.delegate = nil
        cand.player.stop()
        cand.view.removeFromSuperview()
        tempViews.removeAll { $0 === cand.view }
        stagedCandidate = nil
        pendingSeekTarget = nil
        seekIssuedAt = nil
    }

    private func retryStagedCandidate() {
        guard let cand = stagedCandidate, let url = currentURL, let display = drawableView else { return }
        let live = frozenPlayer.map { Double($0.time.intValue) / 1000.0 } ?? max(current, lastTime, 0)
        if stagedRetryCount >= 2 {
            // 连续重试失败：停掉旧管线走整管线重建，从旧管线当前实际进度接着播
            cancelStagedCandidate()
            frozenPlayer?.delegate = nil
            frozenPlayer?.stop()
            frozenPlayer = nil
            var resume = max(0, live)
            if total > 0 { resume = min(resume, max(0, total - 0.5)) }
            directRebuild(url: url, at: resume)
            return
        }
        let target = max(cand.target, live + stagedWarmupEstimate * Double(cand.oldRate))
        let effective = cand.rate
        stagedRetryCount += 1
        cancelStagedCandidate()
        startStagedCandidate(url: url, at: target, rate: effective, oldRate: cand.oldRate, displayView: display)
    }

    private func finishStagedSwitch(at time: Double) {
        guard let cand = stagedCandidate else { return }
        // 先给新管线套回用户音量出声，再停旧管线：音频近乎无缝衔接
        cand.player.audio?.volume = Int32((volume * 200).rounded())
        // 用这次实测的预热耗时校准下一次的预测落点
        if let started = stagedStartedAt {
            let elapsed = Date().timeIntervalSince(started)
            if elapsed > 0.2, elapsed < 6 {
                stagedWarmupEstimate = min(2.5, max(0.3, stagedWarmupEstimate * 0.5 + elapsed * 0.5))
            }
        }
        stagedStartedAt = nil
        cand.view.superview?.bringSubviewToFront(cand.view)
        drawableView?.isHidden = true
        frozenPlayer?.delegate = nil
        frozenPlayer?.stop()
        frozenPlayer = nil
        drawableView = cand.view
        stagedCandidate = nil
        pendingSeekTarget = nil
        seekIssuedAt = nil
        current = max(0, time)
        if total > 0 { position = min(1, max(0, current / total)) }
        lastTime = current
        lastAdvance = Date()
        buffering = false
        isPlaying = true
        failed = nil
        refreshTextTracks()
        pipController?.invalidatePlaybackState()
        startTicker()
    }

    private func cleanupStaging(restoreOriginal: Bool) {
        if let cand = stagedCandidate {
            cand.player.delegate = nil
            cand.player.stop()
            cand.view.removeFromSuperview()
        }
        stagedCandidate = nil
        frozenPlayer?.delegate = nil
        frozenPlayer?.stop()
        frozenPlayer = nil
        for v in tempViews { v.removeFromSuperview() }
        tempViews.removeAll()
        pendingSeekTarget = nil
        seekIssuedAt = nil
        if restoreOriginal, let orig = originalView {
            orig.isHidden = false
            drawableView = orig
        }
    }

    /// 长按加速：按住时按当前倍速再乘 2（最高 4x），松手回到当前常速。
    func setBoost(_ on: Bool) {
        guard on != boosted else { return }
        boosted = on
        rebuildPipelineForRate()
    }

    /// 临时加速的倍率（播放页「长按加速」用的）
    var boostRate: Float {
        min(4.0, rate * 2.0)
    }

    func setRate(_ r: Float) {
        let v = min(4.0, max(0.25, r))
        guard abs(v - rate) > 0.001 else { return }
        rate = v
        if !boosted {
            rebuildPipelineForRate()
        }
    }

    func selectSubtitle(at index: Int?) {
        let tracks = player.textTracks
        if let index, index >= 0, index < tracks.count {
            tracks[index].isSelectedExclusively = true
            selectedSubtitleIndex = index
        } else {
            player.deselectAllTextTracks()
            selectedSubtitleIndex = nil
        }
    }

    private func refreshTextTracks() {
        let tracks = player.textTracks
        var options: [VLCSubtitleTrack] = []
        var selected: Int?
        for (i, t) in tracks.enumerated() {
            let name = t.trackName.trimmingCharacters(in: .whitespaces)
            let desc = (t.trackDescription ?? "").trimmingCharacters(in: .whitespaces)
            let lang = (t.language ?? "").trimmingCharacters(in: .whitespaces)
            let base = !name.isEmpty ? name : (!desc.isEmpty ? desc : (!lang.isEmpty ? lang : "字幕 \(i + 1)"))
            let label = (!lang.isEmpty && base.lowercased() != lang.lowercased()) ? "\(base) (\(lang))" : base
            options.append(VLCSubtitleTrack(id: i, name: label))
            if t.isSelected { selected = i }
        }
        if options != subtitleTracks { subtitleTracks = options }
        if selected != selectedSubtitleIndex { selectedSubtitleIndex = selected }
    }

    // MARK: - 音量（播放页右侧上下滑、音量按钮用）

    @Published var volume: Double = 1.0

    /// 0...1；VLC 的 audio.volume 范围是 0...200，类型是 Int32
    func setVolume(_ v: Double) {
        let c = min(1, max(0, v))
        volume = c
        // 预热期间当前 player 是静音的候选管线，只记状态，接管画面时再统一套用
        if stagedCandidate == nil {
            player.audio?.volume = Int32((c * 200).rounded())
        }
    }

    func stop() {
        // 关闭播放页/切集都会走这里。必须把「想播」的意图一并清掉：
        // 静默恢复链路（error 回调 / 延迟重试 / 卡死检测）全部用 wantPlay 判断，
        // 只停内核不清意图，排队的重试会在页面已退出后重建播放器继续出声。
        wantPlay = false
        stopTicker()
        cleanupStaging(restoreOriginal: true)
        player.stop()
        isPlaying = false
        buffering = false
        if pipActive { pipController?.stopPictureInPicture() }
    }

    // MARK: - 画中画回调（系统画中画里的播放/暂停/快进）

    func mediaTime() -> Int64 {
        Int64(max(0, current) * 1000)
    }

    func mediaLength() -> Int64 {
        Int64(max(0, total) * 1000)
    }

    func seek(by offset: Int64, completion: @escaping () -> Void) {
        if total > 0 {
            let target = min(total, max(0, current + Double(offset) / 1000.0))
            seek(to: target / total)
        }
        completion()
    }

    func isMediaSeekable() -> Bool {
        total > 0
    }

    func isMediaPlaying() -> Bool {
        player.isPlaying
    }

    // MARK: - 进度 + 缓冲判定

    private func startTicker(fast: Bool = false) {
        stopTicker()
        let t = Timer(timeInterval: fast ? 0.15 : 0.4, repeats: true) { [weak self] _ in
            self?.tick()
        }
        RunLoop.main.add(t, forMode: .common)
        ticker = t
    }

    private func stopTicker() {
        ticker?.invalidate()
        ticker = nil
    }

    private func handlePlaybackError(force: Bool = false) {
        // 播放页已关闭（stop 清了 wantPlay）或用户暂停时，任何排队到主线程的
        // error/死状态回调都不许再触发重建播放器，否则退回列表页后声音会接着放
        guard wantPlay else { return }
        if stagedCandidate != nil {
            retryStagedCandidate()
            return
        }
        // VLC 的 error 不再弹错误页，改为分级静默恢复：
        // 前两次重建干净的播放器；连续失败到第 2 次起做整条链路刷新（重开本机代理监听、换新端口/地址）。
        // force：既不报 error 也不再推进的死状态（息屏回来后常见），由 stall 检测触发。
        guard wantPlay, let url = currentURL, !retrying else { return }
        // 旧播放器排队到主线程的 error 回调不能误伤刚启动的新播放器
        guard force || player.state == .error else { return }
        retrying = true
        retryCount += 1
        let attempt = retryCount
        let resume = max(current, lastTime, 0)
        stopTicker()
        buffering = true
        failed = nil
        let delay = min(2.0, 0.35 + 0.25 * Double(min(attempt, 6)))
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self else { return }
            guard self.wantPlay else {
                self.retrying = false
                return
            }
            let needChainRecover = attempt >= 2 && (attempt == 2 || attempt % 3 == 2)
            if needChainRecover, let resolve = self.refreshPlaybackURL {
                Task { @MainActor [weak self] in
                    let fresh = await resolve()
                    guard let self else { return }
                    guard self.wantPlay else {
                        self.retrying = false
                        return
                    }
                    self.retrying = false
                    let next = fresh ?? url
                    self.currentURL = next
                    self.rebuildPlayerAndStart(url: next, at: resume)
                }
            } else {
                self.retrying = false
                self.rebuildPlayerAndStart(url: url, at: resume)
            }
        }
    }

    /// 彻底丢掉旧播放器，新建一个干净的 VLCMediaPlayer 再从指定进度起播
    private func rebuildPlayerAndStart(url: URL, at resume: Double) {
        let old = player
        old.delegate = nil
        old.stop()
        let fresh = VLCMediaPlayer()
        player = fresh
        if let v = drawableView { fresh.drawable = v }
        fresh.delegate = self
        start(url, at: resume)
    }

    private func tick() {
        let c = Double(player.time.intValue) / 1000.0
        let len = player.media?.length.intValue ?? 0
        if len > 0 { total = Double(len) / 1000.0 }

        var applyTime = true
        // 续播 / 倍速重建：等媒体长度出来后显式跳一次，并等播放时间落到目标附近再接管进度，
        // 避免新管线刚起步的 0 秒把进度条和 current 冲掉。
        if let target = pendingSeekTarget {
            applyTime = false
            current = max(0, min(target, total > 0 ? total : target))
            if total > 0 { position = min(1, max(0, target / total)) }
            if total > 0 {
                if seekIssuedAt == nil {
                    let f = min(1, max(0, target / total))
                    player.position = f
                    position = f
                    current = target
                    seekIssuedAt = Date()
                    lastTime = -1
                    lastAdvance = Date()
                } else if abs(c - target) <= 4.0 || c >= target - 4.0 {
                    pendingSeekTarget = nil
                    seekIssuedAt = nil
                    applyTime = true
                    lastTime = -1
                    lastAdvance = Date()
                    refreshTextTracks()
                    pipController?.invalidatePlaybackState()
                } else if Date().timeIntervalSince(seekIssuedAt ?? Date()) > 5.0, seekAttempts < 2 {
                    seekAttempts += 1
                    seekIssuedAt = nil
                }
            }
        }

        if let cand = stagedCandidate {
            // 候选管线预热期间：旧管线还在正常播，界面进度跟旧管线的实际时间走，
            // 不闪圈、不把时间改成新管线的起步时间。
            applyTime = false
            if let frozen = frozenPlayer {
                let fc = Double(frozen.time.intValue) / 1000.0
                if fc > 0 {
                    current = fc
                    if total > 0 { position = min(1, max(0, fc / total)) }
                } else if total > 0 {
                    position = min(1, max(0, cand.target / total))
                }
            }
            if pendingSeekTarget == nil {
                if !cand.seekLanded {
                    if c >= cand.target - 1.5 {
                        cand.seekLanded = true
                        cand.landedTime = c
                    }
                } else if c > cand.landedTime + 0.05 || c >= cand.target + 0.05 {
                    finishStagedSwitch(at: c)
                }
            }
        }

        if applyTime {
            // 时间往前走了 = 真在播，不管 VLC 报什么状态都把圈收掉
            let moved = lastTime < 0 ? c > 0 : c > lastTime + 0.05
            if moved {
                lastTime = c
                lastAdvance = Date()
                if buffering { buffering = false }
                if retryCount > 0 { retryCount = 0 }
            }

            current = max(0, c)
            if total > 0 { position = min(1, max(0, current / total)) }
        }

        let playing = stagedCandidate != nil ? true : player.isPlaying
        if stagedCandidate == nil, playing != isPlaying { isPlaying = playing }

        if stagedCandidate == nil { refreshTextTracks() }

        switch player.state {
        case .error:
            if stagedCandidate != nil {
                retryStagedCandidate()
            } else {
                handlePlaybackError()
            }
            return
        case .stopped:
            // 重试/重建时我们自己 stop 旧管线也会回 .stopped，不能借此把加载圈关掉，
            // 否则每次重试加载圈都会闪一下。只在确实不需要播放时才收圈。
            if stagedCandidate == nil, !wantPlay { buffering = false }
            // 播放意图还在内核却自己停了（息屏/切后台回来后常见）：立刻走恢复，别干转圈
            if stagedCandidate == nil, wantPlay, !retrying { handlePlaybackError(force: true) }
            return
        default:
            break
        }

        // 真卡住：时间 1.2 秒没动，且内核认为还在播，才重新出圈；离屏预热期间不弹圈
        if stagedCandidate == nil, wantPlay, playing, Date().timeIntervalSince(lastAdvance) > 1.2 {
            if !buffering { buffering = true }
        }
        // 息屏/切后台回来后，VLC 可能既不报 error 也不再推进，只表现为无限转圈：
        // 播放意图还在但 8 秒毫无进展时，主动进入失败恢复（重建播放器 / 整链路刷新）。
        if stagedCandidate == nil, wantPlay, !retrying, Date().timeIntervalSince(lastAdvance) > 8.0 {
            handlePlaybackError(force: true)
        }
    }
}

extension VLCPlayerController: VLCMediaPlayerDelegate {
    func mediaPlayerStateChanged(_ state: VLCMediaPlayerState) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            switch state {
            case .error:
                if self.stagedCandidate != nil {
                    self.retryStagedCandidate()
                } else if self.player.state == .error {
                    self.handlePlaybackError()
                }
            case .playing:
                self.isPlaying = true
                if self.stagedCandidate == nil { self.buffering = false }
                self.refreshTextTracks()
            case .paused:
                // 离屏预热时旧管线被冻结的 paused 回调不能把当前播放状态清掉；
                // 已经换掉/重启的旧播放器排队回调也不能把新播放器的 wantPlay 清掉
                if self.stagedCandidate != nil { return }
                guard self.player.state == .paused else { return }
                self.isPlaying = false
                self.wantPlay = false
                self.buffering = false
            default:
                break
            }
            self.pipController?.invalidatePlaybackState()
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
final class VLCVideoView: UIView, VLCPictureInPictureDrawable {
    var onAttach: ((UIView) -> Void)?
    weak var controller: VLCPlayerController?
    private var attached = false

    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard window != nil, !attached else { return }
        attached = true
        onAttach?(self)
    }

    func mediaController() -> VLCPictureInPictureMediaControlling {
        return controller!
    }

    func pictureInPictureReady() -> (((any VLCPictureInPictureWindowControlling)?) -> Void)? {
        return { [weak self] pip in
            guard let pip else { return }
            self?.controller?.attachPiP(pip)
        }
    }
}

struct VLCSurface: UIViewRepresentable {
    let controller: VLCPlayerController

    func makeUIView(context: Context) -> UIView {
        let v = VLCVideoView()
        v.backgroundColor = .black
        v.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        v.controller = controller
        v.onAttach = { [controller] view in
            controller.attach(view)
            _ = view
        }
        return v
    }

    func updateUIView(_ uiView: UIView, context: Context) {}
}

/// 播放页：VLC 画面 + 完整控件（选集 / 倍速 / 字幕 / 音量 / 画中画 / 锁屏），
/// 手势与安卓端保持一致：单击显隐控件、双击暂停播放、长按加速、左右滑动调亮度/音量/进度。
struct VLCPlayerScreen: View {
    let url: URL
    let title: String
    let onClose: () -> Void
    let onFallback: (String) -> Void

    @ObservedObject var controller: VLCPlayerController
    @Environment(\.scenePhase) private var scenePhase

    // 剧集信息由 PlayerView 传入；文件播放器等不传时默认空
    var episodes: [VideoCard] = []
    var currentEpisodeId: Int? = nil
    var seriesTitle: String = ""
    var onSelectEpisode: ((VideoCard) -> Void)? = nil
    var onPrevEpisode: (() -> Void)? = nil
    var onNextEpisode: (() -> Void)? = nil

    init(url: URL,
         title: String,
         onClose: @escaping () -> Void,
         onFallback: @escaping (String) -> Void,
         controller: VLCPlayerController,
         episodes: [VideoCard] = [],
         currentEpisodeId: Int? = nil,
         seriesTitle: String = "",
         onSelectEpisode: ((VideoCard) -> Void)? = nil,
         onPrevEpisode: (() -> Void)? = nil,
         onNextEpisode: (() -> Void)? = nil) {
        self.url = url
        self.title = title
        self.onClose = onClose
        self.onFallback = onFallback
        _controller = ObservedObject(wrappedValue: controller)
        self.episodes = episodes
        self.currentEpisodeId = currentEpisodeId
        self.seriesTitle = seriesTitle
        self.onSelectEpisode = onSelectEpisode
        self.onPrevEpisode = onPrevEpisode
        self.onNextEpisode = onNextEpisode
    }

    private enum PlayerPanel: String, Identifiable {
        case speed, subtitle, volume, episodes
        var id: String { rawValue }
    }

    private let speedOptions: [Float] = [1.0, 1.25, 1.5, 2.0, 0.75]

    @State private var showControls = true
    @State private var locked = false
    @State private var panel: PlayerPanel?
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

    // 顶部提示条（亮度 / 音量 / 进度 / 文本消息）
    @State private var hudKind: String = ""          // brightness / volume / seek / message
    @State private var hudFrac: Double = 0
    @State private var hudText: String = ""
    @State private var hudTask: Task<Void, Never>?
    @State private var brightnessTouched = false
    @State private var brightnessBefore: CGFloat = 0.5
    @State private var isPortrait = UIScreen.main.bounds.height > UIScreen.main.bounds.width

    private var currentIndex: Int? {
        episodes.firstIndex { $0.id == currentEpisodeId }
    }

    private var canPrev: Bool {
        guard let i = currentIndex else { return false }
        return i > 0
    }

    private var canNext: Bool {
        guard let i = currentIndex else { return false }
        return i < episodes.count - 1
    }

    private var currentEpisode: VideoCard? {
        episodes.first { $0.id == currentEpisodeId }
    }

    private var subtitleLine: String {
        // 主标题现在已经是「剧名 第 N 集」，这里只补分辨率和总集数
        guard let ep = currentEpisode else { return "" }
        var bits: [String] = []
        if let h = ep.h, h > 0 { bits.append("\(h)P") }
        if episodes.count > 1 { bits.append("共 \(episodes.count) 集") }
        return bits.joined(separator: " · ")
    }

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

            // 内核误报不再展示错误页，由 controller 静默重建重试

            // 长按加速的角标
            if controller.boosted {
                VStack {
                    HStack {
                        Spacer()
                        HStack(spacing: 5) {
                            Image(systemName: "gauge.with.needle")
                                .font(.system(size: 11, weight: .semibold))
                            Text("\(rateText(controller.boostRate)) 加速中")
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

            // 亮度 / 音量 / 调进度 / 消息 的提示条
            if !hudKind.isEmpty {
                VStack {
                    hudCapsule.padding(.top, 96)
                    Spacer()
                }
                .allowsHitTesting(false)
                .transition(.opacity)
            }

            // 常驻但淡入淡出：控件隐藏时让点击穿过去，避免占位挡住上面的手势层
            controls(portrait: isPortrait)
                .opacity(showControls && !locked && !controller.pipActive ? 1 : 0)
                .allowsHitTesting(showControls && !locked && !controller.pipActive)
                .animation(.easeInOut(duration: 0.18), value: showControls)

            // 竖屏时功能按钮放到画面左右两侧（和锁屏按钮同款位置），底部只留播放控制与进度条
            // 横屏保持底部一排展开
            if (locked || showControls) && !controller.pipActive {
                Group {
                    if isPortrait && !locked {
                        portraitSideControls
                    } else {
                        HStack {
                            Spacer()
                            lockButton()
                                .padding(.trailing, 12)
                        }
                    }
                }
                .animation(.easeInOut(duration: 0.18), value: showControls)
            }

            if panel != nil {
                panelOverlay
            }
        }
        .background(
            GeometryReader { geo in
                Color.clear
                    .onAppear {
                        let p = geo.size.height > geo.size.width
                        if p != isPortrait { isPortrait = p }
                    }
                    .onChange(of: geo.size) { sz in
                        let p = sz.height > sz.width
                        if p != isPortrait { isPortrait = p }
                    }
            }
        )
        .statusBarHidden(true)
        .onAppear {
            keepAwake(true)
            brightnessBefore = UIScreen.main.brightness
            controller.open(url)
            scheduleHide()
        }
        .onChange(of: url) { newURL in
            panel = nil
            dragging = false
            endHold()
            if locked { locked = false }
            controller.open(newURL)
            withAnimation(.easeInOut(duration: 0.15)) { showControls = true }
            scheduleHide()
        }
        .onChange(of: controller.pipActive) { active in
            if active {
                panel = nil
                endHold()
                withAnimation(.easeInOut(duration: 0.18)) { showControls = false }
            } else {
                withAnimation(.easeInOut(duration: 0.18)) { showControls = true }
                scheduleHide()
            }
        }
        .onChange(of: scenePhase) { ph in
            // 息屏/锁屏/切到后台自动暂停：App 声明了后台音频能力，不主动暂停的话
            // 黑屏后声音会一直放。开画中画时不暂停，那本来就是息屏继续看的场景。
            // 回来后不自动续播，由用户点播放键继续（恢复链路已覆盖息屏后的死状态）。
            guard ph != .active, !controller.pipActive else { return }
            controller.pause()
        }
        .onDisappear {
            keepAwake(false)
            endHold()
            tapTask?.cancel()
            flashTask?.cancel()
            hudTask?.cancel()
            hideTask?.cancel()
            if brightnessTouched { UIScreen.main.brightness = brightnessBefore }
            controller.stop()
        }
    }

    // MARK: - 手势层

    /// 单击显隐控件、双击暂停/播放、按住（左右两侧同样有效）临时加速、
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
                        guard !locked, !controller.pipActive, panel == nil else { return }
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
                        if locked {
                            showMessage("屏幕已锁定 · 点右侧锁图标解锁")
                            return
                        }
                        if controller.pipActive || panel != nil { return }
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
                        // 控件隐藏时第一次点击直接立即唤起控件，不再等 0.28 秒防双击，也避免被当成双击去暂停。
                        if !showControls {
                            lastTap = nil
                            tapTask?.cancel()
                            withAnimation(.easeInOut(duration: 0.18)) { showControls = true }
                            scheduleHide()
                            return
                        }
                        handleTap()
                    }
            )
    }

    // MARK: - 顶部提示条（亮度 / 音量 / 进度 / 消息）

    private var hudCapsule: some View {
        HStack(spacing: 10) {
            Image(systemName: hudIcon)
                .font(.system(size: 14, weight: .semibold))
                .frame(width: 18)
            if hudKind == "seek" || hudKind == "message" {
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
        case "message": return "info.circle.fill"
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

    private func showMessage(_ text: String) {
        showHud("message", frac: 0, text: text)
        hideHud(after: 1_500_000_000)
    }

    /// 按住 0.5 秒 -> 按当前倍速再乘 2 加速
    private func startHold() {
        holdTask?.cancel()
        holdTask = Task {
            try? await Task.sleep(nanoseconds: 500_000_000)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                guard pressStart != nil, !locked, panel == nil else { return }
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

    private func controls(portrait: Bool) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Button(action: onClose) {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundColor(.white)
                        .frame(width: 34, height: 34)
                        .background(Circle().fill(Color.black.opacity(0.45)))
                }
                .buttonStyle(.plain)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundColor(.white)
                        .lineLimit(1)
                    if !subtitleLine.isEmpty {
                        Text(subtitleLine)
                            .font(.system(size: 10.5))
                            .foregroundColor(.white.opacity(0.62))
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 14)
            .padding(.top, 10)

            Spacer()

            VStack(spacing: 8) {
                // 图标分布在播放键左右两侧，和安卓端一致：左侧倍速/字幕，中间切集与播放控制，右侧音量/选集/画中画
                ZStack {
                    HStack(spacing: 0) {
                        if !portrait {
                            HStack(spacing: 10) {
                                roundIconButton("gauge.with.needle",
                                                active: abs(controller.rate - 1.0) > 0.001,
                                                label: "倍速") {
                                    openPanel(.speed)
                                }
                                roundIconButton("captions.bubble",
                                                active: controller.selectedSubtitleIndex != nil,
                                                label: "字幕") {
                                    openPanel(.subtitle)
                                }
                            }
                        }
                        Spacer(minLength: 8)
                        if !portrait {
                            HStack(spacing: 10) {
                                roundIconButton("speaker.wave.2.fill", active: false, label: "音量") {
                                    openPanel(.volume)
                                }
                                if !episodes.isEmpty {
                                    roundIconButton("list.bullet", active: false, label: "选集") {
                                        openPanel(.episodes)
                                    }
                                }
                                roundIconButton("pip.enter", active: controller.pipActive, label: "画中画") {
                                    startPiP()
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 16)

                    HStack(spacing: 6) {
                        if !episodes.isEmpty {
                            transportButton("backward.end.fill", size: 20, disabled: !canPrev) {
                                onPrevEpisode?()
                                scheduleHide()
                            }
                        }
                        Button { controller.skip(-15); scheduleHide() } label: {
                            Image(systemName: "gobackward.15")
                                .font(.system(size: 22))
                                .foregroundColor(.white)
                                .frame(width: 50, height: 52)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(PlayerPressStyle { pressed in
                            if pressed { holdHide() } else { releaseHide() }
                        })
                        Button { controller.toggle(); scheduleHide() } label: {
                            Image(systemName: controller.isPlaying ? "pause.fill" : "play.fill")
                                .font(.system(size: 30))
                                .foregroundColor(.white)
                                .frame(width: 60, height: 60)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(PlayerPressStyle { pressed in
                            if pressed { holdHide() } else { releaseHide() }
                        })
                        Button { controller.skip(15); scheduleHide() } label: {
                            Image(systemName: "goforward.15")
                                .font(.system(size: 22))
                                .foregroundColor(.white)
                                .frame(width: 50, height: 52)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(PlayerPressStyle { pressed in
                            if pressed { holdHide() } else { releaseHide() }
                        })
                        if !episodes.isEmpty {
                            transportButton("forward.end.fill", size: 20, disabled: !canNext) {
                                onNextEpisode?()
                                scheduleHide()
                            }
                        }
                    }
                }
            }
            .padding(.bottom, 6)

            VStack(spacing: 4) {
                HStack(spacing: 8) {
                    Text(fmt(dragging ? controller.total * dragValue : controller.current))
                        .font(.system(size: 11, weight: .medium, design: .rounded))
                        .foregroundColor(.white.opacity(0.85))
                        .monospacedDigit()
                        .frame(width: 52, alignment: .leading)

                    CompactSlider(
                        value: Binding(
                            get: { dragging ? dragValue : controller.position },
                            set: { v in
                                dragValue = v
                                if !dragging { controller.seek(to: v) }
                            }
                        ),
                        range: 0...1,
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
                    .frame(height: 22)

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

    private func transportButton(_ icon: String, size: CGFloat, disabled: Bool,
                                 action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: size, weight: .medium))
                .foregroundColor(.white.opacity(disabled ? 0.3 : 0.95))
                .frame(width: 52, height: 52)
                .contentShape(Rectangle())
        }
        .buttonStyle(PlayerPressStyle { pressed in
            if disabled { return }
            if pressed { holdHide() } else { releaseHide() }
        })
        .disabled(disabled)
    }

    /// 竖屏时把功能按钮竖着排在画面左右两侧，避免底部一排挤在一起
    private var portraitSideControls: some View {
        HStack(spacing: 0) {
            VStack(spacing: 12) {
                roundIconButton("gauge.with.needle",
                                active: abs(controller.rate - 1.0) > 0.001,
                                label: "倍速", size: 40) {
                    openPanel(.speed)
                }
                roundIconButton("captions.bubble",
                                active: controller.selectedSubtitleIndex != nil,
                                label: "字幕", size: 40) {
                    openPanel(.subtitle)
                }
                if !episodes.isEmpty {
                    roundIconButton("list.bullet", active: false, label: "选集", size: 40) {
                        openPanel(.episodes)
                    }
                }
            }
            Spacer(minLength: 8)
            VStack(spacing: 12) {
                roundIconButton("speaker.wave.2.fill", active: false, label: "音量", size: 40) {
                    openPanel(.volume)
                }
                roundIconButton("pip.enter", active: controller.pipActive, label: "画中画", size: 40) {
                    startPiP()
                }
                lockButton()
            }
        }
        .padding(.horizontal, 12)
        .opacity(showControls && !locked ? 1 : 0)
        .allowsHitTesting(showControls && !locked)
    }

    private func lockButton() -> some View {
        Button { toggleLock() } label: {
            Image(systemName: locked ? "lock.fill" : "lock.open")
                .font(.system(size: 16, weight: .semibold))
                .foregroundColor(locked ? Color.palWarn : .white)
                .frame(width: 40, height: 40)
                .background(Circle().fill(Color.black.opacity(locked ? 0.72 : 0.42)))
                .overlay(Circle().stroke(Color.white.opacity(0.15), lineWidth: 1))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(locked ? "解锁" : "锁屏")
    }

    private func roundIconButton(_ icon: String, active: Bool, label: String,
                                 size: CGFloat = 36,
                                 action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: size * 0.42, weight: .semibold))
                .foregroundColor(active ? .white : .white.opacity(0.9))
                .frame(width: size, height: size)
                .background(Circle().fill(active ? Color.palBlue.opacity(0.85) : Color.black.opacity(0.4)))
                .overlay(Circle().stroke(Color.white.opacity(active ? 0 : 0.14), lineWidth: 1))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    private func toggleLock() {
        if locked {
            locked = false
            withAnimation(.easeInOut(duration: 0.18)) { showControls = true }
            scheduleHide()
        } else {
            locked = true
            panel = nil
            endHold()
            withAnimation(.easeInOut(duration: 0.18)) { showControls = false }
            flash("lock.fill")
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
        }
    }

    private func startPiP() {
        if controller.startPiP() {
            showMessage("正在进入画中画…")
        } else {
            showMessage("当前设备不支持画中画")
        }
        scheduleHide()
    }

    // MARK: - 弹出面板（倍速 / 字幕 / 音量 / 选集）

    private func openPanel(_ p: PlayerPanel) {
        guard !locked, !controller.pipActive else { return }
        hideTask?.cancel()
        endHold()
        withAnimation(.easeOut(duration: 0.15)) { panel = p }
    }

    private func closePanel() {
        withAnimation(.easeIn(duration: 0.15)) { panel = nil }
        scheduleHide()
    }

    private var panelOverlay: some View {
        ZStack {
            Color.black.opacity(0.48)
                .ignoresSafeArea()
                .onTapGesture { closePanel() }

            if let p = panel {
                switch p {
                case .episodes:
                    HStack(spacing: 0) {
                        Spacer(minLength: 0)
                        episodesDrawer
                    }
                    .ignoresSafeArea()
                case .speed:
                    VStack {
                        Spacer()
                        speedPanel
                    }
                    .padding(.bottom, 12)
                case .subtitle:
                    VStack {
                        Spacer()
                        subtitlePanel
                    }
                    .padding(.bottom, 12)
                case .volume:
                    VStack {
                        Spacer()
                        volumePanel
                    }
                    .padding(.bottom, 12)
                }
            }
        }
        .transition(.opacity)
        .zIndex(50)
    }

    private var panelCard: some View {
        RoundedRectangle(cornerRadius: 20, style: .continuous)
            .fill(Color(red: 0.10, green: 0.11, blue: 0.14).opacity(0.97))
            .overlay(
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .stroke(Color.white.opacity(0.08), lineWidth: 1)
            )
    }

    private var speedPanel: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("播放倍速")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundColor(.white)
                Spacer()
                Text("当前 \(rateText(controller.rate))")
                    .font(.system(size: 12))
                    .foregroundColor(.white.opacity(0.55))
            }

            HStack(spacing: 7) {
                ForEach(speedOptions, id: \.self) { r in
                    let selected = abs(controller.rate - r) < 0.001
                    Button {
                        controller.setRate(r)
                        closePanel()
                        showMessage("已切换 \(rateText(r))")
                    } label: {
                        Text(rateText(r))
                            .font(.system(size: 13, weight: selected ? .bold : .medium))
                            .foregroundColor(selected ? Color(red: 0.1, green: 0.11, blue: 0.13) : .white.opacity(0.9))
                            .frame(maxWidth: .infinity)
                            .frame(height: 36)
                            .background(
                                Capsule().fill(selected ? Color.palBlue : Color.white.opacity(0.12))
                            )
                    }
                    .buttonStyle(.plain)
                }
            }

            Text("长按画面可按当前倍速 ×2 临时加速（最高 4×），松手恢复")
                .font(.system(size: 10.5))
                .foregroundColor(.white.opacity(0.45))
        }
        .padding(16)
        .frame(maxWidth: 560)
        .background(panelCard)
        .padding(.horizontal, 18)
        .contentShape(Rectangle())
        .onTapGesture {}
    }

    private var volumePanel: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label("音量", systemImage: "speaker.wave.2.fill")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundColor(.white)
                Spacer()
                Text("\(Int((controller.volume * 100).rounded()))%")
                    .font(.system(size: 12, weight: .medium, design: .rounded))
                    .foregroundColor(.white.opacity(0.65))
                    .monospacedDigit()
            }
            HStack(spacing: 12) {
                Image(systemName: "speaker.fill")
                    .font(.system(size: 12))
                    .foregroundColor(.white.opacity(0.45))
                Slider(
                    value: Binding(
                        get: { controller.volume },
                        set: { controller.setVolume($0) }
                    ),
                    in: 0...1
                )
                .tint(Color.palBlue)
                Image(systemName: "speaker.wave.3.fill")
                    .font(.system(size: 13))
                    .foregroundColor(.white.opacity(0.85))
            }
        }
        .padding(16)
        .frame(maxWidth: 520)
        .background(panelCard)
        .padding(.horizontal, 18)
        .contentShape(Rectangle())
        .onTapGesture {}
    }

    private var subtitlePanel: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("字幕")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundColor(.white)
                Spacer()
                Button("关闭") { closePanel() }
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundColor(.white.opacity(0.65))
            }

            if controller.subtitleTracks.isEmpty {
                Text("没有可选的内嵌字幕")
                    .font(.system(size: 12.5))
                    .foregroundColor(.white.opacity(0.55))
                    .padding(.vertical, 10)
            } else {
                ScrollView {
                    VStack(spacing: 0) {
                        subtitleRow(title: "关闭字幕", index: nil)
                        ForEach(controller.subtitleTracks) { t in
                            subtitleRow(title: t.name, index: t.id)
                        }
                    }
                }
                .frame(maxHeight: 190)
            }
        }
        .padding(16)
        .frame(maxWidth: 520)
        .background(panelCard)
        .padding(.horizontal, 18)
        .contentShape(Rectangle())
        .onTapGesture {}
    }

    private func subtitleRow(title: String, index: Int?) -> some View {
        let selected = controller.selectedSubtitleIndex == index
        return Button {
            controller.selectSubtitle(at: index)
            closePanel()
            showMessage(index == nil ? "字幕已关闭" : "已切换字幕")
        } label: {
            HStack(spacing: 10) {
                Text(title)
                    .font(.system(size: 13, weight: selected ? .semibold : .regular))
                    .foregroundColor(.white.opacity(selected ? 1 : 0.82))
                    .lineLimit(1)
                Spacer(minLength: 8)
                if selected {
                    Image(systemName: "checkmark")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundColor(Color.palBlue)
                }
            }
            .padding(.horizontal, 12)
            .frame(height: 38)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(selected ? Color.palBlue.opacity(0.16) : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var episodesDrawer: some View {
        let width = min(360, max(280, UIScreen.main.bounds.width * 0.44))
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("选集")
                        .font(.system(size: 17, weight: .bold))
                        .foregroundColor(.white)
                    if !seriesTitle.isEmpty {
                        Text(seriesTitle)
                            .font(.system(size: 11.5))
                            .foregroundColor(.white.opacity(0.55))
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 8)
                Button("关闭") { closePanel() }
                    .font(.system(size: 13, weight: .medium))
                    .foregroundColor(.white.opacity(0.7))
            }
            .padding(.horizontal, 16)
            .padding(.top, 54)
            .padding(.bottom, 12)

            Divider().overlay(Color.white.opacity(0.1))

            ScrollViewReader { proxy in
                ScrollView(showsIndicators: false) {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 74), spacing: 8)], spacing: 8) {
                        ForEach(episodes) { ep in
                            let active = ep.id == currentEpisodeId
                            Button {
                                if !active {
                                    onSelectEpisode?(ep)
                                }
                                closePanel()
                            } label: {
                                Text(episodeLabel(ep))
                                    .font(.system(size: 12.5, weight: active ? .semibold : .medium))
                                    .foregroundColor(active ? Color.palBlue : .white.opacity(0.9))
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.8)
                                    .frame(maxWidth: .infinity)
                                    .frame(height: 38)
                                    .background(
                                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                                            .fill(active ? Color.palBlue.opacity(0.18) : Color.white.opacity(0.08))
                                    )
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                                            .stroke(active ? Color.palBlue.opacity(0.55) : Color.clear, lineWidth: 1)
                                    )
                            }
                            .buttonStyle(.plain)
                            .id(ep.id)
                        }
                    }
                    .padding(14)
                }
                .onAppear {
                    if let id = currentEpisodeId {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                            proxy.scrollTo(id, anchor: .center)
                        }
                    }
                }
            }
        }
        .frame(width: width)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(Color(red: 0.09, green: 0.10, blue: 0.13).opacity(0.98).ignoresSafeArea())
        .contentShape(Rectangle())
        .onTapGesture {}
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
        guard !locked, panel == nil else { return }
        withAnimation(.easeInOut(duration: 0.18)) { showControls.toggle() }
        if showControls { scheduleHide() }
    }

    /// 手指按住控件时暂停自动隐藏，避免按下瞬间控件被隐藏导致点击被取消
    private func holdHide() {
        hideTask?.cancel()
        hideTask = nil
    }

    private func releaseHide() {
        if showControls { scheduleHide() }
    }

    private func scheduleHide() {
        hideTask?.cancel()
        hideTask = Task {
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            if Task.isCancelled { return }
            if controller.isPlaying && !dragging && panel == nil && !locked && !controller.pipActive && !pressBoosted {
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

    private func rateText(_ r: Float) -> String {
        var s = String(format: "%.2f", r)
        while s.hasSuffix("0") { s.removeLast() }
        if s.hasSuffix(".") { s += "0" }
        return s + "×"
    }

    private func episodeLabel(_ e: VideoCard) -> String {
        let season = e.season ?? 1
        let number = e.episode ?? 0
        if number <= 0 {
            let t = (e.title ?? "").trimmingCharacters(in: .whitespaces)
            return t.isEmpty ? "第 \(e.id) 集" : t
        }
        return season > 1 ? "第\(season)季 第\(number)集" : "第 \(number) 集"
    }
}

// MARK: - 小圆点进度条（系统 Slider 的拇指圆圈太大，这里换成 15pt 白色圆点）

private struct CompactSlider: UIViewRepresentable {
    @Binding var value: Double
    var range: ClosedRange<Double>
    var onEditingChanged: (Bool) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> UISlider {
        let s = UISlider()
        s.minimumValue = Float(range.lowerBound)
        s.maximumValue = Float(range.upperBound)
        s.minimumTrackTintColor = UIColor(Color.palBlue)
        s.maximumTrackTintColor = UIColor.white.withAlphaComponent(0.25)
        let thumb = Self.thumbImage(diameter: 15)
        s.setThumbImage(thumb, for: .normal)
        s.setThumbImage(thumb, for: .highlighted)
        s.addTarget(context.coordinator, action: #selector(Coordinator.valueChanged(_:)), for: .valueChanged)
        s.addTarget(context.coordinator, action: #selector(Coordinator.touchDown(_:)), for: .touchDown)
        s.addTarget(context.coordinator, action: #selector(Coordinator.touchUp(_:)),
                    for: [.touchUpInside, .touchUpOutside, .touchCancel])
        return s
    }

    func updateUIView(_ uiView: UISlider, context: Context) {
        context.coordinator.parent = self
        guard !uiView.isTracking else { return }
        let v = Float(min(range.upperBound, max(range.lowerBound, value)))
        if abs(uiView.value - v) > 0.0005 {
            uiView.value = v
        }
    }

    private static func thumbImage(diameter: CGFloat) -> UIImage {
        let size = CGSize(width: diameter, height: diameter)
        return UIGraphicsImageRenderer(size: size).image { _ in
            UIColor.white.setFill()
            UIBezierPath(ovalIn: CGRect(origin: .zero, size: size)).fill()
        }.withRenderingMode(.alwaysOriginal)
    }

    final class Coordinator: NSObject {
        var parent: CompactSlider
        private var editing = false

        init(_ parent: CompactSlider) {
            self.parent = parent
        }

        @objc func touchDown(_ sender: UISlider) {
            if !editing {
                editing = true
                parent.onEditingChanged(true)
            }
        }

        @objc func valueChanged(_ sender: UISlider) {
            if !editing {
                editing = true
                parent.onEditingChanged(true)
            }
            parent.value = Double(sender.value)
        }

        @objc func touchUp(_ sender: UISlider) {
            if editing {
                editing = false
                parent.onEditingChanged(false)
            }
        }
    }
}
