import SwiftUI

/// Row ids of the Movies/Series part of the side menu (values of the menu's shared focus state).
/// The main sections use "section-<name>".
enum BrowseMenuRow {
    static let options = "options"
    static let recent = "recent"
    static let favorites = "fav"
    static let hiddenToggle = "hidden"
    static let back = "opt-back"
    static let sectionPrefix = "section-"

    static func genre(_ name: String) -> String { "g-\(name)" }
    static func year(_ year: Int) -> String { "y-\(year)" }

    static func id(for filter: BrowseFilter) -> String {
        switch filter {
        case .recent: return recent
        case .favorites: return favorites
        case .genre(let name): return genre(name)
        case .year(let value): return year(value)
        }
    }

    /// The list a row shows, for the live preview (nil for rows that only change settings).
    static func filter(for id: String) -> BrowseFilter? {
        if id == recent { return .recent }
        if id == favorites { return .favorites }
        if id.hasPrefix("g-") { return .genre(String(id.dropFirst(2))) }
        if id.hasPrefix("y-"), let value = Int(id.dropFirst(2)) { return .year(value) }
        return nil
    }
}

/// Pinned and hidden genres, kept separately for movies and series (one genre name per line).
enum GenreChoices {
    static func pinnedKey(movies: Bool) -> String { movies ? "browse.pinned.movies" : "browse.pinned.series" }
    static func hiddenKey(movies: Bool) -> String { movies ? "browse.hidden.movies" : "browse.hidden.series" }

    static func names(_ stored: String) -> [String] {
        stored.split(separator: "\n").map(String.init)
    }

    /// Two spellings or languages of the same genre are the same choice.
    private static func isSame(_ a: String, _ b: String) -> Bool {
        GenreNames.canonical(a).lowercased() == GenreNames.canonical(b).lowercased()
    }

    /// The catalogue's genres named in `stored`, in the stored order, each one once.
    static func matching(_ stored: String, in genres: [String]) -> [String] {
        var seen = Set<String>()
        return names(stored)
            .compactMap { name in genres.first { isSame($0, name) } }
            .filter { seen.insert($0).inserted }
    }

    static func adding(_ genre: String, to stored: String) -> String {
        (names(removing(genre, from: stored)) + [genre]).joined(separator: "\n")
    }

    static func removing(_ genre: String, from stored: String) -> String {
        names(stored).filter { !isSame($0, genre) }.joined(separator: "\n")
    }
}

/// Symbol shown beside a genre, picked from words in its English or French name.
enum GenreIcon {
    private static let table: [(words: [String], symbol: String)] = [
        (["science", "sci-fi"], "sparkles"),
        (["action"], "flame"),
        (["adventure", "aventure"], "map"),
        (["animation", "anime"], "paintbrush"),
        (["comed"], "face.smiling"),
        (["crime", "policier"], "lock.shield"),
        (["documenta"], "video"),
        (["family", "famil"], "person.3"),
        (["fantas"], "wand.and.stars"),
        (["histor", "histoire"], "building.columns"),
        (["horror", "horreur", "epouvante"], "moon.stars"),
        (["music", "musique"], "music.note"),
        (["myster"], "questionmark.circle"),
        (["roman"], "heart"),
        (["thriller", "suspense"], "bolt"),
        (["western"], "sun.max"),
        (["war", "guerre"], "shield"),
        (["kids", "enfant", "jeunesse"], "star"),
        (["reality", "realite"], "person.2"),
        (["news", "actualit"], "newspaper"),
        (["talk"], "bubble.left.and.bubble.right"),
        (["sport"], "sportscourt"),
        (["tv movie", "telefilm"], "tv"),
        (["drama", "drame"], "theatermasks"),
    ]

    static func symbol(for genre: String) -> String {
        let name = BrowseEngine.fold(genre)
        return table.first { entry in entry.words.contains { name.contains($0) } }?.symbol ?? "film"
    }
}

/// Movies and Series column of the side menu: the genres (or years), or the "Sort and filter" page.
struct BrowseMenuPanel: View {
    let isMovies: Bool
    let genres: [String]
    let years: [Int]
    let filter: BrowseFilter
    let favoriteCount: Int
    let activeFilterCount: Int
    let progressText: String?
    let isLoading: Bool
    let genreCount: (String) -> Int
    let yearCount: (Int) -> Int

    @Binding var showsOptions: Bool
    @Binding var hiddenExpanded: Bool
    @Binding var searchText: String
    let focus: FocusState<String?>.Binding

    let onSelect: (BrowseFilter) -> Void
    /// Puts focus on a row once it is on screen (used whenever the list changes under the remote).
    let moveFocus: (String) -> Void
    let onMessage: (String) -> Void

