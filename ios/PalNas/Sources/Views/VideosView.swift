import SwiftUI
import AVKit
import Combine
import UIKit
import ImageIO

/// Decode at display scale instead of retaining full-size artwork for every tile.
private actor CinemaArtwork {
    static let shared = CinemaArtwork()
    private let cache = NSCache<NSURL, UIImage>()
    private var pending: [URL: Task<UIImage?, Never>] = [:]

    init() {
        cache.totalCostLimit = 72 * 1024 * 1024
        cache.countLimit = 130
    }

    func image(_ url: URL) async -> UIImage? {
        if let hit = cache.object(forKey: url as NSURL) { return hit }
        if let job = pending[url] { return await job.value }
        let job = Task.detached(priority: .utility) { () -> UIImage? in
            var request = URLRequest(url: url)
            request.timeoutInterval = 20
            guard let (data, response) = try? await URLSession.shared.data(for: request),
                  let http = response as? HTTPURLResponse, http.statusCode == 200,
                  let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
            let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                           kCGImageSourceCreateThumbnailWithTransform: true,
                                           kCGImageSourceThumbnailMaxPixelSize: 800,
                                           kCGImageSourceShouldCacheImmediately: true]
            guard let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
            return UIImage(cgImage: cg)
        }
        pending[url] = job
        let image = await job.value
        pending[url] = nil
        if let image, let cg = image.cgImage {
            cache.setObject(image, forKey: url as NSURL, cost: cg.bytesPerRow * cg.height)
        }
        return image
    }
}

extension Notification.Name {
    /// 详情页里刮削 / 手写元数据之后，通知海报墙重新拉一次
    static let palVideosChanged = Notification.Name("palVideosChanged")
}

struct PlayItem: Identifiable {
    let id: Int
    let title: String
}

/// 海报：有图显示图；没图或加载失败时，用带片名首字的渐变底，墙面上不会出现一排灰块。
struct PosterImage: View {
    let url: URL?
    let title: String
    var tint: Color = .palBlue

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
                    VStack(spacing: 9) {
                        Image(systemName: "film").font(.system(size: 16)).opacity(0.65)
                        Text(title).font(.system(size: 15, weight: .bold, design: .rounded))
                            .lineLimit(3).minimumScaleFactor(0.75).multilineTextAlignment(.center)
                    }.foregroundColor(.white).padding(10).shadow(color: .black.opacity(0.25), radius: 4, y: 2)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
        .task(id: url?.absoluteString) {
            guard let url else { image = nil; return }
            image = nil
            let decoded = await CinemaArtwork.shared.image(url)
            if !Task.isCancelled { image = decoded }
        }
    }
}

