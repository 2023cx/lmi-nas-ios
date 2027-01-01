import Foundation

/// 视频缓存的分块文件存储：按字节区间记录哪些部分已经缓存，支持稀疏文件。
/// 所有读写都在锁内完成；代理层只通过这里读写缓存，不直接碰文件。
final class VideoCacheStore {
    static let maxBytes: Int64 = 8 * 1024 * 1024 * 1024

    struct Snapshot {
        let total: Int64
        let contentType: String
        let ranges: [[Int64]]
        let cachedBytes: Int64

        var isComplete: Bool { total > 0 && cachedBytes >= total }
    }

    private struct Meta: Codable {
        var total: Int64
        var contentType: String?
        var ranges: [[Int64]]
    }

    private let fm = FileManager.default
    private let lock = NSLock()
    private let dir: URL
    private var metas: [Int: Meta] = [:]
    private var lastSave: [Int: TimeInterval] = [:]
    private var bytesSinceSave: [Int: Int64] = [:]
    private var lastUsed: [Int: Date] = [:]
    private var _totalCachedBytes: Int64 = 0

    var totalCachedBytes: Int64 {
        lock.lock()
        defer { lock.unlock() }
        return _totalCachedBytes
    }

    init(dir: URL) {
        self.dir = dir
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        migrateLegacy()
        load()
    }

    // MARK: - 查询

    func snapshot(id: Int) -> Snapshot? {
        lock.lock()
        defer { lock.unlock() }
        guard let m = metas[id] else { return nil }
        return Snapshot(total: m.total,
                        contentType: m.contentType ?? "video/mp4",
                        ranges: m.ranges,
                        cachedBytes: cachedBytes(m.ranges))
    }

    func allSnapshots() -> [(Int, Snapshot)] {
        lock.lock()
        defer { lock.unlock() }
        return metas.map { id, m in
            (id, Snapshot(total: m.total,
                          contentType: m.contentType ?? "video/mp4",
                          ranges: m.ranges,
                          cachedBytes: cachedBytes(m.ranges)))
        }
    }

    /// 从 offset 开始，连续已缓存到哪个位置（返回上界，不含）。不在缓存区间内返回 nil
    func contiguousEnd(id: Int, from offset: Int64) -> Int64? {
        lock.lock()
        defer { lock.unlock() }
        guard let m = metas[id] else { return nil }
        for r in m.ranges where r[0] <= offset && offset < r[1] {
            return r[1]
        }
        return nil
    }

