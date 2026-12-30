import SwiftUI
import Combine
import CryptoKit

private enum CinemaPalette {
    static let ink = Color(red: 0.042, green: 0.052, blue: 0.084)
    static let panel = Color(red: 0.092, green: 0.112, blue: 0.16)
    static let muted = Color(red: 0.65, green: 0.70, blue: 0.78)
    static let gold = Color(red: 1, green: 0.815, blue: 0.47)
    static let ice = Color(red: 0.49, green: 0.82, blue: 1)
}

private final class CinemaShelf: ObservableObject {
    @Published private(set) var keys = Set<String>()
    private var storageKey: String?
    func attach(_ server: ServerConfig) {
        let scope = "\(server.host.lowercased()):\(server.videoPort)/\(server.user)"
        let key = "cinema.watch.v1." + digest(scope)
        guard storageKey != key else { return }
        storageKey = key
        keys = Set(UserDefaults.standard.stringArray(forKey: key) ?? [])
    }
    private func digest(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }
    func contains(_ card: VideoCard) -> Bool { keys.contains(digest(card.watchKey)) }
    func toggle(_ card: VideoCard) {
        guard let storageKey else { return }
        let key = digest(card.watchKey)
        if !keys.insert(key).inserted { keys.remove(key) }
        UserDefaults.standard.set(Array(keys), forKey: storageKey)
    }
}

struct VideosView: View {
    @EnvironmentObject private var app: AppState
    @Environment(\.horizontalSizeClass) private var sizeClass
    @StateObject private var shelf = CinemaShelf()
    @StateObject private var scanWatcher = ScanWatcher()
    @State private var index = CinemaIndex()
    @State private var results: [VideoCard] = []
    @State private var saved: [VideoCard] = []
    @State private var resume: [String: PlayHistory] = [:]
    @State private var history: [PlayHistory] = []
    @State private var roots: [String] = []
    @State private var source = "local"
    @State private var panDir = ""
    @State private var files = 0
    @State private var bytes: Int64?
    @State private var loading = false
    @State private var loaded = false
    @State private var activeServer: ServerConfig?
    @State private var error: String?
    @State private var historyError: String?
    @State private var loadToken = UUID()
    @State private var historyToken = UUID()
    @State private var playing: PlayItem?
    @State private var destination: VideoCard?
    @State private var showSettings = false
    @State private var showFilters = false
    @State private var confirmClear = false
    @State private var tab = CinemaTab.discover
    @State private var filter = CinemaFilter()
    @State private var query = ""
    @State private var searching = false
    @FocusState private var searchFocus: Bool
    @AppStorage("cinema.columns") private var density = 3
    @AppStorage("cinema.list") private var listMode = false
    @AppStorage("cinema.rotate") private var rotate = true

    private var discover: Bool { tab == .discover && !searching }
    private var continuing: [PlayHistory] {
        resume.values.sorted { ($0.updated ?? 0) > ($1.updated ?? 0) }
    }

