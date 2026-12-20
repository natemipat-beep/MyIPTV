import Foundation

/// Xtream Codes login details entered by the user.
struct XtreamCredentials: Codable, Equatable {
    var server: String
    var username: String
    var password: String

    /// Normalised base URL, e.g. "http://example.com:8080" (no trailing slash).
    var baseURL: URL? {
        var s = server.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return nil }
        let lower = s.lowercased()
        if !lower.hasPrefix("http://") && !lower.hasPrefix("https://") {
            s = "http://" + s
        }
        while s.hasSuffix("/") { s.removeLast() }
        return URL(string: s)
    }
}

/// Which video engine plays live streams.
enum PlayerEngine: String, CaseIterable {
    case vlc     // VLCKit, plays original .ts streams (recommended)
    case apple   // Apple's built-in player, needs HLS (.m3u8)

    var title: String {
        switch self {
        case .vlc: return "VLC (recommended)"
        case .apple: return "Apple"
        }
    }
}

/// A live TV category as shown in the app.
struct LiveCategory: Identifiable, Hashable {
    let id: String
    let name: String
}

/// A live channel as shown in the app (also what gets stored in favorites).
struct Channel: Identifiable, Hashable, Codable {
    let id: Int          // Xtream stream_id
    let name: String
    let iconURL: String?
    let categoryID: String?
    let number: Int?

    var iconURLValue: URL? {
        guard let iconURL, !iconURL.isEmpty else { return nil }
        return URL(string: iconURL)
    }
}

// MARK: - Raw Xtream API responses

/// Xtream servers are inconsistent about numbers vs strings, so decode loosely.
extension KeyedDecodingContainer {
    func lossyString(_ key: Key) -> String? {
        if let s = try? decode(String.self, forKey: key) { return s }
        if let i = try? decode(Int.self, forKey: key) { return String(i) }
        if let d = try? decode(Double.self, forKey: key), let i = Int(exactly: d.rounded()) { return String(i) }
        return nil
    }

    func lossyInt(_ key: Key) -> Int? {
        if let i = try? decode(Int.self, forKey: key) { return i }
        if let s = try? decode(String.self, forKey: key) { return Int(s) }
        if let d = try? decode(Double.self, forKey: key) { return Int(exactly: d.rounded()) }
        return nil
    }
}

struct XtreamCategoryDTO: Decodable {
    let categoryID: String?
    let categoryName: String?

    enum CodingKeys: String, CodingKey {
        case categoryID = "category_id"
        case categoryName = "category_name"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        categoryID = c.lossyString(.categoryID)
        categoryName = c.lossyString(.categoryName)
    }
}

struct XtreamLiveStreamDTO: Decodable {
    let streamID: Int?
    let name: String?
    let icon: String?
    let categoryID: String?
    let num: Int?

    enum CodingKeys: String, CodingKey {
        case streamID = "stream_id"
        case name
        case icon = "stream_icon"
        case categoryID = "category_id"
        case num
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        streamID = c.lossyInt(.streamID)
        name = c.lossyString(.name)
        icon = c.lossyString(.icon)
        categoryID = c.lossyString(.categoryID)
        num = c.lossyInt(.num)
    }
}

struct XtreamAuthDTO: Decodable {
    struct UserInfo: Decodable {
        let auth: Int?
        let status: String?
        let message: String?

        enum CodingKeys: String, CodingKey { case auth, status, message }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            auth = c.lossyInt(.auth)
            status = c.lossyString(.status)
            message = c.lossyString(.message)
        }
    }

    let userInfo: UserInfo?

    enum CodingKeys: String, CodingKey { case userInfo = "user_info" }
}

// MARK: - Movies and series

/// A movie (Xtream "VOD" item).
struct VODItem: Identifiable, Hashable {
    let id: Int              // stream_id
    let name: String
    let posterURL: String?
    let fileExtension: String
    let categoryID: String?
    var genres: [String] = []
    var year: Int? = nil
    var added: Int? = nil

    var posterURLValue: URL? {
        guard let posterURL, !posterURL.isEmpty else { return nil }
        return URL(string: posterURL)
    }
}

/// A TV series.
struct SeriesItem: Identifiable, Hashable {
    let id: Int              // series_id
    let name: String
    let coverURL: String?
    let plot: String?
    let categoryID: String?
    var genres: [String] = []
    var year: Int? = nil
    var added: Int? = nil

    var coverURLValue: URL? {
        guard let coverURL, !coverURL.isEmpty else { return nil }
        return URL(string: coverURL)
    }
}

/// One episode of a series.
struct Episode: Identifiable, Hashable {
    let id: String           // episode stream id
    let season: Int
    let number: Int
    let title: String
    let fileExtension: String
    let imageURL: String?
    let plot: String?
    let duration: String?

