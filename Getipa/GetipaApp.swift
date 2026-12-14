import SwiftUI

@main
struct GetipaApp: App {
    @Environment(\.scenePhase) private var scenePhase

    init() {
        BackgroundRefresh.register()
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .task {
                    // 打开 App 时检查一次更新（有监控项目才请求通知权限）
                    if !LibraryStore.shared.tracked.isEmpty {
                        await LibraryStore.shared.checkForUpdates()
                    }
                }
        }
        .onChange(of: scenePhase) { phase in
            if phase == .background {
                BackgroundRefresh.schedule()
            }
        }
    }
}
