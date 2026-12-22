import SwiftUI
import UIKit

/// Sections of the side menu, in display order.
enum LibrarySection: String, CaseIterable, Identifiable {
    case home, live, movies, series, search, settings

    var id: String { rawValue }

    var title: String {
        switch self {
        case .home: return tr("Home", "Accueil")
        case .live: return tr("Live TV", "Télé en direct")
        case .movies: return tr("Movies", "Films")
        case .series: return tr("Series", "Séries")
        case .search: return tr("Search", "Rechercher")
        case .settings: return tr("Settings", "Réglages")
        }
    }

    var icon: String {
        switch self {
        case .home: return "house"
        case .live: return "tv"
        case .movies: return "film"
        case .series: return "rectangle.stack"
        case .search: return "magnifyingglass"
        case .settings: return "gear"
        }
    }
}

/// A movie or episode to play in the on-demand player.
struct OnDemandPlayback: Identifiable {
    let id = UUID()
    let title: String
    let url: URL
    var resumeKey: String? = nil
    var startAtMs: Int32? = nil
    var template: PlaybackEntry? = nil
    var onFinished: (() -> Void)? = nil
    var queue: EpisodeQueue? = nil
}

extension OnDemandPlayback {
    /// Plays a half-watched movie or episode again from its saved position (Continue Watching).
    @MainActor
    static func resuming(_ entry: PlaybackEntry, model: AppModel) -> OnDemandPlayback? {
        guard let client = model.client else { return nil }
        var url: URL?
        var finished: (() -> Void)?
        if let movie = entry.makeMovie() {
            url = client.movieURL(for: movie)
            finished = { model.setWatched(movie, true) }
        } else if let episode = entry.makeEpisode() {
            url = client.episodeURL(for: episode)
        }
        guard let url else {
            model.log("No playback URL for \(entry.title)")
            return nil
        }
        let start: Int32? = entry.positionMs > 0 ? Int32(clamping: entry.positionMs) : nil
        return OnDemandPlayback(title: entry.title,
                                url: url,
                                resumeKey: entry.key,
                                startAtMs: start,
                                template: entry,
                                onFinished: finished)
    }
}

/// Which slice of movies or series is shown.
enum BrowseFilter: Hashable {
    case recent
    case favorites
    case genre(String)
    case year(Int)
}

/// App shell: one side menu on the left (Home, Live TV, Movies, Series, Search, Settings) and the
/// selected screen on the right. The menu folds away completely while the content has focus;
/// pressing left from the content's left edge brings it back.
struct LibraryView: View {
    @Binding var section: LibrarySection

    @AppStorage(PosterLayout.storageKey) private var postersPerRow = PosterLayout.defaultCount
    @Environment(AppModel.self) private var model
    @Environment(CatalogStore.self) private var catalog
    @Environment(EPGStore.self) private var epg
    @Environment(LineupStore.self) private var lineup
    @Environment(PlaybackProgressStore.self) private var progress

    @State private var showLineupChooser = false
    /// Movie or episode started from a Top Shelf "Continue Watching" tile.
    @State private var linkPlayback: OnDemandPlayback?
    @State private var browseFilter: [LibrarySection: BrowseFilter] = [:]

    @State private var errorMessage: String?

    @AppStorage("browse.grouping") private var groupingRaw = BrowseGrouping.genre.rawValue
    @AppStorage("browse.sort") private var sortRaw = BrowseSort.recent.rawValue
    @AppStorage("browse.hideWatched") private var hideWatched = false
    @AppStorage("browse.hideNotInterested") private var hideNotInterested = true
    @AppStorage("browse.minCritic") private var minCritic = 0
    @State private var searchText = ""

    @State private var liveSession: PlayingSession?
    @State private var openMovie: VODItem?
    @State private var openSeries: SeriesItem?
    /// Id of the focused channel in the Live TV layout (nil when focus is elsewhere).
    @FocusState private var liveFocus: Int?
    /// Focused row of the Live TV "Upcoming" list.
    @FocusState private var upcomingFocus: Int?
    /// Every focusable row of the side menu has an id here ("section-live", "fav", "g-Action", ...).
    /// Non-nil means focus is inside the menu; going back to nil means focus moved into the content.
    @FocusState private var sidebarFocus: String?
    /// Invisible strip at the left edge of the content: focusing it (left from the content) opens the menu.
    @FocusState private var catcherFocused: Bool
    /// True while the Live TV layout editor is open.
    @State private var liveLayoutEditing = false
    /// True while the Live TV preview, "Now on air" or a details sheet owns focus.
    @State private var liveWindowFocused = false

