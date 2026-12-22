import SwiftUI

/// How movies and series are grouped in the sidebar and content area.
enum BrowseGrouping: String, CaseIterable, Identifiable {
    case genre, year, genreYear, yearGenre

    var id: String { rawValue }

    var title: String {
        switch self {
        case .genre: return tr("Genre", "Genre")
        case .year: return tr("Year", "Année")
        case .genreYear: return tr("Genre → Year", "Genre → Année")
        case .yearGenre: return tr("Year → Genre", "Année → Genre")
        }
    }

    /// True when the sidebar lists genres (otherwise years).
    var primaryIsGenre: Bool {
        switch self {
        case .genre, .genreYear: return true
        case .year, .yearGenre: return false
        }
    }

    /// True when the content shows one horizontal shelf per sub-group.
    var hasShelves: Bool {
        switch self {
        case .genre, .year: return false
        case .genreYear, .yearGenre: return true
        }
    }
}

enum BrowseSort: String, CaseIterable, Identifiable {
    case recent, year, title, critic

    var id: String { rawValue }

    var title: String {
        switch self {
        case .recent: return tr("Recently added", "Ajouts récents")
        case .year: return tr("Year", "Année")
        case .title: return tr("Title A–Z", "Titre A–Z")
        case .critic: return tr("Critic score", "Note des critiques")
        }
    }
}

/// Everything that decides which items are visible. Used as the `.task(id:)` key.
struct BrowseKey: Hashable {
    var filter: BrowseFilter
    var grouping: BrowseGrouping
    var sort: BrowseSort
    var search: String
    var hiddenCount: Int
    var minScore: Int = 0
    var scoresVersion: Int = 0
    var version: Int
}

struct BrowseShelf<Item: CatalogEntry>: Identifiable {
    let id: String
    let title: String
    let items: [Item]
}

struct BrowseResult<Item: CatalogEntry> {
    var grouping: BrowseGrouping = .genre
    /// The genre, year or list these items belong to.
    var filter: BrowseFilter = .recent
    var flat: [Item] = []
    /// Item id → place in `flat`, to load the posters of the next rows ahead.
    var positions: [Int: Int] = [:]
    var shelves: [BrowseShelf<Item>] = []
}

