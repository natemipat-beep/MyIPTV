import SwiftUI

/// One card of "Continue Watching": a half-watched movie or episode, or the next episode of a series.
struct ContinueItem: Identifiable, Equatable {
    let entry: PlaybackEntry
    let date: Date

    /// One card per series: it stays in place when it moves on to the next episode.
    var id: String { entry.seriesID.map { "s\($0)" } ?? entry.key }

    /// An episode not started yet.
    var isNext: Bool { entry.positionMs <= 0 }

    var title: String { entry.seriesName.map(CatalogParsing.cleanTitle) ?? entry.title }

    /// "S2 E5"
    var code: String? { entry.makeEpisode()?.code }

    private var minutesLeft: Int? {
        guard entry.lengthMs > 0 else { return nil }
        return max((entry.lengthMs - entry.positionMs) / 60_000, 1)
    }

    /// "46 min", or "18 min left" once started.
    var timeText: String? {
        minutesLeft.map { isNext ? "\($0) min" : tr("\($0) min left", "\($0) min restantes") }
    }

    /// Second line of the card: "Next: S2 E5", "S1 E3 · 31 min left" or "52 min left".
    var caption: String {
        if isNext, let code { return tr("Next: \(code)", "Suivant : \(code)") }
        return [code, timeText].compactMap { $0 }.joined(separator: " · ")
    }

    /// Newest first, one card per movie or series.
    static func list(progress: [PlaybackEntry], histories: [Int: SeriesHistory]) -> [ContinueItem] {
        var items: [ContinueItem] = []
        var seen = Set<Int>()
        for entry in progress {
            guard let id = entry.seriesID else {
                items.append(ContinueItem(entry: entry, date: entry.updatedAt))
                continue
            }
            guard seen.insert(id).inserted else { continue }
            if let history = histories[id], let finished = history.lastDate, finished > entry.updatedAt {
                if let next = history.next {
                    // The next episode may have been started before.
                    let started = progress.first { $0.key == next.key }
                    items.append(ContinueItem(entry: started ?? next, date: finished))
                    continue
                }
                if let episode = entry.episodeID, history.watched.contains(episode) { continue }
            }
            items.append(ContinueItem(entry: entry, date: entry.updatedAt))
        }
        for (id, history) in histories where !seen.contains(id) {
            if let next = history.next {
                items.append(ContinueItem(entry: next, date: history.lastDate ?? next.updatedAt))
            }
        }
        return Array(items.sorted { $0.date > $1.date }.prefix(20))
    }
}

/// Wide card of "Continue Watching": picture, progress bar, title and what is left.
struct ContinueCard: View {
    let item: ContinueItem
    let onPlay: () -> Void
    let onInfo: () -> Void
    let onWatched: () -> Void
    let onRemove: () -> Void

    private var entry: PlaybackEntry { item.entry }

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
                        if !item.isNext {
                            ThinProgressBar(value: entry.fraction)
                                .padding(14)
                        }
                    }
                    .clipped()
            }
            .buttonStyle(.card)
            .contextMenu {
                Button(action: onInfo) {
                    Label(tr("More Info", "Plus d’infos"), systemImage: "info.circle")
                }
                Button(action: onWatched) {
                    Label(tr("Mark as watched", "Marquer comme vu"), systemImage: "checkmark.circle")
                }
                Button(role: .destructive, action: onRemove) {
                    Label(tr("Remove", "Retirer"), systemImage: "trash")
                }
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(item.title)
                    .font(.system(size: 24, weight: .semibold))
                Text(item.caption)
                    .font(.system(size: 21))
                    .foregroundStyle(.secondary)
            }
            .lineLimit(1)
        }
    }
}
