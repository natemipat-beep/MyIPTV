import SwiftUI

/// Top-level sections in the Library sidebar.
enum LibrarySection: String, CaseIterable, Identifiable {
    case favorites, live, movies, series

    var id: String { rawValue }

    var title: String {
        switch self {
        case .favorites: return tr("Favorites", "Favoris")
        case .live: return tr("Live TV", "Télé en direct")
        case .movies: return tr("Movies", "Films")
        case .series: return tr("Series", "Séries")
        }
    }

    var icon: String {
        switch self {
        case .favorites: return "star.fill"
        case .live: return "tv"
        case .movies: return "film"
        case .series: return "rectangle.stack"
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

/// Which slice of movies or series is shown.
enum BrowseFilter: Hashable {
    case recent
    case genre(String)
    case year(Int)
}

/// Apple TV–style Library: sections and categories on the left, a grid of tiles on the right.
struct LibraryView: View {
    @AppStorage(PosterLayout.storageKey) private var postersPerRow = PosterLayout.defaultCount
    @Environment(AppModel.self) private var model
    @Environment(CatalogStore.self) private var catalog
    @Environment(EPGStore.self) private var epg

    @State private var section: LibrarySection = .live
    @State private var categories: [LibrarySection: [LiveCategory]] = [:]
    @State private var selectedCategory: [LibrarySection: LiveCategory] = [:]

    @State private var channels: [String: [Channel]] = [:]
    @State private var browseFilter: [LibrarySection: BrowseFilter] = [:]

    @State private var isLoading = false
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
    /// The thin strip shown instead of the sidebar while a channel has focus (Live TV layout).
    @FocusState private var stripFocused: Bool
    /// Focused row of the Live TV "Upcoming" list (the sidebar stays folded while it has focus).
    @FocusState private var upcomingFocus: Int?
    /// Sidebar rows that can receive focus programmatically ("section-live", "category-<id>").
    @FocusState private var sidebarFocus: String?
    /// Set when the strip is reached; cleared when a channel gets focus again.
    @State private var sidebarRequested = false

    var body: some View {
        NavigationStack {
            ZStack {
                AppBackground()

                HStack(alignment: .top, spacing: 0) {
                    // Focus sections: pressing right from any sidebar row lands in the content,
                    // even when no poster is exactly level with that row (and left returns to the sidebar).
                    // In the Live TV layout the sidebar shrinks to a thin strip while a channel has focus.
                    // It stays in the hierarchy (nearly transparent) so pressing left can still reach it.
                    // In the Live TV layout the sidebar is replaced by a thin strip while a channel has focus.
                    // Pressing left lands on the strip, which brings the full sidebar back with the
                    // current category focused, so categories can be browsed with up/down.
                    if sidebarCollapsed {
                        Color(white: 0.06)
                            .frame(width: 24)
                            .overlay(alignment: .top) {
                                Capsule()
                                    .fill(LiveStyle.accent)
                                    .frame(width: 5, height: 90)
                                    .padding(.top, 140)
                            }
                            .ignoresSafeArea()
                            .focusable()
                            .focused($stripFocused)
                            .focusSection()
                            .transition(.move(edge: .leading))
                    } else {
                        sidebar
                            .frame(width: 360)
                            // The panel colour also fills the strip behind the tab bar, so there's no empty band above "Library".
                            .background(Color(white: 0.06).ignoresSafeArea())
                            .focusSection()
                            .transition(.move(edge: .leading))
                    }

                    content
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .focusSection()
                }
                // Use the full width of the screen (tvOS keeps ~90 pt free on each side by default).
                .ignoresSafeArea(edges: [.horizontal, .bottom])
                .animation(.easeInOut(duration: 0.25), value: sidebarCollapsed)
                .onChange(of: stripFocused) { _, focused in
                    if focused { openSidebarFromChannels() }
                }
                .onChange(of: liveFocus) { _, newValue in
                    if newValue != nil { sidebarRequested = false }
                }
                .onChange(of: upcomingFocus) { _, newValue in
                    if newValue != nil { sidebarRequested = false }
                }
            }
            .navigationDestination(item: $openSeries) { series in
                SeriesDetailView(series: series)
            }
            .navigationDestination(item: $openMovie) { movie in
                MovieDetailView(movie: movie)
            }
        }
        .task {
            await select(section: section)
        }
        .fullScreenCover(item: $liveSession) { session in
            PlayerScreen(channels: session.channels, startIndex: session.startIndex)
                .environment(epg)
        }
    }

    // MARK: Sidebar

    private var sidebar: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 6) {
                Text(tr("Library", "Bibliothèque"))
                    .font(.system(size: 34, weight: .bold))
                    .padding(.horizontal, 20)
                    .padding(.bottom, 10)

                ForEach(LibrarySection.allCases) { item in
                    Button {
                        Task { await select(section: item) }
                    } label: {
                        HStack(spacing: 16) {
                            Image(systemName: item.icon)
                                .frame(width: 30)
                            Text(item.title)
                        }
                    }
                    .buttonStyle(SidebarButtonStyle(isSelected: section == item))
                    .focused($sidebarFocus, equals: "section-\(item.rawValue)")
                }

                if section == .movies || section == .series {
                    browseSidebar
                } else if section == .live {
                    Text(tr("CATEGORIES", "CATÉGORIES"))
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 28)
                        .padding(.top, 30)
                        .padding(.bottom, 8)

                    if isLoading && (categories[section] ?? []).isEmpty {
                        ProgressView().padding(28)
                    }

                    ForEach(visibleCategories) { category in
                        Button {
                            Task { await select(category: category) }
                        } label: {
                            Text(category.name)
                        }
                        .buttonStyle(SidebarButtonStyle(isSelected: selectedCategory[section] == category))
                        .focused($sidebarFocus, equals: "category-\(category.id)")
                    }
                }
            }
            .padding(.leading, 36)
            .padding(.trailing, 20)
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
        if grouping.primaryIsGenre {
            if case .genre(let g) = stored, genreList.contains(g) { return stored }
            return .recent
        }
        if case .year(let y) = stored, yearList.contains(y) { return stored }
        if let first = yearList.first { return .year(first) }
        return .recent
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
        HStack(spacing: 16) {
            Image(systemName: isOn ? "checkmark.circle.fill" : "circle")
                .frame(width: 30)
            Text(title)
        }
    }

