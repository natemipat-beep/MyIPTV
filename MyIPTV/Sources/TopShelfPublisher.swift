import UIKit
import TVServices

/// A Top Shelf link: myiptv://channel/<stream id>, myiptv://resume/<progress key> (play)
/// or myiptv://info/<progress key> (open the movie or series page).
enum TopShelfLink: Equatable {
    case channel(Int)
    case resume(String)
    case info(String)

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
        case "info":
            guard !value.isEmpty else { return nil }
            self = .info(value)
        default:
            return nil
        }
    }
}

/// Writes what the Top Shelf shows (Continue Watching, recent channels) into the App Group folder
/// and asks tvOS to refresh it. Does nothing when the app was signed without an App Group.
@MainActor
final class TopShelfPublisher {
    static let shared = TopShelfPublisher()

    private struct Request {
        let recents: [Channel]
        let progress: [PlaybackEntry]
        let client: XtreamClient?
    }

    /// Texts and wide picture of a movie or series, asked once per launch.
    private struct Details {
        var summary: String?
        var genre: String?
        var year: Int?
        var badges: [String] = []
        var people: [TopShelfSnapshot.Person] = []
        var backdrop: URL?
    }

    /// Details drawn in the picture itself: tvOS shows its own details banner late, and only on demand.
    private struct Caption: Sendable {
        var facts = ""
        var summary = ""
        var people: [String] = []

        var isEmpty: Bool { facts.isEmpty && summary.isEmpty && people.isEmpty }

        /// Same text, same tag, also after a restart of the app (part of the file name).
        var tag: String {
            var hash: UInt64 = 14_695_981_039_346_656_037
            for byte in ([facts, summary] + people).joined(separator: "|").utf8 {
                hash = (hash ^ UInt64(byte)) &* 1_099_511_628_211
            }
            return String(hash, radix: 36)
        }
    }

    private var latest: Request?
    private var isRunning = false
    private var detailsCache: [String: Details] = [:]
    private var guideCache: [Int: (date: Date, list: [TopShelfSnapshot.Programme])] = [:]
    /// Pictures already prepared since the app started: source → file name.
    private var madePictures: [String: String] = [:]
    private var lastSnapshot: TopShelfSnapshot?

    private let maxWatching = 6
    private let maxChannels = 4

    /// Called whenever recents or progress change. Waits a few seconds so bursts are written once; a change
    /// that comes while writing is handled right after (never cancelled, or playback would keep restarting it).
    func schedule(recents: [Channel], progress: [PlaybackEntry], client: XtreamClient?) {
        guard !DemoMode.isOn, TopShelfSnapshot.folderURL != nil else { return }
        latest = Request(recents: recents, progress: progress, client: client)
        guard !isRunning else { return }
        isRunning = true
        Task {
            while latest != nil {
                try? await Task.sleep(nanoseconds: 3_000_000_000)
                guard let request = latest else { break }
                latest = nil
                await publish(request)
            }
            isRunning = false
        }
    }

