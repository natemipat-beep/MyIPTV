import Foundation
import Observation
import SwiftUI

/// Critic and audience scores (Rotten Tomatoes, Metacritic, IMDb) from Wikidata, looked up by TMDb ID.
/// Free and keyless. Results are cached on disk; movies with no scores are re-checked after 30 days.
@MainActor
@Observable
final class ReviewStore {
    static let shared = ReviewStore()

    struct Scores: Codable, Equatable, Sendable {
        var rottenTomatoes: Int?     // Tomatometer, 0–100 %
        var metacritic: Int?         // Metascore, 0–100
        var imdb: Double?            // 0–10
        var fetched: Date

        /// One number for filtering: Tomatometer, else Metascore.
        var critic: Int? { rottenTomatoes ?? metacritic }
        var isEmpty: Bool { rottenTomatoes == nil && metacritic == nil && imdb == nil }
    }

    /// Bumped when new scores arrive (observe this to refresh views).
    private(set) var version = 0

    @ObservationIgnored private(set) var criticByMovie: [Int: Int] = [:]
    @ObservationIgnored private var byTMDB: [String: Scores] = [:]
    @ObservationIgnored private var moviesByTMDB: [String: [Int]] = [:]
    @ObservationIgnored private var tmdbByMovie: [Int: String] = [:]
    @ObservationIgnored private var backupPending = false
    @ObservationIgnored private var queue: [String] = []
    @ObservationIgnored private var queued = Set<String>()
    @ObservationIgnored private var isRunning = false
    @ObservationIgnored private var unsaved = 0

    /// New scores redraw the movie pages: in the background, at most once per `refreshInterval`.
    @ObservationIgnored private var lastRefresh = Date.distantPast
    @ObservationIgnored private var refreshPending = false
    private static let refreshInterval: TimeInterval = 20

    private static let batchSize = 120
    private static let retryEmptyAfter: TimeInterval = 30 * 24 * 3600

    private init() {
        if let data = try? Data(contentsOf: Self.fileURL),
           let saved = try? JSONDecoder().decode([String: Scores].self, from: data) {
            byTMDB = saved
        }
        loadBackup()
    }

    // MARK: Public

    /// Movies linked to a TMDb ID / movies with a critic score / lookups still waiting (for status text).
    var linkedMovieCount: Int { tmdbByMovie.count }

    /// TMDb ID already known for a provider movie (survives tvOS clearing its downloads).
    func tmdbID(forMovie id: Int) -> String? { tmdbByMovie[id] }
    var scoredMovieCount: Int { criticByMovie.count }

    /// Provider movies linked to a TMDb ID.
    func movieIDs(forTMDB tmdb: String) -> [Int] { moviesByTMDB[tmdb] ?? [] }
    var pendingCount: Int { queue.count }

    func scores(tmdb: String?) -> Scores? {
        guard let tmdb else { return nil }
        return byTMDB[tmdb]
    }

    /// Links movies to their TMDb IDs and queues lookups for unknown ones.
    func register(_ pairs: [(movieID: Int, tmdb: String)]) {
        guard !pairs.isEmpty else { return }
        var changed = false
        for pair in pairs {
            let tmdb = pair.tmdb
            if tmdbByMovie[pair.movieID] != tmdb { tmdbByMovie[pair.movieID] = tmdb; scheduleBackup() }
            var list = moviesByTMDB[tmdb] ?? []
            if !list.contains(pair.movieID) { list.append(pair.movieID); moviesByTMDB[tmdb] = list }
            if let s = byTMDB[tmdb] {
                if let critic = s.critic, criticByMovie[pair.movieID] != critic {
                    criticByMovie[pair.movieID] = critic
                    changed = true
                }
                if !s.isEmpty || Date().timeIntervalSince(s.fetched) < Self.retryEmptyAfter { continue }
            }
            if queued.insert(tmdb).inserted { queue.append(tmdb) }
        }
        if changed { version += 1 }
        startIfNeeded()
    }

    /// Looks up one movie right away (movie page), ahead of the background queue.
    func fetchNow(tmdb: String) async -> Scores? {
        if DemoMode.isOn { return nil }
        if let s = byTMDB[tmdb], !s.isEmpty { return s }
        let result = await Self.query([tmdb])
        guard let result else { return byTMDB[tmdb] }
        apply(result, requested: [tmdb])
        refreshNow()
        return byTMDB[tmdb]
    }

    // MARK: Background queue

    private func startIfNeeded() {
        if DemoMode.isOn { queue.removeAll(); return }   // demo mode: no review lookups
        guard !isRunning, !queue.isEmpty else { return }
        isRunning = true
        Task { [weak self] () -> Void in
            guard let self else { return }
            await self.drain()
        }
    }

