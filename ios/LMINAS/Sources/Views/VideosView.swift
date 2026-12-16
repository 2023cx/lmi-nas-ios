import SwiftUI
import AVKit
import Combine
import UIKit

extension Notification.Name {
    /// 详情页里刮削 / 手写元数据之后，通知海报墙重新拉一次
    static let lmiVideosChanged = Notification.Name("lmiVideosChanged")
}

struct PlayItem: Identifiable {
    let id: Int
    let title: String
}

/// 影音首页：顶部一张「精选」大图，下面按电影 / 剧集分区三列海报墙。
struct VideosView: View {
    @EnvironmentObject var app: AppState

    @State private var cards: [VideoCard] = []
    @State private var loading = false
    @State private var error: String?
    @State private var playing: PlayItem?
    @State private var filter: WallFilter = .all
    @State private var appeared = false
    @State private var roots: [String] = []
    @State private var showSettings = false
    @StateObject private var scanWatcher = ScanWatcher()
    @State private var history: [PlayHistory] = []
    @State private var confirmClear = false
    @State private var showUnscraped = false

    private let columns = [GridItem(.flexible(), spacing: 12),
                           GridItem(.flexible(), spacing: 12),
                           GridItem(.flexible(), spacing: 12)]

    /// 已刮削成功的影片（有简介）进主墙，没刮削成功的收在底部折叠区
    private var scrapedCards: [VideoCard] { cards.filter { $0.isScraped } }
    private var unscrapedCards: [VideoCard] { cards.filter { !$0.isScraped } }

    private var movies: [VideoCard] { scrapedCards.filter { $0.type != "series" } }
    private var series: [VideoCard] { scrapedCards.filter { $0.type == "series" } }

    private var shown: [VideoCard] {
        switch filter {
        case .all: return scrapedCards
        case .movie: return movies
        case .series: return series
        }
    }

    private var shownUnscraped: [VideoCard] {
        switch filter {
        case .all: return unscrapedCards
        case .movie: return unscrapedCards.filter { $0.type != "series" }
        case .series: return unscrapedCards.filter { $0.type == "series" }
        }
    }