    private func publish(_ request: Request) async {
        guard let folder = TopShelfSnapshot.folderURL else { return }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

        var snapshot = TopShelfSnapshot(
            continueTitle: tr("Continue Watching", "Continuer à regarder"),
            channelsTitle: tr("Recent Channels", "Chaînes récentes"),
            shortcutsTitle: "MyIPTV",
            liveTitle: tr("Live TV", "Télé en direct"),
            moviesTitle: tr("Movies", "Films"))
        snapshot.nowTitle = tr("Now", "En ce moment")
        snapshot.localeID = L10n.current.locale.identifier

        // One item per series: its latest episode.
        var seenSeries = Set<Int>()
        let watching = request.progress.filter { entry in
            guard let id = entry.seriesID else { return true }
            return seenSeries.insert(id).inserted
        }
        for entry in watching.prefix(maxWatching) {
            let facts = await details(for: entry, client: request.client)
            var item = TopShelfSnapshot.Item(id: "cw-\(entry.key)", title: entry.title,
                                             link: "myiptv://resume/\(entry.key)")
            item.infoLink = "myiptv://info/\(entry.key)"
            item.summary = facts?.summary
            // Translated here: the facts may have been saved in the other language.
            item.genre = facts?.genre.map { GenreNames.localized($0).prefix(2).joined(separator: ", ") }
            item.year = facts?.year
            item.badges = facts?.badges
            item.people = facts?.people
            if entry.lengthMs > 0 {
                item.seconds = Double(entry.lengthMs / 1000)
                let minutes = max((entry.lengthMs - entry.positionMs) / 60_000, 1)
                item.note = tr("\(minutes) min left", "\(minutes) min restantes")
            }
            let caption = Self.caption(for: item)
            item.image = await picture(name: "full-\(Self.safeName(entry.key))-\(caption.tag)", wide: facts?.backdrop,
                                       other: entry.posterImageURL, text: entry.title,
                                       isLogo: false, caption: caption, folder: folder)
            snapshot.continueWatching.append(item)
        }

        for channel in request.recents.prefix(maxChannels) {
            var item = TopShelfSnapshot.Item(id: "ch-\(channel.id)", title: channel.name,
                                             link: "myiptv://channel/\(channel.id)")
            item.programmes = await guide(for: channel, client: request.client)
            item.image = await picture(name: "full-ch-\(channel.id)", wide: nil,
                                       other: channel.iconURLValue, text: channel.name,
                                       isLogo: true, caption: Caption(), folder: folder)
            snapshot.channels.append(item)
        }

        // Nothing new to show (called often during playback): leave the Top Shelf alone.
        if var last = lastSnapshot {
            last.updatedAt = snapshot.updatedAt
            // tvOS may have cleared the folder: then write it again.
            if last == snapshot, let url = TopShelfSnapshot.fileURL,
               FileManager.default.fileExists(atPath: url.path) { return }
        }
        guard let url = TopShelfSnapshot.fileURL, let data = try? JSONEncoder().encode(snapshot),
              (try? data.write(to: url, options: .atomic)) != nil else { return }
        lastSnapshot = snapshot

        // Remove pictures no longer listed.
        let keep = Set((snapshot.continueWatching + snapshot.channels).compactMap(\.image))
        for name in (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        where name.hasSuffix(".jpg") && !keep.contains(name) {
            try? FileManager.default.removeItem(at: folder.appendingPathComponent(name))
        }
        madePictures = madePictures.filter { keep.contains($0.value) }
        TVTopShelfContentProvider.topShelfContentDidChange()
    }

    // MARK: Details

    private func details(for entry: PlaybackEntry, client: XtreamClient?) async -> Details? {
        let language = L10n.current
        let cacheKey = "\(entry.key)|\(language.rawValue)"
        if let hit = detailsCache[cacheKey] { return hit }
        guard let client else { return nil }

        var result = Details()
        if let movie = entry.makeMovie() {
            guard let info = try? await client.movieInfo(for: movie) else { return nil }
            result.summary = info.plot
            if let id = info.tmdbID, let text = await TMDBService.shared.overview(tmdbID: id, language: language) {
                result.summary = text
            }
            result.genre = Self.shortList(info.genre, limit: 2)?.joined(separator: ", ")
            result.year = info.releaseYear.flatMap { Int($0) }
            if info.is4K { result.badges.append("4k") }
            if info.isDolbyVision { result.badges.append("dv") } else if info.isHDR { result.badges.append("hdr") }
            if info.isDolbyAtmos { result.badges.append("atmos") }
            if let names = Self.shortList(info.director, limit: 2) {
                result.people.append(.init(role: tr("Director", "Réalisation"), names: names))
            }
            if let names = Self.shortList(info.cast, limit: 3) {
                result.people.append(.init(role: tr("Cast", "Distribution"), names: names))
            }
            result.backdrop = info.backdropURLs.first
        } else if let seriesID = entry.seriesID {
            guard let detail = try? await client.seriesDetail(seriesID: seriesID) else { return nil }
            let episode = detail.episodesBySeason.values.joined().first { $0.id == entry.episodeID }
            result.summary = [episode?.plot, detail.plot].compactMap { $0 }.first { !$0.isEmpty }
            result.backdrop = detail.backdropURLs.first
        }
        detailsCache[cacheKey] = result
        return result
    }

    /// The next hours of a channel's guide; asked again after 30 minutes.
    private func guide(for channel: Channel, client: XtreamClient?) async -> [TopShelfSnapshot.Programme]? {
        if let hit = guideCache[channel.id], Date().timeIntervalSince(hit.date) < 1800 { return hit.list }
        guard let client, let entries = try? await client.shortEPG(streamID: channel.id) else {
            return guideCache[channel.id]?.list
        }
        let list = entries.filter { $0.end > Date() }.map {
            TopShelfSnapshot.Programme(title: $0.title, detail: $0.detail, start: $0.start, end: $0.end)
        }
        guideCache[channel.id] = (Date(), list)
        return list
    }

    /// "A, B, C, D" → ["A", "B"]; nil when empty.
    private static func shortList(_ text: String?, limit: Int) -> [String]? {
        let parts = (text ?? "").split(whereSeparator: { ",/|".contains($0) })
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        return parts.isEmpty ? nil : Array(parts.prefix(limit))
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

    private static func caption(for item: TopShelfSnapshot.Item) -> Caption {
        var facts: [String] = []
        if let year = item.year { facts.append(String(year)) }
        if let genre = item.genre, !genre.isEmpty { facts.append(genre) }
        if let seconds = item.seconds, seconds >= 60 {
            let minutes = Int(seconds) / 60
            facts.append(minutes >= 60 ? "\(minutes / 60) h \(minutes % 60) min" : "\(minutes) min")
        }
        let names = ["4k": "4K", "hdr": "HDR", "dv": "Dolby Vision", "atmos": "Dolby Atmos"]
        facts += (item.badges ?? []).compactMap { names[$0] }
        let people = (item.people ?? []).map { "\($0.role): " + $0.names.joined(separator: ", ") }
        return Caption(facts: facts.joined(separator: "  ·  "), summary: item.summary ?? "", people: people)
    }

    // MARK: Pictures

    private enum Style: Sendable { case wide, poster, logo, name }

    /// File name of the full-screen picture of an item, made when missing. The end of the name tells how it
    /// was made, so a poster or a plain name is replaced once the better picture can be loaded.
    private func picture(name: String, wide: URL?, other: URL?, text: String,
                         isLogo: Bool, caption: Caption, folder: URL) async -> String {
        let source = "\(name)|\(wide?.absoluteString ?? "")|\(other?.absoluteString ?? "")"
        if let made = madePictures[source],
           FileManager.default.fileExists(atPath: folder.appendingPathComponent(made).path) { return made }
        let made = await Self.makePicture(name: name, wide: wide, other: other, text: text,
                                          isLogo: isLogo, caption: caption, folder: folder)
        // A stand-in (download failed) is tried again next time.
        if made.hasSuffix("-wide.jpg") || (wide == nil && !made.hasSuffix("-name.jpg")) {
            madePictures[source] = made
        }
        return made
    }

    nonisolated private static func makePicture(name: String, wide: URL?, other: URL?, text: String,
                                                isLogo: Bool, caption: Caption, folder: URL) async -> String {
        func exists(_ file: String) -> Bool {
            FileManager.default.fileExists(atPath: folder.appendingPathComponent(file).path)
        }
        func save(_ image: UIImage, _ file: String) {
            guard let data = image.jpegData(compressionQuality: 0.85) else { return }
            try? data.write(to: folder.appendingPathComponent(file), options: .atomic)
        }

        let wideFile = "\(name)-wide.jpg"
        if exists(wideFile) { return wideFile }
        if let wide, let picture = await loadWide(wide) {
            save(render(picture: picture, text: text, style: .wide, caption: caption), wideFile)
            return wideFile
        }
        let otherFile = "\(name)-\(isLogo ? "logo3" : "poster").jpg"
        if exists(otherFile) { return otherFile }
        if let other, let picture = await ImageCache.load(url: other, maxWidth: 1280, trimmed: isLogo) {
            // An episode picture is already wide; a poster goes on a blurred copy of itself.
            let isWide = picture.size.width > picture.size.height * 1.3
            let style: Style = isLogo ? .logo : (isWide ? .wide : .poster)
            save(render(picture: picture, text: text, style: style, caption: caption), otherFile)
            return otherFile
        }
        let nameFile = "\(name)-name.jpg"
        if !exists(nameFile) { save(render(picture: nil, text: text, style: .name, caption: caption), nameFile) }
        return nameFile
    }

    /// TMDb pictures are asked in their full size (providers often list a small one).
    nonisolated private static func loadWide(_ url: URL) async -> UIImage? {
        let text = url.absoluteString
        if text.contains("image.tmdb.org"),
           let large = URL(string: text.replacingOccurrences(of: "/t/p/[^/]+/", with: "/t/p/original/",
                                                             options: .regularExpression)),
           let picture = await ImageCache.load(url: large, maxWidth: 1920) {
            return picture
        }
        return await ImageCache.load(url: url, maxWidth: 1920)
    }

    /// A full-screen picture (1920 × 1080), darker where text is written on it.
    nonisolated private static func render(picture: UIImage?, text: String, style: Style, caption: Caption) -> UIImage {
        let size = CGSize(width: 1920, height: 1080)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: size, format: format).image { context in
            let bounds = CGRect(origin: .zero, size: size)
            drawGradient(in: context.cgContext, from: UIColor(red: 0.13, green: 0.16, blue: 0.24, alpha: 1),
                         to: UIColor(red: 0.03, green: 0.04, blue: 0.07, alpha: 1), top: 0, bottom: size.height)

            if let picture, picture.size.width > 0, picture.size.height > 0 {
                switch style {
                case .wide, .name:
                    picture.draw(in: fill(picture.size, in: bounds))
                case .poster:
                    context.cgContext.interpolationQuality = .high
                    blurred(picture).draw(in: bounds)
                    UIColor(white: 0, alpha: 0.4).setFill()
                    context.fill(bounds)
                    picture.draw(in: fit(picture.size, in: CGRect(x: 1220, y: 80, width: 580, height: 760)))
                case .logo:
                    picture.draw(in: fit(picture.size, in: CGRect(x: 610, y: 170, width: 700, height: 400)))
                }
            } else {
                drawName(text, in: CGRect(x: 260, y: 170, width: 1400, height: 400))
            }
            drawGradient(in: context.cgContext, from: UIColor(white: 0, alpha: 0), to: UIColor(white: 0, alpha: 0.75),
                         top: size.height * 0.45, bottom: size.height)
            if !caption.isEmpty { draw(caption, in: context.cgContext) }
        }
    }

    /// Facts, summary and people on the left, between the title (top) and the buttons (bottom) of tvOS.
    nonisolated private static func draw(_ caption: Caption, in context: CGContext) {
        if let shade = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                                  colors: [UIColor(white: 0, alpha: 0.8).cgColor,
                                           UIColor(white: 0, alpha: 0).cgColor] as CFArray, locations: [0, 1]) {
            context.drawLinearGradient(shade, start: .zero, end: CGPoint(x: 1300, y: 0), options: [])
        }

        var blocks: [(text: NSAttributedString, maxHeight: CGFloat)] = []
        func add(_ text: String, size: CGFloat, weight: UIFont.Weight, alpha: CGFloat, lines: CGFloat) {
            guard !text.isEmpty else { return }
            let font = UIFont.systemFont(ofSize: size, weight: weight)
            let paragraph = NSMutableParagraphStyle()
            paragraph.lineBreakMode = .byWordWrapping
            let string = NSAttributedString(string: text, attributes: [
                .font: font, .foregroundColor: UIColor(white: 1, alpha: alpha), .paragraphStyle: paragraph,
            ])
            blocks.append((string, (font.lineHeight * lines).rounded(.up) + 1))
        }
        add(caption.facts, size: 28, weight: .semibold, alpha: 1, lines: 1)
        add(caption.summary, size: 30, weight: .regular, alpha: 0.95, lines: 5)
        for person in caption.people.prefix(2) { add(person, size: 24, weight: .medium, alpha: 0.75, lines: 1) }

        let width: CGFloat = 920, spacing: CGFloat = 14
        let options: NSStringDrawingOptions = [.usesLineFragmentOrigin, .truncatesLastVisibleLine]
        let heights = blocks.map { block in
            min(block.text.boundingRect(with: CGSize(width: width, height: 4000), options: [.usesLineFragmentOrigin],
                                        context: nil).height.rounded(.up) + 1, block.maxHeight)
        }
        var y = 780 - heights.reduce(0, +) - spacing * CGFloat(max(blocks.count - 1, 0))
        for (block, height) in zip(blocks, heights) {
            block.text.draw(with: CGRect(x: 90, y: y, width: width, height: height), options: options, context: nil)
            y += height + spacing
        }
    }

    nonisolated private static func drawGradient(in context: CGContext, from: UIColor, to: UIColor,
                                                 top: CGFloat, bottom: CGFloat) {
        guard let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                                        colors: [from.cgColor, to.cgColor] as CFArray, locations: [0, 1]) else { return }
        context.drawLinearGradient(gradient, start: CGPoint(x: 0, y: top), end: CGPoint(x: 0, y: bottom), options: [])
    }

    /// A tiny copy: drawn full screen it looks blurred.
    nonisolated private static func blurred(_ picture: UIImage) -> UIImage {
        let size = CGSize(width: 32, height: 18)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: size, format: format).image { _ in
            picture.draw(in: fill(picture.size, in: CGRect(origin: .zero, size: size)))
        }
    }

    nonisolated private static func drawName(_ text: String, in rect: CGRect) {
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        paragraph.lineBreakMode = .byTruncatingTail
        let attributes: [NSAttributedString.Key: Any] = [
            .font: UIFont.systemFont(ofSize: 110, weight: .bold),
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
