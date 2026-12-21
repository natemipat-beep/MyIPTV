import Foundation
import AVKit
import SwiftUI

/// Finds a movie's trailer as a direct video file using Apple's public iTunes Search API.
/// Results (including "not found") are cached on disk so each movie is looked up only once.
actor TrailerService {
    static let shared = TrailerService()

    private var cache: [String: String] = [:]      // key → URL string, or "" for not found
    private var loaded = false
    private var lastRequest = Date.distantPast       // keep well under ~20 calls/minute

    private var fileURL: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("trailers.json")
    }

    struct Lookup: Sendable {
        let url: URL?
        let note: String
    }

    /// Tries, in order: TMDb ID → Wikidata → iTunes ID → Apple lookup;
    /// then title + year → Wikidata → iTunes ID → Apple lookup.
    /// Instant answer for a movie already looked up (no network, no need to wait for its details).
    func cachedTrailer(streamID: Int) -> Lookup? {
        if DemoMode.isOn { return Lookup(url: nil, note: "demo") }   // demo mode: no trailer lookups
        loadIfNeeded()
        guard let cached = cache["sid|\(streamID)"] else { return nil }
        return Lookup(url: cached.isEmpty ? nil : URL(string: cached), note: "cached")
    }

    func trailer(streamID: Int, title: String, originalTitle: String?, year: Int?, tmdbID: String?) async -> Lookup {
        if DemoMode.isOn { return Lookup(url: nil, note: "demo") }
        let result = await lookupTrailer(title: title, originalTitle: originalTitle, year: year, tmdbID: tmdbID)
        if let url = result.url { store("sid|\(streamID)", url.absoluteString) }
        else if result.note.hasPrefix("no match"), !result.note.contains("busy") { store("sid|\(streamID)", "") }
        return result
    }

    private func lookupTrailer(title: String, originalTitle: String?, year: Int?, tmdbID: String?) async -> Lookup {
        loadIfNeeded()
        let key = "v2|\(tmdbID ?? "")|\(Self.normalize(title))|\(year.map(String.init) ?? "")"
        if let cached = cache[key] {
            return Lookup(url: cached.isEmpty ? nil : URL(string: cached), note: "cached")
        }

        var steps: [String] = []
        var hadError = false
        do {
            var itunesID: String?
            if let tmdbID {
                itunesID = try await wikidataITunesID(tmdbID: tmdbID)
                steps.append("tmdb \(tmdbID)→\(itunesID ?? "no apple id")")
            } else {
                steps.append("no tmdb id")
            }
            if itunesID == nil, let year {
                var titles = [title]
                if let originalTitle, !originalTitle.isEmpty, originalTitle != title { titles.append(originalTitle) }
                do {
                    itunesID = try await wikidataITunesID(titles: titles, year: year)
                    steps.append("title→\(itunesID ?? "no apple id")")
                } catch {
                    // Title searches on Wikidata can time out or be rate-limited: skip, retry another day.
                    hadError = true
                    steps.append("title: wikidata busy")
                }
            }
            if let itunesID {
                if let url = try await lookupPreview(itunesID: itunesID) {
                    store(key, url.absoluteString)
                    return Lookup(url: url, note: "found (" + steps.joined(separator: ", ") + ")")
                }
                steps.append("apple \(itunesID): no preview")
            }
        } catch {
            // Network errors are not cached, so the next visit tries again.
            return Lookup(url: nil, note: "error: \(error.localizedDescription) [" + steps.joined(separator: ", ") + "]")
        }
        if !hadError { store(key, "") }
        return Lookup(url: nil, note: "no match (" + steps.joined(separator: ", ") + ")")
    }

    // MARK: Wikidata

    private struct SPARQLResponse: Decodable {
        struct Results: Decodable { let bindings: [[String: Value]] }
        struct Value: Decodable { let value: String }
        let results: Results
    }


    private func wikidataITunesID(tmdbID: String) async throws -> String? {
        let digits = tmdbID.filter(\.isNumber)
        guard !digits.isEmpty else { return nil }
        let query = """
        SELECT ?it WHERE {
          ?film wdt:P4947 "\(digits)" ; wdt:P6398 ?it .
        } LIMIT 1
        """
        return try await runSPARQL(query)
    }

    private func wikidataITunesID(titles: [String], year: Int) async throws -> String? {
        var values: [String] = []
        for t in titles {
            let escaped = t.replacingOccurrences(of: "\\", with: "").replacingOccurrences(of: "\"", with: "\\\"")
            for lang in ["en", "fr"] { values.append("\"\(escaped)\"@\(lang)") }
        }
        let query = """
        SELECT ?it WHERE {
          VALUES ?label { \(values.joined(separator: " ")) }
          ?film rdfs:label ?label ; wdt:P6398 ?it ; wdt:P577 ?date .
          FILTER(YEAR(?date) >= \(year - 1) && YEAR(?date) <= \(year + 1))
        } LIMIT 1
        """
        return try await runSPARQL(query)
    }

    private func runSPARQL(_ query: String) async throws -> String? {
        var components = URLComponents(string: "https://query.wikidata.org/sparql")!
        components.queryItems = [.init(name: "query", value: query), .init(name: "format", value: "json")]
        guard let url = components.url else { return nil }
        var request = URLRequest(url: url)
        request.timeoutInterval = 30
        request.setValue("application/sparql-results+json", forHTTPHeaderField: "Accept")
        request.setValue("MyIPTV-tvOS/1.0 (personal app)", forHTTPHeaderField: "User-Agent")
        let (data, _) = try await URLSession.shared.data(for: request)
        let decoded = try JSONDecoder().decode(SPARQLResponse.self, from: data)
        let raw = decoded.results.bindings.first?["it"]?.value
        return raw.map { $0.filter(\.isNumber) }.flatMap { $0.isEmpty ? nil : $0 }
    }

    // MARK: Apple lookup by ID

    private func lookupPreview(itunesID: String) async throws -> URL? {
        var countries: [String] = []
        if let region = Locale.current.region?.identifier.lowercased() { countries.append(region) }
        for c in ["ca", "us"] where !countries.contains(c) { countries.append(c) }
        for country in countries.prefix(3) {
            await throttle()
            guard let url = URL(string: "https://itunes.apple.com/lookup?id=\(itunesID)&country=\(country)") else { continue }
            var request = URLRequest(url: url)
            request.timeoutInterval = 12
            let (data, _) = try await URLSession.shared.data(for: request)
            let response = try JSONDecoder().decode(Response.self, from: data)
            if let preview = response.results.first(where: { $0.previewUrl != nil })?.previewUrl,
               let u = URL(string: preview.replacingOccurrences(of: "http://", with: "https://")) {
                return u
            }
        }
        return nil
    }

    private func throttle() async {
        let wait = 1.0 - Date().timeIntervalSince(lastRequest)
        if wait > 0 { try? await Task.sleep(for: .seconds(wait)) }
        lastRequest = Date()
    }

    // MARK: Apple title search (often broken for movies, kept as a last resort)

    private struct Response: Decodable {
        struct Item: Decodable {
            let trackName: String?
            let releaseDate: String?
            let previewUrl: String?
        }
        let results: [Item]
    }

    private func search(title: String, year: Int?, country: String) async throws -> URL? {
        await throttle()

        var components = URLComponents(string: "https://itunes.apple.com/search")!
        components.queryItems = [
            .init(name: "term", value: title),
            .init(name: "media", value: "movie"),
            .init(name: "entity", value: "movie"),
            .init(name: "country", value: country),
            .init(name: "limit", value: "15"),
        ]
        guard let url = components.url else { return nil }
        var request = URLRequest(url: url)
        request.timeoutInterval = 12
        let (data, _) = try await URLSession.shared.data(for: request)
        let response = try JSONDecoder().decode(Response.self, from: data)

        let wanted = Self.normalize(title)
        let candidates = response.results.compactMap { item -> (score: Int, url: URL)? in
            guard let preview = item.previewUrl, let name = item.trackName else { return nil }
            let have = Self.normalize(name)
            var score = 0
            if have == wanted { score += 10 }
            else if have.hasPrefix(wanted) || wanted.hasPrefix(have) { score += 5 }
            else { return nil }
            if let year, let date = item.releaseDate, let itemYear = Int(date.prefix(4)) {
                let diff = abs(itemYear - year)
                if diff == 0 { score += 6 } else if diff == 1 { score += 3 } else { return nil }
            }
            let secure = preview.replacingOccurrences(of: "http://", with: "https://")
            guard let u = URL(string: secure) else { return nil }
            return (score, u)
        }
        return candidates.max(by: { $0.score < $1.score })?.url
    }

    // MARK: Cache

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
        if let data = try? JSONEncoder().encode(cache) {
            try? data.write(to: fileURL, options: .atomic)
        }
    }

    static func normalize(_ s: String) -> String {
        let folded = s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
        let kept = folded.unicodeScalars.map { CharacterSet.alphanumerics.contains($0) ? Character($0) : " " }
        return String(kept).split(separator: " ").joined(separator: " ")
    }
}

