import SwiftUI

@main
struct MyIPTVApp: App {
    @State private var model = AppModel()
    @State private var catalog = CatalogStore()
    @State private var progress = PlaybackProgressStore()
    @State private var epg = EPGStore()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(model)
                .environment(catalog)
                .environment(progress)
                .environment(epg)
        }
    }
}

struct RootView: View {
    @Environment(AppModel.self) private var model
    @Environment(CatalogStore.self) private var catalog
    @Environment(PlaybackProgressStore.self) private var progress
    @Environment(EPGStore.self) private var epg

    var body: some View {
        Group {
            if model.credentials == nil {
                LoginView()
            } else {
                MainTabView()
            }
        }
        .preferredColorScheme(.dark)
        .onChange(of: model.credentials) { _, newValue in
            if newValue == nil {
                catalog.reset()
                progress.removeAll()
                epg.reset()
            }
        }
    }
}

struct MainTabView: View {
    var body: some View {
        // Top tab bar, like the Apple TV app.
        TabView {
            HomeView()
                .tabItem { Label("Home", systemImage: "house") }

            LibraryView()
                .tabItem { Label("Library", systemImage: "square.stack") }

            SettingsView()
                .tabItem { Label("Settings", systemImage: "gear") }
        }
        .preferredColorScheme(.dark)
    }
}
