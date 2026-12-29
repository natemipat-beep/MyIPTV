import Foundation
import Observation

/// Downloads the provider's channels, movies and series again: when the app starts, when the user comes
/// back and the lists are too old, or on request (Settings → Content). Remembers when, and what was added.
@MainActor
@Observable
final class ContentUpdater {
    static let shared = ContentUpdater()

    static let hoursKey = "content.autoHours"
    static let defaultHours = 12
    /// 0 = only when the app starts.
    static let hourChoices = [6, 12, 24, 0]

    enum Step { case movies, series, channels }

    /// What an update brought.
    private struct News: Codable {
        var date: Date
        var movies = 0
        var series = 0
        var channels = 0

        var isEmpty: Bool { movies + series + channels == 0 }
    }

    private struct Record: Codable {
        var lastSuccess: Date?
        var lastFailure: Date?
        /// False for the very first update: there was nothing to compare with.
        var compared = false
        /// The last update that brought something.
        var news: News?
    }

    /// The list being downloaded; nil when no update is running.
    private(set) var step: Step?
    private var record = Record()

    @ObservationIgnored private var lastAttempt = Date.distantPast
    @ObservationIgnored private var startupDone = false
    /// Bumped when the account changes, so an update still running does not write its result.
    @ObservationIgnored private var epoch = 0
    @ObservationIgnored private var lastPlayerTick = Date.distantPast

    private static let recordKey = "content.updates"
    /// Lists downloaded less than this long ago (by a page that just opened) are not downloaded twice.
    private static let reuseAge: TimeInterval = 300
    private static let retryAfterFailure: TimeInterval = 1800

    private init() {
        if let data = UserDefaults.standard.data(forKey: Self.recordKey),
           let saved = try? JSONDecoder().decode(Record.self, from: data) {
            record = saved
        }
    }

    var isRunning: Bool { step != nil }

    /// Called every second by the full-screen players: nothing is updated while they are open.
    func playerIsOpen() { lastPlayerTick = Date() }

    private var isPlaying: Bool { Date().timeIntervalSince(lastPlayerTick) < 5 }

    // MARK: When to update

    /// Once per launch (the lists are always downloaded again then).
    func startup(model: AppModel, catalog: CatalogStore, lineup: LineupStore) async {
        guard !startupDone else { return }
        startupDone = true
        await update(model: model, catalog: catalog, lineup: lineup)
    }

    /// Updates if the lists are older than the chosen interval.
    func updateIfDue(model: AppModel, catalog: CatalogStore, lineup: LineupStore) async {
        let hours = (UserDefaults.standard.object(forKey: Self.hoursKey) as? Int) ?? Self.defaultHours
        guard startupDone, hours > 0, !isPlaying else { return }
        let age = Date().timeIntervalSince(record.lastSuccess ?? .distantPast)
        guard age > Double(hours) * 3600,
              Date().timeIntervalSince(lastAttempt) > Self.retryAfterFailure else { return }
        await update(model: model, catalog: catalog, lineup: lineup)
    }

    /// Another account: its lists are downloaded from scratch.
    func reset() {
        epoch += 1
        step = nil
        startupDone = false
        lastAttempt = .distantPast
        record = Record()
        UserDefaults.standard.removeObject(forKey: Self.recordKey)
    }

    // MARK: Updating

