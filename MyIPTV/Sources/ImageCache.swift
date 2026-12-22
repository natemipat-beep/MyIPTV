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
    /// frame look equally big. Returns the picture unchanged when there is nothing to cut.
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

        var minX = w, maxX = -1, minY = h, maxY = -1
        for y in 0..<h {
            for x in 0..<w {
                let i = (y * w + x) * 4
                let visible: Bool
                if isPlain {
                    let dr: Int = abs(Int(pixels[i]) - r)
                    let dg: Int = abs(Int(pixels[i + 1]) - g)
                    let db: Int = abs(Int(pixels[i + 2]) - b)
                    visible = dr + dg + db > 60
                } else {
                    visible = pixels[i + 3] > 24
                }
                if visible {
                    if x < minX { minX = x }
                    if x > maxX { maxX = x }
                    if y < minY { minY = y }
                    maxY = y
                }
            }
        }
        guard maxX >= minX, maxY >= minY else { return image }

        var box = CGRect(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1)
        if isPlain {
            // Keep a little of the background around the drawing.
            let margin = (max(box.width, box.height) * 0.06).rounded()
            box = box.insetBy(dx: -margin, dy: -margin)
        }
        box = box.intersection(CGRect(x: 0, y: 0, width: w, height: h))
        guard box.width >= 8, box.height >= 4, let cut = context.makeImage()?.cropping(to: box) else { return image }
        return UIImage(cgImage: cut)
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
        self.url = url
        self.maxWidth = maxWidth
        self.content = content
        self.placeholder = placeholder
        self.animatedLoading = animatedLoading
        self.trimmed = trimmed
        let cached: UIImage? = url.flatMap { ImageCache.shared.image(for: $0, maxWidth: maxWidth, trimmed: trimmed) }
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
        if let cached = ImageCache.shared.image(for: url, maxWidth: maxWidth, trimmed: trimmed) {
            if uiImage !== cached { uiImage = cached }   // no needless redraw
            if failed { failed = false }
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