/// 精选大图的底：优先背景图；没有背景图就拿海报放大虚化铺满，四周不会露出底色。
struct BackdropImage: View {
    let backdrop: URL?
    let poster: URL?
    var tint: Color = .palBlue
    var blursFallback: Bool = true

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
        .task(id: [backdrop, poster]) {
            image = nil
            blurred = false
            if let backdrop, let img = await ImageCache.shared.load(backdrop) {
                guard !Task.isCancelled else { return }
                image = img
                return
            }
            if !Task.isCancelled, let poster, let img = await ImageCache.shared.load(poster) {
                guard !Task.isCancelled else { return }
                image = img
                blurred = blursFallback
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
    @State private var rescanBusy = false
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
            Color.palBg.ignoresSafeArea()
            ScrollView {
                VStack(spacing: 0) {
                    hero
                    LinearGradient(colors: [ink, Color.palBg], startPoint: .top, endPoint: .bottom)
                        .frame(height: 30)

                    VStack(spacing: 14) {
                        actions
                        secondaryActions

                        if let note {
                            Text(note)
                                .font(.system(size: 12.5))
                                .foregroundColor(Color.palOk)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }

                        if let error {
                            Text(error)
                                .font(.system(size: 12.5))
                                .foregroundColor(Color.palBad)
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
                NotificationCenter.default.post(name: .palVideosChanged, object: nil)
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
                            .background(Capsule().fill(Color.palWarn))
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
                            LinearGradient(colors: [Color.palBlue, Color(red: 0.360, green: 0.310, blue: 0.880)],
                                           startPoint: .topLeading, endPoint: .bottomTrailing)
                        )
                    )
                    .shadow(color: Color.palBlue.opacity(0.30), radius: 12, y: 5)
                    .contentShape(Capsule())
                }
                .buttonStyle(CardButtonStyle())

                if !isMovie {
                    Button {
                        Task { await refreshSeries() }
                    } label: {
                        Group {
                            if rescanBusy {
                                ProgressView().tint(Color.palText).scaleEffect(0.8)
                            } else {
                                Image(systemName: "arrow.clockwise")
                                    .font(.system(size: 16, weight: .medium))
                                    .foregroundColor(Color.palText)
                            }
                        }
                        .frame(width: 54, height: 54)
                        .background(Circle().fill(Color.white))
                        .shadow(color: .black.opacity(0.10), radius: 10, y: 4)
                    }
                    .buttonStyle(CardButtonStyle())
                    .disabled(rescanBusy || scrapeBusy)
                    .accessibilityLabel("刷新剧集目录")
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
                ProgressView().scaleEffect(0.66).tint(Color.palBlue)
            } else {
                Image(systemName: icon).font(.system(size: 13, weight: .medium))
            }
            Text(title).font(.system(size: 13, weight: .medium))
            if chevron {
                Image(systemName: "chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundColor(Color.palMuted)
            }
        }
        .foregroundColor(Color.palText)
        .frame(maxWidth: .infinity)
        .frame(height: 42)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.white))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
            .stroke(Color.palLine, lineWidth: 0.6))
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

