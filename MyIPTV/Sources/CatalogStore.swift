import Foundation
import Observation

/// Holds the full movie and series lists for the session and builds genre / year browsing from them.
/// Genres and years missing from the provider's list are looked up in the background and cached on disk.
@MainActor
@Observable
final class CatalogStore {
    struct CachedMeta: Codable {
        var genres: [String]
        var year: Int?
    }

    // MARK: Lists and state

    private(set) var isLoadingMovies = false
    private(set) var isLoadingSeries = false
    private(set) var moviesLoaded = false
    private(set) var seriesLoaded = false
    private(set) var moviesError: String?
    private(set) var seriesError: String?

    // Enrichment progress.
    private(set) var movieEnrichDone = 0
    private(set) var movieEnrichTotal = 0
    private(set) var isEnrichingMovies = false
    private(set) var seriesEnrichDone = 0
    private(set) var seriesEnrichTotal = 0
    private(set) var isEnrichingSeries = false

    // Derived data.
    private(set) var movieGenres: [String] = []
    private(set) var movieYears: [Int] = []
    private(set) var recentlyAddedMovies: [VODItem] = []
    private(set) var seriesGenres: [String] = []
    private(set) var seriesYears: [Int] = []
    private(set) var recentlyAddedSeries: [SeriesItem] = []

    @ObservationIgnored private var allMovies: [VODItem] = []
    @ObservationIgnored private var allSeries: [SeriesItem] = []
    @ObservationIgnored private var moviesByGenre: [String: [VODItem]] = [:]
    @ObservationIgnored private var moviesByYear: [Int: [VODItem]] = [:]
    @ObservationIgnored private var seriesByGenre: [String: [SeriesItem]] = [:]
    @ObservationIgnored private var seriesByYear: [Int: [SeriesItem]] = [:]

    @ObservationIgnored private var meta: [String: CachedMeta] = [:]
    @ObservationIgnored private var unsavedCount = 0
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var movieTask: Task<Void, Never>?
    @ObservationIgnored private var seriesTask: Task<Void, Never>?
    @ObservationIgnored private var lastDerive: [Bool: Date] = [:]

    private static let maxConcurrent = 4

    init() {
        loadMetaFromDisk()
    }

    // MARK: Queries

    func movies(inGenre genre: String) -> [VODItem] {
        moviesByGenre[genre.lowercased()] ?? []
    }

    func movies(inYear year: Int) -> [VODItem] {
        moviesByYear[year] ?? []
    }

    func series(inGenre genre: String) -> [SeriesItem] {
        seriesByGenre[genre.lowercased()] ?? []
    }

    func series(inYear year: Int) -> [SeriesItem] {
        seriesByYear[year] ?? []
    }

    // MARK: Loading

    func loadMovies(client: XtreamClient, force: Bool = false) async {
        if isLoadingMovies { return }
        if moviesLoaded && !force { return }
        let gen = generation
        isLoadingMovies = true
        moviesError = nil
        defer { isLoadingMovies = false }
        do {
            var list = try await client.allMovies()
            guard gen == generation else { return }
            for i in list.indices {
                if let cached = meta["m\(list[i].id)"] {
                    if list[i].genres.isEmpty { list[i].genres = cached.genres }
                    if list[i].year == nil { list[i].year = cached.year }
                }
            }
            allMovies = list
            moviesLoaded = true
            deriveMovies()
            startEnrichment(movies: true, client: client)
        } catch {
            guard gen == generation else { return }
            moviesError = error.localizedDescription
        }
    }

    func loadSeries(client: XtreamClient, force: Bool = false) async {
        if isLoadingSeries { return }
        if seriesLoaded && !force { return }
        let gen = generation
        isLoadingSeries = true
        seriesError = nil
        defer { isLoadingSeries = false }
        do {
            var list = try await client.allSeries()
            guard gen == generation else { return }
            for i in list.indices {
                if let cached = meta["s\(list[i].id)"] {
                    if list[i].genres.isEmpty { list[i].genres = cached.genres }
                    if list[i].year == nil { list[i].year = cached.year }
                }
            }
            allSeries = list
            seriesLoaded = true
            deriveSeries()
            startEnrichment(movies: false, client: client)
        } catch {
            guard gen == generation else { return }
            seriesError = error.localizedDescription
        }
    }

