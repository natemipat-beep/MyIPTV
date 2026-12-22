import Foundation

enum XtreamError: LocalizedError {
    case badServerURL
    case http(Int)
    case authFailed(String)
    case decoding(String)

    var errorDescription: String? {
        switch self {
        case .badServerURL:
            return tr("The server address is not valid. Example: http://provider.com:8080", "L’adresse du serveur n’est pas valide. Exemple : http://provider.com:8080")
        case .http(let code):
            return tr("The server answered with HTTP error \(code).", "Le serveur a répondu avec l’erreur HTTP \(code).")
        case .authFailed(let detail):
            return tr("Login failed: \(detail)", "Échec de la connexion : \(detail)")
        case .decoding(let detail):
            return tr("Unexpected answer from the server: \(detail)", "Réponse inattendue du serveur : \(detail)")
        }
    }
}

/// Minimal client for the Xtream Codes player API (player_api.php).
struct XtreamClient {
    let credentials: XtreamCredentials

    private static let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 120
        config.httpAdditionalHeaders = ["User-Agent": "Mozilla/5.0 (AppleTV; tvOS) MyIPTV/1.0"]
        return URLSession(configuration: config)
    }()

    // MARK: URLs

    private func apiURL(action: String?, extra: [URLQueryItem] = []) throws -> URL {
        guard let base = credentials.baseURL,
              var components = URLComponents(url: base.appendingPathComponent("player_api.php"),
                                             resolvingAgainstBaseURL: false) else {
            throw XtreamError.badServerURL
        }
        var items = [
            URLQueryItem(name: "username", value: credentials.username),
            URLQueryItem(name: "password", value: credentials.password),
        ]
        if let action { items.append(URLQueryItem(name: "action", value: action)) }
        items.append(contentsOf: extra)
        components.queryItems = items
        guard let url = components.url else { throw XtreamError.badServerURL }
        return url
    }

    enum StreamFormat: String {
        case ts      // original MPEG-TS stream (VLC player)
        case m3u8    // HLS version (Apple's player)
    }

    /// Live stream URL for a channel in the requested format.
    func streamURL(for channel: Channel, format: StreamFormat) -> URL? {
        guard let base = credentials.baseURL else { return nil }
        let user = Self.pathEscape(credentials.username)
        let pass = Self.pathEscape(credentials.password)
        return URL(string: "\(base.absoluteString)/live/\(user)/\(pass)/\(channel.id).\(format.rawValue)")
    }

    /// Catch-up stream of a programme (Xtream "timeshift"): the start is written in the device's time zone.
    func timeshiftURL(for channel: Channel, start: Date, durationMinutes: Int) -> URL? {
        guard let base = credentials.baseURL else { return nil }
        let user = Self.pathEscape(credentials.username)
        let pass = Self.pathEscape(credentials.password)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .current
        formatter.dateFormat = "yyyy-MM-dd:HH-mm"
        let time = formatter.string(from: start)
        return URL(string: "\(base.absoluteString)/timeshift/\(user)/\(pass)/\(durationMinutes)/\(time)/\(channel.id).ts")
    }

    private static func pathEscape(_ s: String) -> String {
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "/?#")
        return s.addingPercentEncoding(withAllowedCharacters: allowed) ?? s
    }

    // MARK: Requests

    private func fetch<T: Decodable>(_ type: T.Type, from url: URL) async throws -> T {
        if DemoMode.isOn { throw XtreamError.http(0) }   // demo mode never uses the network
        let (data, response) = try await Self.session.data(from: url)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw XtreamError.http(http.statusCode)
        }
        do {
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            let preview = String(data: data.prefix(200), encoding: .utf8) ?? "(binary data)"
            throw XtreamError.decoding("\(error.localizedDescription) — starts with: \(preview)")
        }
    }

    /// Checks the login details. Throws if the server rejects them.
    func authenticate() async throws {
        if DemoMode.isOn { return }
        let auth = try await fetch(XtreamAuthDTO.self, from: try apiURL(action: nil))
        guard let info = auth.userInfo else {
            throw XtreamError.authFailed("the server did not return account information.")
        }
        guard info.auth == 1 else {
            throw XtreamError.authFailed(info.message ?? "wrong username or password.")
        }
        if let status = info.status, status.lowercased() != "active" {
            throw XtreamError.authFailed("account status is \"\(status)\".")
        }
    }

    func liveCategories() async throws -> [LiveCategory] {
        try await categories(action: "get_live_categories")
    }

    func movieCategories() async throws -> [LiveCategory] {
        try await categories(action: "get_vod_categories")
    }

    func seriesCategories() async throws -> [LiveCategory] {
        try await categories(action: "get_series_categories")
    }

    private func categories(action: String) async throws -> [LiveCategory] {
        if DemoMode.isOn { return action == "get_live_categories" ? DemoData.liveCategories : [] }
        let raw = try await fetch([XtreamCategoryDTO].self, from: try apiURL(action: action))
        return raw.compactMap { dto in
            guard let id = dto.categoryID else { return nil }
            return LiveCategory(id: id, name: dto.categoryName ?? "Unnamed")
        }
    }

    func movies(categoryID: String) async throws -> [VODItem] {
        if DemoMode.isOn { return DemoData.movies.filter { $0.categoryID == categoryID } }
        let raw = try await fetch([XtreamVODDTO].self,
                                  from: try apiURL(action: "get_vod_streams",
                                                   extra: [URLQueryItem(name: "category_id", value: categoryID)]))
        return raw.compactMap { dto in
            guard let id = dto.streamID else { return nil }
            return VODItem(id: id,
                           name: dto.name ?? "Movie \(id)",
                           posterURL: dto.icon,
                           fileExtension: dto.fileExtension ?? "mp4",
                           categoryID: dto.categoryID)
        }
    }

    func allMovies() async throws -> [VODItem] {
        if DemoMode.isOn { return DemoData.movies }
        let raw = try await fetch([XtreamVODDTO].self, from: try apiURL(action: "get_vod_streams"))
        return raw.compactMap { dto in
            guard let id = dto.streamID else { return nil }
            let name = dto.name ?? "Movie \(id)"
            var item = VODItem(id: id,
                               name: name,
                               posterURL: dto.icon,
                               fileExtension: dto.fileExtension ?? "mp4",
                               categoryID: dto.categoryID)
            item.genres = CatalogParsing.parseGenres(dto.genre)
            item.year = CatalogParsing.bestYear(year: dto.year, releaseDate: dto.releaseDate, title: name)
            item.added = dto.added
            if let t = dto.tmdb, t != "0", Int(t) != nil { item.tmdbID = t }
            return item
        }
    }

    func allSeries() async throws -> [SeriesItem] {
        if DemoMode.isOn { return DemoData.series }
        let raw = try await fetch([XtreamSeriesDTO].self, from: try apiURL(action: "get_series"))
        return raw.compactMap { dto in
            guard let id = dto.seriesID else { return nil }
            let name = dto.name ?? "Series \(id)"
            var item = SeriesItem(id: id,
                                  name: name,
                                  coverURL: dto.cover,
                                  plot: dto.plot,
                                  categoryID: dto.categoryID)
            item.genres = CatalogParsing.parseGenres(dto.genre)
            item.year = CatalogParsing.bestYear(year: dto.year, releaseDate: dto.releaseDate, title: name)
            item.added = dto.added
            return item
        }
    }

    /// Genres and year of a series, from get_series_info.
    func seriesGenres(seriesID: Int, title: String) async throws -> ([String], Int?) {
        if DemoMode.isOn {
            let item = DemoData.series.first { $0.id == seriesID }
            return (item?.genres ?? [], item?.year)
        }
        let raw = try await fetch(XtreamSeriesInfoDTO.self,
                                  from: try apiURL(action: "get_series_info",
                                                   extra: [URLQueryItem(name: "series_id", value: String(seriesID))]))
        let genres = CatalogParsing.parseGenres(raw.info?.genre)
        let year = CatalogParsing.bestYear(year: nil, releaseDate: raw.info?.releaseDate, title: title)
        return (genres, year)
    }

    func series(categoryID: String) async throws -> [SeriesItem] {
        if DemoMode.isOn { return DemoData.series.filter { $0.categoryID == categoryID } }
        let raw = try await fetch([XtreamSeriesDTO].self,
                                  from: try apiURL(action: "get_series",
                                                   extra: [URLQueryItem(name: "category_id", value: categoryID)]))
        return raw.compactMap { dto in
            guard let id = dto.seriesID else { return nil }
            return SeriesItem(id: id,
                              name: dto.name ?? "Series \(id)",
                              coverURL: dto.cover,
                              plot: dto.plot,
                              categoryID: dto.categoryID)
        }
    }

    func seriesDetail(seriesID: Int) async throws -> SeriesDetail {
        if DemoMode.isOn { return DemoData.seriesDetail(seriesID: seriesID) }
        let raw = try await fetch(XtreamSeriesInfoDTO.self,
                                  from: try apiURL(action: "get_series_info",
                                                   extra: [URLQueryItem(name: "series_id", value: String(seriesID))]))
        var bySeason: [Int: [Episode]] = [:]
        for (key, list) in raw.episodes {
            for dto in list {
                guard let id = dto.id else { continue }
                let season = dto.season ?? Int(key) ?? 1
                let episode = Episode(id: id,
                                      season: season,
                                      number: dto.number ?? 0,
                                      title: dto.title ?? "Episode \(dto.number ?? 0)",
                                      fileExtension: dto.fileExtension ?? "mp4",
                                      imageURL: dto.info?.image,
                                      plot: dto.info?.plot,
                                      duration: dto.info?.duration)
                bySeason[season, default: []].append(episode)
            }
        }
        for season in bySeason.keys {
            bySeason[season]?.sort { $0.number < $1.number }
        }
        return SeriesDetail(plot: raw.info?.plot, coverURL: raw.info?.cover, episodesBySeason: bySeason,
                            backdropURLs: (raw.info?.backdrops ?? []).filter { !$0.isEmpty }.compactMap { URL(string: $0) },
                            genre: raw.info?.genre, year: CatalogParsing.year(fromDate: raw.info?.releaseDate))
    }

    /// Playback URL for a movie.
    func movieURL(for movie: VODItem) -> URL? {
        fileURL(kind: "movie", id: String(movie.id), ext: movie.fileExtension)
    }

    /// Details (plot, cast, badges, trailer, backdrops) for one movie.
    func movieInfo(for movie: VODItem) async throws -> MovieInfo {
        if DemoMode.isOn { return DemoData.movieInfo(for: movie) }
        let raw = try await fetch(XtreamVODInfoDTO.self,
                                  from: try apiURL(action: "get_vod_info",
                                                   extra: [URLQueryItem(name: "vod_id", value: String(movie.id))]))
        return raw.makeMovieInfo(movieName: movie.name)
    }

    /// Playback URL for an episode.
    func episodeURL(for episode: Episode) -> URL? {
        fileURL(kind: "series", id: episode.id, ext: episode.fileExtension)
    }

    private func fileURL(kind: String, id: String, ext: String) -> URL? {
        guard let base = credentials.baseURL else { return nil }
        let user = Self.pathEscape(credentials.username)
        let pass = Self.pathEscape(credentials.password)
        return URL(string: "\(base.absoluteString)/\(kind)/\(user)/\(pass)/\(id).\(ext)")
    }

    /// Current and upcoming programmes of one channel (get_short_epg).
    func shortEPG(streamID: Int, limit: Int = 12) async throws -> [EPGEntry] {
        if DemoMode.isOn { return DemoData.epg(streamID: streamID) }
        let raw = try await fetch(XtreamEPGDTO.self,
                                  from: try apiURL(action: "get_short_epg",
                                                   extra: [URLQueryItem(name: "stream_id", value: String(streamID)),
                                                           URLQueryItem(name: "limit", value: String(limit))]))
        return raw.makeEntries()
    }

    func liveStreams(categoryID: String?) async throws -> [Channel] {
        if DemoMode.isOn {
            guard let categoryID else { return DemoData.channels }
            return DemoData.channels.filter { $0.categoryID == categoryID }
        }
        var extra: [URLQueryItem] = []
        if let categoryID { extra.append(URLQueryItem(name: "category_id", value: categoryID)) }
        let raw = try await fetch([XtreamLiveStreamDTO].self,
                                  from: try apiURL(action: "get_live_streams", extra: extra))
        return raw.compactMap { dto in
            guard let id = dto.streamID else { return nil }
            return Channel(id: id,
                           name: dto.name ?? "Channel \(id)",
                           iconURL: dto.icon,
                           categoryID: dto.categoryID,
                           number: dto.num,
                           tvArchive: dto.tvArchive.map { $0 > 0 })
        }
    }
}