    /// 精选：评分最高的那部，同分取年份新的
    private var featured: VideoCard? {
        scrapedCards.max { a, b in
            let ra = a.rating ?? 0, rb = b.rating ?? 0
            if ra != rb { return ra < rb }
            return (a.year ?? 0) < (b.year ?? 0)
        }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 0) {
                    historyStrip
                    filterBar
                    scanBanner

                    if let error, cards.isEmpty {
                        EmptyHint(icon: "play.slash", text: error)
                    } else if cards.isEmpty && loading {
                        ProgressView("读取影音库…")
                            .tint(Color.lmiBlue)
                            .padding(.top, 60)
                    } else if cards.isEmpty {
                        VStack(spacing: 16) {
                            EmptyHint(icon: "film",
                                      text: roots.isEmpty ? "影音库还没有媒体目录" : "媒体目录里还没有扫到影片")
                            PillButton(title: roots.isEmpty ? "添加媒体目录" : "去扫描媒体目录",
                                       primary: true) { showSettings = true }
                                .frame(maxWidth: 220)
                        }
                        .padding(.top, 30)
                    } else {
                        if filter == .all, let f = featured {
                            hero(f)
                                .padding(.horizontal, 14)
                                .padding(.top, 2)
                                .padding(.bottom, 22)
                        }
                        if filter == .all, !movies.isEmpty, !series.isEmpty {
                            section("电影", icon: "film", movies)
                            section("剧集", icon: "tv", series)
                        } else {
                            grid(shown)
                        }
                        if !shownUnscraped.isEmpty {
                            unscrapedFold
                        }
                    }
                }
                .padding(.bottom, 24)
            }
            .background(Color.lmiBg.ignoresSafeArea())
            .navigationTitle("影音")
            .navigationBarTitleDisplayMode(.large)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button {
                        showSettings = true
                    } label: {
                        Image(systemName: "gearshape")
                    }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button {
                        Task { await load() }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                }
            }
            .refreshable { await load() }
            .onReceive(NotificationCenter.default.publisher(for: .lmiVideosChanged)) { _ in
                Task { await load(); await loadHistory() }
            }
            .task { if cards.isEmpty { await load() } }
            .onAppear {
                withAnimation(.easeOut(duration: 0.35)) { appeared = true }
                // 服务端扫描结束时刷新海报墙（面板关掉后扫描还在后台跑）
                scanWatcher.onFinished = { Task { await load() } }
                // 从剧集详情页返回时，播放记录可能已经变了
                Task { await loadHistory() }
            }
            .sheet(isPresented: $showSettings) {
                VideoSettingsSheet()
                    .environmentObject(app)
            }
            .onChange(of: showSettings) { open in
                // 从设置面板回来：目录可能增删过、可能扫过，重新拉一次
                if !open { Task { await load() } }
            }
            .fullScreenCover(item: $playing, onDismiss: { Task { await loadHistory() } }) { item in
                PlayerView(id: item.id, title: item.title)
                    .environmentObject(app)
            }
            .confirmationDialog("清空全部播放记录？", isPresented: $confirmClear, titleVisibility: .visible) {
                Button("清空", role: .destructive) {
                    Task {
                        if (try? await app.api?.clearPlayHistory()) != nil { history = [] }
                    }
                }
                Button("取消", role: .cancel) {}
            }
        }
    }

    // MARK: - 播放记录（顶部横滑）

    @ViewBuilder
    private var historyStrip: some View {
        if !history.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 6) {
                    Image(systemName: "clock.arrow.circlepath")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(Color.lmiBlue)
                    Text("播放记录")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundColor(Color.lmiText)
                    Spacer()
                    Button("清空") { confirmClear = true }
                        .font(.system(size: 12))
                        .foregroundColor(Color.lmiMuted)
                }
                .padding(.horizontal, 16)

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(alignment: .top, spacing: 12) {
                        ForEach(history) { h in
                            historyCard(h)
                        }
                    }
                    .padding(.horizontal, 14)
                }
            }
            .padding(.top, 4)
            .padding(.bottom, 20)
        }
    }

    private func historyCard(_ h: PlayHistory) -> some View {
        Button {
            playing = PlayItem(id: h.id, title: h.title ?? "")
        } label: {
            VStack(alignment: .leading, spacing: 7) {
                PosterImage(url: app.api?.artURL(h.backdrop ?? h.poster),
                            title: h.series ?? h.title ?? "", tint: PosterImage.paletteTint(for: h.id))
                    .frame(width: 150, height: 84)
                    .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
                    .overlay {
                        Image(systemName: "play.circle.fill")
                            .font(.system(size: 26))
                            .foregroundColor(.white.opacity(0.92))
                            .shadow(color: .black.opacity(0.35), radius: 4, y: 1)
                    }
                    .overlay(alignment: .bottom) {
                        // 看过的进度条：看完是满格
                        GeometryReader { geo in
                            ZStack(alignment: .leading) {
                                Capsule().fill(Color.white.opacity(0.32))
                                Capsule().fill(h.finished == true ? Color.lmiOk : Color.lmiBlue)
                                    .frame(width: geo.size.width * CGFloat(min(100, h.percent ?? 0)) / 100)
                            }
                        }
                        .frame(height: 3)
                        .padding(.horizontal, 8)
                        .padding(.bottom, 7)
                    }
                    .overlay(alignment: .topLeading) {
                        if h.kind == "episode" {
                            Text(h.finished == true ? "已看完" : "剧集")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundColor(.white)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 3)
                                .background(Capsule().fill(Color.black.opacity(0.48)))
                                .padding(7)
                        } else if h.finished == true {
                            Text("已看完")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundColor(.white)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 3)
                                .background(Capsule().fill(Color.lmiOk.opacity(0.9)))
                                .padding(7)
                        }
                    }
                    .shadow(color: Color.black.opacity(0.10), radius: 8, x: 0, y: 5)

                Text(h.title ?? "")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundColor(Color.lmiText)
                    .lineLimit(1)
                Text(historyMeta(h))
                    .font(.system(size: 11))
                    .foregroundColor(Color.lmiMuted)
                    .lineLimit(1)
            }
            .frame(width: 150)
        }
        .buttonStyle(CardButtonStyle())
        .contextMenu {
            Button(role: .destructive) {
                Task {
                    if (try? await app.api?.removePlayHistory(id: h.id)) != nil {
                        history.removeAll { $0.id == h.id }
                    }
                }
            } label: {
                Label("移除这条记录", systemImage: "trash")
            }
        }
    }

    /// 卡片下面那行：没看完显示「看到 mm:ss / 时长」，看完显示播放时间
    private func historyMeta(_ h: PlayHistory) -> String {
        if h.finished == true { return Fmt.date(h.updated) }
        let pos = h.position ?? 0, dur = h.duration ?? 0
        if dur > 0 {
            return "看到 \(Self.clock(pos)) / \(Self.clock(dur))"
        }
        return pos > 0 ? "看到 \(Self.clock(pos))" : Fmt.date(h.updated)
    }

    private static func clock(_ sec: Double) -> String {
        let s = max(0, Int(sec))
        let h = s / 3600, m = (s % 3600) / 60, r = s % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, r) : String(format: "%d:%02d", m, r)
    }

    // MARK: - 扫描进度条（服务端正在扫描时显示）

    @ViewBuilder
    private var scanBanner: some View {
        if let s = scanWatcher.scan, s.running == true {
            HStack(spacing: 10) {
                ProgressView()
                    .scaleEffect(0.85)
                    .tint(Color.lmiBlue)
                VStack(alignment: .leading, spacing: 2) {
                    Text("正在扫描 \(s.done ?? 0) / \(s.total ?? 0)")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundColor(Color.lmiText)
                    Text(s.current?.isEmpty == false ? s.current! : "枚举目录…")
                        .font(.system(size: 11))
                        .foregroundColor(Color.lmiMuted)
                        .lineLimit(1)
                }
                Spacer(minLength: 6)
                Button("查看") { showSettings = true }
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(Color.lmiBlue)
            }
            .padding(12)
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.white))
            .padding(.horizontal, 14)
            .padding(.bottom, 12)
        }
    }

    // MARK: - 未刮削（底部折叠）

    private var unscrapedFold: some View {
        VStack(alignment: .leading, spacing: 12) {
            Divider().overlay(Color.lmiLine).padding(.horizontal, 16)
            Button {
                withAnimation(.easeOut(duration: 0.2)) { showUnscraped.toggle() }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "rectangle.stack")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(Color.lmiMuted)
                    Text("未刮削")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundColor(Color.lmiMuted)
                    Text("\(shownUnscraped.count) 部")
                        .font(.system(size: 12, design: .rounded))
                        .foregroundColor(Color.lmiMuted)
                    Spacer()
                    Text(showUnscraped ? "收起" : "展开")
                        .font(.system(size: 12.5))
                        .foregroundColor(Color.lmiBlue)
                    Image(systemName: showUnscraped ? "chevron.up" : "chevron.down")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(Color.lmiBlue)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 6)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if showUnscraped {
                grid(shownUnscraped)
            }
        }
        .padding(.top, 4)
        .padding(.bottom, 22)
    }

    // MARK: - 筛选

    private var filterBar: some View {
        HStack(spacing: 8) {
            ForEach(WallFilter.allCases) { f in
                let on = f == filter
                Button {
                    withAnimation(.easeOut(duration: 0.18)) { filter = f }
                } label: {
                    Text(f.label)
                        .font(.system(size: 13, weight: on ? .semibold : .regular))
                        .foregroundColor(on ? .white : Color.lmiMuted)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 7)
                        .background(Capsule().fill(on ? Color.lmiBlue : Color.white))
                        .overlay(
                            Capsule().stroke(Color.lmiLine, lineWidth: on ? 0 : 0.5)
                        )
                }
                .buttonStyle(.plain)
            }
            Spacer(minLength: 8)
            if !cards.isEmpty {
                Text("\(shown.count) 部")
                    .font(.system(size: 12, design: .rounded))
                    .foregroundColor(Color.lmiMuted)
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, 4)
        .padding(.bottom, 14)
    }

    // MARK: - 精选大图

    @ViewBuilder
    private func hero(_ c: VideoCard) -> some View {
        NavigationLink {
            SeriesView(title: c.title ?? "", fallback: c)
        } label: {
            heroBody(c)
        }
        .buttonStyle(CardButtonStyle())
    }

    private func heroBody(_ c: VideoCard) -> some View {
        ZStack(alignment: .bottomLeading) {
            BackdropImage(backdrop: app.api?.artURL(c.backdrop),
                          poster: app.api?.artURL(c.poster),
                          tint: PosterImage.paletteTint(for: c.id))
            LinearGradient(colors: [.black.opacity(0.05), .black.opacity(0.22), .black.opacity(0.80)],
                           startPoint: .top, endPoint: .bottom)

            HStack(alignment: .bottom, spacing: 12) {
                VStack(alignment: .leading, spacing: 7) {
                    HStack(spacing: 6) {
                        Text(c.type == "series" ? "剧集" : "电影")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundColor(.white)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2.5)
                            .background(Capsule().fill(Color.white.opacity(0.22)))
                            .overlay(Capsule().stroke(Color.white.opacity(0.35), lineWidth: 0.5))
                        if let y = c.year {
                            Text("\(y)")
                                .font(.system(size: 11, weight: .medium, design: .rounded))
                                .foregroundColor(.white.opacity(0.8))
                        }
                        if c.type == "series", let n = c.count {
                            Text("共 \(n) 集")
                                .font(.system(size: 11))
                                .foregroundColor(.white.opacity(0.8))
                        }
                    }
                    Text(c.title ?? "")
                        .font(.system(size: 22, weight: .bold))
                        .foregroundColor(.white)
                        .lineLimit(2)
                        .shadow(color: .black.opacity(0.35), radius: 4, y: 1)
                    HStack(spacing: 5) {
                        if let r = c.rating, r > 0 {
                            Image(systemName: "star.fill")
                                .font(.system(size: 10))
                                .foregroundColor(Color(red: 1.0, green: 0.78, blue: 0.25))
                        }
                        Text(heroMeta(c))
                            .foregroundColor(.white.opacity(0.85))
                    }
                    .font(.system(size: 11.5))
                    .lineLimit(1)
                    .shadow(color: .black.opacity(0.3), radius: 3, y: 1)
                }
                Spacer(minLength: 8)

                ZStack {
                    Circle().fill(Color.white.opacity(0.18)).frame(width: 62, height: 62)
                    Circle().fill(Color.white.opacity(0.95)).frame(width: 46, height: 46)
                    Image(systemName: c.type == "series" ? "chevron.right" : "play.fill")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundColor(Color.lmiBlue)
                        .offset(x: c.type == "series" ? 1 : 1.5)
                }
            }
            .padding(16)
        }
        .frame(height: 196)
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .stroke(Color.white.opacity(0.4), lineWidth: 0.8)
        )
        .shadow(color: PosterImage.paletteTint(for: c.id).opacity(0.25), radius: 16, x: 0, y: 8)
    }

    /// 精选图下面那一行：★ 评分 · 类型 · 时长（类型最多两个，太长会被截断得难看）
    private func heroMeta(_ c: VideoCard) -> String {
        var bits: [String] = []
        if let r = c.rating, r > 0 { bits.append(String(format: "%.1f", r)) }
        if let g = c.genres, !g.isEmpty {
            let parts = g.split(whereSeparator: { ",/、| ".contains($0) }).filter { !$0.isEmpty }
            if !parts.isEmpty { bits.append(parts.prefix(2).joined(separator: " / ")) }
        }
        if c.type != "series", let rt = c.runtime, rt > 0 {
            bits.append("\(Int(rt / 60)) 分钟")
        }
        return bits.joined(separator: "  ·  ")
    }

    // MARK: - 海报墙

    private func section(_ title: String, icon: String, _ list: [VideoCard]) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(Color.lmiBlue)
                Text(title)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(Color.lmiText)
                Text("\(list.count)")
                    .font(.system(size: 12, weight: .medium, design: .rounded))
                    .foregroundColor(Color.lmiMuted)
            }
            .padding(.horizontal, 16)
            grid(list)
        }
        .padding(.bottom, 22)
    }

    private func grid(_ list: [VideoCard]) -> some View {
        LazyVGrid(columns: columns, spacing: 18) {
            ForEach(list) { c in
                NavigationLink {
                    SeriesView(title: c.title ?? "", fallback: c)
                } label: {
                    cardView(c)
                }
                .buttonStyle(CardButtonStyle())
            }
        }
        .padding(.horizontal, 14)
    }

    private func cardView(_ c: VideoCard) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            PosterImage(url: app.api?.artURL(c.poster), title: c.title ?? "", tint: PosterImage.paletteTint(for: c.id))
                .aspectRatio(2.0 / 3.0, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(alignment: .topLeading) {
                    if let r = c.rating, r > 0 {
                        HStack(spacing: 3) {
                            Image(systemName: "star.fill")
                                .font(.system(size: 8))
                            Text(String(format: "%.1f", r))
                                .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                        }
                        .foregroundColor(.white)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                        .background(Capsule().fill(Color.black.opacity(0.45)))
                        .overlay(Capsule().stroke(Color.white.opacity(0.2), lineWidth: 0.5))
                        .padding(7)
                    }
                }
                .overlay(alignment: .topTrailing) {
                    if c.type == "series", let n = c.count {
                        Text("\(n) 集")
                            .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                            .foregroundColor(.white)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(Capsule().fill(Color.black.opacity(0.45)))
                            .overlay(Capsule().stroke(Color.white.opacity(0.2), lineWidth: 0.5))
                            .padding(7)
                    }
                }
                .shadow(color: Color.black.opacity(0.10), radius: 8, x: 0, y: 5)

            Text(c.title ?? "")
                .font(.system(size: 12.5, weight: .medium))
                .foregroundColor(Color.lmiText)
                .lineLimit(1)
            Text(subtitle(c))
                .font(.system(size: 11))
                .foregroundColor(Color.lmiMuted)
                .lineLimit(1)
        }
        .opacity(appeared ? 1 : 0)
        .offset(y: appeared ? 0 : 10)
    }

    private func subtitle(_ c: VideoCard) -> String {
        var bits: [String] = []
        if let y = c.year { bits.append("\(y)") }
        if c.type == "series" {
            if let n = c.count { bits.append("\(n) 集") }
        } else if let rt = c.runtime, rt > 0 {
            bits.append("\(Int(rt / 60)) 分钟")
        }
        return bits.joined(separator: " · ")
    }

    // MARK: - 数据

    private func load() async {
        guard let api = app.api else { return }
        loading = true
        do {
            let list = try await api.videos()
            cards = list.cards ?? []
            roots = list.roots ?? []
            error = nil
            scanWatcher.attach(api)
        } catch {
            self.error = error.localizedDescription
        }
        loading = false
        await loadHistory()
    }

    /// 播放记录单独拉：老版本服务端没有这个接口，拉不到就不显示这一栏
    private func loadHistory() async {
        guard let api = app.api else { return }
        if let h = try? await api.playHistory() { history = h }
    }
}