/// Pure filtering, sorting and grouping. Safe to run on a background thread.
enum BrowseEngine {
    static func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }

    /// True when two results would show exactly the same thing.
    static func isSame<Item: CatalogEntry>(_ a: BrowseResult<Item>, _ b: BrowseResult<Item>) -> Bool {
        a.grouping == b.grouping && a.filter == b.filter && a.flat == b.flat && a.shelves.count == b.shelves.count
            && zip(a.shelves, b.shelves).allSatisfy { x, y in
                x.id == y.id && x.title == y.title && x.items == y.items
            }
    }

    static func compute<Item: CatalogEntry>(index: CatalogIndex<Item>,
                                            key: BrowseKey,
                                            hidden: Set<Int>,
                                            scores: [Int: Int] = [:]) -> BrowseResult<Item> {
        let query = fold(key.search.trimmingCharacters(in: .whitespacesAndNewlines))
        let minScore = key.minScore

        var list: [Item]
        switch key.filter {
        case .recent:
            // "Recently added" alone shows the newest 200; with a score filter, a search or another
            // sort, look through the whole catalogue (newest first) so nothing is missed.
            if minScore > 0 || !query.isEmpty || key.sort != .recent {
                list = index.all.sorted { a, b in
                    let x = a.added ?? 0
                    let y = b.added ?? 0
                    return x != y ? x > y : a.id > b.id
                }
            } else {
                list = index.recent
            }
        case .favorites: list = index.all
        case .genre(let genre): list = index.byGenre[genre] ?? []
        case .year(let year): list = index.byYear[year] ?? []
        }
        if !query.isEmpty || !hidden.isEmpty || minScore > 0 {
            list = list.filter { item in
                if !hidden.isEmpty && hidden.contains(item.id) { return false }
                if minScore > 0 && (scores[item.id] ?? -1) < minScore { return false }
                if !query.isEmpty && !fold(item.name).contains(query) { return false }
                return true
            }
        }

        var isRecentFilter = false
        if case .recent = key.filter { isRecentFilter = true }
        switch key.sort {
        case .recent:
            if !isRecentFilter {
                list.sort { a, b in
                    let x = a.added ?? 0
                    let y = b.added ?? 0
                    return x != y ? x > y : a.id > b.id
                }
            }
        case .year:
            if isRecentFilter {
                list.sort { a, b in
                    let x = a.year ?? 0
                    let y = b.year ?? 0
                    if x != y { return x > y }
                    return a.name.localizedCaseInsensitiveCompare(b.name) == .orderedAscending
                }
            }
        case .title:
            list.sort { a, b in
                let c = a.name.localizedCaseInsensitiveCompare(b.name)
                return c == .orderedSame ? a.id < b.id : c == .orderedAscending
            }
        case .critic:
            list.sort { a, b in
                let x = scores[a.id] ?? -1
                let y = scores[b.id] ?? -1
                return x != y ? x > y : (a.added ?? 0) > (b.added ?? 0)
            }
        }

        var result = BrowseResult<Item>()
        result.grouping = key.grouping
        result.filter = key.filter
        result.flat = list
        for (place, item) in list.enumerated() { result.positions[item.id] = place }

        switch key.grouping {
        case .genre, .year:
            break
        case .genreYear:
            var groups: [Int: [Item]] = [:]
            var unknown: [Item] = []
            for item in list {
                if let y = item.year {
                    groups[y, default: []].append(item)
                } else {
                    unknown.append(item)
                }
            }
            for y in groups.keys.sorted(by: >) {
                let items = groups[y] ?? []
                result.shelves.append(BrowseShelf<Item>(id: "y\(y)", title: "\(y) (\(items.count))", items: items))
            }
            if !unknown.isEmpty {
                result.shelves.append(BrowseShelf<Item>(id: "y0", title: tr("Unknown year (\(unknown.count))", "Année inconnue (\(unknown.count))"), items: unknown))
            }
        case .yearGenre:
            var groups: [String: [Item]] = [:]
            var display: [String: String] = [:]
            var names: [String: String] = [:]
            var other: [Item] = []
            for item in list {
                if item.genres.isEmpty {
                    other.append(item)
                    continue
                }
                var seen = Set<String>()
                for spelling in item.genres {
                    let genre = names[spelling] ?? GenreNames.display(GenreNames.canonical(spelling))
                    names[spelling] = genre
                    let k = genre.lowercased()
                    if !seen.insert(k).inserted { continue }
                    if display[k] == nil { display[k] = genre }
                    groups[k, default: []].append(item)
                }
            }
            let keys = groups.keys.sorted { a, b in
                (display[a] ?? a).localizedCaseInsensitiveCompare(display[b] ?? b) == .orderedAscending
            }
            for k in keys {
                let items = groups[k] ?? []
                let name = display[k] ?? k
                result.shelves.append(BrowseShelf<Item>(id: "g\(k)", title: "\(name) (\(items.count))", items: items))
            }
            if !other.isEmpty {
                result.shelves.append(BrowseShelf<Item>(id: "g-other", title: tr("Other (\(other.count))", "Autres (\(other.count))"), items: other))
            }
        }
        return result
    }
}

/// Content area for movies or series: a poster grid, or shelves when grouped by two levels.
struct BrowseContentView<Item: CatalogEntry>: View {
    let title: String
    let index: CatalogIndex<Item>
    let key: BrowseKey
    let hidden: Set<Int>
    var scores: [Int: Int] = [:]
    /// Active sort and filters, shown under the title.
    var activeFilters: [String] = []
    let emptyText: String
    let isWatched: (Item) -> Bool
    let onSelect: (Item) -> Void

    @State private var result = BrowseResult<Item>()
    @State private var isComputing = false
    /// First item of the last row that appeared (a plain class: changing it redraws nothing).
    @State private var scrolling = BrowseScrollMemory()

    @AppStorage(PosterLayout.storageKey) private var postersPerRow = PosterLayout.defaultCount
    private var columns: [GridItem] { PosterLayout.columns(postersPerRow) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 20) {
                SectionHeader(title: title)
                if !result.flat.isEmpty {
                    Text("\(result.flat.count)")
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
            .padding(.horizontal, 50)

            if !activeFilters.isEmpty {
                HStack(spacing: 12) {
                    ForEach(activeFilters, id: \.self) { text in
                        Text(text)
                            .font(.system(size: 20, weight: .medium))
                            .foregroundStyle(Color.white.opacity(0.85))
                            .lineLimit(1)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 7)
                            .background(Capsule().fill(Color.white.opacity(0.14)))
                    }
                }
                .padding(.horizontal, 50)
                .padding(.top, 10)
            }

            if result.flat.isEmpty {
                if isComputing {
                    ProgressView()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    Text(emptyText)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            } else if result.grouping.hasShelves && !result.shelves.isEmpty {
                shelfList
                    .id(result.filter)   // another genre starts from the top
            } else {
                gridList
                    .id(result.filter)
            }
        }
        .task(id: key) {
            await recompute()
        }
    }