// MARK: - Muted background trailer

/// Plays a trailer silently behind the movie page. Calls `onReady` when the first frame shows
/// and `onEnded` when it finishes or fails.
struct BackgroundTrailerView: UIViewRepresentable {
    let url: URL
    let isActive: Bool
    var withSound = false
    var onReady: () -> Void
    var onEnded: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> PlayerLayerView {
        let view = PlayerLayerView()
        let player = AVPlayer(url: url)
        player.isMuted = !withSound
        player.automaticallyWaitsToMinimizeStalling = false
        player.preventsDisplaySleepDuringVideoPlayback = false
        view.playerLayer.player = player
        view.playerLayer.videoGravity = .resizeAspectFill
        context.coordinator.attach(player: player, layer: view.playerLayer,
                                   onReady: onReady, onEnded: onEnded)
        if isActive { player.play() }
        return view
    }

    func updateUIView(_ view: PlayerLayerView, context: Context) {
        guard let player = view.playerLayer.player else { return }
        player.isMuted = !withSound
        if isActive { if player.rate == 0 && !context.coordinator.ended { player.play() } }
        else { player.pause() }
    }

    static func dismantleUIView(_ view: PlayerLayerView, coordinator: Coordinator) {
        view.playerLayer.player?.pause()
        view.playerLayer.player = nil
        coordinator.detach()
    }

