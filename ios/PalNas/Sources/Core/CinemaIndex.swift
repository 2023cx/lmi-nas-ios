import Foundation

// These values are derived from the library response. No per-poster detail requests.
extension VideoCard {
    var isShow: Bool { type == "series" || kind == "series" }
    var wallTitle: String {
        for title in [title, series, path.map { ($0 as NSString).lastPathComponent }] {
            if let title, !title.isEmpty { return title }
        }
        return "未命名影片"
    }
    var posterPath: String? { has_poster == false ? nil : poster }
    var scenePath: String? { has_backdrop == false ? nil : backdrop }
    var tags: [String] {
        (genres ?? "").components(separatedBy: CharacterSet(charactersIn: ",，/、|;；·"))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }
    var watchKey: String {
        // A series may change its cover episode, so its representative ID is not stable.
        if isShow { return "series:" + (series ?? wallTitle) }
        return "movie:" + (path ?? String(id))
    }
    var quality: String? {
        // A series card only describes its cover episode, not the quality of every file.
        guard !isShow, let width = w, let height = h, width > 0, height > 0 else { return nil }
        let long = max(width, height), short = min(width, height)
        if long >= 7680 || short >= 4320 { return "8K" }
        if long >= 3840 || short >= 2160 { return "4K" }
        if long >= 1920 || short >= 1080 { return "1080P" }
        if long >= 1280 || short >= 720 { return "720P" }
        return "SD"
    }
    var formatLabel: String {
        if isShow { return count.map { "\($0) 集" } ?? "剧集" }
        guard let secs = runtime, secs > 0 else { return "电影" }
        return "\(max(1, Int(secs / 60))) 分钟"
    }
    var yearLabel: String? { year.flatMap { $0 > 0 ? String($0) : nil } }
    var scoreLabel: String? { rating.flatMap { $0 > 0 ? String(format: "%.1f", $0) : nil } }
    /// 上映/首播日期排序键：精确日期用 YYYYMMDD；只有年份时用 YYYY0000（排在同年的精确日期之后，避免没回填日期的被挤到前面）
    var releaseKey: Int {
        let parts = (release_date ?? "").split(separator: "-")
        if parts.count >= 3, let y = Int(parts[0]), let m = Int(parts[1]), let d = Int(parts[2]),
           y > 0, (1...12).contains(m), (1...31).contains(d) {
            return y * 10000 + m * 100 + d
        }
        if let y = year, y > 0 { return y * 10000 }
        return 0
    }
}

enum CinemaTab: String, CaseIterable {
    case discover = "最新上映", library = "片库", movies = "电影", shows = "剧集", saved = "想看"
}

enum CinemaSort: String, CaseIterable {
    case recent = "最近入库", rating = "评分最高", newest = "上映最新", earliest = "上映最早", name = "片名顺序"
}

enum CinemaState: String, CaseIterable {
    case any = "全部状态", watching = "正在看", untagged = "未刮削", noPoster = "缺海报"
}

struct CinemaFilter: Equatable {
    var genre = ""
    var year = 0
    var minimum = 0
    var quality = ""
    var state = CinemaState.any
    var sort = CinemaSort.recent
    var active: Bool { self != CinemaFilter() }
    var labels: [String] {
        [genre, year > 0 ? String(year) : "", minimum > 0 ? "\(minimum) 分以上" : "", quality,
         state == .any ? "" : state.rawValue].filter { !$0.isEmpty }
    }
}

struct CinemaIndex {
    let cards: [VideoCard]
    let movies: Int
    let pending: Int
    let featured: [VideoCard]
    let recent: [VideoCard]
    let ranked: [VideoCard]
    let shows: [VideoCard]
    let genres: [String]
    let years: [Int]
    let qualities: [String]
    private let words: [Int: String]
    private let tags: [Int: [String]]

