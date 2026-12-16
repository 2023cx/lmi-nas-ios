import Foundation
import Photos
import CryptoKit
import UIKit
import BackgroundTasks
import Network

/// 备份阶段，界面直接显示
enum BackupPhase: String {
    case idle = "空闲"
    case scanning = "正在统计"
    case fetching = "取原图"
    case done = "已完成"
    case stopped = "已停止"
    case failed = "出错了"
}

/// 相册增量备份（iOS 端）。
///
/// 协议与安卓端完全一致，服务端不需要区分客户端：
///   1. 本地用 localIdentifier + 尺寸 + 修改时间 当签名，记下已经传过哪些；
///   2. 新照片取原文件、算 SHA1，先问 /api/backup/check「这些你有没有」；
///   3. 缺的才传，并带 X-Sha1 让服务端再按内容去重一次（重试也安全）。
///
/// 为什么是现在这个写法（21:5x 大改）：
///   - 原来 20 张一批、**一张一张串行取原图**。服务端日志里上传是「13 张挤在同一秒」，
///     而两批之间空了 7 分钟 —— 时间全耗在等 PhotoKit 出图，上传反而不要时间。
///     iCloud「优化存储」的照片每张都要先把原文件从云端拉下来，串行就是几十秒一张。
///   - 现在改成 4 路流水线：取图 / 查重 / 上传各自并行，互不等待；
///     单张取图有超时，一张卡住不会把整轮拖死。
///   - 取图走 `PHAssetResourceManager`（直接拿相册里存的那份文件，不重新编码）。
///     编辑过的照片取 `fullSizePhoto`，就是相册里看到的那一版。
final class LmiBackup: ObservableObject {
    static let shared = LmiBackup()
    static let bgTaskId = "com.lmi.nas.ios.backup"

    // MARK: - 界面状态（只在主线程写）

    @Published private(set) var running = false
    @Published private(set) var stopping = false
    @Published private(set) var phase: BackupPhase = .idle
    @Published private(set) var totalCount = 0
    @Published private(set) var backedCount = 0
    @Published private(set) var todoCount = 0
    /// 本轮已处理张数
    @Published private(set) var doneNow = 0
    @Published private(set) var progressTotal = 0
    @Published private(set) var current = ""
    @Published private(set) var hint = ""
    @Published private(set) var uploaded = 0
    @Published private(set) var skipped = 0
    @Published private(set) var failed = 0
    @Published private(set) var speedText = ""
    @Published private(set) var etaText = ""
    @Published private(set) var detail = ""
    @Published private(set) var result = ""
    @Published private(set) var failedNames: [String] = []
    @Published private(set) var failReason = ""
    @Published private(set) var lastRunAt: Date?

    private var busy = false
    private var stopRequested = false
    private var runJob: Task<Void, Never>?
    private var stopFlag: Flag?
    private var doneMirror: Set<String> = []
    private var lastWrite = Date.distantPast
    private var bytesMark: (at: Date, n: Int64) = (Date(), 0)
    private var doneHist: [(at: Date, n: Int)] = []      // 算 ETA 用最近 90 秒的窗口
    private var assetCache: (at: Date, list: [PHAsset])?

    private let kEnabled = "lmi.backup.enabled"
    private let kWifi = "lmi.backup.wifiOnly"
    private let kDone = "lmi.backup.done"
    private let kLast = "lmi.backup.last"

    // MARK: - 设置

    var enabled: Bool {
        get { UserDefaults.standard.bool(forKey: kEnabled) }
        set {
            UserDefaults.standard.set(newValue, forKey: kEnabled)
            if newValue {
                scheduleBackground()
                if let s = Store.server { Task { @MainActor in await run(server: s) } }
            } else {
                Task { @MainActor in cancel() }
            }
        }
    }

