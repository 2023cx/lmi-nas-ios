import SwiftUI

// MARK: - 十六进制颜色

extension Color {
    init(hex: UInt32, alpha: Double = 1) {
        self.init(.sRGB,
                  red: Double((hex >> 16) & 0xff) / 255,
                  green: Double((hex >> 8) & 0xff) / 255,
                  blue: Double(hex & 0xff) / 255,
                  opacity: alpha)
    }
}

// MARK: - 快捷入口目录 / 持久化（对齐安卓 Shortcuts.java）

struct HomeShortcutItem: Identifiable, Equatable {
    let id: String
    let label: String
    let desc: String
    /// 内置页面：1 文件 / 2 相册 / 3 影音 / 4 网盘 / 6 链接下载 / 7 Docker / 8 Mihomo；服务类为 -1
    let page: Int
    let symbol: String
    let iconAsset: String?
    let from: UInt32
    let to: UInt32
    let url: URL?

    var isService: Bool { id.hasPrefix(Self.servicePrefix) }

    static let servicePrefix = "svc:"
    static let maxCount = 8
    static let defaultIDs = ["file", "photo", "video", "cloud", "link", "docker", "mihomo"]

    static let builtins: [HomeShortcutItem] = [
        HomeShortcutItem(id: "file", label: "文件", desc: "浏览 /home/data/files", page: 1,
                         symbol: "folder.fill", iconAsset: nil,
                         from: 0xF59E0B, to: 0xF97316, url: nil),
        HomeShortcutItem(id: "photo", label: "相册", desc: "照片与相册备份", page: 2,
                         symbol: "photo.fill", iconAsset: nil,
                         from: 0xA855F7, to: 0xEC4899, url: nil),
        HomeShortcutItem(id: "video", label: "影音", desc: "本地影库与播放", page: 3,
                         symbol: "play.rectangle.fill", iconAsset: nil,
                         from: 0xEF4444, to: 0xF97316, url: nil),
        HomeShortcutItem(id: "cloud", label: "网盘", desc: "WebDAV 网页端", page: 4,
                         symbol: "cloud.fill", iconAsset: nil,
                         from: 0x3B82F6, to: 0x06B6D4, url: nil),
        HomeShortcutItem(id: "link", label: "链接下载", desc: "离线下载与解析", page: 6,
                         symbol: "arrow.down.circle.fill", iconAsset: nil,
                         from: 0x10B981, to: 0x06B6D4, url: nil),
        HomeShortcutItem(id: "docker", label: "Docker", desc: "容器与镜像管理", page: 7,
                         symbol: "shippingbox.fill", iconAsset: nil,
                         from: 0x38BDF8, to: 0x2563EB, url: nil),
        HomeShortcutItem(id: "mihomo", label: "Mihomo", desc: "Clash 内核与订阅", page: 8,
                         symbol: "checkmark.shield.fill", iconAsset: nil,
                         from: 0xF97316, to: 0xEF4444, url: nil),
    ]

    static func builtin(_ id: String) -> HomeShortcutItem? {
        builtins.first { $0.id == id }
    }

    static func service(appId: String, name: String, port: Int, host: String) -> HomeShortcutItem {
        let url = URL(string: "http://\(host):\(port)/")
        let letter = name.trimmingCharacters(in: .whitespaces).first.map { String($0).uppercased() } ?? "?"
        return HomeShortcutItem(id: servicePrefix + appId, label: name,
                                desc: "Web 管理 · :\(port)", page: -1,
                                symbol: letter, iconAsset: appBadgeAsset(appId),
                                from: 0x6366F1, to: 0x0EA5E9, url: url)
    }

    /// 应用中心里「已安装且有 Web 界面」的服务 → 快捷入口候选
    static func services(apps: [PalApp], host: String) -> [HomeShortcutItem] {
        apps.compactMap { a in
            guard a.isInstalled, (a.web ?? true), let port = a.port, port > 0,
                  !a.id.isEmpty else { return nil }
            return service(appId: a.id, name: a.name, port: port, host: host)
        }
    }

    static func valid(_ id: String) -> Bool {
        if builtin(id) != nil { return true }
        guard id.hasPrefix(servicePrefix) else { return false }
        let rest = String(id.dropFirst(servicePrefix.count))
        return rest.range(of: "^[a-z0-9][a-z0-9-]{0,40}$", options: .regularExpression) != nil
    }