    /// True while the side menu is on screen. Folded (false) when the content has focus.
    @State private var menuOpen = true
    @State private var foldTask: Task<Void, Never>?
    @State private var didInitialFocus = false

    private static let menuWidth: CGFloat = 290

    var body: some View {
        NavigationStack {
            ZStack {
                AppBackground()

                HStack(alignment: .top, spacing: 0) {
                    if menuOpen {
                        sidebar
                            .frame(width: Self.menuWidth)
                            // The panel colour also fills the strip above the menu.
                            .background(Color(white: 0.06).ignoresSafeArea())
                            .focusSection()
                            .transition(.move(edge: .leading))
                    } else if !(section == .live && liveLayoutEditing) {
                        // Nothing visible on the left edge: a 2 pt invisible column that catches
                        // "left" from the content's leftmost element and reopens the menu.
                        // Removed while the Live TV layout editor is open, so "left" moves the section.
                        Color.clear
                            .frame(width: 2)
                            .frame(maxHeight: .infinity)
                            // Not while a Live TV window on the right has focus: "left" there is
                            // handled by the screen itself and must not open the menu.
                            // Live TV windows hide the catcher; on every other screen it must stay
                            // reachable even if a Live TV flag was left set when leaving that screen.
                            .focusable(section != .live || (upcomingFocus == nil && !liveWindowFocused))
                            .focusEffectDisabled()
                            .focused($catcherFocused)
                    }

                    content
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .focusSection()
                        // Back/Menu on any screen brings the side menu back (instead of leaving the app).
                        // Pushed pages (movie, series) and players handle Back themselves first;
                        // with the menu already open, Back keeps its normal behaviour.
                        .onExitCommand(perform: (menuOpen || (section == .live && liveLayoutEditing)) ? nil : { openMenu() })
                }
                // Use the full width of the screen (tvOS keeps ~90 pt free on each side by default).
                .ignoresSafeArea(edges: [.horizontal, .bottom])
                .animation(.easeInOut(duration: 0.25), value: menuOpen)
                // Live TV handles "left" itself (channel list, Upcoming, preview windows).
                .modifier(LeftEdgeOpensMenu(isActive: !menuOpen && (section != .live || lineup.lineup.isEmpty),
                                            open: { openMenu() }))
                .onChange(of: section) { _, newSection in
                    // Live TV state never carries over to another screen.
                    if newSection != .live {
                        liveWindowFocused = false
                        liveLayoutEditing = false
                    }
                }
                .onChange(of: sidebarFocus) { _, newValue in
                    foldTask?.cancel()
                    if newValue != nil { return }
                    guard menuOpen else { return }
                    // Focus left the menu (it went into the content): fold it after a short
                    // delay so a transient nil between two menu rows does not fold it.
                    foldTask = Task { @MainActor in
                        try? await Task.sleep(nanoseconds: 200_000_000)
                        if Task.isCancelled { return }
                        if sidebarFocus == nil && !catcherFocused && menuOpen {
                            menuOpen = false
                        }
                    }
                }
                .onChange(of: catcherFocused) { _, focused in
                    if focused { openMenu() }
                }
                .onAppear {
                    guard !didInitialFocus else { return }
                    didInitialFocus = true
                    openMenu()
                }
            }
        }
        .task {
            await select(section: section)
        }
        // App-wide safety net: never leave the user with a screen that ignores the remote.
        .task { await focusWatchdog() }
        .fullScreenCover(item: $liveSession) { session in
            PlayerScreen(channels: session.channels, startIndex: session.startIndex,
                         handoff: session.handoff, presence: session.presence)
                .environment(epg)
                .environment(lineup)
                // Clear so the Live TV screen stays visible behind while the video zooms.
                .presentationBackground(.clear)
        }
        .fullScreenCover(isPresented: $showLineupChooser) {
            LiveCategorySettingsView()
                .environment(model)
                .environment(lineup)
        }
        .fullScreenCover(item: $linkPlayback) { item in
            OnDemandPlayerScreen(item)
                .environment(model)
                .environment(progress)
        }
        // A Top Shelf tile was clicked (also when it launched the app).
        .onChange(of: model.pendingLink) { _, link in
            if let link { openTopShelfLink(link) }
        }
        .task {
            if let link = model.pendingLink { openTopShelfLink(link) }
        }
    }

    // MARK: Top Shelf links

