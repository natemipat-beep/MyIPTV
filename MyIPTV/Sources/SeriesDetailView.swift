import SwiftUI

/// A series page, laid out like the movie page: full-screen picture, title and summary, a button that
/// continues where you are, then the seasons and a row of episodes.
struct SeriesDetailView: View {
    let series: SeriesItem

    @AppStorage("ui.showButtonLabels") private var showButtonLabels = false
    @Environment(AppModel.self) private var model
    @Environment(PlaybackProgressStore.self) private var progress

    private enum Field: Hashable {
        case main
        case favorite
        case season(Int)
        case episode(String)
    }

    @State private var detail: SeriesDetail?
    @State private var season: Int?
    @State private var isLoading = false
    @State private var errorMessage: String?
    @State private var playback: OnDemandPlayback?
    /// Episode the player was opened on, to notice when it moved on to another one.
    @State private var openedEpisodeID: String?
    /// The episode under the remote; its summary stays shown when focus goes back up.
    @State private var lastEpisodeID: String?
    /// Changed to bring the next episode into view.
    @State private var scrollRequest = 0
    @FocusState private var focus: Field?

    private var history: SeriesHistory { model.history(ofSeries: series.id) }

    private func entry(_ episode: Episode) -> PlaybackEntry? { progress.entry(for: "e\(episode.id)") }

    private var nextUp: SeriesNextUp? {
        guard let detail else { return nil }
        return SeriesNextUp.find(in: detail.orderedEpisodes, history: history, entry: entry)
    }

    private var episodes: [Episode] {
        guard let detail, let season else { return [] }
        return detail.episodesBySeason[season] ?? []
    }

    var body: some View {
        let nextUp = self.nextUp
        ZStack(alignment: .bottomLeading) {
            background

            UITestMarker(id: "series.detail")   // invisible, UI tests only

            VStack(alignment: .leading, spacing: 0) {
                Spacer(minLength: 0)
                header
                buttons(nextUp)
                    .padding(.top, 26)
                    .padding(.bottom, 30)
                    .focusSection()
                if let detail {
                    if episodes.isEmpty {
                        Text(tr("No episodes found.", "Aucun épisode trouvé."))
                            .foregroundStyle(.secondary)
                    } else {
                        seasonRow(detail)
                            .focusSection()
                        episodeRow(nextUp)
                            .focusSection()
                        episodeSummary(nextUp)
                    }
                } else if let errorMessage {
                    ErrorStateView(message: errorMessage) { Task { await load() } }
                        .frame(maxWidth: .infinity)
                }
            }
            .padding(.horizontal, 90)
            .padding(.vertical, 50)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
        }
        .ignoresSafeArea()
        .task {
            if detail == nil { await load() }
        }
        .onChange(of: focus) { _, new in
            if case .episode(let id) = new { lastEpisodeID = id }
        }
        .onChange(of: playback?.id) { _, id in
            if id == nil { returnedFromPlayer() }
        }
        .fullScreenCover(item: $playback) { item in
            OnDemandPlayerScreen(item)
                .environment(model)
                .environment(progress)
        }
    }

    // MARK: Background

    private var background: some View {
        ZStack {
            Color.black
            Color.clear
                .overlay {
                    if let url = detail?.backdropURLs.first {
                        CachedAsyncImage(url: url, maxWidth: 1920) { image in
                            image.resizable().scaledToFill()
                        } placeholder: {
                            blurredCover
                        }
                    } else {
                        blurredCover
                    }
                }
                .clipped()
            LinearGradient(colors: [.black.opacity(0.85), .black.opacity(0.1)],
                           startPoint: .leading, endPoint: .trailing)
            LinearGradient(colors: [.black.opacity(0.1), .black.opacity(0.95)],
                           startPoint: .top, endPoint: UnitPoint(x: 0.5, y: 0.75))
        }
    }

    private var blurredCover: some View {
        CachedAsyncImage(url: series.coverURLValue) { image in
            image.resizable().scaledToFill().blur(radius: 30)
        } placeholder: {
            Color.black
        }
    }

