import SwiftUI
import UIKit
import AVFoundation
import CoreFoundation

// MARK: - 文件预览目标

struct FileViewerImage: Identifiable {
    let id = UUID()
    let url: URL
    let name: String
}

struct FileImageTarget: Identifiable {
    let id = UUID()
    let items: [FileViewerImage]
    let index: Int
}

struct FileTextTarget: Identifiable {
    let id = UUID()
    let url: URL
    let name: String
}

struct FileAudioTrack: Identifiable {
    let id = UUID()
    let url: URL
    let name: String
}

struct FileAudioTarget: Identifiable {
    let id = UUID()
    let tracks: [FileAudioTrack]
    let index: Int
}

struct FileVideoTarget: Identifiable {
    let id = UUID()
    let url: URL
    let name: String
}

// MARK: - 文本查看

struct FileTextViewerScreen: View {
    let target: FileTextTarget
    @Environment(\.dismiss) private var dismiss

    @State private var text = ""
    @State private var loading = true
    @State private var errorText: String?
    @State private var fontSize: CGFloat = 15

    private static let maxBytes = 2 * 1024 * 1024

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Button { dismiss() } label: {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundColor(Color.palText)
                        .frame(width: 40, height: 40)
                        .contentShape(Rectangle())
                }
                Text(target.name)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(Color.palText)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 8)
                Button("A-") { fontSize = max(11, fontSize - 2) }
                    .font(.system(size: 13, weight: .medium))
                    .foregroundColor(Color.palText)
                    .padding(.horizontal, 9).padding(.vertical, 6)
                    .background(RoundedRectangle(cornerRadius: 8).stroke(Color.palLine))
                Button("A+") { fontSize = min(28, fontSize + 2) }
                    .font(.system(size: 13, weight: .medium))
                    .foregroundColor(Color.palText)
                    .padding(.horizontal, 9).padding(.vertical, 6)
                    .background(RoundedRectangle(cornerRadius: 8).stroke(Color.palLine))
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Color.palCard)

            Divider()

            Group {
                if loading {
                    VStack(spacing: 10) {
                        ProgressView()
                        Text("正在读取…")
                            .font(.system(size: 12.5))
                            .foregroundColor(Color.palMuted)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if let errorText {
                    Text(errorText)
                        .font(.system(size: 13))
                        .foregroundColor(Color.palBad)
                        .multilineTextAlignment(.center)
                        .padding(24)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView {
                        Text(text.isEmpty ? "（空文件）" : text)
                            .font(.system(size: fontSize))
                            .foregroundColor(text.isEmpty ? Color.palMuted : Color.palText)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 14)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(Color.palBg.ignoresSafeArea())
        .task { await load() }
    }

    @MainActor
    private func load() async {
        var req = URLRequest(url: target.url)
        req.timeoutInterval = 20
        req.setValue("bytes=0-\(Self.maxBytes - 1)", forHTTPHeaderField: "Range")
        do {
            let (data, resp) = try await URLSession.shared.data(for: req)
            guard let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                throw PalError("服务器返回异常")
            }
            var total = data.count
            if let cr = http.value(forHTTPHeaderField: "Content-Range"),
               let slash = cr.lastIndex(of: "/"),
               let n = Int(cr[cr.index(after: slash)...]) {
                total = n
            }
            var body = decodeFileText(data)
            if total > data.count {
                body += "\n\n…… 文件较大，只显示前 2 MB（共 \(Fmt.bytes(Int64(total)))），完整内容请用「下载到本机」。"
            }
            text = body
        } catch {
            errorText = "读取失败：\(error.localizedDescription)"
        }
        loading = false
    }
}

private func decodeFileText(_ data: Data) -> String {
    if data.count >= 3, data[0] == 0xEF, data[1] == 0xBB, data[2] == 0xBF {
        return String(data: Data(data.dropFirst(3)), encoding: .utf8) ?? ""
    }
    if data.count >= 2, data[0] == 0xFF, data[1] == 0xFE {
        return String(data: Data(data.dropFirst(2)), encoding: .utf16LittleEndian) ?? ""
    }
    if data.count >= 2, data[0] == 0xFE, data[1] == 0xFF {
        return String(data: Data(data.dropFirst(2)), encoding: .utf16BigEndian) ?? ""
    }
    if let s = String(data: data, encoding: .utf8) { return s }
    let enc = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(
        CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))
    return String(data: data, encoding: enc) ?? String(decoding: data, as: UTF8.self)
}

