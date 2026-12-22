import SwiftUI

/// The channel last played in the full-screen live player (after zapping with up/down),
/// so the Live TV list can select it when the player closes.
@MainActor
enum LastLivePlay {
    static var channelID: Int?
}

/// What the full-screen player is showing: a channel list (for zapping) and a start position.
struct PlayingSession: Identifiable {
    let id = UUID()
    let channels: [Channel]
    let startIndex: Int
    /// Set when the Live TV preview hands its playing video over to the player (zoom transition).
    var handoff: LiveHandoff? = nil
    /// Filled in by the player itself so the presenting screen can tell whether it is really on screen.
    let presence = PlayerPresence()
}

/// Reference-type flags shared between a presented PlayerScreen and its presenter (focus watchdog).
final class PlayerPresence {
    /// True between the player's onAppear and onDisappear.
    var isOnScreen = false
    /// Set while the player runs its "leave" animation; nil otherwise.
    var closingSince: Date?
}

/// The Live TV preview's running VLC controller, handed to the full-screen player so the stream
/// keeps playing (no reload) while the video zooms from the preview rectangle to full screen and back.
final class LiveHandoff {
    let controller: VLCController
    /// Channel the preview was playing when the player opened.
    let channelID: Int
    /// Preview rectangle in global (screen) coordinates.
    let frame: CGRect
    /// Channel the controller plays now (the player updates it when the user zaps).
    var playingID: Int
    /// Called by the player just before it closes, so the preview takes its video view back.
    let reclaim: () -> Void
    /// Closes the full-screen player from the presenting screen (backup for `dismiss()`).
    var close: () -> Void = {}

    init(controller: VLCController, channelID: Int, frame: CGRect, reclaim: @escaping () -> Void) {
        self.controller = controller
        self.channelID = channelID
        self.frame = frame
        self.playingID = channelID
        self.reclaim = reclaim
    }
}

// MARK: - Home (see HomeView.swift)

/// Large Apple TV–style hero at the top of Home: blurred logo backdrop, title, "Watch Live" button.
struct FeaturedBanner: View {
    let channel: Channel
    let onWatch: () -> Void

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            // Backdrop: enlarged, blurred channel logo over the accent gradient.
            ZStack {
                LinearGradient(colors: [Theme.cardTop, Color.black],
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
                    Text(tr("CONTINUE WATCHING", "CONTINUER À REGARDER"))
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.white.opacity(0.7))
                    Text(channel.name)
                        .font(.system(size: 76, weight: .heavy))
                        .lineLimit(2)
                    HStack(spacing: 14) {
                        Text(tr("LIVE", "EN DIRECT"))
                            .font(.system(size: 20, weight: .heavy))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 4)
                            .background(Capsule().fill(Color.red))
                        if let number = channel.number {
                            Text(tr("Channel \(number)", "Chaîne \(number)"))
                                .foregroundStyle(.white.opacity(0.75))
                        }
                    }
                    Button(action: onWatch) {
                        Label(tr("Watch Live", "Regarder en direct"), systemImage: "play.fill")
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
        case .favorites: return tr("Favorites", "Favoris")
        case .category(let c): return c.name
        }
    }
}

