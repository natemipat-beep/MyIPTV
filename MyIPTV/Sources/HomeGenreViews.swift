import SwiftUI

// MARK: - Home: genre shelf

/// One genre on the Home genres row, with how many movies it holds.
private struct GenreSummary: Identifiable {
    let name: String
    let count: Int
    var id: String { name }
}

/// Row of wide genre cards (pinned genres, then those with the most movies; 12 in all, hidden ones left out). Selecting one calls `onOpen` with the genre name.
struct HomeGenreShelf: View {
    let onOpen: (String) -> Void

    @Environment(CatalogStore.self) private var catalog
    @AppStorage(GenreChoices.pinnedKey(movies: true)) private var pinnedRaw = ""
    @AppStorage(GenreChoices.hiddenKey(movies: true)) private var hiddenRaw = ""

    var body: some View {
        let genres = topGenres
        VStack(alignment: .leading, spacing: 0) {
            SectionHeader(title: tr("Genres", "Genres"))
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: 40) {
                    ForEach(genres) { genre in
                        GenreCard(name: genre.name, count: genre.count) {
                            onOpen(genre.name)
                        }
                    }
                }
                .padding(.vertical, 30)
                .padding(.horizontal, 20)
            }
            .scrollClipDisabled()
        }
    }

    private var topGenres: [GenreSummary] {
        let byGenre = catalog.movieIndex.byGenre
        let names = catalog.movieIndex.genres
        let hidden = Set(GenreChoices.matching(hiddenRaw, in: names))
        let pinned = GenreChoices.matching(pinnedRaw, in: names).filter { !hidden.contains($0) }
        let others = byGenre
            .filter { !hidden.contains($0.key) && !pinned.contains($0.key) }
            .map { GenreSummary(name: $0.key, count: $0.value.count) }
            .sorted { a, b in
                if a.count != b.count { return a.count > b.count }
                return a.name.localizedCaseInsensitiveCompare(b.name) == .orderedAscending
            }
        let first = pinned.map { GenreSummary(name: $0, count: byGenre[$0]?.count ?? 0) }
        return Array((first + others).prefix(12))
    }
}

/// Wide focusable tile: genre name over a colour gradient, movie count below.
private struct GenreCard: View {
    let name: String
    let count: Int
    let action: () -> Void

