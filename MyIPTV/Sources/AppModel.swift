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
    private(set) var playerEngine: PlayerEngine = .vlc
    private(set) var logLines: [String] = []

    private let defaults = UserDefaults.standard
    private let credentialsKey = "xtream.credentials"
    private let favoritesKey = "favorites.channels"
    private let recentsKey = "recents.channels"
    private let engineKey = "player.engine"
    private let maxRecents = 20

    init() {
        if let data = defaults.data(forKey: credentialsKey),
           let saved = try? JSONDecoder().decode(XtreamCredentials.self, from: data) {
            credentials = saved
        }
        if let data = defaults.data(forKey: favoritesKey),
           let saved = try? JSONDecoder().decode([Channel].self, from: data) {
            favorites = saved
        }
        if let data = defaults.data(forKey: recentsKey),
           let saved = try? JSONDecoder().decode([Channel].self, from: data) {
            recents = saved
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
        if let data = try? JSONEncoder().encode(newValue) {
            defaults.set(data, forKey: credentialsKey)
        }
        log("Logged in to \(newValue.baseURL?.host ?? newValue.server)")
    }

    func logout() {
        credentials = nil
        recents = []
        defaults.removeObject(forKey: credentialsKey)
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

    // MARK: Log

    func log(_ message: String) {
        let time = Date().formatted(date: .omitted, time: .standard)
        logLines.insert("\(time)  \(message)", at: 0)
        if logLines.count > 100 { logLines.removeLast(logLines.count - 100) }
    }
}
