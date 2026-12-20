import Foundation

enum XtreamError: LocalizedError {
    case badServerURL
    case http(Int)
    case authFailed(String)
    case decoding(String)

    var errorDescription: String? {
        switch self {
        case .badServerURL:
            return "The server address is not valid. Example: http://provider.com:8080"
        case .http(let code):
            return "The server answered with HTTP error \(code)."
        case .authFailed(let detail):
            return "Login failed: \(detail)"
        case .decoding(let detail):
            return "Unexpected answer from the server: \(detail)"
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
        case ts      // original MPEG-TS stream (MPV player)
        case m3u8    // HLS version (Apple's player)
    }

    /// Live stream URL for a channel in the requested format.
    func streamURL(for channel: Channel, format: StreamFormat) -> URL? {
        guard let base = credentials.baseURL else { return nil }
        let user = Self.pathEscape(credentials.username)
        let pass = Self.pathEscape(credentials.password)
        return URL(string: "\(base.absoluteString)/live/\(user)/\(pass)/\(channel.id).\(format.rawValue)")
    }

    private static func pathEscape(_ s: String) -> String {
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "/?#")
        return s.addingPercentEncoding(withAllowedCharacters: allowed) ?? s
    }

    // MARK: Requests

    private func fetch<T: Decodable>(_ type: T.Type, from url: URL) async throws -> T {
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
        let raw = try await fetch([XtreamCategoryDTO].self,
                                  from: try apiURL(action: "get_live_categories"))
        return raw.compactMap { dto in
            guard let id = dto.categoryID else { return nil }
            return LiveCategory(id: id, name: dto.categoryName ?? "Unnamed")
        }
    }

    func liveStreams(categoryID: String?) async throws -> [Channel] {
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
                           number: dto.num)
        }
    }
}
