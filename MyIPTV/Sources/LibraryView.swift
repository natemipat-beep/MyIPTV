import SwiftUI

/// Top-level sections in the Library sidebar.
enum LibrarySection: String, CaseIterable, Identifiable {
    case favorites, live, movies, series

    var id: String { rawValue }

    var title: String {
        switch self {
        case .favorites: return "Favorites"
        case .live: return "Live TV"
        case .movies: return "Movies"
        case .series: return "Series"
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
}

/// Which slice of movies or series is shown.
enum BrowseFilter: Hashable {
    case recent
    case genre(String)
    case year(Int)
}

/// Apple TV–style Library: sections and categories on the left, a grid of tiles on the right.
struct LibraryView: View {
    @Environment(AppModel.self) private var model
    @Environment(CatalogStore.self) private var catalog

    @State private var section: LibrarySection = .live
    @State private var categories: [LibrarySection: [LiveCategory]] = [:]
    @State private var selectedCategory: [LibrarySection: LiveCategory] = [:]

    @State private var channels: [String: [Channel]] = [:]
    @State private var browseFilter: [LibrarySection: BrowseFilter] = [:]

    @State private var isLoading = false
    @State private var errorMessage: String?

    @State private var liveSession: PlayingSession?
    @State private var openMovie: VODItem?
    @State private var openSeries: SeriesItem?

    var body: some View {
        NavigationStack {
            ZStack {
                AppBackground()

                HStack(alignment: .top, spacing: 0) {
                    sidebar
                        .frame(width: 460)
                        .background(Color(white: 0.06))

                    content
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .ignoresSafeArea(edges: .bottom)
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
        }
    }

    // MARK: Sidebar

    private var sidebar: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 6) {
                Text("Library")
                    .font(.system(size: 40, weight: .bold))
                    .padding(.horizontal, 28)
                    .padding(.bottom, 16)

                ForEach(LibrarySection.allCases) { item in
                    Button {
                        Task { await select(section: item) }
                    } label: {
                        HStack(spacing: 16) {
                            Image(systemName: item.icon)
                                .frame(width: 36)
                            Text(item.title)
                        }
                    }
                    .buttonStyle(SidebarButtonStyle(isSelected: section == item))
                }

                if section == .movies || section == .series {
                    browseSidebar
                } else if section == .live {
                    Text("CATEGORIES")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 28)
                        .padding(.top, 30)
                        .padding(.bottom, 8)

                    if isLoading && (categories[section] ?? []).isEmpty {
                        ProgressView().padding(28)
                    }

                    ForEach(categories[section] ?? []) { category in
                        Button {
                            Task { await select(category: category) }
                        } label: {
                            Text(category.name)
                        }
                        .buttonStyle(SidebarButtonStyle(isSelected: selectedCategory[section] == category))
                    }
                }
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 40)
        }
    }

    // MARK: Genre and year browsing (movies and series)

    private var currentFilter: BrowseFilter { browseFilter[section] ?? .recent }

    private var genreList: [String] {
        section == .movies ? catalog.movieGenres : catalog.seriesGenres
    }

    private var yearList: [Int] {
        section == .movies ? catalog.movieYears : catalog.seriesYears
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
        return "Finding genres… \(done.formatted()) of \(total.formatted())"
    }

    @ViewBuilder
    private var browseSidebar: some View {
        Button {
            browseFilter[section] = .recent
        } label: {
            HStack(spacing: 16) {
                Image(systemName: "clock")
                    .frame(width: 36)
                Text("Recently Added")
            }
        }
        .buttonStyle(SidebarButtonStyle(isSelected: currentFilter == .recent))
        .padding(.top, 20)

        if browseLoading && !browseLoaded {
            ProgressView().padding(28)
        }

        Text("GENRES")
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

        ForEach(genreList, id: \.self) { genre in
            Button {
                browseFilter[section] = .genre(genre)
            } label: {
                Text(genre)
            }
            .buttonStyle(SidebarButtonStyle(isSelected: currentFilter == .genre(genre)))
        }

        Text("YEARS")
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 28)
            .padding(.top, 30)
            .padding(.bottom, 8)