    private func drain() async {
        defer { isRunning = false; refreshNow(); save(force: true) }
        var failures = 0
        while !queue.isEmpty {
            let batch = Array(queue.prefix(Self.batchSize))
            if let result = await Self.query(batch) {
                queue.removeFirst(batch.count)
                apply(result, requested: batch)
                failures = 0
                try? await Task.sleep(for: .seconds(1))
            } else {
                failures += 1
                if failures >= 3 { return }       // Wikidata busy: try again on the next launch
                try? await Task.sleep(for: .seconds(10 * Double(failures)))
            }
        }
    }

    private func apply(_ result: [String: Scores], requested: [String]) {
        let now = Date()
        var changed = false
        for tmdb in requested {
            let s = result[tmdb] ?? Scores(fetched: now)
            byTMDB[tmdb] = s
            unsaved += 1
            if let critic = s.critic {
                for movieID in moviesByTMDB[tmdb] ?? [] where criticByMovie[movieID] != critic {
                    criticByMovie[movieID] = critic
                    changed = true
                }
            }
        }
        if changed {
            refreshPending = true
            if now.timeIntervalSince(lastRefresh) >= Self.refreshInterval { refreshNow() }
            scheduleBackup()
        }
        save(force: false)
    }

    /// Shows the scores received since the last refresh.
    private func refreshNow() {
        guard refreshPending else { return }
        refreshPending = false
        lastRefresh = Date()
        version += 1
    }

    // MARK: Permanent backup (UserDefaults, kept by tvOS even when it clears downloads)

    /// 9 bytes per movie: provider movie ID (4), TMDb ID (4), critic score (1, 255 = none).
    /// 20,000 movies ≈ 180 KB, within tvOS's 500 KB of permanent storage.
    private static let backupKey = "backup.reviews.v1"
    private static let backupMaxMovies = 25_000

    private func loadBackup() {
        guard let data = UserDefaults.standard.data(forKey: Self.backupKey) else { return }
        let bytes = [UInt8](data)
        var offset = 0
        func readUInt32() -> UInt32 {
            var value: UInt32 = 0
            for i in 0..<4 { value |= UInt32(bytes[offset + i]) << (8 * UInt32(i)) }
            offset += 4
            return value
        }
        while offset + 9 <= bytes.count {
            let movieID = Int(readUInt32())
            let tmdb = String(readUInt32())
            let critic = bytes[offset]
            offset += 1
            tmdbByMovie[movieID] = tmdb
            var list = moviesByTMDB[tmdb] ?? []
            if !list.contains(movieID) { list.append(movieID); moviesByTMDB[tmdb] = list }
            if critic <= 100 { criticByMovie[movieID] = Int(critic) }
        }
    }

    /// Saves the backup a few seconds after the last change (not on every score).
    private func scheduleBackup() {
        guard !backupPending else { return }
        backupPending = true
        Task { [weak self] () -> Void in
            try? await Task.sleep(for: .seconds(5))
            self?.writeBackup()
        }
    }

    private func writeBackup() {
        backupPending = false
        var bytes: [UInt8] = []
        bytes.reserveCapacity(min(tmdbByMovie.count, Self.backupMaxMovies) * 9)
        func append(_ value: UInt32) {
            for i in 0..<4 { bytes.append(UInt8((value >> (8 * UInt32(i))) & 0xFF)) }
        }
        var count = 0
        for (movieID, tmdb) in tmdbByMovie {
            guard count < Self.backupMaxMovies,
                  movieID >= 0, movieID <= Int(UInt32.max),
                  let tmdbValue = UInt32(tmdb) else { continue }
            append(UInt32(movieID))
            append(tmdbValue)
            bytes.append(UInt8(clamping: criticByMovie[movieID] ?? 255))
            count += 1
        }
        UserDefaults.standard.set(Data(bytes), forKey: Self.backupKey)
    }

    // MARK: Wikidata

    private struct SPARQLResponse: Decodable {
        struct Value: Decodable { let value: String }
        struct Results: Decodable { let bindings: [[String: Value]] }
        let results: Results
    }

    nonisolated private static let rottenTomatoes = "Q105584"
    nonisolated private static let metacritic = "Q150248"
    nonisolated private static let imdb = "Q37312"
    nonisolated private static let tomatometer = "Q108403393"

