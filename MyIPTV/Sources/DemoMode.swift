import Foundation
import SwiftUI

/// Demo mode for the automatic UI tests (launch argument `-UITestDemo`).
/// Everything below is fake and offline: no account, no network, no Keychain, no saved settings.
/// A normal launch never has this argument, so none of this runs on a real Apple TV.
enum DemoMode {
    static let isOn: Bool = ProcessInfo.processInfo.arguments.contains("-UITestDemo")

    /// Fake login (never saved anywhere). The host never resolves: no request is ever sent.
    static let credentials = XtreamCredentials(server: "http://demo.invalid:8080", username: "demo", password: "demo")

    /// Forgets every saved preference so each test launch starts from a clean app.
    /// Called once at launch, before any store reads its settings.
    static func resetSavedState() {
        guard isOn, let id = Bundle.main.bundleIdentifier else { return }
        UserDefaults.standard.removePersistentDomain(forName: id)
        UserDefaults.standard.synchronize()
    }
}

/// Fake provider data.
enum DemoData {
    static let liveCategories: [LiveCategory] = [
        LiveCategory(id: "1", name: "Demo News"),
        LiveCategory(id: "2", name: "Demo Sports"),
    ]

    static let channels: [Channel] = (1...12).map { i in
        Channel(id: 1000 + i,
                name: "Demo \(i)",
                iconURL: nil,
                categoryID: i <= 6 ? "1" : "2",
                number: i,
                tvArchive: i % 2 == 0)
    }

    /// The current 30-minute programme plus the next 10.
    static func epg(streamID: Int, now: Date = Date()) -> [EPGEntry] {
        let slot: TimeInterval = 30 * 60
        let first = (now.timeIntervalSince1970 / slot).rounded(.down) * slot
        return (0...10).map { i in
            let start = Date(timeIntervalSince1970: first + Double(i) * slot)
            return EPGEntry(title: "Demo \(streamID % 1000) Show \(i + 1)",
                            detail: "Fake programme number \(i + 1) of the demo guide.",
                            start: start,
                            end: start.addingTimeInterval(slot))
        }
    }

    private static let movieGenres = ["Action", "Comedy", "Drama", "Sci-Fi", "Thriller"]

    static let movies: [VODItem] = (1...30).map { i in
        var item = VODItem(id: 2000 + i,
                           name: "Demo Movie \(i)",
                           posterURL: nil,
                           fileExtension: "mp4",
                           categoryID: "10")
        item.genres = [movieGenres[i % movieGenres.count]]
        item.year = 2000 + (i % 25)
        item.added = 1_700_000_000 + i * 1000
        return item
    }

    private static let seriesGenres = ["Drama", "Comedy", "Crime"]

    static let series: [SeriesItem] = (1...10).map { i in
        var item = SeriesItem(id: 3000 + i,
                              name: "Demo Series \(i)",
                              coverURL: nil,
                              plot: "Fake plot of demo series \(i).",
                              categoryID: "20")
        item.genres = [seriesGenres[i % seriesGenres.count]]
        item.year = 2005 + (i % 18)
        item.added = 1_700_000_000 + i * 1000
        return item
    }

    static func movieInfo(for movie: VODItem) -> MovieInfo {
        var info = MovieInfo()
        info.plot = "Fake plot of \(movie.name). Nothing here comes from a provider."
        info.genre = movie.genres.joined(separator: ", ")
        info.releaseYear = movie.year.map { "\($0)-01-01" }
        info.durationText = "01:45:00"
        info.country = "Demo"
        info.director = "Demo Director"
        info.cast = "Demo Actor, Other Actor"
        return info
    }

    static func seriesDetail(seriesID: Int) -> SeriesDetail {
        var bySeason: [Int: [Episode]] = [:]
        for season in 1...2 {
            bySeason[season] = (1...3).map { n in
                Episode(id: "\(seriesID)0\(season)0\(n)",
                        season: season,
                        number: n,
                        title: "Demo Episode \(n)",
                        fileExtension: "mp4",
                        imageURL: nil,
                        plot: "Fake episode.",
                        duration: "00:45:00")
            }
        }
        return SeriesDetail(plot: "Fake plot of demo series.", coverURL: nil, episodesBySeason: bySeason)
    }
}

/// Invisible marker the UI tests can look for (only exists in demo mode, so the real app is unchanged).
struct UITestMarker: View {
    let id: String

    var body: some View {
        if DemoMode.isOn {
            Color.clear
                .frame(width: 2, height: 2)
                .allowsHitTesting(false)
                .accessibilityElement()
                .accessibilityIdentifier(id)
        }
    }
}