    var body: some View {
        NavigationStack {
            wall
                .navigationTitle("影音库").navigationBarTitleDisplayMode(.inline)
                .toolbarBackground(CinemaPalette.ink, for: .navigationBar, .tabBar)
                .toolbarBackground(.visible, for: .navigationBar, .tabBar)
                .toolbarColorScheme(.dark, for: .navigationBar, .tabBar)
                .toolbar { tools }
                .navigationDestination(isPresented: Binding(get: { destination != nil }, set: { if !$0 { destination = nil } })) {
                    if let card = destination {
                        SeriesView(title: card.wallTitle, fallback: card)
                            .toolbar {
                                ToolbarItem(placement: .navigationBarTrailing) {
                                    Button { shelf.toggle(card) } label: {
                                        Image(systemName: shelf.contains(card) ? "bookmark.fill" : "bookmark").foregroundColor(.white)
                                    }.accessibilityLabel(shelf.contains(card) ? "移出想看" : "加入想看")
                                }
                            }
                    }
                }
                .sheet(isPresented: $showSettings, onDismiss: { Task { await load() } }) {
                    VideoSettingsSheet().environmentObject(app)
                }
                .sheet(isPresented: $showFilters) {
                    CinemaFilters(index: index, tab: tab, draft: filter) { value in
                        if tab == .discover { tab = .library }
                        filter = value
                    }
                }
                .fullScreenCover(item: $playing, onDismiss: { Task { await loadHistory() } }) { item in
                    PlayerView(id: item.id, title: item.title).environmentObject(app)
                }
                .confirmationDialog("清空 NAS 上的全部播放记录？", isPresented: $confirmClear, titleVisibility: .visible) {
                    Button("清空记录", role: .destructive) { eraseHistory(nil) }
                    Button("取消", role: .cancel) {}
                }
                .alert("播放记录", isPresented: Binding(get: { historyError != nil }, set: { if !$0 { historyError = nil } })) {
                    Button("好", role: .cancel) {}
                } message: { Text(historyError ?? "") }
                .onReceive(NotificationCenter.default.publisher(for: .palVideosChanged)) { _ in Task { await load() } }
                .task(id: app.server) {
                    guard let server = app.server else { return }
                    if activeServer != server {
                        activeServer = server
                        loadToken = UUID(); historyToken = UUID(); scanWatcher.stop()
                        index = CinemaIndex(); saved = []; results = []; history = []; resume = [:]
                        roots = []; source = "local"; panDir = ""
                        loaded = false; error = nil; open(.discover)
                    }
                    shelf.attach(server)
                    scanWatcher.onFinished = { Task { await load() } }
                    if !loaded { await load() } else { await loadHistory() }
                }
                .onChange(of: shelf.keys) { _ in rebuildSaved() }
                .onChange(of: tab) { _ in updateResults() }
                .onChange(of: filter) { _ in updateResults() }
                .onChange(of: query) { _ in updateResults() }
        }
    }

    @ToolbarContentBuilder private var tools: some ToolbarContent {
        ToolbarItem(placement: .navigationBarLeading) {
            Button {
                searching.toggle(); query = ""; searchFocus = searching
            } label: { Image(systemName: searching ? "xmark" : "magnifyingglass").foregroundColor(.white) }
            .accessibilityLabel(searching ? "关闭搜索" : "搜索影音库")
        }
        ToolbarItemGroup(placement: .navigationBarTrailing) {
            Menu {
                Button { showSettings = true } label: { Label("影音设置与刮削", systemImage: "gearshape") }
                Button { Task { await load() } } label: { Label("刷新影库", systemImage: "arrow.clockwise") }
                Button { Task { await rescan(full: false) } } label: { Label("扫描媒体目录", systemImage: "arrow.triangle.2.circlepath") }
                Button { pickRandom() } label: { Label("随机选一部", systemImage: "shuffle") }
                    .disabled(discover ? index.cards.isEmpty : results.isEmpty)
                Toggle("顶部自动轮播", isOn: $rotate)
                Divider()
                Button { open(.library, state: .untagged) } label: { Label("未刮削 · \(index.pending)", systemImage: "wand.and.stars") }
                Button { open(.library, state: .noPoster) } label: { Label("缺少海报", systemImage: "photo") }
                if !history.isEmpty {
                    Button("清空播放记录", role: .destructive) { confirmClear = true }
                }
            } label: { Image(systemName: "ellipsis.circle").foregroundColor(.white) }.accessibilityLabel("影音库菜单")
        }
    }

