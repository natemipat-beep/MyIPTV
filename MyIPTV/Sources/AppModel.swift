import Foundation
import Observation
import SwiftUI

/// App-wide state: login details, favorites and a small on-screen error log.
@MainActor
@Observable
final class AppModel {
    private(set) var credentials: XtreamCredentials?
    private(set) var favorites: [Channel] = []
    private(set) var recents: [Channel] = []
    private(set) var favoriteMovies: [VODItem] = []
    private(set) var favoriteSeriesIDs: Set<Int> = []
    private(set) var watchedMovieIDs: Set<Int> = []
    private(set) var notInterestedMovieIDs: Set<Int> = []
    private(set) var playerEngine: PlayerEngine = .vlc
    private(set) var logLines: [String] = []
    /// A Top Shelf tile the user clicked, waiting for the app shell to open it.
    var pendingLink: TopShelfLink?

    private let defaults = UserDefaults.standard
    private let credentialsKey = "xtream.credentials"
    private let favoritesKey = "favorites.channels"
    private let recentsKey = "recents.channels"
    private let favoriteMoviesKey = "favorites.movies"
    private let favoriteSeriesKey = "favorites.series"
    private let watchedMoviesKey = "watched.movies"
    /// Series id → its watched episodes.
    private(set) var seriesHistory: [Int: SeriesHistory] = [:]
    private let seriesHistoryKey = "watched.series"
    private let hiddenLiveCategoriesKey = "live.hiddenCategories"

    /// Live TV categories the user chose to hide (Settings → Live TV categories).
    private(set) var hiddenLiveCategoryIDs: Set<String> = []
    private let notInterestedMoviesKey = "notinterested.movies"
    private let engineKey = "player.engine"
    private let maxRecents = 20

    init() {
        // Login is kept in the Keychain. Older versions used UserDefaults: move it over once.
        if DemoMode.isOn {
            // UI tests: fake login, nothing read from or written to the Keychain.
            credentials = DemoMode.credentials
        } else if let data = Keychain.data(credentialsKey),
                  let saved = try? JSONDecoder().decode(XtreamCredentials.self, from: data) {
            credentials = saved
        } else if let data = defaults.data(forKey: credentialsKey),
                  let saved = try? JSONDecoder().decode(XtreamCredentials.self, from: data) {
            credentials = saved
            if Keychain.set(data, for: credentialsKey) {
                defaults.removeObject(forKey: credentialsKey)
            }
        }
        if let data = defaults.data(forKey: favoritesKey),
           let saved = try? JSONDecoder().decode([Channel].self, from: data) {
            favorites = saved
        }
        if let data = defaults.data(forKey: recentsKey),
           let saved = try? JSONDecoder().decode([Channel].self, from: data) {
            recents = saved
        }
        if let data = defaults.data(forKey: favoriteMoviesKey),
           let saved = try? JSONDecoder().decode([VODItem].self, from: data) {
            favoriteMovies = saved
        }
        if let data = defaults.data(forKey: favoriteSeriesKey),
           let saved = try? JSONDecoder().decode([Int].self, from: data) {
            favoriteSeriesIDs = Set(saved)
        }
        hiddenLiveCategoryIDs = Set(defaults.stringArray(forKey: hiddenLiveCategoriesKey) ?? [])
        if let data = defaults.data(forKey: watchedMoviesKey),
           let saved = try? JSONDecoder().decode([Int].self, from: data) {
            watchedMovieIDs = Set(saved)
        }
        if let data = defaults.data(forKey: seriesHistoryKey),
           let saved = try? JSONDecoder().decode([Int: SeriesHistory].self, from: data) {
            seriesHistory = saved
        }
        if let data = defaults.data(forKey: notInterestedMoviesKey),
           let saved = try? JSONDecoder().decode([Int].self, from: data) {
            notInterestedMovieIDs = Set(saved)
        }
        if let raw = defaults.string(forKey: engineKey), let saved = PlayerEngine(rawValue: raw) {
            playerEngine = saved
        }
    }

    // MARK: Player engine

    func setPlayerEngine(_ engine: PlayerEngine) {
        playerEngine = engine
        defaults.set(engine.rawValue, forKey: engineKey)
        log("Player engine set to \(engine.title)")
    }

