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

    func trailer(title: String, year: Int?) async -> Lookup {
        loadIfNeeded()
        let key = "\(Self.normalize(title))|\(year.map(String.init) ?? "")"
        if let cached = cache[key] {
            return Lookup(url: cached.isEmpty ? nil : URL(string: cached), note: "cached")
        }

        var countries: [String] = []
        if let region = Locale.current.region?.identifier.lowercased() { countries.append(region) }
        for c in ["ca", "us"] where !countries.contains(c) { countries.append(c) }

        var note = "no match"
        for country in countries.prefix(3) {
            do {
                if let url = try await search(title: title, year: year, country: country) {
                    store(key, url.absoluteString)
                    return Lookup(url: url, note: "found (\(country))")
                }
            } catch {
                note = "error: \(error.localizedDescription)"
                return Lookup(url: nil, note: note)   // don't cache network errors
            }
        }
        store(key, "")
        return Lookup(url: nil, note: note)
    }

    // MARK: iTunes search

    private struct Response: Decodable {
        struct Item: Decodable {
            let trackName: String?
            let releaseDate: String?
            let previewUrl: String?
        }
        let results: [Item]
    }

    private func search(title: String, year: Int?, country: String) async throws -> URL? {
        let wait = 3.5 - Date().timeIntervalSince(lastRequest)
        if wait > 0 { try await Task.sleep(for: .seconds(wait)) }
        lastRequest = Date()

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
    var onReady: () -> Void
    var onEnded: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> PlayerLayerView {
        let view = PlayerLayerView()
        let player = AVPlayer(url: url)
        player.isMuted = true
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