    /// - Parameter manual: asked by the user: downloads everything, even lists that are a few minutes old.
    func update(model: AppModel, catalog: CatalogStore, lineup: LineupStore, manual: Bool = false) async {
        guard !isRunning, let client = model.client else { return }
        let run = epoch
        let start = Date()
        lastAttempt = start
        // The first update of an account never reuses a list (it could be the other account's).
        let isFirst = record.lastSuccess == nil
        let oldest = manual || isFirst ? start : start.addingTimeInterval(-Self.reuseAge)
        var news = News(date: start)

        step = .movies
        await Self.wait { catalog.isLoadingMovies }
        if (catalog.moviesFetchedAt ?? .distantPast) < oldest {
            await catalog.loadMovies(client: client, force: true)
        }
        guard run == epoch else { return }
        let moviesOK = (catalog.moviesFetchedAt ?? .distantPast) >= oldest
        if moviesOK { news.movies = catalog.moviesAdded }

        step = .series
        await Self.wait { catalog.isLoadingSeries }
        if (catalog.seriesFetchedAt ?? .distantPast) < oldest {
            await catalog.loadSeries(client: client, force: true)
        }
        guard run == epoch else { return }
        let seriesOK = (catalog.seriesFetchedAt ?? .distantPast) >= oldest
        if seriesOK { news.series = catalog.seriesAdded }

        step = .channels
        await Self.wait { lineup.isLoading }
        if (lineup.fetchedAt ?? .distantPast) < oldest {
            await lineup.load(client: client, hiddenCategoryIDs: model.hiddenLiveCategoryIDs, force: true)
        }
        guard run == epoch else { return }
        let channelsOK = (lineup.fetchedAt ?? .distantPast) >= oldest
        if channelsOK { news.channels = lineup.addedCount }

        step = nil
        news.date = Date()
        if !isFirst, !news.isEmpty { record.news = news }
        if moviesOK && seriesOK && channelsOK {
            record.lastSuccess = news.date
            record.compared = !isFirst
        } else {
            record.lastFailure = news.date
            model.log("Content update failed (movies \(moviesOK), series \(seriesOK), channels \(channelsOK))")
        }
        if let data = try? JSONEncoder().encode(record) {
            UserDefaults.standard.set(data, forKey: Self.recordKey)
        }
    }

    /// Waits for a download started by a page (two minutes at most).
    private static func wait(while isBusy: () -> Bool) async {
        for _ in 0..<400 where isBusy() {
            try? await Task.sleep(for: .milliseconds(300))
        }
    }

    // MARK: Texts

    var statusText: String {
        switch step {
        case .movies: return tr("Updating movies…", "Mise à jour des films…")
        case .series: return tr("Updating series…", "Mise à jour des séries…")
        case .channels: return tr("Updating channels…", "Mise à jour des chaînes…")
        case nil: break
        }
        var lines: [String] = []
        if let failure = record.lastFailure, failure > (record.lastSuccess ?? .distantPast) {
            lines.append(tr("Last try failed: \(Self.text(failure)). Your lists were kept.",
                            "Échec du dernier essai : \(Self.text(failure)). Vos listes ont été conservées."))
        }
        guard let success = record.lastSuccess else {
            if lines.isEmpty { lines.append(tr("Not updated yet.", "Pas encore mis à jour.")) }
            return lines.joined(separator: "\n")
        }
        var line = tr("Last update: \(Self.text(success))", "Dernière mise à jour : \(Self.text(success))")
        if let news = record.news, news.date == success {
            line += " · " + Self.summary(news)
        } else if record.compared {
            line += " · " + tr("Nothing new", "Rien de nouveau")
        }
        lines.append(line)
        if let news = record.news, news.date != success {
            lines.append(tr("Last additions: \(Self.text(news.date)) · \(Self.summary(news))",
                            "Derniers ajouts : \(Self.text(news.date)) · \(Self.summary(news))"))
        }
        return lines.joined(separator: "\n")
    }

    static func label(hours: Int) -> String {
        switch hours {
        case 0: return tr("Only at startup", "Au démarrage seulement")
        case 24: return tr("Every day", "Chaque jour")
        default: return tr("Every \(hours) hours", "Toutes les \(hours) heures")
        }
    }

    /// "12 new movies, 3 new series, 5 new channels"
    private static func summary(_ news: News) -> String {
        var parts: [String] = []
        if news.movies > 0 {
            parts.append(news.movies == 1 ? tr("1 new movie", "1 nouveau film")
                                          : tr("\(news.movies) new movies", "\(news.movies) nouveaux films"))
        }
        if news.series > 0 {
            parts.append(news.series == 1 ? tr("1 new series", "1 nouvelle série")
                                          : tr("\(news.series) new series", "\(news.series) nouvelles séries"))
        }
        if news.channels > 0 {
            parts.append(news.channels == 1 ? tr("1 new channel", "1 nouvelle chaîne")
                                            : tr("\(news.channels) new channels", "\(news.channels) nouvelles chaînes"))
        }
        return parts.joined(separator: ", ")
    }

    /// "Today at 8:14 PM"
    private static func text(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = L10n.current.locale
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        formatter.doesRelativeDateFormatting = true
        return formatter.string(from: date)
    }
}
