import SwiftUI

/// A series page: cover and plot on the left, seasons and episodes on the right.
struct SeriesDetailView: View {
    let series: SeriesItem

    @Environment(AppModel.self) private var model

    @State private var detail: SeriesDetail?
    @State private var season: Int?
    @State private var isLoading = false
    @State private var errorMessage: String?
    @State private var playback: OnDemandPlayback?

    private var episodes: [Episode] {
        guard let detail, let season else { return [] }
        return detail.episodesBySeason[season] ?? []
    }

    var body: some View {
        ZStack {
            AppBackground()

            HStack(alignment: .top, spacing: 70) {
                // Cover and description.
                VStack(alignment: .leading, spacing: 30) {
                    Color.clear
                        .aspectRatio(2.0 / 3.0, contentMode: .fit)
                        .overlay {
                            AsyncImage(url: series.coverURLValue) { phase in
                                if case .success(let image) = phase {
                                    image.resizable().scaledToFill()
                                } else {
                                    LinearGradient(colors: [Theme.cardTop, Theme.cardBottom],
                                                   startPoint: .top, endPoint: .bottom)
                                }
                            }
                        }
                        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                        .frame(width: 380)

                    Text(series.name)
                        .font(.system(size: 44, weight: .bold))
                        .lineLimit(3)

                    if let plot = detail?.plot ?? series.plot, !plot.isEmpty {
                        Text(plot)
                            .font(.system(size: 24))
                            .foregroundStyle(.secondary)
                            .lineLimit(8)
                    }
                    Spacer()
                }
                .frame(width: 420)

                // Seasons and episodes.
                VStack(alignment: .leading, spacing: 30) {
                    if let detail, !detail.seasons.isEmpty {
                        ScrollView(.horizontal) {
                            HStack(spacing: 20) {
                                ForEach(detail.seasons, id: \.self) { number in
                                    Button("Season \(number)") {
                                        season = number
                                    }
                                    .buttonStyle(SidebarButtonStyle(isSelected: season == number))
                                    .fixedSize()
                                }
                            }
                            .padding(.vertical, 20)
                        }
                        .scrollClipDisabled()
                    }

                    if let errorMessage, detail == nil {
                        ErrorStateView(message: errorMessage) { Task { await load() } }
                    } else if isLoading && detail == nil {
                        ProgressView("Loading episodes…")
                    } else if episodes.isEmpty {
                        Text("No episodes found.")
                            .foregroundStyle(.secondary)
                    } else {
                        ScrollView {
                            LazyVStack(spacing: 24) {
                                ForEach(episodes) { episode in
                                    EpisodeRow(episode: episode) {
                                        if let url = model.client?.episodeURL(for: episode) {
                                            playback = OnDemandPlayback(
                                                title: "\(series.name) · S\(episode.season)E\(episode.number) \(episode.title)",
                                                url: url)
                                        }
                                    }
                                }
                            }
                            .padding(.vertical, 20)
                        }
                    }
                    Spacer(minLength: 0)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 80)
            .padding(.vertical, 50)
        }
        .task {
            if detail == nil { await load() }
        }
        .fullScreenCover(item: $playback) { item in
            OnDemandPlayerScreen(title: item.title, url: item.url)
        }
    }

    private func load() async {
        guard let client = model.client else { return }
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        do {
            let loaded = try await client.seriesDetail(seriesID: series.id)
            detail = loaded
            season = loaded.seasons.first
        } catch {
            errorMessage = error.localizedDescription
            model.log("Series error (\(series.name)): \(error.localizedDescription)")
        }
    }
}

private struct EpisodeRow: View {
    let episode: Episode
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 30) {
                Color.clear
                    .frame(width: 260, height: 146)
                    .overlay {
                        AsyncImage(url: episode.imageURLValue) { phase in
                            if case .success(let image) = phase {
                                image.resizable().scaledToFill()
                            } else {
                                ZStack {
                                    LinearGradient(colors: [Theme.cardTop, Theme.cardBottom],
                                                   startPoint: .top, endPoint: .bottom)
                                    Image(systemName: "play.fill")
                                        .font(.system(size: 36))
                                        .foregroundStyle(.white.opacity(0.5))
                                }
                            }
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))

                VStack(alignment: .leading, spacing: 8) {
                    Text("Episode \(episode.number)")
                        .font(.system(size: 22, weight: .semibold))
                        .foregroundStyle(.secondary)
                    Text(episode.title)
                        .font(.system(size: 28, weight: .semibold))
                        .lineLimit(1)
                    if let plot = episode.plot, !plot.isEmpty {
                        Text(plot)
                            .font(.system(size: 20))
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                    if let duration = episode.duration, !duration.isEmpty {
                        Text(duration)
                            .font(.system(size: 20).monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(20)
        }
        .buttonStyle(.card)
    }
}
