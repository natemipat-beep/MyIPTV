import SwiftUI

@main
struct MyIPTVApp: App {
    @State private var model = AppModel()
    @State private var catalog = CatalogStore()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(model)
                .environment(catalog)
        }
    }
}

struct RootView: View {
    @Environment(AppModel.self) private var model
    @Environment(CatalogStore.self) private var catalog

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
            if newValue == nil { catalog.reset() }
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