    /// 应用 id → iOS Assets.xcassets 里打包的图标名；没有返回 nil（走首字母渐变块）
    static func appBadgeAsset(_ appId: String) -> String? {
        switch appId {
        case "syncthing": return "AppBadgeSyncthing"
        case "rclone": return "AppBadgeRclone"
        case "aria2": return "AppBadgeAria2"
        case "qbittorrent-nox": return "AppBadgeQbittorrentNox"
        case "transmission-daemon": return "AppBadgeTransmissionDaemon"
        case "gallery-dl": return "AppBadgeGalleryDl"
        case "minidlna": return "AppBadgeMinidlna"
        case "navidrome": return "AppBadgeNavidrome"
        case "gonic": return "AppBadgeGonic"
        case "jellyfin": return "AppBadgeJellyfin"
        case "tailscale": return "AppBadgeTailscale"
        case "adguardhome": return "AppBadgeAdguardhome"
        case "caddy": return "AppBadgeCaddy"
        case "frp": return "AppBadgeFrp"
        case "mosquitto": return "AppBadgeMosquitto"
        case "gitea": return "AppBadgeGitea"
        case "forgejo": return "AppBadgeForgejo"
        case "vaultwarden": return "AppBadgeVaultwarden"
        case "calibre-web": return "AppBadgeCalibreWeb"
        case "restic": return "AppBadgeRestic"
        case "borgbackup": return "AppBadgeBorgbackup"
        default: return nil
        }
    }
}

final class ShortcutStore: ObservableObject {
    static let shared = ShortcutStore()

    private let idsKey = "home_shortcuts"
    private let seededKey = "home_defaults_v1"
    @Published private(set) var ids: [String] = []

    init() {
        let d = UserDefaults.standard
        if !d.bool(forKey: seededKey) {
            d.set(HomeShortcutItem.defaultIDs.joined(separator: ","), forKey: idsKey)
            d.set(true, forKey: seededKey)
        }
        ids = Self.sanitize(Self.parse(d.string(forKey: idsKey) ?? ""))
    }

    func isSelected(_ id: String) -> Bool { ids.contains(id) }

    @discardableResult
    func add(_ id: String) -> Bool {
        guard !ids.contains(id), HomeShortcutItem.valid(id),
              ids.count < HomeShortcutItem.maxCount else { return false }
        set(ids + [id])
        return true
    }

    func remove(_ id: String) {
        let next = ids.filter { $0 != id }
        if next != ids { set(next) }
    }

    /// 应用卸载后，把它对应的快捷入口从首页去掉
    func dropMissing(available: Set<String>) {
        let keep = ids.filter { HomeShortcutItem.builtin($0) != nil || available.contains($0) }
        if keep != ids { set(keep) }
    }

    private func set(_ next: [String]) {
        let clean = Self.sanitize(next)
        ids = clean
        UserDefaults.standard.set(clean.joined(separator: ","), forKey: idsKey)
    }

    private static func parse(_ raw: String) -> [String] {
        raw.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    private static func sanitize(_ raw: [String]) -> [String] {
        var out: [String] = []
        for id in raw where HomeShortcutItem.valid(id) && !out.contains(id) {
            out.append(id)
            if out.count >= HomeShortcutItem.maxCount { break }
        }
        return out
    }
}

// MARK: - 图标块（两色渐变底 + 白色图标；服务类用应用自带彩色图标）

struct EntryTile: View {
    let symbol: String
    let from: UInt32
    let to: UInt32
    var size: CGFloat = 42

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.29, style: .continuous)
                .fill(LinearGradient(colors: [Color(hex: from), Color(hex: to)],
                                     startPoint: .topLeading, endPoint: .bottomTrailing))
            Image(systemName: symbol)
                .font(.system(size: size * 0.5, weight: .semibold))
                .foregroundColor(.white)
        }
        .frame(width: size, height: size)
    }
}

struct ShortcutIconView: View {
    let item: HomeShortcutItem
    var size: CGFloat = 40

    var body: some View {
        Group {
            if item.isService {
                if let asset = item.iconAsset {
                    Image(asset)
                        .resizable()
                        .scaledToFit()
                        .frame(width: size * (size > 44 ? 0.73 : 0.8),
                               height: size * (size > 44 ? 0.73 : 0.8))
                        .frame(width: size, height: size)
                        .background(size > 44 ? Color.white : Color(hex: 0xF3F5F8),
                                    in: RoundedRectangle(cornerRadius: size * (size > 44 ? 0.29 : 0.28),
                                                          style: .continuous))
                } else {
                    gradientTile(letter: true)
                }
            } else {
                gradientTile(letter: false)
            }
        }
        .frame(width: size, height: size)
    }

    private func gradientTile(letter: Bool) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.29, style: .continuous)
                .fill(LinearGradient(colors: [Color(hex: item.from), Color(hex: item.to)],
                                     startPoint: .topLeading, endPoint: .bottomTrailing))
            if letter {
                Text(item.symbol)
                    .font(.system(size: size * 0.36, weight: .bold))
                    .foregroundColor(.white)
            } else {
                Image(systemName: item.symbol)
                    .font(.system(size: size * 0.54, weight: .semibold))
                    .foregroundColor(.white)
            }
        }
        .frame(width: size, height: size)
    }
}