    private var wall: some View {
        ScrollViewReader { scroll in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 19) {
                    tabs.id("cinema-top")
                    if searching { searchField }
                    scanBanner
                    if let error {
                        Button { Task { await load() } } label: {
                            Label(error + " · 点击重试", systemImage: "arrow.clockwise").font(.footnote)
                                .foregroundColor(CinemaPalette.gold).padding(.horizontal, 16)
                        }
                    }
                    if index.cards.isEmpty {
                        if loading || (!loaded && error == nil) { skeleton }
                        else if error == nil { emptyLibrary }
                    } else if discover {
                        discovery
                    } else {
                        catalog
                    }
                }.padding(.top, 5).padding(.bottom, 30)
            }
            .background(CinemaPalette.ink.ignoresSafeArea())
            .foregroundColor(.white)
            .scrollDismissesKeyboard(.immediately)
            .refreshable { await load() }
            .onChange(of: tab) { _ in scroll.scrollTo("cinema-top", anchor: .top) }
            .onChange(of: searching) { _ in scroll.scrollTo("cinema-top", anchor: .top) }
            .onChange(of: filter) { _ in scroll.scrollTo("cinema-top", anchor: .top) }
        }
    }

    private var tabs: some View {
        HStack(spacing: 3) {
            ForEach(CinemaTab.allCases, id: \.self) { section in
                let on = tab == section
                Button { open(section) } label: {
                    VStack(spacing: 7) {
                        Text(section.rawValue).font(.system(size: on ? 16 : 14.5, weight: on ? .bold : .medium))
                            .lineLimit(1).minimumScaleFactor(0.72)
                            .foregroundColor(on ? .white : CinemaPalette.muted)
                        Capsule().fill(on ? CinemaPalette.ice : Color.clear).frame(width: 18, height: 3)
                    }.frame(maxWidth: .infinity, minHeight: 42).contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityAddTraits(on ? .isSelected : [])
            }
        }.padding(.horizontal, 8)
    }

    private var searchField: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass").foregroundColor(CinemaPalette.muted)
            TextField("片名、演员、导演、类型或年份", text: $query)
                .focused($searchFocus).autocorrectionDisabled().submitLabel(.search)
            if !query.isEmpty {
                Button { query = "" } label: { Image(systemName: "xmark.circle.fill") }.accessibilityLabel("清除关键词")
            }
        }.padding(13).background(CinemaPalette.panel, in: RoundedRectangle(cornerRadius: 14))
            .environment(\.colorScheme, .dark).padding(.horizontal, 16).onAppear { searchFocus = true }
    }

    @ViewBuilder private var scanBanner: some View {
        if let scan = scanWatcher.scan, scan.running == true {
            Button { showSettings = true } label: {
                HStack {
                    ProgressView().tint(CinemaPalette.ice)
                    VStack(alignment: .leading) {
                        if scan.phase == "list" {
                            Text("读取网盘目录 · 发现 \(scan.found ?? 0) 个视频")
                            Text("已列出 \(scan.listed ?? 0) 个目录"
                                 + (scan.current?.isEmpty == false ? " · \(scan.current!)" : ""))
                                .lineLimit(1).foregroundColor(CinemaPalette.muted)
                        } else {
                            Text("扫描中 · \(scan.done ?? 0) / \(scan.total ?? 0)")
                            Text(scan.current ?? "读取媒体目录").lineLimit(1).foregroundColor(CinemaPalette.muted)
                        }
                    }
                    Spacer(); Image(systemName: "chevron.right")
                }.font(.caption).padding(12).background(CinemaPalette.panel, in: RoundedRectangle(cornerRadius: 12))
            }.buttonStyle(.plain).padding(.horizontal, 16)
        }
    }

    private var skeleton: some View {
        VStack(spacing: 18) {
            RoundedRectangle(cornerRadius: 22).fill(CinemaPalette.panel).frame(height: 280)
                .overlay { ProgressView("正在读取影音库").tint(.white).environment(\.colorScheme, .dark) }
            HStack(spacing: 12) {
                ForEach(0..<3) { _ in RoundedRectangle(cornerRadius: 12).fill(CinemaPalette.panel).aspectRatio(2/3, contentMode: .fit) }
            }
        }.padding(.horizontal, 16)
    }

    private var emptyLibrary: some View {
        let pan = source == "pan"
        let empty = pan ? panDir.isEmpty : roots.isEmpty
        let title = pan
            ? (panDir.isEmpty ? "还没有选择百度网盘刮削目录" : "百度网盘目录还没有扫描到影片")
            : (roots.isEmpty ? "还没有设置媒体目录" : "暂时没有扫描到影片")
        let action = pan ? (panDir.isEmpty ? "选择网盘目录" : "扫描网盘目录") : (roots.isEmpty ? "添加媒体目录" : "扫描媒体目录")
        return VStack(spacing: 16) {
            Image(systemName: pan ? "icloud.and.arrow.down" : "film.stack").font(.largeTitle).foregroundColor(CinemaPalette.ice)
            Text(title)
            if empty {
                Button(action) { showSettings = true }.buttonStyle(.borderedProminent)
            } else {
                HStack(spacing: 10) {
                    Button("扫描新增") { Task { await rescan(full: false) } }.buttonStyle(.borderedProminent)
                    Button(action) { showSettings = true }.buttonStyle(.bordered)
                }
            }
        }.frame(maxWidth: .infinity).padding(.vertical, 60)
    }

    /// 触发当前影片源扫描（本地媒体目录或百度网盘目录），扫完自动重读片库
    @MainActor private func rescan(full: Bool) async {
        guard let api = app.api else { return }
        do {
            let d = try await api.videoScanStart(full: full)
            scanWatcher.scan = d.scan
            scanWatcher.onFinished = { Task { await load() } }
            scanWatcher.attach(api)
        } catch {
            self.error = "扫描失败：\(error.localizedDescription)"
        }
    }

    @ViewBuilder private var discovery: some View {
        CinemaSpotlight(cards: index.featured, resume: resume, shelf: shelf,
                        enabled: rotate && destination == nil && playing == nil && !showSettings && !showFilters,
                        details: { destination = $0 }, play: { play($0) })
            .padding(.horizontal, 15)
        if !continuing.isEmpty { historyStrip }
        if !index.recent.isEmpty { row("最近入库", index.recent) { open(.library) } }
    }

    private func row(_ title: String, _ cards: [VideoCard], ranked: Bool = false, more: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(title).font(.title3.bold()).accessibilityAddTraits(.isHeader)
                Spacer()
                Button(action: more) {
                    HStack(spacing: 4) { Text("全部"); Image(systemName: "chevron.right").font(.caption2) }
                        .font(.subheadline).foregroundColor(CinemaPalette.muted).frame(minHeight: 32)
                }
            }.padding(.horizontal, 16)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 13) {
                    ForEach(Array(cards.enumerated()), id: \.element.id) { offset, card in
                        tile(card, rank: ranked ? offset + 1 : nil).frame(width: sizeClass == .regular ? 158 : 118)
                    }
                }.padding(.horizontal, 16)
            }
        }
    }

    private var historyStrip: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("继续观看").font(.title3.bold())
                .accessibilityAddTraits(.isHeader).padding(.horizontal, 16)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 12) {
                    ForEach(continuing) { record in
                        Button { playing = PlayItem(id: record.id, title: record.title ?? "") } label: {
                            VStack(alignment: .leading, spacing: 7) {
                                PosterImage(url: app.api?.artURL(record.backdrop ?? record.poster), title: record.title ?? "", tint: PosterImage.paletteTint(for: record.id))
                                    .frame(width: 172, height: 97)
                                    .overlay(LinearGradient(colors: [.clear, .black.opacity(0.8)], startPoint: .center, endPoint: .bottom))
                                    .overlay(alignment: .bottomLeading) {
                                        Label(record.finished == true ? "已看完" : "看到 " + clock(record.position), systemImage: "play.fill")
                                            .font(.caption2.bold()).padding(10)
                                    }
                                    .overlay(alignment: .bottom) { CinemaProgress(record: record) }
                                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                                Text(record.title ?? "").font(.subheadline.weight(.medium)).lineLimit(1)
                                Text(Fmt.date(record.updated)).font(.caption2).foregroundColor(CinemaPalette.muted)
                            }.frame(width: 172, alignment: .leading)
                        }.buttonStyle(CardButtonStyle())
                    }
                }.padding(.horizontal, 16)
            }
        }
    }

    private func clock(_ value: Double?) -> String {
        let t = max(0, Int(value ?? 0))
        return t >= 3600 ? String(format: "%d:%02d:%02d", t/3600, t/60%60, t%60) : String(format: "%02d:%02d", t/60, t%60)
    }

    @ViewBuilder private var catalog: some View {
        HStack(spacing: 12) {
            Text("\(results.count) 部").font(.headline)
            Spacer()
            Button { showFilters = true } label: {
                Image(systemName: "slider.horizontal.3").font(.subheadline)
                    .foregroundColor(filter.active ? CinemaPalette.gold : CinemaPalette.ice)
                    .frame(width: 36, height: 36)
            }.accessibilityLabel("筛选")
            Menu {
                Picker("排序", selection: $filter.sort) {
                    ForEach(CinemaSort.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
            } label: { Label(filter.sort.rawValue, systemImage: "arrow.up.arrow.down").font(.footnote).foregroundColor(CinemaPalette.ice) }
            Menu {
                Button("详细列表") { listMode = true }
                ForEach(2...4, id: \.self) { n in
                    Button("海报 · \(n) 列") { listMode = false; density = n }
                }
            } label: { Image(systemName: listMode ? "list.bullet" : "square.grid.2x2").frame(width: 36, height: 36) }
                .foregroundColor(.white).accessibilityLabel("切换海报布局")
        }.padding(.horizontal, 16)
        let categories = index.categories(tab: tab, savedKeys: Set(saved.map(\.watchKey)))
        if !categories.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    categoryChip("全部", on: filter.genre.isEmpty) { filter.genre = "" }
                    ForEach(categories, id: \.self) { name in
                        categoryChip(name, on: filter.genre == name) {
                            filter.genre = filter.genre == name ? "" : name
                        }
                    }
                }.padding(.horizontal, 16)
            }
        }
        if !filter.labels.isEmpty {
            Button { filter = CinemaFilter() } label: {
                HStack { Text(filter.labels.joined(separator: " · ")); Image(systemName: "xmark.circle.fill") }
                    .font(.footnote).foregroundColor(CinemaPalette.gold)
            }.padding(.horizontal, 16)
        }
        if results.isEmpty {
            VStack(spacing: 12) {
                Image(systemName: tab == .saved ? "bookmark" : "magnifyingglass").font(.largeTitle)
                Text(tab == .saved && saved.isEmpty ? "长按海报或点书签，加入本机想看片单" : "没有符合条件的影片")
                    .font(.subheadline).multilineTextAlignment(.center)
                Button("查看全部影片") { open(.library) }.foregroundColor(CinemaPalette.ice)
            }.foregroundColor(CinemaPalette.muted).frame(maxWidth: .infinity).padding(.vertical, 58)
        } else {
            let count = max(2, min(density, 4))
            let columns = Array(repeating: GridItem(.flexible(), spacing: 11, alignment: .top), count: listMode ? 1 : count)
            LazyVGrid(columns: columns, spacing: listMode ? 12 : 19) {
                ForEach(results) { card in tile(card, detailed: listMode) }
            }.padding(.horizontal, 15)
        }
    }

    private func categoryChip(_ title: String, on: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 13, weight: on ? .bold : .medium))
                .foregroundColor(on ? CinemaPalette.ink : Color.white.opacity(0.86))
                .padding(.horizontal, 13).frame(height: 32)
                .background(on ? CinemaPalette.ice : CinemaPalette.panel, in: Capsule())
                .overlay(Capsule().stroke(.white.opacity(on ? 0 : 0.10), lineWidth: 0.6))
        }.buttonStyle(.plain)
            .accessibilityAddTraits(on ? .isSelected : [])
    }

    private func tile(_ card: VideoCard, rank: Int? = nil, detailed: Bool = false) -> some View {
        let marked = shelf.contains(card)
        let record = resume[card.watchKey]
        return Button { destination = card } label: {
            CinemaTile(card: card, rank: rank, detailed: detailed, marked: marked, record: record)
        }.buttonStyle(CardButtonStyle())
            .contextMenu {
                Button { play(card) } label: { Label(playLabel(card, record), systemImage: "play.fill") }
                Button { shelf.toggle(card) } label: { Label(marked ? "移出想看" : "加入想看", systemImage: marked ? "bookmark.slash" : "bookmark") }
                Button { destination = card } label: { Label("影片详情与刮削", systemImage: "info.circle") }
                if let genre = card.tags.first {
                    Button { open(.library, genre: genre) } label: { Label("更多\(genre)作品", systemImage: "rectangle.stack") }
                }
            }
    }

    private func open(_ section: CinemaTab, genre: String = "", sort: CinemaSort = .recent, state: CinemaState = .any) {
        query = ""; searching = false; searchFocus = false
        tab = section
        filter = CinemaFilter(genre: genre, state: state, sort: sort)
    }
    private func play(_ card: VideoCard) {
        if let record = resume[card.watchKey] {
            playing = PlayItem(id: record.id, title: record.title ?? card.wallTitle)
        } else if card.isShow { destination = card }
        else { playing = PlayItem(id: card.id, title: card.wallTitle) }
    }
    private func pickRandom() { destination = (discover ? index.cards : results).randomElement() }
    private func updateResults() {
        results = index.results(tab: tab, query: query, filter: filter, saved: Set(saved.map(\.watchKey)), progress: resume)
    }
    private func rebuildSaved() {
        saved = index.cards.filter { shelf.contains($0) }
        updateResults()
    }
    @MainActor private func load() async {
        guard let api = app.api else { return }
        let token = UUID(); loadToken = token; loading = true
        defer { if loadToken == token { loading = false } }
        do {
            let list = try await api.videos()
            guard list.ok != false, let cards = list.cards else { throw PalError("影音库数据不完整") }
            let built = await Task.detached(priority: .userInitiated) { CinemaIndex(cards) }.value
            guard token == loadToken, app.server == api.server, !Task.isCancelled else { return }
            index = built; files = list.files ?? 0; bytes = list.bytes; roots = list.roots ?? []
            source = list.source == "pan" ? "pan" : "local"
            panDir = list.pan_dir ?? ""
            loaded = true; error = nil; scanWatcher.attach(api)
            resume = index.resumeIndex(history); rebuildSaved()
            await loadHistory()
        } catch {
            if loadToken == token && !Task.isCancelled { self.error = error.localizedDescription }
        }
    }
    @MainActor private func loadHistory() async {
        guard let api = app.api else { return }
        let token = UUID(); historyToken = token
        if let entries = try? await api.playHistory(), token == historyToken, app.server == api.server {
            history = entries; resume = index.resumeIndex(entries); updateResults()
        }
    }
    private func eraseHistory(_ id: Int?) {
        guard let api = app.api else { return }
        Task { @MainActor in
            do {
                if let id { try await api.removePlayHistory(id: id) } else { try await api.clearPlayHistory() }
                historyToken = UUID()
                if let id { history.removeAll { $0.id == id } } else { history = [] }
                resume = index.resumeIndex(history); updateResults()
            } catch { historyError = error.localizedDescription }
        }
    }
}