    var wifiOnly: Bool {
        get { UserDefaults.standard.object(forKey: kWifi) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: kWifi) }
    }

    var lastLine: String {
        UserDefaults.standard.string(forKey: kLast) ?? "还没跑过备份"
    }

    /// 已经备份的比例，界面画环用
    var backedRatio: Double {
        totalCount > 0 ? min(1, Double(backedCount) / Double(totalCount)) : 0
    }

    /// 本轮进度
    var runRatio: Double {
        progressTotal > 0 ? min(1, Double(doneNow) / Double(progressTotal)) : 0
    }

    // MARK: - 统计

    /// 只数不读原图，界面刷新用（资源列表缓存 15 秒，来回切页不重复枚举）
    @MainActor
    func summary() async {
        let assets: [PHAsset]
        if let c = assetCache, Date().timeIntervalSince(c.at) < 15 {
            assets = c.list
        } else {
            assets = await Self.collectAssets()
            assetCache = (Date(), assets)
        }
        let doneSet = Set(UserDefaults.standard.stringArray(forKey: kDone) ?? [])
        let done = assets.reduce(0) { $0 + (doneSet.contains(Self.sig($1)) ? 1 : 0) }
        totalCount = assets.count
        backedCount = done
        todoCount = assets.count - done
    }

    // MARK: - 权限

    func requestPermission() async -> Bool {
        let st = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        switch st {
        case .authorized, .limited: return true
        case .notDetermined:
            let s = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
            return s == .authorized || s == .limited
        default:
            return false
        }
    }

    var hasPermission: Bool {
        let s = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        return s == .authorized || s == .limited
    }

    // MARK: - 主流程

    @MainActor
    func cancel() {
        stopping = true
        stopRequested = true
        stopFlag?.raise()
        runJob?.cancel()
    }

    @MainActor
    func run(server: ServerConfig) async {
        guard !busy else { return }
        busy = true
        running = true
        stopping = false
        stopRequested = false
        phase = .scanning
        doneNow = 0
        uploaded = 0
        skipped = 0
        failed = 0
        current = ""
        hint = ""
        speedText = ""
        etaText = ""
        detail = ""
        result = ""
        failedNames = []
        bytesMark = (Date(), 0)
        doneHist = []
        defer {
            busy = false
            running = false
            stopping = false
            current = ""
            hint = ""
            speedText = ""
            runJob = nil
            stopFlag = nil
            stopRequested = false
        }

        guard await requestPermission() else {
            phase = .failed
            result = "没有相册权限，去 设置 → 隐私与安全性 → 照片 里打开"
            return
        }
        if wifiOnly && !Self.onWifi() {
            phase = .idle
            result = "当前不是 Wi-Fi，按设置先跳过（连上 Wi-Fi 会自动接着传）"
            return
        }

        let assets = await Self.collectAssets()
        assetCache = (Date(), assets)
        totalCount = assets.count
        let stored = Set(UserDefaults.standard.stringArray(forKey: kDone) ?? [])
        let todo = assets.filter { !stored.contains(Self.sig($0)) }
        if stopRequested {
            phase = .stopped
            result = "已停止"
            return
        }
        progressTotal = todo.count
        todoCount = todo.count
        backedCount = assets.count - todo.count

        if todo.isEmpty {
            phase = .done
            doneNow = 0
            result = "没有新照片"
            lastRunAt = Date()
            scheduleBackground()
            return
        }

        doneMirror = stored
        lastWrite = Date()
        let flag = Flag()
        stopFlag = flag
        let tally = Tally(doneSet: stored)
        phase = .fetching

        // 界面每 0.3 秒取一次快照：workers 不直接碰 @Published，避免跨线程写
        let ticker = Task { @MainActor in
            while !Task.isCancelled {
                let s = await tally.snap()
                self.paint(s)
                let fresh = await tally.takeFresh()
                if !fresh.isEmpty { self.absorb(fresh) }
                try? await Task.sleep(nanoseconds: 300_000_000)
            }
        }

        let job = Task.detached(priority: .utility) {
            await Self.pipeline(todo, server: server, tally: tally, flag: flag)
        }
        runJob = job
        await job.value
        ticker.cancel()

        let last = await tally.snap()
        paint(last)
        doneNow = last.done
        absorb(await tally.takeFresh())
        flush(force: true)

        let done = doneMirror
        backedCount = assets.reduce(0) { $0 + (done.contains(Self.sig($1)) ? 1 : 0) }
        todoCount = max(0, assets.count - backedCount)

        if flag.value {
            phase = .stopped
            result = "已停止 · 本轮新传 \(last.uploaded) · 跳过 \(last.skipped)"
                + (last.failed > 0 ? " · 失败 \(last.failed)" : "")
        } else {
            phase = .done
            let line = "新传 \(last.uploaded) · 跳过 \(last.skipped) · 失败 \(last.failed)"
            result = line
            lastRunAt = Date()
            let df = DateFormatter()
            df.dateFormat = "MM-dd HH:mm"
            UserDefaults.standard.set("上次备份 \(df.string(from: Date()))：\(line)", forKey: kLast)
            try? await report(server: server, up: last.uploaded, skip: last.skipped, fail: last.failed)
        }
        scheduleBackground()
    }

    // MARK: - 后台任务

    func scheduleBackground() {
        guard enabled else { return }
        let req = BGProcessingTaskRequest(identifier: Self.bgTaskId)
        req.requiresNetworkConnectivity = true
        req.requiresExternalPower = false
        req.earliestBeginDate = Date(timeIntervalSinceNow: 2 * 3600)
        try? BGTaskScheduler.shared.submit(req)
    }

    @MainActor
    func handleBackground(_ task: BGProcessingTask) {
        task.expirationHandler = { [weak self] in
            Task { @MainActor in self?.cancel() }
        }
        scheduleBackground()          // 先把下一次排上，再干活
        guard enabled, let s = Store.server else {
            task.setTaskCompleted(success: false)
            return
        }
        Task { @MainActor in
            await run(server: s)
            task.setTaskCompleted(success: true)
        }
    }

    // MARK: - 界面数据

    private func paint(_ s: TallySnap) {
        doneNow = s.done
        uploaded = s.uploaded
        skipped = s.skipped
        failed = s.failed
        if !s.current.isEmpty { current = s.current }
        hint = s.hint
        failedNames = s.failedNames
        failReason = s.error
        if s.fetchSec > 0 || s.upSec > 0 {
            detail = String(format: "上一张：取图 %.1fs · 上传 %.1fs", s.fetchSec, s.upSec)
        }

        let now = Date()
        let dt = now.timeIntervalSince(bytesMark.at)
        if dt >= 0.6 {
            let delta = Double(s.bytes - bytesMark.n)
            if delta >= 0, dt > 0 {
                let rate = delta / dt
                if rate >= 1024 * 1024 {
                    speedText = String(format: "%.1f MB/s", rate / 1048576)
                } else if rate >= 20 * 1024 {
                    speedText = String(format: "%.0f KB/s", rate / 1024)
                } else {
                    speedText = ""
                }
            }
            bytesMark = (now, s.bytes)
        }
        // ETA 用最近 90 秒的滑动窗口：从开工算总账会被开头 iCloud 下载那段拖成「还剩 625 小时」
        if s.done > 0 {
            doneHist.append((now, s.done))
            while doneHist.count > 2, now.timeIntervalSince(doneHist[0].at) > 90 {
                doneHist.removeFirst()
            }
            let first = doneHist[0]
            let dt = now.timeIntervalSince(first.at)
            if dt >= 20 {
                let rate = Double(s.done - first.n) / dt
                let remain = Double(max(0, progressTotal - s.done))
                if rate > 0, remain > 0 {
                    let sec = remain / rate
                    etaText = sec > 72 * 3600
                        ? "预计超过 3 天（取原图太慢，见下方提示）"
                        : "还剩约 " + Self.short(sec)
                } else {
                    etaText = s.uploaded + s.skipped > 0 ? "估算中…" : ""
                }
            }
        }
    }

    private func absorb(_ fresh: [String]) {
        guard !fresh.isEmpty else { return }
        for s in fresh { doneMirror.insert(s) }
        flush(force: false)
    }

    private func flush(force: Bool) {
        guard force || Date().timeIntervalSince(lastWrite) > 12 else { return }
        lastWrite = Date()
        UserDefaults.standard.set(Array(doneMirror), forKey: kDone)
    }

    private static func short(_ sec: Double) -> String {
        let s = Int(sec.rounded())
        if s < 60 { return "\(max(1, s)) 秒" }
        if s < 3600 { return "\(s / 60) 分钟" }
        return "\(s / 3600) 小时 \(s % 3600 / 60) 分"
    }

    // MARK: - 网络

    private static func albumURL(_ s: ServerConfig, _ path: String) -> URL {
        // token 里的 + / = 必须全部转义：服务端 parse_qs 会把 + 当空格
        let t = s.token.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""
        return URL(string: "http://\(s.host):\(s.albumPort)\(path)?t=\(t)")!
    }

    static func headerEnc(_ s: String) -> String {
        var cs = CharacterSet.alphanumerics
        cs.insert(charactersIn: "-._")
        return s.addingPercentEncoding(withAllowedCharacters: cs) ?? s
    }

    /// 服务端按内容判重：单张问一次，几毫秒，换来的是一张图都不用白传
    private static func check(server: ServerConfig, name: String, size: Int,
                              taken: Int, sha1: String) async -> Bool {
        do {
            let body = try JSONSerialization.data(withJSONObject: [
                "items": [["name": name, "size": size, "taken": taken, "sha1": sha1]],
            ])
            var req = URLRequest(url: albumURL(server, "/api/backup/check"))
            req.httpMethod = "POST"
            req.timeoutInterval = 20
            req.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
            req.httpBody = body
            let (data, resp) = try await URLSession.shared.data(for: req)
            guard let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                return false
            }
            let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            let arr = obj?["have"] as? [Int] ?? []
            return arr.contains(0)
        } catch {
            return false          // 查不了重就当没有，上传时 X-Sha1 还会再兜一次
        }
    }

    /// 返回 true 表示服务端说这个内容已经有了（重复）
    private static func upload(server: ServerConfig, name: String,
                               data: Data, sha1: String) async throws -> Bool {
        var req = URLRequest(url: albumURL(server, "/api/upload"))
        req.httpMethod = "POST"
        req.timeoutInterval = 180
        req.setValue(headerEnc(name), forHTTPHeaderField: "X-Filename")
        req.setValue(headerEnc("手机备份/" + deviceName()), forHTTPHeaderField: "X-Dir")
        req.setValue(sha1, forHTTPHeaderField: "X-Sha1")
        req.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        req.httpBody = data

        let (body, resp) = try await URLSession.shared.data(for: req)
        guard let http = resp as? HTTPURLResponse else { throw LmiError("服务器没有响应") }
        if http.statusCode == 401 { throw LmiError("账号或密码不对") }
        guard (200..<300).contains(http.statusCode) else {
            if let o = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any],
               let e = o["error"] as? String { throw LmiError(e) }
            throw LmiError("上传失败 HTTP \(http.statusCode)")
        }
        if let o = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any],
           let dup = o["dup"] as? Bool, dup { return true }
        return false
    }

    private func report(server: ServerConfig, up: Int, skip: Int, fail: Int) async throws {
        let body = try JSONSerialization.data(withJSONObject: [
            "device": Self.deviceName(), "uploaded": up, "skipped": skip, "failed": fail,
        ])
        var req = URLRequest(url: Self.albumURL(server, "/api/backup/report"))
        req.httpMethod = "POST"
        req.timeoutInterval = 20
        req.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        req.httpBody = body
        _ = try? await URLSession.shared.data(for: req)
    }

    // MARK: - 流水线

    /// 4 路并行：每路自己「取图 → 算指纹 → 查重 → 上传」，互相不排队。
    /// 原来是一批 20 张先全部取完再统一查重上传，取图那一段完全是串行的。
    private static func pipeline(_ todo: [PHAsset], server: ServerConfig,
                                 tally: Tally, flag: Flag) async {
        let cursor = Cursor(todo.count)
        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<kBackupWorkers {
                group.addTask {
                    while !flag.value && !Task.isCancelled {
                        guard let i = await cursor.take() else { break }
                        if flag.value || Task.isCancelled { break }
                        await transfer(todo[i], server: server, tally: tally, flag: flag)
                    }
                }
            }
            await group.waitForAll()
        }
    }

    private static func transfer(_ a: PHAsset, server: ServerConfig,
                                 tally: Tally, flag: Flag) async {
        let res = resource(a)
        let name: String = {
            if let n = res?.originalFilename, !n.isEmpty { return n }
            return fallbackName(a)
        }()
        await tally.begin(name)
        if flag.value || Task.isCancelled { return }

        // 1) 取原文件（iCloud 照片会触发下载，进度回传给界面）
        let throttle = HintThrottle()
        let t0 = Date()
        let data = await originalData(a, resource: res, timeout: kFetchTimeout) { p in
            guard throttle.allow() else { return }
            let pct = Int(max(0, min(1, p)) * 100)
            Task { await tally.setHint("正在从 iCloud 下载 \(pct)%") }
        }
        let fetchSec = Date().timeIntervalSince(t0)
        guard let d = data, !d.isEmpty else {
            await tally.addFail(name: name, why: "取不到原图（iCloud 没下下来或超时）")
            return
        }
        if flag.value || Task.isCancelled { return }

        // 2) 指纹 + 问服务端有没有
        let sha = sha1Hex(d)
        let taken = Int(a.creationDate?.timeIntervalSince1970 ?? 0)
        let sig = LmiBackup.sig(a)
        if await check(server: server, name: name, size: d.count, taken: taken, sha1: sha) {
            await tally.addSkip(sig: sig)
            return
        }
        if flag.value || Task.isCancelled { return }

        // 3) 上传
        let t1 = Date()
        do {
            let dup = try await upload(server: server, name: name, data: d, sha1: sha)
            await tally.addOk(dup: dup, bytes: dup ? 0 : Int64(d.count), sig: sig,
                              fetch: fetchSec, up: Date().timeIntervalSince(t1))
        } catch {
            await tally.addFail(name: name,
                                why: (error as? LmiError)?.message ?? "上传失败")
        }
    }

    // MARK: - 相册读数

    static func collectAssets() async -> [PHAsset] {
        await Task.detached(priority: .utility) {
            let opt = PHFetchOptions()
            opt.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: true)]
            let res = PHAsset.fetchAssets(with: opt)
            var arr: [PHAsset] = []
            arr.reserveCapacity(res.count)
            res.enumerateObjects { a, _, _ in
                if a.mediaType == .image { arr.append(a) }
            }
            return arr
        }.value
    }

    /// 这张照片在相册里对应哪个文件。
    /// 编辑过的照片会同时有 `.photo`（原始拍摄文件）和 `.fullSizePhoto`（套了裁剪/滤镜的成片），
    /// 备份要的是「你在相册里看到的那一版」，所以优先 fullSizePhoto。
    static func resource(_ a: PHAsset) -> PHAssetResource? {
        let all = PHAssetResource.assetResources(for: a)
        return all.first { $0.type == .fullSizePhoto }
            ?? all.first { $0.type == .photo }
            ?? all.first
    }

    static func sig(_ a: PHAsset) -> String {
        let d = a.modificationDate ?? a.creationDate ?? Date(timeIntervalSince1970: 0)
        return "\(a.localIdentifier)|\(a.pixelWidth)x\(a.pixelHeight)|\(Int(d.timeIntervalSince1970))"
    }

    static func fallbackName(_ a: PHAsset) -> String {
        "IMG_\(a.localIdentifier.replacingOccurrences(of: "/", with: "_").prefix(12)).jpg"
    }

    static func deviceName() -> String {
        var n = UIDevice.current.name.trimmingCharacters(in: .whitespacesAndNewlines)
        n = n.replacingOccurrences(of: " ", with: "")
        n = n.replacingOccurrences(of: "的", with: "-")
        let ok = n.unicodeScalars.filter {
            CharacterSet.alphanumerics.contains($0) || $0 == "-" || $0 == "_"
                || ($0.value >= 0x4E00 && $0.value <= 0x9FA5)
        }
        n = String(String.UnicodeScalarView(ok))
        if n.isEmpty { n = UIDevice.current.model }
        return n.count > 24 ? String(n.prefix(24)) : n
    }

    // MARK: - 取原文件

    /// 直接从相册存的那份文件读（`PHAssetResourceManager`），不重新解码编码 ——
    /// 比 `requestImageDataAndOrientation` 快，拿到的字节也和原文件一字不差。
    static func originalData(_ a: PHAsset, resource: PHAssetResource?,
                                         timeout: TimeInterval,
                                         progress: (@Sendable (Double) -> Void)?) async -> Data? {
        if let r = resource,
           let d = await resourceData(r, timeout: timeout, progress: progress), !d.isEmpty {
            return d
        }
        // 资源通道失败（极少见，比如资源被系统回收）再走一次 ImageIO，别在同一张上耗两倍时间
        return await imageData(a, timeout: max(8, timeout * 0.5), progress: progress)
    }

    private static func resourceData(_ r: PHAssetResource, timeout: TimeInterval,
                                     progress: (@Sendable (Double) -> Void)?) async -> Data? {
        await withCheckedContinuation { (cont: CheckedContinuation<Data?, Never>) in
            let once = Once()
            let chunks = Chunks()
            let opt = PHAssetResourceRequestOptions()
            opt.isNetworkAccessAllowed = true
            if let progress { opt.progressHandler = { p in progress(p) } }
            // 这个方法有两个闭包参数，尾随闭包会被绑到 dataReceivedHandler 上，
            // 所以两个都写名字：分片攒起来，收尾时一次性交给调用方。
            let id = PHAssetResourceManager.default().requestData(
                for: r, options: opt,
                dataReceivedHandler: { piece in chunks.add(piece) },
                completionHandler: { _ in
                    if once.fire() { cont.resume(returning: chunks.take()) }
                })
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeout) {
                if once.fire() {
                    PHAssetResourceManager.default().cancelDataRequest(id)
                    cont.resume(returning: nil)
                }
            }
        }
    }

    /// 兜底：资源读不出来时走原来的 ImageIO 通道
    private static func imageData(_ a: PHAsset, timeout: TimeInterval,
                                  progress: (@Sendable (Double) -> Void)?) async -> Data? {
        await withCheckedContinuation { (cont: CheckedContinuation<Data?, Never>) in
            let once = Once()
            let opt = PHImageRequestOptions()
            opt.isNetworkAccessAllowed = true
            opt.deliveryMode = .highQualityFormat
            opt.version = .current
            opt.resizeMode = .none
            if let progress { opt.progressHandler = { p, _, _, _ in progress(p) } }
            let id = PHImageManager.default().requestImageDataAndOrientation(for: a, options: opt) {
                data, _, _, _ in
                if once.fire() { cont.resume(returning: data) }
            }
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeout) {
                if once.fire() {
                    PHImageManager.default().cancelImageRequest(id)
                    cont.resume(returning: nil)
                }
            }
        }
    }

    static func sha1Hex(_ d: Data) -> String {
        Insecure.SHA1.hash(data: d).map { String(format: "%02x", $0) }.joined()
    }

    static func onWifi() -> Bool {
        NetworkWatch.shared.isWifi
    }
}

