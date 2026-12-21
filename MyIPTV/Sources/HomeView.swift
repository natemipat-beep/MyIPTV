import SwiftUI

/// Home: featured channel banner, then shelves (Continue Watching, recently added, channels).
struct HomeView: View {
    @Environment(AppModel.self) private var model
    @Environment(CatalogStore.self) private var catalog
    @Environment(PlaybackProgressStore.self) private var progress
    @Environment(EPGStore.self) private var epg
    @Environment(LineupStore.self) private var lineup

    @State private var session: PlayingSession?
    @State private var playback: OnDemandPlayback?
    @State private var openMovie: VODItem?
    @State private var openSeries: SeriesItem?
    @State private var openGenre: String?

    var body: some View {
        NavigationStack {
            ZStack {
                AppBackground()

                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        let heroMovies = Array(catalog.movieIndex.recent
                            .filter { !model.isNotInterested($0) }
                            .prefix(5))
                        if !heroMovies.isEmpty {
                            HomeHeroView(movies: heroMovies,
                                         onPlay: { playMovie($0) },
                                         onMoreInfo: { openMovie = $0 })
                        }
                        content
                            .padding(.horizontal, 60)
                            .padding(.vertical, 40)
                    }
                }
                // Use the full width of the screen (tvOS keeps ~90 pt free on each side by default).
                .ignoresSafeArea(edges: .horizontal)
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
    }

    // MARK: Content