private func playLabel(_ card: VideoCard, _ record: PlayHistory?) -> String {
    record != nil ? "继续播放" : (card.isShow ? "选集" : "播放")
}

private struct CinemaProgress: View {
    let record: PlayHistory
    var body: some View {
        GeometryReader { geo in
            let fraction = record.finished == true ? 1.0 : min(1, max(0, Double(record.percent ?? 0) / 100))
            Rectangle().fill(.white.opacity(0.25)).overlay(alignment: .leading) {
                Rectangle().fill(CinemaPalette.ice).frame(width: geo.size.width * CGFloat(fraction))
            }
        }.frame(height: 3)
    }
}

private struct CinemaTile: View {
    @EnvironmentObject var app: AppState
    let card: VideoCard
    let rank: Int?
    let detailed: Bool
    let marked: Bool
    let record: PlayHistory?
    private var meta: String { [card.yearLabel, card.formatLabel].compactMap { $0 }.joined(separator: " · ") }
    var body: some View {
        if detailed {
            HStack(alignment: .center, spacing: 14) {
                poster.frame(width: 91)
                VStack(alignment: .leading, spacing: 7) {
                    Text(card.wallTitle).font(.headline).lineLimit(2)
                    Text(meta).font(.caption).foregroundColor(CinemaPalette.ice)
                    if !card.tags.isEmpty { Text(card.tags.joined(separator: " / ")).font(.caption).lineLimit(1) }
                    Text(card.overview?.isEmpty == false ? (card.overview ?? "") : "暂无简介")
                        .font(.caption).foregroundColor(CinemaPalette.muted).lineLimit(3)
                }
                Spacer(minLength: 0)
            }.padding(10).background(CinemaPalette.panel, in: RoundedRectangle(cornerRadius: 17))
        } else {
            VStack(alignment: .leading, spacing: 6) {
                poster
                Text(card.wallTitle).font(.system(size: 13.5, weight: .semibold)).lineLimit(1)
                Text(meta).font(.system(size: 11.5)).foregroundColor(CinemaPalette.muted).lineLimit(1).minimumScaleFactor(0.8)
            }.contentShape(Rectangle())
        }
    }
    private var poster: some View {
        PosterImage(url: app.api?.artURL(card.posterPath ?? card.scenePath), title: card.wallTitle, tint: PosterImage.paletteTint(for: card.id))
            .aspectRatio(2.0/3.0, contentMode: .fit)
            .overlay(LinearGradient(colors: [.black.opacity(0.25), .clear, .clear, .black.opacity(0.45)], startPoint: .top, endPoint: .bottom))
            .overlay(alignment: .topLeading) {
                if let score = card.scoreLabel {
                    HStack(spacing: 3) { Image(systemName: "star.fill").font(.system(size: 8)); Text(score) }
                        .font(.system(size: 11, weight: .bold, design: .rounded)).foregroundColor(CinemaPalette.gold)
                        .padding(.horizontal, 6).padding(.vertical, 4).background(.black.opacity(0.68), in: Capsule()).padding(6)
                }
            }
            .overlay(alignment: .topTrailing) {
                if marked { Image(systemName: "bookmark.fill").foregroundColor(CinemaPalette.ice).shadow(radius: 3).padding(7) }
            }
            .overlay(alignment: .bottomLeading) {
                if let rank {
                    Text(String(format: "%02d", rank)).italic().font(.system(size: 33, weight: .black, design: .rounded))
                        .foregroundColor(rank <= 3 ? CinemaPalette.gold : .white).shadow(radius: 3).padding(7)
                } else if let label = badge {
                    Text(label).font(.system(size: 10, weight: .bold)).lineLimit(1).minimumScaleFactor(0.72)
                        .padding(.horizontal, 5).padding(.vertical, 3).background(.black.opacity(0.58), in: RoundedRectangle(cornerRadius: 5)).padding(7)
                }
            }
            .overlay(alignment: .bottom) { if let record { CinemaProgress(record: record) } }
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(.white.opacity(0.12), lineWidth: 0.6))
            .shadow(color: .black.opacity(0.22), radius: 5, y: 3)
    }
    private var badge: String? {
        if !card.isScraped { return "待刮削" }
        if card.isShow { return card.formatLabel }
        return card.quality
    }
}

