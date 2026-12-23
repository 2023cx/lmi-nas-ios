import Foundation
import SwiftUI
import UIKit

// MARK: - 配色（对齐安卓端的蓝白风格）

extension Color {
    static let palBlue = Color(red: 0.145, green: 0.388, blue: 0.922)
    static let palBlueSoft = Color(red: 0.298, green: 0.553, blue: 1.000)
    static let palBg = Color(red: 0.957, green: 0.969, blue: 0.988)
    static let palCard = Color.white
    static let palText = Color(red: 0.059, green: 0.090, blue: 0.165)
    static let palMuted = Color(red: 0.392, green: 0.455, blue: 0.545)
    static let palLine = Color(red: 0.886, green: 0.910, blue: 0.941)
    static let palField = Color(red: 0.957, green: 0.969, blue: 0.988)
    static let palWarn = Color(red: 0.851, green: 0.467, blue: 0.024)
    static let palOk = Color(red: 0.086, green: 0.639, blue: 0.290)
    static let palBad = Color(red: 0.863, green: 0.149, blue: 0.149)
}

// MARK: - 格式化

enum Fmt {
    static func bytes(_ n: Int64?) -> String {
        guard let n, n > 0 else { return "—" }
        let units = ["B", "KB", "MB", "GB", "TB"]
        var v = Double(n)
        var i = 0
        while v >= 1024 && i < units.count - 1 { v /= 1024; i += 1 }
        return i == 0 ? "\(Int(v)) \(units[i])" : String(format: "%.1f %@", v, units[i])
    }

    static func duration(_ sec: Double?) -> String {
        guard let sec, sec > 0 else { return "—" }
        let s = Int(sec)
        let h = s / 3600, m = (s % 3600) / 60
        return h > 0 ? "\(h) 小时 \(m) 分" : "\(m) 分钟"
    }

    static func date(_ epoch: Double?) -> String {
        guard let epoch, epoch > 0 else { return "—" }
        let df = DateFormatter()
        df.locale = Locale(identifier: "zh_CN")
        df.dateFormat = "yyyy-MM-dd HH:mm"
        return df.string(from: Date(timeIntervalSince1970: epoch))
    }

    static func uptime(_ sec: Int?) -> String {
        guard let sec, sec > 0 else { return "—" }
        let d = sec / 86400, h = (sec % 86400) / 3600, m = (sec % 3600) / 60
        if d > 0 { return "\(d) 天 \(h) 小时" }
        if h > 0 { return "\(h) 小时 \(m) 分" }
        return "\(m) 分钟"
    }

    static func percent(_ v: Double?) -> String {
        guard let v else { return "—" }
        return String(format: "%.0f%%", v)
    }
}

// MARK: - 通用修饰

struct CardBackground: ViewModifier {
    var padding: CGFloat = 16
    func body(content: Content) -> some View {
        content
            .padding(padding)
            .background(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(Color.palCard)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .stroke(Color.palLine, lineWidth: 0.5)
            )
    }
}

/// 卡片按钮：按下立刻给一点点缩进和变淡，避免「点了没反应」的错觉。
/// `.plain` 样式完全不给按下反馈，用户连点几下是常见反应。
struct CardButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.985 : 1)
            .opacity(configuration.isPressed ? 0.72 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

extension View {
    func cardBackground(padding: CGFloat = 16) -> some View {
        modifier(CardBackground(padding: padding))
    }

    /// 卡片样式，但把「内边距 + 圆角」算进可点击范围。
    ///
    /// `Button`/`NavigationLink` 在 `.buttonStyle(.plain)` 下只认 label 真正画出来的
    /// 内容（图标、文字），四周的 padding 和 `Spacer` 撑出来的空白都收不到点击 ——
    /// 表现就是「点好几下才进去」。把 padding 和背景放进 label 内部，
    /// 再用 contentShape 把整块圆角矩形声明成命中区，才能一点就进。
    func tappableCard(padding: CGFloat = 16) -> some View {
        self
            .padding(padding)
            .background(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(Color.palCard)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .stroke(Color.palLine, lineWidth: 0.5)
            )
            .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    /// 列表行同样的坑：HStack 里的 Spacer 是透明区域，不加 contentShape 就只有
    /// 文字上能点中，点行尾的箭头/空白没反应。
    func rowHitTarget() -> some View {
        contentShape(Rectangle())
    }
}

// MARK: - 图片缓存

final class ImageCache {
    static let shared = ImageCache()

    private let mem = NSCache<NSString, UIImage>()
    private let dir: URL

    init() {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        dir = base.appendingPathComponent("art", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        mem.countLimit = 300
    }

    private func fileURL(_ key: String) -> URL {
        let name = String(format: "%08x", key.hashValue & 0xffffffff)
        return dir.appendingPathComponent(name + ".img")
    }

    func cached(_ url: URL) -> UIImage? {
        let key = url.absoluteString as NSString
        if let img = mem.object(forKey: key) { return img }
        if let data = try? Data(contentsOf: fileURL(url.absoluteString)),
           let img = UIImage(data: data) {
            mem.setObject(img, forKey: key)
            return img
        }
        return nil
    }

    func load(_ url: URL) async -> UIImage? {
        if let img = cached(url) { return img }
        var req = URLRequest(url: url)
        req.timeoutInterval = 25
        req.cachePolicy = .reloadIgnoringLocalCacheData
        do {
            let (data, resp) = try await URLSession.shared.data(for: req)
            guard let http = resp as? HTTPURLResponse, http.statusCode == 200,
                  let img = UIImage(data: data) else { return nil }
            mem.setObject(img, forKey: url.absoluteString as NSString)
            try? data.write(to: fileURL(url.absoluteString), options: .atomic)
            return img
        } catch {
            return nil
        }
    }
}

struct RemoteImage: View {
    let url: URL?
    var contentMode: ContentMode = .fill

    @State private var image: UIImage?
    @State private var loading = false

    var body: some View {
        ZStack {
            Color.palField
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .aspectRatio(contentMode: contentMode)
            } else if loading {
                ProgressView().scaleEffect(0.7)
            } else {
                Image(systemName: "photo")
                    .font(.system(size: 22))
                    .foregroundColor(Color.palMuted.opacity(0.45))
            }
        }
        .clipped()
        .task(id: url?.absoluteString) {
            guard let url else { image = nil; return }
            if let hit = ImageCache.shared.cached(url) { image = hit; return }
            loading = true
            image = await ImageCache.shared.load(url)
            loading = false
        }
    }
}

// MARK: - 小组件

struct KVCell: View {
    let k: String
    let v: String
    var color: Color = .palText

    var body: some View {
        HStack(spacing: 12) {
            Text(k)
                .font(.system(size: 13))
                .foregroundColor(Color.palMuted)
            Spacer(minLength: 8)
            Text(v)
                .font(.system(size: 13, weight: .medium))
                .foregroundColor(color)
                .multilineTextAlignment(.trailing)
        }
        .padding(.vertical, 6)
    }
}

struct Bar: View {
    let value: Double      // 0...1
    var tint: Color = .palBlue

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.palField)
                Capsule()
                    .fill(tint)
                    .frame(width: CGFloat(max(0, min(1, value))) * geo.size.width)
            }
        }
        .frame(height: 6)
    }
}

struct EmptyHint: View {
    let icon: String
    let text: String

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 30, weight: .light))
                .foregroundColor(Color.palMuted.opacity(0.5))
            Text(text)
                .font(.system(size: 13))
                .foregroundColor(Color.palMuted)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 36)
    }
}
