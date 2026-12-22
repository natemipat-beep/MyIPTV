import UIKit
import TVServices

/// A Top Shelf tile link: myiptv://channel/<stream id> or myiptv://resume/<progress key>.
enum TopShelfLink: Equatable {
    case channel(Int)
    case resume(String)

    init?(url: URL) {
        guard url.scheme == "myiptv" else { return nil }
        let value = url.pathComponents.dropFirst().first ?? ""
        switch url.host {
        case "channel":
            guard let id = Int(value) else { return nil }
            self = .channel(id)
        case "resume":
            guard !value.isEmpty else { return nil }
            self = .resume(value)
        default:
            return nil
        }
    }
}

/// Writes what the Top Shelf shows (recent channels, Continue Watching) into the App Group folder
/// and asks tvOS to refresh it. Does nothing when the app was signed without an App Group.
@MainActor
final class TopShelfPublisher {
    static let shared = TopShelfPublisher()

    private var pending: Task<Void, Never>?
    private let maxItems = 10

    /// Called whenever recents or progress change; waits a few seconds so bursts are written once.
    func schedule(recents: [Channel], progress: [PlaybackEntry]) {
        guard !DemoMode.isOn, let folder = TopShelfSnapshot.folderURL else { return }
        pending?.cancel()

        var snapshot = TopShelfSnapshot(
            continueTitle: tr("Continue Watching", "Continuer à regarder"),
            channelsTitle: tr("Recent Channels", "Chaînes récentes"),
            shortcutsTitle: "MyIPTV",
            liveTitle: tr("Live TV", "TV en direct"),
            moviesTitle: tr("Movies", "Films"))
        var jobs: [TileJob] = []

        for entry in progress.prefix(maxItems) {
            let file = "cw-\(Self.safeName(entry.key)).jpg"
            snapshot.continueWatching.append(.init(id: "cw-\(entry.key)", title: entry.title, image: file,
                                                   link: "myiptv://resume/\(entry.key)",
                                                   progress: entry.fraction))
            jobs.append(TileJob(file: file, imageURL: entry.posterImageURL, text: entry.title,
                                style: entry.isEpisode ? .fill : .poster))
        }
        for channel in recents.prefix(maxItems) {
            let file = "ch-\(channel.id).jpg"
            snapshot.channels.append(.init(id: "ch-\(channel.id)", title: channel.name, image: file,
                                           link: "myiptv://channel/\(channel.id)"))
            jobs.append(TileJob(file: file, imageURL: channel.iconURLValue, text: channel.name, style: .logo))
        }

        let finalSnapshot = snapshot
        pending = Task {
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            if Task.isCancelled { return }
            await Self.write(finalSnapshot, jobs: jobs, folder: folder)
            if Task.isCancelled { return }
            TVTopShelfContentProvider.topShelfContentDidChange()
        }
    }

    /// One line for Settings → Reports and for the reports: is each step of the Top Shelf working?
    static var statusText: String {
        guard TopShelfSnapshot.folderURL != nil else {
            return tr("No shared folder: only the shortcuts can be shown.",
                      "Pas de dossier partagé : seuls les raccourcis peuvent s’afficher.")
        }
        let time = Date.FormatStyle(date: .abbreviated, time: .shortened).locale(L10n.current.locale)
        let data: String
        if let snapshot = TopShelfSnapshot.load() {
            let count = snapshot.continueWatching.count + snapshot.channels.count
            let when = snapshot.updatedAt.formatted(time)
            data = tr("\(count) tiles saved on \(when).", "\(count) vignettes enregistrées le \(when).")
        } else {
            data = tr("No tiles saved yet.", "Aucune vignette enregistrée.")
        }
        let run: String
        if let date = TopShelfSnapshot.extensionLastRun {
            run = tr("Last shown on \(date.formatted(time)).", "Dernier affichage le \(date.formatted(time)).")
        } else {
            run = tr("Never shown by the Apple TV.", "Jamais affiché par l’Apple TV.")
        }
        return data + " " + run
    }

    private static func safeName(_ key: String) -> String {
        String(key.map { $0.isLetter || $0.isNumber ? $0 : "_" })
    }

    // MARK: Writing