    // MARK: Recently watched

    func addRecent(_ channel: Channel) {
        recents.removeAll { $0.id == channel.id }
        recents.insert(channel, at: 0)
        if recents.count > maxRecents { recents.removeLast(recents.count - maxRecents) }
        if let data = try? JSONEncoder().encode(recents) {
            defaults.set(data, forKey: recentsKey)
        }
    }

    var client: XtreamClient? {
        credentials.map { XtreamClient(credentials: $0) }
    }

    // MARK: Account

    func save(credentials newValue: XtreamCredentials) {
        credentials = newValue
        if DemoMode.isOn { return }   // demo mode never persists a login
        if let data = try? JSONEncoder().encode(newValue) {
            if Keychain.set(data, for: credentialsKey) {
                defaults.removeObject(forKey: credentialsKey)
            } else {
                defaults.set(data, forKey: credentialsKey)   // fallback if the Keychain is unavailable
            }
        }
        log("Logged in to \(newValue.baseURL?.host ?? newValue.server)")
    }

    func logout() {
        if DemoMode.isOn { log("Logout ignored in demo mode"); return }
        credentials = nil
        recents = []
        defaults.removeObject(forKey: credentialsKey)
        Keychain.delete(credentialsKey)
        defaults.removeObject(forKey: recentsKey)
        log("Logged out")
    }

    // MARK: Favorites

    func isFavorite(_ channel: Channel) -> Bool {
        favorites.contains { $0.id == channel.id }
    }

    func toggleFavorite(_ channel: Channel) {
        if let index = favorites.firstIndex(where: { $0.id == channel.id }) {
            favorites.remove(at: index)
        } else {
            favorites.append(channel)
        }
        persistFavorites()
    }

    func moveFavorites(from source: IndexSet, to destination: Int) {
        favorites.move(fromOffsets: source, toOffset: destination)
        persistFavorites()
    }

    private func persistFavorites() {
        if let data = try? JSONEncoder().encode(favorites) {
            defaults.set(data, forKey: favoritesKey)
        }
    }

    // MARK: Favorite and watched movies

    func isFavorite(movie: VODItem) -> Bool {
        favoriteMovies.contains { $0.id == movie.id }
    }

    func toggleFavorite(movie: VODItem) {
        if let index = favoriteMovies.firstIndex(where: { $0.id == movie.id }) {
            favoriteMovies.remove(at: index)
        } else {
            favoriteMovies.append(movie)
        }
        if let data = try? JSONEncoder().encode(favoriteMovies) {
            defaults.set(data, forKey: favoriteMoviesKey)
        }
    }

    // MARK: Favorite series

    func isFavorite(series: SeriesItem) -> Bool {
        favoriteSeriesIDs.contains(series.id)
    }

    func toggleFavorite(series: SeriesItem) {
        if favoriteSeriesIDs.contains(series.id) {
            favoriteSeriesIDs.remove(series.id)
        } else {
            favoriteSeriesIDs.insert(series.id)
        }
        if let data = try? JSONEncoder().encode(Array(favoriteSeriesIDs)) {
            defaults.set(data, forKey: favoriteSeriesKey)
        }
    }

    func isWatched(_ movie: VODItem) -> Bool {
        watchedMovieIDs.contains(movie.id)
    }

    func setWatched(_ movie: VODItem, _ watched: Bool) {
        if watched {
            watchedMovieIDs.insert(movie.id)
        } else {
            watchedMovieIDs.remove(movie.id)
        }
        if let data = try? JSONEncoder().encode(Array(watchedMovieIDs)) {
            defaults.set(data, forKey: watchedMoviesKey)
        }
    }

    // MARK: Watched episodes

    func history(ofSeries id: Int) -> SeriesHistory { seriesHistory[id] ?? SeriesHistory() }

    /// Marks episodes (in play order) as watched or not.
    func setWatched(_ episodes: [Episode], ofSeries id: Int, _ watched: Bool) {
        setWatched(episodeIDs: episodes.map { $0.id }, ofSeries: id, watched)
    }

