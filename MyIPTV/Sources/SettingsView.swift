import SwiftUI

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @Environment(CatalogStore.self) private var catalog
    @Environment(LineupStore.self) private var lineup
    @AppStorage("ui.showButtonLabels") private var showButtonLabels = false
    @State private var liveLayoutReset = false
    @AppStorage(ContentUpdater.hoursKey) private var updateHours = ContentUpdater.defaultHours
    @AppStorage("live.upcomingDuration") private var upcomingDuration = true
    @AppStorage(PlayerWidgetStore.customTextKey) private var onScreenText = ""
    @AppStorage(AdSettings.enabledKey) private var adAutoLower = false
    @AppStorage(AdSettings.percentKey) private var adLowerPercent = 30
    @AppStorage("ui.autoplayTrailers") private var autoplayTrailers = true
    @AppStorage("ui.trailerSound") private var trailerSound = false
    @AppStorage(PosterLayout.storageKey) private var postersPerRow = PosterLayout.defaultCount
    @AppStorage("ui.posterScores") private var posterScores = true
    @AppStorage(L10n.storageKey) private var language = AppLanguage.english.rawValue
    @State private var tmdbKey = TMDBService.apiKey
    @State private var showCategoryChooser = false
    @State private var claudeKey = ClaudeSearch.apiKey
    @State private var confirmLogout = false
    @State private var githubKey = ErrorReporter.token
    @AppStorage(ErrorReporter.autoSendKey) private var autoSendReports = true
    @State private var reportSending = false
    @State private var reportStatus = ""
    @State private var topShelfStatus = ""

    /// Progress of critic scores (shown under the TMDb key).
    private var scoreStatus: String {
        let reviews = ReviewStore.shared
        _ = reviews.version
        var text = tr("Critic scores: \(reviews.scoredMovieCount) movies scored, \(reviews.linkedMovieCount) matched.",
                      "Notes des critiques : \(reviews.scoredMovieCount) films notés, \(reviews.linkedMovieCount) identifiés.")
        if catalog.tmdbLookupTotal > 0 && catalog.tmdbLookupDone < catalog.tmdbLookupTotal {
            text += tr(" Matching with TMDb: \(catalog.tmdbLookupDone) of \(catalog.tmdbLookupTotal).",
                       " Recherche sur TMDb : \(catalog.tmdbLookupDone) sur \(catalog.tmdbLookupTotal).")
        }
        for note in [catalog.statusNote, catalog.lookupNote] where !note.isEmpty {
            text += "\n" + note
        }
        return text
    }

    var body: some View {
        ZStack {
            AppBackground()

            ScrollView {
                VStack(alignment: .leading, spacing: 50) {
                    generalGroup
                    contentGroup
                    liveGroup
                    moviesGroup
                    servicesGroup
                    reportsGroup
                    accountGroup
                }
                .padding(.horizontal, 80)
                .padding(.vertical, 40)
            }
        }
        .onAppear { topShelfStatus = TopShelfPublisher.statusText }
        .task {
            // So the "My channels" count is right even before Live TV was opened.
            if let client = model.client {
                await lineup.load(client: client, hiddenCategoryIDs: model.hiddenLiveCategoryIDs)
            }
        }
        .fullScreenCover(isPresented: $showCategoryChooser) {
            LiveCategorySettingsView()
                .environment(model)
                .environment(lineup)
        }
        .confirmationDialog(tr("Log out of this account? Favorites are kept.", "Se déconnecter de ce compte ? Les favoris sont conservés."),
                            isPresented: $confirmLogout) {
            Button(tr("Log out", "Se déconnecter"), role: .destructive) { model.logout() }
            Button(tr("Cancel", "Annuler"), role: .cancel) {}
        }
    }

    // MARK: Groups

    private var generalGroup: some View {
        SettingsGroup(title: tr("General", "Général")) {
            SettingsRow(icon: "globe",
                        title: tr("Language", "Langue"),
                        detail: tr("Changes the language of the menus and of movie summaries (summaries need a TMDb key).",
                                   "Change la langue des menus et des résumés de films (clé TMDb requise pour les résumés)."),
                        value: (AppLanguage(rawValue: language) ?? .english).displayName) {
                language = (language == AppLanguage.french.rawValue ? AppLanguage.english : AppLanguage.french).rawValue
            }
        }
    }

    private var contentGroup: some View {
        let updater = ContentUpdater.shared
        return SettingsGroup(title: tr("Content", "Contenu")) {
            SettingsRow(icon: "clock.arrow.circlepath",
                        title: tr("Automatic update", "Mise à jour automatique"),
                        detail: tr("Gets new channels, movies and series when you come back to the app. Never during full-screen playback.",
                                   "Récupère les nouveautés (chaînes, films, séries) quand vous revenez dans l’app. Jamais pendant la lecture en plein écran."),
                        value: ContentUpdater.label(hours: updateHours)) {
                let choices = ContentUpdater.hourChoices
                let index = choices.firstIndex(of: updateHours) ?? 0
                updateHours = choices[(index + 1) % choices.count]
            }
            SettingsRow(icon: "arrow.clockwise",
                        title: tr("Update now", "Mettre à jour maintenant"),
                        detail: updater.statusText,
                        value: updater.isRunning ? tr("Updating…", "En cours…") : nil) {
                Task { await updater.update(model: model, catalog: catalog, lineup: lineup, manual: true) }
            }
        }
    }

    private var liveGroup: some View {
        SettingsGroup(title: tr("Live TV", "Télé en direct")) {
            SettingsRow(icon: "list.bullet",
                        title: tr("My channels", "Mes chaînes"),
                        detail: tr("Chooses the categories and channels in your Live TV list.",
                                   "Choisit les catégories et les chaînes de votre liste Télé en direct."),
                        value: "\(lineup.lineup.count)",
                        opensScreen: true) {
                showCategoryChooser = true
            }
            SettingsRow(icon: "hourglass",
                        title: tr("Durations in Upcoming", "Durées dans À venir"),
                        detail: tr("Shows how long each upcoming program lasts. Off leaves more room for titles.",
                                   "Affiche la durée de chaque émission à venir. Désactivé, les titres ont plus de place."),
                        value: onOff(upcomingDuration)) {
                upcomingDuration.toggle()
            }
            SettingsKeyRow(icon: "character.textbox",
                           title: tr("Your own on-screen text", "Votre texte à l’écran"),
                           detail: tr("Can be shown over the full-screen video. Turn it on in the player: ⚙ → On-screen info.",
                                      "Peut s’afficher sur la vidéo plein écran. À activer dans le lecteur : ⚙ → Infos à l’écran."),
                           text: $onScreenText, isSecret: false) {}
            SettingsRow(icon: adAutoLower ? "speaker.wave.1" : "speaker.wave.2",
                        title: tr("Lower volume during ads", "Baisser le son pendant les pubs"),
                        detail: tr("Works on channels that hide their logo during ads. Learns each logo in about a minute.",
                                   "Fonctionne sur les chaînes qui masquent leur logo pendant les pubs. Apprend chaque logo en environ une minute."),
                        value: onOff(adAutoLower)) {
                adAutoLower.toggle()
            }
            SettingsRow(icon: "speaker.minus",
                        title: tr("Volume reduction", "Réduction du son"),
                        detail: tr("Sets how much quieter ads are. −100% mutes them.",
                                   "Règle la baisse du son pendant les pubs. −100 % le coupe."),
                        value: tr("−\(adLowerPercent)%", "−\(adLowerPercent) %")) {
                nextAdPercent()
            }
            SettingsRow(icon: "play.rectangle",
                        title: tr("Video player", "Lecteur vidéo"),
                        detail: model.playerEngine == .vlc
                            ? tr("Plays your provider's original streams. The most stable choice.",
                                 "Lit les flux d’origine de votre fournisseur. Le choix le plus stable.")
                            : tr("Plays HLS streams. Some providers cut these every minute.",
                                 "Lit les flux HLS. Certains fournisseurs les coupent chaque minute."),
                        value: model.playerEngine.title) {
                model.setPlayerEngine(model.playerEngine == .vlc ? .apple : .vlc)
            }
            SettingsRow(icon: "arrow.counterclockwise",
                        title: tr("Reset layout", "Réinitialiser la disposition"),
                        detail: tr("Restores the original Live TV layout. To edit it, press Play/Pause on the Live TV screen.",
                                   "Rétablit la disposition d’origine de Télé en direct. Pour la modifier, appuyez sur Lecture/Pause sur cet écran."),
                        value: liveLayoutReset ? tr("Done", "Terminé") : nil) {
                LiveLayoutStore.clearAll()
                liveLayoutReset = true
            }
        }
    }

    private var moviesGroup: some View {
        SettingsGroup(title: tr("Movies and series", "Films et séries")) {
            SettingsRow(icon: "square.grid.3x2",
                        title: tr("Posters per row", "Affiches par rangée"),
                        detail: tr("Sets the size of the poster grid: 4, 5 or 6 per row.",
                                   "Règle la taille de la grille d’affiches : 4, 5 ou 6 par rangée."),
                        value: "\(postersPerRow)") {
                postersPerRow = postersPerRow >= 6 ? 4 : max(postersPerRow + 1, 4)
            }
            SettingsRow(icon: "star",
                        title: tr("Scores on posters", "Notes sur les affiches"),
                        detail: tr("Shows the critic score (★ 0–10) on movie posters.",
                                   "Affiche la note des critiques (★ 0–10) sur les affiches de films."),
                        value: onOff(posterScores)) {
                posterScores.toggle()
            }
            SettingsRow(icon: "textformat",
                        title: tr("Button labels", "Texte des boutons"),
                        detail: tr("Shows text next to the button icons on movie pages.",
                                   "Affiche du texte à côté des icônes des boutons sur les pages de films."),
                        value: onOff(showButtonLabels)) {
                showButtonLabels.toggle()
            }
            SettingsRow(icon: "film",
                        title: tr("Autoplay trailers", "Lecture auto des bandes-annonces"),
                        detail: tr("Plays the trailer in the background when one is found.",
                                   "Lit la bande-annonce en arrière-plan lorsqu’elle est trouvée."),
                        value: onOff(autoplayTrailers)) {
                autoplayTrailers.toggle()
            }
            SettingsRow(icon: trailerSound ? "speaker.wave.2" : "speaker.slash",
                        title: tr("Trailer sound", "Son des bandes-annonces"),
                        detail: tr("Plays background trailers with sound.",
                                   "Lit les bandes-annonces en arrière-plan avec le son."),
                        value: onOff(trailerSound)) {
                trailerSound.toggle()
            }
        }
    }

    private var servicesGroup: some View {
        SettingsGroup(title: tr("Online services", "Services en ligne")) {
            SettingsKeyRow(icon: "text.quote",
                           title: tr("TMDb key", "Clé TMDb"),
                           detail: tr("Optional. Adds movie summaries in your language and faster scores. Free at themoviedb.org → Settings → API.",
                                      "Facultatif. Ajoute les résumés de films dans votre langue et accélère les notes. Gratuit sur themoviedb.org → Settings → API.")
                               + "\n" + scoreStatus,
                           text: $tmdbKey) {
                TMDBService.apiKey = tmdbKey
                Task { await TMDBService.shared.clearMisses() }
                catalog.startTMDBLookup()
            }
            .onChange(of: tmdbKey) { _, newValue in TMDBService.apiKey = newValue }

            SettingsKeyRow(icon: "sparkles",
                           title: tr("Claude key", "Clé Claude"),
                           detail: tr("Optional. Adds “✨ Ask Claude” to Search. Create a key at console.anthropic.com → API Keys.",
                                      "Facultatif. Ajoute « ✨ Demander à Claude » à la recherche. Créez une clé sur console.anthropic.com → API Keys."),
                           text: $claudeKey) {
                ClaudeSearch.apiKey = claudeKey
            }
            .onChange(of: claudeKey) { _, newValue in ClaudeSearch.apiKey = newValue }

            SettingsKeyRow(icon: "key",
                           title: tr("GitHub key", "Clé GitHub"),
                           detail: tr("Optional. Needed to send reports. Use a fine-grained token limited to MyIPTV, with Issues read and write.",
                                      "Facultatif. Nécessaire pour envoyer des rapports. Utilisez un jeton à granularité fine limité à MyIPTV, avec Issues en lecture et écriture."),
                           text: $githubKey) {
                ErrorReporter.token = githubKey
            }
            .onChange(of: githubKey) { _, newValue in ErrorReporter.token = newValue }
        }
    }

    private var reportsGroup: some View {
        SettingsGroup(title: tr("Reports", "Rapports")) {
            SettingsRow(icon: "exclamationmark.bubble",
                        title: tr("Automatic reports", "Rapports automatiques"),
                        detail: tr("Sends a report when the app recovers from a freeze. Needs a GitHub key.",
                                   "Envoie un rapport quand l’app se débloque. Clé GitHub requise."),
                        value: onOff(autoSendReports)) {
                autoSendReports.toggle()
            }
            SettingsRow(icon: "paperplane",
                        title: tr("Send a report", "Envoyer un rapport"),
                        detail: reportStatus.isEmpty
                            ? tr("Sends the app's current state to GitHub, without your login or keys.",
                                 "Envoie l’état actuel de l’app à GitHub, sans vos identifiants ni vos clés.")
                            : reportStatus,
                        value: reportSending ? tr("Sending…", "Envoi…") : nil) {
                sendReport()
            }
            errorLog
        }
    }

    private var errorLog: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(tr("Top Shelf", "Rangée du haut (Top Shelf)"))
                .font(.system(size: SettingsMetrics.titleSize, weight: .medium))
            Text(topShelfStatus)
                .font(.system(size: SettingsMetrics.detailSize))
                .foregroundStyle(.secondary)
                .padding(.bottom, 16)
            Text(tr("Recent errors", "Erreurs récentes"))
                .font(.system(size: SettingsMetrics.titleSize, weight: .medium))
            if model.logLines.isEmpty {
                Text(tr("No errors so far.", "Aucune erreur jusqu’à présent."))
                    .font(.system(size: SettingsMetrics.detailSize))
                    .foregroundStyle(.secondary)
            } else {
                ForEach(Array(model.logLines.enumerated()), id: \.offset) { _, line in
                    Text(line)
                        .font(.system(size: SettingsMetrics.detailSize, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(.leading, SettingsMetrics.textInset)
        .padding(.trailing, SettingsMetrics.rowPadding)
        .padding(.vertical, 18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .focusable()   // lets the remote scroll down to it
    }

    private var accountGroup: some View {
        SettingsGroup(title: tr("Account", "Compte")) {
            VStack(alignment: .leading, spacing: 14) {
                infoLine(tr("Server", "Serveur"), model.credentials?.baseURL?.absoluteString ?? "—")
                infoLine(tr("Username", "Nom d’utilisateur"), model.credentials?.username ?? "—")
                infoLine(tr("Favorite channels", "Chaînes favorites"), "\(model.favorites.count)")
            }
            .padding(.leading, SettingsMetrics.textInset)
            .padding(.trailing, SettingsMetrics.rowPadding)
            .padding(.vertical, 18)

            SettingsRow(icon: "rectangle.portrait.and.arrow.right",
                        title: tr("Log out", "Se déconnecter"),
                        detail: tr("Removes the login from this Apple TV. Favorites are kept.",
                                   "Supprime les identifiants de cette Apple TV. Les favoris sont conservés."),
                        isDestructive: true) {
                confirmLogout = true
            }
        }
    }

    // MARK: Helpers

    private func nextAdPercent() {
        let choices = AdSettings.percentChoices
        if let i = choices.firstIndex(of: adLowerPercent) {
            adLowerPercent = choices[(i + 1) % choices.count]
        } else {
            adLowerPercent = 30
        }
    }

    private func sendReport() {
        guard !reportSending else { return }
        reportSending = true
        reportStatus = ""
        Task {
            var result: Result<URL, Error> = .failure(ErrorReporter.ReportError(message: "demo mode"))
            if !DemoMode.isOn {
                result = await ErrorReporter.send(title: "Manual report", reason: "Manual report", model: model)
            }
            switch result {
            case .success(let url):
                reportStatus = tr("Report sent ✓ (#\(ErrorReporter.issueNumber(url)))",
                                  "Rapport envoyé ✓ (#\(ErrorReporter.issueNumber(url)))")
            case .failure(let error):
                reportStatus = error.localizedDescription
            }
            reportSending = false
        }
    }

    private func onOff(_ value: Bool) -> String {
        value ? tr("On", "Activé") : tr("Off", "Désactivé")
    }

    private func infoLine(_ label: String, _ value: String) -> some View {
        HStack {
            Text(label)
                .foregroundStyle(.secondary)
                .frame(width: 320, alignment: .leading)
            Text(value).lineLimit(1)
        }
        .font(.system(size: SettingsMetrics.titleSize))
    }
}

// MARK: - Building blocks (same look for every setting)

private enum SettingsMetrics {
    static let titleSize: CGFloat = 29
    static let detailSize: CGFloat = 23
    static let iconWidth: CGFloat = 50
    static let iconSpacing: CGFloat = 24
    static let rowPadding: CGFloat = 28
    /// Where the texts start, so lines without an icon stay aligned with the others.
    static let textInset: CGFloat = rowPadding + iconWidth + iconSpacing
}

/// A titled panel holding related settings.
private struct SettingsGroup<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            SectionHeader(title: title)
            VStack(alignment: .leading, spacing: 6) {
                content
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 30, style: .continuous).fill(Theme.panel))
        }
    }
}

