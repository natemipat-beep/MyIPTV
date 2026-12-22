import Foundation

/// What movies and series have in common for browsing.
protocol CatalogEntry: Identifiable, Hashable where ID == Int {
    var name: String { get }
    var displayName: String { get }
    var genres: [String] { get }
    var year: Int? { get }
    var added: Int? { get }
    var posterImageURL: URL? { get }
}

extension VODItem: CatalogEntry {
    var posterImageURL: URL? { posterURLValue }
}

extension SeriesItem: CatalogEntry {
    var posterImageURL: URL? { coverURLValue }
}

/// Immutable, precomputed lookup tables. Built off the main thread; views only do dictionary lookups.
struct CatalogIndex<Item: CatalogEntry> {
    var all: [Item] = []
    var recent: [Item] = []
    var byGenre: [String: [Item]] = [:]
    var byYear: [Int: [Item]] = [:]
    var genres: [String] = []
    var years: [Int] = []

    static var empty: CatalogIndex<Item> { CatalogIndex<Item>() }

    /// Pure function: safe to call from any thread.
    static func build(from items: [Item]) -> CatalogIndex<Item> {
        let ordered = items.sorted { a, b in
            let ya = a.year ?? 0
            let yb = b.year ?? 0
            if ya != yb { return ya > yb }
            let c = a.name.localizedCaseInsensitiveCompare(b.name)
            if c != .orderedSame { return c == .orderedAscending }
            return a.id < b.id
        }
        var byGenre: [String: [Item]] = [:]
        var byYear: [Int: [Item]] = [:]
        var display: [String: String] = [:]
        /// Provider's spelling → name used in the app (looked up once per spelling: the list is long).
        var names: [String: String] = [:]
        for item in ordered {
            var seen = Set<String>()
            for spelling in item.genres {
                let genre = names[spelling] ?? GenreNames.canonical(spelling)
                names[spelling] = genre
                let key = genre.lowercased()
                if !seen.insert(key).inserted { continue }
                let shown = display[key] ?? genre
                display[key] = shown
                byGenre[shown, default: []].append(item)
            }
            if let y = item.year { byYear[y, default: []].append(item) }
        }
        let newest = items.sorted { a, b in
            let x = a.added ?? 0
            let y = b.added ?? 0
            return x != y ? x > y : a.id > b.id
        }
        var index = CatalogIndex<Item>()
        index.all = ordered
        index.recent = Array(newest.prefix(200))
        index.byGenre = byGenre
        index.byYear = byYear
        index.genres = byGenre.keys.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
        index.years = byYear.keys.sorted(by: >)
        return index
    }
}
