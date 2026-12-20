import SwiftUI

/// Apple TV–style movie page: moving backdrop, title, details, badges and action buttons.
struct MovieDetailView: View {
    let movie: VODItem

    @Environment(AppModel.self) private var model
    @Environment(CatalogStore.self) private var catalog
    @Environment(\.openURL) private var openURL

    @State private var info: MovieInfo?
    @State private var playback: OnDemandPlayback?
    @State private var showTrailerHint = false
    @State private var backdropIndex = 0
    @State private var zoom: CGFloat = 1.0

    // MARK: Derived values

    private var backdrops: [URL] { info?.backdropURLs ?? [] }
    private var posterURL: URL? { info?.posterURL ?? movie.posterURLValue }

    private var genres: [String] {
        (info?.genre ?? "")
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    private var typeLine: String { "Movie" }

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

            HStack(alignment: .bottom, spacing: 60) {
                mainColumn
                    .frame(maxWidth: 1000, alignment: .leading)

                Spacer(minLength: 0)

                creditsColumn
                    .frame(width: 520, alignment: .leading)
            }
            .padding(.horizontal, 90)
            .padding(.bottom, 70)
        }
        .ignoresSafeArea()
        .toolbar(.hidden, for: .tabBar)
        .task { await loadInfo() }
        .task(id: backdrops.count) { await cycleBackdrops() }
        .fullScreenCover(item: $playback) { item in
            OnDemandPlayerScreen(title: item.title, url: item.url, onFinished: {
                model.setWatched(movie, true)
            })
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
            Text(movie.name)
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

            if let plot = info?.plot {
                Text(plot)
                    .font(.system(size: 28))
                    .lineLimit(4)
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

            if showTrailerHint {
                Text("Install the YouTube app to watch trailers.")
                    .font(.system(size: 24))
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var buttonRow: some View {
        HStack(spacing: 24) {
            Button {
                play()
            } label: {
                Label("Play", systemImage: "play.fill")
            }

            if let id = info?.trailerYouTubeID {
                Button {
                    openTrailer(id)
                } label: {
                    Label("Trailer", systemImage: "film")
                }
            }

            Button {
                model.toggleFavorite(movie: movie)
            } label: {
                if model.isFavorite(movie: movie) {
                    Label("In Favourites", systemImage: "heart.fill")
                } else {
                    Label("Add to Favourites", systemImage: "heart")
                }
            }

            Button {
                model.toggleWatched(movie)
            } label: {
                if model.isWatched(movie) {
                    Label("Watched", systemImage: "checkmark.circle.fill")
                } else {
                    Label("Mark as Watched", systemImage: "checkmark.circle")
                }
            }
        }
    }

    // MARK: Credits column

    private var creditsColumn: some View {
        VStack(alignment: .leading, spacing: 18) {
            if let cast = info?.cast {
                (Text("Starring ").foregroundColor(.secondary) + Text(cast).bold())
                    .font(.system(size: 24))
                    .lineLimit(3)
            }
            if let director = info?.director {
                (Text("Director ").foregroundColor(.secondary) + Text(director).bold())
                    .font(.system(size: 24))
                    .lineLimit(3)
            }
        }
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

    private func play() {
        guard let url = model.client?.movieURL(for: movie) else {
            model.log("No playback URL for \(movie.name)")
            return
        }
        playback = OnDemandPlayback(title: movie.name, url: url)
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