    var imageURLValue: URL? {
        guard let imageURL, !imageURL.isEmpty else { return nil }
        return URL(string: imageURL)
    }
}

/// Seasons and episodes of a series.
struct SeriesDetail {
    let plot: String?
    let coverURL: String?
    let episodesBySeason: [Int: [Episode]]

    var seasons: [Int] { episodesBySeason.keys.sorted() }
}

struct XtreamVODDTO: Decodable {
    let streamID: Int?
    let name: String?
    let icon: String?
    let fileExtension: String?
    let categoryID: String?
    let genre: String?
    let year: String?
    let releaseDate: String?
    let added: Int?

    enum CodingKeys: String, CodingKey {
        case streamID = "stream_id"
        case name
        case icon = "stream_icon"
        case fileExtension = "container_extension"
        case categoryID = "category_id"
        case genre, year, added
        case releaseDate = "releaseDate"
        case release_date, releasedate
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        streamID = c.lossyInt(.streamID)
        name = c.lossyString(.name)
        icon = c.lossyString(.icon)
        fileExtension = c.lossyString(.fileExtension)
        categoryID = c.lossyString(.categoryID)
        genre = c.lossyString(.genre)
        year = c.lossyString(.year)
        releaseDate = c.lossyString(.releaseDate) ?? c.lossyString(.release_date) ?? c.lossyString(.releasedate)
        added = c.lossyInt(.added)
    }
}

struct XtreamSeriesDTO: Decodable {
    let seriesID: Int?
    let name: String?
    let cover: String?
    let plot: String?
    let categoryID: String?
    let genre: String?
    let year: String?
    let releaseDate: String?
    let added: Int?

    enum CodingKeys: String, CodingKey {
        case seriesID = "series_id"
        case name, cover, plot
        case categoryID = "category_id"
        case genre, year, added
        case releaseDate = "releaseDate"
        case release_date, releasedate
        case last_modified
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        seriesID = c.lossyInt(.seriesID)
        name = c.lossyString(.name)
        cover = c.lossyString(.cover)
        plot = c.lossyString(.plot)
        categoryID = c.lossyString(.categoryID)
        genre = c.lossyString(.genre)
        year = c.lossyString(.year)
        releaseDate = c.lossyString(.releaseDate) ?? c.lossyString(.release_date) ?? c.lossyString(.releasedate)
        added = c.lossyInt(.added) ?? c.lossyInt(.last_modified)
    }
}

struct XtreamSeriesInfoDTO: Decodable {
    struct Info: Decodable {
        let plot: String?
        let cover: String?
        let genre: String?
        let releaseDate: String?

        enum CodingKeys: String, CodingKey {
            case plot, cover, genre
            case releaseDate = "releaseDate"
            case release_date, releasedate
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            plot = c.lossyString(.plot)
            cover = c.lossyString(.cover)
            genre = c.lossyString(.genre)
            releaseDate = c.lossyString(.releaseDate) ?? c.lossyString(.release_date) ?? c.lossyString(.releasedate)
        }
    }

    struct EpisodeInfo: Decodable {
        let image: String?
        let plot: String?
        let duration: String?

        enum CodingKeys: String, CodingKey {
            case image = "movie_image"
            case plot, duration
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            image = c.lossyString(.image)
            plot = c.lossyString(.plot)
            duration = c.lossyString(.duration)
        }
    }

    struct EpisodeDTO: Decodable {
        let id: String?
        let number: Int?
        let season: Int?
        let title: String?
        let fileExtension: String?
        let info: EpisodeInfo?

        enum CodingKeys: String, CodingKey {
            case id
            case number = "episode_num"
            case season
            case title
            case fileExtension = "container_extension"
            case info
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = c.lossyString(.id)
            number = c.lossyInt(.number)
            season = c.lossyInt(.season)
            title = c.lossyString(.title)
            fileExtension = c.lossyString(.fileExtension)
            info = try? c.decode(EpisodeInfo.self, forKey: .info)
        }
    }

    let info: Info?
    /// Season number (as text) → episodes. Some servers send a list of lists instead.
    let episodes: [String: [EpisodeDTO]]

    enum CodingKeys: String, CodingKey { case info, episodes }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        info = try? c.decode(Info.self, forKey: .info)
        if let byKey = try? c.decode([String: [EpisodeDTO]].self, forKey: .episodes) {
            episodes = byKey
        } else if let list = try? c.decode([[EpisodeDTO]].self, forKey: .episodes) {
            var dict: [String: [EpisodeDTO]] = [:]
            for (offset, group) in list.enumerated() {
                let season = group.first?.season ?? (offset + 1)
                dict[String(season)] = group
            }
            episodes = dict
        } else {
            episodes = [:]
        }
    }
}