struct LiveTVView: View {
    @Environment(AppModel.self) private var model
    @Environment(EPGStore.self) private var epg
    @Environment(LineupStore.self) private var lineup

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
                    .background(Color(white: 0.06))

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
                .environment(epg)
                .environment(lineup)
        }
    }

    // MARK: Sidebar

    private var sidebar: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 6) {
                Text(tr("CATEGORIES", "CATÉGORIES"))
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
                Text(tr("\(visibleChannels.count) channels", "\(visibleChannels.count) chaînes"))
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
                ProgressView(tr("Loading channels…", "Chargement des chaînes…"))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if visibleChannels.isEmpty {
                Text(selection == .favorites
                     ? tr("No favorites yet. Pick a category, then press and hold a channel.", "Aucun favori pour l’instant. Choisissez une catégorie, puis maintenez le bouton sur une chaîne.")
                     : tr("No channels in this category.", "Aucune chaîne dans cette catégorie."))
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
    @Environment(EPGStore.self) private var epg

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

                VStack(alignment: .leading, spacing: 4) {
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

                    let now = epg.current(for: channel.id)
                    Text(now?.title ?? " ")
                        .font(.system(size: 20))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)

                    if let now {
                        ThinProgressBar(value: now.progress(at: Date()), height: 4)
                    } else {
                        Color.clear.frame(height: 4)
                    }
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity, minHeight: 98, maxHeight: 98, alignment: .leading)
                .background(Color.black.opacity(0.45))
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(.card)
        .task {
            guard let client = model.client else { return }
            await epg.request(streamID: channel.id, client: client)
        }
        .contextMenu {
            Button {
                model.toggleFavorite(channel)
            } label: {
                if model.isFavorite(channel) {
                    Label(tr("Remove from Favorites", "Retirer des favoris"), systemImage: "star.slash")
                } else {
                    Label(tr("Add to Favorites", "Ajouter aux favoris"), systemImage: "star")
                }
            }
        }
    }
}

/// A channel logo without the empty space around it, sized so that square and wide logos look equally big.
struct ChannelLogo: View {
    let url: URL?

    var body: some View {
        CachedAsyncImage(url: url, maxWidth: 400, trimmed: true) { image in
            BalancedLogoLayout { image.resizable().scaledToFit() }
        } placeholder: {
            Image(systemName: "tv")
                .font(.system(size: 50))
                .foregroundStyle(.white.opacity(0.35))
        }
    }
}

/// A channel logo in a frame of a known size, in its center. Every size is explicit: in the channel list, whose
/// width changes with the side menu, a logo that measured its own space could keep the former size and place.
struct FixedChannelLogo: View {
    let url: URL?
    let size: CGSize

    var body: some View {
        CachedAsyncImage(sizedURL: url, maxWidth: 400, trimmed: true, sizedContent: { image, picture in
            let drawn = Self.drawnSize(picture, in: size)
            image.resizable()
                .frame(width: drawn.width, height: drawn.height)
        }, placeholder: {
            Image(systemName: "tv")
                .font(.system(size: min(50, size.height * 0.6)))
                .foregroundStyle(.white.opacity(0.35))
        })
        .frame(width: size.width, height: size.height)
    }

    /// Same rule as `BalancedLogoLayout`.
    private static func drawnSize(_ picture: CGSize, in size: CGSize) -> CGSize {
        guard picture.width > 0, picture.height > 0, size.width > 0, size.height > 0 else { return size }
        let fit = min(size.width / picture.width, size.height / picture.height)
        let width = picture.width * fit
        let height = picture.height * fit
        let coverage = BalancedLogoLayout.maxCoverage * size.width * size.height / (width * height)
        let scale = min(1, coverage.squareRoot())
        return CGSize(width: width * scale, height: height * scale)
    }
}

/// Fits a logo in the space offered, but never lets it cover more than about half of it: a logo with the
/// exact shape of the frame would otherwise look much bigger than a square or a very wide one.
private struct BalancedLogoLayout: Layout {
    static let maxCoverage: CGFloat = 0.55

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let logo = subviews.first else { return .zero }
        let fitted = logo.sizeThatFits(proposal)
        guard let w = proposal.width, let h = proposal.height, w.isFinite, h.isFinite,
              fitted.width > 0, fitted.height > 0 else { return fitted }
        let scale = min(1, (Self.maxCoverage * w * h / (fitted.width * fitted.height)).squareRoot())
        return CGSize(width: fitted.width * scale, height: fitted.height * scale)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: CGPoint(x: bounds.midX, y: bounds.midY), anchor: .center,
                              proposal: ProposedViewSize(bounds.size))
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
            Button(tr("Try Again", "Réessayer"), action: retry)
        }
        .padding()
    }
}
