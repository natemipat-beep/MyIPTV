import SwiftUI

@main
struct MyIPTVApp: App {
    @State private var model = AppModel()
    @State private var catalog = CatalogStore()
    @State private var progress = PlaybackProgressStore()
    @State private var epg = EPGStore()
    @State private var lineup = LineupStore()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(model)
                .environment(catalog)
                .environment(progress)
                .environment(epg)
                .environment(lineup)
        }
    }
}

struct RootView: View {
    @Environment(AppModel.self) private var model
    @Environment(CatalogStore.self) private var catalog
    @Environment(PlaybackProgressStore.self) private var progress
    @Environment(EPGStore.self) private var epg
    @AppStorage(L10n.storageKey) private var language = AppLanguage.english.rawValue
    @State private var tab = 0

    var body: some View {
        Group {
            if model.credentials == nil {
                LoginView()
            } else {
                // Rebuilt when the language changes, so every screen picks up the new texts.
                MainTabView(selection: $tab)
                    .id(language)
            }
        }
        .environment(\.locale, (AppLanguage(rawValue: language) ?? .english).locale)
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
    @Binding var selection: Int

    var body: some View {
        // Top tab bar, like the Apple TV app.
        TabView(selection: $selection) {
            HomeView()
                .tabItem { Label(tr("Home", "Accueil"), systemImage: "house") }
                .tag(0)

            LibraryView()
                .tabItem { Label(tr("Library", "Bibliothèque"), systemImage: "square.stack") }
                .tag(1)

            SearchView()
                .tabItem { Label(tr("Search", "Rechercher"), systemImage: "magnifyingglass") }
                .tag(3)

            SettingsView()
                .tabItem { Label(tr("Settings", "Réglages"), systemImage: "gear") }
                .tag(2)
        }
        .preferredColorScheme(.dark)
    }
}