// MARK: - 并发参数

/// 同时跑的张数。4 路已经能喂满家里 Wi-Fi，再多会跟 NAS 端 SQLite 抢锁，
/// 而且每路手里攥着一张原图，内存也上去了。
private let kBackupWorkers = 4
/// 单张取图上限。iCloud 照片要先下原文件，给宽一点，但不能无限等 ——
/// 超时就跳过，下次再补，绝不让一张卡住整轮。
private let kFetchTimeout: TimeInterval = 25

// MARK: - 并发小工具

private final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var v = false
    var value: Bool {
        lock.lock()
        defer { lock.unlock() }
        return v
    }
    func raise() {
        lock.lock()
        v = true
        lock.unlock()
    }
}

private actor Cursor {
    private var next = 0
    private let total: Int
    init(_ total: Int) { self.total = total }
    func take() -> Int? {
        guard next < total else { return nil }
        let v = next
        next += 1
        return v
    }
}

private final class HintThrottle: @unchecked Sendable {
    private let lock = NSLock()
    private var last = Date.distantPast
    func allow() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        let now = Date()
        if now.timeIntervalSince(last) < 0.5 { return false }
        last = now
        return true
    }
}

private struct TallySnap {
    var done = 0
    var uploaded = 0
    var skipped = 0
    var failed = 0
    var bytes: Int64 = 0
    var elapsed: Double = 0
    var current = ""
    var hint = ""
    var failedNames: [String] = []
    var fetchSec = 0.0
    var upSec = 0.0
    var error = ""
}

