import SwiftUI

@main
struct MyIPTVApp: App {
    @State private var model: AppModel
    @State private var catalog: CatalogStore
    @State private var progress: PlaybackProgressStore
    @State private var epg: EPGStore
    @State private var lineup: LineupStore

    init() {
        // UI tests (-UITestDemo): wipe saved preferences first, so every launch starts clean.
        // This must run before the stores below read their settings.
        DemoMode.resetSavedState()
        _model = State(initialValue: AppModel())
        _catalog = State(initialValue: CatalogStore())
        _progress = State(initialValue: PlaybackProgressStore())
        _epg = State(initialValue: EPGStore())
        _lineup = State(initialValue: LineupStore())
    }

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
    @Environment(LineupStore.self) private var lineup
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage(L10n.storageKey) private var language = AppLanguage.english.rawValue
    @State private var section: LibrarySection = .home

    var body: some View {
        Group {
            if model.credentials == nil {
                LoginView()
            } else {
                // Rebuilt when the language changes, so every screen picks up the new texts.
                LibraryView(section: $section)
                    .id(language)
                    // myiptv://live, myiptv://movies … (Top Shelf shortcuts) open that section;
                    // myiptv://channel/<id> and myiptv://resume/<key> (Top Shelf) start playing,
                    // myiptv://info/<key> opens the movie or series page.
                    .onOpenURL { url in
                        if let link = TopShelfLink(url: url) {
                            model.pendingLink = link
                        } else if let host = url.host, let target = LibrarySection(rawValue: host) {
                            section = target
                        }
                    }
            }
        }
        .environment(\.locale, (AppLanguage(rawValue: language) ?? .english).locale)
        .preferredColorScheme(.dark)
        // Keep the Top Shelf (recent channels, Continue Watching) up to date.
        .onAppear { publishTopShelf() }
        .onChange(of: model.recents) { _, _ in publishTopShelf() }
        .onChange(of: progress.ordered) { _, _ in publishTopShelf() }
        .onChange(of: language) { _, _ in publishTopShelf() }
        .onChange(of: model.credentials) { _, newValue in
            if newValue == nil {
                catalog.reset()
                progress.removeAll()
                epg.reset()
                ContentUpdater.shared.reset()
            }
        }
        // Channels, movies and series: at startup, then when they are older than the chosen interval.
        .task(id: model.credentials) { await keepContentFresh() }
        .onChange(of: scenePhase) { _, phase in
            guard phase == .active else { return }
            Task {
                // A player left open in the background needs a moment to show that it is there.
                try? await Task.sleep(for: .seconds(3))
                await ContentUpdater.shared.updateIfDue(model: model, catalog: catalog, lineup: lineup)
            }
        }
    }

    private func keepContentFresh() async {
        guard model.credentials != nil else { return }
        // Not tied to this view: a download that started always finishes.
        Task { await ContentUpdater.shared.startup(model: model, catalog: catalog, lineup: lineup) }
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(60))
            if Task.isCancelled { return }
            // The channel list must not change under the user in Live TV: later, or when they come back to the app.
            if section == .live { continue }
            Task { await ContentUpdater.shared.updateIfDue(model: model, catalog: catalog, lineup: lineup) }
        }
    }

    private func publishTopShelf() {
        TopShelfPublisher.shared.schedule(recents: model.recents, progress: progress.ordered, client: model.client)
    }
}