/// Icon, name and one-line explanation, shared by all rows.
private struct SettingsRowText: View {
    let icon: String
    let title: String
    let detail: String

    var body: some View {
        HStack(spacing: SettingsMetrics.iconSpacing) {
            Image(systemName: icon)
                .font(.system(size: 30))
                .frame(width: SettingsMetrics.iconWidth)
            VStack(alignment: .leading, spacing: 6) {
                Text(title)
                    .font(.system(size: SettingsMetrics.titleSize, weight: .medium))
                Text(detail)
                    .font(.system(size: SettingsMetrics.detailSize))
                    .opacity(0.65)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .multilineTextAlignment(.leading)
        }
    }
}

/// A setting changed (or an action started) by pressing it; its current value is on the right.
private struct SettingsRow: View {
    let icon: String
    let title: String
    let detail: String
    var value: String? = nil
    var opensScreen = false
    var isDestructive = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 30) {
                SettingsRowText(icon: icon, title: title, detail: detail)
                Spacer(minLength: 0)
                if let value {
                    Text(value)
                        .font(.system(size: SettingsMetrics.titleSize, weight: .semibold))
                        .lineLimit(1)
                        .fixedSize()
                }
                if opensScreen {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 24, weight: .semibold))
                        .opacity(0.65)
                }
            }
        }
        .buttonStyle(SettingsRowStyle(isDestructive: isDestructive))
    }
}

