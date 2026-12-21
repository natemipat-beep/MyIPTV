import Foundation
import Observation

/// One programme in the guide.
struct EPGEntry: Hashable, Identifiable {
    let title: String
    let detail: String
    let start: Date
    let end: Date

    var id: TimeInterval { start.timeIntervalSince1970 }

    func isCurrent(at date: Date) -> Bool {
        start <= date && date < end
    }

    /// 0...1 through the programme.
    func progress(at date: Date) -> Double {
        let total = end.timeIntervalSince(start)
        guard total > 0 else { return 0 }
        return min(max(date.timeIntervalSince(start) / total, 0), 1)
    }
}

/// Answer of player_api action get_short_epg, decoded loosely.
struct XtreamEPGDTO: Decodable {
    struct Item: Decodable {
        let title: String?
        let description: String?
        let start: String?
        let end: String?
        let startTimestamp: String?
        let stopTimestamp: String?

        enum CodingKeys: String, CodingKey {
            case title, description, start, end
            case startTimestamp = "start_timestamp"
            case stopTimestamp = "stop_timestamp"
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            title = c.lossyString(.title)
            description = c.lossyString(.description)
            start = c.lossyString(.start)
            end = c.lossyString(.end)
            startTimestamp = c.lossyString(.startTimestamp)
            stopTimestamp = c.lossyString(.stopTimestamp)
        }
    }

    let listings: [Item]

    enum CodingKeys: String, CodingKey { case listings = "epg_listings" }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        listings = (try? c.decode([Item].self, forKey: .listings)) ?? []
    }

    func makeEntries() -> [EPGEntry] {
        var result: [EPGEntry] = []
        for item in listings {
            guard let start = Self.date(timestamp: item.startTimestamp, text: item.start),
                  let end = Self.date(timestamp: item.stopTimestamp, text: item.end),
                  end > start else { continue }
            let title = Self.decodeText(item.title)
            if title.isEmpty { continue }
            result.append(EPGEntry(title: title, detail: Self.decodeText(item.description), start: start, end: end))
        }
        return result.sorted { $0.start < $1.start }
    }

    /// Titles and descriptions are base64; fall back to the raw text if they are not.
    static func decodeText(_ raw: String?) -> String {
        guard let raw, !raw.isEmpty else { return "" }
        if let data = Data(base64Encoded: raw),
           let text = String(data: data, encoding: .utf8),
           !text.isEmpty {
            return text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return raw.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func date(timestamp: String?, text: String?) -> Date? {
        if let timestamp, let value = Double(timestamp), value > 0 {
            return Date(timeIntervalSince1970: value)
        }
        if let text {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
            return formatter.date(from: text)
        }
        return nil
    }
}

/// Now / next programme info per channel. Cached for 10 minutes, at most 3 requests at a time.
@MainActor
@Observable
final class EPGStore {
    private struct Cached {
        var entries: [EPGEntry]
        var fetchedAt: Date
        var failed: Bool
    }

    private var cache: [Int: Cached] = [:]

    @ObservationIgnored private var inFlight = Set<Int>()
    @ObservationIgnored private var active = 0
    @ObservationIgnored private var waiters: [CheckedContinuation<Void, Never>] = []

    private static let maxAge: TimeInterval = 600
    private static let failureAge: TimeInterval = 60
    private static let maxConcurrent = 3

    func current(for streamID: Int, at date: Date = Date()) -> EPGEntry? {
        cache[streamID]?.entries.first { $0.isCurrent(at: date) }
    }

    func next(for streamID: Int, at date: Date = Date()) -> EPGEntry? {
        guard let entries = cache[streamID]?.entries else { return nil }
        if let current = entries.first(where: { $0.isCurrent(at: date) }) {
            return entries.first { $0.start >= current.end }
        }
        return entries.first { $0.start > date }
    }

    /// The programmes that start after `date` (and after the current one), soonest first.
    func upcoming(for streamID: Int, after date: Date = Date(), limit: Int = 6) -> [EPGEntry] {
        guard let entries = cache[streamID]?.entries else { return [] }
        return Array(entries.filter { $0.start > date }.prefix(limit))
    }

    func reset() {
        cache = [:]
    }

    /// Fetches the guide for a channel unless a fresh copy is cached. Failures are ignored.
    func request(streamID: Int, client: XtreamClient) async {
        if let cached = cache[streamID] {
            let limit = cached.failed ? Self.failureAge : Self.maxAge
            if Date().timeIntervalSince(cached.fetchedAt) < limit { return }
        }
        if inFlight.contains(streamID) { return }
        inFlight.insert(streamID)
        defer { inFlight.remove(streamID) }

        await acquire()
        defer { release() }
        if Task.isCancelled { return }

        do {
            let entries = try await client.shortEPG(streamID: streamID, limit: 40)
            cache[streamID] = Cached(entries: entries, fetchedAt: Date(), failed: false)
        } catch {
            if Task.isCancelled { return }
            let old = cache[streamID]?.entries ?? []
            cache[streamID] = Cached(entries: old, fetchedAt: Date(), failed: true)
        }
    }

    private func acquire() async {
        if active < Self.maxConcurrent {
            active += 1
            return
        }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            waiters.append(continuation)
        }
    }

    private func release() {
        if waiters.isEmpty {
            active -= 1
        } else {
            waiters.removeFirst().resume()
        }
    }
}
