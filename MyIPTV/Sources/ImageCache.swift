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
        cache.countLimit = 600
        // ~240 MB of decoded images at most (about 160 posters); tvOS empties it when memory runs low.
        cache.totalCostLimit = 240 * 1024 * 1024
    }

    /// The same address can be cached at several sizes (poster tile, large hero picture).
    private static func key(_ url: URL, _ maxWidth: CGFloat, _ trimmed: Bool) -> NSString {
        "\(Int(maxWidth))\(trimmed ? "t" : "")|\(url.absoluteString)" as NSString
    }

    func image(for url: URL, maxWidth: CGFloat, trimmed: Bool = false) -> UIImage? {
        cache.object(forKey: Self.key(url, maxWidth, trimmed))
    }

    func store(_ image: UIImage, for url: URL, maxWidth: CGFloat, trimmed: Bool = false) {
        // Cost = decoded size in bytes, so the total limit above means real memory.
        let cost = image.cgImage.map { $0.bytesPerRow * $0.height } ?? 0
        cache.setObject(image, forKey: Self.key(url, maxWidth, trimmed), cost: cost)
    }

    /// Downloads and downsamples an image. Runs off the main thread.
    /// `trimmed`: also cuts the empty space around it (channel logos).
    nonisolated static func load(url: URL, maxWidth: CGFloat, trimmed: Bool = false) async -> UIImage? {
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
                if trimmed { return trimEdges(image) }
                return image.preparingForDisplay() ?? image   // nothing left to convert at draw time
            }.value
        } catch {
            return nil
        }
    }

    /// Cuts the transparent (or plain one-colour) border of a logo, so that logos drawn in the same
    /// frame look equally big, and centres its solid part: faint shadows and stray pixels do not count.
    /// Returns the picture unchanged when no logo is found.
    nonisolated static func trimEdges(_ image: UIImage) -> UIImage {
        guard let cg = image.cgImage else { return image }
        let w = cg.width, h = cg.height
        guard w > 8, h > 8, w * h <= 4_000_000,
              let context = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return image }
        context.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        guard let data = context.data else { return image }
        let pixels = data.bindMemory(to: UInt8.self, capacity: w * h * 4)

        // Same solid colour in the four corners: a logo on a plain background.
        let corners = [0, w - 1, (h - 1) * w, h * w - 1].map { $0 * 4 }
        let first = corners[0]
        let isPlain = corners.allSatisfy { corner in
            pixels[corner + 3] > 250
                && (0..<3).allSatisfy { abs(Int(pixels[corner + $0]) - Int(pixels[first + $0])) < 12 }
        }
        let r = Int(pixels[first]), g = Int(pixels[first + 1]), b = Int(pixels[first + 2])

        // Solid pixels in every column and row.
        var columns = [Int](repeating: 0, count: w)
        var rows = [Int](repeating: 0, count: h)
        for y in 0..<h {
            for x in 0..<w {
                let i = (y * w + x) * 4
                let solid: Bool
                if isPlain {
                    let dr: Int = abs(Int(pixels[i]) - r)
                    let dg: Int = abs(Int(pixels[i + 1]) - g)
                    let db: Int = abs(Int(pixels[i + 2]) - b)
                    solid = dr + dg + db > 60
                } else {
                    solid = pixels[i + 3] > 90
                }
                if solid {
                    columns[x] += 1
                    rows[y] += 1
                }
            }
        }
        // A few isolated pixels are not the logo.
        let columnMinimum = max(2, h / 60), rowMinimum = max(2, w / 60)
        guard let minX = columns.firstIndex(where: { $0 >= columnMinimum }),
              let maxX = columns.lastIndex(where: { $0 >= columnMinimum }),
              let minY = rows.firstIndex(where: { $0 >= rowMinimum }),
              let maxY = rows.lastIndex(where: { $0 >= rowMinimum }) else { return image }

        // The same margin on the four sides, even where the picture itself stops: keeps the logo centred.
        let coreWidth = maxX - minX + 1, coreHeight = maxY - minY + 1
        guard coreWidth >= 8, coreHeight >= 4 else { return image }
        let margin = max(coreWidth, coreHeight) * (isPlain ? 6 : 3) / 100 + 1
        let box = CGRect(x: minX - margin, y: minY - margin,
                         width: coreWidth + 2 * margin, height: coreHeight + 2 * margin)
        let inside = box.intersection(CGRect(x: 0, y: 0, width: w, height: h))
        guard let part = context.makeImage()?.cropping(to: inside),
              let canvas = CGContext(data: nil, width: Int(box.width), height: Int(box.height),
                                     bitsPerComponent: 8, bytesPerRow: 0,
                                     space: CGColorSpaceCreateDeviceRGB(),
                                     bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return image }
        if isPlain {
            canvas.setFillColor(red: CGFloat(r) / 255, green: CGFloat(g) / 255, blue: CGFloat(b) / 255, alpha: 1)
            canvas.fill(CGRect(x: 0, y: 0, width: box.width, height: box.height))
        }
        // Core Graphics counts y from the bottom.
        canvas.draw(part, in: CGRect(x: inside.minX - box.minX, y: box.maxY - inside.maxY,
                                     width: inside.width, height: inside.height))
        guard let result = canvas.makeImage() else { return image }
        return UIImage(cgImage: result)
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