        ForEach(yearList, id: \.self) { year in
            Button {
                browseFilter[section] = .year(year)
            } label: {
                Text(String(year))
            }
            .buttonStyle(SidebarButtonStyle(isSelected: currentFilter == .year(year)))
        }
    }

    private var filteredMovies: [VODItem] {
        switch currentFilter {
        case .recent: return catalog.recentlyAddedMovies
        case .genre(let g): return catalog.movies(inGenre: g)
        case .year(let y): return catalog.movies(inYear: y)
        }
    }

    private var filteredSeries: [SeriesItem] {
        switch currentFilter {
        case .recent: return catalog.recentlyAddedSeries
        case .genre(let g): return catalog.series(inGenre: g)
        case .year(let y): return catalog.series(inYear: y)
        }
    }

    private var filterTitle: String {
        switch currentFilter {
        case .recent: return "Recently Added"
        case .genre(let g): return g
        case .year(let y): return String(y)
        }
    }

    // MARK: Grid

    private var headerTitle: String {
        if section == .favorites { return "Favorites" }
        if section == .movies || section == .series { return filterTitle }
        return selectedCategory[section]?.name ?? section.title
    }

    private var itemCount: Int {
        switch section {
        case .favorites: return model.favorites.count + model.favoriteMovies.count
        case .live: return currentChannels.count
        case .movies: return currentMovies.count
        case .series: return currentSeries.count
        }
    }

    private var currentKey: String? { selectedCategory[section]?.id }
    private var currentChannels: [Channel] { currentKey.flatMap { channels[$0] } ?? [] }
    private var currentMovies: [VODItem] { filteredMovies }
    private var currentSeries: [SeriesItem] { filteredSeries }

    private var isBrowseSection: Bool { section == .movies || section == .series }
    private var showsLoading: Bool { isBrowseSection ? (browseLoading && !browseLoaded) : isLoading }
    private var shownError: String? { isBrowseSection ? browseError : errorMessage }

    @ViewBuilder
    private var content: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 20) {
                SectionHeader(title: headerTitle)
                if itemCount > 0 {
                    Text("\(itemCount)")
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
            .padding(.horizontal, 70)
            .padding(.top, 40)

            if let errorMessage = shownError, itemCount == 0 {
                ErrorStateView(message: errorMessage) {
                    Task { await reload() }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if showsLoading && itemCount == 0 {
                ProgressView("Loading…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if itemCount == 0 {
                Text(emptyText)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    grid
                        .padding(.horizontal, 70)
                        .padding(.vertical, 40)
                }
            }
        }
    }

    private var emptyText: String {
        switch section {
        case .favorites: return "No favorites yet.\nIn Live TV, press and hold a channel to add it.\nOpen a movie and choose Add to Favourites."
        case .movies, .series: return "Nothing here yet."
        case .live: return selectedCategory[section] == nil ? "Pick a category on the left." : "Nothing in this category."
        }
    }

    @ViewBuilder
    private var grid: some View {
        switch section {
        case .favorites:
            VStack(alignment: .leading, spacing: 40) {
                if !model.favorites.isEmpty {
                    Text("Channels")
                        .font(.system(size: 30, weight: .semibold))
                        .foregroundStyle(.secondary)
                    channelGrid(model.favorites)
                }
                if !model.favoriteMovies.isEmpty {
                    Text("Movies")
                        .font(.system(size: 30, weight: .semibold))
                        .foregroundStyle(.secondary)
                    movieGrid(model.favoriteMovies)
                }
            }
        case .live:
            channelGrid(currentChannels)
        case .movies:
            movieGrid(currentMovies)
        case .series:
            LazyVGrid(columns: posterColumns, spacing: 50) {
                ForEach(currentSeries) { series in
                    PosterCard(title: series.name, imageURL: series.coverURLValue) {
                        openSeries = series
                    }
                }
            }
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
                PosterCard(title: movie.name,
                           imageURL: movie.posterURLValue,
                           isWatched: model.isWatched(movie)) {
                    openMovie = movie
                }
            }
        }
    }

    private var posterColumns: [GridItem] {
        [GridItem(.adaptive(minimum: 220, maximum: 260), spacing: 40)]
    }

    // MARK: Loading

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
            if selectedCategory[newSection] == nil, let first = categories[newSection]?.first {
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
    let action: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Button(action: action) {
                Color.clear
                    .aspectRatio(2.0 / 3.0, contentMode: .fit)
                    .overlay {
                        ZStack {
                            LinearGradient(colors: [Theme.cardTop, Theme.cardBottom],
                                           startPoint: .top, endPoint: .bottom)
                            AsyncImage(url: imageURL) { phase in
                                switch phase {
                                case .success(let image):
                                    image.resizable().scaledToFill()
                                default:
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
