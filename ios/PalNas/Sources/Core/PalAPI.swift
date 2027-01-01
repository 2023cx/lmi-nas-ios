import Foundation

struct PalError: LocalizedError {
    let message: String
    init(_ m: String) { message = m }
    var errorDescription: String? { message }
}

enum PalPort {
    case web, album, video, pan, parse, link
}

/// 五个服务的统一客户端。
/// 鉴权方式：服务端所有接口都认 `?t=base64(user:pass)`（见各服务 check_auth / _authed），
/// 所以不需要维护 cookie，也不用给图片、视频单独加 header。
struct PalAPI {
    let server: ServerConfig

    init(_ server: ServerConfig) { self.server = server }

    // MARK: - URL 拼装

    /// Base64 里的 + / = 必须转义，否则服务端 parse_qs 会把 + 当空格
    private func esc(_ s: String) -> String {
        s.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? s
    }

    private func portNumber(_ port: PalPort) -> Int {
        switch port {
        case .web: return server.port
        case .album: return server.albumPort
        case .video: return server.videoPort
        case .pan: return server.panPort
        case .parse: return server.parsePort
        case .link: return server.linkPort
        }
    }

    /// link=true：地址要交给图片加载器等直接请求、加不了认证头，鉴权只能放在 ?t= 里
    ///（需要服务端跳转时保留查询参数的版本）
    private func url(_ port: PalPort, _ rawPath: String,
                     _ query: [String: String] = [:], auth: Bool = true, link: Bool = false) -> URL? {
        let parts = rawPath.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)
        let path = String(parts[0])
        var items: [String] = []
        if parts.count == 2, !parts[1].isEmpty { items.append(String(parts[1])) }
        for (k, v) in query { items.append("\(k)=\(esc(v))") }
        // 控制台（80 端口）的接口请求不能带 ?t=：老版本服务端见到 t 会 302 跳到不带查询串的地址，
        // /api/files?path=… 的 path 就丢了（表现为点不进文件夹）。这类请求改用 Authorization 头。
        if auth && (link || port != .web) { items.append("t=\(esc(server.token))") }
        let qs = items.isEmpty ? "" : "?" + items.joined(separator: "&")
        return URL(string: "http://\(server.host):\(portNumber(port))\(path)\(qs)")
    }

    /// 控制台接口的鉴权：t 本身就是 Base64(user:pass)，可直接当 Basic 凭据
    private func authorize(_ req: inout URLRequest, _ port: PalPort, auth: Bool) {
        guard auth, port == .web else { return }
        req.setValue("Basic \(server.token)", forHTTPHeaderField: "Authorization")
    }

    // MARK: - 传输

    private func send(_ req: URLRequest, timeout: TimeInterval = 20) async throws -> Data {
        var req = req
        req.timeoutInterval = timeout
        req.cachePolicy = .reloadIgnoringLocalCacheData
        do {
            let (data, resp) = try await URLSession.shared.data(for: req)
            guard let http = resp as? HTTPURLResponse else { throw PalError("服务器没有响应") }
            if http.statusCode == 401 { throw PalError("账号或密码不对，请重新登录") }
            guard (200..<300).contains(http.statusCode) else {
                if let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                   let msg = obj["error"] as? String {
                    throw PalError(msg)
                }
                throw PalError("服务器返回 \(http.statusCode)")
            }
            return data
        } catch let e as PalError {
            throw e
        } catch {
            throw PalError("连不上 \(server.host)：\(error.localizedDescription)")
        }
    }

    private func get<T: Decodable>(_ type: T.Type, _ port: PalPort, _ path: String,
                                   _ query: [String: String] = [:], auth: Bool = true) async throws -> T {
        guard let u = url(port, path, query, auth: auth) else { throw PalError("地址不正确") }
        var req = URLRequest(url: u)
        authorize(&req, port, auth: auth)
        let data = try await send(req)
        do {
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            throw PalError("数据解析失败：\(error.localizedDescription)")
        }
    }

    private func post<T: Decodable>(_ type: T.Type, _ port: PalPort, _ path: String,
                                    _ body: [String: Any], auth: Bool = true,
                                    timeout: TimeInterval = 20,
                                    headers: [String: String] = [:]) async throws -> T {
        guard let u = url(port, path, auth: auth) else { throw PalError("地址不正确") }
        var req = URLRequest(url: u)
        req.httpMethod = "POST"
        authorize(&req, port, auth: auth)
        req.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        let data = try await send(req, timeout: timeout)
        do {
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            throw PalError("数据解析失败：\(error.localizedDescription)")
        }
    }

    // MARK: - 链接下载（pallink :8086）

    /// 人机验证过完，把通行证 Cookie 交给服务端存住（之后解析 / 下载都带着）
    func saveClearance(host: String, ua: String, cookies: [[String: String]]) async throws -> SimpleOK {
        try await post(SimpleOK.self, .link, "/api/clearance",
                       ["host": host, "ua": ua, "cookies": cookies])
    }

    // MARK: - 控制台（palweb）

    func status() async throws -> ServerStatus {
        try await get(ServerStatus.self, .web, "/api/status")
    }

    /// 电池保养：开关 / 最低最高阈值（省略的参数保持服务端现值）
    func batteryCare(on: Bool? = nil, low: Int? = nil, high: Int? = nil) async throws -> BatteryCareResp {
        var body: [String: Any] = [:]
        if let on = on { body["on"] = on }
        if let low = low { body["low"] = low }
        if let high = high { body["high"] = high }
        return try await post(BatteryCareResp.self, .web, "/api/battery/care", body)
    }

    /// 免鉴权，用来验证账号密码 + 判断是否还是默认密码
    func defaultCred() async throws -> DefaultCred {
        try await get(DefaultCred.self, .web, "/api/default_cred", auth: false)
    }

    func login() async throws -> SimpleOK {
        try await post(SimpleOK.self, .web, "/api/login",
                       ["user": server.user, "pass": server.password], auth: false)
    }

    func account() async throws -> AccountInfo {
        try await get(AccountInfo.self, .web, "/api/account")
    }

    func changeAccount(user: String, pass: String) async throws -> SimpleOK {
        try await post(SimpleOK.self, .web, "/api/account", ["user": user, "pass": pass])
    }

    // MARK: - NAS 系统（P0：电源 / 服务 / 共享 / 日志 / 恢复出厂）

    /// 重启或关机：action 只能是 reboot / shutdown
    func power(action: String) async throws -> ActionResp {
        try await post(ActionResp.self, .web, "/api/power", ["action": action], timeout: 15)
    }

    /// 服务启停：name 为 nas / gui / palweb / timesync，action 为 start / stop / restart
    func service(name: String, action: String) async throws -> ActionResp {
        try await post(ActionResp.self, .web, "/api/service",
                       ["name": name, "action": action], timeout: 20)
    }

    /// SMB / WebDAV 共享配置：地址、账号、运行状态
    func nasConfig() async throws -> NasConfigResp {
        try await get(NasConfigResp.self, .web, "/api/nas/config")
    }

    /// 改共享密码（target=smb/webdav）或启停（action=start/stop，target=smb/webdav/all）
    func nasConfigSet(action: String, target: String, pass: String? = nil) async throws -> ActionResp {
        var body: [String: Any] = ["action": action, "target": target]
        if let pass = pass { body["pass"] = pass }
        return try await post(ActionResp.self, .web, "/api/nas/config", body, timeout: 30)
    }

    /// 读取某类日志末尾若干行（name 见 NasLogsView.sources）
    func logTail(name: String, lines: Int = 200) async throws -> LogResp {
        try await get(LogResp.self, .web, "/api/log",
                      ["name": name, "lines": "\(lines)"])
    }

    /// 恢复出厂：只发申请，须在 NAS 本机 2 分钟内确认；服务端要求带 X-PAL-Action 头
    func factoryRequest(password: String) async throws -> ActionResp {
        try await post(ActionResp.self, .web, "/api/factory-request",
                       ["password": password], timeout: 20,
                       headers: ["X-PAL-Action": "factory-request"])
    }

    // MARK: - 应用中心（：80 /api/apps/*）

    func appsList() async throws -> AppsResponse {
        try await get(AppsResponse.self, .web, "/api/apps")
    }

    func appsJob(_ id: String) async throws -> AppsJobResponse {
        try await get(AppsJobResponse.self, .web, "/api/apps/job", ["id": id])
    }

    func appsLog(_ id: String, lines: Int = 120) async throws -> AppsLogResponse {
        try await get(AppsLogResponse.self, .web, "/api/apps/log",
                     ["id": id, "lines": "\(lines)"])
    }

    func appsInstall(_ id: String) async throws -> AppsJobResponse {
        try await post(AppsJobResponse.self, .web, "/api/apps/install", ["id": id], timeout: 60)
    }

    func appsRemove(_ id: String) async throws -> AppsJobResponse {
        try await post(AppsJobResponse.self, .web, "/api/apps/remove",
                       ["id": id, "confirm": true], timeout: 60)
    }

    func appsStart(_ id: String) async throws -> SimpleOK {
        try await post(SimpleOK.self, .web, "/api/apps/start", ["id": id], timeout: 40)
    }

    func appsStop(_ id: String) async throws -> SimpleOK {
        try await post(SimpleOK.self, .web, "/api/apps/stop", ["id": id], timeout: 40)
    }

    func appsRestart(_ id: String) async throws -> SimpleOK {
        try await post(SimpleOK.self, .web, "/api/apps/restart", ["id": id], timeout: 50)
    }

    func appsAutostart(_ id: String, on: Bool) async throws -> SimpleOK {
        try await post(SimpleOK.self, .web, "/api/apps/autostart",
                       ["id": id, "on": on], timeout: 20)
    }

    func fileList(_ path: String) async throws -> FileListing {
        try await get(FileListing.self, .web, "/api/files", ["path": path])
    }

    /// 文件直链（图片预览、下载都用它）
    func fileURL(_ path: String, inline: Bool = true) -> URL? {
        url(.web, "/api/download", ["path": path, "inline": inline ? "1" : "0"], link: true)
    }

    /// 内置播放器 / 查看器直链：/api/stream 支持 Range 且按扩展名给 Content-Type
    func streamURL(_ path: String) -> URL? {
        url(.web, "/api/stream", ["path": path], link: true)
    }

    // MARK: - 文件操作

    func fileMkdir(dir: String, name: String) async throws -> SimpleOK {
        try await post(SimpleOK.self, .web, "/api/mkdir", ["path": dir, "name": name])
    }

    func fileRename(path: String, name: String) async throws -> SimpleOK {
        try await post(SimpleOK.self, .web, "/api/rename", ["path": path, "name": name])
    }

    func fileDelete(paths: [String]) async throws -> SimpleOK {
        try await post(SimpleOK.self, .web, "/api/delete", ["paths": paths])
    }

    /// 复制 / 移动：服务端建后台任务，返回任务信息，之后轮询 fileOp
    func filePaste(src: [String], dst: String, mode: String,
                   conflict: String = "rename") async throws -> FopStart {
        try await post(FopStart.self, .web, "/api/paste",
                       ["src": src, "dst": dst, "mode": mode, "conflict": conflict])
    }

    func fileOp(_ id: String) async throws -> FopStatus {
        try await get(FopStatus.self, .web, "/api/op", ["id": id])
    }

    func fileOpCancel(_ id: String) async throws -> SimpleOK {
        try await post(SimpleOK.self, .web, "/api/op/cancel", ["id": id])
    }

    // MARK: - 文件传输（上传 / 下载）

    /// 单个分片上传：与安卓端同一套 /api/upload?path=&offset=&total=（先 PUT，服务端不支持再换 POST）
    /// 返回 code：0 成功 / -409 服务端 .part 残留要从 0 重来 / -404 通道不支持换 POST
    private func fileUploadChunk(path: String, data: Data, offset: Int64, total: Int64,
                                 method: String) async throws -> (size: Int64, code: Int) {
        guard let u = url(.web, "/api/upload",
                          ["path": path, "offset": "\(offset)", "total": "\(total)"],
                          auth: false) else { throw PalError("地址不正确") }
        var req = URLRequest(url: u)
        req.httpMethod = method
        authorize(&req, .web, auth: true)
        req.timeoutInterval = 120
        req.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        req.httpBody = data
        let (respData, resp) = try await URLSession.shared.data(for: req)
        guard let http = resp as? HTTPURLResponse else { throw PalError("服务器没有响应") }
        if http.statusCode == 409 { return (0, -409) }
        if http.statusCode == 404 || http.statusCode == 405 || http.statusCode == 501 { return (0, -404) }
        guard (200..<300).contains(http.statusCode) else {
            if let obj = (try? JSONSerialization.jsonObject(with: respData)) as? [String: Any],
               let msg = obj["error"] as? String { throw PalError(msg) }
            throw PalError("服务器返回 \(http.statusCode)")
        }
        var size = offset + Int64(data.count)
        if let obj = (try? JSONSerialization.jsonObject(with: respData)) as? [String: Any],
           let s = obj["size"] as? NSNumber { size = s.int64Value }
        return (size, 0)
    }

    /// 分片上传整个文件（4MB 一片，失败重试，支持 Task 取消）
    func fileUpload(localURL: URL, remotePath: String,
                    onProgress: @escaping (Int64, Int64) -> Void) async throws {
        let fm = FileManager.default
        let attrs = try? fm.attributesOfItem(atPath: localURL.path)
        let total = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
        if total == 0 {
            _ = try await fileUploadChunk(path: remotePath, data: Data(), offset: 0, total: 0, method: "PUT")
            onProgress(0, 0)
            return
        }
        let fh = try FileHandle(forReadingFrom: localURL)
        defer { try? fh.close() }
        let chunk: Int64 = 4 * 1024 * 1024
        var off: Int64 = 0
        var method = "PUT"
        var fails = 0
        while off < total {
            if Task.isCancelled { throw PalError("已取消") }
            try fh.seek(toOffset: UInt64(off))
            let n = Int(min(chunk, total - off))
            let data = (try fh.read(upToCount: n)) ?? Data()
            if data.isEmpty { break }
            let r: (size: Int64, code: Int)
            do {
                r = try await fileUploadChunk(path: remotePath, data: data, offset: off, total: total, method: method)
            } catch {
                if Task.isCancelled { throw PalError("已取消") }
                fails += 1
                if fails > 3 { throw error }
                try await Task.sleep(nanoseconds: UInt64(fails) * 400_000_000)
                continue
            }
            if r.code == -409 { off = 0; fails = 0; continue }
            if r.code == -404 && method == "PUT" { method = "POST"; continue }
            if r.size > off { off = r.size } else { off = min(off + Int64(data.count), total) }
            fails = 0
            onProgress(off, total)
        }
    }

    /// 流式下载到本机临时文件，边下边回报进度；支持 Task 取消
    func fileDownload(path: String, to dst: URL,
                      onProgress: @escaping (Int64, Int64) -> Void) async throws {
        guard let u = url(.web, "/api/download", ["path": path, "inline": "0"], auth: false) else {
            throw PalError("地址不正确")
        }
        var req = URLRequest(url: u)
        req.timeoutInterval = 600
        authorize(&req, .web, auth: true)
        let (bytes, resp) = try await URLSession.shared.bytes(for: req)
        guard let http = resp as? HTTPURLResponse else { throw PalError("服务器没有响应") }
        if http.statusCode == 401 { throw PalError("账号或密码不对，请重新登录") }
        guard (200..<300).contains(http.statusCode) else { throw PalError("服务器返回 \(http.statusCode)") }
        let total = max(Int64(0), http.expectedContentLength)
        let fm = FileManager.default
        try? fm.removeItem(at: dst)
        fm.createFile(atPath: dst.path, contents: nil)
        let fh = try FileHandle(forWritingTo: dst)
        defer { try? fh.close() }
        var got: Int64 = 0
        var buf = Data()
        buf.reserveCapacity(1 << 16)
        for try await b in bytes {
            if Task.isCancelled { throw PalError("已取消") }
            buf.append(b)
            if buf.count >= (1 << 16) {
                fh.write(buf)
                got += Int64(buf.count)
                buf.removeAll(keepingCapacity: true)
                onProgress(got, total)
            }
        }
        if !buf.isEmpty {
            fh.write(buf)
            got += Int64(buf.count)
        }
        onProgress(got, total)
    }

    // MARK: - 相册（lmailbum）

    func photoBootstrap() async throws -> PhotoBootstrap {
        try await get(PhotoBootstrap.self, .album, "/api/bootstrap")
    }

    func photos(offset: Int, limit: Int = 120, album: Int? = nil,
                fav: Bool = false, q: String = "", recentlyAdded: Bool = false) async throws -> PhotoList {
        var query = ["offset": "\(offset)", "limit": "\(limit)", "sort": recentlyAdded ? "added" : "taken"]
        if let album { query["album"] = "\(album)" }
        if fav { query["fav"] = "1" }
        if !q.isEmpty { query["q"] = q }
        return try await get(PhotoList.self, .album, "/api/photos", query)
    }

    func photoDetail(_ id: Int) async throws -> PhotoDetail {
        try await get(PhotoDetail.self, .album, "/api/photo/\(id)")
    }

    func originalPhoto(_ photo: Photo) async throws -> Data {
        guard let u = url(.album, "/o/\(photo.id)", ["orig": "1"]) else { throw PalError("原图地址无效") }
        let data = try await send(URLRequest(url: u), timeout: 120)
        guard !data.isEmpty, photo.size == nil || Int64(data.count) == photo.size else {
            throw PalError("原图大小与相册索引不一致，请刷新后重试")
        }
        return data
    }

    func uploadPhoto(_ data: Data, name: String, digest: String) async throws -> AlbumWriteResult {
        guard let u = url(.album, "/api/upload") else { throw PalError("上传地址无效") }
        var request = URLRequest(url: u)
        request.httpMethod = "POST"
        request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        request.setValue(esc(name), forHTTPHeaderField: "X-Filename")
        request.setValue(esc("手机上传"), forHTTPHeaderField: "X-Dir")
        request.setValue(digest, forHTTPHeaderField: "X-Sha1")
        request.httpBody = data
        let response = try await send(request, timeout: 180)
        let result = try JSONDecoder().decode(AlbumWriteResult.self, from: response)
        guard result.ok, result.id != nil else { throw PalError(result.error ?? "照片未能入库") }
        return result
    }

    private func albumWrite(_ path: String, _ body: [String: Any]) async throws -> AlbumWriteResult {
        let result = try await post(AlbumWriteResult.self, .album, path, body, timeout: 60)
        guard result.ok else { throw PalError(result.error ?? "相册操作失败") }
        return result
    }

    func createAlbum(_ name: String) async throws -> Int {
        let result = try await albumWrite("/api/albums", ["name": name])
        guard let id = result.id else { throw PalError("未返回新相册编号") }
        return id
    }

    func renameAlbum(_ id: Int, name: String) async throws {
        _ = try await albumWrite("/api/albums/rename", ["id": id, "name": name])
    }

    func deleteAlbum(_ id: Int) async throws {
        _ = try await albumWrite("/api/albums/delete", ["id": id])
    }

    func assignPhotos(_ ids: [Int], album: Int, remove: Bool = false) async throws {
        guard !ids.isEmpty else { return }
        let result = try await albumWrite("/api/albums/assign", ["album": album, "photos": ids,
                                                              "op": remove ? "remove" : "add"])
        // The server counts processed additions only, not removals or newly inserted rows.
        if !remove, let processed = result.count, processed < ids.count {
            throw PalError("部分照片未能加入相册，请刷新后重试")
        }
    }

    func setFav(_ id: Int, _ on: Bool) async throws {
        _ = try await albumWrite("/api/fav", ["id": id, "on": on])
    }

    func thumbURL(_ id: Int, size: Int = 320) -> URL? {
        url(.album, "/t/\(id)", ["s": "\(size)"])
    }

    func fullPhotoURL(_ id: Int) -> URL? {
        url(.album, "/o/\(id)")
    }

    // MARK: - 影音（palvideo）

    func videos() async throws -> VideoList {
        try await get(VideoList.self, .video, "/api/list")
    }

    // MARK: - 播放记录（pal-video :8083）

    func playHistory() async throws -> [PlayHistory] {
        (try await get(HistoryList.self, .video, "/api/history")).items ?? []
    }

    func savePlay(id: Int, position: Double, duration: Double) async throws {
        _ = try await post(SimpleOK.self, .video, "/api/history",
                           ["id": id, "position": position, "duration": duration])
    }

    func removePlayHistory(id: Int) async throws {
        _ = try await post(SimpleOK.self, .video, "/api/history/remove", ["id": id])
    }

    func clearPlayHistory() async throws {
        _ = try await post(SimpleOK.self, .video, "/api/history/clear", [:])
    }

    func series(_ title: String) async throws -> SeriesDetail {
        try await get(SeriesDetail.self, .video, "/api/series", ["title": title])
    }

    /// 重新列这部剧所在的网盘/本地目录，把新增的集入库、删掉的集清掉并补刮削
    func videoRescanSeries(_ title: String) async throws -> VideoRescanResp {
        try await post(VideoRescanResp.self, .video, "/api/series/rescan",
                       ["title": title], timeout: 120)
    }

    /// 单部影片（电影）的详情，字段和剧集详情的 item 一致
    func videoItem(id: Int) async throws -> SeriesDetail.Item {
        let d = try await get(SeriesDetail.self, .video, "/api/item/\(id)")
        guard let item = d.item else { throw PalError("没有这部影片的信息") }
        return item
    }

    /// poster 字段本身就是 "/api/art/25/p?v=1797..."
    func artURL(_ path: String?) -> URL? {
        guard let p = path, !p.isEmpty else { return nil }
        return url(.video, p)
    }

    func mediaURL(_ id: Int) -> URL? {
        url(.video, "/media/\(id)")
    }

    /// 原文件下载地址（/dl/<id>，带 ?t= 鉴权，可以直接交给浏览器）
    func downloadURL(_ id: Int) -> URL? {
        url(.video, "/dl/\(id)")
    }

    /// 单条刮削；sid 是豆瓣链接或 subject id（自动刮削失败后再手动指定）
    /// provider 指定这次用哪个源（douban / tmdb / metatube），不传则用服务端默认配置
    func videoScrape(id: Int, sid: String? = nil,
                     provider: String? = nil) async throws -> VideoScrapeResp {
        var body: [String: Any] = [:]
        if let sid, !sid.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            body["sid"] = sid.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let provider, !provider.isEmpty {
            body["provider"] = provider
        }
        return try await post(VideoScrapeResp.self, .video, "/api/scrape/\(id)", body, timeout: 90)
    }

    /// 手写元数据写回 .nfo
    func videoNFO(id: Int, title: String, year: String,
                  overview: String, genres: String) async throws -> VideoNFOResp {
        try await post(VideoNFOResp.self, .video, "/api/nfo/\(id)", [
            "title": title, "year": year, "overview": overview, "genres": genres,
        ])
    }

    /// 问服务端这条片子该怎么播：直连、换壳还是重编码
    func playInfo(_ id: Int, mode: String? = nil) async throws -> PlayInfo {
        var q: [String: String] = [:]
        if let mode, !mode.isEmpty { q["mode"] = mode }
        return try await get(PlayInfo.self, .video, "/api/play/\(id)", q)
    }

    /// 服务端返回的路径（/media/3 或 /play/3?m=remux）补上鉴权参数
    func playURL(_ raw: String?) -> URL? {
        guard let p = raw, !p.isEmpty else { return nil }
        return url(.video, p)
    }

    // MARK: - 影音库配置（palvideo，与网页端「设置」面板同一组接口）

    func videoRoots() async throws -> VideoRoots {
        try await get(VideoRoots.self, .video, "/api/roots")
    }

    func videoRootAdd(_ path: String) async throws -> VideoRoots {
        try await post(VideoRoots.self, .video, "/api/roots", ["action": "add", "path": path])
    }

    func videoRootRemove(_ path: String) async throws -> VideoRoots {
        try await post(VideoRoots.self, .video, "/api/roots", ["action": "remove", "path": path])
    }

    // MARK: - 影片源（本地影库 / 百度网盘）

    func videoSource() async throws -> VideoSourceState {
        try await get(VideoSourceState.self, .video, "/api/source")
    }

    /// source 为 local / pan；pan 时可同时传 panDir 设置刮削目录（传 nil 沿用服务端已保存目录）
    @discardableResult
    func videoSourceSet(source: String, panDir: String? = nil) async throws -> VideoSourceState {
        var body: [String: Any] = ["source": source]
        if let panDir = panDir { body["pan_dir"] = panDir }
        return try await post(VideoSourceState.self, .video, "/api/source", body)
    }

    @discardableResult
    func videoScanStart(full: Bool) async throws -> ScanStatus {
        try await post(ScanStatus.self, .video, "/api/scan", ["full": full])
    }

    func videoScanStatus() async throws -> ScanStatus {
        try await get(ScanStatus.self, .video, "/api/scan")
    }

    /// mode: missing（只刮缺信息的）/ all（全部重刮）
    @discardableResult
    func scrapeStart(mode: String) async throws -> ScrapeStatus {
        try await post(ScrapeStatus.self, .video, "/api/scrape-all", ["mode": mode])
    }

    func scrapeStatus() async throws -> ScrapeStatus {
        try await get(ScrapeStatus.self, .video, "/api/scrape-all")
    }

    @discardableResult
    func scrapeStop() async throws -> ScrapeStatus {
        try await post(ScrapeStatus.self, .video, "/api/scrape-stop", [:])
    }

    func scrapeConfig() async throws -> ScrapeConfResp {
        try await get(ScrapeConfResp.self, .video, "/api/scrape-config")
    }

    @discardableResult
    func scrapeConfigSet(provider: String, cookie: String, tmdbKey: String,
                         metatubeUrl: String, proxy: String,
                         interval: String) async throws -> ScrapeConfResp {
        try await post(ScrapeConfResp.self, .video, "/api/scrape-config", [
            "provider": provider, "cookie": cookie, "tmdb_key": tmdbKey,
            "metatube_url": metatubeUrl, "proxy": proxy, "interval": interval,
        ])
    }

    /// 连通性测试服务端最多等 20 秒，客户端超时要放宽
    func scrapeTest() async throws -> ScrapeTestResp {
        try await post(ScrapeTestResp.self, .video, "/api/scrape-test", [:], timeout: 40)
    }

    // MARK: - 网盘（palpan）

    func panStatus() async throws -> PanStatus {
        try await get(PanStatus.self, .pan, "/api/status")
    }

    func panList(_ dir: String) async throws -> PanListing {
        try await get(PanListing.self, .pan, "/api/list", ["dir": dir])
    }

    func panSearch(_ key: String) async throws -> PanListing {
        try await get(PanListing.self, .pan, "/api/search", ["key": key])
    }

    func panTasks() async throws -> PanTasks {
        try await get(PanTasks.self, .pan, "/api/tasks")
    }

    func panStart(_ files: [PanFile]) async throws -> PanStarted {
        let items: [[String: Any]] = files.map { f in
            [
                "fs_id": f.fs_id ?? 0,
                "name": f.name ?? "",
                "path": f.path ?? "",
                "is_dir": f.is_dir ?? false,
                "size": f.size ?? 0,
            ]
        }
        return try await post(PanStarted.self, .pan, "/api/download", ["items": items])
    }

    /// 把网盘文件/文件夹移入百度网盘回收站（可恢复）
    func panDelete(_ paths: [String]) async throws -> PanDeleted {
        try await post(PanDeleted.self, .pan, "/api/delete", ["paths": paths], timeout: 45)
    }

    /// 启动后台剧集查重扫描（force=true 忽略缓存重扫）
    func panDupScan(force: Bool) async throws -> PanMsg {
        try await post(PanMsg.self, .pan, "/api/dup/scan", ["force": force], timeout: 20)
    }

    /// 查重扫描进度/结果（result 为 null 表示还没扫完）
    func panDupStatus() async throws -> DupScanStatus {
        try await get(DupScanStatus.self, .pan, "/api/dup/status")
    }

    /// 重命名网盘文件/文件夹（newname 只填新名称，不带目录）
    func panRename(path: String, newname: String) async throws -> PanRenamed {
        try await post(PanRenamed.self, .pan, "/api/rename",
                       ["path": path, "newname": newname], timeout: 45)
    }

    /// 解析百度网盘分享链接；失败时服务端也会返回 200 + ok=false，方便直接展示 error
    func panShareInspect(url: String, pwd: String) async throws -> PanShareInspect {
        try await post(PanShareInspect.self, .pan, "/api/share/inspect",
                       ["url": url, "pwd": pwd], timeout: 40)
    }

    /// 历史转存目录与自动转存任务目标目录（快捷目录按钮）
    func panShareDirs() async throws -> PanShareDirs {
        try await get(PanShareDirs.self, .pan, "/api/share/dirs")
    }

    /// 把已解析的分享根目录内容转存到指定网盘目录
    func panShareTransfer(token: String, dir: String) async throws -> PanShareTransfer {
        try await post(PanShareTransfer.self, .pan, "/api/share/transfer",
                       ["share_token": token, "dir": dir], timeout: 90)
    }

    /// 自动转存任务列表（后台定时追更分享）
    func panAutoTasks() async throws -> PanAutoTasks {
        try await get(PanAutoTasks.self, .pan, "/api/autosave/tasks")
    }

    /// 新建或更新一个自动转存任务；传入已有任务 id 时表示编辑保存
    func panAutoSave(id: String? = nil, url: String, pwd: String, dir: String, name: String,
                     interval: Int, enabled: Bool = true) async throws -> PanAutoTaskResp {
        var body: [String: Any] = [
            "url": url, "pwd": pwd, "dir": dir, "name": name,
            "interval": interval, "enabled": enabled,
        ]
        if let id, !id.isEmpty { body["id"] = id }
        return try await post(PanAutoTaskResp.self, .pan, "/api/autosave/tasks",
                              body, timeout: 45)
    }

    /// 删除自动转存任务（不影响已经转存到网盘的文件）
    func panAutoDelete(id: String) async throws -> PanAutoTaskResp {
        try await post(PanAutoTaskResp.self, .pan, "/api/autosave/tasks/delete",
                       ["id": id], timeout: 15)
    }

    /// 暂停 / 启用自动转存任务
    func panAutoToggle(id: String, enabled: Bool) async throws -> PanAutoTaskResp {
        try await post(PanAutoTaskResp.self, .pan, "/api/autosave/tasks/toggle",
                       ["id": id, "enabled": enabled], timeout: 15)
    }

    /// 让后台立刻检查一次分享更新
    func panAutoRun(id: String) async throws -> PanAutoTaskResp {
        try await post(PanAutoTaskResp.self, .pan, "/api/autosave/tasks/run",
                       ["id": id], timeout: 15)
    }

    // MARK: - 网盘配置（palpan，与网页端「凭证 → 扫码 → 浏览」三步同一组接口）

    func panSaveConfig(id: String, secret: String) async throws -> PanConfigSaved {
        try await post(PanConfigSaved.self, .pan, "/api/config",
                       ["client_id": id, "client_secret": secret])
    }

    /// 同时清除凭证、登录状态和未完成的下载任务
    func panDeleteConfig() async throws -> PanMsg {
        try await post(PanMsg.self, .pan, "/api/config/delete", [:])
    }

    /// 向百度申请设备码，拿回来给用户扫码
    func panAuthStart() async throws -> PanAuthStart {
        try await post(PanAuthStart.self, .pan, "/api/auth/start", [:])
    }

    func panAuthPoll() async throws -> PanAuthPoll {
        try await get(PanAuthPoll.self, .pan, "/api/auth/poll")
    }

    func panLogout() async throws -> PanMsg {
        try await post(PanMsg.self, .pan, "/api/auth/logout", [:])
    }

    // MARK: - Docker（udocker 兼容引擎，走 palweb 80 端口）

    func dockerStatus() async throws -> DockerStatus {
        try await get(DockerStatus.self, .web, "/api/docker/status")
    }

    func dockerImages() async throws -> [String] {
        try await get(DockerImagesResp.self, .web, "/api/docker/images").images ?? []
    }

    func dockerContainers() async throws -> [DockerContainerInfo] {
        try await get(DockerContainersResp.self, .web, "/api/docker/containers").containers ?? []
    }

    func dockerPull(_ image: String) async throws -> String {
        let r: DockerJobResp = try await post(DockerJobResp.self, .web, "/api/docker/pull",
                                              ["image": image])
        return r.job?.id ?? ""
    }

    func dockerTask(_ id: String) async throws -> DockerJob? {
        try await get(DockerJobResp.self, .web, "/api/docker/task", ["id": id]).job
    }

    /// 创建并运行容器：服务端要创建 rootfs 拷贝，耗时可能较长，超时给足
    func dockerRun(name: String, image: String, ports: String, volumes: String,
                   env: String, workdir: String, cmd: String) async throws {
        let _: DockerOkResp = try await post(DockerOkResp.self, .web, "/api/docker/run", [
            "name": name, "image": image, "ports": ports, "volumes": volumes,
            "env": env, "workdir": workdir, "cmd": cmd,
        ], timeout: 300)
    }

    func dockerAction(_ action: String, name: String) async throws {
        let _: DockerOkResp = try await post(DockerOkResp.self, .web,
                                             "/api/docker/" + action, ["name": name])
    }

    func dockerRmi(_ image: String) async throws {
        let _: DockerOkResp = try await post(DockerOkResp.self, .web,
                                             "/api/docker/rmi", ["image": image])
    }

    func dockerLogs(_ name: String, lines: Int = 300) async throws -> String {
        try await get(DockerLogsResp.self, .web, "/api/docker/logs",
                      ["name": name, "lines": String(lines)]).log ?? ""
    }

    func dockerRegistry() async throws -> DockerRegistryResp {
        try await get(DockerRegistryResp.self, .web, "/api/docker/registry")
    }

    func dockerSetRegistry(_ registry: String) async throws -> String {
        let r: DockerRegistryResp = try await post(DockerRegistryResp.self, .web,
                                                   "/api/docker/registry", ["registry": registry])
        return r.registry ?? registry
    }

    // MARK: - 代理 / Clash（mihomo）

    func clashStatus() async throws -> ClashStatus {
        try await get(ClashStatus.self, .web, "/api/clash/status")
    }

    func clashImport(url: String) async throws -> ClashResult? {
        let r: ClashImportResp = try await post(ClashImportResp.self, .web,
                                                "/api/clash/import", ["url": url], timeout: 60)
        return r.result
    }

    func clashImport(yaml: String) async throws -> ClashResult? {
        let r: ClashImportResp = try await post(ClashImportResp.self, .web,
                                                "/api/clash/import", ["yaml": yaml], timeout: 60)
        return r.result
    }

    func clashAction(_ action: String) async throws {
        let _: ClashMsgResp = try await post(ClashMsgResp.self, .web,
                                             "/api/clash/" + action, [:], timeout: 40)
    }

    func clashMode(_ mode: String) async throws {
        let _: ClashMsgResp = try await post(ClashMsgResp.self, .web,
                                             "/api/clash/mode", ["mode": mode])
    }

    func clashSelect(group: String, name: String) async throws {
        let _: ClashMsgResp = try await post(ClashMsgResp.self, .web,
                                             "/api/clash/select", ["group": group, "name": name])
    }

    func clashApply() async throws -> [String] {
        let r: ClashApplyResp = try await post(ClashApplyResp.self, .web,
                                               "/api/clash/apply", [:], timeout: 60)
        return r.messages ?? []
    }

    func clashLogs(lines: Int = 200) async throws -> String {
        try await get(ClashLogsResp.self, .web, "/api/clash/logs",
                      ["lines": String(lines)]).log ?? ""
    }

    func clashUpdate() async throws -> ClashResult? {
        let r: ClashImportResp = try await post(ClashImportResp.self, .web,
                                                "/api/clash/update", [:], timeout: 60)
        return r.result
    }

    func clashClear() async throws {
        let _: ClashMsgResp = try await post(ClashMsgResp.self, .web, "/api/clash/clear", [:])
    }

    func clashSetLan(_ on: Bool) async throws {
        let _: ClashMsgResp = try await post(ClashMsgResp.self, .web,
                                             "/api/clash/lan", ["on": on])
    }

    func clashDelay(group: String) async throws -> [String: Int] {
        let r: ClashDelayResp = try await post(ClashDelayResp.self, .web,
                                               "/api/clash/delay", ["group": group], timeout: 40)
        return r.delays ?? [:]
    }

    func clashUnapply() async throws -> [String] {
        let r: ClashApplyResp = try await post(ClashApplyResp.self, .web,
                                               "/api/clash/unapply", [:], timeout: 60)
        return r.messages ?? []
    }

    // MARK: - AI 助手（palweb :80）

    func aiStatus() async throws -> AIStatus {
        try await get(AIStatus.self, .web, "/api/ai/status")
    }

    func aiTools() async throws -> AIToolsResp {
        try await get(AIToolsResp.self, .web, "/api/ai/tools")
    }

    func aiPerms() async throws -> AIPermsResp {
        try await get(AIPermsResp.self, .web, "/api/ai/perms")
    }

    // MARK: 技能（查看 / 编辑 / 导入 / 删除）

    func aiSkills() async throws -> AISkillsResp {
        try await get(AISkillsResp.self, .web, "/api/ai/skills")
    }

    /// 取单个技能全文；name 可能是 "system"（系统规则）
    func aiSkill(_ name: String) async throws -> AISkillResp {
        try await get(AISkillResp.self, .web, "/api/ai/skill", ["name": name])
    }

    func aiSaveSkill(name: String, text: String) async throws -> AISkillResp {
        try await post(AISkillResp.self, .web, "/api/ai/skill",
                       ["name": name, "text": text], timeout: 30)
    }

    func aiDeleteSkill(_ name: String) async throws -> AISkillResp {
        try await post(AISkillResp.self, .web, "/api/ai/skill/delete",
                       ["name": name, "confirm": true])
    }

    func aiResetSkill(_ name: String) async throws -> AISkillResp {
        try await post(AISkillResp.self, .web, "/api/ai/skill/reset",
                       ["name": name, "confirm": true], timeout: 30)
    }

    /// 只提交改动的那几项，服务端按 key 合并
    @discardableResult
    func aiSetPerms(_ patch: [String: Bool]) async throws -> AIPermsResp {
        try await post(AIPermsResp.self, .web, "/api/ai/perms", ["perms": patch])
    }

    /// 执行一个受控动作；写操作必须 confirm=true，否则服务端 403
    func aiAct(_ action: String, args: [String: Any], confirm: Bool) async throws -> AIActResp {
        var body: [String: Any] = ["action": action, "args": args]
        if confirm { body["confirm"] = true }
        // 手动解析：output 有时是字符串（logs / disk），有时是对象（web_search / docker 列表）。
        // 用 Decodable 解 String? 遇到对象会整个请求失败，卡片只能显示「解析失败」。
        guard let u = url(.web, "/api/ai/act") else { throw PalError("地址不正确") }
        var req = URLRequest(url: u)
        req.httpMethod = "POST"
        authorize(&req, .web, auth: true)
        req.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        let data = try await send(req, timeout: 120)
        let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        var out = AIActResp()
        out.ok = obj["ok"] as? Bool
        out.action = obj["action"] as? String
        out.write = obj["write"] as? Bool
        if let s = obj["output"] as? String {
            out.output = s
        } else if let o = obj["output"] {
            if let d = try? JSONSerialization.data(withJSONObject: o,
                                                   options: [.prettyPrinted, .sortedKeys]),
               let s = String(data: d, encoding: .utf8) {
                out.output = s
            } else {
                out.output = String(describing: o)
            }
        }
        if out.ok == false, let e = obj["error"] as? String { throw PalError(e) }
        return out
    }

    @discardableResult
    func aiUse(_ id: String) async throws -> SimpleOK {
        try await post(SimpleOK.self, .web, "/api/ai/use", ["id": id], timeout: 40)
    }

    @discardableResult
    func aiService(_ action: String) async throws -> SimpleOK {
        try await post(SimpleOK.self, .web, "/api/ai/service", ["action": action], timeout: 40)
    }

    // MARK: - 本机 AI 画图（pal-sd.sh :8902）

    func imgStatus() async throws -> AIImgStatus {
        try await get(AIImgStatus.self, .web, "/api/ai/img/status")
    }

    func imgJob(_ id: String) async throws -> AIImgJob {
        try await get(AIImgJob.self, .web, "/api/ai/img/job", ["id": id])
    }

    func imgService(_ action: String) async throws -> AIInstallResp {
        try await post(AIInstallResp.self, .web, "/api/ai/img/service", ["action": action], timeout: 40)
    }

    func imgInstall(_ id: String) async throws -> AIInstallResp {
        try await post(AIInstallResp.self, .web, "/api/ai/img/install", ["id": id], timeout: 60)
    }

    func imgGen(prompt: String, steps: Int, width: Int, height: Int) async throws -> AIImgJob {
        try await post(AIImgJob.self, .web, "/api/ai/img/gen",
                       ["prompt": prompt, "steps": steps, "width": width, "height": height],
                       timeout: 30)
    }

    /// 后端返回的是 "/api/download?path=...&inline=1"，直接拼成可加载的图片直链。
    /// 必须带 ?t=（link: true）：AsyncImage / UIImage 直链请求不会带 Authorization 头，
    /// 不带 t 会被 palweb 的 _guard() 拦成 401，表现为预览和缩略图全空白。
    func imgURL(_ raw: String?) -> URL? {
        guard let raw, !raw.isEmpty else { return nil }
        return url(.web, raw, link: true)
    }

    func aiInstall(_ id: String) async throws -> AIInstallResp {
        try await post(AIInstallResp.self, .web, "/api/ai/install", ["id": id], timeout: 60)
    }

    /// AI 能力与系统策略。policy.text 非空说明后端支持下发策略（00-system.txt）。
    /// 注意不能叫 aiTools()：上面已有一个返回 AIToolsResp 的同名方法，会报 ambiguous use。
    func aiPolicyInfo() async throws -> [String: Any] {
        guard let u = url(.web, "/api/ai/tools") else { throw PalError("地址不正确") }
        var req = URLRequest(url: u)
        authorize(&req, .web, auth: true)
        let data = try await send(req, timeout: 15)
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
    }

    // MARK: - 后台对话任务（切后台 / 关聊天框不断流）

    func aiChatStart(messages: [[String: Any]], temperature: Double, maxTokens: Int,
                     clientActions: [String] = []) async throws -> AIChatStartResp {
        var payload: [String: Any] = [
            "messages": messages,
            "temperature": max(0, min(2, temperature)),
            "max_tokens": max(16, min(2048, maxTokens)),
        ]
        if !clientActions.isEmpty { payload["client_actions"] = clientActions }
        return try await post(AIChatStartResp.self, .web, "/api/ai/chat/start", payload, timeout: 45)
    }

    func aiChatJob(_ id: String) async throws -> AIChatJob {
        try await get(AIChatJob.self, .web, "/api/ai/chat/job", ["id": id])
    }

    @discardableResult
    func aiChatCancel(_ id: String) async throws -> SimpleOK {
        try await post(SimpleOK.self, .web, "/api/ai/chat/cancel", ["id": id], timeout: 15)
    }

    /// 流式对话。服务端把 llama-server 的 SSE 原样转发过来，这里只挑 delta 里的正文和思考。
    /// 返回 AsyncThrowingStream：视图里 `for try await` 就能直接在主线程逐块更新，
    /// 取消 Task 会连带取消 URLSession 请求（onTermination 里 cancel）。
    /// clientActions：告诉后端「我会执行哪些动作」，后端据此裁剪策略段；
    /// 老后端忽略这个字段，行为不变。
    func aiChat(messages: [[String: Any]], temperature: Double, maxTokens: Int,
                clientActions: [String] = [])
        -> AsyncThrowingStream<AIChatEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    guard let u = url(.web, "/api/ai/chat") else { throw PalError("地址不正确") }
                    var req = URLRequest(url: u)
                    req.httpMethod = "POST"
                    authorize(&req, .web, auth: true)
                    req.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
                    req.setValue("text/event-stream", forHTTPHeaderField: "Accept")
                    req.timeoutInterval = 300
                    var payload: [String: Any] = [
                        "messages": messages,
                        "temperature": max(0, min(2, temperature)),
                        "max_tokens": max(16, min(2048, maxTokens)),
                        "stream": true,
                    ]
                    if !clientActions.isEmpty { payload["client_actions"] = clientActions }
                    req.httpBody = try JSONSerialization.data(withJSONObject: payload)

                    let (bytes, resp) = try await URLSession.shared.bytes(for: req)
                    guard let http = resp as? HTTPURLResponse else { throw PalError("服务器没有响应") }
                    if http.statusCode == 401 { throw PalError("账号或密码不对，请重新登录") }
                    if !(200..<300).contains(http.statusCode) {
                        var text = ""
                        for try await line in bytes.lines {
                            text += line
                            if text.count > 400 { break }
                        }
                        if let d = text.data(using: .utf8),
                           let obj = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any],
                           let msg = obj["error"] as? String {
                            throw PalError(msg)
                        }
                        throw PalError("推理服务返回 \(http.statusCode)")
                    }

                    var times: AIChatTimes?
                    for try await line in bytes.lines {
                        try Task.checkCancellation()
                        guard line.hasPrefix("data:") else { continue }
                        let raw = String(line.dropFirst(5)).trimmingCharacters(in: .whitespaces)
                        if raw.isEmpty || raw == "[DONE]" { continue }
                        guard let d = raw.data(using: .utf8),
                              let obj = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] else { continue }
                        if let t = obj["timings"] as? [String: Any] {
                            times = AIChatTimes(
                                predicted_n: (t["predicted_n"] as? NSNumber)?.intValue,
                                predicted_per_second: (t["predicted_per_second"] as? NSNumber)?.doubleValue)
                        }
                        guard let choices = obj["choices"] as? [[String: Any]],
                              let delta = choices.first?["delta"] as? [String: Any] else { continue }
                        if let c = delta["content"] as? String, !c.isEmpty {
                            continuation.yield(.content(c))
                        }
                        if let r = delta["reasoning_content"] as? String, !r.isEmpty {
                            continuation.yield(.reasoning(r))
                        }
                    }
                    continuation.yield(.finished(times))
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

}