    /// Plays the channel or the half-watched movie/episode of a Top Shelf tile.
    private func openTopShelfLink(_ link: TopShelfLink) {
        model.pendingLink = nil
        // A player already open here is closed first (two full-screen covers cannot overlap).
        let wasPlaying = liveSession != nil || linkPlayback != nil
        liveSession = nil
        linkPlayback = nil
        let delay = wasPlaying ? 0.8 : 0.3
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
            switch link {
            case .channel(let id):
                let list: [Channel]
                if model.recents.contains(where: { $0.id == id }) {
                    list = model.recents
                } else if model.favorites.contains(where: { $0.id == id }) {
                    list = model.favorites
                } else {
                    model.log("Top Shelf: channel \(id) not found")
                    return
                }
                let index = list.firstIndex { $0.id == id } ?? 0
                liveSession = PlayingSession(channels: list, startIndex: index)
            case .resume(let key):
                guard let entry = progress.entry(for: key) else {
                    model.log("Top Shelf: \(key) not found")
                    return
                }
                linkPlayback = OnDemandPlayback.resuming(entry, model: model)
            case .info(let key):
                guard let entry = progress.entry(for: key) else {
                    model.log("Top Shelf: \(key) not found")
                    return
                }
                openInfoPage(entry)
            }
        }
    }

    /// "More Info" on a Top Shelf item: shows Movies or Series, then opens the page over it.
    private func openInfoPage(_ entry: PlaybackEntry) {
        let movie = entry.makeMovie()
        var series: SeriesItem?
        if movie == nil, let id = entry.seriesID {
            series = SeriesItem(id: id, name: entry.seriesName ?? entry.title, coverURL: entry.seriesCover,
                                plot: nil, categoryID: nil)
        }
        guard movie != nil || series != nil else { return }
        openMovie = nil
        openSeries = nil
        Task { await select(section: movie != nil ? .movies : .series) }
        // The screen must be there before a page can open over it.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
            openMovie = movie
            openSeries = series
        }
    }

    // MARK: Menu open / fold

    /// Shows the menu again and puts focus on the current section row.
    private func openMenu() {
        foldTask?.cancel()
        menuOpen = true
        let target = "section-\(section.rawValue)"
        // Two attempts: the rows may not be in the hierarchy yet on the first one.
        for delay in [0.05, 0.3] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                if menuOpen && sidebarFocus == nil { sidebarFocus = target }
            }
        }
    }

    // MARK: Focus watchdog

    /// Once a second (main actor): looks for states where the remote cannot do anything and recovers.
    /// Conservative: it only acts after two consecutive bad checks (about 2 s) and only where focus is
    /// observable here (the side menu and the Live TV screen). Home, Search, Settings, pushed detail
    /// pages and the layout editor manage focus on their own and are treated as fine.
    @MainActor
    private func focusWatchdog() async {
        var playerStrikes = 0
        var focusStrikes = 0
        var recoveries = 0
        while !Task.isCancelled {
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            if Task.isCancelled { return }

            // A Live TV player that is presented: it manages its own focus (PlayerScreen has its own
            // watchdog). Only step in when it is not really on screen, or its leave animation got stuck.
            if let session = liveSession {
                focusStrikes = 0
                recoveries = 0
                let presence = session.presence
                var stuck = false
                if presence.isOnScreen {
                    playerStrikes = 0
                } else {
                    playerStrikes += 1
                    if playerStrikes >= 2 { stuck = true }
                }
                if let since = presence.closingSince, Date().timeIntervalSince(since) > 3 { stuck = true }
                if stuck {
                    playerStrikes = 0
                    model.log("Focus watchdog: live player was not on screen or stuck closing, recovered")
                    if !DemoMode.isOn { ErrorReporter.autoReport(reason: "Focus watchdog: live player was not on screen or stuck closing, recovered", model: model) }
                    var t = Transaction()
                    t.disablesAnimations = true
                    withTransaction(t) { liveSession = nil }
                }
                continue
            }
            playerStrikes = 0

            // Other covers, the layout editor and pushed pages own the focus: nothing to check.
            guard !showLineupChooser, !liveLayoutEditing, openMovie == nil, openSeries == nil else {
                focusStrikes = 0
                continue
            }

            // Only the folded-menu Live TV screen is fully observable: its channel/upcoming focus states
            // and the menu's states are all known here.
            let observable = !menuOpen && section == .live && !lineup.lineup.isEmpty
            let anyFocus = sidebarFocus != nil || catcherFocused || liveFocus != nil || upcomingFocus != nil
                || liveWindowFocused
            if !observable || anyFocus {
                focusStrikes = 0
                recoveries = 0
                continue
            }

            focusStrikes += 1
            guard focusStrikes >= 2 else { continue }
            focusStrikes = 0
            recoveries += 1
            model.log("Focus watchdog: Live TV had no focus, recovered")
            if !DemoMode.isOn { ErrorReporter.autoReport(reason: "Focus watchdog: Live TV had no focus, recovered", model: model) }
            if recoveries == 1, let first = lineup.lineup.first {
                // First try the least intrusive fix: put focus back on a channel.
                liveFocus = first.id
            } else {
                // Still nothing: bring the side menu back, which always has focusable rows.
                openMenu()
            }
        }
    }

    // MARK: Sidebar

    private func sectionLabel(_ item: LibrarySection) -> some View {
        HStack(spacing: 12) {
            Image(systemName: item.icon)
                .frame(width: 26)
            Text(item.title)
        }
    }

    private var sidebar: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(LibrarySection.allCases) { item in
                    Button {
                        Task { await select(section: item) }
                    } label: {
                        sectionLabel(item)
                    }
                    .buttonStyle(SidebarButtonStyle(isSelected: section == item, compact: true))
                    .focused($sidebarFocus, equals: "section-\(item.rawValue)")
                    .accessibilityIdentifier("menu.\(item.rawValue)")
                }

                // Movies and Series: their options and categories come after the main items,
                // so Search and Settings stay one click away instead of below a long genre list.
                if section == .movies || section == .series {
                    Rectangle()
                        .fill(Color.white.opacity(0.15))
                        .frame(height: 1)
                        .padding(.vertical, 12)
                    browseSidebar
                }
            }
            .padding(.top, 40)
            .padding(.leading, 24)
            .padding(.trailing, 16)
            .padding(.bottom, 40)
        }
    }

    // MARK: Genre and year browsing (movies and series)

    private var currentFilter: BrowseFilter { browseFilter[section] ?? .recent }

    private var grouping: BrowseGrouping { BrowseGrouping(rawValue: groupingRaw) ?? .genre }
    private var sortMode: BrowseSort { BrowseSort(rawValue: sortRaw) ?? .recent }

    private var genreList: [String] {
        section == .movies ? catalog.movieIndex.genres : catalog.seriesIndex.genres
    }

    private var yearList: [Int] {
        section == .movies ? catalog.movieIndex.years : catalog.seriesIndex.years
    }

    /// The selection that is really shown (falls back when the grouping or the catalog changes).
    private var resolvedFilter: BrowseFilter {
        let stored = currentFilter
        if case .favorites = stored { return stored }
        if grouping.primaryIsGenre {
            if case .genre(let g) = stored, genreList.contains(g) { return stored }
            return .recent
        }
        if case .year(let y) = stored, yearList.contains(y) { return stored }
        if let first = yearList.first { return .year(first) }
        return .recent
    }

    private var isFavoritesFilter: Bool {
        if case .favorites = resolvedFilter { return true }
        return false
    }

    private var browseLoading: Bool {
        section == .movies ? catalog.isLoadingMovies : catalog.isLoadingSeries
    }

    private var browseLoaded: Bool {
        section == .movies ? catalog.moviesLoaded : catalog.seriesLoaded
    }

    private var browseError: String? {
        section == .movies ? catalog.moviesError : catalog.seriesError
    }

    private var progressText: String? {
        let enriching = section == .movies ? catalog.isEnrichingMovies : catalog.isEnrichingSeries
        guard enriching else { return nil }
        let done = section == .movies ? catalog.movieEnrichDone : catalog.seriesEnrichDone
        let total = section == .movies ? catalog.movieEnrichTotal : catalog.seriesEnrichTotal
        return tr("Finding genres… \(done.formatted()) of \(total.formatted())", "Recherche des genres… \(done.formatted()) sur \(total.formatted())")
    }

    private func toggleLabel(_ title: String, isOn: Bool) -> some View {
        HStack(spacing: 12) {
            Image(systemName: isOn ? "checkmark.circle.fill" : "circle")
                .frame(width: 26)
            Text(title)
        }
    }

    private func optionLabel(_ caption: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(caption)
                .font(.system(size: 17))
                .opacity(0.7)
            Text(value)
        }
    }

    private func groupHeader(_ title: String, top: CGFloat) -> some View {
        Text(title)
            .font(.system(size: 20, weight: .semibold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 22)
            .padding(.top, top)
            .padding(.bottom, 4)
    }

    @ViewBuilder
    private var browseSidebar: some View {
        Button {
            browseFilter[section] = .favorites
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "heart.fill")
                    .frame(width: 26)
                Text(tr("Favorites", "Favoris"))
            }
        }
        .buttonStyle(SidebarButtonStyle(isSelected: isFavoritesFilter, compact: true))
        .focused($sidebarFocus, equals: "fav")

        groupHeader(tr("ORGANISE", "ORGANISER"), top: 22)

        Button {
            groupingRaw = grouping.next.rawValue
        } label: {
            optionLabel(tr("Group by", "Grouper par"), grouping.title)
        }
        .buttonStyle(SidebarButtonStyle(isSelected: false, compact: true))
        .focused($sidebarFocus, equals: "group")

        Button {
            sortRaw = sortMode.next.rawValue
        } label: {
            optionLabel(tr("Sort", "Trier"), sortMode.title)
        }
        .buttonStyle(SidebarButtonStyle(isSelected: false, compact: true))
        .focused($sidebarFocus, equals: "sort")

        SidebarSearchField(text: $searchText, focus: $sidebarFocus, id: "search")

        if section == .movies {
            Button {
                hideWatched.toggle()
            } label: {
                toggleLabel(tr("Hide watched", "Masquer les films vus"), isOn: hideWatched)
            }
            .buttonStyle(SidebarButtonStyle(isSelected: hideWatched, compact: true))
            .focused($sidebarFocus, equals: "hideWatched")

            Button {
                minCritic = Self.nextMinCritic(after: minCritic)
            } label: {
                optionLabel(tr("Critic score", "Note des critiques"), minCritic == 0 ? tr("Any", "Toutes") : tr("\(minCritic)% or more", "\(minCritic) % ou plus"))
            }
            .buttonStyle(SidebarButtonStyle(isSelected: minCritic > 0, compact: true))
            .focused($sidebarFocus, equals: "critic")

            Button {
                hideNotInterested.toggle()
            } label: {
                toggleLabel(tr("Hide not interested", "Masquer « Pas intéressé »"), isOn: hideNotInterested)
            }
            .buttonStyle(SidebarButtonStyle(isSelected: hideNotInterested, compact: true))
            .focused($sidebarFocus, equals: "hideNotInterested")
        }

        if browseLoading && !browseLoaded {
            ProgressView().padding(20)
        }

        groupHeader(grouping.primaryIsGenre ? tr("GENRES", "GENRES") : tr("YEARS", "ANNÉES"), top: 22)

        if let progressText {
            Text(progressText)
                .font(.system(size: 17))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 22)
                .padding(.bottom, 8)
        }

        if grouping.primaryIsGenre {
            Button {
                browseFilter[section] = .recent
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: "clock")
                        .frame(width: 26)
                    Text(tr("Recently Added", "Ajouts récents"))
                }
            }
            .buttonStyle(SidebarButtonStyle(isSelected: resolvedFilter == .recent, compact: true))
            .focused($sidebarFocus, equals: "recent")

            ForEach(genreList, id: \.self) { genre in
                Button {
                    browseFilter[section] = .genre(genre)
                } label: {
                    Text(genre)
                }
                .buttonStyle(SidebarButtonStyle(isSelected: resolvedFilter == .genre(genre), compact: true))
                .focused($sidebarFocus, equals: "g-\(genre)")
            }
        } else {
            ForEach(yearList, id: \.self) { year in
                Button {
                    browseFilter[section] = .year(year)
                } label: {
                    Text(String(year))
                }
                .buttonStyle(SidebarButtonStyle(isSelected: resolvedFilter == .year(year), compact: true))
                .focused($sidebarFocus, equals: "y-\(year)")
            }
        }
    }

    /// Movies left out of the grid: watched and/or "not interested", per the sidebar toggles.
    private var hiddenMovies: Set<Int> {
        var set = Set<Int>()
        if hideWatched { set.formUnion(model.watchedMovieIDs) }
        if hideNotInterested { set.formUnion(model.notInterestedMovieIDs) }
        return set
    }

    private static func nextMinCritic(after value: Int) -> Int {
        switch value {
        case 0: return 50
        case 50: return 60
        case 60: return 70
        case 70: return 80
        case 80: return 90
        default: return 0
        }
    }

    /// Favorite movies as a browsable index (same sort, grouping, search as the catalogue).
    private var favoriteMovieIndex: CatalogIndex<VODItem> {
        CatalogIndex<VODItem>.build(from: model.favoriteMovies)
    }

    /// Favorite series: the catalogue's series whose id was marked as favorite.
    private var favoriteSeriesIndex: CatalogIndex<SeriesItem> {
        CatalogIndex<SeriesItem>.build(from: catalog.seriesIndex.all.filter { model.favoriteSeriesIDs.contains($0.id) })
    }

    private var browseKeyBase: BrowseKey {
        let isMovies = section == .movies
        var version = isMovies ? catalog.movieIndexVersion : catalog.seriesIndexVersion
        if isFavoritesFilter {
            // Changes whenever a favorite is added or removed, so the list recomputes.
            if isMovies {
                version = (model.favoriteMovies.map { $0.id } + [version]).hashValue
            } else {
                version = (model.favoriteSeriesIDs.sorted() + [version]).hashValue
            }
        }
        // Read on every pass so badges refresh when scores arrive. The list itself is only
        // recomputed for new scores when they can change what is shown or its order.
        let scoresVersion = isMovies ? ReviewStore.shared.version : 0
        let scoresMatter = minCritic > 0 || sortMode == .critic
        return BrowseKey(filter: resolvedFilter,
                         grouping: grouping,
                         sort: sortMode,
                         search: searchText,
                         hiddenCount: isMovies ? hiddenMovies.hashValue : 0,
                         minScore: isMovies ? minCritic : 0,
                         scoresVersion: scoresMatter ? scoresVersion : 0,
                         version: version)
    }

    private var browseEmptyText: String {
        if isFavoritesFilter {
            return section == .movies
                ? tr("No favorites yet.\nOpen a movie and choose Add to Favourites.",
                     "Aucun favori pour l’instant.\nOuvrez un film et choisissez Ajouter aux favoris.")
                : tr("No favorites yet.\nOpen a series and choose Add to Favourites.",
                     "Aucun favori pour l’instant.\nOuvrez une série et choisissez Ajouter aux favoris.")
        }
        if section == .movies && minCritic > 0 { return criticStatusText }
        return tr("Nothing here yet.", "Rien ici pour l’instant.")
    }

    @ViewBuilder
    private var browseContent: some View {
        if let message = browseError,
           (section == .movies ? catalog.movieIndex.all.isEmpty : catalog.seriesIndex.all.isEmpty) {
            ErrorStateView(message: message) {
                Task { await reload() }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if browseLoading && !browseLoaded {
            VStack(alignment: .leading, spacing: 0) {
                SectionHeader(title: headerTitle)
                    .padding(.horizontal, 50)
                ProgressView(tr("Loading…", "Chargement…"))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        } else if section == .movies {
            BrowseContentView(title: headerTitle,
                              index: isFavoritesFilter ? favoriteMovieIndex : catalog.movieIndex,
                              key: browseKeyBase,
                              hidden: hiddenMovies,
                              scores: ReviewStore.shared.criticByMovie,
                              emptyText: browseEmptyText,
                              isWatched: { (movie: VODItem) -> Bool in model.isWatched(movie) },
                              onSelect: { (movie: VODItem) -> Void in openMovie = movie })
        } else {
            BrowseContentView(title: headerTitle,
                              index: isFavoritesFilter ? favoriteSeriesIndex : catalog.seriesIndex,
                              key: browseKeyBase,
                              hidden: Set<Int>(),
                              emptyText: browseEmptyText,
                              isWatched: { (_: SeriesItem) -> Bool in false },
                              onSelect: { (series: SeriesItem) -> Void in openSeries = series })
        }
    }

    private var filterTitle: String {
        switch resolvedFilter {
        case .recent: return tr("Recently Added", "Ajouts récents")
        case .favorites: return tr("Favorites", "Favoris")
        case .genre(let g): return g
        case .year(let y): return String(y)
        }
    }

    private var headerTitle: String {
        if section == .movies || section == .series { return filterTitle }
        return section.title
    }

    private var isBrowseSection: Bool { section == .movies || section == .series }

    // MARK: Content

    @ViewBuilder
    private var content: some View {
        switch section {
        case .home:
            HomeView()
        case .search:
            SearchView()
        case .settings:
            SettingsView()
                // A single column of rows: "left" always goes back to the menu.
                .onMoveCommand { direction in
                    if direction == .left, !menuOpen, !LeftEdgeOpensMenu.isCovered { openMenu() }
                }
        case .movies, .series:
            // Detail pages push on the shell's stack, which hides the menu.
            browseContent
                .navigationDestination(item: $openSeries) { series in
                    SeriesDetailView(series: series)
                }
                .navigationDestination(item: $openMovie) { movie in
                    MovieDetailView(movie: movie)
                }
        case .live:
            liveContent
        }
    }

    @ViewBuilder
    private var liveContent: some View {
        let list = lineup.lineup
        if !list.isEmpty {
            LiveTVScreen(channels: list, focus: $liveFocus, upcomingFocus: $upcomingFocus,
                         isPlayerOpen: liveSession != nil,
                         onLeft: { openMenu() },
                         onEditingChange: { liveLayoutEditing = $0 },
                         onWindowFocusChange: { liveWindowFocused = $0 }) { index, handoff in
                if let handoff {
                    handoff.close = { [weak handoff] in
                        // Only close the session this handoff belongs to (never a player opened since).
                        guard let handoff, liveSession?.handoff === handoff else { return }
                        var t = Transaction()
                        t.disablesAnimations = true
                        withTransaction(t) { liveSession = nil }
                    }
                    // Zoom from the preview: no system slide-up, the player animates the video itself.
                    var transaction = Transaction()
                    transaction.disablesAnimations = true
                    withTransaction(transaction) {
                        liveSession = PlayingSession(channels: list, startIndex: index, handoff: handoff)
                    }
                } else {
                    liveSession = PlayingSession(channels: list, startIndex: index)
                }
            }
        } else {
            liveEmptyContent
        }
    }

    /// Live TV with nothing to show: still loading, an error, or an empty personal lineup.
    @ViewBuilder
    private var liveEmptyContent: some View {
        if lineup.isLoading && lineup.allChannels.isEmpty {
            ProgressView(tr("Loading…", "Chargement…"))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let message = lineup.errorText, lineup.allChannels.isEmpty {
            ErrorStateView(message: message) {
                Task { await reload() }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            VStack(spacing: 30) {
                Text(tr("Your channel list is empty.", "Votre liste de chaînes est vide."))
                    .font(.title2)
                    .foregroundStyle(.secondary)
                Button {
                    showLineupChooser = true
                } label: {
                    Label(tr("Choose my channels", "Choisir mes chaînes"), systemImage: "list.bullet")
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    /// Shown when the critic filter leaves nothing: explains that scores are still being collected.
    private var criticStatusText: String {
        let reviews = ReviewStore.shared
        _ = reviews.version
        let scored = reviews.scoredMovieCount
        var lines = [tr("No movie with a critic score of \(minCritic)% or more yet.",
                        "Aucun film avec une note des critiques de \(minCritic) % ou plus pour l’instant.")]
        lines.append(tr("Scores found so far: \(scored) movies.", "Notes trouvées jusqu’ici : \(scored) films."))
        if catalog.tmdbLookupTotal > 0 && catalog.tmdbLookupDone < catalog.tmdbLookupTotal {
            lines.append(tr("Matching movies with TMDb: \(catalog.tmdbLookupDone) of \(catalog.tmdbLookupTotal)…",
                            "Recherche des films sur TMDb : \(catalog.tmdbLookupDone) sur \(catalog.tmdbLookupTotal)…"))
        } else if !TMDBService.hasKey {
            lines.append(tr("Tip: add a TMDb key in Settings so scores load much faster.",
                            "Astuce : ajoutez une clé TMDb dans Réglages pour charger les notes beaucoup plus vite."))
        }
        if reviews.pendingCount > 0 {
            lines.append(tr("Waiting for scores: \(reviews.pendingCount) movies.",
                            "Notes en attente : \(reviews.pendingCount) films."))
        }
        return lines.joined(separator: "\n")
    }

    // MARK: Loading

    private func select(section newSection: LibrarySection) async {
        section = newSection
        errorMessage = nil
        switch newSection {
        case .home, .search, .settings:
            return
        case .movies, .series:
            if browseFilter[newSection] == nil { browseFilter[newSection] = .recent }
            await loadCatalog(for: newSection)
        case .live:
            // Re-sort with the latest watch times, then make sure the channels are loaded.
            lineup.refreshOrder()
            await loadLineup()
        }
    }

    private func loadCatalog(for target: LibrarySection, force: Bool = false) async {
        guard let client = model.client else { return }
        if target == .movies {
            await catalog.loadMovies(client: client, force: force)
            if let message = catalog.moviesError { model.log("Movies error: \(message)") }
        } else if target == .series {
            await catalog.loadSeries(client: client, force: force)
            if let message = catalog.seriesError { model.log("Series error: \(message)") }
        }
    }

    private func loadLineup(force: Bool = false) async {
        guard let client = model.client else { return }
        await lineup.load(client: client, hiddenCategoryIDs: model.hiddenLiveCategoryIDs, force: force)
        if let message = lineup.errorText { model.log("Live TV error: \(message)") }
    }

    private func reload() async {
        if isBrowseSection {
            await loadCatalog(for: section, force: true)
            return
        }
        if section == .live {
            await loadLineup(force: true)
        }
    }
}

// MARK: - Poster tile

/// Portrait poster tile for movies and series, like the Apple TV app.
struct PosterCard: View {
    let title: String
    let imageURL: URL?
    var isWatched: Bool = false
    var criticScore: Int? = nil          // 0–100, shown as ★ 0–10
    let action: () -> Void

    /// Read directly: an observer in each of the hundreds of cards slows scrolling down, and the setting
    /// only changes on the Settings page.
    private var showScores: Bool {
        UserDefaults.standard.object(forKey: "ui.posterScores") as? Bool ?? true
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Button(action: action) {
                Color.clear
                    .aspectRatio(2.0 / 3.0, contentMode: .fit)
                    .overlay {
                        ZStack {
                            Color(white: 0.12)
                            CachedAsyncImage(url: imageURL, maxWidth: PosterPrefetcher.posterWidth, animatedLoading: false) { image in
                                image.resizable().scaledToFill()
                            } placeholder: {
                                VStack(spacing: 14) {
                                    Image(systemName: "film")
                                        .font(.system(size: 44))
                                    Text(title)
                                        .font(.system(size: 22, weight: .semibold))
                                        .multilineTextAlignment(.center)
                                        .lineLimit(4)
                                }
                                .foregroundStyle(.white.opacity(0.6))
                                .padding(16)
                            }
                        }
                    }
                    .overlay(alignment: .topLeading) {
                        if showScores, let criticScore {
                            HStack(spacing: 5) {
                                Image(systemName: "star.fill")
                                    .foregroundStyle(.yellow)
                                Text(String(format: "%.1f", Double(criticScore) / 10))
                                    .foregroundStyle(.white)
                            }
                            .font(.system(size: 20, weight: .bold))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(Capsule().fill(.black.opacity(0.72)))
                            .padding(10)
                        }
                    }
                    .overlay(alignment: .topTrailing) {
                        if isWatched {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.system(size: 34))
                                .foregroundStyle(.white, .black.opacity(0.6))
                                .padding(12)
                        }
                    }
                    .clipped()
            }
            .buttonStyle(.card)

            Text(title)
                .font(.system(size: 22))
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
    }
}

/// Search box sized like the other sidebar rows (the system field is much taller on tvOS),
/// with an X button on the right to clear the text.
struct SidebarSearchField: View {
    @Binding var text: String
    /// The menu's shared focus state: the field and its X button register there so the menu
    /// knows that focus is still inside it.
    let focus: FocusState<String?>.Binding
    let id: String

    private var isFocused: Bool { focus.wrappedValue == id }

    var body: some View {
        HStack(spacing: 8) {
            HStack(spacing: 12) {
                Image(systemName: "magnifyingglass")
                    .frame(width: 26)
                TextField(tr("Search", "Rechercher"), text: $text)
                    .textFieldStyle(.plain)
                    .autocorrectionDisabled()
                    .focused(focus, equals: id)
            }
            .font(.system(size: 22))
            .lineLimit(1)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .foregroundStyle(isFocused ? Color.black : Color.white.opacity(text.isEmpty ? 0.75 : 1))
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(isFocused ? Color.white : (text.isEmpty ? Color.clear : Color.white.opacity(0.14)))
            )
            .scaleEffect(isFocused ? 1.03 : 1)
            .animation(.easeOut(duration: 0.15), value: isFocused)

            if !text.isEmpty {
                Button {
                    text = ""
                } label: {
                    Image(systemName: "xmark")
                }
                .buttonStyle(ClearButtonStyle())
                .focused(focus, equals: id + "-clear")
                .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.15), value: text.isEmpty)
    }
}

/// Small round button (the X next to the search box).
private struct ClearButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        ClearButtonBody(configuration: configuration)
    }
}

private struct ClearButtonBody: View {
    let configuration: ButtonStyleConfiguration
    @Environment(\.isFocused) private var isFocused

    var body: some View {
        configuration.label
            .font(.system(size: 20, weight: .semibold))
            .foregroundStyle(isFocused ? Color.black : Color.white.opacity(0.8))
            .frame(width: 44, height: 44)
            .background(Circle().fill(isFocused ? Color.white : Color.white.opacity(0.14)))
            .scaleEffect(isFocused ? 1.1 : 1)
            .animation(.easeOut(duration: 0.15), value: isFocused)
    }
}

// MARK: - Left arrow opens the side menu

/// Opens the side menu when "left" has nowhere to go (focus is already on the leftmost item).
/// Backs up the invisible strip at the left edge, which the focus engine does not always reach.
private struct LeftEdgeOpensMenu: ViewModifier {
    let isActive: Bool
    let open: () -> Void
    /// False while a detail page is pushed over the main screen.
    @State private var isOnScreen = true

    func body(content: Content) -> some View {
        content
            .onAppear { isOnScreen = true }
            .onDisappear { isOnScreen = false }
            .onReceive(NotificationCenter.default.publisher(for: UIFocusSystem.movementDidFailNotification)) { note in
                guard isActive, isOnScreen, !Self.isCovered else { return }
                let values = note.userInfo.map { Array($0.values) } ?? []
                guard let context = values.compactMap({ $0 as? UIFocusUpdateContext }).first,
                      context.focusHeading.contains(.left) else { return }
                open()
            }
    }

    /// True while a player, dialog, context menu or keyboard is shown over the app.
    @MainActor
    static var isCovered: Bool {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap { $0.windows }
            .contains { $0.rootViewController?.presentedViewController != nil }
    }
}
