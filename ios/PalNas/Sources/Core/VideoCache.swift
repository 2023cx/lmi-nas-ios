import Foundation
import UIKit

/// 影音播放缓存：播放时后台把整条视频下载到 App 缓存目录。
/// 下载完成后，下次打开同一集直接用本地文件播放，不再走网络。
/// 没下完的缓存不会影响当前播放（当前仍走 NAS 原地址），下次播放会重新开始缓存。
final class VideoCacheManager: NSObject, ObservableObject, URLSessionDownloadDelegate {
    static let shared = VideoCacheManager()
    static let sessionIdentifier = "com.palnas.app.video-cache"
    /// 缓存上限 8 GB；超出时按最久未播放的顺序清理旧缓存
    static let maxBytes: Int64 = 8 * 1024 * 1024 * 1024

    enum CacheState: Equatable {
        case none
        case downloading(progress: Double)
        case cached
        case failed(String)
    }

    @Published private(set) var states: [Int: CacheState] = [:]
    @Published private(set) var totalBytes: Int64 = 0

    private let fm = FileManager.default
    private let dir: URL
    private var session: URLSession!
    private var activeIds: [Int: URLSessionDownloadTask] = [:]
    private var taskIds: [Int: Int] = [:]          // URLSession taskIdentifier -> 影片 id
    private var failedReasons: [Int: String] = [:]
    private var lastPublish: [Int: TimeInterval] = [:]

    private override init() {
        let caches = fm.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        dir = caches.appendingPathComponent("video-cache", isDirectory: true)
        super.init()

        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)

        let cfg = URLSessionConfiguration.background(withIdentifier: Self.sessionIdentifier)
        cfg.sessionSendsLaunchEvents = true
        cfg.isDiscretionary = false
        cfg.allowsCellularAccess = true
        cfg.timeoutIntervalForRequest = 60
        cfg.timeoutIntervalForResource = 7 * 24 * 3600
        // 统一在主队列回调， 状态和界面刷新都在主线程，免去锁
        session = URLSession(configuration: cfg, delegate: self, delegateQueue: .main)