/// A setting holding a secret key (or a plain text), typed in the field on the right.
private struct SettingsKeyRow: View {
    let icon: String
    let title: String
    let detail: String
    @Binding var text: String
    var isSecret = true
    let onSubmit: () -> Void

    var body: some View {
        HStack(spacing: 30) {
            SettingsRowText(icon: icon, title: title, detail: detail)
            Spacer(minLength: 0)
            Group {
                if isSecret {
                    SecureField(tr("Not set", "Non définie"), text: $text)
                } else {
                    TextField(tr("None", "Aucun"), text: $text)
                }
            }
            .onSubmit(onSubmit)
            .frame(width: 440)
            .accessibilityLabel(title)
        }
        .padding(.horizontal, SettingsMetrics.rowPadding)
        .padding(.vertical, 18)
    }
}

/// White row with dark text when focused, like the side menu.
private struct SettingsRowStyle: ButtonStyle {
    let isDestructive: Bool

    func makeBody(configuration: Configuration) -> some View {
        SettingsRowBody(configuration: configuration, isDestructive: isDestructive)
    }
}

private struct SettingsRowBody: View {
    let configuration: ButtonStyleConfiguration
    let isDestructive: Bool
    @Environment(\.isFocused) private var isFocused

    private var textColor: Color {
        if isDestructive { return .red }
        return isFocused ? .black : .white
    }

    var body: some View {
        configuration.label
            .padding(.horizontal, SettingsMetrics.rowPadding)
            .padding(.vertical, 18)
            .frame(maxWidth: .infinity, alignment: .leading)
            .foregroundStyle(textColor)
            .background(
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .fill(isFocused ? Color.white : Color.clear)
            )
            .scaleEffect(configuration.isPressed ? 0.99 : (isFocused ? 1.01 : 1))
            .animation(.easeOut(duration: 0.15), value: isFocused)
    }
}
