import SwiftUI
import UIKit
import ImageIO

/// In-memory cache of downsampled posters and logos.
final class ImageCache: @unchecked Sendable {
    static let shared = ImageCache()

    private let cache = NSCache<NSString, UIImage>()

    /// Own session with a bigger HTTP cache: pictures pushed out of memory come back from disk
    /// instead of being downloaded again while scrolling.
    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.default
        configuration.urlCache = URLCache(memoryCapacity: 16 * 1024 * 1024,
                                          diskCapacity: 300 * 1024 * 1024)
        return URLSession(configuration: configuration)
    }()

    private init() {
        cache.countLimit = 400
        cache.totalCostLimit = 160 * 1024 * 1024     // ~160 MB of decoded images at most
    }

    /// The same address can be cached at several sizes (poster tile, large hero picture).
    private static func key(_ url: URL, _ maxWidth: CGFloat) -> NSString {
        "\(Int(maxWidth))|\(url.absoluteString)" as NSString
    }

    func image(for url: URL, maxWidth: CGFloat) -> UIImage? {
        cache.object(forKey: Self.key(url, maxWidth))
    }

    func store(_ image: UIImage, for url: URL, maxWidth: CGFloat) {
        // Cost = decoded size in bytes, so the total limit above means real memory.
        let cost = image.cgImage.map { $0.bytesPerRow * $0.height } ?? 0
        cache.setObject(image, forKey: Self.key(url, maxWidth), cost: cost)
    }

    /// Downloads and downsamples an image. Runs off the main thread.
    nonisolated static func load(url: URL, maxWidth: CGFloat) async -> UIImage? {
        var request = URLRequest(url: url)
        request.cachePolicy = .returnCacheDataElseLoad
        request.timeoutInterval = 20
        do {
            let (data, response) = try await session.data(for: request)
            if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) { return nil }
            if data.count > 15 * 1024 * 1024 { return nil }   // ignore absurdly large files
            if Task.isCancelled { return nil }                // scrolled away: skip the decode
            // Decode below the interface's priority so scrolling keeps the processor first.
            return await Task.detached(priority: .utility) { () -> UIImage? in
                guard let image = downsample(data: data, maxWidth: maxWidth) else { return nil }
                return image.preparingForDisplay() ?? image   // nothing left to convert at draw time
            }.value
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
    /// False in long poster lists: a plain grey box while loading, no sweeping highlight.
    let animatedLoading: Bool

    @State private var uiImage: UIImage?
    @State private var failed = false

    init(url: URL?,
         maxWidth: CGFloat = 600,
         animatedLoading: Bool = true,
         @ViewBuilder content: @escaping (Image) -> Content,
         @ViewBuilder placeholder: @escaping () -> Placeholder) {
        self.url = url
        self.maxWidth = maxWidth
        self.content = content
        self.placeholder = placeholder
        self.animatedLoading = animatedLoading
        let cached: UIImage? = url.flatMap { ImageCache.shared.image(for: $0, maxWidth: maxWidth) }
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
                // Still loading: grey card, shimmering unless turned off.
                ShimmerPlaceholder(cornerRadius: 0, animated: animatedLoading)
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
        if let cached = ImageCache.shared.image(for: url, maxWidth: maxWidth) {
            if uiImage !== cached { uiImage = cached }   // no needless redraw
            if failed { failed = false }
            return
        }
        // Cells that only fly past during a fast scroll are cancelled here, before any download.
        try? await Task.sleep(for: .milliseconds(80))
        if Task.isCancelled { return }
        let loaded = await ImageCache.load(url: url, maxWidth: maxWidth)
        if Task.isCancelled { return }
        if let loaded {
            ImageCache.shared.store(loaded, for: url, maxWidth: maxWidth)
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