        scan()
        reconnect()
    }

    // MARK: - 对外接口

    /// 返回本次播放实际使用的地址：已缓存返回本地文件地址，否则返回 NAS 地址并开始后台缓存
    func playbackURL(for id: Int, remote: URL) -> URL {
        if let local = cachedURL(for: id) {
            touch(local)
            if states[id] != .cached { states[id] = .cached }
            return local
        }
        start(id: id, remote: remote)
        return remote
    }

    func cachedURL(for id: Int) -> URL? {
        let u = fileURL(for: id)
        return fm.fileExists(atPath: u.path) ? u : nil
    }

    /// 缓存是否完整可用
    func isCached(_ id: Int) -> Bool {
        cachedURL(for: id) != nil
    }

    /// 播放器发现本地缓存文件打不开时调用：删掉坏缓存，下次重新下载
    func invalidate(_ id: Int) {
        cancelActive(id)
        let u = fileURL(for: id)
        try? fm.removeItem(at: u)
        states[id] = .none
        refreshTotal()
    }

    func clearAll() {
        for (_, task) in activeIds {
            task.cancel()
        }
        activeIds.removeAll()
        taskIds.removeAll()
        failedReasons.removeAll()
        lastPublish.removeAll()
        let items = (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil,
                                                 options: [.skipsHiddenFiles])) ?? []
        for u in items { try? fm.removeItem(at: u) }
        states.removeAll()
        totalBytes = 0
    }

    // MARK: - 下载

    private func start(id: Int, remote: URL) {
        guard activeIds[id] == nil else { return }
        if cachedURL(for: id) != nil {
            states[id] = .cached
            return
        }
        var req = URLRequest(url: remote)
        req.cachePolicy = .reloadIgnoringLocalCacheData
        req.timeoutInterval = 60
        let task = session.downloadTask(with: req)
        task.taskDescription = String(id)
        activeIds[id] = task
        taskIds[task.taskIdentifier] = id
        failedReasons.removeValue(forKey: id)
        lastPublish.removeValue(forKey: id)
        states[id] = .downloading(progress: 0)
        task.resume()
    }

    private func cancelActive(_ id: Int) {
        if let task = activeIds.removeValue(forKey: id) {
            taskIds.removeValue(forKey: task.taskIdentifier)
            task.cancel()
        }
    }

    private func fileURL(for id: Int) -> URL {
        dir.appendingPathComponent("v_\(id).mp4")
    }

    private func touch(_ url: URL) {
        try? fm.setAttributes([.modificationDate: Date()], ofItemAtPath: url.path)
    }

    // MARK: - URLSessionDownloadDelegate

    func urlSession(_ session: URLSession,
                    downloadTask: URLSessionDownloadTask,
                    didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64,
                    totalBytesExpectedToWrite: Int64) {
        guard let id = taskIds[downloadTask.taskIdentifier] else { return }

        // 单条视频超过总缓存上限就别缓存了，免得把手机空间撑爆
        if totalBytesExpectedToWrite > Self.maxBytes, failedReasons[id] == nil {
            failedReasons[id] = "超过 8 GB 缓存上限"
            downloadTask.cancel()
            return
        }

        let now = Date().timeIntervalSinceReferenceDate
        if now - (lastPublish[id] ?? 0) >= 0.4 {
            lastPublish[id] = now
            let p: Double
            if totalBytesExpectedToWrite > 0 {
                p = Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)
            } else {
                p = 0
            }
            states[id] = .downloading(progress: min(0.99, max(0, p)))
        }
    }

    func urlSession(_ session: URLSession,
                    downloadTask: URLSessionDownloadTask,
                    didFinishDownloadingTo location: URL) {
        guard let id = taskIds.removeValue(forKey: downloadTask.taskIdentifier) else { return }
        activeIds.removeValue(forKey: id)
        failedReasons.removeValue(forKey: id)
        lastPublish.removeValue(forKey: id)

        if let http = downloadTask.response as? HTTPURLResponse,
           !(200..<300).contains(http.statusCode) {
            states[id] = .failed("服务器返回 \(http.statusCode)")
            return
        }

        let dst = fileURL(for: id)
        do {
            if fm.fileExists(atPath: dst.path) { try? fm.removeItem(at: dst) }
            try fm.moveItem(at: location, to: dst)
            let vals = try? dst.resourceValues(forKeys: [.fileSizeKey])
            let size = Int64(vals?.fileSize ?? 0)
            if size > Self.maxBytes {
                try? fm.removeItem(at: dst)
                states[id] = .failed("超过 8 GB 缓存上限")
                refreshTotal()
                return
            }
            touch(dst)
            states[id] = .cached
            refreshTotal()
            evictIfNeeded(keeping: id)
        } catch {
            try? fm.removeItem(at: dst)
            states[id] = .failed("保存缓存失败")
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let id = taskIds.removeValue(forKey: task.taskIdentifier) else { return }
        activeIds.removeValue(forKey: id)
        lastPublish.removeValue(forKey: id)

        if let reason = failedReasons.removeValue(forKey: id) {
            states[id] = .failed(reason)
            return
        }
        guard let error else {
            // 成功时 didFinishDownloadingTo 已经处理过状态
            return
        }
        let ns = error as NSError
        if ns.domain == NSURLErrorDomain && ns.code == NSURLErrorCancelled {
            // 用户清空缓存等主动取消，不再标记失败
            return
        }
        states[id] = .failed("缓存失败，下次播放会重试")
    }

    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        DispatchQueue.main.async {
            guard let app = UIApplication.shared.delegate as? PalNasAppDelegate,
                  let done = app.videoCacheBackgroundCompletion else { return }
            app.videoCacheBackgroundCompletion = nil
            done()
        }
    }

    // MARK: - 扫描 / 容量管理

    private func scan() {
        let urls = (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys:
            [.fileSizeKey, .contentModificationDateKey], options: [.skipsHiddenFiles])) ?? []
        var found: [Int: CacheState] = [:]
        var total: Int64 = 0
        for u in urls where u.pathExtension.lowercased() == "mp4" {
            let name = u.deletingPathExtension().lastPathComponent
            guard name.hasPrefix("v_"), let id = Int(name.dropFirst(2)) else { continue }
            let vals = try? u.resourceValues(forKeys: [.fileSizeKey])
            let size = Int64(vals?.fileSize ?? 0)
            guard size > 0 else { continue }
            found[id] = .cached
            total += size
        }
        states = found
        totalBytes = total
    }

    private func refreshTotal() {
        let urls = (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.fileSizeKey],
                                                 options: [.skipsHiddenFiles])) ?? []
        var total: Int64 = 0
        for u in urls where u.pathExtension.lowercased() == "mp4" {
            let vals = try? u.resourceValues(forKeys: [.fileSizeKey])
            total += Int64(vals?.fileSize ?? 0)
        }
        totalBytes = total
    }

    /// 超出上限时按最久未使用的顺序删除旧缓存，不删正在下载和当前这条
    private func evictIfNeeded(keeping: Int) {
        guard totalBytes > Self.maxBytes else { return }
        let urls = (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys:
            [.fileSizeKey, .contentModificationDateKey], options: [.skipsHiddenFiles])) ?? []
        struct Entry { let id: Int; let url: URL; let size: Int64; let date: Date }
        var list: [Entry] = []
        for u in urls where u.pathExtension.lowercased() == "mp4" {
            let name = u.deletingPathExtension().lastPathComponent
            guard name.hasPrefix("v_"), let id = Int(name.dropFirst(2)) else { continue }
            if id == keeping || activeIds[id] != nil { continue }
            let vals = try? u.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
            list.append(Entry(id: id, url: u,
                              size: Int64(vals?.fileSize ?? 0),
                              date: vals?.contentModificationDate ?? .distantPast))
        }
        list.sort { $0.date < $1.date }
        for e in list where totalBytes > Self.maxBytes {
            try? fm.removeItem(at: e.url)
            if states[e.id] == .cached { states[e.id] = .none }
            totalBytes = max(0, totalBytes - e.size)
        }
    }

    // MARK: - 重启后接回后台下载任务

    private func reconnect() {
        session.getAllTasks { [weak self] tasks in
            DispatchQueue.main.async {
                guard let self else { return }
                for t in tasks {
                    guard let desc = t.taskDescription, let id = Int(desc),
                          let dt = t as? URLSessionDownloadTask else { continue }
                    self.activeIds[id] = dt
                    self.taskIds[dt.taskIdentifier] = id
                    if self.states[id] == nil || self.states[id] == .none {
                        self.states[id] = .downloading(progress: 0)
                    }
                }
            }
        }
    }
}