    /// Called when the user logs out: stops lookups and forgets everything.
    func reset() {
        generation += 1
        movieTask?.cancel()
        seriesTask?.cancel()
        movieTask = nil
        seriesTask = nil
        allMovies = []
        allSeries = []
        meta = [:]
        unsavedCount = 0
        moviesLoaded = false
        seriesLoaded = false
        isLoadingMovies = false
        isLoadingSeries = false
        moviesError = nil
        seriesError = nil
        movieEnrichDone = 0
        movieEnrichTotal = 0
        isEnrichingMovies = false
        seriesEnrichDone = 0
        seriesEnrichTotal = 0
        isEnrichingSeries = false
        deriveMovies()
        deriveSeries()
        try? FileManager.default.removeItem(at: Self.metaURL)
    }

    /// Stores genres/year of a movie whose details page was just opened.
    func record(movie: VODItem, info: MovieInfo) {
        let genres = CatalogParsing.parseGenres(info.genre)
        let year = info.releaseYear.flatMap { CatalogParsing.year(fromDate: $0) }
        let key = "m\(movie.id)"
        meta[key] = CachedMeta(genres: genres, year: year)
        unsavedCount += 1
        if let index = allMovies.firstIndex(where: { $0.id == movie.id }) {
            if !genres.isEmpty { allMovies[index].genres = genres }
            if let year { allMovies[index].year = year }
            deriveMovies()
        }
        saveMetaIfNeeded(force: false)
    }

    // MARK: Background enrichment

    private struct Job: Sendable {
        let key: String
        let movie: VODItem?
        let seriesID: Int
        let title: String
    }

    private struct JobResult: Sendable {
        let key: String
        let genres: [String]
        let year: Int?
        let ok: Bool
    }

    private nonisolated static func run(job: Job, client: XtreamClient) async -> JobResult {
        try? await Task.sleep(for: .milliseconds(100))
        if Task.isCancelled { return JobResult(key: job.key, genres: [], year: nil, ok: false) }
        do {
            if let movie = job.movie {
                let info = try await client.movieInfo(for: movie)
                let genres = CatalogParsing.parseGenres(info.genre)
                let year = info.releaseYear.flatMap { CatalogParsing.year(fromDate: $0) }
                return JobResult(key: job.key, genres: genres, year: year, ok: true)
            } else {
                let result = try await client.seriesGenres(seriesID: job.seriesID, title: job.title)
                return JobResult(key: job.key, genres: result.0, year: result.1, ok: true)
            }
        } catch {
            return JobResult(key: job.key, genres: [], year: nil, ok: false)
        }
    }

    private func startEnrichment(movies isMovies: Bool, client: XtreamClient) {
        var jobs: [Job] = []
        if isMovies {
            for m in allMovies where m.genres.isEmpty && meta["m\(m.id)"] == nil {
                jobs.append(Job(key: "m\(m.id)", movie: m, seriesID: 0, title: m.name))
            }
        } else {
            for s in allSeries where s.genres.isEmpty && meta["s\(s.id)"] == nil {
                jobs.append(Job(key: "s\(s.id)", movie: nil, seriesID: s.id, title: s.name))
            }
        }
        if isMovies {
            movieTask?.cancel()
            movieEnrichDone = 0
            movieEnrichTotal = jobs.count
            isEnrichingMovies = !jobs.isEmpty
        } else {
            seriesTask?.cancel()
            seriesEnrichDone = 0
            seriesEnrichTotal = jobs.count
            isEnrichingSeries = !jobs.isEmpty
        }
        guard !jobs.isEmpty else { return }
        let gen = generation
        let task = Task { [weak self] () -> Void in
            guard let self else { return }
            await self.runEnrichment(jobs: jobs, isMovies: isMovies, client: client, gen: gen)
        }
        if isMovies { movieTask = task } else { seriesTask = task }
    }

    private func runEnrichment(jobs: [Job], isMovies: Bool, client: XtreamClient, gen: Int) async {
        var done = 0
        var failures = 0
        await withTaskGroup(of: JobResult.self) { group in
            var next = 0
            var running = 0
            while next < jobs.count && running < Self.maxConcurrent {
                let job = jobs[next]
                group.addTask { await CatalogStore.run(job: job, client: client) }
                next += 1
                running += 1
            }
            while let result = await group.next() {
                running -= 1
                if gen != self.generation || Task.isCancelled {
                    group.cancelAll()
                    continue
                }
                done += 1
                if result.ok {
                    self.apply(result, isMovies: isMovies)
                } else {
                    failures += 1
                }
                self.publishProgress(done: done, isMovies: isMovies)
                if next < jobs.count {
                    let job = jobs[next]
                    group.addTask { await CatalogStore.run(job: job, client: client) }
                    next += 1
                    running += 1
                }
            }
        }
        guard gen == generation else { return }
        _ = failures
        if isMovies {
            movieEnrichDone = done
            isEnrichingMovies = false
            deriveMovies()
        } else {
            seriesEnrichDone = done
            isEnrichingSeries = false
            deriveSeries()
        }
        saveMetaIfNeeded(force: true)
    }

