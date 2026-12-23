import SwiftUI

/// Home: a banner (what you are watching, then new movies), then rows the user can reorder or hide.
struct HomeView: View {
    @Environment(AppModel.self) private var model
    @Environment(CatalogStore.self) private var catalog
    @Environment(PlaybackProgressStore.self) private var progress
    @Environment(EPGStore.self) private var epg
    @Environment(LineupStore.self) private var lineup

    @AppStorage(HomeLayout.orderKey) private var orderRaw = ""
    @AppStorage(HomeLayout.hiddenKey) private var hiddenRaw = ""

    @State private var session: PlayingSession?
    @State private var playback: OnDemandPlayback?
    @State private var openMovie: VODItem?
    @State private var openSeries: SeriesItem?
    @State private var openGenre: String?
    @State private var isCustomizing = false

    /// A movie or series of the "New for you" row.
    private enum NewTitle: Identifiable {
        case movie(VODItem)
        case series(SeriesItem)

        var id: String {
            switch self {
            case .movie(let movie): return "m\(movie.id)"
            case .series(let series): return "s\(series.id)"
            }
        }
    }

    private var watching: [ContinueItem] {
        ContinueItem.list(progress: progress.ordered, histories: model.seriesHistory)
    }

    /// Recent movies not watched and not refused.
    private var newMovies: [VODItem] {
        catalog.movieIndex.recent.filter { !model.isWatched($0) && !model.isNotInterested($0) }
    }

    /// Favourites first, then the other channels watched lately.
    private var channels: [Channel] {
        let favorites = Set(model.favorites.map(\.id))
        return model.favorites + model.recents.filter { !favorites.contains($0.id) }.prefix(10)
    }