    var body: some View {
        let colours = GenrePalette.colours(for: name)
        Button(action: action) {
            ZStack(alignment: .bottomLeading) {
                LinearGradient(colors: [colours.0, colours.1],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
                VStack(alignment: .leading, spacing: 6) {
                    Text(GenreNames.display(name))
                        .font(.system(size: 30, weight: .bold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                    Text(countText)
                        .font(.system(size: 22))
                        .foregroundStyle(.white.opacity(0.8))
                }
                .padding(24)
            }
            .frame(width: 300, height: 150)
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(.card)
    }

    private var countText: String {
        if count == 1 { return tr("1 movie", "1 film") }
        return tr("\(count) movies", "\(count) films")
    }
}

/// Eight pleasant gradient pairs. The pair for a genre is chosen from a stable hash of its name,
/// so a genre keeps the same colours across launches (Swift's hashValue is randomised per run).
private enum GenrePalette {
    static let pairs: [(Color, Color)] = [
        (GenrePalette.rgb(0x1E3A8A), GenrePalette.rgb(0x3B82F6)),   // blue
        (GenrePalette.rgb(0x581C87), GenrePalette.rgb(0xA855F7)),   // purple
        (GenrePalette.rgb(0x064E3B), GenrePalette.rgb(0x10B981)),   // green
        (GenrePalette.rgb(0x831843), GenrePalette.rgb(0xEC4899)),   // pink
        (GenrePalette.rgb(0x0E7490), GenrePalette.rgb(0x22D3EE)),   // teal
        (GenrePalette.rgb(0x3F3F46), GenrePalette.rgb(0x71717A)),   // slate
        (GenrePalette.rgb(0x713F12), GenrePalette.rgb(0xCA8A04)),   // amber
        (GenrePalette.rgb(0x14532D), GenrePalette.rgb(0x4D7C0F)),   // olive
    ]

    static func colours(for name: String) -> (Color, Color) {
        var hash: UInt32 = 2_166_136_261          // FNV-1a
        for byte in name.lowercased().utf8 {
            hash = (hash ^ UInt32(byte)) &* 16_777_619
        }
        return pairs[Int(hash % UInt32(pairs.count))]
    }

    private static func rgb(_ hex: UInt32) -> Color {
        Color(red: Double((hex >> 16) & 0xFF) / 255,
              green: Double((hex >> 8) & 0xFF) / 255,
              blue: Double(hex & 0xFF) / 255)
    }
}

// MARK: - Genre movies screen

/// Grid of every movie in one genre, newest first. Pushed from the Home genres row.
struct GenreMoviesView: View {
    let genre: String

    @AppStorage(PosterLayout.storageKey) private var postersPerRow = PosterLayout.defaultCount
    @Environment(AppModel.self) private var model
    @Environment(CatalogStore.self) private var catalog

    @State private var openMovie: VODItem?

    var body: some View {
        let movies = newestFirst
        let _ = ReviewStore.shared.version   // refresh poster scores as they arrive

        ZStack {
            AppBackground()

            ScrollView {
                VStack(alignment: .leading, spacing: 40) {
                    HStack(alignment: .firstTextBaseline) {
                        SectionHeader(title: GenreNames.display(genre))
                        Text(countText(movies.count))
                            .font(.title3)
                            .foregroundStyle(.secondary)
                        Spacer()
                    }

                    LazyVGrid(columns: PosterLayout.columns(postersPerRow), spacing: 50) {
                        ForEach(movies) { movie in
                            PosterCard(title: movie.displayName,
                                       imageURL: movie.posterURLValue,
                                       isWatched: model.isWatched(movie),
                                       criticScore: ReviewStore.shared.criticByMovie[movie.id]) {
                                openMovie = movie
                            }
                        }
                    }
                }
                .padding(.horizontal, 70)
                .padding(.vertical, 40)
            }
        }
        .navigationDestination(item: $openMovie) { movie in
            MovieDetailView(movie: movie)
        }
    }

    private var newestFirst: [VODItem] {
        (catalog.movieIndex.byGenre[genre] ?? []).sorted { a, b in
            let x = a.added ?? 0
            let y = b.added ?? 0
            return x != y ? x > y : a.id > b.id
        }
    }

    private func countText(_ count: Int) -> String {
        if count == 1 { return tr("1 movie", "1 film") }
        return tr("\(count) movies", "\(count) films")
    }
}

// MARK: - Home: channels with what's on now

/// Favourite and recent channels. Each card shows the programme on now with an orange-red progress bar.
struct HomeChannelsRow: View {
    let title: String
    let channels: [Channel]
    let onPlay: (Int) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SectionHeader(title: title)
            ScrollView(.horizontal) {
                LazyHStack(spacing: 48) {
                    ForEach(Array(channels.enumerated()), id: \.element.id) { index, channel in
                        HomeChannelCard(channel: channel) { onPlay(index) }
                            .frame(width: 340)
                    }
                }
                .padding(.vertical, 30)
                .padding(.horizontal, 20)
            }
            .scrollClipDisabled()
        }
    }
}

/// Same layout as ChannelCard, with the now-playing bar in orange-red.
private struct HomeChannelCard: View {
    let channel: Channel
    let onPlay: () -> Void

    @Environment(AppModel.self) private var model
    @Environment(EPGStore.self) private var epg

    var body: some View {
        Button(action: onPlay) {
            VStack(spacing: 0) {
                ZStack {
                    LinearGradient(colors: [Theme.cardTop, Theme.cardBottom],
                                   startPoint: .topLeading, endPoint: .bottomTrailing)
                    ChannelLogo(url: channel.iconURLValue)
                        .padding(28)

                    if model.isFavorite(channel) {
                        VStack {
                            HStack {
                                Spacer()
                                Image(systemName: "star.fill")
                                    .font(.system(size: 24))
                                    .foregroundStyle(.yellow)
                                    .padding(14)
                            }
                            Spacer()
                        }
                    }
                }
                .frame(height: 170)

                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 10) {
                        if let number = channel.number {
                            Text("\(number)")
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                        }
                        Text(channel.name)
                            .lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    .font(.system(size: 24, weight: .medium))

                    let now = epg.current(for: channel.id)
                    Text(now?.title ?? " ")
                        .font(.system(size: 20))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)

                    if let now {
                        HomeNowProgressBar(value: now.progress(at: Date()))
                    } else {
                        Color.clear.frame(height: 4)
                    }
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity, minHeight: 98, maxHeight: 98, alignment: .leading)
                .background(Color.black.opacity(0.45))
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(.card)
        .task {
            guard let client = model.client else { return }
            await epg.request(streamID: channel.id, client: client)
        }
        .contextMenu {
            Button {
                model.toggleFavorite(channel)
            } label: {
                if model.isFavorite(channel) {
                    Label(tr("Remove from Favorites", "Retirer des favoris"), systemImage: "star.slash")
                } else {
                    Label(tr("Add to Favorites", "Ajouter aux favoris"), systemImage: "star")
                }
            }
        }
    }
}

/// Thin orange-red bar showing how far through the current programme we are.
private struct HomeNowProgressBar: View {
    let value: Double
    private let tint = Color(red: 1, green: 0.33, blue: 0.2)

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.3))
                Capsule()
                    .fill(tint)
                    .frame(width: proxy.size.width * CGFloat(min(max(value, 0), 1)))
            }
        }
        .frame(height: 4)
    }
}