// MARK: - 图片查看（左右切换 + 双指缩放 + 双击放大）

struct FileImageViewerScreen: View {
    let target: FileImageTarget
    @Environment(\.dismiss) private var dismiss
    @State private var index = 0

    private var count: Int { target.items.count }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            TabView(selection: $index) {
                ForEach(Array(target.items.indices), id: \.self) { i in
                    ZoomableRemoteImage(url: target.items[i].url)
                        .tag(i)
                        .ignoresSafeArea()
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            .ignoresSafeArea()

            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    Button { dismiss() } label: {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 18, weight: .semibold))
                            .foregroundColor(.white)
                            .frame(width: 40, height: 44)
                            .contentShape(Rectangle())
                    }
                    Text(currentItem?.name ?? "")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundColor(.white)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 8)
                    Text("\(index + 1) / \(max(1, count))")
                        .font(.system(size: 12.5))
                        .foregroundColor(.white.opacity(0.85))
                }
                .padding(.horizontal, 10)
                .padding(.top, 4)
                .padding(.bottom, 6)
                .background(Color.black.opacity(0.5))

                Spacer()

                HStack(spacing: 28) {
                    Button {
                        if index > 0 { index -= 1 }
                    } label: {
                        Label("上一张", systemImage: "chevron.left")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundColor(.white)
                            .padding(.horizontal, 18).padding(.vertical, 10)
                            .background(Capsule().fill(Color.white.opacity(0.18)))
                    }
                    .disabled(index <= 0)
                    .opacity(index <= 0 ? 0.32 : 1)

                    Button {
                        if index < count - 1 { index += 1 }
                    } label: {
                        Label("下一张", systemImage: "chevron.right")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundColor(.white)
                            .padding(.horizontal, 18).padding(.vertical, 10)
                            .background(Capsule().fill(Color.white.opacity(0.18)))
                    }
                    .disabled(index >= count - 1)
                    .opacity(index >= count - 1 ? 0.32 : 1)
                }
                .padding(.top, 10)
                .padding(.bottom, 14)
                .frame(maxWidth: .infinity)
                .background(Color.black.opacity(0.5))
            }
        }
        .statusBarHidden(true)
        .onAppear {
            index = max(0, min(count - 1, target.index))
        }
    }

    private var currentItem: FileViewerImage? {
        guard index >= 0, index < target.items.count else { return nil }
        return target.items[index]
    }
}

private struct ZoomableRemoteImage: UIViewRepresentable {
    let url: URL

    func makeUIView(context: Context) -> ZoomView {
        let v = ZoomView()
        v.load(url)
        return v
    }

    func updateUIView(_ uiView: ZoomView, context: Context) {
        uiView.load(url)
    }
}

private final class ZoomView: UIView, UIScrollViewDelegate {
    private let scroll = UIScrollView()
    private let imageView = UIImageView()
    private let spinner = UIActivityIndicatorView(style: .medium)
    private let errorLabel = UILabel()
    private var currentURL: URL?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black
        scroll.delegate = self
        scroll.minimumZoomScale = 1
        scroll.maximumZoomScale = 6
        scroll.bouncesZoom = true
        scroll.showsVerticalScrollIndicator = false
        scroll.showsHorizontalScrollIndicator = false
        scroll.backgroundColor = .black
        addSubview(scroll)

        imageView.contentMode = .scaleAspectFit
        imageView.isUserInteractionEnabled = true
        scroll.addSubview(imageView)

