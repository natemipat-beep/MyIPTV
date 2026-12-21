import Foundation

/// Providers often list one movie several times (4K, HD, French, MULTI…). This merges entries with the
/// same cleaned title and year into one poster, and remembers every version for the movie page.
enum MovieVersions {
    struct Merged: Sendable {
        /// One entry per movie (the best-quality version, with genres/year/TMDb filled from all versions).
        let list: [VODItem]
        /// Any version's ID → all versions of that movie, best first. Only for movies with 2+ versions.
        let versions: [Int: [VODItem]]
    }

    static func merge(_ items: [VODItem]) -> Merged {
        var order: [String] = []
        var groups: [String: [VODItem]] = [:]
        for item in items {
            let key = groupKey(item)
            if groups[key] == nil { order.append(key) }
            groups[key, default: []].append(item)
        }
        var list: [VODItem] = []
        list.reserveCapacity(order.count)
        var versions: [Int: [VODItem]] = [:]
        for key in order {
            guard let group = groups[key] else { continue }
            if group.count == 1 {
                list.append(group[0])
                continue
            }
            let sorted = group.sorted { a, b in
                let qa = quality(a.name), qb = quality(b.name)
                if qa != qb { return qa > qb }
                let x = a.added ?? 0, y = b.added ?? 0
                if x != y { return x > y }
                return a.id < b.id
            }
            var best = sorted[0]
            var seen = Set(best.genres.map { $0.lowercased() })
            for other in sorted.dropFirst() {
                for g in other.genres where seen.insert(g.lowercased()).inserted { best.genres.append(g) }
                if best.year == nil { best.year = other.year }
                if best.tmdbID == nil { best.tmdbID = other.tmdbID }
                if let added = other.added, added > (best.added ?? 0) { best.added = added }
                if best.posterURL?.isEmpty ?? true, let poster = other.posterURL, !poster.isEmpty {
                    best = VODItem(id: best.id, name: best.name, posterURL: poster,
                                   fileExtension: best.fileExtension, categoryID: best.categoryID,
                                   genres: best.genres, year: best.year, added: best.added, tmdbID: best.tmdbID)
                }
            }
            list.append(best)
            for v in sorted { versions[v.id] = sorted }
        }
        return Merged(list: list, versions: versions)
    }

    private static func groupKey(_ item: VODItem) -> String {
        let title = CatalogParsing.cleanTitle(item.name)
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
        let simple = String(title.unicodeScalars.map { CharacterSet.alphanumerics.contains($0) ? Character($0) : " " })
            .split(separator: " ").joined(separator: " ")
        return "\(simple)|\(item.year.map(String.init) ?? "?")"
    }

    /// 3 = 4K, 2 = 1080p, 1 = HD/720p, 0 = unknown.
    static func quality(_ name: String) -> Int {
        let upper = name.uppercased()
        if upper.contains("4K") || upper.contains("UHD") || upper.contains("2160") { return 3 }
        if upper.contains("1080") || upper.contains("FHD") { return 2 }
        if upper.contains("720") || tokens(name).contains("HD") { return 1 }
        return 0
    }

    private static let languageTags: [String] = [
        "MULTI", "VOSTFR", "VOST", "VFF", "VFQ", "VF", "VO", "FR", "EN", "US", "UK", "CA", "QC",
        "DE", "ES", "IT", "PT", "NL", "AR", "TR",
    ]

    private static func tokens(_ name: String) -> [String] {
        name.uppercased()
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber })
            .map(String.init)
    }

    /// Short label for the version picker, e.g. "FR · 4K" or "MULTI · 1080p".
    static func label(for item: VODItem, index: Int) -> String {
        let words = tokens(item.name)
        var parts: [String] = []
        for tag in languageTags where words.contains(tag) && !parts.contains(tag) {
            parts.append(tag)
        }
        switch quality(item.name) {
        case 3: parts.append("4K")
        case 2: parts.append("1080p")
        case 1: parts.append(item.name.uppercased().contains("720") ? "720p" : "HD")
        default: break
        }
        if parts.isEmpty { return "Version \(index + 1)" }
        return parts.joined(separator: " · ")
    }

    /// Readable description for the "Available versions" list, e.g. "4K · Multi-language" or "1080p · French".
    static func describe(_ item: VODItem) -> String {
        let words = tokens(item.name)
        var parts: [String] = []
        switch quality(item.name) {
        case 3: parts.append("4K")
        case 2: parts.append("1080p")
        case 1: parts.append(item.name.uppercased().contains("720") ? "720p" : "HD")
        default: break
        }
        var languages: [String] = []
        func add(_ text: String) { if !languages.contains(text) { languages.append(text) } }
        for word in words {
            switch word {
            case "MULTI": add(tr("Multi-language", "Multilingue"))
            case "VOSTFR", "VOST": add(tr("Original, French subtitles", "VO sous-titrée français"))
            case "VFQ", "QC": add(tr("French (Québec)", "Français (Québec)"))
            case "FR", "VF", "VFF": add(tr("French", "Français"))
            case "EN", "US", "UK": add(tr("English", "Anglais"))
            case "VO": add(tr("Original version", "Version originale"))
            case "DE": add(tr("German", "Allemand"))
            case "ES": add(tr("Spanish", "Espagnol"))
            case "IT": add(tr("Italian", "Italien"))
            case "PT": add(tr("Portuguese", "Portugais"))
            case "NL": add(tr("Dutch", "Néerlandais"))
            case "AR": add(tr("Arabic", "Arabe"))
            case "TR": add(tr("Turkish", "Turc"))
            default: break
            }
        }
        parts.append(contentsOf: languages)
        return parts.isEmpty ? tr("Standard version", "Version standard") : parts.joined(separator: " · ")
    }

    /// Short quality tag shown on the right of a version row.
    static func qualityTag(_ item: VODItem) -> String {
        switch quality(item.name) {
        case 3: return "4K"
        case 2, 1: return "HD"
        default: return "SD"
        }
    }

    /// Labels for all versions, made unique ("FR · HD", "FR · HD (2)").
    static func labels(for versions: [VODItem]) -> [String] {
        var used: [String: Int] = [:]
        return versions.enumerated().map { index, item in
            let base = label(for: item, index: index)
            let count = (used[base] ?? 0) + 1
            used[base] = count
            return count == 1 ? base : "\(base) (\(count))"
        }
    }
}
