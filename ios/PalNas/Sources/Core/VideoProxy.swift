import Foundation
import Network

/// 本机 127.0.0.1 视频代理：VLC 只跟本机要数据；代理向 NAS 取一次流，
/// 同一份数据同时回给 VLC 并写入缓存，不额外下载、不占双倍带宽。
final class LocalVideoProxy {
    private let queue = DispatchQueue(label: "com.palnas.video.proxy")
    private let store: VideoCacheStore
    private var listener: NWListener?
    private var connections: [ObjectIdentifier: ProxyConnection] = [:]
    private var remotes: [Int: URL] = [:]
    private let remoteLock = NSLock()
    private var started = false
    var onState: ((Int, Int64, Int64, Bool) -> Void)?
    /// 监听器在就绪后失效（切后台/锁屏被系统回收等）时回调，交给 VideoCacheManager 清端口并重建
    var onFailure: (() -> Void)?

    init(store: VideoCacheStore) {
        self.store = store
    }

    func setRemote(id: Int, remote: URL) {
        remoteLock.lock()
        remotes[id] = remote
        remoteLock.unlock()
    }

    func remote(id: Int) -> URL? {
        remoteLock.lock()
        defer { remoteLock.unlock() }
        return remotes[id]
    }

    func start(completion: @escaping (UInt16?) -> Void) {
        queue.async {
            guard !self.started else {
                completion(nil)
                return
            }
            self.started = true
            do {
                let params = NWParameters.tcp
                params.allowLocalEndpointReuse = true
                let l = try NWListener(using: params)
                self.listener = l
                var reported = false
                l.stateUpdateHandler = { [weak self, weak l] state in
                    guard let self, let l else { return }
                    switch state {
                    case .ready:
                        if !reported {
                            reported = true
                            completion(l.port?.rawValue)
                        }
                    case .failed, .cancelled:
                        self.queue.async {
                            guard self.listener === l else { return }
                            self.listener = nil
                            self.started = false
                            if !reported {
                                reported = true
                                completion(nil)
                            } else {
                                self.onFailure?()
                            }
                        }
                    default:
                        break
                    }
                }
                l.newConnectionHandler = { [weak self] conn in
                    self?.accept(conn)
                }
                l.start(queue: self.queue)
            } catch {
                completion(nil)
            }
        }
    }

    /// 重建监听器：先丢掉旧监听和旧连接，再重新绑定端口。用于后台恢复/连续播放失败后的整链路恢复。
    func restart(completion: @escaping (UInt16?) -> Void) {
        queue.async {
            let old = self.listener
            self.listener = nil
            old?.stateUpdateHandler = nil
            old?.cancel()
            let all = Array(self.connections.values)
            self.connections.removeAll()
            for c in all { c.abort() }
            self.started = false
            self.start(completion: completion)
        }
    }

    func cancelAll() {
        queue.sync {
            let all = Array(connections.values)
            connections.removeAll()
            for c in all { c.abort() }
        }
    }

    func cancel(id: Int) {
        queue.sync {
            let hit = connections.values.filter { $0.mediaId == id }
            for c in hit {
                connections.removeValue(forKey: ObjectIdentifier(c))
                c.abort()
            }
        }
    }

    private func accept(_ conn: NWConnection) {
        let c = ProxyConnection(connection: conn, store: store, queue: queue) { [weak self] id in
            self?.remote(id: id)
        }
        c.onState = onState
        connections[ObjectIdentifier(c)] = c
        c.onFinished = { [weak self, weak c] in
            guard let self, let c else { return }
            self.queue.async {
                self.connections.removeValue(forKey: ObjectIdentifier(c))
            }
        }
        c.start()
    }
}

private final class ProxyConnection: NSObject, URLSessionDataDelegate {
    private let connection: NWConnection
    private let store: VideoCacheStore
    private let queue: DispatchQueue
    private let lookupRemote: (Int) -> URL?
    var onState: ((Int, Int64, Int64, Bool) -> Void)?
    var onFinished: (() -> Void)?

    private(set) var mediaId = 0
    private var remote: URL?
    private var finished = false

    private var buffer = Data()
    private var isHead = false
    private var clientRangeHeader: String?
    private var reqStart: Int64 = 0
    private var reqEnd: Int64 = 0
    private var total: Int64 = 0
    private var headersSent = false
    private var sendUnknownHeaders = false