private enum WallFilter: String, CaseIterable, Identifiable {
    case all, movie, series
    var id: String { rawValue }
    var label: String {
        switch self {
        case .all: return "全部"
        case .movie: return "电影"
        case .series: return "剧集"
        }
    }
}

/// 海报：有图显示图；没图或加载失败时，用带片名首字的渐变底，墙面上不会出现一排灰块。
struct PosterImage: View {
    let url: URL?
    let title: String
    var tint: Color = .lmiBlue

    @State private var image: UIImage?

    /// 没海报时的底色，按 id 轮换，避免整墙同一个颜色
    static let palette: [Color] = [
        Color(red: 0.145, green: 0.388, blue: 0.922),
        Color(red: 0.361, green: 0.310, blue: 0.878),
        Color(red: 0.000, green: 0.588, blue: 0.702),
        Color(red: 0.851, green: 0.467, blue: 0.024),
        Color(red: 0.788, green: 0.235, blue: 0.400),
    ]

    static func paletteTint(for id: Int) -> Color {
        palette[abs(id) % palette.count]
    }

    var body: some View {
        GeometryReader { geo in
            ZStack {
                LinearGradient(colors: [tint.opacity(0.88), tint.opacity(0.58)],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
                if let image {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                        .frame(width: geo.size.width, height: geo.size.height)
                        .clipped()
                } else {
                    VStack(spacing: 6) {
                        Text(String(title.prefix(1)))
                            .font(.system(size: 34, weight: .bold, design: .rounded))
                            .foregroundColor(.white.opacity(0.95))
                            .shadow(color: .black.opacity(0.15), radius: 3, y: 1)
                        Image(systemName: "film")
                            .font(.system(size: 13))
                            .foregroundColor(.white.opacity(0.55))
                    }
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
        .task(id: url?.absoluteString) {
            guard let url else { image = nil; return }
            if let hit = ImageCache.shared.cached(url) {
                image = hit
                return
            }
            image = nil
            image = await ImageCache.shared.load(url)
        }
    }
}

/// 精选大图的底：优先背景图；没有背景图就拿海报放大虚化铺满，四周不会露出底色。
struct BackdropImage: View {
    let backdrop: URL?
    let poster: URL?
    var tint: Color = .lmiBlue

    @State private var image: UIImage?
    @State private var blurred = false

    var body: some View {
        GeometryReader { geo in
            ZStack {
                LinearGradient(colors: [tint.opacity(0.9), tint.opacity(0.6)],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
                if let image {
                    let k: CGFloat = blurred ? 1.4 : 1
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                        .frame(width: geo.size.width * k, height: geo.size.height * k)
                        .blur(radius: blurred ? 24 : 0)
                        .frame(width: geo.size.width, height: geo.size.height)
                        .clipped()
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .clipped()
        }
        .task(id: backdrop?.absoluteString) {
            image = nil
            blurred = false
            if let backdrop, let img = await ImageCache.shared.load(backdrop) {
                image = img
                return
            }
            if let poster, let img = await ImageCache.shared.load(poster) {
                image = img
                blurred = true
            }
        }
    }
}

/// 影片详情页（电影和剧集共用）。
///
/// 上半是整幅背景大图的暗色区域：海报、片名、评分、类型压在图上；
/// 往下渐变过渡到浅色信息区：播放按钮、简介、演职人员，剧集再往下是分季的选集列表。
struct SeriesView: View {
    @EnvironmentObject var app: AppState

    let title: String
    /// 进来时点的那张卡片：剧集按片名取详情，电影按 id 取详情
    let fallback: VideoCard

    @State private var detail: SeriesDetail.Item?
    @State private var error: String?
    @State private var note: String?
    @State private var playing: PlayItem?
    @State private var history: [Int: PlayHistory] = [:]
    @State private var showAll = false

    // 详情页工具：刮削 / 编辑资料 / 下载
    @State private var scrapeBusy = false
    @State private var lastScrapeProvider: String?
    @State private var showSidAlert = false
    @State private var sidText = ""
    @State private var scrapeErr: String?
    @State private var showEdit = false
    @State private var showDownload = false

    /// 大图底部压暗用的近黑色，和下方浅色背景之间做一段渐变过渡
    private let ink = Color(red: 0.043, green: 0.055, blue: 0.075)
    private let heroHeight: CGFloat = 400

    private var isMovie: Bool { fallback.type == "movie" || fallback.kind == "movie" }
    private var tint: Color { PosterImage.paletteTint(for: fallback.id) }

    private var episodes: [VideoCard] {
        (detail?.episodes ?? []).sorted {
            ($0.season ?? 1, $0.episode ?? 0) < ($1.season ?? 1, $1.episode ?? 0)
        }
    }

    private var seasons: [SeasonGroup] {
        Dictionary(grouping: episodes) { $0.season ?? 1 }
            .map { SeasonGroup(season: $0.key, eps: $0.value) }
            .sorted { $0.season < $1.season }
    }

    /// 接着看的那一集：播放记录里最近一条没看完的；没有就从第一集开始
    private var resume: (ep: VideoCard, h: PlayHistory)? {
        let open = history.values.filter { $0.finished != true }
            .sorted { ($0.updated ?? 0) > ($1.updated ?? 0) }
        for h in open {
            if let e = episodes.first(where: { $0.id == h.id }) { return (e, h) }
        }
        return nil
    }

    /// 播放按钮指向的那一条：放什么、按钮上写什么
    private var playTarget: (id: Int, title: String, label: String, h: PlayHistory?)? {
        if isMovie {
            let h = history[fallback.id].flatMap { $0.finished == true ? nil : $0 }
            return (fallback.id, detail?.title ?? title, h != nil ? "继续播放" : "播放", h)
        }
        if let r = resume {
            return (r.ep.id, r.ep.title ?? "", "继续播放 · \(episodeLabel(r.ep))", r.h)
        }
        guard let f = episodes.first else { return nil }
        return (f.id, f.title ?? "", "播放 第 1 集", nil)
    }

    var body: some View {
        ZStack(alignment: .top) {
            Color.lmiBg.ignoresSafeArea()
            ScrollView {
                VStack(spacing: 0) {
                    hero
                    LinearGradient(colors: [ink, Color.lmiBg], startPoint: .top, endPoint: .bottom)
                        .frame(height: 30)

                    VStack(spacing: 14) {
                        actions
                        secondaryActions

                        if let note {
                            Text(note)
                                .font(.system(size: 12.5))
                                .foregroundColor(Color.lmiOk)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }

                        if let error {
                            Text(error)
                                .font(.system(size: 12.5))
                                .foregroundColor(Color.lmiBad)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }

                        infoCard
                        if !isMovie { episodeSections }
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 14)
                    .padding(.bottom, 30)
                }
            }
        }
        .ignoresSafeArea(edges: .top)
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.hidden, for: .navigationBar)
        .toolbarColorScheme(.dark, for: .navigationBar)
        .task { await load() }
        .fullScreenCover(item: $playing, onDismiss: { Task { await loadHistory() } }) { item in
            PlayerView(id: item.id, title: item.title)
                .environmentObject(app)
        }
        .sheet(isPresented: $showEdit) {
            VideoMetaEditSheet(id: primaryId,
                               initialTitle: detail?.title ?? title,
                               initialYear: detail?.year,
                               initialOverview: detail?.overview ?? fallback.overview ?? "",
                               initialGenres: detail?.genres ?? fallback.genres ?? "") {
                note = "已保存资料（写入 .nfo）"
                NotificationCenter.default.post(name: .lmiVideosChanged, object: nil)
                await load()
            }
            .environmentObject(app)
        }
        .alert("自动刮削没有匹配到", isPresented: $showSidAlert) {
            TextField("豆瓣链接或 ID", text: $sidText)
            Button("重试") { Task { await runScrape(provider: lastScrapeProvider, sid: sidText) } }
            Button("取消", role: .cancel) {}
        } message: {
            Text(scrapeErr ?? "可以粘贴豆瓣条目链接或 subject id 再试一次。")
        }
        .confirmationDialog("下载原文件", isPresented: $showDownload, titleVisibility: .visible) {
            Button("用浏览器下载") {
                if let u = app.api?.downloadURL(primaryId) {
                    UIApplication.shared.open(u)
                }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("会跳到系统浏览器，文件由 NAS 直接提供（不经过转码）。")
        }
    }

    // MARK: - 顶部大图

    private var hero: some View {
        ZStack(alignment: .bottom) {
            BackdropImage(backdrop: app.api?.artURL(detail?.backdrop ?? fallback.backdrop),
                          poster: app.api?.artURL(detail?.poster ?? fallback.poster),
                          tint: tint)
                .frame(height: heroHeight)
                .overlay(
                    // 顶上压一层让状态栏和返回键看得清，往下渐亮，底部压成纯色好接下面的浅色背景
                    LinearGradient(stops: [
                        .init(color: .black.opacity(0.50), location: 0),
                        .init(color: .black.opacity(0.06), location: 0.24),
                        .init(color: .black.opacity(0.22), location: 0.48),
                        .init(color: ink.opacity(0.86), location: 0.80),
                        .init(color: ink, location: 1),
                    ], startPoint: .top, endPoint: .bottom)
                )

            HStack(alignment: .bottom, spacing: 14) {
                PosterImage(url: app.api?.artURL(detail?.poster ?? fallback.poster), title: title, tint: tint)
                    .frame(width: 104, height: 156)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .shadow(color: .black.opacity(0.4), radius: 14, y: 6)

                VStack(alignment: .leading, spacing: 8) {
                    Text(detail?.title ?? title)
                        .font(.system(size: 22, weight: .bold))
                        .foregroundColor(.white)
                        .lineLimit(2)
                        .shadow(color: .black.opacity(0.35), radius: 6, y: 1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Text(metaLine)
                        .font(.system(size: 12.5))
                        .foregroundColor(.white.opacity(0.74))
                        .lineLimit(2)
                    HStack(spacing: 6) {
                        if let r = detail?.rating ?? fallback.rating, r > 0 {
                            HStack(spacing: 3) {
                                Image(systemName: "star.fill").font(.system(size: 9.5))
                                Text(String(format: "%.1f", r))
                                    .font(.system(size: 12.5, weight: .semibold, design: .rounded))
                            }
                            .foregroundColor(.white)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(Capsule().fill(Color.lmiWarn))
                        }
                        ForEach(genreTags.prefix(3), id: \.self) { g in
                            Text(g)
                                .font(.system(size: 11))
                                .foregroundColor(.white.opacity(0.92))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(Capsule().fill(Color.white.opacity(0.16)))
                        }
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 14)
        }
        .frame(height: heroHeight)
    }

    private var genreTags: [String] {
        (detail?.genres ?? fallback.genres ?? "").split(separator: ",").map { String($0).trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    private var metaLine: String {
        var bits: [String] = []
        if let y = detail?.year ?? fallback.year { bits.append(String(y)) }
        if isMovie {
            if let r = detail?.runtime ?? fallback.runtime, r > 0 { bits.append(Fmt.duration(r)) }
        } else {
            bits.append("共 \(max(episodes.count, detail?.count ?? 0)) 集")
        }
        if let res = Self.resLabel(w: detail?.w ?? fallback.w, h: detail?.h ?? fallback.h) { bits.append(res) }
        var codecs: [String] = []
        if let v = detail?.vcodec, !v.isEmpty { codecs.append(v.uppercased()) }
        if let a = detail?.acodec, !a.isEmpty { codecs.append(a.uppercased()) }
        if !codecs.isEmpty { bits.append(codecs.joined(separator: " / ")) }
        if let s = detail?.size, s > 0 { bits.append(Fmt.bytes(s)) }
        return bits.joined(separator: " · ")
    }

    /// 分辨率的简写：2160 → 4K，1080 → 1080P
    static func resLabel(w: Int?, h: Int?) -> String? {
        guard let h, h > 0 else { return nil }
        if h >= 2000 { return "4K" }
        if h >= 1000 { return "1080P" }
        if h >= 700 { return "720P" }
        return nil
    }

    // MARK: - 播放按钮

    @ViewBuilder
    private var actions: some View {
        if let t = playTarget {
            HStack(spacing: 10) {
                Button {
                    playing = PlayItem(id: t.id, title: t.title)
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "play.fill")
                            .font(.system(size: 15, weight: .semibold))
                        VStack(alignment: .leading, spacing: 1) {
                            Text(t.label)
                                .font(.system(size: 15, weight: .semibold))
                                .lineLimit(1)
                            if let h = t.h, let d = h.duration, d > 0 {
                                Text("上次看到 \(Self.clock(h.position)) / \(Self.clock(d))")
                                    .font(.system(size: 11))
                                    .opacity(0.85)
                                    .lineLimit(1)
                            }
                        }
                        Spacer(minLength: 0)
                    }
                    .foregroundColor(.white)
                    .padding(.horizontal, 18)
                    .frame(maxWidth: .infinity)
                    .frame(height: t.h == nil ? 48 : 54)
                    .background(
                        Capsule().fill(
                            LinearGradient(colors: [Color.lmiBlue, Color(red: 0.360, green: 0.310, blue: 0.880)],
                                           startPoint: .topLeading, endPoint: .bottomTrailing)
                        )
                    )
                    .shadow(color: Color.lmiBlue.opacity(0.30), radius: 12, y: 5)
                    .contentShape(Capsule())
                }
                .buttonStyle(CardButtonStyle())

                if !isMovie, resume != nil {
                    Button {
                        if let f = episodes.first { playing = PlayItem(id: f.id, title: f.title ?? "") }
                    } label: {
                        Image(systemName: "arrow.counterclockwise")
                            .font(.system(size: 16, weight: .medium))
                            .foregroundColor(Color.lmiText)
                            .frame(width: 54, height: 54)
                            .background(Circle().fill(Color.white))
                            .shadow(color: .black.opacity(0.10), radius: 10, y: 4)
                    }
                    .buttonStyle(CardButtonStyle())
                    .accessibilityLabel("从第 1 集开始播放")
                }
            }
        }
    }

    // MARK: - 刮削 / 编辑 / 下载

    /// 单条刮削、编辑资料、下载都作用在这条上：电影是它自己，剧集是第 1 集
    private var primaryId: Int {
        if isMovie { return detail?.id ?? fallback.id }
        return episodes.first?.id ?? detail?.id ?? fallback.id
    }

    private var secondaryActions: some View {
        HStack(spacing: 10) {
            Menu {
                Button("豆瓣") {
                    lastScrapeProvider = "douban"
                    Task { await runScrape(provider: "douban") }
                }
                Button("TMDB") {
                    lastScrapeProvider = "tmdb"
                    Task { await runScrape(provider: "tmdb") }
                }
                Button("MetaTube") {
                    lastScrapeProvider = "metatube"
                    Task { await runScrape(provider: "metatube") }
                }
            } label: {
                toolLabel("刮削", icon: "sparkles", busy: scrapeBusy, chevron: true)
            }
            .disabled(scrapeBusy)

            toolButton("编辑资料", icon: "square.and.pencil") { showEdit = true }
            toolButton("下载", icon: "arrow.down.circle") { showDownload = true }
        }
        .disabled(scrapeBusy)
    }

    private func toolLabel(_ title: String, icon: String, busy: Bool = false,
                           chevron: Bool = false) -> some View {
        HStack(spacing: 6) {
            if busy {
                ProgressView().scaleEffect(0.66).tint(Color.lmiBlue)
            } else {
                Image(systemName: icon).font(.system(size: 13, weight: .medium))
            }
            Text(title).font(.system(size: 13, weight: .medium))
            if chevron {
                Image(systemName: "chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundColor(Color.lmiMuted)
            }
        }
        .foregroundColor(Color.lmiText)
        .frame(maxWidth: .infinity)
        .frame(height: 42)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.white))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
            .stroke(Color.lmiLine, lineWidth: 0.6))
        .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func toolButton(_ title: String, icon: String, busy: Bool = false,
                            action: @escaping () -> Void) -> some View {
        Button(action: action) {
            toolLabel(title, icon: icon, busy: busy)
        }
        .buttonStyle(.plain)
        .disabled(busy)
    }

    @MainActor
    private func runScrape(provider: String? = nil, sid: String? = nil) async {
        guard let api = app.api else { return }
        if let provider, !provider.isEmpty { lastScrapeProvider = provider }
        let prov = provider ?? lastScrapeProvider
        scrapeBusy = true
        defer { scrapeBusy = false }
        do {
            let r = try await api.videoScrape(id: primaryId, sid: sid, provider: prov)
            if r.ok == true {
                error = nil
                scrapeErr = nil
                let srcName: String
                switch r.source ?? "" {
                case "douban": srcName = "豆瓣"
                case "tmdb": srcName = "TMDB"
                case "metatube": srcName = "MetaTube"
                default: srcName = r.source ?? ""
                }
                note = "已刮削（" + (srcName.isEmpty ? "完成" : srcName) + "）：" + (r.title ?? "")
                    + ((r.applied ?? 0) > 1 ? " · 共 \(r.applied ?? 0) 集" : "")
                NotificationCenter.default.post(name: .lmiVideosChanged, object: nil)
                await load()
            } else {
                let msg = r.error ?? "刮削失败"
                scrapeErr = msg
                // 只有豆瓣那条路才值得让用户贴豆瓣链接；TMDB / MetaTube 直接把原因显示出来
                if (sid ?? "").isEmpty && msg.contains("豆瓣链接") {
                    sidText = ""
                    showSidAlert = true
                } else {
                    error = msg
                }
            }
        } catch {
            self.error = error.localizedDescription
        }
    }

    // MARK: - 简介 / 演职人员

    private var infoCard: some View {
        let overview = (detail?.overview ?? fallback.overview ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let director = (detail?.director ?? fallback.director ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let actors = (detail?.actors ?? fallback.actors ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let cast = detail?.cast ?? []
        return VStack(alignment: .leading, spacing: 12) {
            Text("简介")
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(Color.lmiMuted)
                .tracking(1.2)
            Text(overview.isEmpty ? "暂无简介" : overview)
                .font(.system(size: 13.5))
                .foregroundColor(overview.isEmpty ? Color.lmiMuted : Color.lmiText)
                .lineSpacing(4)
                .lineLimit(showAll ? nil : 3)
                .frame(maxWidth: .infinity, alignment: .leading)
            if overview.count > 72 {
                Button(showAll ? "收起" : "展开全文") {
                    withAnimation(.easeInOut(duration: 0.2)) { showAll.toggle() }
                }
                .font(.system(size: 12.5, weight: .medium))
                .foregroundColor(Color.lmiBlue)
            }
            if !cast.isEmpty {
                Divider().overlay(Color.lmiLine)
                Text("演员表")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(Color.lmiMuted)
                    .tracking(1.2)
                castSection(cast)
            }
            if !director.isEmpty || (!actors.isEmpty && cast.isEmpty) {
                Divider().overlay(Color.lmiLine)
            }
            if !director.isEmpty { personRow("导演", director) }
            if cast.isEmpty && !actors.isEmpty { personRow("主演", actors) }

            if !fileRows.isEmpty {
                Divider().overlay(Color.lmiLine)
                Text(isMovie ? "文件信息" : "文件信息 · 第 1 集")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(Color.lmiMuted)
                    .tracking(1.2)
                ForEach(Array(fileRows.enumerated()), id: \.offset) { item in
                    metaRow(item.element.0, item.element.1, mono: item.element.0 == "路径")
                }
            }
        }
        .cardBackground(padding: 16)
    }

    /// 大小 / 分辨率 / 编码 / 路径：和安卓网页详情页的 pills 信息对齐
    private var fileRows: [(String, String)] {
        guard let d = detail else { return [] }
        var rows: [(String, String)] = []
        if let s = d.size, s > 0 { rows.append(("大小", Fmt.bytes(s))) }
        if let w = d.w, let h = d.h, w > 0, h > 0 {
            rows.append(("分辨率", "\(w)×\(h)"))
        }
        var codecs: [String] = []
        if let v = d.vcodec, !v.isEmpty { codecs.append(v.uppercased()) }
        if let a = d.acodec, !a.isEmpty { codecs.append(a.uppercased()) }
        if !codecs.isEmpty { rows.append(("编码", codecs.joined(separator: " / "))) }
        if let p = d.path, !p.isEmpty { rows.append(("路径", p)) }
        return rows
    }

    private func metaRow(_ label: String, _ value: String, mono: Bool = false) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Text(label)
                .font(.system(size: 12.5))
                .foregroundColor(Color.lmiMuted)
                .frame(width: 52, alignment: .leading)
            Text(value)
                .font(.system(size: mono ? 11 : 13, design: mono ? .monospaced : .default))
                .foregroundColor(Color.lmiText)
                .lineLimit(2)
                .truncationMode(.middle)
            Spacer(minLength: 0)
        }
    }

    private func castSection(_ cast: [VideoCast]) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(alignment: .top, spacing: 14) {
                ForEach(cast) { m in castCell(m) }
            }
            .padding(.vertical, 2)
        }
    }

    private func castCell(_ m: VideoCast) -> some View {
        VStack(spacing: 6) {
            ZStack {
                Circle().fill(Color.lmiField)
                if let av = m.avatar, !av.isEmpty, let url = app.api?.artURL(av) {
                    RemoteImage(url: url, contentMode: .fill)
                        .frame(width: 56, height: 56)
                } else {
                    Text(String((m.name ?? "?").prefix(1)))
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundColor(Color.lmiMuted)
                }
            }
            .frame(width: 56, height: 56)
            .clipShape(Circle())
            Text(m.name ?? "")
                .font(.system(size: 11))
                .foregroundColor(Color.lmiText)
                .lineLimit(1)
                .frame(width: 62)
        }
    }

    private func personRow(_ label: String, _ value: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Text(label)
                .font(.system(size: 12.5))
                .foregroundColor(Color.lmiMuted)
                .frame(width: 34, alignment: .leading)
            Text(value.replacingOccurrences(of: ",", with: " / "))
                .font(.system(size: 13))
                .foregroundColor(Color.lmiText)
                .lineLimit(2)
            Spacer(minLength: 0)
        }
    }

    // MARK: - 选集

    @ViewBuilder
    private var episodeSections: some View {
        if seasons.isEmpty {
            Text("这部片还没有可以播放的集")
                .font(.system(size: 13))
                .foregroundColor(Color.lmiMuted)
                .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            ForEach(seasons) { s in
                VStack(spacing: 10) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(seasons.count > 1 ? "第 \(s.season) 季" : "选集")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundColor(Color.lmiText)
                        Spacer()
                        Text("\(s.eps.count) 集")
                            .font(.system(size: 12))
                            .foregroundColor(Color.lmiMuted)
                    }
                    .padding(.horizontal, 2)

                    VStack(spacing: 0) {
                        ForEach(s.eps) { e in
                            episodeRow(e)
                            if e.id != s.eps.last?.id {
                                Divider().overlay(Color.lmiLine).padding(.leading, 138)
                            }
                        }
                    }
                    .cardBackground(padding: 6)
                }
            }
        }
    }

    private func episodeRow(_ e: VideoCard) -> some View {
        let h = history[e.id]
        let name = episodeName(e)
        return Button {
            playing = PlayItem(id: e.id, title: e.title ?? "")
        } label: {
            HStack(spacing: 12) {
                episodeThumb(e, h: h)
                    .frame(width: 116, height: 66)

                VStack(alignment: .leading, spacing: 4) {
                    Text(name.isEmpty ? episodeLabel(e) : name)
                        .font(.system(size: 14, weight: .medium))
                        .foregroundColor(Color.lmiText)
                        .lineLimit(1)
                    Text(Self.epSub(e, h))
                        .font(.system(size: 11.5))
                        .foregroundColor(Color.lmiMuted)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)

                if h?.finished == true {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 18))
                        .foregroundColor(Color.lmiOk)
                } else {
                    Image(systemName: "play.circle.fill")
                        .font(.system(size: 20))
                        .foregroundColor(Color.lmiBlue)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    /// 集的缩略图：有单集背景图就用，没有就用海报；底部一条进度线表示看过多少
    private func episodeThumb(_ e: VideoCard, h: PlayHistory?) -> some View {
        let pct = CGFloat(min(100, max(0, h?.percent ?? 0))) / 100
        return ZStack(alignment: .bottomLeading) {
            if let b = app.api?.artURL(e.backdrop) {
                BackdropImage(backdrop: b, poster: nil, tint: tint)
            } else {
                PosterImage(url: app.api?.artURL(e.poster ?? detail?.poster ?? fallback.poster),
                            title: String(e.episode ?? 0), tint: tint)
            }
            LinearGradient(colors: [.clear, .black.opacity(0.55)], startPoint: .center, endPoint: .bottom)
            Text(episodeLabel(e))
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundColor(.white)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(Capsule().fill(Color.black.opacity(0.45)))
                .padding(6)
        }
        .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        .overlay(alignment: .bottom) {
            if h != nil {
                GeometryReader { g in
                    Rectangle()
                        .fill(h?.finished == true ? Color.lmiOk : Color.lmiBlueSoft)
                        .frame(width: g.size.width * pct, height: 3)
                }
                .frame(height: 3)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
    }

    private static func epSub(_ e: VideoCard, _ h: PlayHistory?) -> String {
        var bits: [String] = []
        if let r = e.runtime, r > 0 { bits.append(Fmt.duration(r)) }
        if let res = resLabel(w: e.w, h: e.h) { bits.append(res) }
        if let h {
            if h.finished == true { bits.append("已看完") }
            else { bits.append("看到 \(clock(h.position))") }
        }
        return bits.joined(separator: " · ")
    }

    private static func clock(_ sec: Double?) -> String {
        let s = Int(max(0, sec ?? 0))
        let h = s / 3600, m = (s % 3600) / 60, x = s % 60
        return (h > 0 ? String(h) + ":" : "") + String(format: h > 0 ? "%02d:%02d" : "%d:%02d", m, x)
    }

    /// 左侧的集号：第一季只写「第 N 集」，多季的写「第 N 季 第 M 集」
    private func episodeLabel(_ e: VideoCard) -> String {
        if let s = e.season, s > 1 {
            return "第 \(s) 季 第 \(e.episode ?? 0) 集"
        }
        return "第 \(e.episode ?? 0) 集"
    }

    /// 集名。服务端没有真正的集名时，标题是拼出来的「剧名 S01E02」，这里把编号和重复的剧名去掉；
    /// 去完什么都不剩，就拿文件名（不含扩展名）兜底。
    private func episodeName(_ e: VideoCard) -> String {
        var t = (e.title ?? "").trimmingCharacters(in: .whitespaces)
        t = t.replacingOccurrences(of: #"(?i)(?<![A-Za-z])S\d{1,2}\s*[.xX-]?\s*E\d{1,3}(?!\d)"#,
                                   with: "", options: .regularExpression)
        t = t.replacingOccurrences(of: #"(?i)(?<![A-Za-z])EP?\s*\d{1,3}(?!\d)"#, with: "", options: .regularExpression)
        t = t.replacingOccurrences(of: #"第\s*\d+\s*[集话]"#, with: "", options: .regularExpression)
        for prefix in [e.series, detail?.title, title] {
            if let p = prefix?.trimmingCharacters(in: .whitespaces), !p.isEmpty,
               t.range(of: p, options: [.caseInsensitive, .anchored]) != nil {
                t = String(t.dropFirst(p.count))
            }
        }
        t = t.trimmingCharacters(in: CharacterSet(charactersIn: " \t-_.·[]【】()（）:："))
        if t.isEmpty, let p = e.path {
            t = ((p as NSString).lastPathComponent as NSString).deletingPathExtension
        }
        return t
    }

    // MARK: - 数据

    private func load() async {
        guard let api = app.api else { return }
        await loadHistory()
        do {
            if isMovie {
                detail = try await api.videoItem(id: fallback.id)
            } else {
                detail = try await api.series(title).item
            }
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }

    /// 播放记录：用来决定「继续播放」指向哪一集，以及给看过的集打标记。读不到就当没有
    private func loadHistory() async {
        guard let api = app.api else { return }
        let list = (try? await api.playHistory()) ?? []
        history = Dictionary(uniqueKeysWithValues: list.map { ($0.id, $0) })
    }
}

private struct SeasonGroup: Identifiable {
    let season: Int
    let eps: [VideoCard]
    var id: Int { season }
}

/// 播放前先问服务端「这条片子我能不能直接吃」。
/// AVPlayer 只认 mp4/mov 容器，且 HEVC 必须是 hvc1 标记，所以 MKV 和 hev1 的片子
/// 需要服务端先换壳（-c copy，几十秒，无损），客户端在这里等进度。
@MainActor
final class PlaySession: ObservableObject {
    enum Stage: Equatable { case probing, converting, playing, failed }

    @Published var stage: Stage = .probing
    @Published var progress: Double = 0
    @Published var note: String = "正在检查片源…"
    @Published var errorText: String = ""
    @Published var player: AVPlayer?

    private var job: Task<Void, Never>?
    private var bag: AnyCancellable?
    private var api: LmiAPI?
    private var mediaId = 0

    func start(id: Int, api: LmiAPI?) {
        guard let api else { return }
        self.api = api
        mediaId = id
        stage = .probing
        progress = 0
        note = "正在检查片源…"
        errorText = ""
        player?.pause()
        player = nil
        job?.cancel()
        job = Task { [weak self] in await self?.prepare(force: nil) }
    }

    /// 换壳后仍解不出来的兜底：让服务端转一份 1080p 的
    func retryAsCompat() {
        job?.cancel()
        stage = .probing
        progress = 0
        errorText = ""
        note = "正在准备转码…"
        job = Task { [weak self] in await self?.prepare(force: "transcode") }
    }

    func stop() {
        job?.cancel()
        job = nil
        bag = nil
        player?.pause()
        player = nil
        try? AVAudioSession.sharedInstance()
            .setActive(false, options: .notifyOthersOnDeactivation)
    }

    private func prepare(force: String?) async {
        guard let api else { return }
        var info: PlayInfo
        do {
            info = try await api.playInfo(mediaId, mode: force)
        } catch {
            return fail(error.localizedDescription)
        }

        var round = 0
        while (info.state ?? "") != "ready" {
            if Task.isCancelled { return }
            if (info.state ?? "") == "failed" {
                return fail(info.message ?? info.error ?? "服务端适配失败")
            }
            stage = .converting
            progress = Double(info.percent ?? 0) / 100.0
            if (info.mode ?? "") == "transcode" {
                note = "正在转 1080p 兼容版，4K 片源约需 20-30 分钟…"
            } else {
                let secs = Int(info.detail?.duration ?? 0)
                note = secs > 0
                    ? "正在适配片源，只有第一次需要（约 \(Int(Double(secs) / 60)) 分钟片子要 30-60 秒）…"
                    : "正在适配片源，只有第一次需要…"
            }
            round += 1
            if round > 1400 { return fail("适配超时，稍后再试") }
            do { try await Task.sleep(nanoseconds: 900_000_000) } catch { return }
            do {
                info = try await api.playInfo(mediaId, mode: force)
            } catch {
                return fail(error.localizedDescription)
            }
        }

        guard let u = api.playURL(info.url) else { return fail("服务器给的地址不对") }
        let item = AVPlayerItem(url: u)
        item.preferredForwardBufferDuration = 3
        let p = AVPlayer(playerItem: item)
        p.automaticallyWaitsToMinimizeStalling = true
        player = p
        stage = .playing
        progress = 1
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
        try? AVAudioSession.sharedInstance().setActive(true)
        p.play()
        watch(item)
    }

    private func watch(_ item: AVPlayerItem) {
        bag = item.publisher(for: \.status)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] st in
                guard st == .failed else { return }
                let raw = item.error?.localizedDescription ?? "未知错误"
                Task { @MainActor in
                    self?.fail("这台设备解不了这条视频：\(raw)")
                }
            }
    }

    private func fail(_ msg: String) {
        guard stage != .failed else { return }
        player?.pause()
        player = nil
        errorText = msg
        stage = .failed
    }
}

struct PlayerView: View {
    @EnvironmentObject var app: AppState
    @Environment(\.dismiss) private var dismiss

    let id: Int
    let title: String

    @StateObject private var vlc = VLCPlayerController()
    @StateObject private var session = PlaySession()
    @State private var useSystem = false      // 内置内核打不开，才退到系统播放器 + 服务端换壳
    @State private var resumeAt: Double = 0   // 续播位置（秒），系统播放器用

    var body: some View {
        Group {
            if useSystem {
                systemPlayer
            } else if let url = app.api?.mediaURL(id) {
                VLCPlayerScreen(
                    url: url,
                    title: title,
                    onClose: { close() },
                    onFallback: { _ in
                        useSystem = true
                        session.start(id: id, api: app.api)
                    },
                    controller: vlc
                )
            } else {
                Color.black.ignoresSafeArea()
            }
        }
        .statusBarHidden(true)
        .task { await playLoop() }
        .onChange(of: session.stage) { st in
            // 兜底的系统播放器：就绪后跳到上次的位置
            guard st == .playing, resumeAt > 1 else { return }
            session.player?.seek(to: CMTime(seconds: resumeAt, preferredTimescale: 600))
            resumeAt = 0
        }
    }

    /// 打开时取上次的播放位置；之后每 10 秒上报一次进度（写进播放记录）
    private func playLoop() async {
        if let h = try? await app.api?.playHistory(), let mine = h.first(where: { $0.id == id }) {
            let pos = mine.position ?? 0
            let dur = mine.duration ?? 0
            // 看完的从头播；离结尾不到 1 分钟的也算看完
            if mine.finished != true, pos > 30, dur > 0, dur - pos > 60 {
                vlc.startAt = pos
                resumeAt = pos
            }
        }
        while !Task.isCancelled {
            try? await Task.sleep(nanoseconds: 10_000_000_000)
            guard !Task.isCancelled else { break }
            await report()
        }
    }

    private func report() async {
        guard let api = app.api else { return }
        let (cur, tot) = currentPlayback()
        guard tot > 0, cur > 3 else { return }
        try? await api.savePlay(id: id, position: cur, duration: tot)
    }

    private func currentPlayback() -> (Double, Double) {
        if useSystem, let p = session.player {
            let tot = p.currentItem?.duration.seconds ?? 0
            return (p.currentTime().seconds ?? 0, tot.isFinite ? tot : 0)
        }
        return (vlc.current, vlc.total)
    }

    private func close() {
        let (cur, tot) = currentPlayback()
        vlc.stop()
        session.stop()
        guard tot > 0, cur > 3, let api = app.api else { dismiss(); return }
        // 先把进度存到 NAS，再关播放器。首页是在播放器关闭的那一刻刷新播放记录的，
        // 顺序反了就会读到旧列表，要手动点刷新才出来。
        Task { @MainActor in
            try? await api.savePlay(id: id, position: cur, duration: tot)
            dismiss()
        }
    }

    // MARK: - 兜底：AVPlayer + 服务端换壳

    private var systemPlayer: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            content

            VStack {
                HStack {
                    Spacer()
                    Button {
                        close()
                    } label: {
                        Text("关闭")
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundColor(.white)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                            .background(Capsule().fill(Color.black.opacity(0.45)))
                    }
                }
                Spacer()
            }
            .padding(.trailing, 14)
            .padding(.top, 10)
        }
        .onDisappear { session.stop() }
    }

    @ViewBuilder
    private var content: some View {
        switch session.stage {
        case .playing:
            if let p = session.player {
                VideoPlayer(player: p)
                    .ignoresSafeArea()
            } else {
                Color.black
            }

        case .probing, .converting:
            VStack(spacing: 16) {
                ZStack {
                    Circle()
                        .stroke(Color.white.opacity(0.14), lineWidth: 4)
                        .frame(width: 76, height: 76)
                    if session.stage == .converting {
                        Circle()
                            .trim(from: 0, to: max(0.02, min(0.99, session.progress)))
                            .stroke(Color.lmiBlue, style: StrokeStyle(lineWidth: 4, lineCap: .round))
                            .frame(width: 76, height: 76)
                            .rotationEffect(.degrees(-90))
                    }
                    if session.stage == .probing {
                        ProgressView().tint(.white)
                    } else {
                        Text("\(Int(session.progress * 100))%")
                            .font(.system(size: 15, weight: .semibold, design: .rounded))
                            .foregroundColor(.white)
                    }
                }
                Text(title)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundColor(.white)
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 30)
                Text(session.note)
                    .font(.system(size: 11.5))
                    .foregroundColor(.white.opacity(0.55))
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 36)
            }

        case .failed:
            VStack(spacing: 13) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 32))
                    .foregroundColor(Color.lmiWarn)
                Text("这台设备播不了这条片子")
                    .font(.system(size: 14.5, weight: .medium))
                    .foregroundColor(.white)
                Text(session.errorText)
                    .font(.system(size: 11.5))
                    .foregroundColor(.white.opacity(0.5))
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 34)
                Button {
                    session.retryAsCompat()
                } label: {
                    Text("转成 1080p 兼容版")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundColor(.white)
                        .padding(.horizontal, 20)
                        .padding(.vertical, 10)
                        .background(Capsule().fill(Color.lmiBlue))
                }
                .padding(.top, 4)
                Text("转码在服务器上进行，4K 片源大约 20-30 分钟，转好后可反复秒开")
                    .font(.system(size: 10.5))
                    .foregroundColor(.white.opacity(0.35))
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 40)
            }
        }
    }
}

// MARK: - 编辑元数据（写回 .nfo，和安卓网页详情页的「编辑元数据」一致）

private struct VideoMetaEditSheet: View {
    let id: Int
    let initialTitle: String
    let initialYear: Int?
    let initialOverview: String
    let initialGenres: String
    var onSaved: () async -> Void

