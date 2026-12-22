import Foundation

/// Movie summaries in English or French from TMDb (The Movie Database), by TMDb ID.
/// Needs the user's own free TMDb API key (Settings → Online services). Results are cached on disk.
actor TMDBService {
    static let shared = TMDBService()
    static let keyStorage = "tmdb.apiKey"

    private static let keyLock = NSLock()
    nonisolated(unsafe) private static var cachedKey: String?

    /// The user's TMDb key, kept in the Keychain (moved there from UserDefaults on first use).
    static var apiKey: String {
        get {
            if DemoMode.isOn { return "" }   // demo mode: TMDb is never contacted
            keyLock.lock(); defer { keyLock.unlock() }
            if let cachedKey { return cachedKey }
            var value = Keychain.string(keyStorage) ?? ""
            if value.isEmpty, let old = UserDefaults.standard.string(forKey: keyStorage), !old.isEmpty {
                value = old
                if Keychain.set(old, for: keyStorage) { UserDefaults.standard.removeObject(forKey: keyStorage) }
            }
            value = value.trimmingCharacters(in: .whitespacesAndNewlines)
            cachedKey = value
            return value
        }
        set {
            let value = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
            keyLock.lock(); cachedKey = value; keyLock.unlock()
            if value.isEmpty {
                Keychain.delete(keyStorage)
            } else if !Keychain.set(value, for: keyStorage) {
                UserDefaults.standard.set(value, forKey: keyStorage)   // fallback if the Keychain is unavailable
                return
            }
            UserDefaults.standard.removeObject(forKey: keyStorage)
        }
    }

    private var cache: [String: String] = [:]     // "id|lang" → summary ("" = none)
    private var loaded = false

    private var fileURL: URL {
        (FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory).appendingPathComponent("tmdb-overviews.json")
    }

    static var hasKey: Bool {
        !apiKey.isEmpty
    }

    /// The summary in the requested language, or nil (no key, not found, or network error).
    func overview(tmdbID: String, language: AppLanguage) async -> String? {
        let key = Self.apiKey
        guard !key.isEmpty else { return nil }
        loadIfNeeded()
        let cacheKey = "\(tmdbID)|\(language.rawValue)"
        if let hit = cache[cacheKey] { return hit.isEmpty ? nil : hit }

        // French: Canadian French first, then France's. English: US.
        let codes = language == .french ? ["fr-CA", "fr-FR"] : ["en-US"]
        var reachedServer = false
        for code in codes {
            guard let result = await fetch(id: tmdbID, language: code, key: key) else { continue }
            reachedServer = true
            if !result.isEmpty {
                store(cacheKey, result)
                return result
            }
        }
        if reachedServer { store(cacheKey, "") }
        return nil
    }

    // MARK: Finding a TMDb ID by title and year

    private var idCache: [String: String] = [:]     // "title|year" → TMDb ID ("" = not found)
    private var idsLoaded = false
    private var idsDirty = 0

    private var idsURL: URL {
        (FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory).appendingPathComponent("tmdb-ids.json")
    }

    private struct SearchResponse: Decodable {
        struct Result: Decodable {
            let id: Int
            let title: String?
            let original_title: String?
            let release_date: String?
        }
        let results: [Result]
    }

    /// TMDb ID for a movie title (and year when known). Cached, including "not found".
    /// Returns nil when there is no key or the request failed (so it's retried later).
    func findID(title: String, year: Int?) async -> String?? {
        let key = Self.apiKey
        guard !key.isEmpty, !title.isEmpty else { return nil }
        loadIDsIfNeeded()
        let cacheKey = "\(Self.simplify(title))|\(year.map(String.init) ?? "")"
        if let hit = idCache[cacheKey] { return .some(hit.isEmpty ? nil : hit) }

        let isToken = key.count > 40
        var components = URLComponents(string: "https://api.themoviedb.org/3/search/movie")!
        var items = [URLQueryItem(name: "query", value: title), URLQueryItem(name: "include_adult", value: "false")]
        if !isToken { items.append(URLQueryItem(name: "api_key", value: key)) }
        components.queryItems = items
        guard let url = components.url else { return nil }
        var request = URLRequest(url: url)
        request.timeoutInterval = 12
        if isToken { request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization") }
        guard let reply = try? await URLSession.shared.data(for: request),
              let http = reply.1 as? HTTPURLResponse else { return nil }
        let data = reply.0
        if http.statusCode == 429 {                 // too many requests: wait a bit, retry later
            try? await Task.sleep(for: .seconds(2))
            return nil
        }
        guard http.statusCode == 200,
              let decoded = try? JSONDecoder().decode(SearchResponse.self, from: data) else { return nil }

        let wanted = Self.simplify(title)
        func yearOf(_ r: SearchResponse.Result) -> Int? { r.release_date.flatMap { Int($0.prefix(4)) } }
        func sameTitle(_ r: SearchResponse.Result) -> Bool {
            Self.simplify(r.title ?? "") == wanted || Self.simplify(r.original_title ?? "") == wanted
        }
        var match: SearchResponse.Result?
        if let year {
            let nearYear = decoded.results.filter { r in yearOf(r).map { abs($0 - year) <= 1 } ?? false }
            match = nearYear.first(where: sameTitle) ?? nearYear.first
        } else {
            match = decoded.results.first(where: sameTitle)
        }
        let found = match.map { String($0.id) }
        idCache[cacheKey] = found ?? ""
        idsDirty += 1
        if idsDirty >= 50 { saveIDs() }
        return .some(found)
    }

    func flushIDs() { if idsDirty > 0 { saveIDs() } }

    private func loadIDsIfNeeded() {
        guard !idsLoaded else { return }
        idsLoaded = true
        if let data = try? Data(contentsOf: idsURL),
           let saved = try? JSONDecoder().decode([String: String].self, from: data) {
            idCache = saved
        }
    }

    private func saveIDs() {
        idsDirty = 0
        if let data = try? JSONEncoder().encode(idCache) {
            try? data.write(to: idsURL, options: .atomic)
        }
    }

    static func simplify(_ s: String) -> String {
        let folded = s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
        return String(folded.unicodeScalars.map { CharacterSet.alphanumerics.contains($0) ? Character($0) : " " })
            .split(separator: " ").joined(separator: " ")
    }

    private struct MovieResponse: Decodable { let overview: String? }

    /// "" when TMDb has no summary in that language, nil on failure.
    private func fetch(id: String, language: String, key: String) async -> String? {
        let digits = id.filter(\.isNumber)
        guard !digits.isEmpty else { return nil }
        // A v3 key is 32 characters; a longer v4 "read access token" goes in the Authorization header.
        let isToken = key.count > 40
        var components = URLComponents(string: "https://api.themoviedb.org/3/movie/\(digits)")!
        var items = [URLQueryItem(name: "language", value: language)]
        if !isToken { items.append(URLQueryItem(name: "api_key", value: key)) }
        components.queryItems = items
        guard let url = components.url else { return nil }
        var request = URLRequest(url: url)
        request.timeoutInterval = 12
        if isToken { request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization") }
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse else { return nil }
            if http.statusCode == 404 { return "" }
            guard http.statusCode == 200 else { return nil }
            let decoded = try JSONDecoder().decode(MovieResponse.self, from: data)
            return decoded.overview?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        } catch {
            return nil
        }
    }

    // MARK: Credits and recommendations

    struct CastMember: Decodable, Hashable, Sendable, Identifiable {
        let id: Int
        let name: String
        let character: String?
        let profile_path: String?
        var profileURL: URL? {
            profile_path.flatMap { URL(string: "https://image.tmdb.org/t/p/w185" + $0) }
        }
    }

    struct CrewMember: Decodable, Hashable, Sendable {
        let id: Int
        let name: String
        let job: String?
    }

    struct Credits: Decodable, Hashable, Sendable {
        let cast: [CastMember]
        let crew: [CrewMember]
        var directors: [String] { crew.filter { $0.job == "Director" }.map(\.name) }
    }

    private struct RecommendationsResponse: Decodable {
        struct Item: Decodable { let id: Int }
        let results: [Item]
    }

    private var creditsCache: [String: Credits] = [:]
    private var recommendationsCache: [String: [String]] = [:]

    /// Cast and crew from TMDb; nil without a key, on 404 or on network error.
    func credits(tmdbID: String, language: String = L10n.current.tmdbCode) async -> Credits? {
        let key = Self.apiKey
        let digits = tmdbID.filter(\.isNumber)
        guard !key.isEmpty, !digits.isEmpty else { return nil }
        let cacheKey = "\(digits)|\(language)"
        if let hit = creditsCache[cacheKey] { return hit }
        guard let data = await fetchJSON(path: "movie/\(digits)/credits", key: key, language: language),
              let decoded = try? JSONDecoder().decode(Credits.self, from: data) else { return nil }
        creditsCache[cacheKey] = decoded
        return decoded
    }

    /// TMDb IDs of recommended movies (falls back to "similar" when empty).
    func recommendations(tmdbID: String, language: String = L10n.current.tmdbCode) async -> [String] {
        let key = Self.apiKey
        let digits = tmdbID.filter(\.isNumber)
        guard !key.isEmpty, !digits.isEmpty else { return [] }
        let recKey = "\(digits)|\(language)"
        if let hit = recommendationsCache[recKey] { return hit }
        var reached = false
        for path in ["recommendations", "similar"] {
            guard let data = await fetchJSON(path: "movie/\(digits)/\(path)", key: key, language: language),
                  let decoded = try? JSONDecoder().decode(RecommendationsResponse.self, from: data) else { continue }
            reached = true
            let ids = decoded.results.map { String($0.id) }
            if !ids.isEmpty {
                recommendationsCache[recKey] = ids
                return ids
            }
        }
        if reached { recommendationsCache[recKey] = [] }
        return []
    }

    /// GET https://api.themoviedb.org/3/<path>; the body on HTTP 200, else nil.
    private func fetchJSON(path: String, key: String, language: String,
                           extra: [URLQueryItem] = []) async -> Data? {
        let isToken = key.count > 40
        guard var components = URLComponents(string: "https://api.themoviedb.org/3/\(path)") else { return nil }
        var items = [URLQueryItem(name: "language", value: language)] + extra
        if !isToken { items.append(URLQueryItem(name: "api_key", value: key)) }
        components.queryItems = items
        guard let url = components.url else { return nil }
        var request = URLRequest(url: url)
        request.timeoutInterval = 12
        if isToken { request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization") }
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              let http = response as? HTTPURLResponse, http.statusCode == 200 else { return nil }
        return data
    }

    // MARK: People (used by Ask Claude)

    private struct PersonSearchResponse: Decodable {
        struct Person: Decodable { let id: Int }
        let results: [Person]
    }

    private struct PersonCreditsResponse: Decodable {
        struct Item: Decodable { let id: Int }
        let cast: [Item]?
        let crew: [Item]?
    }

    private var personIDCache: [String: Int?] = [:]
    private var personCreditsCache: [Int: Set<String>] = [:]

    /// TMDb person ID for a name (best match), or nil.
    func personID(name: String) async -> Int? {
        let key = Self.apiKey
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty, !trimmed.isEmpty else { return nil }
        let cacheKey = Self.simplify(trimmed)
        if let hit = personIDCache[cacheKey] { return hit }
        guard let data = await fetchJSON(path: "search/person", key: key, language: "en-US",
                                         extra: [URLQueryItem(name: "query", value: trimmed)]),
              let decoded = try? JSONDecoder().decode(PersonSearchResponse.self, from: data) else { return nil }
        let found = decoded.results.first?.id
        personIDCache[cacheKey] = .some(found)
        return found
    }

    /// TMDb IDs (as strings) of every movie the person acted in or worked on.
    func movieIDs(withPerson personID: Int) async -> Set<String> {
        let key = Self.apiKey
        guard !key.isEmpty else { return [] }
        if let hit = personCreditsCache[personID] { return hit }
        guard let data = await fetchJSON(path: "person/\(personID)/movie_credits", key: key, language: "en-US"),
              let decoded = try? JSONDecoder().decode(PersonCreditsResponse.self, from: data) else { return [] }
        let ids = Set((decoded.cast ?? []).map { String($0.id) } + (decoded.crew ?? []).map { String($0.id) })
        personCreditsCache[personID] = ids
        return ids
    }

    /// Clears cached "no summary" answers (e.g. after entering a key).
    func clearMisses() {
        loadIfNeeded()
        cache = cache.filter { !$0.value.isEmpty }
        save()
    }

    private func loadIfNeeded() {
        guard !loaded else { return }
        loaded = true
        if let data = try? Data(contentsOf: fileURL),
           let saved = try? JSONDecoder().decode([String: String].self, from: data) {
            cache = saved
        }
    }

    private func store(_ key: String, _ value: String) {
        cache[key] = value
        save()
    }

    private func save() {
        if let data = try? JSONEncoder().encode(cache) {
            try? data.write(to: fileURL, options: .atomic)
        }
    }
}
