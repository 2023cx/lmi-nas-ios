import Foundation
import Combine
import CryptoKit

// MARK: - 服务端返回

/// NAS 的 /api/update/status 和 /api/update/{begin,finish,apply}
/// 状态机：receiving → verified → staged → applying → applied
struct UpdateStatus: Decodable {
    var ok: Bool?
    var phase: String?
    var current: String?      // NAS 当前版本
    var ver: String?          // 本次要装的版本
    var bytes: Int64?         // 包总大小
    var got: Int64?           // 已收到
    var pct: Int?
    var error: String?
    var notes: String?
    var reboot: Bool?
}

/// nas.fush.top 上 check.php 的返回（PHP 只报版本 + 下载链接，包里不放服务器）
struct ReleaseInfo: Decodable {
    var ok: Bool?
    var product: String?
    var channel: String?
    var latest: String?
    var url: String?
    var bytes: Int64?
    var sha256: String?
    var notes: String?
    var published: String?
    var current: String?
    var newer: Bool?
    var error: String?
}

// MARK: - 更新引擎

/// 系统更新（用户态 P0）：App **不下载包**，只把浏览器下载链接给用户；
/// 用户下完在 App 里选包，校验 sha256 后分片推给 NAS → 安装 → NAS 自动重启。
///
/// 版本判定只认 PHP（nas.fush.top/api/check.php）：NAS 自己只报「我现在是几版」。
///
/// 并发：类本身不加 @MainActor（init 要能在 View 的属性初始化里跑），
/// 只给会改 @Published 的方法加标注，保证 UI 状态都在主线程更新。
final class UpdateEngine: ObservableObject {

    static let defaultBase = "https://nas.fush.top/api"
    private static let baseKey = "lmi.updateBase"

    /// 更新源（PHP 所在目录），可在页面里改，存在 UserDefaults
    @Published private(set) var base: String

    @Published private(set) var localVersion = ""
    @Published private(set) var release: ReleaseInfo?
    @Published private(set) var checking = false
    /// 检查失败的说明（NAS 版本读不到、更新源不通）
    @Published private(set) var checkError: String?

    @Published private(set) var running = false
    @Published private(set) var phaseText = "等待开始"
    @Published private(set) var progress: Double = 0
    @Published private(set) var result: String?
    @Published private(set) var resultBad = false

    /// 已选好并校验通过的包
    @Published private(set) var stagedName = ""
    @Published private(set) var stagedSize: Int64 = 0
    @Published private(set) var hasStaged = false

    private var stagedData: Data?

    private let chunkSize = 4 * 1024 * 1024

    init() {
        let saved = UserDefaults.standard.string(forKey: Self.baseKey) ?? Self.defaultBase
        base = Self.normalize(saved)
    }

    /// 改更新源：归一化后存下来，下次打开 App 仍然生效
    func setBase(_ v: String) {
        let n = Self.normalize(v)
        base = n
        UserDefaults.standard.set(n, forKey: Self.baseKey)
    }

    // MARK: - 检查

    /// 有新版才给下载按钮，所以「新不新」的判定要稳：PHP 给了 newer 就用它，否则自己比
    var hasNewer: Bool {
        guard let r = release, let latest = r.latest, !latest.isEmpty else { return false }
        if let n = r.newer { return n }
        return Self.compare(latest, localVersion) > 0
    }

    var downloadURL: String { release?.url ?? "" }

    @MainActor
    func refresh(server: ServerConfig) async {
        guard !checking else { return }
        checking = true
        checkError = nil

        do {
            let st: UpdateStatus = try await nasCall(UpdateStatus.self, server, "/api/update/status")
            localVersion = st.current ?? ""
        } catch {
            localVersion = ""
            checkError = "读不到 NAS 当前版本：\(short(error.localizedDescription))"
        }

        do {
            release = try await fetchRelease(server: server)
            checkError = nil
        } catch {
            release = nil
            if checkError == nil { checkError = short(error.localizedDescription) }
        }
        checking = false
    }

    @MainActor
    private func fetchRelease(server: ServerConfig) async throws -> ReleaseInfo {
        guard var comps = URLComponents(string: base) else { throw LmiError("更新源地址不正确") }
        var path = comps.path
        if path.hasSuffix("/") { path.removeLast() }
        comps.path = path + "/check.php"
        var items = comps.queryItems ?? []
        if !localVersion.isEmpty {
            items.append(URLQueryItem(name: "ver", value: localVersion))
        }
        comps.queryItems = items.isEmpty ? nil : items
        guard let u = comps.url else { throw LmiError("更新源地址不正确") }

        var req = URLRequest(url: u)
        req.timeoutInterval = 15
        req.cachePolicy = .reloadIgnoringLocalCacheData
        req.setValue("application/json", forHTTPHeaderField: "Accept")

        let (data, resp) = try await URLSession.shared.data(for: req)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        let text = String(data: data, encoding: .utf8) ?? ""
        let lower = text.lowercased()

        if code == 404 {
            throw LmiError("服务器上没有 check.php（404）——确认更新源填到 api 目录")
        }
        if lower.contains("<html") {
            throw LmiError("这个地址返回的是网页，不是接口（把更新源改到 check.php 所在目录）")
        }
        guard code < 400 else {
            throw LmiError("更新服务器返回 HTTP \(code)")
        }
        guard let obj = try? JSONDecoder().decode(ReleaseInfo.self, from: data) else {
            throw LmiError("更新服务器返回的不是预期 JSON")
        }
        guard obj.ok == true else {
            throw LmiError(obj.error ?? "更新服务器返回错误")
        }
        return obj
    }

