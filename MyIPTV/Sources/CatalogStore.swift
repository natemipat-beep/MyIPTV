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
        var tmdb: String? = nil
        var tmdbChecked: Bool? = nil     // nil for entries saved before TMDb IDs were collected
    }

    // MARK: Lists and state

    private(set) var isLoadingMovies = false
    private(set) var isLoadingSeries = false
    private(set) var moviesLoaded = false
    private(set) var seriesLoaded = false
    private(set) var moviesError: String?
    private(set) var seriesError: String?
    /// When the provider's list was last downloaded, and how many titles were not in the list before.
    @ObservationIgnored private(set) var moviesFetchedAt: Date?
    @ObservationIgnored private(set) var seriesFetchedAt: Date?
    @ObservationIgnored private(set) var moviesAdded = 0
    @ObservationIgnored private(set) var seriesAdded = 0

    // Enrichment progress.
    private(set) var movieEnrichDone = 0
    private(set) var movieEnrichTotal = 0
    private(set) var isEnrichingMovies = false
    private(set) var seriesEnrichDone = 0
    private(set) var seriesEnrichTotal = 0
    private(set) var isEnrichingSeries = false

    // Precomputed browsing indexes (immutable snapshots, replaced as a whole).
    private(set) var movieIndex = CatalogIndex<VODItem>.empty
    private(set) var seriesIndex = CatalogIndex<SeriesItem>.empty
    private(set) var movieIndexVersion = 0
    private(set) var seriesIndexVersion = 0

    @ObservationIgnored private var allMovies: [VODItem] = []
    /// Movies listed more than once by the provider (4K, HD, other languages): any version's ID → all versions.
    @ObservationIgnored private var movieVersions: [Int: [VODItem]] = [:]
    @ObservationIgnored private var allSeries: [SeriesItem] = []
    @ObservationIgnored private var movieSlot: [Int: Int] = [:]
    @ObservationIgnored private var seriesSlot: [Int: Int] = [:]
    @ObservationIgnored private var lastRebuild: [Bool: Date] = [:]
    @ObservationIgnored private var pendingRebuild: [Bool: Bool] = [:]
    @ObservationIgnored private var buildToken: [Bool: Int] = [:]

    @ObservationIgnored private var meta: [String: CachedMeta] = [:]
    @ObservationIgnored private var unsavedCount = 0
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var movieTask: Task<Void, Never>?
    @ObservationIgnored private var seriesTask: Task<Void, Never>?
    @ObservationIgnored private var lastDerive: [Bool: Date] = [:]

    private static let maxConcurrent = 4
    private static let rebuildInterval: TimeInterval = 15

    init() {
        loadMetaFromDisk()
    }

    // MARK: Loading

    func loadMovies(client: XtreamClient, force: Bool = false) async {
        if isLoadingMovies { return }
        if moviesLoaded && !force { return }
        let gen = generation
        isLoadingMovies = true
        moviesError = nil
        defer { isLoadingMovies = false }

        // Instant start: show the list saved last time while the fresh one downloads.
        if !moviesLoaded, var loaded = await Self.readList([VODItem].self, from: Self.moviesListURL), !loaded.isEmpty {
            guard gen == generation else { return }
            for i in loaded.indices where loaded[i].tmdbID == nil {
                loaded[i].tmdbID = ReviewStore.shared.tmdbID(forMovie: loaded[i].id)
            }
            let cached = loaded
            let (built, versions) = await Task.detached(priority: .userInitiated) { () -> (CatalogIndex<VODItem>, [Int: [VODItem]]) in
                let merged = MovieVersions.merge(cached)
                return (CatalogIndex<VODItem>.build(from: merged.list), merged.versions)
            }.value
            guard gen == generation, !moviesLoaded else { return }
            allMovies = cached
            movieSlot = Self.slots(of: cached.map { $0.id })
            movieVersions = versions
            movieIndex = built
            movieIndexVersion += 1
            lastRebuild[true] = Date()
            moviesLoaded = true
            registerReviews(cached)
            statusNote = tr("Movie list: saved copy (\(cached.count)), refreshing…",
                            "Liste des films : copie enregistrée (\(cached.count)), mise à jour…")
            // Start matching right away from the saved list instead of waiting for the provider.
            startTMDBLookup()
        }

        do {
            // Unstructured task: leaving the screen that started the load must not cancel the download.
            var list = try await Task { try await client.allMovies() }.value
            guard gen == generation else { return }
            // An empty answer is a provider problem: the list shown now is kept.
            if list.isEmpty && !allMovies.isEmpty { throw XtreamError.decoding(tr("empty list", "liste vide")) }
            let before = Set(allMovies.map { $0.id })
            for i in list.indices {
                if let cached = meta["m\(list[i].id)"] {
                    if list[i].genres.isEmpty { list[i].genres = cached.genres }
                    if list[i].year == nil { list[i].year = cached.year }
                    if list[i].tmdbID == nil { list[i].tmdbID = cached.tmdb }
                }
                // Permanent backup: still there if tvOS cleared the app's downloads.
                if list[i].tmdbID == nil { list[i].tmdbID = ReviewStore.shared.tmdbID(forMovie: list[i].id) }
            }
            Self.writeList(list, to: Self.moviesListURL)
            registerReviews(list)
            let snapshot = list
            let (built, versions, added) = await Task.detached(priority: .utility) { () -> (CatalogIndex<VODItem>, [Int: [VODItem]], Int) in
                let merged = MovieVersions.merge(snapshot)
                // A new version (4K…) of a movie already listed is not a new movie.
                let new = before.isEmpty ? [] : merged.list.filter { movie in
                    !(merged.versions[movie.id] ?? [movie]).contains { before.contains($0.id) }
                }
                return (CatalogIndex<VODItem>.build(from: merged.list), merged.versions, new.count)
            }.value
            guard gen == generation else { return }
            moviesFetchedAt = Date()
            moviesAdded = added
            allMovies = list
            movieSlot = Self.slots(of: list.map { $0.id })
            movieVersions = versions
            movieIndex = built
            movieIndexVersion += 1
            lastRebuild[true] = Date()
            moviesLoaded = true
            statusNote = tr("Movie list: up to date (\(list.count)).", "Liste des films : à jour (\(list.count)).")
            startEnrichment(movies: true, client: client)
            startTMDBLookup()
        } catch {
            guard gen == generation else { return }
            moviesError = error.localizedDescription
            statusNote = tr("Movie list refresh failed: \(error.localizedDescription)",
                            "Échec de la mise à jour de la liste des films : \(error.localizedDescription)")
        }
    }

    func loadSeries(client: XtreamClient, force: Bool = false) async {
        if isLoadingSeries { return }
        if seriesLoaded && !force { return }
        let gen = generation
        isLoadingSeries = true
        seriesError = nil
        defer { isLoadingSeries = false }

        if !seriesLoaded, let cached = await Self.readList([SeriesItem].self, from: Self.seriesListURL), !cached.isEmpty {
            guard gen == generation else { return }
            let built = await Task.detached(priority: .userInitiated) { () -> CatalogIndex<SeriesItem> in
                CatalogIndex<SeriesItem>.build(from: cached)
            }.value
            guard gen == generation, !seriesLoaded else { return }
            allSeries = cached
            seriesSlot = Self.slots(of: cached.map { $0.id })
            seriesIndex = built
            seriesIndexVersion += 1
            lastRebuild[false] = Date()
            seriesLoaded = true
        }

        do {
            var list = try await Task { try await client.allSeries() }.value
            guard gen == generation else { return }
            if list.isEmpty && !allSeries.isEmpty { throw XtreamError.decoding(tr("empty list", "liste vide")) }
            let before = Set(allSeries.map { $0.id })
            for i in list.indices {
                if let cached = meta["s\(list[i].id)"] {
                    if list[i].genres.isEmpty { list[i].genres = cached.genres }
                    if list[i].year == nil { list[i].year = cached.year }
                }
            }
            Self.writeList(list, to: Self.seriesListURL)
            let snapshot = list
            let built = await Task.detached(priority: .utility) { () -> CatalogIndex<SeriesItem> in
                return CatalogIndex<SeriesItem>.build(from: snapshot)
            }.value
            guard gen == generation else { return }
            seriesFetchedAt = Date()
            seriesAdded = before.isEmpty ? 0 : list.filter { !before.contains($0.id) }.count
            allSeries = list
            seriesSlot = Self.slots(of: list.map { $0.id })
            seriesIndex = built
            seriesIndexVersion += 1
            lastRebuild[false] = Date()
            seriesLoaded = true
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
        tmdbTask?.cancel()
        tmdbTask = nil
        tmdbLookupDone = 0
        tmdbLookupTotal = 0
        tmdbAttempted = []
        statusNote = ""
        lookupNote = ""
        movieTask = nil
        seriesTask = nil
        allMovies = []
        allSeries = []
        moviesFetchedAt = nil
        seriesFetchedAt = nil
        moviesAdded = 0
        seriesAdded = 0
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
        movieSlot = [:]
        seriesSlot = [:]
        movieVersions = [:]
        lastRebuild = [:]
        pendingRebuild = [:]
        buildToken[true, default: 0] += 1
        buildToken[false, default: 0] += 1
        movieIndex = CatalogIndex<VODItem>.empty
        seriesIndex = CatalogIndex<SeriesItem>.empty
        movieIndexVersion += 1
        seriesIndexVersion += 1
        try? FileManager.default.removeItem(at: Self.metaURL)
        try? FileManager.default.removeItem(at: Self.moviesListURL)
        try? FileManager.default.removeItem(at: Self.seriesListURL)
    }

    // MARK: TMDb IDs by title (fast path when the user has a TMDb key)

    private(set) var tmdbLookupDone = 0
    private(set) var tmdbLookupTotal = 0
    @ObservationIgnored private var tmdbTask: Task<Void, Never>?
    @ObservationIgnored private var tmdbAttempted = Set<Int>()
    /// Short status lines shown in Settings (what the catalog is doing).
    private(set) var statusNote = ""
    private(set) var lookupNote = ""

    /// Finds TMDb IDs (needed for critic scores) by title + year through TMDb, 6 at a time.
    /// Much faster than opening every movie's details on the provider. Needs a TMDb key.
    func startTMDBLookup() {
        guard TMDBService.hasKey else {
            lookupNote = tr("TMDb matching: no TMDb key.", "Recherche TMDb : aucune clé TMDb.")
            return
        }
        guard tmdbTask == nil, moviesLoaded else { return }
        let candidates = movieIndex.all.filter { $0.tmdbID == nil && !tmdbAttempted.contains($0.id) }
        guard !candidates.isEmpty else { return }
        for c in candidates { tmdbAttempted.insert(c.id) }
        lookupNote = tr("TMDb matching: started for \(candidates.count) movies.",
                        "Recherche TMDb : lancée pour \(candidates.count) films.")
        let jobs = candidates.map { (id: $0.id, title: $0.displayName, year: $0.year) }
        tmdbLookupDone = 0
        tmdbLookupTotal = jobs.count
        let gen = generation
        tmdbTask = Task(priority: .utility) { [weak self] () -> Void in
            guard let self else { return }
            await self.runTMDBLookup(jobs, gen: gen)
        }
    }

    private func runTMDBLookup(_ jobs: [(id: Int, title: String, year: Int?)], gen: Int) async {
        defer { tmdbTask = nil }
        var done = 0
        var found = 0
        var lastPublish = Date.distantPast
        await withTaskGroup(of: (Int, String?).self) { group in
            var next = 0
            var running = 0
            while next < jobs.count && running < 6 {
                let job = jobs[next]
                group.addTask(priority: .utility) { () -> (Int, String?) in
                    let result = await TMDBService.shared.findID(title: job.title, year: job.year)
                    return (job.id, result ?? nil)
                }
                next += 1
                running += 1
            }
            while let pair = await group.next() {
                running -= 1
                if gen != self.generation || Task.isCancelled { group.cancelAll(); continue }
                done += 1
                let movieID = pair.0
                if let tmdb = pair.1 {
                    found += 1
                    let ids = self.versions(of: VODItem(id: movieID, name: "", posterURL: nil,
                                                        fileExtension: "", categoryID: nil)).map { $0.id }
                    var pairs: [(movieID: Int, tmdb: String)] = []
                    for id in Set(ids + [movieID]) {
                        if let slot = self.movieSlot[id], slot < self.allMovies.count, self.allMovies[slot].tmdbID == nil {
                            self.allMovies[slot].tmdbID = tmdb
                        }
                        pairs.append((movieID: id, tmdb: tmdb))
                    }
                    ReviewStore.shared.register(pairs)
                    // Save progress now and then, so closing the app loses little.
                    if found % 300 == 0 {
                        Self.writeList(self.allMovies, to: Self.moviesListURL)
                        await TMDBService.shared.flushIDs()
                    }
                }
                if Date().timeIntervalSince(lastPublish) > 2 {
                    lastPublish = Date()
                    self.tmdbLookupDone = done
                }

                if next < jobs.count {
                    let job = jobs[next]
                    group.addTask(priority: .utility) { () -> (Int, String?) in
                        let result = await TMDBService.shared.findID(title: job.title, year: job.year)
                        return (job.id, result ?? nil)
                    }
                    next += 1
                    running += 1
                }
            }
        }
        guard gen == generation else { return }
        tmdbLookupDone = done
        lookupNote = tr("TMDb matching: done, found \(found) of \(done) movies.",
                        "Recherche TMDb : terminée, \(found) films trouvés sur \(done).")
        await TMDBService.shared.flushIDs()
        if found > 0 {
            Self.writeList(allMovies, to: Self.moviesListURL)
            requestRebuild(movies: true, force: true)
        }
        // Movies that arrived with a newer provider list while this pass was running.
        startTMDBLookup()
    }

    /// All versions of a movie, best quality first (just the movie itself when there is only one).
    func versions(of movie: VODItem) -> [VODItem] {
        movieVersions[movie.id] ?? [movie]
    }

    private func registerReviews(_ list: [VODItem]) {
        let pairs = list.compactMap { m -> (movieID: Int, tmdb: String)? in
            guard let t = m.tmdbID else { return nil }
            return (m.id, t)
        }
        ReviewStore.shared.register(pairs)
    }

    /// Stores genres/year of a movie whose details page was just opened.
    func record(movie: VODItem, info: MovieInfo) {
        let genres = CatalogParsing.parseGenres(info.genre)
        let year = info.releaseYear.flatMap { CatalogParsing.year(fromDate: $0) }
        let key = "m\(movie.id)"
        meta[key] = CachedMeta(genres: genres, year: year, tmdb: info.tmdbID, tmdbChecked: true)
        unsavedCount += 1
        if let tmdb = info.tmdbID { ReviewStore.shared.register([(movie.id, tmdb)]) }
        if let slot = movieSlot[movie.id], slot < allMovies.count {
            var changed = false
            if allMovies[slot].tmdbID == nil, let tmdb = info.tmdbID { allMovies[slot].tmdbID = tmdb }
            if !genres.isEmpty && allMovies[slot].genres != genres {
                allMovies[slot].genres = genres
                changed = true
            }
            if let year, allMovies[slot].year != year {
                allMovies[slot].year = year
                changed = true
            }
            if changed { requestRebuild(movies: true) }
        }
        saveMetaIfNeeded(force: false)
    }

    private static func slots(of ids: [Int]) -> [Int: Int] {
        var map: [Int: Int] = [:]
        map.reserveCapacity(ids.count)
        for (position, id) in ids.enumerated() { map[id] = position }
        return map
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
        var tmdb: String? = nil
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
                return JobResult(key: job.key, genres: genres, year: year, tmdb: info.tmdbID, ok: true)
            } else {
                let result = try await client.seriesGenres(seriesID: job.seriesID, title: job.title)
                return JobResult(key: job.key, genres: result.0, year: result.1, ok: true)
            }
        } catch {
            return JobResult(key: job.key, genres: [], year: nil, ok: false)
        }
    }

    private func startEnrichment(movies isMovies: Bool, client: XtreamClient) {
        if DemoMode.isOn { return }   // demo data already has genres and years
        var jobs: [Job] = []
        if isMovies {
            // First movies missing genres, then those missing a TMDb ID (needed for review scores).
            var later: [Job] = []
            for m in allMovies {
                let cached = meta["m\(m.id)"]
                if m.genres.isEmpty && cached == nil {
                    jobs.append(Job(key: "m\(m.id)", movie: m, seriesID: 0, title: m.name))
                } else if m.tmdbID == nil && cached?.tmdbChecked != true {
                    later.append(Job(key: "m\(m.id)", movie: m, seriesID: 0, title: m.name))
                }
            }
            // With a TMDb key, those IDs are found much faster by title (startTMDBLookup).
            if !TMDBService.hasKey { jobs.append(contentsOf: later) }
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
        let jobsToRun = jobs
        let task = Task(priority: .utility) { [weak self] () -> Void in
            guard let self else { return }
            await self.runEnrichment(jobs: jobsToRun, isMovies: isMovies, client: client, gen: gen)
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
                group.addTask(priority: .utility) { await CatalogStore.run(job: job, client: client) }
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
                    group.addTask(priority: .utility) { await CatalogStore.run(job: job, client: client) }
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
            requestRebuild(movies: true, force: true)
        } else {
            seriesEnrichDone = done
            isEnrichingSeries = false
            requestRebuild(movies: false, force: true)
        }
        saveMetaIfNeeded(force: true)
    }

    /// Stores a result in non-observed buffers only (no UI refresh here).
    private func apply(_ result: JobResult, isMovies: Bool) {
        meta[result.key] = CachedMeta(genres: result.genres, year: result.year,
                                      tmdb: result.tmdb, tmdbChecked: isMovies ? true : nil)
        unsavedCount += 1
        guard let id = Int(result.key.dropFirst()) else { return }
        if isMovies {
            if let slot = movieSlot[id], slot < allMovies.count {
                if !result.genres.isEmpty { allMovies[slot].genres = result.genres }
                if allMovies[slot].year == nil { allMovies[slot].year = result.year }
                if allMovies[slot].tmdbID == nil, let tmdb = result.tmdb { allMovies[slot].tmdbID = tmdb }
            }
            if let tmdb = result.tmdb { ReviewStore.shared.register([(id, tmdb)]) }
        } else {
            if let slot = seriesSlot[id], slot < allSeries.count {
                if !result.genres.isEmpty { allSeries[slot].genres = result.genres }
                if allSeries[slot].year == nil { allSeries[slot].year = result.year }
            }
        }
        saveMetaIfNeeded(force: false)
    }

    /// Publishes progress at most every 2 seconds, and asks for an index rebuild (itself limited to every 15 s).
    private func publishProgress(done: Int, isMovies: Bool) {
        let now = Date()
        if let last = lastDerive[isMovies], now.timeIntervalSince(last) < 2 { return }
        lastDerive[isMovies] = now
        if isMovies {
            movieEnrichDone = done
        } else {
            seriesEnrichDone = done
        }
        requestRebuild(movies: isMovies)
    }

    // MARK: Index rebuilding

    private func requestRebuild(movies isMovies: Bool, force: Bool = false) {
        let last = lastRebuild[isMovies] ?? Date.distantPast
        let wait = Self.rebuildInterval - Date().timeIntervalSince(last)
        if force || wait <= 0 {
            rebuildIndex(movies: isMovies)
            return
        }
        if pendingRebuild[isMovies] == true { return }
        pendingRebuild[isMovies] = true
        let gen = generation
        Task(priority: .utility) { () -> Void in
            try? await Task.sleep(for: .seconds(wait))
            self.firePendingRebuild(movies: isMovies, gen: gen)
        }
    }

    private func firePendingRebuild(movies isMovies: Bool, gen: Int) {
        pendingRebuild[isMovies] = false
        guard gen == generation else { return }
        rebuildIndex(movies: isMovies)
    }

    private func rebuildIndex(movies isMovies: Bool) {
        lastRebuild[isMovies] = Date()
        buildToken[isMovies, default: 0] += 1
        let token = buildToken[isMovies] ?? 0
        let gen = generation
        if isMovies {
            let snapshot = allMovies
            Task.detached(priority: .utility) { [weak self] () -> Void in
                let merged = MovieVersions.merge(snapshot)
                let built = CatalogIndex<VODItem>.build(from: merged.list)
                let versions = merged.versions
                guard let self else { return }
                await self.finishRebuild(movies: built, versions: versions, token: token, gen: gen)
            }
        } else {
            let snapshot = allSeries
            Task.detached(priority: .utility) { [weak self] () -> Void in
                let built = CatalogIndex<SeriesItem>.build(from: snapshot)
                guard let self else { return }
                await self.finishRebuild(series: built, token: token, gen: gen)
            }
        }
    }

    private func finishRebuild(movies built: CatalogIndex<VODItem>, versions: [Int: [VODItem]], token: Int, gen: Int) {
        guard gen == generation, token == buildToken[true] else { return }
        movieVersions = versions
        movieIndex = built
        movieIndexVersion += 1
    }

    private func finishRebuild(series built: CatalogIndex<SeriesItem>, token: Int, gen: Int) {
        guard gen == generation, token == buildToken[false] else { return }
        seriesIndex = built
        seriesIndexVersion += 1
    }

    // MARK: Cache file

    private static var metaURL: URL {
        let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return dir.appendingPathComponent("catalog-meta.json")
    }

    private static func cacheFile(_ name: String) -> URL {
        let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return dir.appendingPathComponent(name)
    }

    private static var moviesListURL: URL { cacheFile("catalog-movies.json") }
    private static var seriesListURL: URL { cacheFile("catalog-series.json") }

    private static func readList<T: Decodable & Sendable>(_ type: T.Type, from url: URL) async -> T? {
        await Task.detached(priority: .userInitiated) { () -> T? in
            guard let data = try? Data(contentsOf: url) else { return nil }
            return try? JSONDecoder().decode(T.self, from: data)
        }.value
    }

    private static func writeList<T: Encodable & Sendable>(_ list: T, to url: URL) {
        Task.detached(priority: .utility) { () -> Void in
            if let data = try? JSONEncoder().encode(list) {
                try? data.write(to: url, options: .atomic)
            }
        }
    }

    private func loadMetaFromDisk() {
        guard let data = try? Data(contentsOf: Self.metaURL),
              let saved = try? JSONDecoder().decode([String: CachedMeta].self, from: data) else { return }
        meta = saved
    }

    private func saveMetaIfNeeded(force: Bool) {
        guard unsavedCount > 0 else { return }
        if !force && unsavedCount < 200 { return }
        unsavedCount = 0
        let snapshot = meta
        let url = Self.metaURL
        Task.detached(priority: .utility) { () -> Void in
            if let data = try? JSONEncoder().encode(snapshot) {
                try? data.write(to: url, options: .atomic)
            }
        }
    }
}