    // MARK: Title and summary

    private var metaLine: String {
        var parts: [String] = []
        if let year = series.year ?? detail?.year { parts.append(String(year)) }
        let genres = GenreNames.localized(series.genres.isEmpty ? detail?.genre : series.genres.joined(separator: ","))
        if !genres.isEmpty { parts.append(genres.prefix(3).joined(separator: ", ")) }
        let count = detail?.seasons.filter { $0 > 0 }.count ?? 0
        if count == 1 { parts.append(tr("1 season", "1 saison")) }
        if count > 1 { parts.append(tr("\(count) seasons", "\(count) saisons")) }
        return parts.joined(separator: " · ")
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(series.displayName)
                .font(.system(size: 68, weight: .heavy))
                .lineLimit(1)
                .minimumScaleFactor(0.5)
            if !metaLine.isEmpty {
                Text(metaLine)
                    .font(.system(size: 26, weight: .medium))
                    .foregroundStyle(.secondary)
            }
            if let plot = detail?.plot ?? series.plot, !plot.isEmpty {
                // Smaller text for a long summary, so it fits above the episodes.
                Text(plot)
                    .font(.system(size: plot.count > 650 ? 20 : plot.count > 420 ? 22 : 26))
                    .lineLimit(plot.count > 420 ? 7 : 5)
                    .frame(maxWidth: 1150, alignment: .leading)
            }
        }
    }

    // MARK: Buttons

    private func mainLabel(_ nextUp: SeriesNextUp?) -> String {
        guard let nextUp else {
            return isLoading ? tr("Loading…", "Chargement…") : tr("Play", "Lecture")
        }
        let code = nextUp.episode.code
        switch nextUp.kind {
        case .resume(let left):
            let minutes = max(left / 60_000, 1)
            return tr("Resume \(code) · \(minutes) min left", "Reprendre \(code) · \(minutes) min restantes")
        case .play:
            return tr("Play \(code)", "Lire \(code)")
        }
    }

    private func buttons(_ nextUp: SeriesNextUp?) -> some View {
        HStack(spacing: 24) {
            // Always there, even while loading: the remote lands on it.
            Button {
                if let nextUp { play(nextUp.episode, startOver: false) }
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: "play.fill")
                    Text(mainLabel(nextUp))
                }
            }
            .focused($focus, equals: .main)

            Button {
                model.toggleFavorite(series: series)
            } label: {
                if model.isFavorite(series: series) {
                    Label(tr("In Favourites", "Dans les favoris"), systemImage: "heart.fill")
                } else {
                    Label(tr("Add to Favourites", "Ajouter aux favoris"), systemImage: "heart")
                }
            }
            .labelStyle(DetailButtonLabelStyle(showTitle: showButtonLabels))
            .focused($focus, equals: .favorite)

            Spacer(minLength: 0)
        }
    }

    // MARK: Seasons

    private func seasonTitle(_ number: Int) -> String {
        number == 0 ? tr("Specials", "Épisodes spéciaux") : tr("Season \(number)", "Saison \(number)")
    }

    private func seasonRow(_ detail: SeriesDetail) -> some View {
        let watched = history.watched
        let seen = episodes.filter { watched.contains($0.id) }.count
        return HStack(spacing: 30) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 14) {
                    ForEach(detail.seasons, id: \.self) { number in
                        let list = detail.episodesBySeason[number] ?? []
                        let isDone = !list.isEmpty && list.allSatisfy { watched.contains($0.id) }
                        Button {
                            season = number
                            lastEpisodeID = nil
                        } label: {
                            HStack(spacing: 10) {
                                Text(seasonTitle(number))
                                if isDone { Image(systemName: "checkmark.circle.fill") }
                            }
                        }
                        .buttonStyle(SidebarButtonStyle(isSelected: season == number))
                        .fixedSize()
                        .focused($focus, equals: .season(number))
                        .contextMenu {
                            Button {
                                mark(list, watched: !isDone)
                            } label: {
                                Label(isDone ? tr("Mark season as unwatched", "Marquer la saison comme non vue")
                                             : tr("Mark season as watched", "Marquer la saison comme vue"),
                                      systemImage: isDone ? "circle" : "checkmark.circle")
                            }
                        }
                    }
                }
                .padding(.vertical, 8)
            }
            .scrollClipDisabled()

            Text(tr("\(seen) of \(episodes.count) watched", "\(seen) sur \(episodes.count) vus"))
                .font(.system(size: 24))
                .foregroundStyle(.secondary)
                .fixedSize()
        }
    }

    // MARK: Episodes

    private func episodeRow(_ nextUp: SeriesNextUp?) -> some View {
        let watched = history.watched
        return ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 36) {
                    ForEach(episodes) { episode in
                        card(episode, isWatched: watched.contains(episode.id))
                            .id(episode.id)
                    }
                }
                .padding(.vertical, 24)
            }
            .scrollClipDisabled()
            .onAppear { showNext(nextUp, proxy) }
            .onChange(of: scrollRequest) { showNext(nextUp, proxy) }
        }
        .frame(height: 314)
        // Another season starts from its own first (or next) episode.
        .id(season)
    }

    private func showNext(_ nextUp: SeriesNextUp?, _ proxy: ScrollViewProxy) {
        guard let nextUp, nextUp.episode.season == season else { return }
        // After the row is laid out.
        DispatchQueue.main.async { proxy.scrollTo(nextUp.episode.id, anchor: .leading) }
    }

    private func card(_ episode: Episode, isWatched: Bool) -> some View {
        let saved = entry(episode)
        return EpisodeCard(episode: episode,
                           isWatched: isWatched,
                           isFocused: focus == .episode(episode.id),
                           saved: saved) {
            play(episode, startOver: false)
        }
        .focused($focus, equals: .episode(episode.id))
        .contextMenu {
            if saved != nil {
                Button {
                    play(episode, startOver: true)
                } label: {
                    Label(tr("Start Over", "Recommencer"), systemImage: "arrow.counterclockwise")
                }
            }
            Button {
                mark([episode], watched: !isWatched)
            } label: {
                Label(isWatched ? tr("Mark as unwatched", "Marquer comme non vu")
                                : tr("Mark as watched", "Marquer comme vu"),
                      systemImage: isWatched ? "circle" : "checkmark.circle")
            }
            Button {
                markUpTo(episode)
            } label: {
                Label(tr("Watched up to here", "Vu jusqu’ici"), systemImage: "checkmark.circle.fill")
            }
        }
    }

    /// Title and summary of the episode under the remote (or of the next one to watch).
    @ViewBuilder
    private func episodeSummary(_ nextUp: SeriesNextUp?) -> some View {
        let shown = episodes.first { $0.id == lastEpisodeID }
            ?? episodes.first { $0.id == nextUp?.episode.id }
            ?? episodes.first
        VStack(alignment: .leading, spacing: 6) {
            if let shown {
                Text([shown.code, shown.shortTitle].compactMap { $0 }.joined(separator: " · "))
                    .font(.system(size: 24, weight: .semibold))
                    .lineLimit(1)
                if let plot = shown.plot, !plot.isEmpty {
                    Text(plot)
                        .font(.system(size: 21))
                        .foregroundStyle(.secondary)
                        .lineLimit(4)
                        .minimumScaleFactor(0.8)
                }
            }
        }
        .frame(maxWidth: 1500, alignment: .topLeading)
        // Fixed, so nothing above moves from one episode to the next.
        .frame(height: 140, alignment: .topLeading)
    }

    // MARK: Watched

    private func mark(_ list: [Episode], watched: Bool) {
        model.setWatched(list, ofSeries: series.id, watched)
        if let detail { model.updateNextEpisode(of: series, episodes: detail.orderedEpisodes) }
        if watched {
            for episode in list { progress.remove("e\(episode.id)") }
        }
    }

    private func markUpTo(_ episode: Episode) {
        guard let detail else { return }
        let all = detail.orderedEpisodes
        guard let place = all.firstIndex(where: { $0.id == episode.id }) else { return }
        mark(Array(all[...place]), watched: true)
    }

    // MARK: Playback

    private func play(_ episode: Episode, startOver: Bool) {
        guard let url = model.client?.episodeURL(for: episode) else { return }
        let template = PlaybackEntry.episode(series: series, episode: episode)
        if startOver { progress.remove(template.key) }
        var start: Int32?
        if !startOver, let saved = progress.entry(for: template.key), saved.positionMs > 0 {
            start = Int32(clamping: saved.positionMs)
        }
        // All episodes in play order (season by season), so "Next episode" can continue.
        var list = detail?.orderedEpisodes ?? []
        var index = list.firstIndex(where: { $0.id == episode.id })
        if index == nil {
            list = [episode]
            index = 0
        }
        openedEpisodeID = episode.id
        playback = OnDemandPlayback(
            title: template.title,
            url: url,
            resumeKey: template.key,
            startAtMs: start,
            template: template,
            queue: EpisodeQueue(series: series, episodes: list, index: index ?? 0))
    }

    /// Shows the season and episode reached in the player.
    private func returnedFromPlayer() {
        // The player saves its position while it closes.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
            guard playback == nil, let next = nextUp?.episode, next.id != openedEpisodeID else { return }
            season = next.season
            lastEpisodeID = nil
            scrollRequest += 1
            focus = .main
        }
    }

    private func load() async {
        guard let client = model.client else { return }
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        do {
            let loaded = try await client.seriesDetail(seriesID: series.id)
            detail = loaded
            season = nextUp?.episode.season ?? loaded.seasons.first
        } catch {
            errorMessage = error.localizedDescription
            model.log("Series error (\(series.name)): \(error.localizedDescription)")
        }
    }
}