    /// 重新拉取这部剧所在目录的集数（网盘现场列目录，不走 2 分钟缓存），
    /// 新增的集入库并沿用本剧刮削信息；然后刷新页面的集数和选集列表。
    @MainActor
    private func refreshSeries() async {
        guard let api = app.api, !rescanBusy else { return }
        rescanBusy = true
        error = nil
        defer { rescanBusy = false }
        do {
            let r = try await api.videoRescanSeries(detail?.title ?? fallback.series ?? title)
            if r.ok == true {
                let added = r.added ?? 0
                let removed = r.removed ?? 0
                let total = r.total ?? 0
                if added > 0 {
                    note = "目录已刷新：新增 \(added) 集" + (removed > 0 ? "，移除 \(removed) 集" : "") + "，共 \(total) 集"
                } else if removed > 0 {
                    note = "目录已刷新：移除 \(removed) 集，共 \(total) 集"
                } else {
                    note = "目录已是最新，共 \(total) 集"
                }
                NotificationCenter.default.post(name: .palVideosChanged, object: nil)
                await load()
            } else {
                self.error = r.error ?? "刷新目录失败"
            }
        } catch {
            self.error = error.localizedDescription
        }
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
                NotificationCenter.default.post(name: .palVideosChanged, object: nil)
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
                .foregroundColor(Color.palMuted)
                .tracking(1.2)
            Text(overview.isEmpty ? "暂无简介" : overview)
                .font(.system(size: 13.5))
                .foregroundColor(overview.isEmpty ? Color.palMuted : Color.palText)
                .lineSpacing(4)
                .lineLimit(showAll ? nil : 3)
                .frame(maxWidth: .infinity, alignment: .leading)
            if overview.count > 72 {
                Button(showAll ? "收起" : "展开全文") {
                    withAnimation(.easeInOut(duration: 0.2)) { showAll.toggle() }
                }
                .font(.system(size: 12.5, weight: .medium))
                .foregroundColor(Color.palBlue)
            }
            if !cast.isEmpty {
                Divider().overlay(Color.palLine)
                Text("演员表")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(Color.palMuted)
                    .tracking(1.2)
                castSection(cast)
            }
            if !director.isEmpty || (!actors.isEmpty && cast.isEmpty) {
                Divider().overlay(Color.palLine)
            }
            if !director.isEmpty { personRow("导演", director) }
            if cast.isEmpty && !actors.isEmpty { personRow("主演", actors) }

            if !fileRows.isEmpty {
                Divider().overlay(Color.palLine)
                Text(isMovie ? "文件信息" : "文件信息 · 第 1 集")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(Color.palMuted)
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
        if let p = d.path, !p.isEmpty {
            rows.append(("路径", p.hasPrefix("pan:") ? "百度网盘 " + String(p.dropFirst(4)) : p))
        }
        return rows
    }

    private func metaRow(_ label: String, _ value: String, mono: Bool = false) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Text(label)
                .font(.system(size: 12.5))
                .foregroundColor(Color.palMuted)
                .frame(width: 52, alignment: .leading)
            Text(value)
                .font(.system(size: mono ? 11 : 13, design: mono ? .monospaced : .default))
                .foregroundColor(Color.palText)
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
                Circle().fill(Color.palField)
                if let av = m.avatar, !av.isEmpty, let url = app.api?.artURL(av) {
                    RemoteImage(url: url, contentMode: .fill)
                        .frame(width: 56, height: 56)
                } else {
                    Text(String((m.name ?? "?").prefix(1)))
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundColor(Color.palMuted)
                }
            }
            .frame(width: 56, height: 56)
            .clipShape(Circle())
            Text(m.name ?? "")
                .font(.system(size: 11))
                .foregroundColor(Color.palText)
                .lineLimit(1)
                .frame(width: 62)
        }
    }

    private func personRow(_ label: String, _ value: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Text(label)
                .font(.system(size: 12.5))
                .foregroundColor(Color.palMuted)
                .frame(width: 34, alignment: .leading)
            Text(value.replacingOccurrences(of: ",", with: " / "))
                .font(.system(size: 13))
                .foregroundColor(Color.palText)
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
                .foregroundColor(Color.palMuted)
                .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            ForEach(seasons) { s in
                VStack(spacing: 10) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(seasons.count > 1 ? "第 \(s.season) 季" : "选集")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundColor(Color.palText)
                        Spacer()
                        Text("\(s.eps.count) 集")
                            .font(.system(size: 12))
                            .foregroundColor(Color.palMuted)
                    }
                    .padding(.horizontal, 2)

                    VStack(spacing: 0) {
                        ForEach(s.eps) { e in
                            episodeRow(e)
                            if e.id != s.eps.last?.id {
                                Divider().overlay(Color.palLine).padding(.leading, 138)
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
        let epOverview = (e.ep_overview ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return Button {
            playing = PlayItem(id: e.id, title: e.title ?? "")
        } label: {
            HStack(spacing: 12) {
                episodeThumb(e, h: h)
                    .frame(width: 116, height: 66)

                VStack(alignment: .leading, spacing: 4) {
                    Text(episodeRowTitle(e))
                        .font(.system(size: 14, weight: .medium))
                        .foregroundColor(Color.palText)
                        .lineLimit(1)
                    Text(Self.epSub(e, h))
                        .font(.system(size: 11.5))
                        .foregroundColor(Color.palMuted)
                        .lineLimit(1)
                    if !epOverview.isEmpty {
                        Text(epOverview)
                            .font(.system(size: 11.5))
                            .foregroundColor(Color.palMuted)
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 4)

                if h?.finished == true {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 18))
                        .foregroundColor(Color.palOk)
                } else {
                    Image(systemName: "play.circle.fill")
                        .font(.system(size: 20))
                        .foregroundColor(Color.palBlue)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    /// 集的缩略图：优先 TMDB 单集剧照，没有就回退原来的背景图/海报；底部一条进度线表示看过多少
    private func episodeThumb(_ e: VideoCard, h: PlayHistory?) -> some View {
        let pct = CGFloat(min(100, max(0, h?.percent ?? 0))) / 100
        let fallbackArt = app.api?.artURL(e.backdrop)
            ?? app.api?.artURL(e.poster ?? detail?.poster ?? fallback.poster)
        return ZStack(alignment: .bottomLeading) {
            if let still = app.api?.artURL(e.ep_still) {
                BackdropImage(backdrop: still, poster: fallbackArt, tint: tint, blursFallback: false)
            } else if let b = app.api?.artURL(e.backdrop) {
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
                        .fill(h?.finished == true ? Color.palOk : Color.palBlueSoft)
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

    /// 选集行主标题：标准集数 + 可选的 TMDB 单集名（单集名只是「第 N 集 / Episode N」这类占位就不重复显示）
    private func episodeRowTitle(_ e: VideoCard) -> String {
        let base = episodeLabel(e)
        let name = (e.ep_title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return base }
        let n = e.episode ?? 0
        let compact = name.replacingOccurrences(of: " ", with: "").lowercased()
        let generic: Set<String> = [
            "第\(n)集", "第\(n)话", "episode\(n)", "ep\(n)", "e\(n)", "\(n)"
        ]
        if name == base || compact == base.replacingOccurrences(of: " ", with: "").lowercased()
            || generic.contains(compact) {
            return base
        }
        return "\(base) · \(name)"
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
    private var api: PalAPI?
    private var mediaId = 0
    private var directURL: URL?

    /// directURL 非空时直接用 AVPlayer 播这个地址（通常是本机缓存代理或直链），
    /// 不再问服务端要不要换壳；MP4 这类 AVPlayer 原生能吃的片源走这条路，时间戳由系统内核处理，避免 VLC 长片漂移。
    func start(id: Int, api: PalAPI?, directURL: URL? = nil) {
        self.api = api
        mediaId = id
        self.directURL = directURL
        stage = .probing
        progress = 0
        note = "正在准备播放…"
        errorText = ""
        player?.pause()
        player = nil
        job?.cancel()
        bag = nil
        if let directURL {
            startDirect(url: directURL)
            return
        }
        guard api != nil else { return }
        job = Task { [weak self] in await self?.prepare(force: nil) }
    }

    private func startDirect(url: URL) {
        let item = AVPlayerItem(url: url)
        item.preferredForwardBufferDuration = 4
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

    /// 换壳后仍解不出来的兜底：让服务端转一份 1080p 的
    func retryAsCompat() {
        directURL = nil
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
        stage = .probing
        try? AVAudioSession.sharedInstance()
            .setActive(false, options: .notifyOthersOnDeactivation)
    }

    private func prepare(force: String?) async {
        if force == nil, let directURL {
            startDirect(url: directURL)
            return
        }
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
    @State private var useSystem = false      // MP4 优先系统 AVPlayer；MKV 等仍走 VLC
    @State private var engineDecided = false  // 先看清片源容器再决定内核，避免 VLC 先开一下又切走
    @State private var systemStartedFor: Int? = nil
    @State private var systemDirect = false   // 当前系统播放器是直连 AVPlayer，还是 VLC 失败后的服务端兜底
    @State private var resumeAt: Double = 0   // 续播位置（秒），系统播放器用

    @State private var currentId: Int
    @State private var currentTitle: String
    @State private var episodes: [VideoCard] = []
    @State private var seriesTitle = ""
    /// 当前播放地址：有完整缓存时是本地文件 URL，否则是 NAS 流地址（同时后台开始缓存）
    @State private var playbackURL: URL?

    init(id: Int, title: String) {
        self.id = id
        self.title = title
        _currentId = State(initialValue: id)
        _currentTitle = State(initialValue: title)
    }

    var body: some View {
        ZStack {
            if !engineDecided {
                Color.black.ignoresSafeArea()
            } else if useSystem {
                systemPlayer
            } else if let url = playbackURL {
                VLCPlayerScreen(
                    url: url,
                    title: currentTitle,
                    onClose: { close() },
                    onFallback: { _ in
                        // 内置内核连本机代理流都打不开时，删掉这条缓存，下次重新来；当前先走服务端兜底
                        VideoCacheManager.shared.invalidate(currentId)
                        systemDirect = false
                        systemStartedFor = currentId
                        useSystem = true
                        session.start(id: currentId, api: app.api)
                    },
                    controller: vlc,
                    episodes: episodes,
                    currentEpisodeId: currentId,
                    seriesTitle: seriesTitle,
                    onSelectEpisode: { ep in
                        Task { await switchEpisode(ep) }
                    },
                    onPrevEpisode: {
                        if let ep = neighborEpisode(-1) {
                            Task { await switchEpisode(ep) }
                        }
                    },
                    onNextEpisode: {
                        if let ep = neighborEpisode(1) {
                            Task { await switchEpisode(ep) }
                        }
                    }
                )
            } else {
                Color.black.ignoresSafeArea()
            }
        }
        .statusBarHidden(true)
        .task { await playLoop() }
        .task(id: currentId) { await preparePlaybackURL() }
        .onChange(of: playbackURL) { _ in
            startSystemIfNeeded()
        }
        .onChange(of: session.stage) { st in
            if st == .playing {
                // 系统播放器就绪后跳到上次的位置
                if resumeAt > 1 {
                    session.player?.seek(to: CMTime(seconds: resumeAt, preferredTimescale: 600))
                    resumeAt = 0
                }
            } else if st == .failed, useSystem, systemDirect {
                // 系统 AVPlayer 直接吃不下这条 MP4，退回内置 VLC
                useSystem = false
                systemStartedFor = nil
                systemDirect = false
                session.stop()
            }
        }
    }

    /// 切到有完整缓存的视频就直接打开本地文件；没缓存就走 NAS，同时后台边播边缓存
    @MainActor
    private func preparePlaybackURL() async {
        guard let api = app.api, let remote = api.mediaURL(currentId) else {
            playbackURL = nil
            return
        }
        playbackURL = await VideoCacheManager.shared.playbackURL(for: currentId, remote: remote)
        startSystemIfNeeded()
    }

    /// AVPlayer 对 MP4/MOV 这类标准容器支持最好，并且严格按 PTS 时间戳调度画面；
    /// 实测 4K 长片在 VLCKit 上约 10 分钟会漂 6 秒，所以 MP4 默认交给系统内核。
    private static func prefersSystem(_ ep: VideoCard) -> Bool {
        prefersSystem(path: ep.path, vcodec: ep.vcodec, acodec: ep.acodec)
    }

    private static func prefersSystem(path rawPath: String?, vcodec: String?, acodec: String?) -> Bool {
        let path = (rawPath ?? "").lowercased()
        let ext = (path as NSString).pathExtension
        guard ["mp4", "m4v", "mov"].contains(ext) else { return false }
        let v = (vcodec ?? "").lowercased()
        if !v.isEmpty && !["h264", "hevc", "avc1"].contains(v) { return false }
        let a = (acodec ?? "").lowercased()
        if !a.isEmpty && !["aac", "ac3", "eac3", "alac", "mp3", "opus"].contains(a) { return false }
        return true
    }

    @MainActor
    private func startSystemIfNeeded() {
        guard useSystem, systemStartedFor != currentId, let url = playbackURL else { return }
        systemStartedFor = currentId
        systemDirect = true
        session.start(id: currentId, api: app.api, directURL: url)
    }

    /// 打开时取上次的播放位置 + 剧集列表；之后每 10 秒上报一次进度（写进播放记录）
    private func playLoop() async {
        let pos = await resumeTime(for: id)
        if pos > 0 {
            vlc.startAt = pos
            resumeAt = pos
        }
        await loadEpisodeContext(initialId: id)
        await MainActor.run { engineDecided = true }
        while !Task.isCancelled {
            try? await Task.sleep(nanoseconds: 10_000_000_000)
            guard !Task.isCancelled else { break }
            await report(id: currentId)
        }
    }

    private func resumeTime(for vid: Int) async -> Double {
        guard let h = try? await app.api?.playHistory(),
              let mine = h.first(where: { $0.id == vid }) else { return 0 }
        let pos = mine.position ?? 0
        let dur = mine.duration ?? 0
        // 看完的从头播；离结尾不到 1 分钟的也算看完
        if mine.finished != true, pos > 30, dur > 0, dur - pos > 60 {
            return pos
        }
        return 0
    }

    /// 用当前影片的 series 查剧集详情，拿到整季的选集列表
    private func loadEpisodeContext(initialId: Int) async {
        guard let api = app.api else { return }
        guard let item = try? await api.videoItem(id: initialId) else { return }
        let wantSystem = Self.prefersSystem(path: item.path, vcodec: item.vcodec, acodec: item.acodec)
        await MainActor.run {
            useSystem = wantSystem
            systemStartedFor = nil
            startSystemIfNeeded()
        }
        guard let series = item.series?.trimmingCharacters(in: .whitespacesAndNewlines),
              !series.isEmpty else { return }
        await MainActor.run { seriesTitle = series }
        guard let detail = try? await api.series(series), let list = detail.item?.episodes, !list.isEmpty else { return }
        let sorted = list.sorted { a, b in
            let sa = a.season ?? 1, sb = b.season ?? 1
            if sa != sb { return sa < sb }
            let ea = a.episode ?? Int.max, eb = b.episode ?? Int.max
            if ea != eb { return ea < eb }
            return a.id < b.id
        }
        await MainActor.run { episodes = sorted }
    }

    private func neighborEpisode(_ delta: Int) -> VideoCard? {
        guard let i = episodes.firstIndex(where: { $0.id == currentId }) else { return nil }
        let n = i + delta
        guard n >= 0, n < episodes.count else { return nil }
        return episodes[n]
    }

    @MainActor
    private func switchEpisode(_ ep: VideoCard) async {
        guard ep.id != currentId else { return }
        await report(id: currentId)
        let pos = await resumeTime(for: ep.id)
        vlc.stop()
        session.stop()
        playbackURL = nil        // 先卸掉旧画面，等新一集的缓存/直链地址算好再开
        useSystem = Self.prefersSystem(ep)
        systemStartedFor = nil
        systemDirect = false
        currentId = ep.id
        vlc.startAt = pos
        resumeAt = pos
        let t = (ep.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        currentTitle = t.isEmpty ? seriesTitle : t
    }

    private func report(id vid: Int) async {
        guard let api = app.api else { return }
        let (cur, tot) = currentPlayback()
        guard tot > 0, cur > 3 else { return }
        try? await api.savePlay(id: vid, position: cur, duration: tot)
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
        let vid = currentId
        vlc.stop()
        session.stop()
        guard tot > 0, cur > 3, let api = app.api else { dismiss(); return }
        // 先把进度存到 NAS，再关播放器。首页是在播放器关闭的那一刻刷新播放记录的，
        // 顺序反了就会读到旧列表，要手动点刷新才出来。
        Task { @MainActor in
            try? await api.savePlay(id: vid, position: cur, duration: tot)
            dismiss()
        }
    }

    // MARK: - 兜底：AVPlayer + 服务端换壳

    private var systemPlayer: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            content

            VStack {
                HStack(spacing: 8) {
                    if let prev = neighborEpisode(-1) {
                        Button {
                            Task { await switchEpisode(prev) }
                        } label: {
                            systemPill("上一集")
                        }
                    }
                    if let next = neighborEpisode(1) {
                        Button {
                            Task { await switchEpisode(next) }
                        } label: {
                            systemPill("下一集")
                        }
                    }
                    Spacer()
                    Button {
                        close()
                    } label: {
                        systemPill("关闭")
                    }
                }
                Spacer()
            }
            .padding(.horizontal, 14)
            .padding(.top, 10)
        }
        .onDisappear { session.stop() }
    }

    private func systemPill(_ s: String) -> some View {
        Text(s)
            .font(.system(size: 12.5, weight: .medium))
            .foregroundColor(.white)
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(Capsule().fill(Color.black.opacity(0.45)))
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
                            .stroke(Color.palBlue, style: StrokeStyle(lineWidth: 4, lineCap: .round))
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
                    .foregroundColor(Color.palWarn)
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
                        .background(Capsule().fill(Color.palBlue))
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
                            .foregroundColor(Color.palBad)
                    }
                }
                Section {
                    Text("保存后会写入同目录的 .nfo，Jellyfin / Kodi 也能直接读取。")
                        .font(.system(size: 11.5))
                        .foregroundColor(Color.palMuted)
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
            err = (error as? PalError)?.message ?? error.localizedDescription
        }
    }
}
