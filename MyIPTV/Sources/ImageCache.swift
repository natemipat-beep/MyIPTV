import SwiftUI
import UIKit
import ImageIO

/// In-memory cache of downsampled posters and logos.
final class ImageCache: @unchecked Sendable {
    static let shared = ImageCache()

    private let cache = NSCache<NSURL, UIImage>()

    private init() {
        cache.countLimit = 400
        cache.totalCostLimit = 160 * 1024 * 1024     // ~160 MB of decoded images at most
    }

    func image(for url: URL) -> UIImage? {
        cache.object(forKey: url as NSURL)
    }

    func store(_ image: UIImage, for url: URL) {
        // Cost = decoded size in bytes, so the total limit above means real memory.
        let cost = image.cgImage.map { $0.bytesPerRow * $0.height } ?? 0
        cache.setObject(image, forKey: url as NSURL, cost: cost)
    }

    /// Downloads and downsamples an image. Runs off the main thread.
    nonisolated static func load(url: URL, maxWidth: CGFloat) async -> UIImage? {
        var request = URLRequest(url: url)
        request.cachePolicy = .returnCacheDataElseLoad
        request.timeoutInterval = 20
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) { return nil }
            if data.count > 15 * 1024 * 1024 { return nil }   // ignore absurdly large files
            return downsample(data: data, maxWidth: maxWidth)
        } catch {
            return nil
        }
    }

    nonisolated static func downsample(data: Data, maxWidth: CGFloat) -> UIImage? {
        let sourceOptions = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, sourceOptions) else { return nil }
        var maxPixel = maxWidth
        if let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
           let w = props[kCGImagePropertyPixelWidth] as? CGFloat,
           let h = props[kCGImagePropertyPixelHeight] as? CGFloat,
           w > 0, h > w {
            // Portrait: the width limit applies to the short side.
            maxPixel = maxWidth * h / w
        }
        let options = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
        ] as CFDictionary
        guard let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options) else { return nil }
        return UIImage(cgImage: cg)
    }
}

/// AsyncImage replacement with an in-memory cache and downsampling.
struct CachedAsyncImage<Content: View, Placeholder: View>: View {
    let url: URL?
    let maxWidth: CGFloat
    let content: (Image) -> Content
    let placeholder: () -> Placeholder

    @State private var uiImage: UIImage?
    @State private var failed = false

    init(url: URL?,
         maxWidth: CGFloat = 600,
         @ViewBuilder content: @escaping (Image) -> Content,
         @ViewBuilder placeholder: @escaping () -> Placeholder) {
        self.url = url
        self.maxWidth = maxWidth
        self.content = content
        self.placeholder = placeholder
        let cached: UIImage? = url.flatMap { ImageCache.shared.image(for: $0) }
        _uiImage = State(initialValue: cached)
    }

    var body: some View {
        ZStack {
            if let uiImage {
                content(Image(uiImage: uiImage))
            } else if failed || url == nil {
                // No picture: the caller's own placeholder (e.g. a title card).
                placeholder()
            } else {
                // Still loading: shimmering grey card.
                ShimmerPlaceholder(cornerRadius: 0)
            }
        }
        .task(id: url) {
            await load()
        }
    }

    private func load() async {
        guard let url else {
            uiImage = nil
            failed = false
            return
        }
        if let cached = ImageCache.shared.image(for: url) {
            uiImage = cached
            failed = false
            return
        }
        let loaded = await ImageCache.load(url: url, maxWidth: maxWidth)
        if Task.isCancelled { return }
        if let loaded {
            ImageCache.shared.store(loaded, for: url)
            uiImage = loaded
            failed = false
        } else {
            failed = true
        }
    }
}

extension CachedAsyncImage where Placeholder == ShimmerPlaceholder {
    /// Same as the main init, with the default placeholder set to a shimmering box.
    init(url: URL?,
         maxWidth: CGFloat = 600,
         @ViewBuilder content: @escaping (Image) -> Content) {
        self.init(url: url, maxWidth: maxWidth, content: content, placeholder: { ShimmerPlaceholder() })
    }
}
