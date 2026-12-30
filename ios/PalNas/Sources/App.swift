import SwiftUI
import UIKit
import BackgroundTasks

/// 后台视频缓存下载完成时，系统把完成回调交给 AppDelegate，由它转给 VideoCacheManager
final class PalNasAppDelegate: NSObject, UIApplicationDelegate {
    var videoCacheBackgroundCompletion: (() -> Void)?

    func application(_ application: UIApplication,
                     handleEventsForBackgroundURLSession identifier: String,
                     completionHandler: @escaping () -> Void) {
        if identifier == VideoCacheManager.sessionIdentifier {
            videoCacheBackgroundCompletion = completionHandler
            _ = VideoCacheManager.shared
        } else {
            completionHandler()
        }
    }
}

@main
struct PalNasApp: App {
    @UIApplicationDelegateAdaptor(PalNasAppDelegate.self) private var appDelegate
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
