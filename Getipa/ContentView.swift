import SwiftUI

struct ContentView: View {
    @ObservedObject private var library = LibraryStore.shared

    var body: some View {
        TabView {
            StoreView()
                .tabItem { Label("商店", systemImage: "bag.fill") }
            SearchView()
                .tabItem { Label("搜索", systemImage: "magnifyingglass") }
            DownloadsView()
                .tabItem { Label("已下载", systemImage: "arrow.down.circle.fill") }
            UpdatesView()
                .tabItem { Label("更新", systemImage: "bell.badge.fill") }
                .badge(library.updatesAvailable.count)
            SettingsView()
                .tabItem { Label("设置", systemImage: "gearshape.fill") }
        }
    }
}