        let doubleTap = UITapGestureRecognizer(target: self, action: #selector(handleDoubleTap(_:)))
        doubleTap.numberOfTapsRequired = 2
        scroll.addGestureRecognizer(doubleTap)

        spinner.color = .white
        spinner.hidesWhenStopped = true
        addSubview(spinner)

        errorLabel.text = "无法显示这张图片"
        errorLabel.textColor = UIColor.white.withAlphaComponent(0.75)
        errorLabel.font = .systemFont(ofSize: 14)
        errorLabel.textAlignment = .center
        errorLabel.isHidden = true
        addSubview(errorLabel)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layoutSubviews() {
        super.layoutSubviews()
        scroll.frame = bounds
        spinner.center = CGPoint(x: bounds.midX, y: bounds.midY)
        errorLabel.frame = bounds
        if imageView.image != nil && scroll.zoomScale <= 1.001 {
            layoutImage()
        }
    }

    private func layoutImage() {
        imageView.frame = scroll.bounds
        scroll.contentSize = scroll.bounds.size
        scroll.contentInset = .zero
    }

    func load(_ url: URL) {
        if currentURL == url { return }
        currentURL = url
        errorLabel.isHidden = true
        imageView.image = nil
        scroll.setZoomScale(1, animated: false)
        spinner.startAnimating()
        if let hit = ImageCache.shared.cached(url) {
            setImage(hit, url: url)
            return
        }
        Task { [weak self] in
            let img = await ImageCache.shared.load(url)
            DispatchQueue.main.async {
                guard let self, self.currentURL == url else { return }
                self.setImage(img, url: url)
            }
        }
    }

    private func setImage(_ img: UIImage?, url: URL) {
        guard currentURL == url else { return }
        spinner.stopAnimating()
        if let img {
            imageView.image = img
            scroll.setZoomScale(1, animated: false)
            layoutImage()
            errorLabel.isHidden = true
        } else {
            imageView.image = nil
            errorLabel.isHidden = false
        }
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? { imageView }

    func scrollViewDidZoom(_ scrollView: UIScrollView) {
        let iw = imageView.frame.width, ih = imageView.frame.height
        let mw = scrollView.bounds.width, mh = scrollView.bounds.height
        let x = max(0, (mw - iw) / 2)
        let y = max(0, (mh - ih) / 2)
        scrollView.contentInset = UIEdgeInsets(top: y, left: x, bottom: y, right: x)
    }

    @objc private func handleDoubleTap(_ g: UITapGestureRecognizer) {
        if scroll.zoomScale > 1.01 {
            scroll.setZoomScale(1, animated: true)
            return
        }
        let p = g.location(in: imageView)
        let w = scroll.bounds.width / 2.5
        let h = scroll.bounds.height / 2.5
        scroll.zoom(to: CGRect(x: p.x - w / 2, y: p.y - h / 2, width: w, height: h), animated: true)
    }
}

// MARK: - 音频播放器

final class FileAudioPlaybackModel: ObservableObject {
    private static let rates: [Float] = [1.0, 1.25, 1.5, 2.0, 0.75]

    let tracks: [FileAudioTrack]
    @Published var index: Int
    @Published var isPlaying = false
    @Published var current: Double = 0
    @Published var total: Double = 0
    @Published var rate: Float = 1.0
    @Published var loading = false
    @Published var errorText: String?

    private var player: AVPlayer?
    private var timeObserver: Any?
    private var endObserver: NSObjectProtocol?
    private var itemStatusObs: NSKeyValueObservation?
    private var timeControlObs: NSKeyValueObservation?

    init(tracks: [FileAudioTrack], index: Int) {
        self.tracks = tracks
        self.index = max(0, min(tracks.count - 1, index))
    }

    deinit { cleanup() }

    func start() {
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .default)
        try? AVAudioSession.sharedInstance().setActive(true)
        load(index, autoplay: true)
    }

    func load(_ i: Int, autoplay: Bool) {
        guard i >= 0, i < tracks.count else { return }
        index = i
        cleanupObservers()
        errorText = nil
        loading = true
        current = 0
        total = 0
        let item = AVPlayerItem(url: tracks[i].url)
        let p = player ?? AVPlayer()
        player = p
        p.replaceCurrentItem(with: item)

        itemStatusObs = item.observe(\.status, options: [.initial, .new]) { [weak self] item, _ in
            DispatchQueue.main.async {
                guard let self else { return }
                switch item.status {
                case .readyToPlay:
                    self.loading = false
                    let d = item.duration.seconds
                    if d.isFinite && d > 0 { self.total = d }
                case .failed:
                    self.loading = false
                    self.isPlaying = false
                    self.errorText = "无法播放：" + (item.error?.localizedDescription ?? "格式不支持")
                default:
                    break
                }
            }
        }
        timeObserver = p.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.25, preferredTimescale: 600),
                                                 queue: .main) { [weak self] t in
            guard let self else { return }
            let s = t.seconds
            if s.isFinite { self.current = max(0, s) }
            let d = self.player?.currentItem?.duration.seconds ?? 0
            if d.isFinite && d > 0 { self.total = d }
        }
        timeControlObs = p.observe(\.timeControlStatus, options: [.initial, .new]) { [weak self] p, _ in
            DispatchQueue.main.async {
                guard let self else { return }
                self.isPlaying = p.timeControlStatus == .playing
                if p.timeControlStatus == .playing { self.loading = false }
            }
        }
        endObserver = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime,
                                                             object: item, queue: .main) { [weak self] _ in
            guard let self else { return }
            self.isPlaying = false
            if self.index < self.tracks.count - 1 {
                self.load(self.index + 1, autoplay: true)
            } else {
                self.current = self.total
            }
        }
        if autoplay {
            p.playImmediately(atRate: rate)
        }
    }

    func toggle() {
        guard let p = player else { return }
        if p.timeControlStatus == .playing {
            p.pause()
            isPlaying = false
        } else {
            if total > 0 && current >= total - 1 {
                p.seek(to: .zero)
                current = 0
            }
            p.playImmediately(atRate: rate)
            isPlaying = true
        }
    }

    func seek(_ seconds: Double) {
        guard let p = player else { return }
        let maxSec = total > 0 ? total : seconds
        let v = max(0, min(maxSec, seconds))
        p.seek(to: CMTime(seconds: v, preferredTimescale: 600),
               toleranceBefore: .zero, toleranceAfter: .zero) { _ in }
        current = v
    }

    func skip(_ delta: Double) { seek(current + delta) }

    func changeTrack(_ delta: Int) {
        let ni = index + delta
        guard ni >= 0, ni < tracks.count else { return }
        load(ni, autoplay: true)
    }

    func cycleRate() {
        let i = Self.rates.firstIndex(where: { abs($0 - rate) < 0.01 }) ?? 0
        rate = Self.rates[(i + 1) % Self.rates.count]
        if let p = player, p.timeControlStatus == .playing { p.rate = rate }
    }

    func stop() {
        player?.pause()
        cleanup()
    }

    private func cleanup() {
        cleanupObservers()
        player?.replaceCurrentItem(with: nil)
        player = nil
        isPlaying = false
    }

    private func cleanupObservers() {
        if let o = timeObserver, let p = player { p.removeTimeObserver(o) }
        timeObserver = nil
        if let e = endObserver { NotificationCenter.default.removeObserver(e) }
        endObserver = nil
        itemStatusObs?.invalidate()
        itemStatusObs = nil
        timeControlObs?.invalidate()
        timeControlObs = nil
    }
}