    func isComplete(id: Int) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard let m = metas[id] else { return false }
        return cachedBytes(m.ranges) >= m.total
    }

    func touch(id: Int) {
        lock.lock()
        lastUsed[id] = Date()
        lock.unlock()
    }

    /// 从缓存文件读取一段数据（调用方保证这段已经在缓存区间内）
    func read(id: Int, offset: Int64, length: Int) -> Data? {
        guard length > 0 else { return nil }
        lock.lock()
        defer { lock.unlock() }
        guard let m = metas[id], offset >= 0, offset + Int64(length) <= m.total else { return nil }
        lastUsed[id] = Date()
        let url = dataURL(id)
        guard let h = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? h.close() }
        do {
            try h.seek(toOffset: UInt64(offset))
            let d = try h.read(upToCount: length)
            return d
        } catch {
            return nil
        }
    }

    // MARK: - 写入

    /// 首次拿到远端真实大小时准备缓存文件；大小变化会清掉旧缓存重新来
    @discardableResult
    func prepare(id: Int, total: Int64, contentType: String?) -> Bool {
        guard total > 0 else { return false }
        lock.lock()
        defer { lock.unlock() }

        if var m = metas[id], m.total == total {
            if let ct = contentType, !ct.isEmpty, m.contentType != ct {
                m.contentType = ct
                metas[id] = m
                persistLocked(id, force: true)
            }
            return true
        }

        removeFilesLocked(id)
        let url = dataURL(id)
        fm.createFile(atPath: url.path, contents: nil)
        if let h = try? FileHandle(forWritingTo: url) {
            try? h.truncate(atOffset: UInt64(total))
            try? h.close()
        }
        let m = Meta(total: total, contentType: contentType, ranges: [])
        metas[id] = m
        lastSave[id] = Date().timeIntervalSinceReferenceDate
        bytesSinceSave[id] = 0
        lastUsed[id] = Date()
        persistLocked(id, force: true)
        return true
    }

    /// 把 data 写到 offset 并登记为已缓存，返回更新后的缓存字节数和总大小
    @discardableResult
    func recordWrite(id: Int, offset: Int64, data: Data) -> (cached: Int64, total: Int64)? {
        let count = Int64(data.count)
        guard count > 0 else { return nil }
        lock.lock()
        defer { lock.unlock() }
        guard var m = metas[id], offset >= 0, offset + count <= m.total else { return nil }

        let url = dataURL(id)
        guard let h = try? FileHandle(forWritingTo: url) else { return nil }
        do {
            try h.seek(toOffset: UInt64(offset))
            try h.write(contentsOf: data)
            try h.close()
        } catch {
            try? h.close()
            return nil
        }

        let before = cachedBytes(m.ranges)
        m.ranges = merged(m.ranges + [[offset, offset + count]])
        let after = cachedBytes(m.ranges)
        metas[id] = m
        if after != before {
            _totalCachedBytes = max(0, _totalCachedBytes + (after - before))
        }
        bytesSinceSave[id, default: 0] += count
        lastUsed[id] = Date()
        persistLocked(id, force: false)
        if after >= m.total, _totalCachedBytes > Self.maxBytes {
            evictCompletedLocked(keeping: id)
        }
        return (after, m.total)
    }

    func flush(id: Int) {
        lock.lock()
        defer { lock.unlock() }
        persistLocked(id, force: true)
    }

    func remove(id: Int) {
        lock.lock()
        defer { lock.unlock() }
        removeFilesLocked(id)
    }

    func clearAll() {
        lock.lock()
        defer { lock.unlock() }
        let items = (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil,
                                                 options: [.skipsHiddenFiles])) ?? []
        for u in items { try? fm.removeItem(at: u) }
        metas.removeAll()
        lastSave.removeAll()
        bytesSinceSave.removeAll()
        lastUsed.removeAll()
        _totalCachedBytes = 0
    }

    // MARK: - 内部

    private func dataURL(_ id: Int) -> URL {
        dir.appendingPathComponent("v_\(id).palcache")
    }

    private func metaURL(_ id: Int) -> URL {
        dir.appendingPathComponent("v_\(id).json")
    }

    private func cachedBytes(_ ranges: [[Int64]]) -> Int64 {
        ranges.reduce(0) { $0 + max(0, $1[1] - $1[0]) }
    }

    private func merged(_ ranges: [[Int64]]) -> [[Int64]] {
        let sorted = ranges
            .filter { $0.count == 2 && $0[1] > $0[0] }
            .sorted { $0[0] < $1[0] }
        var out: [[Int64]] = []
        for r in sorted {
            if var last = out.last, r[0] <= last[1] {
                last[1] = max(last[1], r[1])
                out[out.count - 1] = last
            } else {
                out.append(r)
            }
        }
        return out
    }

    private func persistLocked(_ id: Int, force: Bool) {
        guard let m = metas[id] else { return }
        let now = Date().timeIntervalSinceReferenceDate
        if !force,
           now - (lastSave[id] ?? 0) < 2.0,
           (bytesSinceSave[id] ?? 0) < 4 * 1024 * 1024 {
            return
        }
        guard let data = try? JSONEncoder().encode(m) else { return }
        try? data.write(to: metaURL(id), options: .atomic)
        lastSave[id] = now
        bytesSinceSave[id] = 0
    }

    private func removeFilesLocked(_ id: Int) {
        if let m = metas[id] {
            _totalCachedBytes = max(0, _totalCachedBytes - cachedBytes(m.ranges))
        }
        metas.removeValue(forKey: id)
        lastSave.removeValue(forKey: id)
        bytesSinceSave.removeValue(forKey: id)
        lastUsed.removeValue(forKey: id)
        try? fm.removeItem(at: dataURL(id))
        try? fm.removeItem(at: metaURL(id))
    }

    /// 超出 8 GB 时，从最久没看过的「完整缓存」开始删；当前正在看的这条不删
    private func evictCompletedLocked(keeping: Int) {
        var candidates: [(Int, Date)] = []
        for (id, m) in metas where id != keeping && cachedBytes(m.ranges) >= m.total {
            candidates.append((id, lastUsed[id] ?? .distantPast))
        }
        candidates.sort { $0.1 < $1.1 }
        for (id, _) in candidates {
            if _totalCachedBytes <= Self.maxBytes { break }
            removeFilesLocked(id)
        }
    }

    /// 1.0.53 留下的是完整 v_<id>.mp4：直接转成完整缓存
    private func migrateLegacy() {
        let urls = (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.fileSizeKey],
                                                 options: [.skipsHiddenFiles])) ?? []
        for u in urls where u.pathExtension.lowercased() == "mp4" {
            let name = u.deletingPathExtension().lastPathComponent
            guard name.hasPrefix("v_"), let id = Int(name.dropFirst(2)) else { continue }
            let dst = dataURL(id)
            let vals = try? u.resourceValues(forKeys: [.fileSizeKey])
            let size = Int64(vals?.fileSize ?? 0)
            if fm.fileExists(atPath: dst.path) {
                try? fm.removeItem(at: u)
                continue
            }
            guard size > 0 else { continue }
            try? fm.moveItem(at: u, to: dst)
            let m = Meta(total: size, contentType: "video/mp4", ranges: [[0, size]])
            if let data = try? JSONEncoder().encode(m) {
                try? data.write(to: metaURL(id), options: .atomic)
            }
        }
    }

    private func load() {
        let urls = (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.fileSizeKey],
                                                 options: [.skipsHiddenFiles])) ?? []
        for json in urls where json.pathExtension.lowercased() == "json" {
            let name = json.deletingPathExtension().lastPathComponent
            guard name.hasPrefix("v_"), let id = Int(name.dropFirst(2)) else { continue }
            guard let data = try? Data(contentsOf: json),
                  let m = try? JSONDecoder().decode(Meta.self, from: data),
                  m.total > 0,
                  let attrs = try? fm.attributesOfItem(atPath: dataURL(id).path),
                  let sizeNum = attrs[.size] as? NSNumber,
                  Int64(truncating: sizeNum) >= m.total else {
                try? fm.removeItem(at: json)
                try? fm.removeItem(at: dataURL(id))
                continue
            }
            let clean = merged(m.ranges.compactMap { r in
                guard r.count == 2, r[1] > 0, r[0] < m.total else { return nil }
                let s = max(0, r[0])
                let e = min(m.total, r[1])
                return e > s ? [s, e] : nil
            })
            let cleanMeta = Meta(total: m.total, contentType: m.contentType, ranges: clean)
            metas[id] = cleanMeta
            lastUsed[id] = Date()
            _totalCachedBytes += cachedBytes(clean)
        }
        // 没有元数据的 .palcache 是中断留下的半成品，删掉重来
        for u in urls where u.pathExtension.lowercased() == "palcache" {
            let name = u.deletingPathExtension().lastPathComponent
            guard name.hasPrefix("v_"), let id = Int(name.dropFirst(2)) else { continue }
            if metas[id] == nil { try? fm.removeItem(at: u) }
        }
    }
}

