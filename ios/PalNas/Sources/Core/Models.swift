import Foundation

// MARK: - 服务器配置

/// 一份连接配置：主机 + 五个服务的端口 + 控制台账号。
/// 端口默认值跟服务端 /etc/pal-*.conf 一致，登录后会用 /api/status 里的 ports 覆盖。
struct ServerConfig: Codable, Equatable {
    var host: String
    var port: Int
    var albumPort: Int
    var videoPort: Int
    var panPort: Int
    var parsePort: Int
    var linkPort: Int
    var user: String
    var password: String

    init(host: String = "", port: Int = 80, albumPort: Int = 8082,
         videoPort: Int = 8083, panPort: Int = 8084, parsePort: Int = 8085,
         linkPort: Int = 8086,
         user: String = "", password: String = "") {
        self.host = host
        self.port = port
        self.albumPort = albumPort
        self.videoPort = videoPort
        self.panPort = panPort
        self.parsePort = parsePort
        self.linkPort = linkPort
        self.user = user
        self.password = password
    }

    private enum CodingKeys: String, CodingKey {
        case host, port, albumPort, videoPort, panPort, parsePort, linkPort, user, password
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        host = try c.decodeIfPresent(String.self, forKey: .host) ?? ""
        port = try c.decodeIfPresent(Int.self, forKey: .port) ?? 80
        albumPort = try c.decodeIfPresent(Int.self, forKey: .albumPort) ?? 8082
        videoPort = try c.decodeIfPresent(Int.self, forKey: .videoPort) ?? 8083
        panPort = try c.decodeIfPresent(Int.self, forKey: .panPort) ?? 8084
        parsePort = try c.decodeIfPresent(Int.self, forKey: .parsePort) ?? 8085
        linkPort = try c.decodeIfPresent(Int.self, forKey: .linkPort) ?? 8086
        user = try c.decodeIfPresent(String.self, forKey: .user) ?? ""
        password = try c.decodeIfPresent(String.self, forKey: .password) ?? ""
    }

    var display: String { "\(host):\(port)" }
    var isComplete: Bool { !host.isEmpty && !user.isEmpty }

    /// 服务端所有鉴权都认 `?t=base64(user:pass)`，这里保持一致
    var token: String { Data("\(user):\(password)".utf8).base64EncodedString() }

    func baseURL(_ port: Int) -> URL? { URL(string: "http://\(host):\(port)") }
}

// MARK: - 控制台状态

struct ServerStatus: Decodable {
    struct Mem: Decodable { var total: Int64?; var avail: Int64?; var used: Int64? }
    struct Disk: Decodable { var total: Int64?; var used: Int64?; var free: Int64?; var pct: Double? }
    struct Disks: Decodable { var root: Disk?; var home: Disk? }
    struct Battery: Decodable {
        var cap: String?
        var status: String?
        var power_w: Double?
        var care: Bool?
        var care_phase: String?
        var care_low: Int?
        var care_high: Int?
        var usb_present: Bool?
    }
    struct Wifi: Decodable { var ssid: String?; var ip: String?; var signal: String?; var rate: String? }
    struct Screen: Decodable { var dpms: String?; var brightness: String? }
    struct Ports: Decodable {
        var http: Int?
        var album: Int?
        var video: Int?
        var pan: Int?
        var parse: Int?
        var link: Int?
    }

    var host: String?
    var kernel: String?
    var machine: String?
    var time: String?
    var uptime: Int?
    var load: [Double]?
    var temp: Double?
    var mem: Mem?
    var disk: Disks?
    var battery: Battery?
    var wifi: Wifi?
    var screen: Screen?
    var services: [String: Bool]?
    var ports: Ports?
}

struct AccountInfo: Decodable {
    var ok: Bool?
    var user: String?
    var `default`: Bool?
    var needs_change: Bool?
}

struct DefaultCred: Decodable {
    var ok: Bool?
    var user: String?
    var pass: String?
    var needs_change: Bool?
}

struct SimpleOK: Decodable { var ok: Bool?; var error: String? }

// MARK: - 电池保养

struct BatteryCareResp: Decodable {
    var ok: Bool?
    var care: Bool?
    var phase: String?
    var low: Int?
    var high: Int?
    var msg: String?
}

// MARK: - NAS 系统（电源 / 服务 / 共享 / 日志 / 恢复出厂）

/// 通用动作返回：/api/power、/api/service、/api/nas/config 写操作、/api/factory-request 等
struct ActionResp: Decodable {
    var ok: Bool?
    var msg: String?
    var error: String?
    var expires: Int?
}

