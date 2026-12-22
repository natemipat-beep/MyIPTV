import TVServices

/// Top Shelf: full-screen pictures with the details drawn on them by the app (half-watched movies and episodes, then recent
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
                // Not .details: tvOS holds that banner back until the remote is touched.
                return TVTopShelfCarouselContent(style: .actions, items: items)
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
        var contextParts = [context, shared.note].compactMap { $0 }

        // Channels: the programme on air now, chosen each time the Top Shelf is loaded.
        let now = Date()
        if let programme = shared.programmes?.first(where: { $0.start <= now && now < $0.end }) {
            let time = Date.FormatStyle(date: .omitted, time: .shortened)
                .locale(Locale(identifier: snapshot.localeID ?? "en_CA"))
            contextParts = ["\(snapshot.nowTitle ?? "Now"): \(programme.title)"
                + " (\(programme.start.formatted(time)) – \(programme.end.formatted(time)))"]
        }
        item.contextTitle = contextParts.joined(separator: " · ")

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
