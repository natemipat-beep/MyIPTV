import SwiftUI

/// Banner at the top of Home: first what the user is watching, then the newest movies in turn
/// (with an optional trailer playing behind the text).
struct HomeHeroView: View {
    let watching: ContinueItem?
    let movies: [VODItem]
    let onResume: (ContinueItem) -> Void
    let onOpen: (ContinueItem) -> Void
    let onPlay: (VODItem) -> Void
    let onMoreInfo: (VODItem) -> Void

    @AppStorage("ui.showButtonLabels") private var showButtonLabels = false
    @AppStorage("ui.autoplayTrailers") private var autoplayTrailers = true
    @AppStorage("ui.trailerSound") private var trailerSound = false
    @Environment(AppModel.self) private var model
    @Environment(CatalogStore.self) private var catalog

    /// From the very top of the screen.
    private static let height: CGFloat = 580
    /// The picture keeps its shape (16:9) on the right, so that nothing of it is cut off.
    private static let pictureWidth: CGFloat = height * 16 / 9

    private enum HeroButton: Hashable { case play, more }

    private enum Slide: Identifiable {
        case watching(ContinueItem)
        case movie(VODItem)

        var id: String {
            switch self {
            case .watching(let item): return "w-\(item.entry.key)"
            case .movie(let movie): return "m-\(movie.id)"
            }
        }

        /// The new movie shown (nil for the item being watched).
        var newMovie: VODItem? {
            if case .movie(let movie) = self { return movie }
            return nil
        }
    }

    @FocusState private var focus: HeroButton?

    @State private var index = 0
    @State private var infos: [Int: MovieInfo] = [:]
    @State private var trailerURLs: [Int: URL] = [:]
    @State private var finishedTrailers: Set<Int> = []
    @State private var trailerVisible = false
    @State private var isVisible = false
    /// Wide pictures of the series being watched.
    @State private var seriesBackdrops: [Int: URL] = [:]

    private var slides: [Slide] {
        let first = watching.map { [Slide.watching($0)] } ?? []
        return first + movies.map { Slide.movie($0) }
    }

    private var current: Slide? {
        let slides = self.slides
        guard !slides.isEmpty else { return nil }
        return slides[min(index, slides.count - 1)]
    }

    private var rotationKey: String {
        "\(index)-\(focus != nil)-\(trailerVisible)-\(isVisible)-\(slides.count)"
    }

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            Color.black

