import Foundation

// Ads the user pointed out with "This is an ad". Only a tiny fingerprint of some of their pictures is kept (on the
// Apple TV), to lower the sound when the same ad is shown again, on any channel.

/// Fingerprint of a picture: brightness and colour strength in 16x9 parts, without the corners (channel logos).
struct AdPicture: Codable, Sendable {
    private static let columns = 16
    private static let rows = 9
    /// Biggest average differences, and smallest likeness, of two views of the same picture.
    private static let maxLumaDifference = 10.0
    private static let maxColorDifference = 12.0
    private static let minLikeness = 0.93
    /// Plainer pictures (one colour, black) say nothing.
    private static let minSpread = 8.0

    private let luma: Data
    private let color: Data

    /// Both maps are `width` x `height`. Nil for a picture too plain to be recognized.
    init?(luma: [UInt8], saturation: [UInt8], width: Int, height: Int) {
        let cellWidth = width / Self.columns
        let cellHeight = height / Self.rows
        guard cellWidth > 0, cellHeight > 0, luma.count >= width * height, saturation.count >= width * height else { return nil }
        var lumaMeans: [UInt8] = []
        var colorMeans: [UInt8] = []
        for row in 0..<Self.rows {
            for column in 0..<Self.columns {
                if (row < 2 || row > 6) && (column < 4 || column > 11) { continue }
                var lumaSum = 0
                var colorSum = 0
                for y in (row * cellHeight)..<((row + 1) * cellHeight) {
                    for x in (column * cellWidth)..<((column + 1) * cellWidth) {
                        lumaSum += Int(luma[y * width + x])
                        colorSum += Int(saturation[y * width + x])
                    }
                }
                lumaMeans.append(UInt8(lumaSum / (cellWidth * cellHeight)))
                colorMeans.append(UInt8(colorSum / (cellWidth * cellHeight)))
            }
        }
        let mean = lumaMeans.reduce(0.0) { $0 + Double($1) } / Double(lumaMeans.count)
        let square = lumaMeans.reduce(0.0) { $0 + (Double($1) - mean) * (Double($1) - mean) } / Double(lumaMeans.count)
        guard square.squareRoot() >= Self.minSpread else { return nil }
        self.luma = Data(lumaMeans)
        self.color = Data(colorMeans)
    }

    func isSame(as other: AdPicture) -> Bool {
        guard luma.count == other.luma.count, color.count == other.color.count, !luma.isEmpty else { return false }
        return Self.difference(luma, other.luma) <= Self.maxLumaDifference
            && Self.difference(color, other.color) <= Self.maxColorDifference
            && likeness(to: other) >= Self.minLikeness
    }

    private static func difference(_ a: Data, _ b: Data) -> Double {
        var sum = 0
        for (x, y) in zip(a, b) { sum += abs(Int(x) - Int(y)) }
        return Double(sum) / Double(max(a.count, 1))
    }

    /// Correlation of the brightness: 1 = same picture, 0 = nothing in common.
    func likeness(to other: AdPicture) -> Double {
        guard luma.count == other.luma.count, !luma.isEmpty else { return 0 }
        let n = Double(luma.count)
        let meanA = luma.reduce(0.0) { $0 + Double($1) } / n
        let meanB = other.luma.reduce(0.0) { $0 + Double($1) } / n
        var ab = 0.0
        var aa = 0.0
        var bb = 0.0
        for (x, y) in zip(luma, other.luma) {
            let a = Double(x) - meanA
            let b = Double(y) - meanB
            ab += a * b
            aa += a * a
            bb += b * b
        }
        let spread = (aa * bb).squareRoot()
        return spread > 0 ? ab / spread : 0
    }
}

struct SavedAd: Codable, Sendable, Identifiable {
    struct Sample: Codable, Sendable {
        /// Seconds since the first picture kept.
        var time: Double
        var picture: AdPicture
    }