    @AppStorage("browse.grouping") private var groupingRaw = BrowseGrouping.genre.rawValue
    @AppStorage("browse.sort") private var sortRaw = BrowseSort.recent.rawValue
    @AppStorage("browse.hideWatched") private var hideWatched = false
    @AppStorage("browse.hideNotInterested") private var hideNotInterested = true
    @AppStorage("browse.minCritic") private var minCritic = 0
    @AppStorage("browse.livePreview") private var livePreview = true
    @AppStorage private var pinnedRaw: String
    @AppStorage private var hiddenRaw: String

    init(isMovies: Bool, genres: [String], years: [Int], filter: BrowseFilter,
         favoriteCount: Int, activeFilterCount: Int, progressText: String?, isLoading: Bool,
         genreCount: @escaping (String) -> Int, yearCount: @escaping (Int) -> Int,
         showsOptions: Binding<Bool>, hiddenExpanded: Binding<Bool>, searchText: Binding<String>,
         focus: FocusState<String?>.Binding,
         onSelect: @escaping (BrowseFilter) -> Void,
         moveFocus: @escaping (String) -> Void,
         onMessage: @escaping (String) -> Void) {
        self.isMovies = isMovies
        self.genres = genres
        self.years = years
        self.filter = filter
        self.favoriteCount = favoriteCount
        self.activeFilterCount = activeFilterCount
        self.progressText = progressText
        self.isLoading = isLoading
        self.genreCount = genreCount
        self.yearCount = yearCount
        _showsOptions = showsOptions
        _hiddenExpanded = hiddenExpanded
        _searchText = searchText
        self.focus = focus
        self.onSelect = onSelect
        self.moveFocus = moveFocus
        self.onMessage = onMessage
        _pinnedRaw = AppStorage(wrappedValue: "", GenreChoices.pinnedKey(movies: isMovies))
        _hiddenRaw = AppStorage(wrappedValue: "", GenreChoices.hiddenKey(movies: isMovies))
    }

    private var grouping: BrowseGrouping { BrowseGrouping(rawValue: groupingRaw) ?? .genre }

    /// Series have no critic scores: that sort falls back to "recently added" there.
    private var sort: BrowseSort {
        let stored = BrowseSort(rawValue: sortRaw) ?? .recent
        return !isMovies && stored == .critic ? .recent : stored
    }

    private var hiddenGenres: [String] { GenreChoices.matching(hiddenRaw, in: genres) }

    private var pinnedGenres: [String] {
        let hidden = Set(hiddenGenres)
        return GenreChoices.matching(pinnedRaw, in: genres).filter { !hidden.contains($0) }
    }

    private var otherGenres: [String] {
        let taken = Set(hiddenGenres).union(pinnedGenres)
        return genres.filter { !taken.contains($0) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(showsOptions ? tr("Sort and filter", "Trier et filtrer")
                              : (isMovies ? tr("Movies", "Films") : tr("Series", "Séries")))
                .font(.system(size: 30, weight: .bold))
                .foregroundStyle(.white)
                .lineLimit(1)
                .padding(.horizontal, 30)
                .padding(.top, 52)
                .padding(.bottom, 10)

            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 4) {
                        if showsOptions {
                            optionRows
                        } else {
                            listRows
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.top, 8)
                    .padding(.bottom, 40)
                }
                .onAppear {
                    // Reopens on the genre being shown, even far down the list.
                    if !showsOptions { proxy.scrollTo(BrowseMenuRow.id(for: filter), anchor: .center) }
                }
            }