    func setWatched(episodeIDs ids: [String], ofSeries id: Int, _ watched: Bool) {
        var history = self.history(ofSeries: id)
        if watched {
            history.watched.formUnion(ids)
            history.lastID = ids.last ?? history.lastID
            history.lastDate = Date()
            if let next = history.next?.episodeID, ids.contains(next) { history.next = nil }
        } else {
            history.watched.subtract(ids)
            if let last = history.lastID, ids.contains(last) {
                history.lastID = nil
                history.lastDate = nil
                history.next = nil
            }
        }
        store(history, ofSeries: id)
    }

    /// An episode was watched to the end: remembers it and finds the one after it.
    func episodeFinished(_ entry: PlaybackEntry, in queue: EpisodeQueue?) {
        guard let series = entry.makeSeries(), let episodeID = entry.episodeID else { return }
        setWatched(episodeIDs: [episodeID], ofSeries: series.id, true)
        if let queue {
            updateNextEpisode(of: queue.series, episodes: queue.episodes)
        } else if let client {
            Task {
                guard let detail = try? await client.seriesDetail(seriesID: series.id) else { return }
                updateNextEpisode(of: series, episodes: detail.orderedEpisodes)
            }
        }
    }

    /// Finds the first unwatched episode after the last finished one.
    /// - Parameter episodes: every episode of the series, in play order.
    func updateNextEpisode(of series: SeriesItem, episodes: [Episode]) {
        var history = self.history(ofSeries: series.id)
        history.next = nil
        if let place = episodes.firstIndex(where: { $0.id == history.lastID }) {
            let watched = history.watched
            let next = episodes[(place + 1)...].first { !watched.contains($0.id) }
            // The specials come last in the list: they don't follow the last season.
            if let next, next.season > 0 || episodes[place].season <= 0 {
                var entry = PlaybackEntry.episode(series: series, episode: next)
                entry.lengthMs = (next.minutes ?? 0) * 60_000
                entry.updatedAt = history.lastDate ?? Date()
                history.next = entry
            }
        }
        store(history, ofSeries: series.id)
    }

    func forgetNextEpisode(ofSeries id: Int) {
        guard var history = seriesHistory[id], history.next != nil else { return }
        history.next = nil
        store(history, ofSeries: id)
    }

    private func store(_ history: SeriesHistory, ofSeries id: Int) {
        seriesHistory[id] = history
        if let data = try? JSONEncoder().encode(seriesHistory) {
            defaults.set(data, forKey: seriesHistoryKey)
        }
    }

    func toggleWatched(_ movie: VODItem) {
        setWatched(movie, !isWatched(movie))
    }

    // MARK: Not interested (hidden from Movies when "Hide not interested" is on)

    func isNotInterested(_ movie: VODItem) -> Bool {
        notInterestedMovieIDs.contains(movie.id)
    }

    func toggleNotInterested(_ movie: VODItem) {
        if notInterestedMovieIDs.contains(movie.id) {
            notInterestedMovieIDs.remove(movie.id)
        } else {
            notInterestedMovieIDs.insert(movie.id)
        }
        if let data = try? JSONEncoder().encode(Array(notInterestedMovieIDs)) {
            defaults.set(data, forKey: notInterestedMoviesKey)
        }
    }

    // MARK: Log

    func log(_ message: String) {
        let time = Date().formatted(date: .omitted, time: .standard)
        logLines.insert("\(time)  \(message)", at: 0)
        if logLines.count > 100 { logLines.removeLast(logLines.count - 100) }
    }

    // MARK: Hidden Live TV categories

    func isHidden(category id: String) -> Bool { hiddenLiveCategoryIDs.contains(id) }

    func setHidden(_ hidden: Bool, category id: String) {
        if hidden { hiddenLiveCategoryIDs.insert(id) } else { hiddenLiveCategoryIDs.remove(id) }
        defaults.set(Array(hiddenLiveCategoryIDs), forKey: hiddenLiveCategoriesKey)
    }

    func setHidden(_ hidden: Bool, categories ids: [String]) {
        if hidden { hiddenLiveCategoryIDs.formUnion(ids) } else { hiddenLiveCategoryIDs.subtract(ids) }
        defaults.set(Array(hiddenLiveCategoryIDs), forKey: hiddenLiveCategoriesKey)
    }
}