    private var gridList: some View {
        ScrollView {
            LazyVGrid(columns: columns, spacing: 50) {
                ForEach(result.flat) { item in
                    card(item)
                        .onAppear { prefetchRows(around: item) }
                }
            }
            .padding(.horizontal, 50)
            .padding(.top, 20)
            .padding(.bottom, 40)
        }
    }

    private var shelfList: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 30) {
                ForEach(result.shelves) { shelf in
                    VStack(alignment: .leading, spacing: 6) {
                        Text(shelf.title)
                            .font(.system(size: 32, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 50)
                        ScrollView(.horizontal, showsIndicators: false) {
                            LazyHStack(alignment: .top, spacing: PosterLayout.spacing) {
                                ForEach(shelf.items) { item in
                                    card(item)
                                        .containerRelativeFrame(.horizontal, count: min(max(postersPerRow, 4), 6),
                                                                spacing: PosterLayout.spacing)
                                }
                            }
                            .padding(.horizontal, 50)
                            .padding(.top, 20)
                            .padding(.bottom, 30)
                        }
                        .scrollClipDisabled()
                    }
                    .onAppear { prefetchShelves(after: shelf.id) }
                }
            }
            .padding(.bottom, 20)
        }
    }

    private func card(_ item: Item) -> some View {
        BrowseCard(token: item.hashValue,
                   title: item.displayName,
                   imageURL: item.posterImageURL,
                   isWatched: isWatched(item),
                   criticScore: scores[item.id]) {
            onSelect(item)
        }
        .equatable()
    }

    /// Once per row: loads the posters of the three rows that come next, in the direction of the scrolling.
    private func prefetchRows(around item: Item) {
        let perRow = min(max(postersPerRow, 4), 6)
        guard let place = result.positions[item.id], place % perRow == 0 else { return }
        let goingUp = place < scrolling.lastPlace
        scrolling.lastPlace = place
        let ahead = 3 * perRow
        let range = goingUp ? max(place - ahead, 0)..<place
            : min(place + perRow, result.flat.count)..<min(place + perRow + ahead, result.flat.count)
        // Nearest row first.
        let items = goingUp ? Array(result.flat[range].reversed()) : Array(result.flat[range])
        PosterPrefetcher.shared.prefetch(items.compactMap { $0.posterImageURL })
    }

    /// Shelves: the first posters of the next two.
    private func prefetchShelves(after id: String) {
        guard let place = result.shelves.firstIndex(where: { $0.id == id }) else { return }
        let visible = min(max(postersPerRow, 4), 6) + 1
        let next = result.shelves.dropFirst(place + 1).prefix(2)
        PosterPrefetcher.shared.prefetch(next.flatMap { shelf in
            shelf.items.prefix(visible).compactMap { $0.posterImageURL }
        })
    }

    private func recompute() async {
        if !key.search.isEmpty {
            // Debounce typing.
            try? await Task.sleep(for: .milliseconds(300))
            if Task.isCancelled { return }
        }
        let snapshotIndex = index
        let snapshotKey = key
        let snapshotHidden = hidden
        let snapshotScores = scores
        let previous = result
        // Only shown while there is nothing on screen; don't redraw the list for it otherwise.
        if previous.flat.isEmpty { isComputing = true }
        let computed = await Task.detached(priority: .userInitiated) { () -> BrowseResult<Item>? in
            let new = BrowseEngine.compute(index: snapshotIndex, key: snapshotKey, hidden: snapshotHidden,
                                           scores: snapshotScores)
            // A catalogue refresh often changes nothing visible: then leave the list alone.
            return BrowseEngine.isSame(previous, new) ? nil : new
        }.value
        if Task.isCancelled { return }
        if let computed { result = computed }
        if isComputing { isComputing = false }
        await Self.prepareTitles((computed ?? previous).flat)
    }

    /// Cleans the titles ahead of scrolling, off the main thread (the results are cached).
    private nonisolated static func prepareTitles(_ items: [Item]) async {
        for item in items {
            if Task.isCancelled { return }
            _ = item.displayName
        }
    }
}

private final class BrowseScrollMemory {
    var lastPlace = 0
}

/// A poster in the browse grid or shelves, redrawn only when what it shows (or its item) changes.
private struct BrowseCard: View, Equatable {
    /// Hash of the whole item, so the stored action never keeps an outdated one.
    let token: Int
    let title: String
    let imageURL: URL?
    let isWatched: Bool
    let criticScore: Int?
    let action: () -> Void

    nonisolated static func == (a: BrowseCard, b: BrowseCard) -> Bool {
        a.token == b.token && a.isWatched == b.isWatched && a.criticScore == b.criticScore
    }

    var body: some View {
        PosterCard(title: title, imageURL: imageURL, isWatched: isWatched,
                   criticScore: criticScore, action: action)
    }
}
