import SwiftUI

/// Apple TV–style movie page: moving backdrop, title, details, badges and action buttons.
struct MovieDetailView: View {
    let movie: VODItem

    @AppStorage("ui.showButtonLabels") private var showButtonLabels = false
    @AppStorage("ui.autoplayTrailers") private var autoplayTrailers = true
    @AppStorage("ui.trailerSound") private var trailerSound = false
    @Environment(AppModel.self) private var model
    @Environment(CatalogStore.self) private var catalog
    @Environment(PlaybackProgressStore.self) private var progress
    @Environment(\.openURL) private var openURL

    @State private var info: MovieInfo?
    @State private var playback: OnDemandPlayback?
    @State private var showTrailerHint = false
    @State private var backdropIndex = 0
    @State private var zoom: CGFloat = 1.0
    @State private var trailerURL: URL?
    @State private var reviews: ReviewStore.Scores?
    @State private var selectedVersionID: Int?
    @State private var translatedPlot: String?
    @State private var trailerVisible = false
    @State private var trailerFinished = false
    @State private var trailerToPlay: TrailerItem?
    @State private var credits: TMDBService.Credits?
    @State private var similarMovies: [VODItem] = []
    @State private var openMovie: VODItem?

    // MARK: Derived values

    private var backdrops: [URL] { info?.backdropURLs ?? [] }
    private var posterURL: URL? { info?.posterURL ?? movie.posterURLValue }