struct FileAudioPlayerScreen: View {
    let target: FileAudioTarget
    @Environment(\.dismiss) private var dismiss
    @StateObject private var model: FileAudioPlaybackModel

    @State private var dragging = false
    @State private var dragValue = 0.0

    init(target: FileAudioTarget) {
        self.target = target
        _model = StateObject(wrappedValue: FileAudioPlaybackModel(tracks: target.tracks, index: target.index))
    }

    private var track: FileAudioTrack? {
        guard model.index >= 0, model.index < model.tracks.count else { return nil }
        return model.tracks[model.index]
    }

    private var accent: Color { Color.palBlue }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Button { dismiss() } label: {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundColor(Color.palText)
                        .frame(width: 40, height: 40)
                        .contentShape(Rectangle())
                }
                Text("音频播放")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(Color.palText)
                Spacer()
                Text("\(model.tracks.isEmpty ? 0 : model.index + 1) / \(model.tracks.count)")
                    .font(.system(size: 12))
                    .foregroundColor(Color.palMuted)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 4)

            Spacer(minLength: 8)

            ZStack {
                RoundedRectangle(cornerRadius: 30, style: .continuous)
                    .fill(LinearGradient(colors: [Color(red: 0.06, green: 0.46, blue: 0.43),
                                                  Color(red: 0.08, green: 0.72, blue: 0.65)],
                                         startPoint: .topLeading, endPoint: .bottomTrailing))
                    .frame(width: 240, height: 240)
                    .shadow(color: .black.opacity(0.18), radius: 18, y: 8)
                Image(systemName: "music.note")
                    .font(.system(size: 86, weight: .semibold))
                    .foregroundColor(.white)
                if model.loading {
                    ProgressView()
                        .tint(.white)
                        .scaleEffect(1.2)
                        .offset(y: 86)
                }
            }

            Text(track?.name ?? "")
                .font(.system(size: 19, weight: .bold))
                .foregroundColor(Color.palText)
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .padding(.horizontal, 24)
                .padding(.top, 24)

            if let err = model.errorText {
                Text(err)
                    .font(.system(size: 12))
                    .foregroundColor(Color.palBad)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 24)
                    .padding(.top, 6)
            } else {
                Text(subtitle)
                    .font(.system(size: 12))
                    .foregroundColor(Color.palMuted)
                    .lineLimit(1)
                    .padding(.top, 6)
            }

            Slider(value: Binding(get: {
                dragging ? dragValue : model.current
            }, set: { dragValue = $0 }), in: 0...max(model.total, 0.1), onEditingChanged: { on in
                if on {
                    dragValue = model.current
                    dragging = true
                } else {
                    dragging = false
                    model.seek(dragValue)
                }
            })
            .tint(accent)
            .padding(.horizontal, 22)
            .padding(.top, 20)

            HStack {
                Text(formatClock(dragging ? dragValue : model.current))
                Spacer()
                Text(formatClock(model.total))
            }
            .font(.system(size: 11))
            .foregroundColor(Color.palMuted)
            .padding(.horizontal, 24)

            HStack(spacing: 34) {
                Button { model.changeTrack(-1) } label: {
                    Image(systemName: "backward.end.fill")
                        .font(.system(size: 25))
                        .foregroundColor(Color.palText)
                        .frame(width: 50, height: 50)
                        .contentShape(Rectangle())
                }
                .disabled(model.index <= 0)
                .opacity(model.index <= 0 ? 0.3 : 1)

                Button { model.toggle() } label: {
                    Image(systemName: model.isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 29, weight: .semibold))
                        .foregroundColor(.white)
                        .frame(width: 78, height: 78)
                        .background(Circle().fill(accent))
                        .shadow(color: accent.opacity(0.28), radius: 10, y: 5)
                }

                Button { model.changeTrack(1) } label: {
                    Image(systemName: "forward.end.fill")
                        .font(.system(size: 25))
                        .foregroundColor(Color.palText)
                        .frame(width: 50, height: 50)
                        .contentShape(Rectangle())
                }
                .disabled(model.index >= model.tracks.count - 1)
                .opacity(model.index >= model.tracks.count - 1 ? 0.3 : 1)
            }
            .padding(.top, 8)

            HStack(spacing: 14) {
                smallChip("−10 秒") { model.skip(-10) }
                smallChip(rateLabel(model.rate)) { model.cycleRate() }
                smallChip("+10 秒") { model.skip(10) }
            }
            .padding(.top, 18)

            Spacer(minLength: 16)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.palBg.ignoresSafeArea())
        .onAppear { model.start() }
        .onDisappear { model.stop() }
    }

    private var subtitle: String {
        let name = track?.name ?? ""
        let ext = (name as NSString).pathExtension.uppercased()
        return (ext.isEmpty ? "音频" : ext) + " · 本地 NAS"
    }

    private func smallChip(_ text: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(text)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundColor(Color.palText)
                .padding(.horizontal, 15)
                .padding(.vertical, 9)
                .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color.palCard))
                .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Color.palLine, lineWidth: 0.6))
        }
        .buttonStyle(.plain)
    }
}

private func rateLabel(_ r: Float) -> String {
    let c = Int((r * 100).rounded())
    return c % 100 == 0 ? String(format: "%.1f×", r) : String(format: "%.2f×", r)
}

private func formatClock(_ sec: Double) -> String {
    guard sec.isFinite, sec > 0 else { return "0:00" }
    let s = Int(sec.rounded())
    let h = s / 3600, m = (s % 3600) / 60, x = s % 60
    return h > 0 ? String(format: "%d:%02d:%02d", h, m, x) : String(format: "%d:%02d", m, x)
}

// MARK: - 视频播放（复用现有内置 VLC 播放页）

struct FileVideoPlayerScreen: View {
    let target: FileVideoTarget
    @Environment(\.dismiss) private var dismiss
    @StateObject private var vlc = VLCPlayerController()

    var body: some View {
        VLCPlayerScreen(
            url: target.url,
            title: target.name,
            onClose: { dismiss() },
            onFallback: { _ in dismiss() },
            controller: vlc
        )
        .statusBarHidden(true)
    }
}