// MARK: - Movie details

extension VODItem: Codable {
    enum CodingKeys: String, CodingKey {
        case id, name, posterURL, fileExtension, categoryID, genres, year, added
    }

    // Manual decoding so favourites saved before genres/year/added existed still load.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(Int.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        posterURL = try c.decodeIfPresent(String.self, forKey: .posterURL)
        fileExtension = try c.decode(String.self, forKey: .fileExtension)
        categoryID = try c.decodeIfPresent(String.self, forKey: .categoryID)
        genres = (try? c.decodeIfPresent([String].self, forKey: .genres)) ?? []
        year = try? c.decodeIfPresent(Int.self, forKey: .year)
        added = try? c.decodeIfPresent(Int.self, forKey: .added)
    }
}

// MARK: - Genre and year helpers

enum CatalogParsing {
    /// "action / sci-fi & thriller" -> ["Action", "Sci-fi", "Thriller"]
    static func parseGenres(_ raw: String?) -> [String] {
        guard let raw else { return [] }
        let parts = raw.split(whereSeparator: { ",/&|".contains($0) })
        var result: [String] = []
        var seen = Set<String>()
        for part in parts {
            let trimmed = part.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty { continue }
            let words = trimmed.split(separator: " ").map { word -> String in
                guard let first = word.first else { return "" }
                return String(first).uppercased() + String(word.dropFirst())
            }
            let name = words.joined(separator: " ")
            let key = name.lowercased()
            if seen.insert(key).inserted { result.append(name) }
        }
        return result
    }

    private static var maxYear: Int {
        Calendar.current.component(.year, from: Date()) + 1
    }

    private static func valid(_ y: Int?) -> Int? {
        guard let y, y >= 1900, y <= maxYear else { return nil }
        return y
    }

    /// First four digits of a date or year text.
    static func year(fromDate text: String?) -> Int? {
        guard let text else { return nil }
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard t.count >= 4 else { return nil }
        return valid(Int(t.prefix(4)))
    }

    /// A 19xx/20xx year found in a title such as "Movie (2022)" or "Movie - 2022".
    static func year(fromTitle title: String) -> Int? {
        guard let regex = try? NSRegularExpression(pattern: "(?<![0-9])(19|20)[0-9]{2}(?![0-9])") else { return nil }
        let ns = title as NSString
        let matches = regex.matches(in: title, range: NSRange(location: 0, length: ns.length))
        // Prefer the last match (the year is usually at the end of the title).
        for m in matches.reversed() {
            if let y = valid(Int(ns.substring(with: m.range))) { return y }
        }
        return nil
    }

    static func bestYear(year yearText: String?, releaseDate: String?, title: String) -> Int? {
        if let y = Self.year(fromDate: yearText) { return y }
        if let y = Self.year(fromDate: releaseDate) { return y }
        return Self.year(fromTitle: title)
    }
}

/// Extra details about one movie (from Xtream "get_vod_info").
struct MovieInfo {
    var plot: String?
    var genre: String?
    var releaseYear: String?
    var durationText: String?
    var country: String?
    var ageRating: String?
    var score: String?
    var director: String?
    var cast: String?
    var trailerYouTubeID: String?
    var backdropURLs: [URL] = []
    var posterURL: URL?
    var is4K = false
    var isHDR = false
    var isDolbyVision = false
    var isDolbyAtmos = false
    var surround: String?
}

struct XtreamVODInfoDTO: Decodable {
    struct VideoInfo: Decodable {
        let width: Int?
        let codecTag: String?
        let colorTransfer: String?

        enum CodingKeys: String, CodingKey {
            case width
            case codecTag = "codec_tag_string"
            case colorTransfer = "color_transfer"
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            width = c.lossyInt(.width)
            codecTag = c.lossyString(.codecTag)
            colorTransfer = c.lossyString(.colorTransfer)
        }
    }

    struct AudioInfo: Decodable {
        let profile: String?
        let codecName: String?
        let channels: Int?

        enum CodingKeys: String, CodingKey {
            case profile
            case codecName = "codec_name"
            case channels
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            profile = c.lossyString(.profile)
            codecName = c.lossyString(.codecName)
            channels = c.lossyInt(.channels)
        }
    }

    struct Info: Decodable {
        let plot: String?
        let description: String?
        let genre: String?
        let releasedate: String?
        let releaseDate: String?
        let duration: String?
        let durationSecs: Int?
        let country: String?
        let mpaa: String?
        let age: String?
        let rating: String?
        let director: String?
        let cast: String?
        let actors: String?
        let youtubeTrailer: String?
        let coverBig: String?
        let movieImage: String?
        let backdrops: [String]
        let video: VideoInfo?
        let audio: AudioInfo?