private actor Tally {
    private let started = Date()
    private var done = 0, uploaded = 0, skipped = 0, failed = 0
    private var bytes: Int64 = 0
    private var current = "", hint = ""
    private var failedNames: [String] = []
    private var fetchSec = 0.0, upSec = 0.0
    private var lastError = ""
    private var doneSet: Set<String>
    private var fresh: [String] = []

    init(doneSet: Set<String>) { self.doneSet = doneSet }

    func begin(_ name: String) {
        current = name
        hint = ""
    }

    func setHint(_ s: String) { hint = s }

    func addOk(dup: Bool, bytes n: Int64, sig: String, fetch: Double, up: Double) {
        done += 1
        if dup {
            skipped += 1
        } else {
            uploaded += 1
            bytes += n
        }
        fetchSec = fetch
        upSec = up
        remember(sig)
    }

    func addSkip(sig: String) {
        done += 1
        skipped += 1
        remember(sig)
    }

    func addFail(name: String, why: String) {
        done += 1
        failed += 1
        lastError = why
        if failedNames.count < 30 { failedNames.append(name) }
    }

    private func remember(_ sig: String) {
        if doneSet.insert(sig).inserted { fresh.append(sig) }
    }

    func takeFresh() -> [String] {
        let f = fresh
        fresh = []
        return f
    }

    func snap() -> TallySnap {
        var s = TallySnap()
        s.done = done
        s.uploaded = uploaded
        s.skipped = skipped
        s.failed = failed
        s.bytes = bytes
        s.elapsed = Date().timeIntervalSince(started)
        s.current = current
        s.hint = hint
        s.failedNames = failedNames
        s.fetchSec = fetchSec
        s.upSec = upSec
        s.error = lastError
        return s
    }
}