            if !showsOptions && grouping.primaryIsGenre && !genres.isEmpty {
                Text(tr("Hold OK on a genre to pin or hide it", "Maintenez OK sur un genre pour l’épingler ou le masquer"))
                    .font(.system(size: 17))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .padding(.horizontal, 30)
                    .padding(.top, 10)
                    .padding(.bottom, 30)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    // MARK: Genres and years

    @ViewBuilder
    private var listRows: some View {
        row(BrowseMenuRow.options, icon: "slider.horizontal.3", title: tr("Sort and filter", "Trier et filtrer"),
            value: activeFilterCount > 0 ? tr("\(activeFilterCount) on", "\(activeFilterCount) actif\(activeFilterCount > 1 ? "s" : "")") : nil) {
            showsOptions = true
            // The top row, where tvOS puts focus by itself: any other row would make it jump twice.
            moveFocus(BrowseMenuRow.back)
        }
        .padding(.bottom, 10)

        if grouping.primaryIsGenre {
            row(BrowseMenuRow.recent, icon: "clock", title: tr("Recently Added", "Ajouts récents"),
                isSelected: filter == .recent) { onSelect(.recent) }
        }
        row(BrowseMenuRow.favorites, icon: "heart.fill", title: tr("Favorites", "Favoris"),
            value: favoriteCount > 0 ? favoriteCount.formatted() : nil,
            isSelected: filter == .favorites) { onSelect(.favorites) }

        if isLoading {
            ProgressView().padding(20)
        }

        if grouping.primaryIsGenre {
            if !pinnedGenres.isEmpty {
                header(tr("Pinned", "Épinglés"))
                ForEach(pinnedGenres, id: \.self) { genreRow($0, isPinned: true) }
            }
            header(tr("Genres", "Genres"))
            progressLine
            ForEach(otherGenres, id: \.self) { genreRow($0, isPinned: false) }
            if !hiddenGenres.isEmpty { hiddenRows }
        } else {
            header(tr("Years", "Années"))
            progressLine
            ForEach(years, id: \.self) { year in
                row(BrowseMenuRow.year(year), icon: nil, title: String(year),
                    value: yearCount(year).formatted(),
                    isSelected: filter == .year(year)) { onSelect(.year(year)) }
            }
        }
    }

    @ViewBuilder
    private var progressLine: some View {
        if let progressText {
            Text(progressText)
                .font(.system(size: 17))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 16)
                .padding(.bottom, 8)
        }
    }

    private func genreRow(_ genre: String, isPinned: Bool) -> some View {
        row(BrowseMenuRow.genre(genre), icon: isPinned ? "pin.fill" : GenreIcon.symbol(for: genre),
            title: GenreNames.display(genre),
            value: genreCount(genre).formatted(),
            isSelected: filter == .genre(genre)) { onSelect(.genre(genre)) }
            .contextMenu {
                Button {
                    setPinned(genre, !isPinned)
                } label: {
                    Label(isPinned ? tr("Unpin", "Désépingler") : tr("Pin to top", "Épingler en haut"),
                          systemImage: isPinned ? "pin.slash" : "pin")
                }
                Button {
                    hide(genre)
                } label: {
                    Label(tr("Hide this genre", "Masquer ce genre"), systemImage: "eye.slash")
                }
                Button(tr("Cancel", "Annuler"), role: .cancel) {}
            }
    }

    @ViewBuilder
    private var hiddenRows: some View {
        Rectangle()
            .fill(Color.white.opacity(0.15))
            .frame(height: 1)
            .padding(.vertical, 12)
        row(BrowseMenuRow.hiddenToggle, icon: hiddenExpanded ? "chevron.down" : "chevron.right",
            title: tr("Hidden genres", "Genres masqués"), value: "\(hiddenGenres.count)") {
            hiddenExpanded.toggle()
        }
        if hiddenExpanded {
            ForEach(hiddenGenres, id: \.self) { genre in
                // OK brings the genre back.
                row("h-\(genre)", icon: "eye.slash", title: GenreNames.display(genre),
                    value: tr("Show", "Afficher"), isDimmed: true) { unhide(genre) }
            }
        }
    }

    // MARK: Pin and hide