    private struct TileJob: Sendable {
        enum Style: Sendable { case logo, poster, fill }
        let file: String
        let imageURL: URL?
        let text: String
        let style: Style
    }

    nonisolated private static func write(_ snapshot: TopShelfSnapshot, jobs: [TileJob], folder: URL) async {
        let fm = FileManager.default
        try? fm.createDirectory(at: folder, withIntermediateDirectories: true)

        // Pictures are made once per channel / movie; a tile without its file is (re)made.
        for job in jobs {
            let target = folder.appendingPathComponent(job.file)
            if fm.fileExists(atPath: target.path) { continue }
            var picture: UIImage?
            if let url = job.imageURL {
                picture = await ImageCache.load(url: url, maxWidth: 900)
            }
            let tile = renderTile(picture: picture, text: job.text, style: job.style)
            if let data = tile.jpegData(compressionQuality: 0.85) {
                try? data.write(to: target, options: .atomic)
            }
        }

        // Remove pictures no longer listed.
        let keep = Set(jobs.map(\.file))
        if let files = try? fm.contentsOfDirectory(atPath: folder.path) {
            for name in files where name.hasSuffix(".jpg") && !keep.contains(name) {
                try? fm.removeItem(at: folder.appendingPathComponent(name))
            }
        }

        if let url = TopShelfSnapshot.fileURL, let data = try? JSONEncoder().encode(snapshot) {
            try? data.write(to: url, options: .atomic)
        }
    }

    /// A 16:9 tile (960 × 540): channel logo on a dark card, movie poster on a darkened copy of
    /// itself, episode picture filling the tile; the name in big letters when there is no picture.
    nonisolated private static func renderTile(picture: UIImage?, text: String, style: TileJob.Style) -> UIImage {
        let size = CGSize(width: 960, height: 540)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: size, format: format).image { context in
            let bounds = CGRect(origin: .zero, size: size)
            let colors = [UIColor(red: 0.13, green: 0.16, blue: 0.24, alpha: 1).cgColor,
                          UIColor(red: 0.05, green: 0.06, blue: 0.10, alpha: 1).cgColor]
            if let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                                         colors: colors as CFArray, locations: [0, 1]) {
                context.cgContext.drawLinearGradient(gradient, start: .zero,
                                                     end: CGPoint(x: 0, y: size.height), options: [])
            }

            guard let picture, picture.size.width > 0, picture.size.height > 0 else {
                drawName(text, in: bounds.insetBy(dx: 60, dy: 60))
                return
            }
            switch style {
            case .logo:
                picture.draw(in: fit(picture.size, in: bounds.insetBy(dx: 180, dy: 110)))
            case .fill:
                picture.draw(in: fill(picture.size, in: bounds))
            case .poster:
                picture.draw(in: fill(picture.size, in: bounds))
                UIColor(white: 0, alpha: 0.65).setFill()
                context.fill(bounds)
                picture.draw(in: fit(picture.size, in: bounds))
            }
        }
    }

    nonisolated private static func drawName(_ text: String, in rect: CGRect) {
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        paragraph.lineBreakMode = .byTruncatingTail
        let attributes: [NSAttributedString.Key: Any] = [
            .font: UIFont.systemFont(ofSize: 64, weight: .bold),
            .foregroundColor: UIColor.white,
            .paragraphStyle: paragraph,
        ]
        let string = NSAttributedString(string: text, attributes: attributes)
        let height = min(string.boundingRect(with: rect.size, options: [.usesLineFragmentOrigin],
                                             context: nil).height, rect.height)
        string.draw(with: CGRect(x: rect.minX, y: rect.midY - height / 2, width: rect.width, height: height),
                    options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], context: nil)
    }

    nonisolated private static func fit(_ size: CGSize, in rect: CGRect) -> CGRect {
        let scale = min(rect.width / size.width, rect.height / size.height)
        let w = size.width * scale, h = size.height * scale
        return CGRect(x: rect.midX - w / 2, y: rect.midY - h / 2, width: w, height: h)
    }

    nonisolated private static func fill(_ size: CGSize, in rect: CGRect) -> CGRect {
        let scale = max(rect.width / size.width, rect.height / size.height)
        let w = size.width * scale, h = size.height * scale
        return CGRect(x: rect.midX - w / 2, y: rect.midY - h / 2, width: w, height: h)
    }
}