    init(_ input: [VideoCard] = []) {
        var seen = Set<Int>()
        let unique = input.filter { seen.insert($0.id).inserted }
        cards = unique
        movies = unique.filter { !$0.isShow }.count
        pending = unique.filter { !$0.isScraped }.count
        let byDate = Self.sorted(unique, by: .recent)
        let rated = Self.sorted(unique.filter { ($0.rating ?? 0) > 0 }, by: .rating)
        // 顶部轮播：最新上映（电影/剧集混排），按精确上映/首播日期从新到旧；没回填日期的按年份兜底。
        // 优先挑有图（背景图或海报）的，凑不够 6 部再按日期顺序用其余影片补足。
        let newest = unique.filter { $0.releaseKey > 0 }.sorted { a, b in
            let ak = a.releaseKey, bk = b.releaseKey
            if ak != bk { return ak > bk }
            let at = a.added ?? 0, bt = b.added ?? 0
            return at == bt ? a.id > b.id : at > bt
        }
        let withArt = newest.filter { $0.scenePath != nil || $0.posterPath != nil }
        let plain = newest.filter { $0.scenePath == nil && $0.posterPath == nil }
        let artLead = Array(withArt.prefix(6))
        featured = artLead.count >= 6 ? artLead : Array((withArt + plain).prefix(6))
        recent = Array(byDate.filter { ($0.added ?? 0) > 0 }.prefix(14))
        ranked = Array(rated.prefix(10))
        shows = Array(byDate.filter(\.isShow).prefix(12))
        var keys = [Int: String](), categories = [Int: [String]](), frequency = [String: Int]()
        for card in unique {
            let values = [card.wallTitle, card.series, card.actors, card.director, card.genres, card.yearLabel]
            keys[card.id] = values.compactMap { $0 }.joined(separator: " ").lowercased()
            let names = card.tags
            categories[card.id] = names
            for genre in Set(names) { frequency[genre, default: 0] += 1 }
        }
        words = keys
        tags = categories
        genres = frequency.keys.sorted { a, b in
            if frequency[a] == frequency[b] { return a < b }
            return (frequency[a] ?? 0) > (frequency[b] ?? 0)
        }
        years = Set(unique.compactMap(\.year).filter { $0 > 0 }).sorted(by: >)
        let types = Set(unique.compactMap(\.quality))
        qualities = ["8K", "4K", "1080P", "720P", "SD"].filter { types.contains($0) }
    }

    /// 当前页签下实际出现过的分类（按部数从多到少），用于片库顶部分类条
    func categories(tab: CinemaTab, savedKeys: Set<String>) -> [String] {
        var frequency: [String: Int] = [:]
        for card in cards {
            if tab == .movies && card.isShow { continue }
            if tab == .shows && !card.isShow { continue }
            if tab == .saved && !savedKeys.contains(card.watchKey) { continue }
            for genre in Set(tags[card.id] ?? []) { frequency[genre, default: 0] += 1 }
        }
        return frequency.keys.sorted { a, b in
            if frequency[a] == frequency[b] { return a < b }
            return (frequency[a] ?? 0) > (frequency[b] ?? 0)
        }
    }

    func results(tab: CinemaTab, query: String, filter: CinemaFilter, saved: Set<String>, progress: [String: PlayHistory]) -> [VideoCard] {
        let terms = query.lowercased().split(whereSeparator: { $0.isWhitespace }).map(String.init)
        let matches = cards.filter { card in
            if tab == .movies && card.isShow { return false }
            if tab == .shows && !card.isShow { return false }
            if tab == .saved && !saved.contains(card.watchKey) { return false }
            if filter.year > 0 && filter.year != card.year { return false }
            if filter.minimum > 0 && (card.rating ?? 0) < Double(filter.minimum) { return false }
            if !filter.quality.isEmpty && card.quality != filter.quality { return false }
            if !filter.genre.isEmpty && tags[card.id]?.contains(filter.genre) != true { return false }
            switch filter.state {
            case .watching: if progress[card.watchKey] == nil { return false }
            case .untagged: if card.isScraped { return false }
            case .noPoster: if card.posterPath != nil { return false }
            case .any: break
            }
            let key = words[card.id] ?? ""
            return terms.allSatisfy { key.contains($0) }
        }
        return Self.sorted(matches, by: filter.sort)
    }

    static func sorted(_ cards: [VideoCard], by order: CinemaSort) -> [VideoCard] {
        cards.sorted { a, b in
            let ax = a.year ?? 0, bx = b.year ?? 0
            switch order {
            case .name:
                let compare = a.wallTitle.localizedStandardCompare(b.wallTitle)
                if compare != .orderedSame { return compare == .orderedAscending }
            case .rating:
                let av = a.rating ?? 0, bv = b.rating ?? 0
                if av != bv { return av > bv }
                if ax != bx { return ax > bx }
            case .newest: if ax != bx { return ax > bx }
            case .earliest: if ax != bx { return ax > 0 && (bx <= 0 || ax < bx) }
            case .recent: break
            }
            let at = a.added ?? 0, bt = b.added ?? 0
            return at == bt ? a.id > b.id : at > bt
        }
    }

    // Only unfinished records are resumable. Never interpret one completed episode as a finished series.
    func resumeIndex(_ history: [PlayHistory]) -> [String: PlayHistory] {
        let movieIDs = Dictionary(uniqueKeysWithValues: cards.filter { !$0.isShow }.map { ($0.id, $0.watchKey) })
        var result: [String: PlayHistory] = [:]
        for h in history where h.finished != true && (h.position ?? 0) > 0 {
            let key = h.kind == "episode" ? h.series.map { "series:" + $0 } : movieIDs[h.id]
            if let key, result[key] == nil { result[key] = h }
        }
        return result
    }
}
