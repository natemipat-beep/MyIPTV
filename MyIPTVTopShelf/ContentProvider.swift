import TVServices

/// Top Shelf, step 1: a fixed "MyIPTV" row with two shortcuts (no data shared with the app yet).
/// It only checks that the extension is signed and installed with the app.
final class ContentProvider: TVTopShelfContentProvider {
    override func loadTopShelfContent() async -> (any TVTopShelfContent)? {
        let live = makeItem(id: "live", title: "Live TV", image: "topshelf-live", link: "myiptv://live")
        let movies = makeItem(id: "movies", title: "Movies", image: "topshelf-movies", link: "myiptv://movies")
        let section = TVTopShelfItemCollection(items: [live, movies])
        section.title = "MyIPTV"
        return TVTopShelfSectionedContent(sections: [section])
    }

    private func makeItem(id: String, title: String, image: String, link: String) -> TVTopShelfSectionedItem {
        let item = TVTopShelfSectionedItem(identifier: id)
        item.title = title
        item.imageShape = .hdtv
        if let url = Bundle(for: ContentProvider.self).url(forResource: image, withExtension: "png") {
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
