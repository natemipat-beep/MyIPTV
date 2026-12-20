import SwiftUI

/// What the full-screen player is showing: a channel list (for zapping) and a start position.
struct PlayingSession: Identifiable {
    let id = UUID()
    let channels: [Channel]
    let startIndex: Int
}

// MARK: - Home

struct HomeView: View {
    @Environment(AppModel.self) private var model
    @State private var session: PlayingSession?

    var body: some View {
        ZStack {
            AppBackground()

            ScrollView {
                VStack(alignment: .leading, spacing: 60) {
                    if let featured = model.recents.first ?? model.favorites.first {
                        FeaturedBanner(channel: featured) {
                            let list = model.recents.isEmpty ? model.favorites : model.recents
                            session = PlayingSession(channels: list, startIndex: 0)
                        }
                    } else {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Welcome")
                                .font(.system(size: 64, weight: .heavy))
                            Text(Date().formatted(date: .complete, time: .omitted))
                                .font(.title3)
                                .foregroundStyle(.secondary)
                        }
                    }

                    if model.favorites.isEmpty && model.recents.isEmpty {
                        VStack(alignment: .leading, spacing: 16) {
                            Text("Nothing here yet")
                                .font(.title2.bold())
                            Text("Open Live TV, pick a channel, and press and hold it to add it to Favorites.")
                                .foregroundStyle(.secondary)
                        }
                        .padding(40)
                        .background(RoundedRectangle(cornerRadius: 30).fill(Theme.panel))
                    }

                    if !model.favorites.isEmpty {
                        ChannelRowSection(title: "Favorites", channels: model.favorites) { index in
                            session = PlayingSession(channels: model.favorites, startIndex: index)
                        }
                    }

                    if !model.recents.isEmpty {
                        ChannelRowSection(title: "Recently Watched", channels: model.recents) { index in
                            session = PlayingSession(channels: model.recents, startIndex: index)
                        }
                    }
                }
                .padding(.horizontal, 80)
                .padding(.vertical, 40)
            }
        }
        .fullScreenCover(item: $session) { session in
            PlayerScreen(channels: session.channels, startIndex: session.startIndex)
        }
    }
}

/// Large Apple TV–style hero at the top of Home: blurred logo backdrop, title, "Watch Live" button.
struct FeaturedBanner: View {
    let channel: Channel
    let onWatch: () -> Void

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            // Backdrop: enlarged, blurred channel logo over the accent gradient.
            ZStack {
                LinearGradient(colors: [Theme.accent.opacity(0.55), Theme.cardBottom],
                               startPoint: .topTrailing, endPoint: .bottomLeading)
                ChannelLogo(url: channel.iconURLValue)
                    .frame(width: 900, height: 500)
                    .blur(radius: 50)
                    .opacity(0.55)
                    .offset(x: 450)
            }
            .frame(height: 560)
            .clipped()

            LinearGradient(colors: [.black.opacity(0.75), .clear],
                           startPoint: .leading, endPoint: .trailing)

            HStack(alignment: .bottom, spacing: 50) {
                VStack(alignment: .leading, spacing: 22) {
                    Text("CONTINUE WATCHING")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.white.opacity(0.7))
                    Text(channel.name)
                        .font(.system(size: 76, weight: .heavy))
                        .lineLimit(2)
                    HStack(spacing: 14) {
                        Text("LIVE")
                            .font(.system(size: 20, weight: .heavy))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 4)
                            .background(Capsule().fill(Color.red))
                        if let number = channel.number {
                            Text("Channel \(number)")
                                .foregroundStyle(.white.opacity(0.75))
                        }
                    }
                    Button(action: onWatch) {
                        Label("Watch Live", systemImage: "play.fill")
                            .font(.system(size: 30, weight: .semibold))
                            .padding(.horizontal, 20)
                    }
                    .padding(.top, 10)
                }
                Spacer()
                ChannelLogo(url: channel.iconURLValue)
                    .frame(width: 320, height: 180)
                    .padding(24)
                    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 28))
            }
            .padding(60)
        }
        .frame(height: 560)
        .clipShape(RoundedRectangle(cornerRadius: 40, style: .continuous))
        .shadow(color: .black.opacity(0.5), radius: 30, y: 20)
    }
}

/// A titled horizontal row of channel cards.
struct ChannelRowSection: View {
    let title: String
    let channels: [Channel]
    let onPlay: (Int) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            SectionHeader(title: title)
            ScrollView(.horizontal) {
                LazyHStack(spacing: 48) {
                    ForEach(Array(channels.enumerated()), id: \.element.id) { index, channel in
                        ChannelCard(channel: channel) { onPlay(index) }
                            .frame(width: 340)
                    }
                }
                .padding(.vertical, 40)
                .padding(.horizontal, 20)
            }
            .scrollClipDisabled()
        }
    }
}

// MARK: - Live TV (sidebar + grid)

private enum SidebarItem: Hashable {
    case favorites
    case category(LiveCategory)

    var title: String {
        switch self {
        case .favorites: return "Favorites"
        case .category(let c): return c.name
        }
    }
}

struct LiveTVView: View {
    @Environment(AppModel.self) private var model

    @State private var categories: [LiveCategory] = []
    @State private var selection: SidebarItem = .favorites
    @State private var channelCache: [String: [Channel]] = [:]
    @State private var loadingCategories = false
    @State private var loadingChannels = false
    @State private var errorMessage: String?
    @State private var session: PlayingSession?

    private var visibleChannels: [Channel] {
        switch selection {
        case .favorites: return model.favorites
        case .category(let c): return channelCache[c.id] ?? []
        }
    }

