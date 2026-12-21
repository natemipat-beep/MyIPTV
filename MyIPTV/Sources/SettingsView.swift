import SwiftUI

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @AppStorage("ui.showButtonLabels") private var showButtonLabels = false
    @AppStorage("ui.autoplayTrailers") private var autoplayTrailers = true
    @AppStorage("ui.trailerSound") private var trailerSound = false
    @AppStorage(PosterLayout.storageKey) private var postersPerRow = PosterLayout.defaultCount
    @AppStorage("ui.posterScores") private var posterScores = true
    @State private var confirmLogout = false

    var body: some View {
        ZStack {
            AppBackground()

            ScrollView {
                VStack(alignment: .leading, spacing: 50) {
                    SectionHeader(title: "Account")

                    VStack(alignment: .leading, spacing: 16) {
                        infoLine("Server", model.credentials?.baseURL?.absoluteString ?? "—")
                        infoLine("Username", model.credentials?.username ?? "—")
                        infoLine("Favorites", "\(model.favorites.count)")
                    }
                    .padding(40)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 30).fill(Theme.panel))

                    SectionHeader(title: "Playback")

                    VStack(alignment: .leading, spacing: 20) {
                        Button {
                            let next: PlayerEngine = model.playerEngine == .vlc ? .apple : .vlc
                            model.setPlayerEngine(next)
                        } label: {
                            Label("Player: \(model.playerEngine.title)", systemImage: "play.rectangle")
                        }
                        Text(model.playerEngine == .vlc
                             ? "VLC plays your provider's original streams. Best for stability."
                             : "Apple's player uses HLS streams. Some providers drop these every minute.")
                            .foregroundStyle(.secondary)
                    }

                    SectionHeader(title: "Appearance")

                    VStack(alignment: .leading, spacing: 20) {
                        Button {
                            showButtonLabels.toggle()
                        } label: {
                            Label("Button labels: \(showButtonLabels ? "On" : "Off")", systemImage: "textformat")
                        }
                        Text("Show text next to the icons on movie pages (Resume, Start Over, Trailer, Favourites, Watched, Not Interested).")
                            .foregroundStyle(.secondary)

                        Button {
                            autoplayTrailers.toggle()
                        } label: {
                            Label("Autoplay trailers: \(autoplayTrailers ? "On" : "Off")", systemImage: "film")
                        }
                        Text("Plays the trailer behind the movie page when one is found.")
                            .foregroundStyle(.secondary)

                        Button {
                            trailerSound.toggle()
                        } label: {
                            Label("Trailer sound: \(trailerSound ? "On" : "Off")",
                                  systemImage: trailerSound ? "speaker.wave.2" : "speaker.slash")
                        }
                        Text("Plays the background trailer with sound on the movie page.")
                            .foregroundStyle(.secondary)

                        Button {
                            postersPerRow = postersPerRow >= 6 ? 4 : max(postersPerRow + 1, 4)
                        } label: {
                            Label("Posters per row: \(postersPerRow)", systemImage: "square.grid.3x2")
                        }
                        Text("Number of posters in each row for Movies and Series (4, 5 or 6).")
                            .foregroundStyle(.secondary)

                        Button {
                            posterScores.toggle()
                        } label: {
                            Label("Scores on posters: \(posterScores ? "On" : "Off")", systemImage: "star")
                        }
                        Text("Shows the critic score (★ 0–10) on movie posters when known.")
                            .foregroundStyle(.secondary)
                    }

                    Button(role: .destructive) {
                        confirmLogout = true
                    } label: {
                        Label("Log Out", systemImage: "rectangle.portrait.and.arrow.right")
                    }

                    SectionHeader(title: "Recent Errors")

                    VStack(alignment: .leading, spacing: 12) {
                        if model.logLines.isEmpty {
                            Text("No errors so far.")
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
        .confirmationDialog("Log out of this account? Favorites are kept.",
                            isPresented: $confirmLogout) {
            Button("Log Out", role: .destructive) { model.logout() }
            Button("Cancel", role: .cancel) {}
        }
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