/// Loads the posters of the next rows before they scroll into view: a row then appears complete, with no
/// download or decoding in the middle of the movement.
@MainActor
final class PosterPrefetcher {
    static let shared = PosterPrefetcher()
    /// Same size as PosterCard, or the cached picture would not be found.
    nonisolated static let posterWidth: CGFloat = 500

    private var waiting: [URL] = []
    private var running: [URL: Task<UIImage?, Never>] = [:]
    /// Few at a time, so that decoding never takes the whole processor.
    private let limit = 4

    /// Replaces what was still waiting: rows that were flown past are no longer worth loading.
    func prefetch(_ urls: [URL]) {
        var seen = Set<URL>()
        waiting = urls.filter { url in
            running[url] == nil && seen.insert(url).inserted
                && ImageCache.shared.image(for: url, maxWidth: Self.posterWidth) == nil
        }
        startNext()
    }

    /// The picture being loaded right now, so that a card does not download it a second time.
    func pending(_ url: URL) -> Task<UIImage?, Never>? { running[url] }

    private func startNext() {
        while running.count < limit, !waiting.isEmpty {
            let url = waiting.removeFirst()
            let task = Task.detached(priority: .utility) { () -> UIImage? in
                await ImageCache.load(url: url, maxWidth: PosterPrefetcher.posterWidth)
            }
            running[url] = task
            Task {
                if let image = await task.value {
                    ImageCache.shared.store(image, for: url, maxWidth: Self.posterWidth)
                }
                running[url] = nil
                startNext()
            }
        }
    }
}

/// AsyncImage replacement with an in-memory cache and downsampling.
struct CachedAsyncImage<Content: View, Placeholder: View>: View {
    let url: URL?
    let maxWidth: CGFloat
    /// The picture and its size.
    let content: (Image, CGSize) -> Content
    let placeholder: () -> Placeholder
    /// False in long poster lists: a plain grey box while loading, no sweeping highlight.
    let animatedLoading: Bool
    /// True for channel logos: the empty space around the picture is cut.
    let trimmed: Bool

    @State private var uiImage: UIImage?
    @State private var failed = false

    init(url: URL?,
         maxWidth: CGFloat = 600,
         animatedLoading: Bool = true,
         trimmed: Bool = false,
         @ViewBuilder content: @escaping (Image) -> Content,
         @ViewBuilder placeholder: @escaping () -> Placeholder) {
        self.init(sizedURL: url, maxWidth: maxWidth, animatedLoading: animatedLoading, trimmed: trimmed,
                  sizedContent: { image, _ in content(image) }, placeholder: placeholder)
    }

    /// For a caller that needs the size of the picture to draw it.
    init(sizedURL url: URL?,
         maxWidth: CGFloat = 600,
         animatedLoading: Bool = true,
         trimmed: Bool = false,
         @ViewBuilder sizedContent: @escaping (Image, CGSize) -> Content,
         @ViewBuilder placeholder: @escaping () -> Placeholder) {
        self.url = url
        self.maxWidth = maxWidth
        self.content = sizedContent
        self.placeholder = placeholder
        self.animatedLoading = animatedLoading
        self.trimmed = trimmed
        let cached: UIImage? = url.flatMap { ImageCache.shared.image(for: $0, maxWidth: maxWidth, trimmed: trimmed) }
        _uiImage = State(initialValue: cached)
    }

    var body: some View {
        ZStack {
            if let uiImage {
                content(Image(uiImage: uiImage), uiImage.size)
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
        if let cached = ImageCache.shared.image(for: url, maxWidth: maxWidth, trimmed: trimmed) {
            if uiImage !== cached { uiImage = cached }   // no needless redraw
            if failed { failed = false }
            return
        }
        // Already on its way (loaded ahead of the scrolling).
        if maxWidth == PosterPrefetcher.posterWidth, !trimmed,
           let pending = PosterPrefetcher.shared.pending(url), let image = await pending.value {
            if Task.isCancelled { return }
            uiImage = image
            failed = false
            return
        }
        // Cells that only fly past during a fast scroll are cancelled here, before any download.
        try? await Task.sleep(for: .milliseconds(80))
        if Task.isCancelled { return }
        let loaded = await ImageCache.load(url: url, maxWidth: maxWidth, trimmed: trimmed)
        if Task.isCancelled { return }
        if let loaded {
            ImageCache.shared.store(loaded, for: url, maxWidth: maxWidth, trimmed: trimmed)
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
