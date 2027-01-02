import SwiftUI
import BackgroundTasks

@main
struct PalNasApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var app = AppState()
    @StateObject private var aiChat = AIChatEngine()

    init() {
        // 系统空闲时唤醒做增量备份（免费签名也能注册，调不调度由系统决定）
        BGTaskScheduler.shared.register(forTaskWithIdentifier: "com.palnas.app.backup",
                                        using: nil) { task in
            guard let t = task as? BGProcessingTask else {
                task.setTaskCompleted(success: false)
                return
            }
            Task { @MainActor in PalBackup.shared.handleBackground(t) }
        }
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(app)
                .environmentObject(aiChat)
                .preferredColorScheme(.light)
        }
    }
}

final class AppState: ObservableObject {
    @Published var server: ServerConfig? = Store.server

    var api: PalAPI? {
        guard let s = server else { return nil }
        return PalAPI(s)
    }

    func save(_ cfg: ServerConfig) {
        server = cfg
        Store.server = cfg
    }

    func forget() {
        server = nil
        Store.server = nil
    }
}

/// 方向门闩：App 默认锁竖屏，只有视频播放界面打开时放开横竖旋转。
/// 回调都在主线程（AppDelegate 的方向询问、SwiftUI 的 onAppear/onDisappear），无需加锁。
final class OrientationGate {
    static let shared = OrientationGate()
    /// 视频播放中：允许横竖屏；其余一律竖屏
    private(set) var videoActive = false

    /// 进入视频播放页：放开横竖屏，跟传感器走（不主动旋转）
    func allow() {
        videoActive = true
    }

    /// 离开视频播放页：收回竖屏锁定；如果正横着屏，立刻把界面弹回竖屏
    func restrict() {
        videoActive = false
        for scene in UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
        where scene.activationState == .foregroundActive {
            scene.requestGeometryUpdate(.iOS(interfaceOrientations: .portrait))
        }
    }
}

/// 方向总闸：AppDelegate 按开关回答系统「这个 App 允许哪些方向」。
/// Info.plist 里的横屏声明保留（播放器要靠它旋转），真正听谁的由这里说了算。
final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication,
                     supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask {
        OrientationGate.shared.videoActive ? .allButUpsideDown : .portrait
    }
}

struct RootView: View {
    @EnvironmentObject var app: AppState
    @State private var showSplash = true

    var body: some View {
        Group {
            if showSplash {
                SplashView { showSplash = false }
            } else if app.server == nil {
                ConnectView()
            } else {
                MainTabView()
            }
        }
        .animation(.easeInOut(duration: 0.22), value: showSplash)
        .animation(.easeInOut(duration: 0.22), value: app.server == nil)
    }
}

struct MainTabView: View {
    @EnvironmentObject var app: AppState
    @Environment(\.scenePhase) private var scenePhase
    @State private var tab = 0

    var body: some View {
        TabView(selection: $tab) {
            OverviewView(tab: $tab)
                .tabItem {
                    Label {
                        Text("概览")
                    } icon: {
                        if tab == 0 {
                            Image("OverviewTabActive").renderingMode(.original)
                        } else {
                            Image(systemName: "square.grid.2x2")
                        }
                    }
                }
                .tag(0)

            FilesView()
                .tabItem { Label("文件", systemImage: "folder") }
                .tag(1)

            PhotosView()
                .tabItem { Label("相册", systemImage: "photo.on.rectangle") }
                .tag(2)

            VideosView()
                .tabItem { Label("影音", systemImage: "play.rectangle") }
                .tag(3)

            PanView()
                .tabItem { Label("网盘", systemImage: "cloud") }
                .tag(4)
        }
        .tint(Color.palBlue)
        .task {
            guard PalBackup.shared.enabled else { return }
            PalBackup.shared.scheduleBackground()
            if let s = app.server {
                await PalBackup.shared.run(server: s)
            }
        }
        // 备份只在 App 前台时才能真正跑：切回前台就接着补，否则用户以为一直不动
        .onChange(of: scenePhase) { ph in
            guard ph == .active, PalBackup.shared.enabled, let s = app.server else { return }
            Task { await PalBackup.shared.run(server: s) }
        }
    }
}
