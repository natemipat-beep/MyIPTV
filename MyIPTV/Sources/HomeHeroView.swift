import SwiftUI

/// Apple TV–style hero banner at the top of Home: rotating backdrops of the newest movies,
/// optional trailer playing behind the text, Play / More Info buttons.
struct HomeHeroView: View {
    let movies: [VODItem]
    let onPlay: (VODItem) -> Void
    let onMoreInfo: (VODItem) -> Void

    @AppStorage("ui.showButtonLabels") private var showButtonLabels = false
    @AppStorage("ui.autoplayTrailers") private var autoplayTrailers = true
    @AppStorage("ui.trailerSound") private var trailerSound = false
    @Environment(AppModel.self) private var model
    @Environment(CatalogStore.self) private var catalog

    private enum HeroButton: Hashable { case play, more }

    @FocusState private var focus: HeroButton?

    @State private var index = 0
    @State private var infos: [Int: MovieInfo] = [:]
    @State private var trailerURLs: [Int: URL] = [:]
    @State private var finishedTrailers: Set<Int> = []
    @State private var trailerVisible = false
    @State private var isVisible = false

    private var current: VODItem? {
        guard !movies.isEmpty else { return nil }
        return movies[min(index, movies.count - 1)]
    }

    private var rotationKey: String {
        "\(index)-\(focus != nil)-\(trailerVisible)-\(isVisible)-\(movies.count)"
    }

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            Color.black

            if let movie = current {
                backdropLayer(for: movie)
                    .id(movie.id)
                    .transition(.opacity)

                trailerLayer(for: movie)

                LinearGradient(colors: [.black.opacity(0.85), .clear],
                               startPoint: .leading, endPoint: .trailing)
                    .allowsHitTesting(false)
                LinearGradient(colors: [.clear, .black.opacity(0.9)],
                               startPoint: .top, endPoint: .bottom)
                    .allowsHitTesting(false)

                textColumn(for: movie)
                    .id("text-\(movie.id)")
                    .transition(.opacity)
                    .padding(.horizontal, 60)
                    .padding(.bottom, 50)

                if movies.count > 1 {
                    pageDots
                        .frame(maxWidth: .infinity, alignment: .trailing)
                        .padding(.horizontal, 60)
                        .padding(.bottom, 60)
                        .allowsHitTesting(false)
                }
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: 620)
        .clipped()
        .focusSection()
        .ignoresSafeArea(edges: .horizontal)
        .onAppear { isVisible = true }
        .onDisappear { isVisible = false }
        .task(id: current?.id) {
            guard let movie = current else { return }
            await loadInfo(movie)
            if autoplayTrailers { await findTrailer(movie) }
        }
        .task(id: rotationKey) { await rotate() }
    }

    // MARK: Layers

    private func backdropLayer(for movie: VODItem) -> some View {
        let info = infos[movie.id]
        let backdrop = info?.backdropURLs.first
        let poster = info?.posterURL ?? movie.posterURLValue
        return Color.clear
            .overlay {
                if let backdrop {
                    CachedAsyncImage(url: backdrop, maxWidth: 1920) { image in
                        image.resizable().scaledToFill()
                    } placeholder: {
                        Color.clear
                    }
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
            BackgroundTrailerView(
                url: url,
                isActive: isVisible,
                withSound: trailerSound,
                onReady: { withAnimation(.easeIn(duration: 1.2)) { trailerVisible = true } },
                onEnded: {
                    withAnimation(.easeOut(duration: 1.0)) { trailerVisible = false }
                    finishedTrailers.insert(movie.id)
                    advance()
                })
            .id("trailer-\(movie.id)")
            .opacity(trailerVisible ? 1 : 0)
            .allowsHitTesting(false)
        }
    }

    private func textColumn(for movie: VODItem) -> some View {
        let info = infos[movie.id]
        return VStack(alignment: .leading, spacing: 18) {
            Text(movie.displayName)
                .font(.system(size: 72, weight: .heavy))
                .lineLimit(2)
                .minimumScaleFactor(0.6)

            let meta = metaLine(for: movie)
            if !meta.isEmpty {
                Text(meta)
                    .font(.system(size: 26, weight: .medium))
                    .foregroundStyle(.secondary)
            }

            if let plot = info?.plot, !plot.isEmpty {
                Text(plot)
                    .font(.system(size: 28))
                    .lineLimit(2)
                    .frame(maxWidth: 1000, alignment: .leading)
            }

            HStack(spacing: 24) {
                Button {
                    onPlay(movie)
                } label: {
                    Label(tr("Play", "Lecture"), systemImage: "play.fill")
                }
                .focused($focus, equals: .play)

                Button {
                    onMoreInfo(movie)
                } label: {
                    Label(tr("More Info", "Plus d’infos"), systemImage: "info.circle")
                }
                .focused($focus, equals: .more)
            }
            .labelStyle(DetailButtonLabelStyle(showTitle: showButtonLabels))
            .padding(.top, 8)
        }
        .frame(maxWidth: 1100, alignment: .leading)
    }

    private var pageDots: some View {
        HStack(spacing: 10) {
            ForEach(0..<movies.count, id: \.self) { i in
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
        let genres = (infos[movie.id]?.genre ?? "")
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        if !genres.isEmpty { parts.append(genres.prefix(3).joined(separator: ", ")) }
        return parts.joined(separator: " · ")
    }

    private func advance() {
        guard movies.count > 1 else { return }
        withAnimation(.easeInOut(duration: 1.0)) {
            trailerVisible = false
            index = (min(index, movies.count - 1) + 1) % movies.count
        }
    }

    private func rotate() async {
        guard isVisible, focus == nil, !trailerVisible, movies.count > 1 else { return }
        try? await Task.sleep(for: .seconds(12))
        if Task.isCancelled { return }
        advance()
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