/// 影音缓存总控：对外只暴露代理地址和缓存状态，真正取流/落盘由 LocalVideoProxy 完成
final class VideoCacheManager: ObservableObject {
    static let shared = VideoCacheManager()

    enum CacheState: Equatable {
        case none
        case caching(progress: Double)
        case partial(progress: Double)
        case cached
        case failed(String)
    }

    @Published private(set) var states: [Int: CacheState] = [:]
    @Published private(set) var totalBytes: Int64 = 0

    private let store: VideoCacheStore
    private let proxy: LocalVideoProxy
    private let portLock = NSLock()
    private var proxyPort: UInt16?
    private var portFailed = false
    private var portWaiters: [CheckedContinuation<UInt16?, Never>] = []

    private init() {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        let oldDir = caches.appendingPathComponent("video-cache", isDirectory: true)
        let dir = caches.appendingPathComponent("video-cache-v2", isDirectory: true)
        // 服务端虚拟修复了片源 moov 时间戳（文件大小不变），旧缓存里仍是旧 moov，升级后换新缓存目录
        try? FileManager.default.removeItem(at: oldDir)
        store = VideoCacheStore(dir: dir)
        proxy = LocalVideoProxy(store: store)
        totalBytes = store.totalCachedBytes
        for (id, s) in store.allSnapshots() {
            if s.isComplete {
                states[id] = .cached
            } else if s.cachedBytes > 0, s.total > 0 {
                states[id] = .partial(progress: Double(s.cachedBytes) / Double(s.total))
            }
        }
        proxy.onState = { [weak self] id, cached, total, active in
            self?.applyState(id: id, cached: cached, total: total, active: active)
        }
        proxy.start { [weak self] port in
            self?.setPort(port)
        }
        proxy.onFailure = { [weak self] in
            guard let self else { return }
            self.portLock.lock()
            self.proxyPort = nil
            self.portFailed = false
            self.portLock.unlock()
            self.proxy.restart { [weak self] port in
                self?.setPort(port)
            }
        }
    }