    private var genres: [String] {
        (info?.genre ?? "")
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    private var typeLine: String { tr("Movie", "Film") }

    private var resumeKey: String { "m\(movie.id)" }

    /// Every version the provider lists for this movie (4K, HD, other languages), best first.
    private var versions: [VODItem] { catalog.versions(of: movie) }
    private var selectedVersion: VODItem {
        versions.first(where: { $0.id == selectedVersionID }) ?? versions.first ?? movie
    }
    private var isWatchedAny: Bool { versions.contains(where: { model.isWatched($0) }) }
    private var isNotInterestedAny: Bool { versions.contains(where: { model.isNotInterested($0) }) }

    private var savedProgress: PlaybackEntry? {
        guard let entry = progress.entry(for: resumeKey), entry.positionMs > 0 else { return nil }
        return entry
    }

    private var metaLine: String {
        var parts: [String] = []
        if let year = info?.releaseYear, !year.isEmpty { parts.append(year) }
        if !genres.isEmpty { parts.append(genres.joined(separator: ", ")) }
        if let duration = info?.durationText { parts.append(duration) }
        if let country = info?.country { parts.append(country) }
        return parts.joined(separator: " · ")
    }

    // MARK: Body

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            backgroundLayer

            UITestMarker(id: "movie.detail")   // invisible, UI tests only

            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 30) {
                    HStack(alignment: .bottom, spacing: 60) {
                        mainColumn
                            .frame(maxWidth: 1000, alignment: .leading)

                        Spacer(minLength: 0)

                        creditsColumn
                            .frame(width: 520, alignment: .leading)
                    }
                    .padding(.horizontal, 90)
                    .padding(.bottom, 40)
                    .frame(height: UIScreen.main.bounds.height - 30, alignment: .bottom)

                    if versions.count > 1 {
                        versionList
                            .padding(.horizontal, 90)
                    }

                    MovieCastRow(cast: Array((credits?.cast ?? []).prefix(12)))
                    MovieSimilarRow(movies: similarMovies) { openMovie = $0 }
                }
                .padding(.bottom, 60)
            }
        }
        .ignoresSafeArea()
        .navigationDestination(item: $openMovie) { next in
            MovieDetailView(movie: next)
        }
        .toolbar(.hidden, for: .tabBar)
        .task { await loadInfo() }
        .task { await findTrailer() }
        .task(id: info?.tmdbID ?? movie.tmdbID) { await loadReviews() }
        .task(id: info?.tmdbID ?? movie.tmdbID) { await loadTranslatedPlot() }
        .task(id: info?.tmdbID ?? movie.tmdbID) { await loadExtras() }
        .task(id: backdrops.count) { await cycleBackdrops() }
        .fullScreenCover(item: $trailerToPlay) { item in
            TrailerPlayerScreen(url: item.url)
        }
        .fullScreenCover(item: $playback) { item in
            OnDemandPlayerScreen(item)
                .environment(model)
                .environment(progress)
        }
    }

    // MARK: Background

    private var backgroundLayer: some View {
        ZStack {
            Color.black

            Color.clear
                .overlay {
                    if !backdrops.isEmpty {
                        let safeIndex = min(backdropIndex, backdrops.count - 1)
                        AsyncImage(url: backdrops[safeIndex]) { phase in
                            if case .success(let image) = phase {
                                image.resizable().scaledToFill()
                            } else {
                                Color.clear
                            }
                        }
                        .id(safeIndex)
                        .transition(.opacity)
                    } else {
                        AsyncImage(url: posterURL) { phase in
                            if case .success(let image) = phase {
                                image.resizable().scaledToFill().blur(radius: 30)
                            } else {
                                Color.clear
                            }
                        }
                    }
                }
                .scaleEffect(zoom)
                .clipped()
                .onAppear {
                    withAnimation(.easeInOut(duration: 20).repeatForever(autoreverses: true)) {
                        zoom = 1.1
                    }
                }

            if autoplayTrailers, let trailerURL, !trailerFinished {
                BackgroundTrailerView(
                    url: trailerURL,
                    isActive: playback == nil && trailerToPlay == nil,
                    withSound: trailerSound,
                    onReady: { withAnimation(.easeIn(duration: 1.2)) { trailerVisible = true } },
                    onEnded: {
                        withAnimation(.easeOut(duration: 1.2)) { trailerVisible = false }
                        Task {
                            try? await Task.sleep(for: .seconds(1.3))
                            trailerFinished = true
                        }
                    })
                .opacity(trailerVisible ? 1 : 0)
                .allowsHitTesting(false)
            }

            LinearGradient(colors: [.black.opacity(0.85), .clear],
                           startPoint: .leading, endPoint: .trailing)
            LinearGradient(colors: [.clear, .black.opacity(0.9)],
                           startPoint: .top, endPoint: .bottom)
        }
        .clipped()
    }

    // MARK: Main column

    private var mainColumn: some View {
        VStack(alignment: .leading, spacing: 22) {
            Text(movie.displayName)
                .font(.system(size: 76, weight: .heavy))
                .lineLimit(2)
                .minimumScaleFactor(0.6)

            HStack(spacing: 16) {
                Text(typeLine)
                    .font(.system(size: 28, weight: .semibold))
                    .foregroundStyle(.secondary)
                if let rating = info?.ageRating {
                    badge(rating)
                }
            }

            if let reviews, !reviews.isEmpty {
                ReviewBadges(scores: reviews)
            }

            if let plot = translatedPlot ?? info?.plot {
                // Full summary, no "…": the text gets smaller when it's long.
                Text(plot)
                    .font(.system(size: plot.count > 650 ? 21 : plot.count > 420 ? 24 : 28))
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: 16) {
                if !metaLine.isEmpty {
                    Text(metaLine)
                        .font(.system(size: 26, weight: .medium))
                        .foregroundStyle(.secondary)
                }
                if info?.is4K == true { badge("4K") }
                if info?.isDolbyVision == true {
                    badge("Dolby Vision")
                } else if info?.isHDR == true {
                    badge("HDR")
                }
                if info?.isDolbyAtmos == true { badge("Dolby Atmos") }
                if let surround = info?.surround { badge(surround) }
            }

            buttonRow
                .padding(.top, 10)

            if versions.count > 1 {
                // The full list is just below (scroll down); this line tells the user it exists.
                Label(tr("\(versions.count) versions available · \(MovieVersions.describe(selectedVersion))",
                         "\(versions.count) versions disponibles · \(MovieVersions.describe(selectedVersion))"),
                      systemImage: "square.stack.3d.down.right")
                    .font(.system(size: 22, weight: .medium))
                    .foregroundStyle(.secondary)
            }

            if let saved = savedProgress, saved.lengthMs > 0 {
                ThinProgressBar(value: saved.fraction)
                    .frame(width: 420)
            }

            if showTrailerHint {
                Text(tr("Install the YouTube app to watch trailers.", "Installez l’app YouTube pour regarder les bandes-annonces."))
                    .font(.system(size: 24))
                    .foregroundStyle(.secondary)
            }
        }
    }

    /// "Available versions" card: one row per version, best quality first.
    private var versionList: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(tr("Available versions", "Versions disponibles"))
                .font(.system(size: 30, weight: .bold))
                .padding(.bottom, 6)
            Text(tr("Choose your preferred version before playback.",
                    "Choisissez la version à lire."))
                .font(.system(size: 22))
                .foregroundStyle(.secondary)
                .padding(.bottom, 8)
            ForEach(Array(versions.enumerated()), id: \.element.id) { index, version in
                Button {
                    selectedVersionID = version.id
                } label: {
                    HStack(spacing: 16) {
                        Image(systemName: version.id == selectedVersion.id ? "checkmark.circle.fill" : "circle")
                            .font(.system(size: 26))
                        Text(MovieVersions.describe(version))
                            .font(.system(size: 26, weight: .medium))
                            .lineLimit(1)
                        Spacer()
                        if index == 0 && MovieVersions.quality(version.name) > MovieVersions.quality(versions.last?.name ?? "") {
                            Text(tr("Best quality", "Meilleure qualité"))
                                .font(.system(size: 20, weight: .bold))
                                .foregroundStyle(Color(red: 0.2, green: 0.8, blue: 0.35))
                                .padding(.horizontal, 14)
                                .padding(.vertical, 6)
                                .background(Capsule().fill(Color(red: 0.1, green: 0.35, blue: 0.15).opacity(0.6)))
                        } else {
                            Text(MovieVersions.qualityTag(version))
                                .font(.system(size: 20, weight: .semibold))
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .buttonStyle(VersionRowStyle(isSelected: version.id == selectedVersion.id))
            }
        }
        .padding(30)
        .frame(maxWidth: 1100, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 24).fill(Color.white.opacity(0.05)))
        .overlay(RoundedRectangle(cornerRadius: 24).stroke(Color.white.opacity(0.10), lineWidth: 1))
        .focusSection()
    }

    private var buttonRow: some View {
        HStack(spacing: 24) {
            if let saved = savedProgress {
                Button {
                    play(startAt: Int32(clamping: saved.positionMs))
                } label: {
                    Label(tr("Resume \(PlaybackFormat.clock(ms: saved.positionMs))", "Reprendre \(PlaybackFormat.clock(ms: saved.positionMs))"), systemImage: "play.fill")
                }

                Button {
                    progress.remove(resumeKey)
                    play(startAt: nil)
                } label: {
                    Label(tr("Start Over", "Recommencer"), systemImage: "arrow.counterclockwise")
                }
            } else {
                Button {
                    play(startAt: nil)
                } label: {
                    Label(tr("Play", "Lecture"), systemImage: "play.fill")
                }
            }

            if trailerURL != nil || info?.trailerYouTubeID != nil {
                Button {
                    if let trailerURL {
                        trailerToPlay = TrailerItem(url: trailerURL)
                    } else if let id = info?.trailerYouTubeID {
                        openTrailer(id)
                    }
                } label: {
                    Label(tr("Trailer", "Bande-annonce"), systemImage: "film")
                }
            }

            Button {
                model.toggleFavorite(movie: movie)
            } label: {
                if model.isFavorite(movie: movie) {
                    Label(tr("In Favourites", "Dans les favoris"), systemImage: "heart.fill")
                } else {
                    Label(tr("Add to Favourites", "Ajouter aux favoris"), systemImage: "heart")
                }
            }

            Button {
                let target = !isWatchedAny
                for v in versions { model.setWatched(v, target) }
            } label: {
                if isWatchedAny {
                    Label(tr("Watched", "Vu"), systemImage: "checkmark.circle.fill")
                } else {
                    Label(tr("Mark as Watched", "Marquer comme vu"), systemImage: "checkmark.circle")
                }
            }

            Button {
                let target = !isNotInterestedAny
                for v in versions where model.isNotInterested(v) != target { model.toggleNotInterested(v) }
            } label: {
                if isNotInterestedAny {
                    Label(tr("Not Interested", "Pas intéressé"), systemImage: "hand.thumbsdown.fill")
                } else {
                    Label(tr("Not Interested", "Pas intéressé"), systemImage: "hand.thumbsdown")
                }
            }
        }
        .labelStyle(DetailButtonLabelStyle(showTitle: showButtonLabels))
    }

    // MARK: Credits column

    private var creditsColumn: some View {
        VStack(alignment: .leading, spacing: 18) {
            if let cast = info?.cast {
                (Text(tr("Starring ", "Distribution ")).foregroundColor(.secondary) + Text(cast).bold())
                    .font(.system(size: 24))
                    .lineLimit(3)
            }
            if let director = directorText {
                (Text(tr("Director ", "Réalisation ")).foregroundColor(.secondary) + Text(director).bold())
                    .font(.system(size: 24))
                    .lineLimit(3)
            }
        }
    }

    /// Provider's director when present, else TMDb's.
    private var directorText: String? {
        if let d = info?.director, !d.isEmpty { return d }
        let names = credits?.directors ?? []
        return names.isEmpty ? nil : names.joined(separator: ", ")
    }

    // MARK: Pieces

    private func badge(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 22, weight: .semibold))
            .padding(.horizontal, 12)
            .padding(.vertical, 4)
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .stroke(Color.white.opacity(0.85), lineWidth: 2)
            )
    }

    // MARK: Actions

    private func play(startAt: Int32?) {
        guard let url = model.client?.movieURL(for: selectedVersion) else {
            model.log("No playback URL for \(movie.name)")
            return
        }
        let watchedMovie = movie
        let appModel = model
        playback = OnDemandPlayback(
            title: movie.displayName,
            url: url,
            resumeKey: resumeKey,
            startAtMs: startAt,
            template: PlaybackEntry.movie(movie, posterURL: posterURL?.absoluteString),
            onFinished: { appModel.setWatched(watchedMovie, true) })
    }

    private func openTrailer(_ id: String) {
        guard let url = URL(string: "youtube://watch/\(id)") else { return }
        openURL(url) { accepted in
            if !accepted { showTrailerHint = true }
        }
    }

    private func loadInfo() async {
        guard info == nil, let client = model.client else { return }
        do {
            let loaded = try await client.movieInfo(for: movie)
            info = loaded
            catalog.record(movie: movie, info: loaded)
        } catch {
            model.log("Movie info error (\(movie.name)): \(error.localizedDescription)")
        }
    }

    /// Summary in the interface language from TMDb (when a TMDb key is set), else the provider's text.
    private func loadTranslatedPlot() async {
        guard let tmdb = info?.tmdbID ?? movie.tmdbID else { return }
        translatedPlot = await TMDBService.shared.overview(tmdbID: tmdb, language: L10n.current)
    }

    /// Cast, director and "more like this" (library matches only) from TMDb.
    private func loadExtras() async {
        guard TMDBService.hasKey, let tmdb = info?.tmdbID ?? movie.tmdbID else { return }
        let language = L10n.current.tmdbCode
        async let creditsResult = TMDBService.shared.credits(tmdbID: tmdb, language: language)
        async let recommended = TMDBService.shared.recommendations(tmdbID: tmdb, language: language)
        let (loadedCredits, ids) = await (creditsResult, recommended)
        if Task.isCancelled { return }
        credits = loadedCredits

        var byID: [Int: VODItem] = [:]
        for item in catalog.movieIndex.all { byID[item.id] = item }
        var seen = Set<Int>([movie.id])
        var matches: [VODItem] = []
        for tmdbID in ids {
            for movieID in ReviewStore.shared.movieIDs(forTMDB: tmdbID) {
                guard let item = byID[movieID], seen.insert(movieID).inserted else { continue }
                matches.append(item)
                break   // one version per recommended film
            }
            if matches.count >= 15 { break }
        }
        similarMovies = matches
    }

    private func loadReviews() async {
        guard let tmdb = info?.tmdbID ?? movie.tmdbID else { return }
        if let cached = ReviewStore.shared.scores(tmdb: tmdb), !cached.isEmpty {
            reviews = cached
            return
        }
        reviews = await ReviewStore.shared.fetchNow(tmdb: tmdb)
    }

    private func findTrailer() async {
        guard trailerURL == nil else { return }
        // Already looked up before: start right away.
        if let cached = await TrailerService.shared.cachedTrailer(streamID: movie.id) {
            trailerURL = cached.url
            return
        }
        // The movie details carry the TMDb ID; wait for them (up to ~8 s).
        for _ in 0..<40 where info == nil {
            try? await Task.sleep(for: .milliseconds(200))
        }
        let id = movie.id
        let year = movie.year ?? info?.releaseYear.flatMap { Int($0.prefix(4)) }
        let title = movie.displayName
        let original = info?.originalName.map(CatalogParsing.cleanTitle)
        let tmdb = info?.tmdbID
        // Detached so leaving the page doesn't cancel the search; the result is cached for next time.
        let result = await Task.detached(priority: .userInitiated) {
            await TrailerService.shared.trailer(streamID: id, title: title, originalTitle: original,
                                                year: year, tmdbID: tmdb)
        }.value
        if Task.isCancelled { return }
        if result.note != "cached" {
            model.log("Trailer \(movie.displayName): \(result.note)")
        }
        if let url = result.url { trailerURL = url }
    }

    private func cycleBackdrops() async {
        backdropIndex = 0
        guard backdrops.count > 1 else { return }
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(12))
            if Task.isCancelled { return }
            withAnimation(.easeInOut(duration: 1.5)) {
                backdropIndex = (backdropIndex + 1) % backdrops.count
            }
        }
    }
}

