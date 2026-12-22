import Foundation

/// What has been watched of one series.
struct SeriesHistory: Codable, Equatable {
    /// Ids of the finished episodes.
    var watched: Set<String> = []
    /// The episode finished (or marked) last, and when: "next episode" continues from there.
    var lastID: String?
    var lastDate: Date?
    /// The episode to watch next, ready for a card on Home. Nil when there is none.
    var next: PlaybackEntry?
}

/// What the main button of a series page plays.
struct SeriesNextUp: Equatable {
    enum Kind: Equatable {
        case resume(leftMs: Int)
        case play
    }
    let episode: Episode
    let kind: Kind

    /// - Parameters:
    ///   - episodes: every episode in play order.
    ///   - entry: saved position of an episode, if any.
    @MainActor
    static func find(in episodes: [Episode], history: SeriesHistory,
                     entry: @MainActor (Episode) -> PlaybackEntry?) -> SeriesNextUp? {
        guard let first = episodes.first else { return nil }

        // The episode left half-way most recently.
        var started: (episode: Episode, entry: PlaybackEntry)?
        for episode in episodes {
            guard let saved = entry(episode), saved.positionMs > 0, saved.fraction < 0.9 else { continue }
            if started == nil || saved.updatedAt > started!.entry.updatedAt { started = (episode, saved) }
        }
        var resume: SeriesNextUp?
        if let started {
            let left = max(started.entry.lengthMs - started.entry.positionMs, 0)
            resume = SeriesNextUp(episode: started.episode, kind: .resume(leftMs: left))
            guard let finished = history.lastDate, finished > started.entry.updatedAt else { return resume }
        }

        // Otherwise the first unwatched episode after the last finished one.
        let place = episodes.firstIndex { $0.id == history.lastID }
            ?? episodes.lastIndex { history.watched.contains($0.id) }
        if let place, let next = episodes[(place + 1)...].first(where: { !history.watched.contains($0.id) }) {
            return SeriesNextUp(episode: next, kind: .play)
        }
        if let resume { return resume }
        let unwatched = episodes.first { !history.watched.contains($0.id) }
        return SeriesNextUp(episode: unwatched ?? first, kind: .play)
    }
}

extension SeriesDetail {
    /// All episodes, season by season (specials last).
    var orderedEpisodes: [Episode] { seasons.flatMap { episodesBySeason[$0] ?? [] } }
}

extension Episode {
    /// "S2 E4"
    var code: String { "S\(season) E\(number)" }

    /// The title alone: providers often write "Show name - S01E04 - Title". Nil when nothing is left.
    var shortTitle: String? {
        var text = title
        if let range = text.range(of: "S[0-9]{1,2} ?E[0-9]{1,3}", options: [.regularExpression, .caseInsensitive]) {
            text = String(text[range.upperBound...])
        }
        text = text.trimmingCharacters(in: CharacterSet(charactersIn: " -–:·.|_"))
        return text.isEmpty || Int(text) != nil ? nil : text
    }

    /// "00:44:10" → 44. Nil when the provider gives no usable duration.
    var minutes: Int? {
        let parts = (duration ?? "").split(separator: ":").map { Int($0) ?? 0 }
        guard parts.count == 3 else { return nil }
        let total = parts[0] * 60 + parts[1] + (parts[2] >= 30 ? 1 : 0)
        return total > 0 ? total : nil
    }
}
