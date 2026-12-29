import Foundation
import Observation

/// The user's personal channel lineup (Settings → My channels).
/// A whitelist: only categories and channels the user switched on are shown in Live TV.
/// Anything the provider adds later stays hidden until chosen. The lineup is ordered by total
/// watch time (most watched first), then A–Z.
@MainActor
@Observable
final class LineupStore {
    // MARK: Persisted choices

    private(set) var shownCategoryIDs: Set<String> = []
    private(set) var shownChannelIDs: Set<Int> = []
    private(set) var isConfigured = false
    private(set) var watchSeconds: [Int: Double] = [:]

    // MARK: Provider data (kept in memory)

    private(set) var allCategories: [LiveCategory] = []
    private(set) var allChannels: [Channel] = []
    private(set) var isLoading = false
    private(set) var isLoaded = false
    private(set) var errorText: String?
    /// When the provider's list was last downloaded, and how many channels were not in the list before.
    @ObservationIgnored private(set) var fetchedAt: Date?
    @ObservationIgnored private(set) var addedCount = 0

    /// The ordered lineup shown in Live TV. Recomputed when the choices or the data change,
    /// and on `refreshOrder()` (not while a channel is only being watched, so the list doesn't jump).
    private(set) var lineup: [Channel] = []
    /// Shown channels per category id (for the "x/y" counts in the chooser).
    private(set) var shownCountByCategory: [String: Int] = [:]
    /// Channels of each category (all of them, shown or not), A–Z.
    private(set) var channelsByCategory: [String: [Channel]] = [:]

    @ObservationIgnored private let defaults = UserDefaults.standard
    @ObservationIgnored private let categoriesKey = "lineup.categories"
    @ObservationIgnored private let channelsKey = "lineup.channels"
    @ObservationIgnored private let configuredKey = "lineup.configured"
    @ObservationIgnored private let watchKey = "lineup.watchSeconds"
    @ObservationIgnored private var sortKeys: [Int: String] = [:]
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    @ObservationIgnored private var loadTask: Task<Void, Never>?

    init() {
        shownCategoryIDs = Set(defaults.stringArray(forKey: categoriesKey) ?? [])
        shownChannelIDs = Set((defaults.array(forKey: channelsKey) as? [Int]) ?? [])
        isConfigured = defaults.bool(forKey: configuredKey)
        if let stored = defaults.dictionary(forKey: watchKey) as? [String: Double] {
            var result: [Int: Double] = [:]
            for (key, value) in stored {
                if let id = Int(key) { result[id] = value }
            }
            watchSeconds = result
        }
    }

    // MARK: Queries

    func isShown(category id: String) -> Bool { shownCategoryIDs.contains(id) }
    func isShown(channel id: Int) -> Bool { shownChannelIDs.contains(id) }

    func totalCount(in categoryID: String) -> Int { channelsByCategory[categoryID]?.count ?? 0 }
    func shownCount(in categoryID: String) -> Int { shownCountByCategory[categoryID] ?? 0 }

    // MARK: Changing the lineup

    func setCategory(_ id: String, shown: Bool) {
        setCategories([id], shown: shown)
    }

    func setCategories(_ ids: [String], shown: Bool) {
        for id in ids {
            let members = (channelsByCategory[id] ?? []).map(\.id)
            if shown {
                shownCategoryIDs.insert(id)
                shownChannelIDs.formUnion(members)
            } else {
                shownCategoryIDs.remove(id)
                shownChannelIDs.subtract(members)
            }
        }
        isConfigured = true
        choicesChanged()
    }

    func setChannel(_ id: Int, shown: Bool) {
        setChannels([id], shown: shown)
    }

    func setChannels(_ ids: [Int], shown: Bool) {
        if shown {
            shownChannelIDs.formUnion(ids)
            // A channel can only be seen when its category is on; switch the category on (without its other channels).
            let wanted = Set(ids)
            for channel in allChannels where wanted.contains(channel.id) {
                if let category = channel.categoryID { shownCategoryIDs.insert(category) }
            }
        } else {
            shownChannelIDs.subtract(ids)
        }
        isConfigured = true
        choicesChanged()
    }

    // MARK: Watch time

    func addWatchTime(channelID: Int, seconds: Double) {
        guard seconds > 0, seconds < 3600 else { return }
        watchSeconds[channelID, default: 0] += seconds
        scheduleSave()
    }

    /// Re-sorts the lineup with the latest watch times (call when entering Live TV).
    func refreshOrder() {
        recompute()
    }

    // MARK: Loading

    /// Loads categories and channels. Shows the cached copy first, then the provider's.
    /// On the very first run it builds the lineup from the old hidden-categories setting.
    func load(client: XtreamClient, hiddenCategoryIDs: Set<String> = [], force: Bool = false) async {
        if isLoaded && !force { return }
        if let running = loadTask {
            await running.value
            if isLoaded && !force { return }
        }
        let task = Task { await self.performLoad(client: client, hidden: hiddenCategoryIDs) }
        loadTask = task
        await task.value
        loadTask = nil
    }