    @EnvironmentObject var app: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var title = ""
    @State private var year = ""
    @State private var overview = ""
    @State private var genres = ""
    @State private var busy = false
    @State private var err: String?
    @State private var filled = false

    var body: some View {
        NavigationStack {
            Form {
                Section("基本信息") {
                    TextField("标题", text: $title)
                    TextField("年份", text: $year)
                        .keyboardType(.numberPad)
                    TextField("类型（逗号分隔）", text: $genres)
                }
                Section("简介") {
                    TextEditor(text: $overview)
                        .frame(minHeight: 150)
                }
                if let err {
                    Section {
                        Text(err)
                            .font(.system(size: 12.5))
                            .foregroundColor(Color.lmiBad)
                    }
                }
                Section {
                    Text("保存后会写入同目录的 .nfo，Jellyfin / Kodi 也能直接读取。")
                        .font(.system(size: 11.5))
                        .foregroundColor(Color.lmiMuted)
                }
            }
            .navigationTitle("编辑资料")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button(busy ? "保存中…" : "保存") { Task { await save() } }
                        .disabled(busy || title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .onAppear {
                guard !filled else { return }
                filled = true
                title = initialTitle
                year = initialYear.map { String($0) } ?? ""
                overview = initialOverview
                genres = initialGenres
            }
        }
    }

    @MainActor private func save() async {
        guard let api = app.api else { return }
        busy = true
        defer { busy = false }
        do {
            _ = try await api.videoNFO(id: id,
                                       title: title.trimmingCharacters(in: .whitespacesAndNewlines),
                                       year: year.trimmingCharacters(in: .whitespacesAndNewlines),
                                       overview: overview.trimmingCharacters(in: .whitespacesAndNewlines),
                                       genres: genres.trimmingCharacters(in: .whitespacesAndNewlines))
            dismiss()
            await onSaved()
        } catch {
            err = (error as? LmiError)?.message ?? error.localizedDescription
        }
    }
}
