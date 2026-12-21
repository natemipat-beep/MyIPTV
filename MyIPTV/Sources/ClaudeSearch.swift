import Foundation

/// "Ask Claude": natural-language search (French, English or mixed) for the library.
/// Claude turns the request into a structured Plan; the matching against the library happens on the device.
enum ClaudeSearch {
    static let keyStorage = "anthropic.apiKey"

    private static let keyLock = NSLock()
    nonisolated(unsafe) private static var cachedKey: String?

    /// The user's Claude API key, kept in the Keychain. Never logged or shown.
    static var apiKey: String {
        get {
            if DemoMode.isOn { return "" }   // demo mode: Claude is never contacted
            keyLock.lock(); defer { keyLock.unlock() }
            if let cachedKey { return cachedKey }
            let value = (Keychain.string(keyStorage) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            cachedKey = value
            return value
        }
        set {
            let value = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
            keyLock.lock(); cachedKey = value; keyLock.unlock()
            if value.isEmpty {
                Keychain.delete(keyStorage)
            } else {
                Keychain.set(value, for: keyStorage)
            }
        }
    }

    static var hasKey: Bool { !apiKey.isEmpty }

    // MARK: Plan

    struct Plan: Decodable, Sendable {
        struct Title: Decodable, Sendable {
            var title: String = ""
            var frenchTitle: String?
            var year: Int?

            init(from decoder: Decoder) throws {
                let c = try decoder.container(keyedBy: CodingKeys.self)
                title = (try? c.decodeIfPresent(String.self, forKey: .title)) ?? ""
                frenchTitle = try? c.decodeIfPresent(String.self, forKey: .frenchTitle)
                year = Plan.lenientInt(c, .year)
            }
            enum CodingKeys: String, CodingKey { case title, frenchTitle, year }
        }

        var summary: String = ""
        var kind: String = "any"
        var titles: [Title] = []
        var genres: [String] = []
        var yearFrom: Int?
        var yearTo: Int?
        var people: [String] = []
        var minCriticScore: Int?
        var maxRuntimeMinutes: Int?

        enum CodingKeys: String, CodingKey {
            case summary, kind, titles, genres, yearFrom, yearTo, people, minCriticScore, maxRuntimeMinutes
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            summary = (try? c.decodeIfPresent(String.self, forKey: .summary)) ?? ""
            kind = ((try? c.decodeIfPresent(String.self, forKey: .kind)) ?? "any").lowercased()
            titles = (try? c.decodeIfPresent([Title].self, forKey: .titles)) ?? []
            genres = (try? c.decodeIfPresent([String].self, forKey: .genres)) ?? []
            yearFrom = Plan.lenientInt(c, .yearFrom)
            yearTo = Plan.lenientInt(c, .yearTo)
            people = (try? c.decodeIfPresent([String].self, forKey: .people)) ?? []
            minCriticScore = Plan.lenientInt(c, .minCriticScore)
            maxRuntimeMinutes = Plan.lenientInt(c, .maxRuntimeMinutes)
        }

        /// Numbers may arrive as 1999, 1999.0 or "1999".
        fileprivate static func lenientInt<K: CodingKey>(_ c: KeyedDecodingContainer<K>, _ key: K) -> Int? {
            if let i = try? c.decodeIfPresent(Int.self, forKey: key) { return i }
            if let d = try? c.decodeIfPresent(Double.self, forKey: key) { return Int(d) }
            if let s = try? c.decodeIfPresent(String.self, forKey: key) { return Int(s.trimmingCharacters(in: .whitespaces)) }
            return nil
        }

        /// True when any filter field was given (genres, years, people, minimum score).
        var hasFilters: Bool {
            !genres.isEmpty || yearFrom != nil || yearTo != nil || !people.isEmpty || minCriticScore != nil
        }
    }

    struct ClaudeError: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    // MARK: Request

    private static func systemPrompt(language: AppLanguage) -> String {
        let lang = language == .french ? "French" : "English"
        return """
        You are a movie and TV search helper for a personal IPTV library. The user describes what they want to watch, in French, English or a mix of both. \
        Reply with ONLY a JSON object: no prose, no code fences. Keys:
        "summary": one short sentence in \(lang) describing what you looked for;
        "kind": "movie", "series" or "any";
        "titles": up to 25 objects {"title": original/English title, "frenchTitle": French title if different, else null, "year": number or null}, best matches first;
        "genres": list of genre names, each given in BOTH English and French forms, e.g. ["Comedy","Comédie"];
        "yearFrom", "yearTo": numbers or null;
        "people": actor or director names mentioned;
        "minCriticScore": number from 0 to 100 or null;
        "maxRuntimeMinutes": number or null.
        Use null or an empty list for anything the user did not ask for.
        """
    }

    static func interpret(_ query: String, language: AppLanguage) async throws -> Plan {
        let key = apiKey
        guard !key.isEmpty else {
            throw ClaudeError(message: tr("Add a Claude API key in Settings.", "Ajoutez une clé API Claude dans les Réglages."))
        }
        guard let url = URL(string: "https://api.anthropic.com/v1/messages") else {
            throw ClaudeError(message: "Invalid URL")
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 30
        request.setValue(key, forHTTPHeaderField: "x-api-key")
        request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        request.setValue("application/json", forHTTPHeaderField: "content-type")
        let body: [String: Any] = [
            "model": "claude-haiku-5-5",
            "max_tokens": 1200,
            "system": systemPrompt(language: language),
            "messages": [["role": "user", "content": query]],
        ]
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw ClaudeError(message: tr("No response from Claude.", "Aucune réponse de Claude."))
        }
        guard (200..<300).contains(http.statusCode) else {
            var detail = ""
            if let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let error = object["error"] as? [String: Any],
               let message = error["message"] as? String {
                detail = message
            }
            throw ClaudeError(message: "Claude \(http.statusCode)" + (detail.isEmpty ? "" : ": " + detail))
        }

        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let blocks = object["content"] as? [[String: Any]],
              let text = blocks.first(where: { ($0["type"] as? String) == "text" })?["text"] as? String,
              let open = text.firstIndex(of: "{"),
              let close = text.lastIndex(of: "}"), open <= close else {
            throw ClaudeError(message: tr("Claude's answer could not be read.", "La réponse de Claude est illisible."))
        }
        let json = String(text[open...close])
        do {
            return try JSONDecoder().decode(Plan.self, from: Data(json.utf8))
        } catch {
            throw ClaudeError(message: tr("Claude's answer could not be read.", "La réponse de Claude est illisible."))
        }
    }

    // MARK: Matching

    /// Lowercase, no diacritics, non-alphanumerics become single spaces.
    nonisolated static func fold(_ s: String) -> String {
        let folded = s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
        let mapped = String(folded.unicodeScalars.map { CharacterSet.alphanumerics.contains($0) ? Character($0) : " " })
        return mapped.split(separator: " ").joined(separator: " ")
    }

    private nonisolated static func yearsClose(_ a: Int?, _ b: Int?) -> Bool {
        guard let a, let b else { return true }
        return abs(a - b) <= 1
    }

    /// Library movies and series named in the plan, in Claude's order.
    nonisolated static func suggestions(plan: Plan, movies: [VODItem], series: [SeriesItem])
        -> (movies: [VODItem], series: [SeriesItem]) {
        var moviesByTitle: [String: [VODItem]] = [:]
        for m in movies { moviesByTitle[fold(m.displayName), default: []].append(m) }
        var seriesByTitle: [String: [SeriesItem]] = [:]
        for s in series { seriesByTitle[fold(s.displayName), default: []].append(s) }

        var outMovies: [VODItem] = []
        var outSeries: [SeriesItem] = []
        var seenMovies = Set<Int>()
        var seenSeries = Set<Int>()
        for t in plan.titles {
            let names = [t.title, t.frenchTitle ?? ""].map(fold).filter { !$0.isEmpty }
            for name in names {
                if plan.kind != "series" {
                    for m in moviesByTitle[name] ?? [] {
                        if yearsClose(m.year, t.year), seenMovies.insert(m.id).inserted { outMovies.append(m) }
                    }
                }
                if plan.kind != "movie" {
                    for s in seriesByTitle[name] ?? [] {
                        if yearsClose(s.year, t.year), seenSeries.insert(s.id).inserted { outSeries.append(s) }
                    }
                }
            }
            if outMovies.count + outSeries.count >= 25 { break }
        }
        return (Array(outMovies.prefix(25)), Array(outSeries.prefix(25)))
    }

    /// Library movies that fit the plan's genres, years, people and score. Empty when the plan has no filters.
    /// `critic` is a snapshot of ReviewStore.criticByMovie (movie id → 0–100).
    static func filtered(plan: Plan, movies: [VODItem], critic: [Int: Int]) async -> [VODItem] {
        guard plan.hasFilters, plan.kind != "series" else { return [] }

        // People need TMDb; without a key they are ignored.
        var allowedTMDB: Set<String>?
        let names = plan.people.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        if !names.isEmpty && TMDBService.hasKey {
            var union = Set<String>()
            var resolvedAny = false
            for name in names {
                if let id = await TMDBService.shared.personID(name: name) {
                    resolvedAny = true
                    union.formUnion(await TMDBService.shared.movieIDs(withPerson: id))
                }
            }
            if resolvedAny { allowedTMDB = union }
        }

        let wantedGenres = Set(plan.genres.map(fold).filter { !$0.isEmpty })
        let from = plan.yearFrom
        let to = plan.yearTo
        let minScore = plan.minCriticScore
        let allowed = allowedTMDB

        return await Task.detached(priority: .userInitiated) { () -> [VODItem] in
            var result: [VODItem] = []
            for m in movies {
                if !wantedGenres.isEmpty {
                    let own = Set(m.genres.map(fold))
                    if own.isDisjoint(with: wantedGenres) { continue }
                }
                if from != nil || to != nil {
                    guard let y = m.year else { continue }
                    if let from, y < from { continue }
                    if let to, y > to { continue }
                }
                if let minScore {
                    guard let s = critic[m.id], s >= minScore else { continue }
                }
                if let allowed {
                    guard let t = m.tmdbID, allowed.contains(t.filter(\.isNumber)) else { continue }
                }
                result.append(m)
            }
            result.sort { a, b in
                let sa = critic[a.id] ?? -1
                let sb = critic[b.id] ?? -1
                if sa != sb { return sa > sb }
                return (a.year ?? 0) > (b.year ?? 0)
            }
            return Array(result.prefix(60))
        }.value
    }
}