    final class PlayerLayerView: UIView {
        override class var layerClass: AnyClass { AVPlayerLayer.self }
        var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
    }

    final class Coordinator: NSObject {
        private var readyObservation: NSKeyValueObservation?
        private var statusObservation: NSKeyValueObservation?
        private var endObserver: NSObjectProtocol?
        var ended = false

        func attach(player: AVPlayer, layer: AVPlayerLayer,
                    onReady: @escaping () -> Void, onEnded: @escaping () -> Void) {
            readyObservation = layer.observe(\.isReadyForDisplay, options: [.new]) { layer, _ in
                if layer.isReadyForDisplay { DispatchQueue.main.async { onReady() } }
            }
            statusObservation = player.currentItem?.observe(\.status, options: [.new]) { item, _ in
                if item.status == .failed { DispatchQueue.main.async { onEnded() } }
            }
            endObserver = NotificationCenter.default.addObserver(
                forName: AVPlayerItem.didPlayToEndTimeNotification,
                object: player.currentItem, queue: .main) { [weak self] _ in
                    self?.ended = true
                    onEnded()
                }
        }

        func detach() {
            readyObservation = nil
            statusObservation = nil
            if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        }
    }
}

// MARK: - Full-screen trailer with sound

struct TrailerItem: Identifiable {
    let id = UUID()
    let url: URL
}

struct TrailerPlayerScreen: View {
    let url: URL
    @Environment(\.dismiss) private var dismiss
    @State private var player: AVPlayer?

    var body: some View {
        TrailerPlayerController(player: player)
            .ignoresSafeArea()
            .background(Color.black)
            .onAppear {
                let p = AVPlayer(url: url)
                player = p
                p.play()
            }
            .onDisappear { player?.pause() }
            .onReceive(NotificationCenter.default.publisher(for: AVPlayerItem.didPlayToEndTimeNotification)) { note in
                if (note.object as? AVPlayerItem) === player?.currentItem { dismiss() }
            }
            .onExitCommand { dismiss() }
    }
}

private struct TrailerPlayerController: UIViewControllerRepresentable {
    let player: AVPlayer?
    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let controller = AVPlayerViewController()
        controller.player = player
        return controller
    }
    func updateUIViewController(_ controller: AVPlayerViewController, context: Context) {
        if controller.player !== player { controller.player = player }
    }
}