    private var upstreamSession: URLSession?
    private var upstreamTask: URLSessionDataTask?
    private var upstreamDone = false
    private var upstreamSuspended = false
    private var incomingOffset: Int64 = 0
    private var discard: Int64 = 0

    private var pending: [Data] = []
    private var pendingBytes: Int64 = 0
    private var sending = false
    private var lastPublishAt: TimeInterval = 0

    init(connection: NWConnection, store: VideoCacheStore, queue: DispatchQueue,
         lookupRemote: @escaping (Int) -> URL?) {
        self.connection = connection
        self.store = store
        self.queue = queue
        self.lookupRemote = lookupRemote
        super.init()
    }

    func start() {
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .failed, .cancelled:
                self?.finish()
            default:
                break
            }
        }
        connection.start(queue: queue)
        receiveRequest()
    }

    func abort() {
        finish()
    }

    // MARK: - HTTP 请求解析

    private func receiveRequest() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            if let data { self.buffer.append(data) }
            if let end = self.buffer.range(of: Data([13, 10, 13, 10])) {
                let head = self.buffer.subdata(in: 0..<end.upperBound)
                self.handleRequest(head)
            } else if isComplete || error != nil || self.buffer.count > 65536 {
                self.finish()
            } else {
                self.receiveRequest()
            }
        }
    }

    private func handleRequest(_ head: Data) {
        let text = String(data: head, encoding: .utf8) ?? ""
        let lines = text.components(separatedBy: "\r\n")
        guard let first = lines.first else {
            sendError(400, "Bad Request")
            return
        }
        let parts = first.split(separator: " ").map { String($0) }
        guard parts.count >= 2 else {
            sendError(400, "Bad Request")
            return
        }
        let method = parts[0].uppercased()
        let path = parts[1]
        guard let id = parseMediaId(path), let url = lookupRemote(id) else {
            sendError(404, "Not Found")
            return
        }
        mediaId = id
        remote = url
        isHead = method == "HEAD"

        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let idx = line.firstIndex(of: ":") else { continue }
            let k = line[..<idx].trimmingCharacters(in: .whitespaces).lowercased()
            let v = line[line.index(after: idx)...].trimmingCharacters(in: .whitespaces)
            headers[k] = v
        }
        clientRangeHeader = headers["range"]
        handleMediaRequest()
    }

    private func parseMediaId(_ path: String) -> Int? {
        let clean = path.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false).first.map { String($0) } ?? path
        let comps = clean.split(separator: "/").map { String($0) }
        guard comps.count >= 2, comps[0] == "video", let id = Int(comps[1]) else { return nil }
        return id
    }

    private func handleMediaRequest() {
        guard let remote else { finish(); return }
        let snap = store.snapshot(id: mediaId)

        if isHead {
            if let s = snap {
                sendResponseHeaders(status: 200, contentType: s.contentType,
                                    contentLength: s.total, contentRange: nil)
                finish()
            } else {
                probeHead(remote: remote)
            }
            return
        }

        if let s = snap, s.total > 0 {
            total = s.total
            guard let range = resolveRange(clientRangeHeader, total: s.total) else {
                sendError(416, "Range Not Satisfiable", contentRange: "bytes */\(s.total)")
                return
            }
            reqStart = range.start
            reqEnd = range.end
            let partial = clientRangeHeader != nil
            sendResponseHeaders(status: partial ? 206 : 200,
                                contentType: s.contentType,
                                contentLength: range.end - range.start + 1,
                                contentRange: partial ? "bytes \(range.start)-\(range.end)/\(s.total)" : nil)
            headersSent = true
            serveRange(range.start, range.end)
        } else {
            // 没缓存过：先问远端要响应头，拿到总大小后再回给 VLC
            sendUnknownHeaders = true
            startUpstream(requestedStart: 0, requestedEnd: nil, rangeHeaderOverride: clientRangeHeader)
        }
    }

    private func resolveRange(_ header: String?, total: Int64) -> (start: Int64, end: Int64)? {
        guard let header, !header.isEmpty else { return (0, total - 1) }
        let trimmed = header.trimmingCharacters(in: .whitespaces)
        guard trimmed.lowercased().hasPrefix("bytes=") else { return (0, total - 1) }
        let spec = trimmed.dropFirst(6).split(separator: ",").first.map { String($0) } ?? ""
        let parts = spec.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 2 else { return nil }
        let a = parts[0].trimmingCharacters(in: .whitespaces)
        let b = parts[1].trimmingCharacters(in: .whitespaces)
        if a.isEmpty {
            guard let n = Int64(b), n > 0 else { return nil }
            return (max(0, total - n), total - 1)
        }
        guard let start = Int64(a), start >= 0, start < total else { return nil }
        guard let endPart = b.isEmpty ? total - 1 : Int64(b) else { return nil }
        let end = min(total - 1, endPart)
        guard end >= start else { return nil }
        return (start, end)
    }

    // MARK: - 响应头

    private func sendResponseHeaders(status: Int, contentType: String,
                                     contentLength: Int64, contentRange: String?) {
        let reason = status == 206 ? "Partial Content" : (status == 200 ? "OK" : "Error")
        var lines = [
            "HTTP/1.1 \(status) \(reason)",
            "Content-Type: \(contentType)",
            "Content-Length: \(contentLength)",
            "Accept-Ranges: bytes",
            "Connection: close",
            "Cache-Control: no-store",
        ]
        if let contentRange {
            lines.append("Content-Range: \(contentRange)")
        }
        let head = (lines.joined(separator: "\r\n") + "\r\n\r\n").data(using: .utf8) ?? Data()
        connection.send(content: head, completion: .contentProcessed { [weak self] error in
            self?.queue.async {
                if error != nil { self?.finish() }
            }
        })
    }

    private func sendError(_ status: Int, _ reason: String, contentRange: String? = nil) {
        let body = "\(status) \(reason)".data(using: .utf8) ?? Data()
        var lines = [
            "HTTP/1.1 \(status) \(reason)",
            "Content-Type: text/plain; charset=utf-8",
            "Content-Length: \(body.count)",
            "Connection: close",
        ]
        if let contentRange { lines.append("Content-Range: \(contentRange)") }
        let head = (lines.joined(separator: "\r\n") + "\r\n\r\n").data(using: .utf8) ?? Data()
        connection.send(content: head + body, completion: .contentProcessed { [weak self] _ in
            self?.queue.async { self?.finish() }
        })
    }

    private func probeHead(remote: URL) {
        var req = URLRequest(url: remote)
        req.httpMethod = "HEAD"
        req.cachePolicy = .reloadIgnoringLocalCacheData
        req.timeoutInterval = 15
        Task { [weak self] in
            var len: Int64 = 0
            var ct = "video/mp4"
            var ok = false
            do {
                let (_, resp) = try await URLSession.shared.data(for: req)
                if let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode) {
                    ct = http.value(forHTTPHeaderField: "Content-Type") ?? ct
                    if http.expectedContentLength > 0 {
                        len = http.expectedContentLength
                        ok = true
                    }
                }
            } catch {}
            self?.queue.async {
                guard let self, !self.finished else { return }
                if ok {
                    self.sendResponseHeaders(status: 200, contentType: ct,
                                             contentLength: len, contentRange: nil)
                    self.finish()
                } else {
                    // 不能回 Content-Length: 0，VLC 会直接判定片子打不开；明确回 502 让它走失败恢复
                    self.sendError(502, "Bad Gateway")
                }
            }
        }
    }

    // MARK: - 从缓存/远端拼接输出

    private func serveRange(_ cur: Int64, _ end: Int64) {
        guard !finished else { return }
        if cur > end {
            finish()
            return
        }
        if let cachedEnd = store.contiguousEnd(id: mediaId, from: cur), cachedEnd > cur {
            let stop = min(cachedEnd, end + 1)
            streamCached(from: cur, to: stop) { [weak self] in
                self?.serveRange(stop, end)
            }
        } else {
            // 这段不在缓存里：向 NAS 取这一段，边回给 VLC 边写缓存
            startUpstream(requestedStart: cur, requestedEnd: end, rangeHeaderOverride: nil)
        }
    }

    private func streamCached(from: Int64, to: Int64, completion: @escaping () -> Void) {
        var pos = from
        func step() {
            guard !finished else { return }
            if pos >= to {
                completion()
                return
            }
            let want = Int(min(262144, to - pos))
            guard let chunk = store.read(id: mediaId, offset: pos, length: want), !chunk.isEmpty else {
                finish()
                return
            }
            pos += Int64(chunk.count)
            sending = true
            connection.send(content: chunk, completion: .contentProcessed { [weak self] error in
                self?.queue.async {
                    guard let self else { return }
                    self.sending = false
                    if error != nil || self.finished {
                        self.finish()
                        return
                    }
                    step()
                }
            })
        }
        step()
    }

    // MARK: - 远端取流

    private func startUpstream(requestedStart: Int64, requestedEnd: Int64?, rangeHeaderOverride: String?) {
        guard let remote else { finish(); return }
        upstreamDone = false
        upstreamSuspended = false
        pending.removeAll()
        pendingBytes = 0
        sending = false

        var req = URLRequest(url: remote)
        req.cachePolicy = .reloadIgnoringLocalCacheData
        req.timeoutInterval = 60
        if let override = rangeHeaderOverride, !override.isEmpty {
            req.setValue(override, forHTTPHeaderField: "Range")
        } else if let end = requestedEnd {
            req.setValue("bytes=\(requestedStart)-\(end)", forHTTPHeaderField: "Range")
        } else {
            req.setValue("bytes=\(requestedStart)-", forHTTPHeaderField: "Range")
        }

        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 60
        cfg.timeoutIntervalForResource = 7 * 24 * 3600
        cfg.httpMaximumConnectionsPerHost = 1
        let s = URLSession(configuration: cfg, delegate: self, delegateQueue: nil)
        upstreamSession = s
        let t = s.dataTask(with: req)
        upstreamTask = t
        t.resume()
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask,
                    didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        queue.async {
            self.handleUpstreamResponse(response)
            completionHandler(self.finished ? .cancel : .allow)
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        queue.async {
            self.handleUpstreamData(data)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        queue.async {
            self.handleUpstreamComplete(error)
        }
    }

    private func failUpstream(status: Int = 502, _ reason: String = "Bad Gateway") {
        if headersSent || !sendUnknownHeaders {
            finish()
        } else {
            sendUnknownHeaders = false
            sendError(status, reason)
        }
    }

    private func handleUpstreamResponse(_ response: URLResponse) {
        guard !finished else { return }
        guard let http = response as? HTTPURLResponse else { failUpstream(); return }
        let status = http.statusCode
        guard (200..<300).contains(status) else { failUpstream(); return }

        let ct = http.value(forHTTPHeaderField: "Content-Type")
            ?? store.snapshot(id: mediaId)?.contentType ?? "video/mp4"
        let rangeValue = http.value(forHTTPHeaderField: "Content-Range")
        var upStart: Int64 = 0
        var upEnd: Int64 = 0
        var upTotal: Int64 = 0

        if status == 206, let rangeValue, let p = parseContentRange(rangeValue) {
            upStart = p.start
            upEnd = p.end
            upTotal = p.total
        } else {
            upStart = 0
            if let s = store.snapshot(id: mediaId) {
                upTotal = s.total
            } else if http.expectedContentLength > 0 {
                upTotal = http.expectedContentLength
            }
            upEnd = upTotal > 0 ? upTotal - 1 : 0
        }
        guard upTotal > 0 else { failUpstream(); return }
        total = upTotal

        if sendUnknownHeaders {
            sendUnknownHeaders = false
            let partial = clientRangeHeader != nil
            let length = max(0, upEnd - upStart + 1)
            sendResponseHeaders(status: partial ? 206 : 200,
                                contentType: ct,
                                contentLength: length,
                                contentRange: partial ? "bytes \(upStart)-\(upEnd)/\(upTotal)" : nil)
            headersSent = true
            reqStart = upStart
            reqEnd = upEnd
        } else {
            guard upTotal == total else {
                // 远端文件大小跟缓存记录不一致（片源被替换），这条旧缓存作废
                finish()
                return
            }
        }

        guard store.prepare(id: mediaId, total: upTotal, contentType: ct) else {
            finish()
            return
        }
        incomingOffset = upStart
        discard = upStart < reqStart ? (reqStart - upStart) : 0
        publish(cached: store.snapshot(id: mediaId)?.cachedBytes ?? 0, total: upTotal, active: true, force: true)
    }

    private func parseContentRange(_ value: String) -> (start: Int64, end: Int64, total: Int64)? {
        let parts = value.split(separator: " ").map { String($0) }
        guard parts.count == 2, parts[0].lowercased() == "bytes" else { return nil }
        let nums = parts[1].split(separator: "/").map { String($0) }
        guard nums.count == 2, let total = Int64(nums[1]) else { return nil }
        let se = nums[0].split(separator: "-").map { String($0) }
        guard se.count == 2, let start = Int64(se[0]), let end = Int64(se[1]) else { return nil }
        return (start, end, total)
    }

    private func handleUpstreamData(_ data: Data) {
        guard !finished else { return }
        let oldOffset = incomingOffset
        incomingOffset += Int64(data.count)

        var chunk = data
        var offset = oldOffset
        if discard > 0 {
            let drop = Int(min(discard, Int64(chunk.count)))
            discard -= Int64(drop)
            if drop >= chunk.count { return }
            chunk = chunk.subdata(in: drop..<chunk.count)
            offset += Int64(drop)
        }
        guard !chunk.isEmpty else { return }

        if reqEnd >= reqStart {
            let maxEnd = reqEnd + 1
            if offset >= maxEnd { return }
            if offset + Int64(chunk.count) > maxEnd {
                let keep = Int(maxEnd - offset)
                chunk = Data(chunk.prefix(keep))
            }
        }
        guard !chunk.isEmpty else { return }

        if let res = store.recordWrite(id: mediaId, offset: offset, data: chunk) {
            publish(cached: res.cached, total: res.total, active: true, force: false)
        }
        enqueueBody(chunk)
    }

    private func handleUpstreamComplete(_ error: Error?) {
        guard !finished else { return }
        if error != nil, !headersSent, sendUnknownHeaders {
            // 上游还没回响应头就出错：明确回 502，别让 VLC 收到空连接后只报一句“打不开”
            sendUnknownHeaders = false
            sendError(502, "Bad Gateway")
            return
        }
        upstreamDone = true
        store.flush(id: mediaId)
        if pending.isEmpty && !sending {
            finish()
        }
    }

    // MARK: - 回发与背压

    private func enqueueBody(_ data: Data) {
        pending.append(data)
        pendingBytes += Int64(data.count)
        if pendingBytes > 4 * 1024 * 1024, !upstreamSuspended, let t = upstreamTask,
           t.state == .running {
            upstreamSuspended = true
            t.suspend()
        }
        pump()
    }

    private func pump() {
        guard !finished else { return }
        if sending { return }
        guard !pending.isEmpty else {
            if upstreamDone { finish() }
            return
        }
        let chunk = pending.removeFirst()
        sending = true
        connection.send(content: chunk, completion: .contentProcessed { [weak self] error in
            self?.queue.async {
                guard let self else { return }
                self.sending = false
                self.pendingBytes = max(0, self.pendingBytes - Int64(chunk.count))
                if error != nil {
                    self.finish()
                    return
                }
                if self.upstreamSuspended, self.pendingBytes < 1024 * 1024, let t = self.upstreamTask {
                    self.upstreamSuspended = false
                    if t.state == .suspended { t.resume() }
                }
                self.pump()
            }
        })
    }

    private func publish(cached: Int64, total: Int64, active: Bool, force: Bool) {
        let now = Date().timeIntervalSinceReferenceDate
        if !force, now - lastPublishAt < 0.4 { return }
        lastPublishAt = now
        onState?(mediaId, cached, total, active)
    }

    private func finish() {
        guard !finished else { return }
        finished = true
        store.flush(id: mediaId)
        if let s = store.snapshot(id: mediaId), s.cachedBytes > 0 {
            onState?(mediaId, s.cachedBytes, s.total, false)
        } else if mediaId > 0 {
            onState?(mediaId, 0, 0, false)
        }
        if let t = upstreamTask {
            if t.state == .suspended { t.resume() }
            t.cancel()
        }
        upstreamTask = nil
        upstreamSession?.invalidateAndCancel()
        upstreamSession = nil
        // 先发 FIN（空 finalMessage），让最后一个数据块完整送达再关连接；1 秒兜底强制关闭
        let conn = connection
        conn.send(content: nil, contentContext: .finalMessage, isComplete: true,
                  completion: .contentProcessed { _ in conn.cancel() })
        queue.asyncAfter(deadline: .now() + 1) { conn.cancel() }
        onFinished?()
    }
}
