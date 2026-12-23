import Foundation

struct DiscoveredServer: Identifiable, Hashable {
    let host: String
    let port: Int
    var id: String { "\(host):\(port)" }
    var label: String { "\(host):\(port)" }
}

/// 局域网自动发现：跟 Android 端同一套思路——
/// 取本机 /24 网段，逐 IP 请求免鉴权的 /api/default_cred，能返回 {"ok":...} 的就是 lmiweb。
enum Discovery {

    static func localIPv4() -> String? {
        var addrs: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&addrs) == 0, let first = addrs else { return nil }
        defer { freeifaddrs(addrs) }
        var ptr: UnsafeMutablePointer<ifaddrs>? = first
        while let cur = ptr {
            let flags = Int32(cur.pointee.ifa_flags)
            let addr = cur.pointee.ifa_addr
            if let addr, addr.pointee.sa_family == UInt8(AF_INET),
               (flags & Int32(IFF_UP)) != 0,
               (flags & Int32(IFF_LOOPBACK)) == 0 {
                var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                if getnameinfo(addr, socklen_t(addr.pointee.sa_len),
                               &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 {
                    let ip = String(cString: host)
                    if ip.hasPrefix("192.168.") || ip.hasPrefix("10.") || ip.hasPrefix("172.") {
                        return ip
                    }
                }
            }
            ptr = cur.pointee.ifa_next
        }
        return nil
    }

    static func probe(host: String, port: Int) async -> Bool {
        guard let u = URL(string: "http://\(host):\(port)/api/default_cred") else { return false }
        var req = URLRequest(url: u)
        req.timeoutInterval = 1.5
        req.cachePolicy = .reloadIgnoringLocalCacheData
        do {
            let (data, resp) = try await URLSession.shared.data(for: req)
            guard let http = resp as? HTTPURLResponse, http.statusCode == 200 else { return false }
            let text = String(data: data, encoding: .utf8) ?? ""
            return text.contains("\"ok\"") || text.contains("needs_change")
        } catch {
            return false
        }
    }

    /// 扫整个 /24，命中一个回调一个，方便界面上边扫边显示
    static func scan(port: Int, me: String?, onFound: @escaping (DiscoveredServer) -> Void) async -> [DiscoveredServer] {
        let ip = me ?? localIPv4()
        guard let ip, let dot = ip.lastIndex(of: ".") else { return [] }
        let prefix = String(ip[ip.startIndex...dot])
        let ports = port > 0 ? [port] : [80, 8080]

        var hosts: [String] = []
        for i in 1...254 { hosts.append(prefix + "\(i)") }

        var found: [DiscoveredServer] = []
        // 一批 40 个，避免一次怼 254 个 socket 把 iOS 的网络栈打爆
        for chunk in hosts.chunked(into: 40) {
            await withTaskGroup(of: DiscoveredServer?.self) { group in
                for h in chunk {
                    group.addTask {
                        for p in ports {
                            if await probe(host: h, port: p) {
                                return DiscoveredServer(host: h, port: p)
                            }
                        }
                        return nil
                    }
                }
                for await r in group {
                    if let r, !found.contains(r) {
                        found.append(r)
                        onFound(r)
                    }
                }
            }
        }
        return found
    }
}

extension Array {
    func chunked(into size: Int) -> [[Element]] {
        guard size > 0 else { return [self] }
        var out: [[Element]] = []
        var i = 0
        while i < count {
            out.append(Array(self[i..<Swift.min(i + size, count)]))
            i += size
        }
        return out
    }
}
