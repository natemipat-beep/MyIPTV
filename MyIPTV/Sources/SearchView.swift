import SwiftUI

/// One search for everything: live channels, movies and series.
struct SearchView: View {
    @Environment(AppModel.self) private var model
    @Environment(CatalogStore.self) private var catalog
    @Environment(EPGStore.self) private var epg
    @Environment(LineupStore.self) private var lineup

    @State private var query = ""
    @State private var allChannels: [Channel] = []
    @State private var channelsLoaded = false
    @State private var channelResults: [Channel] = []
    @State private var movieResults: [VODItem] = []
    @State private var seriesResults: [SeriesItem] = []
    @State private var session: PlayingSession?
    @State private var openMovie: VODItem?
    @State private var openSeries: SeriesItem?

    // Ask Claude
    private enum ClaudeState {
        case idle
        case thinking
        case done(summary: String, suggestedMovies: [VODItem], suggestedSeries: [SeriesItem], matching: [VODItem])
        case failed(String)
    }
    @State private var claudeState: ClaudeState = .idle
    @State private var claudeTask: Task<Void, Never>?

    private static let limit = 40

    private var trimmed: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var hasQuery: Bool { trimmed.count >= 2 }
    private var claudeActive: Bool {
        if case .idle = claudeState { return false }
        return true
    }
    private var hasResults: Bool {
        !channelResults.isEmpty || !movieResults.isEmpty || !seriesResults.isEmpty
    }

