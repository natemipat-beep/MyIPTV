import SwiftUI

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @Environment(CatalogStore.self) private var catalog
    @Environment(LineupStore.self) private var lineup
    @AppStorage("ui.showButtonLabels") private var showButtonLabels = false
    @State private var liveLayoutReset = false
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
                    SectionHeader(title: tr("Account", "Compte"))

                    VStack(alignment: .leading, spacing: 16) {
                        infoLine(tr("Server", "Serveur"), model.credentials?.baseURL?.absoluteString ?? "—")
                        infoLine(tr("Username", "Nom d’utilisateur"), model.credentials?.username ?? "—")
                        infoLine(tr("Favorites", "Favoris"), "\(model.favorites.count)")
                    }
                    .padding(40)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 30).fill(Theme.panel))

                    SectionHeader(title: tr("Playback", "Lecture"))

                    VStack(alignment: .leading, spacing: 20) {
                        Button {
                            let next: PlayerEngine = model.playerEngine == .vlc ? .apple : .vlc
                            model.setPlayerEngine(next)
                        } label: {
                            Label(tr("Player: \(model.playerEngine.title)", "Lecteur : \(model.playerEngine.title)"), systemImage: "play.rectangle")
                        }
                        Text(model.playerEngine == .vlc
                             ? tr("VLC plays your provider's original streams. Best for stability.", "VLC lit les flux d’origine de votre fournisseur. Idéal pour la stabilité.")
                             : tr("Apple's player uses HLS streams. Some providers drop these every minute.", "Le lecteur d’Apple utilise des flux HLS. Certains fournisseurs les coupent chaque minute."))
                            .foregroundStyle(.secondary)
                    }

                    SectionHeader(title: tr("Summaries", "Résumés"))

                    VStack(alignment: .leading, spacing: 20) {
                        SecureField(tr("TMDb API key", "Clé API TMDb"), text: $tmdbKey)
                            .onChange(of: tmdbKey) { _, newValue in TMDBService.apiKey = newValue }
                            .onSubmit {
                                TMDBService.apiKey = tmdbKey
                                Task { await TMDBService.shared.clearMisses() }
                                catalog.startTMDBLookup()
                            }
                        Text(tmdbKey.isEmpty
                             ? tr("Optional. With a free key from themoviedb.org (Settings → API), movie summaries follow the interface language. Without it, the provider's summary is shown.", "Facultatif. Avec une clé gratuite de themoviedb.org (Réglages → API), les résumés des films suivent la langue de l’interface. Sans clé, le résumé du fournisseur est affiché.")
                             : tr("Key set. Movie summaries follow the interface language.", "Clé enregistrée. Les résumés des films suivent la langue de l’interface."))
                            .foregroundStyle(.secondary)
                        Text(scoreStatus)
                            .foregroundStyle(.secondary)
                    }

                    SectionHeader(title: "Claude")

                    VStack(alignment: .leading, spacing: 20) {
                        SecureField(tr("Claude API key", "Clé API Claude"), text: $claudeKey)
                            .onChange(of: claudeKey) { _, newValue in ClaudeSearch.apiKey = newValue }
                            .onSubmit { ClaudeSearch.apiKey = claudeKey }
                        Text(claudeKey.isEmpty
                             ? tr("Optional. Create a key at console.anthropic.com → API Keys to search in plain words with Claude.", "Facultatif. Créez une clé sur console.anthropic.com → API Keys pour chercher en langage courant avec Claude.")
                             : tr("Key set. Use “✨ Ask Claude” in Search.", "Clé enregistrée. Utilisez « ✨ Demander à Claude » dans la recherche."))
                            .foregroundStyle(.secondary)
                    }

                    SectionHeader(title: tr("Live TV", "Télé en direct"))

                    VStack(alignment: .leading, spacing: 20) {
                        Button {
                            showCategoryChooser = true
                        } label: {
                            Label(tr("My channels: \(lineup.lineup.count)", "Mes chaînes : \(lineup.lineup.count)"),
                                  systemImage: "list.bullet")
                        }
                        Text(tr("Choose the categories and channels that make up your Live TV list. Most-watched channels come first.",
                                "Choisissez les catégories et les chaînes qui composent votre liste Télé en direct. Les plus regardées sont en premier."))
                            .foregroundStyle(.secondary)
                        Button {
                            LiveLayoutStore.clearAll()
                            liveLayoutReset = true
                        } label: {
                            Label(liveLayoutReset ? tr("Live TV layout reset", "Disposition réinitialisée")
                                                  : tr("Reset Live TV layout", "Réinitialiser la disposition Télé en direct"),
                                  systemImage: "arrow.counterclockwise")
                        }
                        Text(tr("Press Play/Pause on the Live TV screen to edit its layout.",
                                "Appuyez sur Lecture/Pause sur l’écran Télé en direct pour modifier sa disposition."))
                            .foregroundStyle(.secondary)

                        Button {
                            adAutoLower.toggle()
                        } label: {
                            Label(tr("Lower volume during ads (logo detection): \(onOff(adAutoLower))",
                                     "Baisser le son pendant les pubs (détection du logo) : \(onOff(adAutoLower))"),
                                  systemImage: adAutoLower ? "speaker.wave.1" : "speaker.wave.2")
                        }
                        Button {
                            let choices = AdSettings.percentChoices
                            if let i = choices.firstIndex(of: adLowerPercent) {
                                adLowerPercent = choices[(i + 1) % choices.count]
                            } else {
                                adLowerPercent = 30
                            }
                        } label: {
                            Label(tr("Volume during ads: −\(adLowerPercent)%", "Volume pendant les pubs : −\(adLowerPercent) %"),
                                  systemImage: "speaker.minus")
                        }
                        Text(tr("Works on channels that hide their logo during ads; learns each channel's logo in about a minute. −100% mutes the ads.",
                                "Fonctionne sur les chaînes qui masquent leur logo pendant les pubs ; apprend le logo de chaque chaîne en environ une minute. −100 % coupe le son des pubs."))
                            .foregroundStyle(.secondary)
                    }

                    SectionHeader(title: tr("Appearance", "Apparence"))

                    VStack(alignment: .leading, spacing: 20) {
                        Button {
                            language = (language == AppLanguage.french.rawValue ? AppLanguage.english : AppLanguage.french).rawValue
                        } label: {
                            Label(tr("Language: ", "Langue : ") + (AppLanguage(rawValue: language) ?? .english).displayName, systemImage: "globe")
                        }
                        Text(tr("Interface language, and movie summaries when a TMDb key is set below.", "Langue de l’interface et des résumés de films (avec une clé TMDb ci-dessous)."))
                            .foregroundStyle(.secondary)

                        Button {
                            showButtonLabels.toggle()
                        } label: {
                            Label(tr("Button labels: \(onOff(showButtonLabels))", "Étiquettes des boutons : \(onOff(showButtonLabels))"), systemImage: "textformat")
                        }
                        Text(tr("Show text next to the icons on movie pages (Resume, Start Over, Trailer, Favourites, Watched, Not Interested).", "Affiche du texte à côté des icônes sur les pages de films (Reprendre, Recommencer, Bande-annonce, Favoris, Vu, Pas intéressé)."))
                            .foregroundStyle(.secondary)

                        Button {
                            autoplayTrailers.toggle()
                        } label: {
                            Label(tr("Autoplay trailers: \(onOff(autoplayTrailers))", "Lecture auto des bandes-annonces : \(onOff(autoplayTrailers))"), systemImage: "film")
                        }
                        Text(tr("Plays the trailer behind the movie page when one is found.", "Lit la bande-annonce en arrière-plan de la page du film lorsqu’elle est trouvée."))
                            .foregroundStyle(.secondary)

                        Button {
                            trailerSound.toggle()
                        } label: {
                            Label(tr("Trailer sound: \(onOff(trailerSound))", "Son des bandes-annonces : \(onOff(trailerSound))"),
                                  systemImage: trailerSound ? "speaker.wave.2" : "speaker.slash")
                        }
                        Text(tr("Plays the background trailer with sound on the movie page.", "Lit la bande-annonce d’arrière-plan avec le son sur la page du film."))
                            .foregroundStyle(.secondary)

                        Button {
                            postersPerRow = postersPerRow >= 6 ? 4 : max(postersPerRow + 1, 4)
                        } label: {
                            Label(tr("Posters per row: \(postersPerRow)", "Affiches par rangée : \(postersPerRow)"), systemImage: "square.grid.3x2")
                        }
                        Text(tr("Number of posters in each row for Movies and Series (4, 5 or 6).", "Nombre d’affiches par rangée pour les films et les séries (4, 5 ou 6)."))
                            .foregroundStyle(.secondary)

                        Button {
                            posterScores.toggle()
                        } label: {
                            Label(tr("Scores on posters: \(onOff(posterScores))", "Notes sur les affiches : \(onOff(posterScores))"), systemImage: "star")
                        }
                        Text(tr("Shows the critic score (★ 0–10) on movie posters when known.", "Affiche la note des critiques (★ 0–10) sur les affiches de films lorsqu’elle est connue."))
                            .foregroundStyle(.secondary)
                    }

                    Button(role: .destructive) {
                        confirmLogout = true
                    } label: {
                        Label(tr("Log Out", "Se déconnecter"), systemImage: "rectangle.portrait.and.arrow.right")
                    }

                    SectionHeader(title: tr("Reports", "Rapports"))

                    VStack(alignment: .leading, spacing: 20) {
                        SecureField(tr("GitHub key", "Clé GitHub"), text: $githubKey)
                            .onChange(of: githubKey) { _, newValue in ErrorReporter.token = newValue }
                            .onSubmit { ErrorReporter.token = githubKey }
                        Text(githubKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                             ? tr("No key", "Pas de clé")
                             : tr("Key saved", "Clé enregistrée"))
                            .foregroundStyle(.secondary)
                        Text(tr("Key: GitHub fine-grained token with Issues read & write on MyIPTV only.",
                                "Clé : jeton GitHub à granularité fine avec Issues lecture et écriture sur MyIPTV uniquement."))
                            .foregroundStyle(.secondary)
                        Toggle(tr("Send a report automatically when the app recovers from a freeze",
                                  "Envoyer un rapport automatiquement quand l’app se débloque"),
                               isOn: $autoSendReports)
                        Button {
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
                        } label: {
                            Label(tr("Send report to GitHub", "Envoyer un rapport à GitHub"), systemImage: "paperplane")
                        }
                        .disabled(reportSending)
                        if !reportStatus.isEmpty {
                            Text(reportStatus)
                                .foregroundStyle(.secondary)
                        }
                    }

                    SectionHeader(title: tr("Recent Errors", "Erreurs récentes"))

                    VStack(alignment: .leading, spacing: 12) {
                        if model.logLines.isEmpty {
                            Text(tr("No errors so far.", "Aucune erreur jusqu’à présent."))
                                .foregroundStyle(.secondary)
                        } else {
                            ForEach(Array(model.logLines.enumerated()), id: \.offset) { _, line in
                                Text(line)
                                    .font(.system(size: 22, design: .monospaced))
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    .padding(40)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 30).fill(Theme.panel))
                    .focusable()
                }
                .padding(.horizontal, 80)
                .padding(.vertical, 40)
            }
        }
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
            Button(tr("Log Out", "Se déconnecter"), role: .destructive) { model.logout() }
            Button(tr("Cancel", "Annuler"), role: .cancel) {}
        }
    }

    private func onOff(_ value: Bool) -> String {
        value ? tr("On", "Activé") : tr("Off", "Désactivé")
    }

    private func infoLine(_ label: String, _ value: String) -> some View {
        HStack {
            Text(label).foregroundStyle(.secondary)
                .frame(width: 260, alignment: .leading)
            Text(value).lineLimit(1)
        }
        .font(.title3)
    }
}
