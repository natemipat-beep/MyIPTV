import Foundation
import Observation

/// What is saved for one half-watched movie or episode: position plus enough to show a card and reopen it.
struct PlaybackEntry: Codable, Hashable, Identifiable {
    var key: String              // "m<id>" for movies, "e<episodeId>" for episodes
    var title: String
    var posterURL: String?
    var fileExtension: String
    var positionMs: Int = 0
    var lengthMs: Int = 0
    var updatedAt: Date = Date()
    // Movies
    var movieID: Int?
    var movieName: String?
    var categoryID: String?
    // Episodes
    var seriesID: Int?
    var seriesName: String?
    var seriesCover: String?
    var episodeID: String?
    var episodeTitle: String?
    var season: Int?
    var episodeNumber: Int?

    var id: String { key }
    var isEpisode: Bool { key.hasPrefix("e") }

    var fraction: Double {
        guard lengthMs > 0 else { return 0 }
        return min(max(Double(positionMs) / Double(lengthMs), 0), 1)
    }

    var posterImageURL: URL? {
        guard let posterURL, !posterURL.isEmpty else { return nil }
        return URL(string: posterURL)
    }

    static func movie(_ movie: VODItem, posterURL: String?) -> PlaybackEntry {
        var entry = PlaybackEntry(key: "m\(movie.id)",
                                  title: movie.displayName,
                                  posterURL: posterURL ?? movie.posterURL,
                                  fileExtension: movie.fileExtension)
        entry.movieID = movie.id
        entry.movieName = movie.name
        entry.categoryID = movie.categoryID
        return entry
    }

    static func episode(series: SeriesItem, episode: Episode) -> PlaybackEntry {
        let title = "\(series.displayName) · S\(episode.season)E\(episode.number) \(episode.title)"
        var entry = PlaybackEntry(key: "e\(episode.id)",
                                  title: title,
                                  posterURL: episode.imageURL ?? series.coverURL,
                                  fileExtension: episode.fileExtension)
        entry.seriesID = series.id
        entry.seriesName = series.name
        entry.seriesCover = series.coverURL
        entry.episodeID = episode.id
        entry.episodeTitle = episode.title
        entry.season = episode.season
        entry.episodeNumber = episode.number
        return entry
    }

    /// Rebuilds the movie so it can be played again.
    func makeMovie() -> VODItem? {
        guard let id = movieID, let name = movieName else { return nil }
        return VODItem(id: id, name: name, posterURL: posterURL,
                       fileExtension: fileExtension, categoryID: categoryID)
    }

    /// The series of an episode, as far as the entry knows it.
    func makeSeries() -> SeriesItem? {
        guard let id = seriesID else { return nil }
        return SeriesItem(id: id, name: seriesName ?? title, coverURL: seriesCover, plot: nil, categoryID: nil)
    }

    /// Rebuilds the episode so it can be played again.
    func makeEpisode() -> Episode? {
        guard let episodeID else { return nil }
        return Episode(id: episodeID,
                       season: season ?? 1,
                       number: episodeNumber ?? 0,
                       title: episodeTitle ?? title,
                       fileExtension: fileExtension,
                       imageURL: posterURL,
                       plot: nil,
                       duration: nil)
    }
}

enum PlaybackFormat {
    /// 4350000 -> "1:12:30", 90000 -> "1:30"
    static func clock(ms: Int) -> String {
        let total = max(ms, 0) / 1000
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let seconds = total % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, seconds)
        }
        return String(format: "%d:%02d", minutes, seconds)
    }
}

/// Resume positions for movies and episodes. Saved as JSON in the Caches directory.
@MainActor
@Observable
final class PlaybackProgressStore {
    private(set) var entries: [String: PlaybackEntry] = [:]
    /// Newest first, for the Continue Watching shelf.
    private(set) var ordered: [PlaybackEntry] = []

    @ObservationIgnored private let maxEntries = 60

    private static var fileURL: URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("playback-progress.json")
    }

    init() {
        if let url = Self.fileURL,
           let data = try? Data(contentsOf: url),
           let list = try? JSONDecoder().decode([PlaybackEntry].self, from: data) {
            for entry in list { entries[entry.key] = entry }
        }
        rebuildOrder()
    }

    func entry(for key: String) -> PlaybackEntry? {
        entries[key]
    }

    func save(_ entry: PlaybackEntry) {
        entries[entry.key] = entry
        if entries.count > maxEntries {
            let oldest = entries.values.sorted { $0.updatedAt < $1.updatedAt }
            for old in oldest.prefix(entries.count - maxEntries) {
                entries[old.key] = nil
            }
        }
        rebuildOrder()
        persist()
    }

    func remove(_ key: String) {
        guard entries[key] != nil else { return }
        entries[key] = nil
        rebuildOrder()
        persist()
    }

    func removeAll() {
        entries = [:]
        rebuildOrder()
        persist()
    }

    private func rebuildOrder() {
        ordered = entries.values.sorted { $0.updatedAt > $1.updatedAt }
    }

    private func persist() {
        guard let url = Self.fileURL else { return }
        if let data = try? JSONEncoder().encode(ordered) {
            try? data.write(to: url, options: .atomic)
        }
    }
}