struct NasShareInfo: Decodable {
    var addr: String?
    var path: String?
    var user: String?
    var changed: Bool?
    var running: Bool?
}

struct NasConfigResp: Decodable {
    var ok: Bool?
    var smb: NasShareInfo?
    var webdav: NasShareInfo?
    var note: String?
    var error: String?
}

struct LogResp: Decodable {
    var ok: Bool?
    var name: String?
    var path: String?
    var text: String?
    var error: String?
}

// MARK: - 应用中心（与安卓 AppsView / AppDetail 对应）

struct PalApp: Decodable, Identifiable, Equatable {
    var id: String
    var name: String
    var cat: String?
    var pkg: [String]?
    var size: String?
    var desc: String?
    var hint: String?
    var port: Int?
    var icon: String?
    var installed: Bool?
    var svc_on: Bool?
    var web: Bool?
    var autostart: Bool?
    var state: String?
    var pid: Int?

    var isInstalled: Bool { installed ?? false }
    var isService: Bool { svc_on ?? false }
    var hasWeb: Bool { (web ?? false) && (port ?? 0) > 0 }
}

struct AppsJob: Decodable, Equatable {
    var id: String?
    var title: String?
    var action: String?
    var app: String?
    var done: Bool?
    var ok: Bool?
    var error: String?
    var log: String?
    var started: Double?
}

struct AppsResponse: Decodable {
    var ok: Bool?
    var apps: [PalApp]?
    var apk: String?
    var job: AppsJob?
}

struct AppsJobResponse: Decodable {
    var ok: Bool?
    var error: String?
    var job: AppsJob?
}

struct AppsLogResponse: Decodable {
    var ok: Bool?
    var error: String?
    var log: String?
}

// MARK: - 文件操作（复制 / 移动）

struct FopJob: Decodable {
    var id: String?
    var kind: String?          // copy / move
    var done: Int?
    var total: Int?
    var bytes: Int64?
    var total_bytes: Int64?
    var current: String?
    var error: String?
    var canceled: Bool?
    var finished: Bool?
    var percent: Int?
    var skipped: Int?
}

struct FopStart: Decodable {
    var ok: Bool?
    var error: String?
    var job: FopJob?
}

struct FopStatus: Decodable {
    var ok: Bool?
    var error: String?
    var job: FopJob?
}

// MARK: - 播放记录

struct PlayHistory: Decodable, Identifiable {
    var id: Int
    var kind: String?        // movie / episode
    var title: String?       // 剧集是「剧名 第N集」
    var series: String?
    var season: Int?
    var episode: Int?
    var poster: String?
    var backdrop: String?
    var position: Double?    // 秒
    var duration: Double?
    var percent: Int?
    var finished: Bool?
    var updated: Double?
}

struct HistoryList: Decodable {
    var ok: Bool?
    var items: [PlayHistory]?
}

// MARK: - 文件

struct FileEntry: Decodable, Identifiable {
    var name: String?
    var dir: Bool?
    var size: Int64?
    var mtime: Int?
    var mode: String?
    var n: Int?          // 文件夹里有几项（-1 表示没读到）
    var id: String { name ?? "" }
    var isDir: Bool { dir ?? false }
}

struct FileListing: Decodable {
    var ok: Bool?
    var path: String?
    var parent: String?
    var entries: [FileEntry]?
}

// MARK: - 相册

struct PhotoDetail: Decodable {
    let photo: Photo
    let albums: [PhotoAlbum]
}

struct AlbumWriteResult: Decodable {
    let ok: Bool
    let id: Int?
    let count: Int?
    let dup: Bool?
    let error: String?
}

struct Photo: Decodable, Identifiable {
    var id: Int
    var name: String?
    var rel: String?
    var taken: Double?
    var w: Int?
    var h: Int?
    var fav: Bool?
    var cam: String?
    var lat: Double?
    var lon: Double?
    var size: Int64?
    var isFav: Bool { fav ?? false }
}

struct PhotoAlbum: Decodable, Identifiable {
    var id: Int
    var name: String?
    var cnt: Int?
    var cover: Int?
}

struct PhotoList: Decodable {
    var ok: Bool?
    var total: Int?
    var items: [Photo]?
}

struct PhotoBootstrap: Decodable {
    var ok: Bool?
    var user: String?
    var total: Int?
    var fav: Int?
    var gps: Int?
    var albums: [PhotoAlbum]?
}

// MARK: - 影音

struct VideoCast: Decodable, Identifiable {
    var name: String?
    var role: String?
    var avatar: String?
    var id: String { name ?? "" }
}