    /// Returns scores per TMDb ID, or nil when the request failed.
    nonisolated private static func query(_ ids: [String]) async -> [String: Scores]? {
        let clean = ids.map { $0.filter(\.isNumber) }.filter { !$0.isEmpty }
        guard !clean.isEmpty else { return [:] }
        let values = clean.map { "\"\($0)\"" }.joined(separator: " ")
        let sparql = """
        SELECT ?tmdb ?score ?by ?method ?date WHERE {
          VALUES ?tmdb { \(values) }
          VALUES ?by { wd:\(rottenTomatoes) wd:\(metacritic) wd:\(imdb) }
          ?film wdt:P4947 ?tmdb ; p:P444 ?st .
          ?st ps:P444 ?score ; pq:P447 ?by .
          OPTIONAL { ?st pq:P459 ?method }
          OPTIONAL { ?st pq:P585 ?date }
        }
        """
        guard let url = URL(string: "https://query.wikidata.org/sparql") else { return nil }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 40
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue("application/sparql-results+json", forHTTPHeaderField: "Accept")
        request.setValue("MyIPTV-tvOS/1.0 (personal app)", forHTTPHeaderField: "User-Agent")
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        let body = "query=" + (sparql.addingPercentEncoding(withAllowedCharacters: allowed) ?? "")
        request.httpBody = body.data(using: .utf8)

        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            if let http = response as? HTTPURLResponse, http.statusCode != 200 { return nil }
            let decoded = try JSONDecoder().decode(SPARQLResponse.self, from: data)
            return parse(decoded.results.bindings)
        } catch {
            return nil
        }
    }

    nonisolated private static func parse(_ rows: [[String: SPARQLResponse.Value]]) -> [String: Scores] {
        // Keep the most recent value of each kind.
        var best: [String: [String: (value: String, date: String)]] = [:]
        for row in rows {
            guard let tmdb = row["tmdb"]?.value, let score = row["score"]?.value,
                  let byURI = row["by"]?.value else { continue }
            let by = String(byURI.split(separator: "/").last ?? "")
            let method = row["method"].map { String($0.value.split(separator: "/").last ?? "") }
            let date = row["date"]?.value ?? ""
            let kind: String
            switch by {
            case rottenTomatoes:
                // Tomatometer only (not the average rating or audience score).
                guard score.hasSuffix("%"), method == nil || method == tomatometer else { continue }
                kind = "rt"
            case metacritic:
                guard score.contains("/100") else { continue }
                kind = "mc"
            case imdb:
                guard score.contains("/10") else { continue }
                kind = "imdb"
            default:
                continue
            }
            if let existing = best[tmdb]?[kind], existing.date >= date { continue }
            best[tmdb, default: [:]][kind] = (score, date)
        }
        var result: [String: Scores] = [:]
        let now = Date()
        for (tmdb, kinds) in best {
            var s = Scores(fetched: now)
            if let rt = kinds["rt"]?.value { s.rottenTomatoes = Int(rt.filter(\.isNumber)) }
            if let mc = kinds["mc"]?.value, let first = mc.split(separator: "/").first {
                s.metacritic = Int(first.trimmingCharacters(in: .whitespaces))
            }
            if let im = kinds["imdb"]?.value, let first = im.split(separator: "/").first {
                s.imdb = Double(first.trimmingCharacters(in: .whitespaces))
            }
            result[tmdb] = s
        }
        return result
    }

    // MARK: Disk

    private static var fileURL: URL {
        let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return dir.appendingPathComponent("reviews.json")
    }

    private func save(force: Bool) {
        guard unsaved > 0, force || unsaved >= 300 else { return }
        unsaved = 0
        let snapshot = byTMDB
        let url = Self.fileURL
        Task.detached(priority: .utility) { () -> Void in
            if let data = try? JSONEncoder().encode(snapshot) {
                try? data.write(to: url, options: .atomic)
            }
        }
    }
}

// MARK: - Badges for the movie page

struct ReviewBadges: View {
    let scores: ReviewStore.Scores

    var body: some View {
        HStack(spacing: 22) {
            if let rt = scores.rottenTomatoes {
                HStack(spacing: 8) {
                    Text(rt >= 60 ? "🍅" : "🤢")
                    Text("\(rt)%").fontWeight(.semibold)
                }
            }
            if let mc = scores.metacritic {
                HStack(spacing: 10) {
                    Text("\(mc)")
                        .font(.system(size: 22, weight: .heavy))
                        .foregroundStyle(.black)
                        .frame(width: 46, height: 40)
                        .background(RoundedRectangle(cornerRadius: 6)
                            .fill(mc >= 61 ? Color(red: 0.4, green: 0.8, blue: 0.2)
                                  : mc >= 40 ? Color(red: 1, green: 0.8, blue: 0.2)
                                  : Color(red: 1, green: 0.25, blue: 0.25)))
                    Text("Metacritic").foregroundStyle(.secondary)
                }
            }
            if let imdb = scores.imdb {
                HStack(spacing: 10) {
                    Text("IMDb")
                        .font(.system(size: 20, weight: .black))
                        .foregroundStyle(.black)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(RoundedRectangle(cornerRadius: 5).fill(Color(red: 0.96, green: 0.77, blue: 0.09)))
                    Text(String(format: "%.1f", imdb)).fontWeight(.semibold)
                }
            }
        }
        .font(.system(size: 26))
    }
}