/// One episode of the row: picture (checkmark when watched, bar when started), number, length and title.
private struct EpisodeCard: View {
    let episode: Episode
    let isWatched: Bool
    let isFocused: Bool
    let saved: PlaybackEntry?
    let action: () -> Void

    private static let width: CGFloat = 320

    private var caption: String {
        var parts = [tr("Episode \(episode.number)", "Épisode \(episode.number)")]
        if let saved, saved.lengthMs > saved.positionMs {
            let left = max((saved.lengthMs - saved.positionMs) / 60_000, 1)
            parts.append(tr("\(left) min left", "\(left) min restantes"))
        } else if let minutes = episode.minutes {
            parts.append("\(minutes) min")
        }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Button(action: action) {
                Color.clear
                    .frame(width: Self.width, height: 180)
                    .overlay {
                        CachedAsyncImage(url: episode.imageURLValue, maxWidth: 640, animatedLoading: false) { image in
                            image.resizable().scaledToFill()
                        } placeholder: {
                            ZStack {
                                LinearGradient(colors: [Theme.cardTop, Theme.cardBottom],
                                               startPoint: .top, endPoint: .bottom)
                                Text("\(episode.number)")
                                    .font(.system(size: 64, weight: .bold))
                                    .foregroundStyle(.white.opacity(0.35))
                            }
                        }
                    }
                    .overlay { if isWatched && !isFocused { Color.black.opacity(0.45) } }
                    .overlay(alignment: .topTrailing) {
                        if isWatched {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.system(size: 30))
                                .symbolRenderingMode(.palette)
                                .foregroundStyle(.black, .white)
                                .padding(12)
                        }
                    }
                    .overlay(alignment: .bottom) {
                        if let saved {
                            ThinProgressBar(value: saved.fraction).padding(12)
                        }
                    }
                    .clipped()
            }
            .buttonStyle(.card)

            VStack(alignment: .leading, spacing: 2) {
                Text(caption)
                    .font(.system(size: 20))
                    .foregroundStyle(.secondary)
                if let title = episode.shortTitle {
                    Text(title)
                        .font(.system(size: 23, weight: .semibold))
                }
            }
            .lineLimit(1)
            .frame(width: Self.width, alignment: .leading)
            // Clear of the enlarged picture.
            .offset(y: isFocused ? 8 : 0)
            .animation(.easeOut(duration: 0.15), value: isFocused)
        }
    }
}