    // MARK: - 选包 + 校验

    /// 用户在「文件」里选好包：读出来、算 sha256、和服务器给的值对一下
    @MainActor
    func stage(_ url: URL) async -> Bool {
        result = nil
        resultBad = false
        hasStaged = false
        stagedData = nil

        let loaded: (Data, String)
        do {
            // 文件可能在 iCloud 上，别在主线程读
            loaded = try await Task.detached(priority: .userInitiated) {
                try Self.readPackage(url)
            }.value
        } catch {
            result = "读不到这个文件：\(short(error.localizedDescription))"
            resultBad = true
            return false
        }
        let data = loaded.0
        stagedName = loaded.1
        stagedSize = Int64(data.count)

        // 更新包是 tar.gz，先看文件头（1f 8b）。选错文件时不用等推完才报错
        guard data.count > 2, data[data.startIndex] == 0x1f,
              data[data.startIndex + 1] == 0x8b else {
            result = "这不是 .tar.gz 更新包（文件头不是 gzip）。请选 lmi-nas-x.y.z.tar.gz。"
            resultBad = true
            return false
        }

        let want = (release?.sha256 ?? "").lowercased()
        let got = Self.sha256Hex(data)
        if !want.isEmpty && want != got {
            result = "校验不通过：这个包和服务器上的不一致，可能没下完或被改动。\n"
                + "服务器 \(Self.abbrevSHA(want))\n"
                + "本地   \(Self.abbrevSHA(got))\n"
                + "请重新下载后再导入。"
            resultBad = true
            return false
        }
        stagedData = data
        hasStaged = true
        return true
    }

    // MARK: - 推送 + 安装

    @MainActor
    func install(server: ServerConfig) async {
        guard !running, let data = stagedData else { return }
        running = true
        result = nil
        resultBad = false
        progress = 0
        phaseText = "正在推送到 NAS…"

        let ver = release?.latest ?? ""
        let sha = (release?.sha256 ?? "").isEmpty ? Self.sha256Hex(data) : (release?.sha256 ?? "")

        do {
            _ = try await nasCall(UpdateStatus.self, server, "/api/update/begin", method: "POST",
                                  body: ["bytes": data.count, "sha256": sha, "ver": ver])

            var off = 0
            while off < data.count {
                let end = min(off + chunkSize, data.count)
                let chunk = data.subdata(in: off..<end)
                try await pushChunk(chunk, off: off, server: server)
                off = end
                progress = Double(off) / Double(max(1, data.count))
                phaseText = "正在推送 \(Fmt.bytes(Int64(off))) / \(Fmt.bytes(Int64(data.count)))"
            }

            phaseText = "NAS 正在校验并解包…"
            progress = 1
            _ = try await nasCall(UpdateStatus.self, server, "/api/update/finish", method: "POST", body: [:])

            phaseText = "正在安装 \(ver)，完成后会自动重启…"
            _ = try await nasCall(UpdateStatus.self, server, "/api/update/apply", method: "POST",
                                  body: ["confirm": true])

            phaseText = "正在重启，约 1 分钟…"
            let back = await waitBack(server: server, want: ver)
            if let back {
                result = "已更新到 \(back)，NAS 已重启完成。"
                resultBad = false
            } else {
                result = "安装完成，但 3 分钟内没等到设备回来。它可能还在重启，稍后回到概览看看。"
                resultBad = false
            }
            stagedData = nil
            hasStaged = false
        } catch {
            result = "这次没成功：\(short(error.localizedDescription))\n可以重新导入同一个包再试（不会写坏系统）。"
            resultBad = true
        }
        running = false
        progress = 0
        await refresh(server: server)
    }

    func clearResult() {
        result = nil
        resultBad = false
    }

    /// 页面里出了错（选文件失败、读不到）直接显示在这一块
    func noteError(_ text: String) {
        result = text
        resultBad = true
    }

