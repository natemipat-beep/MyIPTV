import Foundation

/// Movie summaries in English or French from TMDb (The Movie Database), by TMDb ID.
/// Needs the user's own free TMDb API key (Settings → Summaries). Results are cached on disk.
actor TMDBService {
    static let shared = TMDBService()
    static let keyStorage = "tmdb.apiKey"

    private var cache: [String: String] = [:]     // "id|lang" → summary ("" = none)
    private var loaded = false

    private var fileURL: URL {
        (FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory).appendingPathComponent("tmdb-overviews.json")
    }

    static var hasKey: Bool {
        !(UserDefaults.standard.string(forKey: keyStorage) ?? "").trimmingCharacters(in: .whitespaces).isEmpty
    }

    /// The summary in the requested language, or nil (no key, not found, or network error).
    func overview(tmdbID: String, language: AppLanguage) async -> String? {
        let key = (UserDefaults.standard.string(forKey: Self.keyStorage) ?? "").trimmingCharacters(in: .whitespaces)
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