    var id = UUID()
    var channel: String
    var lastSeen: Date
    var samples: [Sample]

    var duration: Double { samples.last?.time ?? 0 }
}

/// A picture of the channel that looks like some of a saved ad: at which moments of it.
struct AdHit: Sendable {
    var ad: UUID
    var times: [Double]
}

@MainActor
@Observable
final class AdLibrary {
    static let shared = AdLibrary()

    private static let maxAds = 60
    private static let minSamples = 4

    private(set) var ads: [SavedAd] = []

    private init() {
        guard let url = Self.fileURL, let data = try? Data(contentsOf: url),
              let saved = try? JSONDecoder().decode([SavedAd].self, from: data) else { return }
        ads = saved
    }

    /// Nil when there are too few pictures to recognize the ad by.
    func add(_ samples: [SavedAd.Sample], channel: String) -> UUID? {
        guard samples.count >= Self.minSamples, let first = samples.first else { return nil }
        let shifted = samples.map { SavedAd.Sample(time: $0.time - first.time, picture: $0.picture) }
        let ad = SavedAd(channel: channel, lastSeen: Date(), samples: shifted)
        ads.append(ad)
        while ads.count > Self.maxAds, let oldest = ads.indices.min(by: { ads[$0].lastSeen < ads[$1].lastSeen }) {
            ads.remove(at: oldest)
        }
        save()
        return ad.id
    }

    func remove(_ id: UUID) {
        ads.removeAll { $0.id == id }
        save()
    }

    func removeAll() {
        ads = []
        save()
    }

    /// Shown again: kept longer than the ads that are gone.
    func markSeen(_ id: UUID) {
        guard let index = ads.firstIndex(where: { $0.id == id }) else { return }
        ads[index].lastSeen = Date()
        save()
    }

    nonisolated static func hits(for picture: AdPicture, in ads: [SavedAd]) -> [AdHit] {
        ads.compactMap { ad in
            let times = ad.samples.filter { $0.picture.isSame(as: picture) }.map(\.time)
            return times.isEmpty ? nil : AdHit(ad: ad.id, times: times)
        }
    }

    private static var fileURL: URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?.appendingPathComponent("saved-ads-v1.json")
    }

    private func save() {
        guard let url = Self.fileURL, let data = try? JSONEncoder().encode(ads) else { return }
        try? data.write(to: url, options: .atomic)
    }
}

/// Recognizes a saved ad from several pictures that follow each other with the same timing as in the ad:
/// one picture alone, even a very similar one, is never enough.
struct AdTracker {
    private struct Seen {
        var date: Date
        var hit: AdHit
        var picture: AdPicture
    }

    private static let memory: TimeInterval = 10
    private static let timing = 1.2
    /// Pictures needed when they differ from each other, or when the picture hardly changes.
    private static let needed = 2
    private static let neededStill = 4
    private static let otherLook = 0.8

    private var seen: [Seen] = []

    mutating func reset() { seen = [] }

    /// The ad being shown, if it is sure, and the moment of it.
    mutating func add(_ hits: [AdHit], picture: AdPicture, at date: Date = Date()) -> (ad: UUID, time: Double)? {
        seen.removeAll { date.timeIntervalSince($0.date) > Self.memory }
        var found: (ad: UUID, time: Double)?
        for hit in hits {
            let before = seen.filter { old in
                guard old.hit.ad == hit.ad else { return false }
                let elapsed = date.timeIntervalSince(old.date)
                return old.hit.times.contains { a in hit.times.contains { b in abs((b - a) - elapsed) <= Self.timing } }
            }
            let changes = before.contains { $0.picture.likeness(to: picture) < Self.otherLook }
            if before.count + 1 >= (changes ? Self.needed : Self.neededStill) {
                found = (hit.ad, hit.times.min() ?? 0)
            }
            seen.append(Seen(date: date, hit: hit, picture: picture))
        }
        return found
    }
}
