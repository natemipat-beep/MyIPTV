import Foundation

/// Shared between the app and the Top Shelf extension (both targets compile this file).
///
/// The app and the extension exchange data through an App Group folder. When atvloadly re-signs
/// the app with a free Apple ID, it may rename the group (for example by adding the team ID),
/// so the real name is read from the signing profile embedded in the bundle.
/// atvloadly gives the app and the extension one common group plus a private one each, named after
/// the common one with more text added: the shortest name is the one both can open.
enum SharedGroup {
    static let defaultID = "group.com.personal.myiptv"

    /// The App Group folder, or nil when the signature gives no App Group.
    static let containerURL: URL? = {
        for id in candidateIDs() {
            if let url = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: id) {
                return url
            }
        }
        return nil
    }()

    private static func candidateIDs() -> [String] {
        var ids: [String] = []
        // The extension lives in MyIPTV.app/PlugIns/X.appex: also look at the app's profile.
        let bundles = [Bundle.main.bundleURL,
                       Bundle.main.bundleURL.deletingLastPathComponent().deletingLastPathComponent()]
        for bundleURL in bundles {
            let groups = profileGroups(at: bundleURL.appendingPathComponent("embedded.mobileprovision"))
            ids += groups.filter { $0.lowercased().contains("myiptv") }
        }
        // Shortest first = the common group, so the app and the extension always agree.
        ids.sort { ($0.count, $0) < ($1.count, $1) }
        ids.append(defaultID)
        var seen = Set<String>()
        return ids.filter { seen.insert($0).inserted }
    }

    /// App Group names listed in a provisioning profile (a signed file with a plist inside).
    private static func profileGroups(at url: URL) -> [String] {
        guard let data = try? Data(contentsOf: url),
              let text = String(data: data, encoding: .isoLatin1),
              let start = text.range(of: "<?xml"),
              let end = text.range(of: "</plist>", range: start.lowerBound..<text.endIndex)
        else { return [] }
        let plistText = String(text[start.lowerBound..<end.upperBound])
        guard let plistData = plistText.data(using: .isoLatin1),
              let plist = try? PropertyListSerialization.propertyList(from: plistData, format: nil) as? [String: Any],
              let entitlements = plist["Entitlements"] as? [String: Any],
              let groups = entitlements["com.apple.security.application-groups"] as? [String]
        else { return [] }
        return groups.filter { !$0.contains("*") }
    }
}

/// What the Top Shelf shows, written by the app as JSON in the App Group folder.
struct TopShelfSnapshot: Codable, Equatable {
    struct Programme: Codable, Equatable {
        var title: String
        var detail: String
        var start: Date
        var end: Date
    }

    struct Person: Codable, Equatable {
        /// "Director", "Cast"… in the app's language.
        var role: String
        var names: [String]
    }

    struct Item: Codable, Equatable {
        var id: String
        var title: String
        /// File name in the `TopShelf` images folder.
        var image: String?
        /// myiptv://… link that plays the item.
        var link: String
        /// myiptv://… link that opens the movie or series page.
        var infoLink: String?
        /// Short text after the row title, e.g. "45 min left".
        var note: String?
        var summary: String?
        var genre: String?
        var year: Int?
        var seconds: Double?
        /// "4k", "hdr", "dv", "atmos"
        var badges: [String]?
        var people: [Person]?
        /// Channels: the next hours of the guide.
        var programmes: [Programme]?
    }

    // Texts in the app's language (the extension cannot know it).
    var continueTitle: String
    var channelsTitle: String
    var shortcutsTitle: String
    var liveTitle: String
    var moviesTitle: String
    var nowTitle: String?
    var localeID: String?

    var continueWatching: [Item] = []
    var channels: [Item] = []
    var updatedAt = Date()

    /// tvOS only allows writing in Library/Caches of the shared folder (elsewhere it fails).
    static var folderURL: URL? {
        SharedGroup.containerURL?
            .appendingPathComponent("Library/Caches/TopShelf", isDirectory: true)
    }

    /// Written by the extension each time tvOS runs it, read by the app (Settings → Reports).
    private static var heartbeatURL: URL? {
        folderURL?.appendingPathComponent("extension-last-run.txt")
    }

    static func markExtensionRun() {
        guard let folder = folderURL, let url = heartbeatURL else { return }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? Data("ok".utf8).write(to: url, options: .atomic)
    }

    /// When tvOS last ran the extension, nil if never (or no shared folder).
    static var extensionLastRun: Date? {
        guard let url = heartbeatURL,
              let values = try? FileManager.default.attributesOfItem(atPath: url.path) else { return nil }
        return values[.modificationDate] as? Date
    }

    static var fileURL: URL? {
        folderURL?.appendingPathComponent("topshelf.json")
    }

    static func load() -> TopShelfSnapshot? {
        guard let url = fileURL, let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(TopShelfSnapshot.self, from: data)
    }
}