private struct CinemaSpotlight: View {
    @EnvironmentObject var app: AppState
    @Environment(\.scenePhase) private var scene
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.horizontalSizeClass) private var sizeClass
    let cards: [VideoCard]
    let resume: [String: PlayHistory]
    @ObservedObject var shelf: CinemaShelf
    let enabled: Bool
    let details: (VideoCard) -> Void
    let play: (VideoCard) -> Void
    @State private var page = 0
    @GestureState private var dragging = false
    private var canRotate: Bool { enabled && scene == .active && !reduceMotion && !voiceOver && !dragging && cards.count > 1 }
    var body: some View {
        VStack(spacing: 11) {
            TabView(selection: $page) {
                ForEach(Array(cards.enumerated()), id: \.element.id) { i, card in
                    slide(card).tag(i)
                }
            }.tabViewStyle(.page(indexDisplayMode: .never))
                .frame(height: sizeClass == .regular ? 365 : 296)
                .clipShape(RoundedRectangle(cornerRadius: 23, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 23, style: .continuous).stroke(.white.opacity(0.14), lineWidth: 0.8))
                .shadow(color: .black.opacity(0.28), radius: 12, y: 7)
                .simultaneousGesture(DragGesture(minimumDistance: 8).updating($dragging) { _, state, _ in state = true })
            if cards.count > 1 {
                HStack(spacing: 5) {
                    ForEach(cards.indices, id: \.self) { i in
                        Capsule().fill(i == page ? Color.white : .white.opacity(0.24)).frame(width: i == page ? 22 : 5, height: 4)
                    }
                }.accessibilityHidden(true)
            }
        }
        .onChange(of: cards.map(\.id)) { _ in page = 0 }
        .task(id: canRotate ? page : -1) {
            guard canRotate else { return }
            do { try await Task.sleep(nanoseconds: 7_000_000_000) } catch { return }
            guard !Task.isCancelled, canRotate else { return }
            withAnimation(.easeInOut(duration: 0.45)) { page = (page + 1) % cards.count }
        }
    }
    private func slide(_ card: VideoCard) -> some View {
        let marked = shelf.contains(card)
        let meta = [card.yearLabel, card.isShow ? "剧集" : card.quality, card.tags.prefix(2).joined(separator: " / "), card.formatLabel]
            .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "  ·  ")
        return ZStack(alignment: .bottomLeading) {
            BackdropImage(backdrop: app.api?.artURL(card.scenePath), poster: app.api?.artURL(card.posterPath), tint: PosterImage.paletteTint(for: card.id))
            LinearGradient(colors: [Color.black.opacity(0.15), .clear, Color.black.opacity(0.7), CinemaPalette.ink], startPoint: .top, endPoint: .bottom)
            LinearGradient(colors: [CinemaPalette.ink.opacity(0.52), .clear], startPoint: .leading, endPoint: .trailing)
            Button { details(card) } label: { Color.clear.contentShape(Rectangle()) }.accessibilityLabel("查看\(card.wallTitle)详情")
            VStack(alignment: .leading, spacing: 9) {
                HStack {
                    Label("最新上映", systemImage: "clock").font(.caption.bold()).foregroundColor(CinemaPalette.gold)
                        .padding(.horizontal, 10).padding(.vertical, 6).background(.black.opacity(0.45), in: Capsule())
                    Spacer()
                    if let rating = card.scoreLabel {
                        Label(rating, systemImage: "star.fill").font(.subheadline.bold()).foregroundColor(CinemaPalette.gold).shadow(radius: 3)
                    }
                }.allowsHitTesting(false)
                Spacer()
                HStack(alignment: .bottom, spacing: 12) {
                    if card.scenePath == nil, let poster = card.posterPath {
                        PosterImage(url: app.api?.artURL(poster), title: card.wallTitle).frame(width: 78, height: 117)
                            .clipShape(RoundedRectangle(cornerRadius: 10)).shadow(radius: 5)
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        Text(card.wallTitle).font(.system(size: 26, weight: .bold)).lineLimit(2).minimumScaleFactor(0.76)
                        Text(meta).font(.caption.weight(.medium)).lineLimit(1).minimumScaleFactor(0.78)
                        if let synopsis = card.overview, !synopsis.isEmpty {
                            Text(synopsis).font(.system(size: 12.5)).lineSpacing(3).lineLimit(2).foregroundColor(.white.opacity(0.78))
                        }
                    }.shadow(color: .black.opacity(0.4), radius: 3)
                }.allowsHitTesting(false)
                HStack(spacing: 10) {
                    Button { play(card) } label: {
                        Label(playLabel(card, resume[card.watchKey]), systemImage: "play.fill")
                            .padding(.horizontal, 18).frame(height: 40).foregroundColor(CinemaPalette.ink).background(Color.white, in: Capsule())
                    }
                    Button { shelf.toggle(card) } label: {
                        Label(marked ? "已想看" : "想看", systemImage: marked ? "bookmark.fill" : "plus")
                            .padding(.horizontal, 14).frame(height: 40).background(.white.opacity(0.16), in: Capsule())
                    }
                    Spacer(minLength: 0)
                    Button { details(card) } label: { Image(systemName: "info.circle").font(.title2).frame(width: 40, height: 44) }.accessibilityLabel("详情")
                }.font(.subheadline.bold()).buttonStyle(.plain).padding(.top, 3)
            }.foregroundColor(.white).padding(17)
        }
    }
}