    var body: some View {
        let watching = self.watching
        let newMovies = self.newMovies
        let showsBanner = !HomeLayout.isHidden(HomeLayout.banner, in: hiddenRaw)
            && !(watching.isEmpty && newMovies.isEmpty)

        ZStack {
            AppBackground()

            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if showsBanner {
                        HomeHeroView(watching: watching.first,
                                     movies: Array(newMovies.prefix(5)),
                                     onResume: { resume($0.entry) },
                                     onOpen: { openPage($0.entry) },
                                     onPlay: { playMovie($0) },
                                     onMoreInfo: { openMovie = $0 })
                    }
                    content(watching: watching, newMovies: newMovies, showsBanner: showsBanner)
                        .padding(.horizontal, 60)
                        // Without the banner, the text stays clear of the edge of the screen.
                        .padding(.top, showsBanner ? 40 : 100)
                        .padding(.bottom, 40)
                }
            }
            // Use the full width of the screen (tvOS keeps ~90 pt free on each side by default),
            // and let the banner start at the very top.
            .ignoresSafeArea(edges: [.horizontal, .top])
            .fullScreenCover(item: $session) { session in
                PlayerScreen(channels: session.channels, startIndex: session.startIndex)
                    .environment(epg)
                    .environment(lineup)
            }
        }
        .navigationDestination(item: $openSeries) { series in
            SeriesDetailView(series: series)
        }
        .navigationDestination(item: $openMovie) { movie in
            MovieDetailView(movie: movie)
        }
        .navigationDestination(item: $openGenre) { genre in
            GenreMoviesView(genre: genre)
        }
        .navigationDestination(isPresented: $isCustomizing) {
            HomeCustomizeView()
        }
        .fullScreenCover(item: $playback) { item in
            OnDemandPlayerScreen(item)
                .environment(model)
                .environment(progress)
        }
        .task {
            // Cached per session; loads in the background without blocking the screen.
            guard let client = model.client else { return }
            await catalog.loadMovies(client: client)
            await catalog.loadSeries(client: client)
        }
    }

    // MARK: Content

    private func content(watching: [ContinueItem], newMovies: [VODItem], showsBanner: Bool) -> some View {
        let _ = ReviewStore.shared.version   // refresh poster scores as they arrive
        let channels = self.channels
        let newTitles = mixed(newMovies, watching: watching)
        let rows = HomeLayout.order(orderRaw).filter { !HomeLayout.isHidden($0.rawValue, in: hiddenRaw) }

        return VStack(alignment: .leading, spacing: 44) {
            if !showsBanner {
                VStack(alignment: .leading, spacing: 8) {
                    Text(tr("Welcome", "Bienvenue"))
                        .font(.system(size: 64, weight: .heavy))
                    HomeClock()
                }
            }

            if watching.isEmpty && newTitles.isEmpty && channels.isEmpty {
                VStack(alignment: .leading, spacing: 16) {
                    Text(tr("Nothing here yet", "Rien ici pour l’instant"))
                        .font(.title2.bold())
                    Text(tr("Open Live TV, pick a channel, and press and hold it to add it to Favorites.", "Ouvrez Télé en direct, choisissez une chaîne et maintenez-la enfoncée pour l’ajouter aux favoris."))
                        .foregroundStyle(.secondary)
                }
                .padding(40)
                .background(RoundedRectangle(cornerRadius: 30).fill(Theme.panel))
            }

            ForEach(rows) { row in
                switch row {
                case .watching:
                    if !watching.isEmpty { continueShelf(watching) }
                case .channels:
                    if !channels.isEmpty {
                        HomeChannelsRow(title: row.title, channels: channels) { index in
                            session = PlayingSession(channels: channels, startIndex: index)
                        }
                    }
                case .new:
                    if !newTitles.isEmpty { newShelf(newTitles) }
                case .genres:
                    if !catalog.movieIndex.byGenre.isEmpty {
                        HomeGenreShelf { openGenre = $0 }
                    }
                }
            }

            Button {
                isCustomizing = true
            } label: {
                Label(tr("Customize Home", "Personnaliser l’accueil"), systemImage: "slider.horizontal.3")
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, 20)
            .focusSection()
        }
    }

    private func continueShelf(_ list: [ContinueItem]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            SectionHeader(title: HomeRow.watching.title)
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: 40) {
                    ForEach(list) { item in
                        ContinueCard(item: item,
                                     onPlay: { resume(item.entry) },
                                     onInfo: { openPage(item.entry) },
                                     onWatched: { markWatched(item.entry) },
                                     onRemove: { remove(item.entry) })
                            .frame(width: 400)
                    }
                }
                .padding(.vertical, 30)
                .padding(.horizontal, 20)
            }
            .scrollClipDisabled()
        }
    }

    private func newShelf(_ list: [NewTitle]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            SectionHeader(title: HomeRow.new.title)
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: 40) {
                    ForEach(list) { title in
                        Group {
                            switch title {
                            case .movie(let movie):
                                PosterCard(title: movie.displayName,
                                           imageURL: movie.posterURLValue,
                                           criticScore: ReviewStore.shared.criticByMovie[movie.id]) {
                                    openMovie = movie
                                }
                            case .series(let series):
                                PosterCard(title: series.displayName, imageURL: series.coverURLValue) {
                                    openSeries = series
                                }
                            }
                        }
                        .frame(width: 240)
                    }
                }
                .padding(.vertical, 30)
                .padding(.horizontal, 20)
            }
            .scrollClipDisabled()
        }
    }

    /// The newest movies and series, one of each in turn, without what is already in Continue Watching.
    private func mixed(_ allMovies: [VODItem], watching: [ContinueItem]) -> [NewTitle] {
        let movieIDs = Set(watching.compactMap(\.entry.movieID))
        let seriesIDs = Set(watching.compactMap(\.entry.seriesID))
        let movies = Array(allMovies.lazy.filter { !movieIDs.contains($0.id) }.prefix(20))
        let series = Array(catalog.seriesIndex.recent.lazy.filter { !seriesIDs.contains($0.id) }.prefix(20))
        var list: [NewTitle] = []
        for index in 0..<max(movies.count, series.count) {
            if index < movies.count { list.append(.movie(movies[index])) }
            if index < series.count { list.append(.series(series[index])) }
        }
        return list
    }

    // MARK: Actions

    private func playMovie(_ movie: VODItem) {
        guard let url = model.client?.movieURL(for: movie) else {
            model.log("No playback URL for \(movie.name)")
            return
        }
        let key = "m\(movie.id)"
        var start: Int32?
        if let saved = progress.entry(for: key), saved.positionMs > 0 {
            start = Int32(clamping: saved.positionMs)
        }
        let appModel = model
        playback = OnDemandPlayback(
            title: movie.displayName,
            url: url,
            resumeKey: key,
            startAtMs: start,
            template: PlaybackEntry.movie(movie, posterURL: movie.posterURLValue?.absoluteString),
            onFinished: { appModel.setWatched(movie, true) })
    }

    private func resume(_ entry: PlaybackEntry) {
        if let item = OnDemandPlayback.resuming(entry, model: model) {
            playback = item
        }
    }

    /// The movie or series page of a Continue Watching item.
    private func openPage(_ entry: PlaybackEntry) {
        if let movie = entry.makeMovie() {
            openMovie = catalog.movieIndex.all.first { $0.id == movie.id } ?? movie
        } else if let series = entry.makeSeries() {
            openSeries = catalog.seriesIndex.all.first { $0.id == series.id } ?? series
        }
    }

    private func markWatched(_ entry: PlaybackEntry) {
        if let movie = entry.makeMovie() {
            model.setWatched(movie, true)
        } else {
            model.episodeFinished(entry, in: nil)
        }
        progress.remove(entry.key)
    }

    /// Takes the movie or the whole series off the row; watched marks stay.
    private func remove(_ entry: PlaybackEntry) {
        progress.remove(entry.key)
        guard let id = entry.seriesID else { return }
        model.forgetNextEpisode(ofSeries: id)
        for other in progress.ordered where other.seriesID == id { progress.remove(other.key) }
    }
}

/// "Tuesday 22 December · 20:14", kept up to date.
struct HomeClock: View {
    var body: some View {
        TimelineView(.everyMinute) { context in
            Text(text(context.date))
                .font(.system(size: 26, weight: .medium).monospacedDigit())
                .foregroundStyle(.white.opacity(0.8))
        }
    }

    private func text(_ date: Date) -> String {
        let locale = L10n.current.locale
        let day = date.formatted(Date.FormatStyle(locale: locale).weekday(.wide).day().month(.wide))
        let time = date.formatted(Date.FormatStyle(date: .omitted, time: .shortened, locale: locale))
        return "\(day) · \(time)"
    }
}