        enum CodingKeys: String, CodingKey {
            case plot, description, genre, releasedate
            case releaseDate = "release_date"
            case duration
            case durationSecs = "duration_secs"
            case country, mpaa, age, rating, director, cast, actors
            case youtubeTrailer = "youtube_trailer"
            case coverBig = "cover_big"
            case movieImage = "movie_image"
            case backdropPath = "backdrop_path"
            case video, audio
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            plot = c.lossyString(.plot)
            description = c.lossyString(.description)
            genre = c.lossyString(.genre)
            releasedate = c.lossyString(.releasedate)
            releaseDate = c.lossyString(.releaseDate)
            duration = c.lossyString(.duration)
            durationSecs = c.lossyInt(.durationSecs)
            country = c.lossyString(.country)
            mpaa = c.lossyString(.mpaa)
            age = c.lossyString(.age)
            rating = c.lossyString(.rating)
            director = c.lossyString(.director)
            cast = c.lossyString(.cast)
            actors = c.lossyString(.actors)
            youtubeTrailer = c.lossyString(.youtubeTrailer)
            coverBig = c.lossyString(.coverBig)
            movieImage = c.lossyString(.movieImage)
            if let list = try? c.decode([String].self, forKey: .backdropPath) {
                backdrops = list
            } else if let single = c.lossyString(.backdropPath) {
                backdrops = [single]
            } else {
                backdrops = []
            }
            video = try? c.decode(VideoInfo.self, forKey: .video)
            audio = try? c.decode(AudioInfo.self, forKey: .audio)
        }
    }

    let info: Info?

    enum CodingKeys: String, CodingKey { case info }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        info = try? c.decode(Info.self, forKey: .info)
    }

    /// Turns the raw answer into the model the detail page uses.
    func makeMovieInfo(movieName: String) -> MovieInfo {
        var result = MovieInfo()
        guard let info else { return result }

        func clean(_ s: String?) -> String? {
            guard let t = s?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty else { return nil }
            return t
        }

        result.plot = clean(info.plot) ?? clean(info.description)
        result.genre = clean(info.genre)
        if let date = clean(info.releasedate) ?? clean(info.releaseDate) {
            result.releaseYear = String(date.prefix(4))
        }
        result.durationText = Self.durationText(seconds: info.durationSecs, text: info.duration)
        result.country = clean(info.country)
        result.ageRating = clean(info.mpaa) ?? clean(info.age)
        result.score = clean(info.rating)
        result.director = clean(info.director)
        result.cast = clean(info.cast) ?? clean(info.actors)
        result.trailerYouTubeID = clean(info.youtubeTrailer)
        result.backdropURLs = info.backdrops.compactMap { raw -> URL? in
            guard let t = clean(raw) else { return nil }
            return URL(string: t)
        }
        if let raw = clean(info.coverBig) ?? clean(info.movieImage) {
            result.posterURL = URL(string: raw)
        }

        let upperName = movieName.uppercased()
        let width = info.video?.width ?? 0
        result.is4K = width >= 3800 || upperName.contains("4K") || upperName.contains("UHD")

        let transfer = info.video?.colorTransfer?.lowercased() ?? ""
        result.isHDR = transfer == "smpte2084" || transfer == "arib-std-b67"

        let tag = info.video?.codecTag?.lowercased() ?? ""
        result.isDolbyVision = tag.contains("dvh") || upperName.contains(" DV") || upperName.contains("DOLBY VISION")

        let audioProfile = info.audio?.profile?.lowercased() ?? ""
        result.isDolbyAtmos = audioProfile.contains("atmos") || upperName.contains("ATMOS")

        if let channels = info.audio?.channels {
            if channels == 6 { result.surround = "5.1" }
            else if channels == 8 { result.surround = "7.1" }
        }
        return result
    }

    private static func durationText(seconds: Int?, text: String?) -> String? {
        var total = seconds ?? 0
        if total <= 0, let text {
            let parts = text.split(separator: ":").compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }
            if parts.count == 3 {
                total = parts[0] * 3600 + parts[1] * 60 + parts[2]
            } else if parts.count == 2 {
                total = parts[0] * 60 + parts[1]
            }
        }
        guard total > 0 else { return nil }
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        if hours > 0 && minutes > 0 { return "\(hours) \(hours == 1 ? "hr" : "hrs") \(minutes) \(minutes == 1 ? "min" : "mins")" }
        if hours > 0 { return "\(hours) \(hours == 1 ? "hr" : "hrs")" }
        return "\(max(minutes, 1)) \(minutes == 1 ? "min" : "mins")"
    }
}
