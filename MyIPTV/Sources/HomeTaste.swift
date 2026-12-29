import Foundation

/// Orders "New for you": recent titles of the genres the user watches or pinned come first,
/// hidden genres are left out.
enum HomeTaste {
    /// How much the user likes each genre (0...1), from the titles watched, started or marked as favorites.
    static func weights(movies: [VODItem], likedMovies: Set<Int>,
                        series: [SeriesItem], likedSeries: Set<Int>) -> [String: Double] {
        var liked: [String: Double] = [:]
        var total: [String: Double] = [:]
        var names: [String: String] = [:]
        func count(_ genres: [String], isLiked: Bool) {
            for genre in keys(genres, cache: &names) {
                total[genre, default: 0] += 1
                if isLiked { liked[genre, default: 0] += 1 }
            }
        }
        for movie in movies { count(movie.genres, isLiked: likedMovies.contains(movie.id)) }
        for item in series { count(item.genres, isLiked: likedSeries.contains(item.id)) }

        // A genre found everywhere (Drama) says less about the user than a rare one.
        var result = liked.reduce(into: [String: Double]()) { result, entry in
            result[entry.key] = entry.value / (total[entry.key] ?? 1).squareRoot()
        }
        let top = result.values.max() ?? 0
        if top > 0 { result = result.mapValues { $0 / top } }
        return result
    }

    /// `recent` is newest first. Without any known taste, that order is kept.
    static func rank<Item: CatalogEntry>(_ recent: [Item], weights: [String: Double],
                                         pinned: String, hidden: String) -> [Item] {
        var names: [String: String] = [:]
        let pinnedKeys = keys(GenreChoices.names(pinned), cache: &names)
        let hiddenKeys = keys(GenreChoices.names(hidden), cache: &names)
        let count = Double(max(recent.count, 1))
        var scored: [(item: Item, score: Double, position: Int)] = []
        for (position, item) in recent.enumerated() {
            let genres = keys(item.genres, cache: &names)
            let isPinned = !genres.isDisjoint(with: pinnedKeys)
            // A pinned genre wins over a hidden one.
            if !isPinned && !genres.isDisjoint(with: hiddenKeys) { continue }
            let best = genres.map { weights[$0] ?? 0 }.sorted(by: >).prefix(2)
            let liking = best.isEmpty ? 0 : best.reduce(0, +) / Double(best.count)
            let freshness = 1 - Double(position) / count
            scored.append((item, liking + (isPinned ? 0.6 : 0) + 0.6 * freshness, position))
        }
        return scored
            .sorted { $0.score != $1.score ? $0.score > $1.score : $0.position < $1.position }
            .map { $0.item }
    }

    /// One key per genre, whatever its spelling or language (each spelling is looked up once).
    private static func keys(_ genres: [String], cache: inout [String: String]) -> Set<String> {
        var result = Set<String>()
        for genre in genres {
            if let known = cache[genre] {
                result.insert(known)
            } else {
                let key = GenreNames.canonical(genre).lowercased()
                cache[genre] = key
                result.insert(key)
            }
        }
        return result
    }
}
