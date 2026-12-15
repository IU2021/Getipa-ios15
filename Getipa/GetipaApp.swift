import SwiftUI

@main
struct GetipaApp: App {
    @Environment(\.scenePhase) private var scenePhase

    init() {
        BackgroundRefresh.register()
    }

    var body: some Scene {
        WindowGroup {
            // 启动更新检查与自更新弹窗在 ContentView 的 task 中执行（每次启动一次）。
            ContentView()
        }
        .onChange(of: scenePhase) { phase in
            if phase == .background {
                BackgroundRefresh.schedule()
            }
        }
    }
}