struct VideoCard: Decodable, Identifiable {
    var id: Int
    var kind: String?
    var title: String?
    var series: String?
    var season: Int?
    var episode: Int?
    var year: Int?
    var release_date: String?
    var runtime: Double?
    var w: Int?
    var h: Int?
    var rating: Double?
    var overview: String?
    var ep_title: String?      // TMDB 单集标题
    var ep_overview: String?   // TMDB 单集简介
    var ep_still: String?      // TMDB 单集剧照（没有时回退海报/背景图）
    var genres: String?
    var director: String?
    var actors: String?
    var poster: String?
    var backdrop: String?
    var type: String?
    var count: Int?
    var path: String?      // 单集的源文件路径（没有集名时拿文件名兜底）
    var size: Int64?
    var vcodec: String?
    var acodec: String?
    var scraped: Bool?
    var added: Double?
    var has_poster: Bool?
    var has_backdrop: Bool?

    /// 兼容老服务端没有 scraped 字段：有任意元数据就算已刮削
    var isScraped: Bool {
        if let s = scraped { return s }
        if let o = overview, !o.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return true }
        if let r = rating, r > 0 { return true }
        for s in [genres, director, actors] {
            if let t = s?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty { return true }
        }
        return false
    }
}

struct VideoList: Decodable {
    var ok: Bool?
    var cards: [VideoCard]?
    var count: Int?
    var files: Int?
    var bytes: Int64?
    var roots: [String]?
    var source: String?
    var pan_dir: String?
}

/// GET/POST /api/source：影音库影片源（local 本地影库 / pan 百度网盘）
struct VideoSourceState: Decodable {
    var ok: Bool?
    var source: String?
    var pan_dir: String?
    var changed: Bool?
    var error: String?
}

struct SeriesDetail: Decodable {
    struct Item: Decodable {
        var id: Int?
        var title: String?
        var series: String?
        var year: Int?
        var poster: String?
        var backdrop: String?
        var overview: String?
        var genres: String?
        var rating: Double?
        var director: String?
        var actors: String?
        var cast: [VideoCast]?
        var scraped: Bool?
        var count: Int?
        var runtime: Double?     // 电影详情（/api/item/<id>）带这些；剧集详情里为空
        var w: Int?
        var h: Int?
        var vcodec: String?
        var acodec: String?
        var size: Int64?
        var path: String?
        var episodes: [VideoCard]?
    }
    var ok: Bool?
    var item: Item?
}

/// 单条刮削（POST /api/scrape/<id>）
struct VideoScrapeResp: Decodable {
    var ok: Bool?
    var applied: Int?
    var source: String?
    var title: String?
    var error: String?
    var item: SeriesDetail.Item?
}

/// 刷新单部剧目录（POST /api/series/rescan）
struct VideoRescanResp: Decodable {
    var ok: Bool?
    var title: String?
    var added: Int?
    var removed: Int?
    var total: Int?
    var error: String?
}

/// 手写元数据（POST /api/nfo/<id>）
struct VideoNFOResp: Decodable {
    var ok: Bool?
    var nfo: String?
    var item: SeriesDetail.Item?
}

// MARK: - 网盘

struct PanFile: Decodable, Identifiable {
    var fs_id: Int64?
    var name: String?
    var path: String?
    var is_dir: Bool?
    var size: Int64?
    var mtime: Int?
    var id: Int64 { fs_id ?? 0 }
    var isDir: Bool { is_dir ?? false }
}

struct PanListing: Decodable {
    var ok: Bool?
    var dir: String?
    var files: [PanFile]?
}

struct PanTask: Decodable, Identifiable {
    var id: Int
    var name: String?
    var state: String?
    var done: Int64?
    var total: Int64?
    var speed: Double?
    var dest: String?
    var error: String?
    var progress: Double {
        let t = Double(total ?? 0)
        return t > 0 ? min(1, Double(done ?? 0) / t) : 0
    }
}

struct PanTasks: Decodable {
    var ok: Bool?
    var tasks: [PanTask]?
}

struct PanStatus: Decodable {
    var ok: Bool?
    var configured: Bool?
    var logged_in: Bool?
    var token_valid: Bool?
    var baidu_name: String?
    var token_expire: String?
    var client_id: String?
    var download_root: String?
    var tasks: Int?
    var quota_total: Int64?
    var quota_used: Int64?
}

struct PanStarted: Decodable {
    var ok: Bool?
    var started: Int?
    var ids: [Int]?
}