    /// 重启期间 NAS 会连不上，所以「请求失败」不能当失败，只能继续等；
    /// 认成功的条件是 phase=applied 且版本号对上（版本没给就只要 applied）。
    @MainActor
    private func waitBack(server: ServerConfig, want: String) async -> String? {
        let end = Date().addingTimeInterval(180)
        while Date() < end {
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            if let st: UpdateStatus = try? await nasCall(UpdateStatus.self, server, "/api/update/status") {
                let cur = st.current ?? ""
                // 版本号对上就算成功（resume() 可能清掉 phase，但版本号不会骗人）；
                // 没给目标版本时只能看 phase
                if want.isEmpty {
                    if st.phase == "applied" { return cur }
                } else if cur == want {
                    return cur
                }
                phaseText = "设备正在重启，等它回来…"
            } else {
                phaseText = "设备正在重启，等它回来…"
            }
        }
        return nil
    }

    // MARK: - 网络

    private func makeURL(_ server: ServerConfig, _ path: String,
                         _ query: [String: String] = [:]) -> URL? {
        var c = URLComponents()
        c.scheme = "http"
        c.host = server.host
        c.port = server.port
        c.path = path
        if !query.isEmpty {
            c.queryItems = query.map { URLQueryItem(name: $0.key, value: $0.value) }
        }
        return c.url
    }

    private func nasCall<T: Decodable>(_ type: T.Type, _ server: ServerConfig, _ path: String,
                                       query: [String: String] = [:], method: String = "GET",
                                       body: [String: Any]? = nil,
                                       timeout: TimeInterval = 30) async throws -> T {
        guard let u = makeURL(server, path, query) else { throw LmiError("地址不正确") }
        var req = URLRequest(url: u)
        req.httpMethod = method
        req.timeoutInterval = timeout
        req.cachePolicy = .reloadIgnoringLocalCacheData
        req.setValue("Basic \(server.token)", forHTTPHeaderField: "Authorization")
        if let body {
            req.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
            req.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        let (data, resp) = try await URLSession.shared.data(for: req)
        guard let http = resp as? HTTPURLResponse else { throw LmiError("NAS 没有响应") }
        if http.statusCode == 401 { throw LmiError("账号或密码不对，请重新登录") }
        guard (200..<300).contains(http.statusCode) else {
            let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            throw LmiError((obj?["error"] as? String) ?? "NAS 返回 \(http.statusCode)")
        }
        do {
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            throw LmiError("数据解析失败：\(error.localizedDescription)")
        }
    }

    /// 分片必须是原始字节流，不能套 JSON；鉴权走 Authorization 头
    private func pushChunk(_ chunk: Data, off: Int, server: ServerConfig) async throws {
        guard let u = makeURL(server, "/api/update/chunk", ["off": String(off)]) else {
            throw LmiError("地址不正确")
        }
        var req = URLRequest(url: u)
        req.httpMethod = "POST"
        req.timeoutInterval = 120
        req.setValue("Basic \(server.token)", forHTTPHeaderField: "Authorization")
        req.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        let (data, resp) = try await URLSession.shared.upload(for: req, from: chunk)
        guard let http = resp as? HTTPURLResponse else { throw LmiError("NAS 没有响应") }
        guard (200..<300).contains(http.statusCode) else {
            let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            throw LmiError((obj?["error"] as? String) ?? "上传分片失败（\(http.statusCode)）")
        }
    }

    // MARK: - 工具

    /// 选中的文件在「文件」App 里，必须先开安全作用域才能读
    static func readPackage(_ url: URL) throws -> (Data, String) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let data = try Data(contentsOf: url)
        guard !data.isEmpty else { throw LmiError("这个文件是空的") }
        return (data, url.lastPathComponent)
    }

    static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    static func abbrevSHA(_ s: String) -> String {
        guard s.count > 22 else { return s }
        return String(s.prefix(16)) + "…" + String(s.suffix(6))
    }

    /// 1.0.10 > 1.0.9，别拿字符串比大小
    static func compare(_ a: String, _ b: String) -> Int {
        let x = a.split(whereSeparator: { !$0.isNumber }).map { Int($0) ?? 0 }
        let y = b.split(whereSeparator: { !$0.isNumber }).map { Int($0) ?? 0 }
        for i in 0..<max(x.count, y.count) {
            let p = i < x.count ? x[i] : 0
            let q = i < y.count ? y[i] : 0
            if p != q { return p > q ? 1 : -1 }
        }
        return 0
    }

    private func short(_ s: String) -> String {
        s.count > 150 ? String(s.prefix(150)) + "…" : s
    }

    /// 允许粘贴 https://host、https://host/api、甚至完整的 .../check.php
    static func normalize(_ v: String) -> String {
        var s = v.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.isEmpty { return defaultBase }
        if !s.hasPrefix("http://") && !s.hasPrefix("https://") { s = "https://" + s }
        while s.hasSuffix("/") { s.removeLast() }
        if s.hasSuffix("/check.php") { s = String(s.dropLast(10)) }
        while s.hasSuffix("/") { s.removeLast() }
        return s
    }
}