    private func performLoad(client: XtreamClient, hidden: Set<String>) async {
        isLoading = true
        errorText = nil
        defer { isLoading = false }

        if allChannels.isEmpty, let cached = await Self.readCache() {
            apply(categories: cached.categories.map { LiveCategory(id: $0.id, name: $0.name) },
                  channels: cached.channels, hidden: hidden)
        }

        do {
            let categories = try await client.liveCategories()
            let channels = try await client.liveStreams(categoryID: nil)
            // An empty answer is a provider problem: the list shown now is kept.
            if channels.isEmpty && !allChannels.isEmpty { throw XtreamError.decoding(tr("empty list", "liste vide")) }
            let before = Set(allChannels.map { $0.id })
            addedCount = before.isEmpty ? 0 : channels.filter { !before.contains($0.id) }.count
            fetchedAt = Date()
            apply(categories: categories, channels: channels, hidden: hidden)
            isLoaded = true
            let snapshot = Cache(categories: categories.map { CachedCategory(id: $0.id, name: $0.name) },
                                 channels: channels)
            Task.detached(priority: .utility) { Self.writeCache(snapshot) }
        } catch {
            if allChannels.isEmpty { errorText = error.localizedDescription }
        }
    }

    private func apply(categories: [LiveCategory], channels: [Channel], hidden: Set<String>) {
        allCategories = categories.sorted {
            $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
        allChannels = channels
        var keys: [Int: String] = [:]
        keys.reserveCapacity(channels.count)
        var grouped: [String: [Channel]] = [:]
        for channel in channels {
            keys[channel.id] = Self.fold(channel.name)
            if let category = channel.categoryID { grouped[category, default: []].append(channel) }
        }
        sortKeys = keys
        for (id, list) in grouped {
            grouped[id] = list.sorted { (keys[$0.id] ?? "") < (keys[$1.id] ?? "") }
        }
        channelsByCategory = grouped

        // First run: every category not hidden in the old setting is shown with all its channels.
        if !isConfigured {
            let visible = Set(categories.map(\.id)).subtracting(hidden)
            shownCategoryIDs = visible
            shownChannelIDs = Set(channels.filter { channel in
                guard let category = channel.categoryID else { return true }
                return visible.contains(category)
            }.map(\.id))
            isConfigured = true
            saveChoices()
        }
        recompute()
    }

    // MARK: Ordering

    private func recompute() {
        var counts: [String: Int] = [:]
        var list: [Channel] = []
        for channel in allChannels where shownChannelIDs.contains(channel.id) {
            if let category = channel.categoryID {
                guard shownCategoryIDs.contains(category) else { continue }
                counts[category, default: 0] += 1
            }
            list.append(channel)
        }
        let watch = watchSeconds
        let keys = sortKeys
        list.sort { a, b in
            let wa = watch[a.id] ?? 0
            let wb = watch[b.id] ?? 0
            if wa != wb { return wa > wb }
            let ka = keys[a.id] ?? ""
            let kb = keys[b.id] ?? ""
            if ka != kb { return ka < kb }
            return a.id < b.id
        }
        lineup = list
        shownCountByCategory = counts
    }

    private func choicesChanged() {
        saveChoices()
        recompute()
    }

    private static func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }

    // MARK: Persistence

    private func saveChoices() {
        defaults.set(Array(shownCategoryIDs), forKey: categoriesKey)
        defaults.set(Array(shownChannelIDs), forKey: channelsKey)
        defaults.set(isConfigured, forKey: configuredKey)
    }

    /// Saves watch times a few seconds after the last change.
    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(5))
            if Task.isCancelled { return }
            self?.saveWatchTimes()
        }
    }

    private func saveWatchTimes() {
        var stored: [String: Double] = [:]
        for (id, seconds) in watchSeconds { stored[String(id)] = seconds }
        defaults.set(stored, forKey: watchKey)
    }

    // MARK: Cache (instant start)

    private struct CachedCategory: Codable {
        let id: String
        let name: String
    }

    private struct Cache: Codable {
        let categories: [CachedCategory]
        let channels: [Channel]
    }

    private nonisolated static var cacheURL: URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("lineup-channels.json")
    }

    private nonisolated static func writeCache(_ cache: Cache) {
        guard let url = cacheURL, let data = try? JSONEncoder().encode(cache) else { return }
        try? data.write(to: url, options: .atomic)
    }

    private static func readCache() async -> Cache? {
        await Task.detached(priority: .userInitiated) { () -> Cache? in
            guard let url = Self.cacheURL, let data = try? Data(contentsOf: url) else { return nil }
            return try? JSONDecoder().decode(Cache.self, from: data)
        }.value
    }
}
