import TVServices

/// Top Shelf: full-screen pictures with a details banner (half-watched movies and episodes, then recent
/// channels), written by the app in the App Group folder (see TopShelfShared.swift).
/// Without shared data (no App Group, or nothing watched yet) two shortcuts are shown instead.
final class ContentProvider: TVTopShelfContentProvider {
    override func loadTopShelfContent() async -> (any TVTopShelfContent)? {
        TopShelfSnapshot.markExtensionRun()
        let snapshot = TopShelfSnapshot.load()

        if let snapshot, let folder = TopShelfSnapshot.folderURL {
            let watching = snapshot.continueWatching.map {
                carouselItem($0, context: snapshot.continueTitle, snapshot: snapshot, folder: folder)
            }
            let channels = snapshot.channels.map {
                carouselItem($0, context: snapshot.channelsTitle, snapshot: snapshot, folder: folder)
            }
            let items = watching + channels
            if !items.isEmpty {
                return TVTopShelfCarouselContent(style: .details, items: items)
            }
        }

        let live = shortcut(id: "live", title: snapshot?.liveTitle ?? "Live TV",
                            image: "topshelf-live", link: "myiptv://live")
        let movies = shortcut(id: "movies", title: snapshot?.moviesTitle ?? "Movies",
                              image: "topshelf-movies", link: "myiptv://movies")
        let shortcuts = TVTopShelfItemCollection(items: [live, movies])
        shortcuts.title = snapshot?.shortcutsTitle ?? "MyIPTV"
        return TVTopShelfSectionedContent(sections: [shortcuts])
    }

    // MARK: Full-screen items

    private func carouselItem(_ shared: TopShelfSnapshot.Item, context: String,
                              snapshot: TopShelfSnapshot, folder: URL) -> TVTopShelfCarouselItem {
        let item = TVTopShelfCarouselItem(identifier: shared.id)
        item.title = shared.title
        item.contextTitle = [context, shared.note].compactMap { $0 }.joined(separator: " · ")
        item.summary = shared.summary
        item.genre = shared.genre
        if let seconds = shared.seconds, seconds > 0 { item.duration = seconds }
        if let year = shared.year {
            // Mid-year, so no time zone can move it to another year.
            item.creationDate = Calendar(identifier: .gregorian)
                .date(from: DateComponents(year: year, month: 6, day: 15))
        }

        // Channels: the programme on air now, chosen each time the Top Shelf is loaded.
        let now = Date()
        if let programme = shared.programmes?.first(where: { $0.start <= now && now < $0.end }) {
            let time = Date.FormatStyle(date: .omitted, time: .shortened)
                .locale(Locale(identifier: snapshot.localeID ?? "en_CA"))
            var text = "\(snapshot.nowTitle ?? "Now"): \(programme.title)"
                + " (\(programme.start.formatted(time)) – \(programme.end.formatted(time)))"
            if !programme.detail.isEmpty { text += "\n" + programme.detail }
            item.summary = text
        }

        var options: TVTopShelfCarouselItem.MediaOptions = []
        for badge in shared.badges ?? [] {
            switch badge {
            case "4k": options.insert(.videoResolution4K)
            case "hdr": options.insert(.videoColorSpaceHDR)
            case "dv": options.insert(.videoColorSpaceDolbyVision)
            case "atmos": options.insert(.audioDolbyAtmos)
            default: break
            }
        }
        item.mediaOptions = options
        item.namedAttributes = (shared.people ?? []).map {
            TVTopShelfNamedAttribute(name: $0.role, values: $0.names)
        }

        if let name = shared.image {
            let url = folder.appendingPathComponent(name)
            if FileManager.default.fileExists(atPath: url.path) {
                item.setImageURL(url, for: .screenScale1x)
                item.setImageURL(url, for: .screenScale2x)
            }
        }
        if let url = URL(string: shared.link) { item.playAction = TVTopShelfAction(url: url) }
        if let link = shared.infoLink, let url = URL(string: link) {
            item.displayAction = TVTopShelfAction(url: url)
        }
        return item
    }

    // MARK: Shortcuts

    private func shortcut(id: String, title: String, image: String, link: String) -> TVTopShelfSectionedItem {
        let item = TVTopShelfSectionedItem(identifier: id)
        item.title = title
        item.imageShape = .hdtv
        if let url = Bundle.main.url(forResource: image, withExtension: "png") {
            item.setImageURL(url, for: .screenScale1x)
            item.setImageURL(url, for: .screenScale2x)
        }
        if let url = URL(string: link) {
            item.displayAction = TVTopShelfAction(url: url)
            item.playAction = TVTopShelfAction(url: url)
        }
        return item
    }
}
