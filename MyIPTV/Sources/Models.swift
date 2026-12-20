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
    case mpv     // FFmpeg-based, plays original .ts streams (recommended)
    case apple   // Apple's built-in player, needs HLS (.m3u8)

    var title: String {
        switch self {
        case .mpv: return "MPV (recommended)"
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