// MARK: 剧集查重（palpan /api/dup/*）
struct DupFile: Decodable, Identifiable, Hashable {
    var path: String?
    var name: String?
    var sub: String?
    var size: Int64?
    var junk: Bool?
    var id: String { path ?? name ?? UUID().uuidString }
}

struct DupEp: Decodable, Identifiable, Hashable {
    var season: Int?
    var ep: Int?
    var files: [DupFile]?
    var id: String { "S\(season ?? 0)E\(ep ?? 0)" }
}

struct DupShow: Decodable, Identifiable, Hashable {
    var path: String?
    var name: String?
    var dup_eps: Int?
    var size: Int64?
    var eps: [DupEp]?
    var id: String { path ?? name ?? UUID().uuidString }
}

struct DupScanStatus: Decodable {
    var ok: Bool?
    var running: Bool?
    var scanned: Int?
    var total: Int?
    var current: String?
    var error: String?
    var result: [DupShow]?
    var finished_at: Double?
}

struct PanDeleted: Decodable {
    var ok: Bool?
    var deleted: [String]?
    var failed: [String]?
}

/// POST /api/rename
struct PanRenamed: Decodable {
    var ok: Bool?
    var path: String?
    var newname: String?
}

/// POST /api/share/inspect
struct PanShareInspect: Decodable {
    var ok: Bool?
    var share_token: String?
    var title: String?
    var files: [PanFile]?
    var total: Int?
    var dir_suggest: String?
    var dirs: [String]?
    var error: String?
    var code: String?
}

/// GET /api/share/dirs：历史转存目录 + 自动转存任务目标目录
struct PanShareDirs: Decodable {
    var ok: Bool?
    var dirs: [String]?
    var error: String?
}

/// POST /api/share/transfer
struct PanShareTransfer: Decodable {
    var ok: Bool?
    var dir: String?
    var title: String?
    var count: Int?
    var msg: String?
    var error: String?
    var code: String?
}

/// 自动转存任务（GET /api/autosave/tasks）
struct PanAutoTask: Decodable, Identifiable {
    var id: String
    var name: String?
    var title: String?
    var url: String?
    var pwd: String?
    var dir: String?
    var interval: Int?
    var enabled: Bool?
    var created: Double?
    var last_run: Double?
    var next_run: Double?
    var last_status: String?
    var last_msg: String?
    var last_count: Int?
    var total_transferred: Int?
    var running: Bool?
}

struct PanAutoTasks: Decodable {
    var ok: Bool?
    var tasks: [PanAutoTask]?
    var now: Double?
    var error: String?
    var code: String?
}

/// POST /api/autosave/tasks 及其动作接口的统一返回
struct PanAutoTaskResp: Decodable {
    var ok: Bool?
    var task: PanAutoTask?
    var msg: String?
    var error: String?
    var code: String?
    var running: Bool?
    var removed: Bool?
}

/// /api/play/<id> 的返回：告诉客户端这条片子能不能直接喂 AVPlayer，
/// 还是需要服务端先换壳（remux）/ 重编码（transcode）
struct PlayInfo: Decodable {
    var ok: Bool?
    var mode: String?       // direct / remux / transcode
    var state: String?      // ready / queued / working / failed
    var percent: Int?
    var url: String?
    var message: String?
    var error: String?
    var elapsed: Int?
    var detail: PlayDetail?
}

struct PlayDetail: Decodable {
    var vcodec: String?
    var acodec: String?
    var profile: String?
    var pix_fmt: String?
    var tag: String?
    var height: Int?
    var duration: Double?
}

// MARK: - 影音库配置（媒体目录 / 扫描 / 刮削）

struct VideoRoots: Decodable {
    var ok: Bool?
    var roots: [String]?
    var error: String?
}

/// 服务端 SCAN 字典：保留着上一次扫描的统计
struct ScanState: Decodable {
    var running: Bool?
    var total: Int?
    var done: Int?
    var added: Int?
    var updated: Int?
    var removed: Int?
    var errors: Int?
    var percent: Int?
    var current: String?
    var phase: String?
    var listed: Int?
    var found: Int?
    var stopped: Bool?
}

struct ScanStatus: Decodable {
    var ok: Bool?
    var scan: ScanState?
    var ffmpeg: Bool?
    var ffprobe: Bool?
}

struct ScrapeFailed: Decodable, Identifiable {
    var id: Int
    var title: String?
    var error: String?
}

struct ScrapeState: Decodable {
    var running: Bool?
    var total: Int?
    var done: Int?
    var ok: Int?
    var fail: Int?
    var percent: Double?
    var current: String?
    var elapsed: Int?
    var mode: String?
    var failed: [ScrapeFailed]?
}