    /// Lets the "hold OK" menu close before the row it belongs to moves or goes away.
    private func afterMenuCloses(_ change: @escaping () -> Void) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: change)
    }

    private func setPinned(_ genre: String, _ pinned: Bool) {
        afterMenuCloses {
            pinnedRaw = pinned ? GenreChoices.adding(genre, to: pinnedRaw)
                               : GenreChoices.removing(genre, from: pinnedRaw)
            moveFocus(BrowseMenuRow.genre(genre))
        }
    }

    private func hide(_ genre: String) {
        afterMenuCloses {
            // Focus goes to the row that takes its place.
            let list = pinnedGenres + otherGenres
            let place = list.firstIndex(of: genre) ?? 0
            let next = place + 1 < list.count ? list[place + 1] : (place > 0 ? list[place - 1] : nil)
            hiddenRaw = GenreChoices.adding(genre, to: hiddenRaw)
            pinnedRaw = GenreChoices.removing(genre, from: pinnedRaw)
            if filter == .genre(genre) { onSelect(.recent) }
            moveFocus(next.map { BrowseMenuRow.genre($0) } ?? BrowseMenuRow.recent)
            let name = GenreNames.display(genre)
            onMessage(tr("\(name) hidden. Find it at the bottom of the list.",
                         "\(name) masqué. Retrouvez-le au bas de la liste."))
        }
    }

    private func unhide(_ genre: String) {
        let isLast = hiddenGenres.count <= 1
        hiddenRaw = GenreChoices.removing(genre, from: hiddenRaw)
        if isLast { hiddenExpanded = false }
        moveFocus(isLast ? BrowseMenuRow.genre(genre) : BrowseMenuRow.hiddenToggle)
        let name = GenreNames.display(genre)
        onMessage(tr("\(name) is back in the list.", "\(name) est de retour dans la liste."))
    }

    // MARK: Sort and filter

    private var sortChoices: [BrowseSort] {
        isMovies ? BrowseSort.allCases : BrowseSort.allCases.filter { $0 != .critic }
    }

    @ViewBuilder
    private var optionRows: some View {
        row(BrowseMenuRow.back, icon: "chevron.left", title: tr("Back to the list", "Retour à la liste")) {
            showsOptions = false
            moveFocus(BrowseMenuRow.options)
        }

        sortRows
        filterRows
        browseByRows
        menuRows
    }

    @ViewBuilder
    private var sortRows: some View {
        header(tr("Sort by", "Trier par"))
        ForEach(sortChoices) { choice in
            row("sort-\(choice.rawValue)", icon: sort == choice ? "checkmark" : nil, title: choice.title,
                isSelected: sort == choice) { sortRaw = choice.rawValue }
        }
    }

    @ViewBuilder
    private var filterRows: some View {
        header(tr("Filter", "Filtrer"))
        SidebarSearchField(text: $searchText, focus: focus, id: "search",
                           prompt: tr("Filter by title", "Filtrer par titre"))
        if isMovies {
            row("hideWatched", icon: "eye", title: tr("Hide watched", "Masquer les films vus"),
                value: onOff(hideWatched)) { hideWatched.toggle() }
            row("hideNotInterested", icon: "hand.thumbsdown", title: tr("Not interested", "Pas intéressé"),
                value: hideNotInterested ? tr("Hidden", "Masqués") : tr("Shown", "Affichés")) {
                hideNotInterested.toggle()
            }
            row("critic", icon: "star", title: tr("Critic score", "Critiques"),
                value: minCritic == 0 ? tr("Any", "Toutes") : tr("\(minCritic)%+", "\(minCritic) % +")) {
                minCritic = Self.nextMinCritic(after: minCritic)
            }
        }
        row("reset", icon: "arrow.counterclockwise", title: tr("Reset", "Réinitialiser")) {
            sortRaw = BrowseSort.recent.rawValue
            searchText = ""
            // These three only exist for movies.
            if isMovies {
                hideWatched = false
                hideNotInterested = true
                minCritic = 0
            }
        }
    }

    @ViewBuilder
    private var browseByRows: some View {
        header(tr("Browse by", "Parcourir par"))
        ForEach(BrowseGrouping.allCases) { choice in
            row("group-\(choice.rawValue)", icon: grouping == choice ? "checkmark" : nil, title: choice.title,
                isSelected: grouping == choice) { groupingRaw = choice.rawValue }
        }
    }

    @ViewBuilder
    private var menuRows: some View {
        header(tr("Menu", "Menu"))
        row("livePreview", icon: "play.rectangle", title: tr("Live preview", "Aperçu direct"),
            value: onOff(livePreview)) { livePreview.toggle() }
        if grouping.primaryIsGenre && !hiddenGenres.isEmpty {
            row("opt-hidden", icon: "eye.slash", title: tr("Hidden genres", "Genres masqués"),
                value: "\(hiddenGenres.count)") {
                hiddenExpanded = true
                showsOptions = false
                moveFocus(BrowseMenuRow.hiddenToggle)
            }
        }
    }

    private func onOff(_ value: Bool) -> String {
        value ? tr("On", "Oui") : tr("Off", "Non")
    }

    private static func nextMinCritic(after value: Int) -> Int {
        switch value {
        case 0: return 50
        case 50..<90: return value + 10
        default: return 0
        }
    }

    // MARK: Pieces

    private func header(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 20, weight: .semibold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 16)
            .padding(.top, 20)
            .padding(.bottom, 4)
    }

    private func row(_ id: String, icon: String?, title: String, value: String? = nil,
                     isSelected: Bool = false, isDimmed: Bool = false,
                     action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Group {
                    if let icon { Image(systemName: icon) } else { Color.clear }
                }
                .frame(width: 26, height: 26)
                Text(title)
                Spacer(minLength: 6)
                if let value {
                    Text(value)
                        .font(.system(size: 18))
                        .opacity(0.65)
                        .fixedSize()
                }
            }
            .opacity(isDimmed && focus.wrappedValue != id ? 0.55 : 1)
        }
        .buttonStyle(SidebarButtonStyle(isSelected: isSelected, compact: true))
        .focused(focus, equals: id)
        .id(id)
    }
}