/// 网络类型观察：只在 Wi-Fi 下备份时用。
/// 刚启动那一瞬间路径还没就绪，默认当成 Wi-Fi，宁可先跑也不把备份卡死。
final class NetworkWatch {
    static let shared = NetworkWatch()
    private let monitor = NWPathMonitor()
    private(set) var isWifi = true

    private init() {
        monitor.pathUpdateHandler = { [weak self] p in
            self?.isWifi = p.usesInterfaceType(.wifi) || p.usesInterfaceType(.wiredEthernet)
        }
        monitor.start(queue: DispatchQueue.global(qos: .utility))
    }
}

/// `PHAssetResourceManager.requestData` 是分片回调的，这里把分片攒成一整块 Data
private final class Chunks: @unchecked Sendable {
    private var buf = Data()
    private var closed = false
    private let lock = NSLock()

    func add(_ piece: Data) {
        lock.lock()
        defer { lock.unlock() }
        if !closed { buf.append(piece) }
    }

    /// 取走已收到的全部字节，之后不再接收（超时后再来的分片直接丢掉）
    func take() -> Data {
        lock.lock()
        defer { lock.unlock() }
        closed = true
        let d = buf
        buf = Data()
        return d
    }
}

/// 取图的回调可能来多次（先缩略图再原图、超时后再来一次），保证只收第一次
private final class Once: @unchecked Sendable {
    private var done = false
    private let lock = NSLock()

    /// 返回 true 表示这次抢到了，可以继续 resume
    @discardableResult
    func fire() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if done { return false }
        done = true
        return true
    }
}