struct ScrapeStatus: Decodable {
    var ok: Bool?
    var started: Bool?
    var scrape: ScrapeState?
}

struct ScrapeConfig: Decodable {
    var provider: String?
    var cookie: String?
    var tmdb_key: String?
    var metatube_url: String?
    var proxy: String?
    var interval: String?
}

struct ScrapeConfResp: Decodable {
    var ok: Bool?
    var config: ScrapeConfig?
}

struct ScrapeTestItem: Decodable, Identifiable {
    var name: String?
    var ok: Bool?
    var ms: Int?
    var detail: String?
    var id: String { name ?? "" }
}

struct ScrapeTestResp: Decodable {
    var ok: Bool?
    var results: [ScrapeTestItem]?
    var error: String?
}

// MARK: - 网盘配置（凭证 / 设备码授权）

struct PanConfigSaved: Decodable {
    var ok: Bool?
    var msg: String?
    var client_id: String?
}

struct PanAuthStart: Decodable {
    var ok: Bool?
    var user_code: String?
    var verification_url: String?
    var qrcode_url: String?
    var expires_in: Int?
    var interval: Int?
}

/// state: none / pending / ok / error
struct PanAuthPoll: Decodable {
    var ok: Bool?
    var state: String?
    var msg: String?
}

struct PanMsg: Decodable {
    var ok: Bool?
    var msg: String?
}

// MARK: - Docker（udocker 用户态兼容引擎）

struct DockerStatus: Decodable {
    struct Home: Decodable {
        var total: Int64?
        var used: Int64?
        var free: Int64?
        var pct: Double?
    }

    var ok: Bool?
    var engine: String?
    var version: String?
    var kernel_pid_ns: Bool?
    var images: Int?
    var containers: Int?
    var running: Int?
    var data_dir: String?
    var disk_used: Int64?
    var home: Home?
    var registry: String?
    var default_registry: String?
    var note: String?
}

struct DockerContainerInfo: Decodable, Identifiable {
    var name: String
    var image: String?
    var running: Bool?
    var status: String?
    var pid: Int?
    var ports: [String]?
    var volumes: [String]?
    var env: [String]?
    var workdir: String?
    var cmd: [String]?
    var id: String { name }
}

struct DockerContainersResp: Decodable {
    var ok: Bool?
    var containers: [DockerContainerInfo]?
}

struct DockerImagesResp: Decodable {
    var ok: Bool?
    var images: [String]?
}

struct DockerJob: Decodable {
    var id: String?
    var title: String?
    var done: Bool?
    var ok: Bool?
    var error: String?
    var log: String?
    var started: Double?
}

struct DockerJobResp: Decodable {
    var ok: Bool?
    var job: DockerJob?
}

struct DockerOkResp: Decodable {
    var ok: Bool?
}

struct DockerRegistryResp: Decodable {
    var ok: Bool?
    var registry: String?
    var `default`: String?
}

struct DockerLogsResp: Decodable {
    var ok: Bool?
    var name: String?
    var log: String?
}

// MARK: - 代理 / Clash（mihomo 内核）

struct ClashGroup: Decodable, Identifiable {
    var name: String
    var type: String?
    var now: String?
    var nodes: [String]?
    var delay: Int?
    var node_delays: [String: Int]?
    var id: String { name }
}

struct ClashStatus: Decodable {
    struct SubInfo: Decodable {
        var upload: Int64?
        var download: Int64?
        var total: Int64?
        var expire: Int64?
    }

    var ok: Bool?
    var running: Bool?
    var mixed_port: Int?
    var api_port: Int?
    var has_config: Bool?
    var subscription: String?
    var updated: Double?
    var version: String?
    var mode: String?
    var groups: [ClashGroup]?
    var api_error: String?
    var sub_info: SubInfo?
    var allow_lan: Bool?
    var lan_ip: String?
}

struct ClashDelayResp: Decodable {
    var ok: Bool?
    var group: String?
    var delays: [String: Int]?
}

struct ClashResult: Decodable {
    var proxies: Int?
    var providers: Int?
    var groups: Int?
    var rules: Int?
    var running: Bool?
    var pid: Int?
}

struct ClashImportResp: Decodable {
    var ok: Bool?
    var result: ClashResult?
}

struct ClashApplyResp: Decodable {
    var ok: Bool?
    var messages: [String]?
    var proxy: String?
}

struct ClashLogsResp: Decodable {
    var ok: Bool?
    var log: String?
}

struct ClashMsgResp: Decodable {
    var ok: Bool?
}