    @ViewBuilder
    private var content: some View {
        let recentMovies = Array(catalog.movieIndex.recent.prefix(30))
        let recentSeries = Array(catalog.seriesIndex.recent.prefix(30))
        let continueList = progress.ordered
        let _ = ReviewStore.shared.version   // refresh poster scores as they arrive

        VStack(alignment: .leading, spacing: 60) {
            if let featured = model.recents.first ?? model.favorites.first {
                FeaturedBanner(channel: featured) {
                    let list = model.recents.isEmpty ? model.favorites : model.recents
                    session = PlayingSession(channels: list, startIndex: 0)
                }
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    Text(tr("Welcome", "Bienvenue"))
                        .font(.system(size: 64, weight: .heavy))
                    Text(Date().formatted(date: .complete, time: .omitted))
                        .font(.title3)
                        .foregroundStyle(.secondary)
                }
            }

            if continueList.isEmpty && recentMovies.isEmpty && recentSeries.isEmpty
                && model.favorites.isEmpty && model.recents.isEmpty {
                VStack(alignment: .leading, spacing: 16) {
                    Text(tr("Nothing here yet", "Rien ici pour l’instant"))
                        .font(.title2.bold())
                    Text(tr("Open Live TV, pick a channel, and press and hold it to add it to Favorites.", "Ouvrez Télé en direct, choisissez une chaîne et maintenez-la enfoncée pour l’ajouter aux favoris."))
                        .foregroundStyle(.secondary)
                }
                .padding(40)
                .background(RoundedRectangle(cornerRadius: 30).fill(Theme.panel))
            }

            if !continueList.isEmpty {
                continueShelf(continueList)
            }

            if !recentMovies.isEmpty {
                VStack(alignment: .leading, spacing: 24) {
                    SectionHeader(title: tr("Recently Added Movies", "Films ajoutés récemment"))
                    ScrollView(.horizontal) {
                        LazyHStack(alignment: .top, spacing: 40) {
                            ForEach(recentMovies) { movie in
                                PosterCard(title: movie.displayName,
                                           imageURL: movie.posterURLValue,
                                           isWatched: model.isWatched(movie),
                                           criticScore: ReviewStore.shared.criticByMovie[movie.id]) {
                                    openMovie = movie
                                }
                                .frame(width: 240)
                            }
                        }
                        .padding(.vertical, 40)
                        .padding(.horizontal, 20)
                    }
                    .scrollClipDisabled()
                }
            }

            if !recentSeries.isEmpty {
                VStack(alignment: .leading, spacing: 24) {
                    SectionHeader(title: tr("Recently Added Series", "Séries ajoutées récemment"))
                    ScrollView(.horizontal) {
                        LazyHStack(alignment: .top, spacing: 40) {
                            ForEach(recentSeries) { series in
                                PosterCard(title: series.displayName,
                                           imageURL: series.coverURLValue) {
                                    openSeries = series
                                }
                                .frame(width: 240)
                            }
                        }
                        .padding(.vertical, 40)
                        .padding(.horizontal, 20)
                    }
                    .scrollClipDisabled()
                }
            }

            if !catalog.movieIndex.byGenre.isEmpty {
                HomeGenreShelf { genre in
                    openGenre = genre
                }
            }

            if !model.favorites.isEmpty {
                HomeFavouriteChannelsRow(title: tr("Favourite Channels", "Chaînes favorites"), channels: model.favorites) { index in
                    session = PlayingSession(channels: model.favorites, startIndex: index)
                }
            }

            if !model.recents.isEmpty {
                ChannelRowSection(title: tr("Recently Watched Channels", "Chaînes regardées récemment"), channels: model.recents) { index in
                    session = PlayingSession(channels: model.recents, startIndex: index)
                }
            }
        }
    }

    private func continueShelf(_ list: [PlaybackEntry]) -> some View {
        VStack(alignment: .leading, spacing: 24) {
            SectionHeader(title: tr("Continue Watching", "Continuer à regarder"))
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: 40) {
                    ForEach(list) { entry in
                        ContinueCard(entry: entry,
                                     onPlay: { resume(entry) },
                                     onRemove: { progress.remove(entry.key) })
                            .frame(width: 440)
                    }
                }
                .padding(.vertical, 40)
                .padding(.horizontal, 20)
            }
            .scrollClipDisabled()
        }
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
        guard let client = model.client else { return }
        var url: URL?
        var finished: (() -> Void)?
        if let movie = entry.makeMovie() {
            url = client.movieURL(for: movie)
            let appModel = model
            finished = { appModel.setWatched(movie, true) }
        } else if let episode = entry.makeEpisode() {
            url = client.episodeURL(for: episode)
        }
        guard let url else {
            model.log("No playback URL for \(entry.title)")
            return
        }
        let start: Int32? = entry.positionMs > 0 ? Int32(clamping: entry.positionMs) : nil
        playback = OnDemandPlayback(title: entry.title,
                                    url: url,
                                    resumeKey: entry.key,
                                    startAtMs: start,
                                    template: entry,
                                    onFinished: finished)
    }
}

/// Wide card for a half-watched movie or episode, with a progress bar.
private struct ContinueCard: View {
    let entry: PlaybackEntry
    let onPlay: () -> Void
    let onRemove: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Button(action: onPlay) {
                Color.clear
                    .aspectRatio(16.0 / 9.0, contentMode: .fit)
                    .overlay {
                        ZStack {
                            LinearGradient(colors: [Theme.cardTop, Theme.cardBottom],
                                           startPoint: .top, endPoint: .bottom)
                            CachedAsyncImage(url: entry.posterImageURL, maxWidth: 700) { image in
                                if entry.isEpisode {
                                    image.resizable().scaledToFill()
                                } else {
                                    image.resizable().scaledToFit()
                                }
                            } placeholder: {
                                Image(systemName: "play.fill")
                                    .font(.system(size: 50))
                                    .foregroundStyle(.white.opacity(0.5))
                            }
                        }
                    }
                    .overlay(alignment: .bottom) {
                        ThinProgressBar(value: entry.fraction)
                            .padding(14)
                    }
                    .clipped()
            }
            .buttonStyle(.card)
            .contextMenu {
                Button(role: .destructive) {
                    onRemove()
                } label: {
                    Label(tr("Remove", "Retirer"), systemImage: "trash")
                }
            }

            Text(entry.title)
                .font(.system(size: 22))
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
    }
}