    /// 播放地址：统一走本机代理，代理边给 VLC 喂数据边写入缓存，不再额外下载
    @MainActor
    func playbackURL(for id: Int, remote: URL) async -> URL {
        proxy.setRemote(id: id, remote: remote)
        guard let port = await waitForPort(),
              let local = URL(string: "http://127.0.0.1:\(port)/video/\(id)") else {
            return remote
        }
        store.touch(id: id)
        if let s = store.snapshot(id: id) {
            if s.isComplete {
                states[id] = .cached
            } else if s.cachedBytes > 0, s.total > 0 {
                states[id] = .partial(progress: Double(s.cachedBytes) / Double(s.total))
            }
        }
        return local
    }

    /// 连续播放失败后的整条链路恢复：重建本机代理监听（换新端口、断开卡住的旧连接），
    /// 重新绑定该集的远端地址并返回新的本地播放地址；代理实在起不来就退回 NAS 直连地址。
    @MainActor
    func recoverPlaybackURL(for id: Int, remote: URL) async -> URL {
        proxy.setRemote(id: id, remote: remote)
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            portLock.lock()
            proxyPort = nil
            portFailed = false
            portLock.unlock()
            proxy.restart { [weak self] port in
                self?.setPort(port)
                cont.resume()
            }
        }
        guard let port = await waitForPort(),
              let local = URL(string: "http://127.0.0.1:\(port)/video/\(id)") else {
            return remote
        }
        return local
    }

    /// 播放器发现本地代理流打不开时调用：删掉这条缓存，下次重来
    func invalidate(_ id: Int) {
        proxy.cancel(id: id)
        store.remove(id: id)
        DispatchQueue.main.async {
            self.states[id] = .none
            self.totalBytes = self.store.totalCachedBytes
        }
    }

    func clearAll() {
        proxy.cancelAll()
        store.clearAll()
        DispatchQueue.main.async {
            self.states.removeAll()
            self.totalBytes = 0
        }
    }

    private func waitForPort() async -> UInt16? {
        await withCheckedContinuation { cont in
            portLock.lock()
            if let p = proxyPort {
                portLock.unlock()
                cont.resume(returning: p)
            } else if portFailed {
                portLock.unlock()
                cont.resume(returning: nil)
            } else {
                portWaiters.append(cont)
                portLock.unlock()
            }
        }
    }

    private func setPort(_ port: UInt16?) {
        portLock.lock()
        proxyPort = port
        if port == nil { portFailed = true }
        let waiters = portWaiters
        portWaiters.removeAll()
        portLock.unlock()
        for c in waiters { c.resume(returning: port) }
    }

    private func applyState(id: Int, cached: Int64, total: Int64, active: Bool) {
        DispatchQueue.main.async {
            if total > 0, cached >= total {
                self.states[id] = .cached
            } else if total > 0, active {
                self.states[id] = .caching(progress: Double(cached) / Double(total))
            } else if total > 0, cached > 0 {
                self.states[id] = .partial(progress: Double(cached) / Double(total))
            } else if active {
                self.states[id] = .caching(progress: 0)
            } else {
                self.states[id] = .none
            }
            self.totalBytes = self.store.totalCachedBytes
        }
    }
}