    var body: some View {
        NavigationStack {
            ZStack {
                AppBackground()

                ScrollView {
                    VStack(alignment: .leading, spacing: 60) {
                        if !hasQuery {
                            message(tr("Type at least 2 letters", "Tapez au moins 2 lettres"))
                        } else if !hasResults && !claudeActive {
                            if trimmed.count >= 3 { claudeSection }
                            message(tr("No results", "Aucun résultat"))
                        } else {
                            let _ = ReviewStore.shared.version   // refresh poster scores as they arrive
                            if trimmed.count >= 3 { claudeSection }
                            if !channelResults.isEmpty { channelRow }
                            if !movieResults.isEmpty { movieRow }
                            if !seriesResults.isEmpty { seriesRow }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 60)
                    .padding(.vertical, 40)
                }
                .ignoresSafeArea(edges: .horizontal)
            }
            .searchable(text: $query, prompt: tr("Channels, movies, series", "Chaînes, films, séries"))
            .navigationDestination(item: $openMovie) { movie in
                MovieDetailView(movie: movie)
            }
            .navigationDestination(item: $openSeries) { series in
                SeriesDetailView(series: series)
            }
            .fullScreenCover(item: $session) { session in
                PlayerScreen(channels: session.channels, startIndex: session.startIndex)
                    .environment(epg)
                    .environment(lineup)
            }
            .task(id: query) { await runSearch() }
            .onChange(of: query) { _, _ in
                claudeTask?.cancel()
                claudeTask = nil
                claudeState = .idle
            }
        }
    }

    // MARK: Ask Claude

    @ViewBuilder
    private var claudeSection: some View {
        VStack(alignment: .leading, spacing: 40) {
            if !ClaudeSearch.hasKey {
                Text(tr("Add a Claude API key in Settings to search in plain words.",
                        "Ajoutez une clé API Claude dans les Réglages pour chercher en langage courant."))
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else {
                switch claudeState {
                case .idle:
                    askButton
                case .thinking:
                    HStack(spacing: 20) {
                        ProgressView()
                        Text(tr("Claude is thinking…", "Claude réfléchit…"))
                            .font(.title3)
                            .foregroundStyle(.secondary)
                    }
                case .failed(let error):
                    askButton
                    Text(error)
                        .font(.callout)
                        .foregroundStyle(Color.red.opacity(0.8))
                case .done(let summary, let suggestedMovies, let suggestedSeries, let matching):
                    if !summary.isEmpty {
                        Text(summary)
                            .font(.title3)
                            .italic()
                            .foregroundStyle(.secondary)
                    }
                    if !suggestedMovies.isEmpty || !suggestedSeries.isEmpty {
                        claudeRow(title: tr("Claude’s suggestions", "Suggestions de Claude"),
                                  movies: suggestedMovies, series: suggestedSeries)
                    }
                    if !matching.isEmpty {
                        claudeRow(title: tr("Matching your request", "Correspond à votre demande"),
                                  movies: matching, series: [])
                    }
                    if suggestedMovies.isEmpty && suggestedSeries.isEmpty && matching.isEmpty {
                        Text(tr("Nothing in your library matches.", "Rien dans votre bibliothèque ne correspond."))
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private var askButton: some View {
        Button {
            askClaude()
        } label: {
            Text(tr("✨ Ask Claude", "✨ Demander à Claude"))
                .font(.title3.weight(.semibold))
                .padding(.horizontal, 20)
        }
    }

    private func claudeRow(title: String, movies: [VODItem], series: [SeriesItem]) -> some View {
        VStack(alignment: .leading, spacing: 24) {
            SectionHeader(title: title)
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: 40) {
                    ForEach(movies) { movie in
                        PosterCard(title: movie.displayName,
                                   imageURL: movie.posterURLValue,
                                   isWatched: model.isWatched(movie),
                                   criticScore: ReviewStore.shared.criticByMovie[movie.id]) {
                            openMovie = movie
                        }
                        .frame(width: 240)
                    }
                    ForEach(series) { item in
                        PosterCard(title: item.displayName,
                                   imageURL: item.coverURLValue) {
                            openSeries = item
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

    private func askClaude() {
        let text = trimmed
        guard text.count >= 3, ClaudeSearch.hasKey else { return }
        claudeTask?.cancel()
        claudeState = .thinking
        let movieSnapshot = catalog.movieIndex.all
        let seriesSnapshot = catalog.seriesIndex.all
        let critic = ReviewStore.shared.criticByMovie
        let language = L10n.current
        claudeTask = Task {
            do {
                let plan = try await ClaudeSearch.interpret(text, language: language)
                let suggested = await Task.detached(priority: .userInitiated) {
                    ClaudeSearch.suggestions(plan: plan, movies: movieSnapshot, series: seriesSnapshot)
                }.value
                let matching = await ClaudeSearch.filtered(plan: plan, movies: movieSnapshot, critic: critic)
                if Task.isCancelled { return }
                claudeState = .done(summary: plan.summary,
                                    suggestedMovies: suggested.movies,
                                    suggestedSeries: suggested.series,
                                    matching: matching)
            } catch {
                if Task.isCancelled || (error as? URLError)?.code == .cancelled { return }
                claudeState = .failed(error.localizedDescription)
            }
        }
    }

    // MARK: Rows

    private func message(_ text: String) -> some View {
        Text(text)
            .font(.title2)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, minHeight: 400)
    }

    private var channelRow: some View {
        VStack(alignment: .leading, spacing: 24) {
            SectionHeader(title: tr("Live TV", "Télé en direct"))
            ScrollView(.horizontal) {
                LazyHStack(spacing: 48) {
                    ForEach(Array(channelResults.enumerated()), id: \.element.id) { index, channel in
                        ChannelCard(channel: channel) {
                            session = PlayingSession(channels: channelResults, startIndex: index)
                        }
                        .frame(width: 340)
                    }
                }
                .padding(.vertical, 40)
                .padding(.horizontal, 20)
            }
            .scrollClipDisabled()
        }
    }

    private var movieRow: some View {
        VStack(alignment: .leading, spacing: 24) {
            SectionHeader(title: tr("Movies", "Films"))
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: 40) {
                    ForEach(movieResults) { movie in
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

    private var seriesRow: some View {
        VStack(alignment: .leading, spacing: 24) {
            SectionHeader(title: tr("Series", "Séries"))
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: 40) {
                    ForEach(seriesResults) { series in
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

    // MARK: Search

    private func runSearch() async {
        let text = trimmed
        guard text.count >= 2 else {
            channelResults = []
            movieResults = []
            seriesResults = []
            return
        }
        // Debounce: typing again cancels this task during the sleep.
        try? await Task.sleep(nanoseconds: 300_000_000)
        if Task.isCancelled { return }

        if !channelsLoaded, let client = model.client {
            channelsLoaded = true
            if let loaded = try? await client.liveStreams(categoryID: nil) {
                allChannels = loaded
            } else {
                channelsLoaded = false
            }
            if Task.isCancelled { return }
        }

        let channelSnapshot = allChannels
        let movieSnapshot = catalog.movieIndex.all
        let seriesSnapshot = catalog.seriesIndex.all
        let limit = Self.limit

        let result = await Task.detached(priority: .userInitiated) { () -> ([Channel], [VODItem], [SeriesItem]) in
            let words = SearchView.fold(text).split(separator: " ").map(String.init)
            let c = SearchView.match(channelSnapshot, words: words, limit: limit) { $0.name }
            let m = SearchView.match(movieSnapshot, words: words, limit: limit) { $0.displayName }
            let s = SearchView.match(seriesSnapshot, words: words, limit: limit) { $0.displayName }
            return (c, m, s)
        }.value

        if Task.isCancelled { return }
        channelResults = result.0
        movieResults = result.1
        seriesResults = result.2
    }

    nonisolated static func fold(_ s: String) -> String {
        s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
    }

    /// All words must appear; titles starting with the query rank first.
    nonisolated static func match<T>(_ items: [T], words: [String], limit: Int,
                                     title: (T) -> String) -> [T] {
        guard let first = words.first else { return [] }
        var starts: [T] = []
        var contains: [T] = []
        for item in items {
            let name = fold(title(item))
            guard words.allSatisfy({ name.contains($0) }) else { continue }
            if name.hasPrefix(first) {
                starts.append(item)
                if starts.count >= limit { break }
            } else if contains.count < limit {
                contains.append(item)
            }
        }
        return Array((starts + contains).prefix(limit))
    }
}
