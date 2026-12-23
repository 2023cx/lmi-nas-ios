import Foundation
import Security

/// 配置里带密码，统一存 Keychain，不落 UserDefaults
enum Keychain {
    private static let service = "com.palnas.app"
    /// 旧包名（com.lmi.nas.ios）。改名后 Keychain 里存的 NAS 密码还在老 service 下，
    /// 读不到时回退查一次 —— 老用户装新包不用重新输一遍密码。
    private static let legacyService = "com.lmi.nas.ios"

    @discardableResult
    static func save(_ data: Data, account: String) -> Bool {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(query as CFDictionary)
        var add = query
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        return SecItemAdd(add as CFDictionary, nil) == errSecSuccess
    }

    static func load(account: String) -> Data? {
        if let d = read(account: account, service: service) { return d }
        return read(account: account, service: legacyService)
    }

    private static func read(account: String, service: String) -> Data? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var out: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &out) == errSecSuccess else { return nil }
        return out as? Data
    }

    static func delete(account: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(query as CFDictionary)
    }
}

/// 配置读写：Keychain 存完整配置，UserDefaults 只留上次的 IP 方便连接页预填
enum Store {
    private static let account = "server"
    private static let lastHostKey = "pal.lastHost"

    static var server: ServerConfig? {
        get {
            guard let data = Keychain.load(account: account) else { return nil }
            let cfg = try? JSONDecoder().decode(ServerConfig.self, from: data)
            guard let c = cfg, c.isComplete else { return nil }
            return c
        }
        set {
            guard let v = newValue else {
                Keychain.delete(account: account)
                return
            }
            if let data = try? JSONEncoder().encode(v) {
                Keychain.save(data, account: account)
            }
            UserDefaults.standard.set(v.host, forKey: lastHostKey)
        }
    }

    static var lastHost: String {
        get { UserDefaults.standard.string(forKey: lastHostKey) ?? "" }
        set { UserDefaults.standard.set(newValue, forKey: lastHostKey) }
    }
}