            if let slide = current {
                backdropLayer(for: slide)
                    .id(slide.id)
                    .transition(.opacity)

                if let movie = slide.newMovie { trailerLayer(for: movie) }

                LinearGradient(colors: [.black.opacity(0.85), .clear],
                               startPoint: .leading, endPoint: UnitPoint(x: 0.75, y: 0.5))
                    .allowsHitTesting(false)
                LinearGradient(colors: [.clear, .black.opacity(0.9)],
                               startPoint: UnitPoint(x: 0.5, y: 0.5), endPoint: .bottom)
                    .allowsHitTesting(false)

                VStack(alignment: .leading, spacing: 24) {
                    textColumn(for: slide)
                        .id("text-\(slide.id)")
                        .transition(.opacity)
                    // Kept from one slide to the next, so the remote never loses its place.
                    buttons(for: slide)
                }
                .padding(.horizontal, 60)
                .padding(.bottom, 44)

                HomeClock()
                    .shadow(color: .black.opacity(0.8), radius: 6)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                    .padding(.horizontal, 60)
                    .padding(.top, 48)
                    .allowsHitTesting(false)

                if slides.count > 1 {
                    pageDots
                        .frame(maxWidth: .infinity, alignment: .trailing)
                        .padding(.horizontal, 60)
                        .padding(.bottom, 60)
                        .allowsHitTesting(false)
                }
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: Self.height)
        .clipped()
        .focusSection()
        .ignoresSafeArea(edges: .horizontal)
        .onAppear { isVisible = true }
        .onDisappear { isVisible = false }
        .task(id: current?.id) {
            guard let slide = current else { return }
            switch slide {
            case .movie(let movie):
                await loadInfo(movie)
                if autoplayTrailers { await findTrailer(movie) }
            case .watching(let item):
                if let movie = item.entry.makeMovie() {
                    await loadInfo(movie)
                } else {
                    await loadBackdrop(of: item)
                }
            }
        }
        // Back from a player: shows what was just watched.
        .onChange(of: watching?.entry.key) {
            trailerVisible = false
            index = 0
        }
        .task(id: rotationKey) { await rotate() }
    }

    // MARK: Layers

    /// The whole picture at the right of the banner, fading to black under the text.
    private func pictureArea<Picture: View>(_ picture: Picture) -> some View {
        Color.clear
            .overlay(alignment: .topTrailing) {
                picture
                    .frame(width: Self.pictureWidth, height: Self.height, alignment: .top)
                    .clipped()
                    .overlay(alignment: .leading) {
                        LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing)
                            .frame(width: Self.pictureWidth * 0.4)
                    }
            }
    }

    private func backdropLayer(for slide: Slide) -> some View {
        let backdrop: URL?
        let poster: URL?
        switch slide {
        case .movie(let movie):
            backdrop = infos[movie.id]?.backdropURLs.first
            poster = infos[movie.id]?.posterURL ?? movie.posterURLValue
        case .watching(let item):
            backdrop = item.entry.movieID.flatMap { infos[$0]?.backdropURLs.first }
                ?? item.entry.seriesID.flatMap { seriesBackdrops[$0] }
            poster = item.entry.posterImageURL
        }
        return Color.clear
            .overlay {
                if let backdrop {
                    pictureArea(
                        CachedAsyncImage(url: backdrop, maxWidth: 1920) { image in
                            image.resizable().scaledToFill()
                        } placeholder: {
                            Color.clear
                        }
                    )
                } else {
                    CachedAsyncImage(url: poster, maxWidth: 1000) { image in
                        image.resizable().scaledToFill().blur(radius: 30)
                    } placeholder: {
                        Color.clear
                    }
                }
            }
            .clipped()
    }

    @ViewBuilder
    private func trailerLayer(for movie: VODItem) -> some View {
        if autoplayTrailers, isVisible, let url = trailerURLs[movie.id],
           !finishedTrailers.contains(movie.id) {
            pictureArea(BackgroundTrailerView(
                url: url,
                isActive: isVisible,
                withSound: trailerSound,
                onReady: { withAnimation(.easeIn(duration: 1.2)) { trailerVisible = true } },
                onEnded: {
                    withAnimation(.easeOut(duration: 1.0)) { trailerVisible = false }
                    finishedTrailers.insert(movie.id)
                    advance()
                }))
            .id("trailer-\(movie.id)")
            .opacity(trailerVisible ? 1 : 0)
            .allowsHitTesting(false)
        }
    }

    private func textColumn(for slide: Slide) -> some View {
        let kicker: String
        let title: String
        let meta: String
        var plot: String?
        switch slide {
        case .watching(let item):
            kicker = item.isNext ? tr("Next episode", "Épisode suivant") : tr("Continue Watching", "Continuer à regarder")
            title = item.title
            // The time left is on the button when resuming.
            meta = [item.code, item.entry.makeEpisode()?.shortTitle, item.isNext ? item.timeText : nil]
                .compactMap { $0 }.joined(separator: " · ")
        case .movie(let movie):
            kicker = tr("New movie", "Nouveau film")
            title = movie.displayName
            meta = metaLine(for: movie)
            plot = infos[movie.id]?.plot
        }
        return VStack(alignment: .leading, spacing: 12) {
            Text(kicker)
                .font(.system(size: 24, weight: .semibold))
                .foregroundStyle(.white.opacity(0.75))
            Text(title)
                .font(.system(size: 64, weight: .heavy))
                .lineLimit(1)
                .minimumScaleFactor(0.5)
            if !meta.isEmpty {
                Text(meta)
                    .font(.system(size: 26, weight: .medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            if let plot, !plot.isEmpty {
                Text(plot)
                    .font(.system(size: 26))
                    .lineLimit(2)
                    .frame(maxWidth: 1000, alignment: .leading)
            }
        }
        .frame(maxWidth: 1100, alignment: .leading)
    }

    private func playText(for slide: Slide) -> String {
        guard case .watching(let item) = slide, !item.isNext else { return tr("Play", "Lecture") }
        return [tr("Resume", "Reprendre"), item.timeText].compactMap { $0 }.joined(separator: " · ")
    }

    private func buttons(for slide: Slide) -> some View {
        HStack(spacing: 24) {
            Button {
                switch slide {
                case .watching(let item): onResume(item)
                case .movie(let movie): onPlay(movie)
                }
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: "play.fill")
                    Text(playText(for: slide))
                }
            }
            .focused($focus, equals: .play)

            Button {
                switch slide {
                case .watching(let item): onOpen(item)
                case .movie(let movie): onMoreInfo(movie)
                }
            } label: {
                Label(tr("More Info", "Plus d’infos"), systemImage: "info.circle")
            }
            .labelStyle(DetailButtonLabelStyle(showTitle: showButtonLabels))
            .focused($focus, equals: .more)
        }
    }

    private var pageDots: some View {
        HStack(spacing: 10) {
            ForEach(0..<slides.count, id: \.self) { i in
                Circle()
                    .fill(i == index ? Color.white : Color.white.opacity(0.35))
                    .frame(width: 12, height: 12)
            }
        }
    }

    // MARK: Helpers

    private func metaLine(for movie: VODItem) -> String {
        var parts: [String] = []
        if let year = infos[movie.id]?.releaseYear, !year.isEmpty {
            parts.append(String(year.prefix(4)))
        } else if let year = movie.year {
            parts.append(String(year))
        }
        let genres = GenreNames.localized(infos[movie.id]?.genre)
        if !genres.isEmpty { parts.append(genres.prefix(3).joined(separator: ", ")) }
        return parts.joined(separator: " · ")
    }

    private func advance() {
        let count = slides.count
        guard count > 1 else { return }
        withAnimation(.easeInOut(duration: 1.0)) {
            trailerVisible = false
            index = (min(index, count - 1) + 1) % count
        }
    }

    private func rotate() async {
        guard isVisible, focus == nil, !trailerVisible, slides.count > 1 else { return }
        try? await Task.sleep(for: .seconds(12))
        if Task.isCancelled { return }
        advance()
    }

    private func loadBackdrop(of item: ContinueItem) async {
        guard let id = item.entry.seriesID, seriesBackdrops[id] == nil, let client = model.client,
              let detail = try? await client.seriesDetail(seriesID: id) else { return }
        seriesBackdrops[id] = detail.backdropURLs.first
    }

    private func loadInfo(_ movie: VODItem) async {
        guard infos[movie.id] == nil, let client = model.client else { return }
        do {
            let loaded = try await client.movieInfo(for: movie)
            infos[movie.id] = loaded
            catalog.record(movie: movie, info: loaded)
        } catch {
            model.log("Hero info error (\(movie.name)): \(error.localizedDescription)")
        }
    }

    private func findTrailer(_ movie: VODItem) async {
        guard trailerURLs[movie.id] == nil else { return }
        if let cached = await TrailerService.shared.cachedTrailer(streamID: movie.id) {
            if let url = cached.url { trailerURLs[movie.id] = url }
            return
        }
        let info = infos[movie.id]
        let id = movie.id
        let year = movie.year ?? info?.releaseYear.flatMap { Int($0.prefix(4)) }
        let title = movie.displayName
        let original = info?.originalName.map(CatalogParsing.cleanTitle)
        let tmdb = info?.tmdbID
        let result = await Task.detached(priority: .userInitiated) {
            await TrailerService.shared.trailer(streamID: id, title: title, originalTitle: original,
                                                year: year, tmdbID: tmdb)
        }.value
        if Task.isCancelled { return }
        if let url = result.url { trailerURLs[movie.id] = url }
    }
}