    private func apply(_ result: JobResult, isMovies: Bool) {
        meta[result.key] = CachedMeta(genres: result.genres, year: result.year)
        unsavedCount += 1
        let idText = result.key.dropFirst()
        guard let id = Int(idText) else { return }
        if isMovies {
            if let index = allMovies.firstIndex(where: { $0.id == id }) {
                if !result.genres.isEmpty { allMovies[index].genres = result.genres }
                if allMovies[index].year == nil { allMovies[index].year = result.year }
            }
        } else {
            if let index = allSeries.firstIndex(where: { $0.id == id }) {
                if !result.genres.isEmpty { allSeries[index].genres = result.genres }
                if allSeries[index].year == nil { allSeries[index].year = result.year }
            }
        }
        saveMetaIfNeeded(force: false)
    }

    /// Publishes progress and refreshes the derived lists at most once every 2 seconds.
    private func publishProgress(done: Int, isMovies: Bool) {
        let now = Date()
        if let last = lastDerive[isMovies], now.timeIntervalSince(last) < 2 { return }
        lastDerive[isMovies] = now
        if isMovies {
            movieEnrichDone = done
            deriveMovies()
        } else {
            seriesEnrichDone = done
            deriveSeries()
        }
    }

    // MARK: Derived data

    private static func sortedFor(_ a: (Int?, String), _ b: (Int?, String)) -> Bool {
        let ya = a.0 ?? 0
        let yb = b.0 ?? 0
        if ya != yb { return ya > yb }
        return a.1.localizedCaseInsensitiveCompare(b.1) == .orderedAscending
    }

    private func deriveMovies() {
        var byGenre: [String: [VODItem]] = [:]
        var display: [String: String] = [:]
        var byYear: [Int: [VODItem]] = [:]
        for m in allMovies {
            for g in m.genres {
                let key = g.lowercased()
                if display[key] == nil { display[key] = g }
                byGenre[key, default: []].append(m)
            }
            if let y = m.year { byYear[y, default: []].append(m) }
        }
        for key in Array(byGenre.keys) {
            byGenre[key]?.sort { Self.sortedFor(($0.year, $0.name), ($1.year, $1.name)) }
        }
        for key in Array(byYear.keys) {
            byYear[key]?.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        }
        moviesByGenre = byGenre
        moviesByYear = byYear
        movieGenres = display.values.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
        movieYears = byYear.keys.sorted(by: >)
        let recent = allMovies.sorted {
            let a = $0.added ?? 0
            let b = $1.added ?? 0
            return a != b ? a > b : $0.id > $1.id
        }
        recentlyAddedMovies = Array(recent.prefix(200))
    }

    private func deriveSeries() {
        var byGenre: [String: [SeriesItem]] = [:]
        var display: [String: String] = [:]
        var byYear: [Int: [SeriesItem]] = [:]
        for s in allSeries {
            for g in s.genres {
                let key = g.lowercased()
                if display[key] == nil { display[key] = g }
                byGenre[key, default: []].append(s)
            }
            if let y = s.year { byYear[y, default: []].append(s) }
        }
        for key in Array(byGenre.keys) {
            byGenre[key]?.sort { Self.sortedFor(($0.year, $0.name), ($1.year, $1.name)) }
        }
        for key in Array(byYear.keys) {
            byYear[key]?.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        }
        seriesByGenre = byGenre
        seriesByYear = byYear
        seriesGenres = display.values.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
        seriesYears = byYear.keys.sorted(by: >)
        let recent = allSeries.sorted {
            let a = $0.added ?? 0
            let b = $1.added ?? 0
            return a != b ? a > b : $0.id > $1.id
        }
        recentlyAddedSeries = Array(recent.prefix(200))
    }

    // MARK: Cache file

    private static var metaURL: URL {
        let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return dir.appendingPathComponent("catalog-meta.json")
    }

    private func loadMetaFromDisk() {
        guard let data = try? Data(contentsOf: Self.metaURL),
              let saved = try? JSONDecoder().decode([String: CachedMeta].self, from: data) else { return }
        meta = saved
    }

    private func saveMetaIfNeeded(force: Bool) {
        guard unsavedCount > 0 else { return }
        if !force && unsavedCount < 50 { return }
        unsavedCount = 0
        if let data = try? JSONEncoder().encode(meta) {
            try? data.write(to: Self.metaURL, options: .atomic)
        }
    }
}