    private func optionLabel(_ caption: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(caption)
                .font(.system(size: 20))
                .opacity(0.7)
            Text(value)
        }
    }

    @ViewBuilder
    private var browseSidebar: some View {
        Text(tr("ORGANISE", "ORGANISER"))
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 28)
            .padding(.top, 30)
            .padding(.bottom, 8)

        Button {
            groupingRaw = grouping.next.rawValue
        } label: {
            optionLabel(tr("Group by", "Grouper par"), grouping.title)
        }
        .buttonStyle(SidebarButtonStyle(isSelected: false))

        Button {
            sortRaw = sortMode.next.rawValue
        } label: {
            optionLabel(tr("Sort", "Trier"), sortMode.title)
        }
        .buttonStyle(SidebarButtonStyle(isSelected: false))

        SidebarSearchField(text: $searchText)

        if section == .movies {
            Button {
                hideWatched.toggle()
            } label: {
                toggleLabel(tr("Hide watched", "Masquer les films vus"), isOn: hideWatched)
            }
            .buttonStyle(SidebarButtonStyle(isSelected: hideWatched))
        }

        if section == .movies {
            Button {
                minCritic = Self.nextMinCritic(after: minCritic)
            } label: {
                optionLabel(tr("Critic score", "Note des critiques"), minCritic == 0 ? tr("Any", "Toutes") : tr("\(minCritic)% or more", "\(minCritic) % ou plus"))
            }
            .buttonStyle(SidebarButtonStyle(isSelected: minCritic > 0))

            Button {
                hideNotInterested.toggle()
            } label: {
                toggleLabel(tr("Hide not interested", "Masquer « Pas intéressé »"), isOn: hideNotInterested)
            }
            .buttonStyle(SidebarButtonStyle(isSelected: hideNotInterested))
        }

        if browseLoading && !browseLoaded {
            ProgressView().padding(28)
        }

        Text(grouping.primaryIsGenre ? tr("GENRES", "GENRES") : tr("YEARS", "ANNÉES"))
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 28)
            .padding(.top, 30)
            .padding(.bottom, 4)

        if let progressText {
            Text(progressText)
                .font(.system(size: 20))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 28)
                .padding(.bottom, 8)
        }

        if grouping.primaryIsGenre {
            Button {
                browseFilter[section] = .recent
            } label: {
                HStack(spacing: 16) {
                    Image(systemName: "clock")
                        .frame(width: 30)
                    Text(tr("Recently Added", "Ajouts récents"))
                }
            }
            .buttonStyle(SidebarButtonStyle(isSelected: resolvedFilter == .recent))

            ForEach(genreList, id: \.self) { genre in
                Button {
                    browseFilter[section] = .genre(genre)
                } label: {
                    Text(genre)
                }
                .buttonStyle(SidebarButtonStyle(isSelected: resolvedFilter == .genre(genre)))
            }
        } else {
            ForEach(yearList, id: \.self) { year in
                Button {
                    browseFilter[section] = .year(year)
                } label: {
                    Text(String(year))
                }
                .buttonStyle(SidebarButtonStyle(isSelected: resolvedFilter == .year(year)))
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

    private var browseKeyBase: BrowseKey {
        let isMovies = section == .movies
        return BrowseKey(filter: resolvedFilter,
                         grouping: grouping,
                         sort: sortMode,
                         search: searchText,
                         hiddenCount: isMovies ? hiddenMovies.hashValue : 0,
                         minScore: isMovies ? minCritic : 0,
                         scoresVersion: isMovies ? ReviewStore.shared.version : 0,
                         version: isMovies ? catalog.movieIndexVersion : catalog.seriesIndexVersion)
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
                              index: catalog.movieIndex,
                              key: browseKeyBase,
                              hidden: hiddenMovies,
                              scores: ReviewStore.shared.criticByMovie,
                              emptyText: minCritic > 0 ? criticStatusText : tr("Nothing here yet.", "Rien ici pour l’instant."),
                              isWatched: { (movie: VODItem) -> Bool in model.isWatched(movie) },
                              onSelect: { (movie: VODItem) -> Void in openMovie = movie })
        } else {
            BrowseContentView(title: headerTitle,
                              index: catalog.seriesIndex,
                              key: browseKeyBase,
                              hidden: Set<Int>(),
                              emptyText: tr("Nothing here yet.", "Rien ici pour l’instant."),
                              isWatched: { (_: SeriesItem) -> Bool in false },
                              onSelect: { (series: SeriesItem) -> Void in openSeries = series })
        }
    }

    private var filterTitle: String {
        switch resolvedFilter {
        case .recent: return tr("Recently Added", "Ajouts récents")
        case .genre(let g): return g
        case .year(let y): return String(y)
        }
    }

    // MARK: Grid

    private var headerTitle: String {
        if section == .favorites { return tr("Favorites", "Favoris") }
        if section == .movies || section == .series { return filterTitle }
        return selectedCategory[section]?.name ?? section.title
    }

    private var itemCount: Int {
        switch section {
        case .favorites: return model.favorites.count + model.favoriteMovies.count
        case .live: return currentChannels.count
        case .movies, .series: return 0
        }
    }

    private var currentKey: String? { selectedCategory[section]?.id }
    private var currentChannels: [Channel] { currentKey.flatMap { channels[$0] } ?? [] }

    private var isBrowseSection: Bool { section == .movies || section == .series }
    private var showsLoading: Bool { isBrowseSection ? (browseLoading && !browseLoaded) : isLoading }
    private var shownError: String? { isBrowseSection ? browseError : errorMessage }

    /// Live TV (and Favorites with only channels) use the preview + channel list layout.
    private var usesLiveLayout: Bool {
        switch section {
        case .live: return !currentChannels.isEmpty
        case .favorites: return !model.favorites.isEmpty && model.favoriteMovies.isEmpty
        case .movies, .series: return false
        }
    }

    /// Shows the side menu again and puts focus on the current category (or the section row).
    private func openSidebarFromChannels() {
        sidebarRequested = true
        let target: String
        if section == .live, let category = selectedCategory[section] {
            target = "category-\(category.id)"
        } else {
            target = "section-\(section.rawValue)"
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { sidebarFocus = target }
    }

    private var sidebarCollapsed: Bool {
        usesLiveLayout && (liveFocus != nil || upcomingFocus != nil || stripFocused) && !sidebarRequested
    }

    @ViewBuilder
    private var content: some View {
        if isBrowseSection {
            browseContent
        } else if usesLiveLayout {
            let list = section == .favorites ? model.favorites : currentChannels
            LiveTVScreen(channels: list, focus: $liveFocus, upcomingFocus: $upcomingFocus,
                         isPlayerOpen: liveSession != nil,
                         onLeft: { openSidebarFromChannels() }) { index in
                liveSession = PlayingSession(channels: list, startIndex: index)
            }
        } else {
            nonBrowseContent
        }
    }

    private var nonBrowseContent: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 20) {
                SectionHeader(title: headerTitle)
                if itemCount > 0 {
                    Text("\(itemCount)")
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
            .padding(.horizontal, 50)

            if let errorMessage = shownError, itemCount == 0 {
                ErrorStateView(message: errorMessage) {
                    Task { await reload() }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if showsLoading && itemCount == 0 {
                ProgressView(tr("Loading…", "Chargement…"))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if itemCount == 0 {
                Text(emptyText)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    grid
                        .padding(.horizontal, 50)
                        .padding(.top, 20)
                        .padding(.bottom, 40)
                }
            }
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

    private var emptyText: String {
        switch section {
        case .favorites: return tr("No favorites yet.\nIn Live TV, press and hold a channel to add it.\nOpen a movie and choose Add to Favourites.", "Aucun favori pour l’instant.\nDans Télé en direct, maintenez une chaîne enfoncée pour l’ajouter.\nOuvrez un film et choisissez Ajouter aux favoris.")
        case .movies, .series: return tr("Nothing here yet.", "Rien ici pour l’instant.")
        case .live: return selectedCategory[section] == nil ? tr("Pick a category on the left.", "Choisissez une catégorie à gauche.") : tr("Nothing in this category.", "Rien dans cette catégorie.")
        }
    }

    @ViewBuilder
    private var grid: some View {
        switch section {
        case .favorites:
            VStack(alignment: .leading, spacing: 40) {
                if !model.favorites.isEmpty {
                    Text(tr("Channels", "Chaînes"))
                        .font(.system(size: 30, weight: .semibold))
                        .foregroundStyle(.secondary)
                    channelGrid(model.favorites)
                }
                if !model.favoriteMovies.isEmpty {
                    Text(tr("Movies", "Films"))
                        .font(.system(size: 30, weight: .semibold))
                        .foregroundStyle(.secondary)
                    movieGrid(model.favoriteMovies)
                }
            }
        case .live:
            channelGrid(currentChannels)
        case .movies, .series:
            EmptyView()
        }
    }

    private func channelGrid(_ list: [Channel]) -> some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 300, maximum: 360), spacing: 48)], spacing: 56) {
            ForEach(Array(list.enumerated()), id: \.element.id) { index, channel in
                ChannelCard(channel: channel) {
                    liveSession = PlayingSession(channels: list, startIndex: index)
                }
            }
        }
    }

    private func movieGrid(_ list: [VODItem]) -> some View {
        LazyVGrid(columns: posterColumns, spacing: 50) {
            ForEach(list) { movie in
                PosterCard(title: movie.displayName,
                           imageURL: movie.posterURLValue,
                           isWatched: model.isWatched(movie),
                           criticScore: ReviewStore.shared.criticByMovie[movie.id]) {
                    openMovie = movie
                }
            }
        }
    }

    private var posterColumns: [GridItem] { PosterLayout.columns(postersPerRow) }

    // MARK: Loading

    /// Live TV categories shown in the side menu (without the ones hidden in Settings).
    private var visibleCategories: [LiveCategory] {
        (categories[section] ?? []).filter { !model.isHidden(category: $0.id) }
    }

    private func select(section newSection: LibrarySection) async {
        section = newSection
        errorMessage = nil
        switch newSection {
        case .favorites:
            return
        case .movies, .series:
            if browseFilter[newSection] == nil { browseFilter[newSection] = .recent }
            await loadCatalog(for: newSection)
        case .live:
            if categories[newSection] == nil {
                await loadCategories(for: newSection)
            }
            // Open the first category automatically, like the Apple TV app.
            // (Skips categories hidden in Settings; also moves away if the open one was just hidden.)
            let visible = (categories[newSection] ?? []).filter { !model.isHidden(category: $0.id) }
            if let current = selectedCategory[newSection], model.isHidden(category: current.id) {
                selectedCategory[newSection] = nil
            }
            if selectedCategory[newSection] == nil, let first = visible.first {
                await select(category: first)
            }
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

    private func select(category: LiveCategory) async {
        selectedCategory[section] = category
        errorMessage = nil
        await loadItems(for: section, category: category)
    }

    private func reload() async {
        if isBrowseSection {
            await loadCatalog(for: section, force: true)
            return
        }
        if categories[section] == nil {
            await loadCategories(for: section)
        }
        if let category = selectedCategory[section] {
            await loadItems(for: section, category: category, force: true)
        }
    }

    private func loadCategories(for target: LibrarySection) async {
        guard let client = model.client else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            if target == .live { categories[target] = try await client.liveCategories() }
        } catch {
            errorMessage = error.localizedDescription
            model.log("\(target.title) categories error: \(error.localizedDescription)")
        }
    }

    private func loadItems(for target: LibrarySection, category: LiveCategory, force: Bool = false) async {
        guard target == .live, let client = model.client else { return }
        let key = category.id
        if !force && channels[key] != nil { return }
        isLoading = true
        defer { isLoading = false }
        do {
            channels[key] = try await client.liveStreams(categoryID: key)
        } catch {
            errorMessage = error.localizedDescription
            model.log("\(target.title) error (\(category.name)): \(error.localizedDescription)")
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

    @AppStorage("ui.posterScores") private var showScores = true

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Button(action: action) {
                Color.clear
                    .aspectRatio(2.0 / 3.0, contentMode: .fit)
                    .overlay {
                        ZStack {
                            LinearGradient(colors: [Theme.cardTop, Theme.cardBottom],
                                           startPoint: .top, endPoint: .bottom)
                            CachedAsyncImage(url: imageURL, maxWidth: 500) { image in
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
    @FocusState private var isFocused: Bool

    var body: some View {
        HStack(spacing: 10) {
            HStack(spacing: 16) {
                Image(systemName: "magnifyingglass")
                    .frame(width: 30)
                TextField(tr("Search", "Rechercher"), text: $text)
                    .textFieldStyle(.plain)
                    .autocorrectionDisabled()
                    .focused($isFocused)
            }
            .font(.system(size: 25))
            .lineLimit(1)
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .foregroundStyle(isFocused ? Color.black : Color.white.opacity(text.isEmpty ? 0.75 : 1))
            .background(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(isFocused ? Color.white : (text.isEmpty ? Color.clear : Color.white.opacity(0.14)))
            )
            .scaleEffect(isFocused ? 1.04 : 1)
            .animation(.easeOut(duration: 0.15), value: isFocused)

            if !text.isEmpty {
                Button {
                    text = ""
                } label: {
                    Image(systemName: "xmark")
                }
                .buttonStyle(ClearButtonStyle())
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
            .font(.system(size: 22, weight: .semibold))
            .foregroundStyle(isFocused ? Color.black : Color.white.opacity(0.8))
            .frame(width: 52, height: 52)
            .background(Circle().fill(isFocused ? Color.white : Color.white.opacity(0.14)))
            .scaleEffect(isFocused ? 1.1 : 1)
            .animation(.easeOut(duration: 0.15), value: isFocused)
    }
}