/// Row of the "Available versions" list: white when focused, light highlight when selected.
private struct VersionRowStyle: ButtonStyle {
    let isSelected: Bool
    func makeBody(configuration: Configuration) -> some View {
        VersionRowBody(configuration: configuration, isSelected: isSelected)
    }
}

private struct VersionRowBody: View {
    let configuration: ButtonStyleConfiguration
    let isSelected: Bool
    @Environment(\.isFocused) private var isFocused

    var body: some View {
        configuration.label
            .padding(.horizontal, 22)
            .padding(.vertical, 14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .foregroundStyle(isFocused ? Color.black : Color.white)
            .background(
                RoundedRectangle(cornerRadius: 14)
                    .fill(isFocused ? Color.white : (isSelected ? Color.white.opacity(0.12) : Color.clear))
            )
            .scaleEffect(isFocused ? 1.02 : 1)
            .animation(.easeOut(duration: 0.15), value: isFocused)
    }
}

private struct VersionChipBody: View {
    let configuration: ButtonStyleConfiguration
    let isSelected: Bool
    @Environment(\.isFocused) private var isFocused

    var body: some View {
        configuration.label
            .padding(.horizontal, 20)
            .padding(.vertical, 10)
            .foregroundStyle(isFocused ? Color.black : Color.white.opacity(isSelected ? 1 : 0.7))
            .background(
                Capsule().fill(isFocused ? Color.white : (isSelected ? Color.white.opacity(0.25) : Color.white.opacity(0.08)))
            )
            .overlay(Capsule().stroke(Color.white.opacity(isSelected && !isFocused ? 0.8 : 0), lineWidth: 2))
            .scaleEffect(isFocused ? 1.06 : 1)
            .animation(.easeOut(duration: 0.15), value: isFocused)
    }
}