    private let columns = [GridItem(.adaptive(minimum: 300, maximum: 360), spacing: 48)]

    var body: some View {
        ZStack {
            AppBackground()

            HStack(alignment: .top, spacing: 0) {
                sidebar
                    .frame(width: 480)
                    .background(Color.black.opacity(0.25))

                content
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .ignoresSafeArea(edges: .bottom)
        }
        .task {
            if categories.isEmpty { await loadCategories() }
        }
        .fullScreenCover(item: $session) { session in
            PlayerScreen(channels: session.channels, startIndex: session.startIndex)
        }
    }

    // MARK: Sidebar

    private var sidebar: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 6) {
                Text("CATEGORIES")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 28)
                    .padding(.bottom, 10)

                sidebarButton(.favorites, icon: "star.fill")

                if loadingCategories && categories.isEmpty {
                    ProgressView().padding(28)
                }

                ForEach(categories) { category in
                    sidebarButton(.category(category), icon: nil)
                }
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 40)
        }
    }

    private func sidebarButton(_ item: SidebarItem, icon: String?) -> some View {
        Button {
            selection = item
            if case .category(let c) = item, channelCache[c.id] == nil {
                Task { await loadChannels(for: c) }
            }
        } label: {
            HStack(spacing: 16) {
                if let icon { Image(systemName: icon) }
                Text(item.title)
            }
        }
        .buttonStyle(SidebarButtonStyle(isSelected: selection == item))
    }

    // MARK: Grid

    @ViewBuilder
    private var content: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                SectionHeader(title: selection.title)
                Text("\(visibleChannels.count) channels")
                    .foregroundStyle(.secondary)
                Spacer()
            }
            .padding(.horizontal, 70)
            .padding(.top, 40)

            if let errorMessage, visibleChannels.isEmpty {
                ErrorStateView(message: errorMessage) {
                    Task {
                        if categories.isEmpty { await loadCategories() }
                        if case .category(let c) = selection { await loadChannels(for: c) }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if loadingChannels && visibleChannels.isEmpty {
                ProgressView("Loading channels…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if visibleChannels.isEmpty {
                Text(selection == .favorites
                     ? "No favorites yet. Pick a category, then press and hold a channel."
                     : "No channels in this category.")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVGrid(columns: columns, spacing: 56) {
                        let channels = visibleChannels
                        ForEach(Array(channels.enumerated()), id: \.element.id) { index, channel in
                            ChannelCard(channel: channel) {
                                session = PlayingSession(channels: channels, startIndex: index)
                            }
                        }
                    }
                    .padding(.horizontal, 70)
                    .padding(.vertical, 40)
                }
            }
        }
    }

    // MARK: Loading

    private func loadCategories() async {
        guard let client = model.client else { return }
        loadingCategories = true
        errorMessage = nil
        defer { loadingCategories = false }
        do {
            categories = try await client.liveCategories()
        } catch {
            errorMessage = error.localizedDescription
            model.log("Categories error: \(error.localizedDescription)")
        }
    }

    private func loadChannels(for category: LiveCategory) async {
        guard let client = model.client else { return }
        loadingChannels = true
        errorMessage = nil
        defer { loadingChannels = false }
        do {
            channelCache[category.id] = try await client.liveStreams(categoryID: category.id)
        } catch {
            errorMessage = error.localizedDescription
            model.log("Channels error (\(category.name)): \(error.localizedDescription)")
        }
    }
}

// MARK: - Shared components

/// Big focusable channel tile with logo, name and favorite star. Press and hold for favorites.
struct ChannelCard: View {
    let channel: Channel
    let onPlay: () -> Void

    @Environment(AppModel.self) private var model

    var body: some View {
        Button(action: onPlay) {
            VStack(spacing: 0) {
                ZStack {
                    LinearGradient(colors: [Theme.cardTop, Theme.cardBottom],
                                   startPoint: .topLeading, endPoint: .bottomTrailing)
                    ChannelLogo(url: channel.iconURLValue)
                        .padding(28)

                    if model.isFavorite(channel) {
                        VStack {
                            HStack {
                                Spacer()
                                Image(systemName: "star.fill")
                                    .font(.system(size: 24))
                                    .foregroundStyle(.yellow)
                                    .padding(14)
                            }
                            Spacer()
                        }
                    }
                }
                .frame(height: 170)

                HStack(spacing: 10) {
                    if let number = channel.number {
                        Text("\(number)")
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                    Text(channel.name)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                }
                .font(.system(size: 24, weight: .medium))
                .padding(.horizontal, 18)
                .frame(height: 58)
                .background(Color.black.opacity(0.45))
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(.card)
        .contextMenu {
            Button {
                model.toggleFavorite(channel)
            } label: {
                if model.isFavorite(channel) {
                    Label("Remove from Favorites", systemImage: "star.slash")
                } else {
                    Label("Add to Favorites", systemImage: "star")
                }
            }
        }
    }
}

struct ChannelLogo: View {
    let url: URL?

    var body: some View {
        AsyncImage(url: url) { phase in
            switch phase {
            case .success(let image):
                image.resizable().scaledToFit()
            default:
                Image(systemName: "tv")
                    .font(.system(size: 50))
                    .foregroundStyle(.white.opacity(0.35))
            }
        }
    }
}

struct ErrorStateView: View {
    let message: String
    let retry: () -> Void

    var body: some View {
        VStack(spacing: 30) {
            Image(systemName: "exclamationmark.triangle")
                .font(.system(size: 70))
                .foregroundStyle(.orange)
            Text(message)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 1100)
            Button("Try Again", action: retry)
        }
        .padding()
    }
}
