import TVServices

/// Top Shelf, step 2: "Continue Watching" and "Recent Channels" written by the app in the
/// App Group folder (see TopShelfShared.swift), then the Live TV / Movies shortcuts.
/// Without shared data (no App Group, or nothing watched yet) only the shortcuts are shown.
final class ContentProvider: TVTopShelfContentProvider {
    override func loadTopShelfContent() async -> (any TVTopShelfContent)? {
        TopShelfSnapshot.markExtensionRun()
        let snapshot = TopShelfSnapshot.load()
        let folder = TopShelfSnapshot.folderURL
        var sections: [TVTopShelfItemCollection<TVTopShelfSectionedItem>] = []

        if let snapshot {
            if !snapshot.continueWatching.isEmpty {
                let items = snapshot.continueWatching.map { sharedItem($0, folder: folder) }
                let section = TVTopShelfItemCollection(items: items)
                section.title = snapshot.continueTitle
                sections.append(section)
            }
            if !snapshot.channels.isEmpty {
                let items = snapshot.channels.map { sharedItem($0, folder: folder) }
                let section = TVTopShelfItemCollection(items: items)
                section.title = snapshot.channelsTitle
                sections.append(section)
            }
        }

        let live = shortcut(id: "live", title: snapshot?.liveTitle ?? "Live TV",
                            image: "topshelf-live", link: "myiptv://live")
        let movies = shortcut(id: "movies", title: snapshot?.moviesTitle ?? "Movies",
                              image: "topshelf-movies", link: "myiptv://movies")
        let shortcuts = TVTopShelfItemCollection(items: [live, movies])
        shortcuts.title = snapshot?.shortcutsTitle ?? "MyIPTV"
        sections.append(shortcuts)

        return TVTopShelfSectionedContent(sections: sections)
    }

    private func sharedItem(_ shared: TopShelfSnapshot.Item, folder: URL?) -> TVTopShelfSectionedItem {
        let item = TVTopShelfSectionedItem(identifier: shared.id)
        item.title = shared.title
        item.imageShape = .hdtv
        if let name = shared.image, let folder {
            let url = folder.appendingPathComponent(name)
            if FileManager.default.fileExists(atPath: url.path) {
                item.setImageURL(url, for: .screenScale1x)
                item.setImageURL(url, for: .screenScale2x)
            }
        }
        if let progress = shared.progress, progress > 0 {
            item.playbackProgress = min(progress, 1)
        }
        setLink(shared.link, on: item)
        return item
    }

    private func shortcut(id: String, title: String, image: String, link: String) -> TVTopShelfSectionedItem {
        let item = TVTopShelfSectionedItem(identifier: id)
        item.title = title
        item.imageShape = .hdtv
        if let url = Bundle(for: ContentProvider.self).url(forResource: image, withExtension: "png") {
            item.setImageURL(url, for: .screenScale1x)
            item.setImageURL(url, for: .screenScale2x)
        }
        setLink(link, on: item)
        return item
    }

    private func setLink(_ link: String, on item: TVTopShelfSectionedItem) {
        if let url = URL(string: link) {
            item.displayAction = TVTopShelfAction(url: url)
            item.playAction = TVTopShelfAction(url: url)
        }
    }
}