private struct CinemaFilters: View {
    @Environment(\.dismiss) private var dismiss
    let index: CinemaIndex
    let tab: CinemaTab
    @State var draft: CinemaFilter
    let apply: (CinemaFilter) -> Void
    var body: some View {
        NavigationStack {
            Form {
                Section("查找影片") {
                    Picker("类型", selection: $draft.genre) {
                        Text("全部类型").tag("")
                        ForEach(index.genres, id: \.self) { Text($0).tag($0) }
                    }
                    Picker("年份", selection: $draft.year) {
                        Text("全部年份").tag(0)
                        ForEach(index.years, id: \.self) { Text(String($0)).tag($0) }
                    }
                    Picker("评分", selection: $draft.minimum) {
                        Text("不限").tag(0)
                        ForEach(6...9, id: \.self) { Text("\($0) 分及以上").tag($0) }
                    }
                    if tab != .shows && !index.qualities.isEmpty {
                        Picker("电影画质", selection: $draft.quality) {
                            Text("不限").tag("")
                            ForEach(index.qualities, id: \.self) { Text($0).tag($0) }
                        }
                    }
                    Picker("状态", selection: $draft.state) {
                        ForEach(CinemaState.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                }
                Section("排列方式") {
                    Picker("排序", selection: $draft.sort) {
                        ForEach(CinemaSort.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                }
                Button("重置全部条件") { draft = CinemaFilter() }
            }
            .navigationTitle("筛选与排序").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("应用") { apply(draft); dismiss() } }
            }
        }.presentationDetents([.medium, .large]).presentationDragIndicator(.visible)
    }
}
