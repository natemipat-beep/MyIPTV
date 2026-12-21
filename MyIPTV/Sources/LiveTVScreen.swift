import SwiftUI

// Live TV layout: channel cards on the left, live preview and programme info on the right.

enum LiveStyle {
    /// Orange-red used for progress bars and small accents.
    static let accent = Color(red: 1, green: 0.33, blue: 0.2)

    private static let clock: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "HH:mm"
        return f
    }()

    static func time(_ date: Date) -> String { clock.string(from: date) }

    static func range(_ entry: EPGEntry) -> String { "\(time(entry.start)) - \(time(entry.end))" }

    static func minutes(_ entry: EPGEntry) -> Int {
        max(Int((entry.end.timeIntervalSince(entry.start) / 60).rounded()), 0)
    }

    static func minutesText(_ entry: EPGEntry) -> String {
        let m = minutes(entry)
        return tr("\(m) min", "\(m) min")
    }

    /// "SD", "HD", "FHD" or "4K", guessed from words in the channel name.
    static func quality(for name: String) -> String {
        let upper = name.uppercased()
        let tokens = Set(upper.components(separatedBy: CharacterSet.alphanumerics.inverted))
        if tokens.contains("4K") || tokens.contains("UHD") || tokens.contains("2160P") { return "4K" }
        if upper.contains("FHD") || tokens.contains("1080") || tokens.contains("1080P") { return "FHD" }
        if tokens.contains("HD") || tokens.contains("720") || tokens.contains("720P") { return "HD" }
        return "SD"
    }

    static func dayLabel(_ date: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDateInToday(date) { return tr("TODAY", "AUJOURD’HUI") }
        if calendar.isDateInTomorrow(date) { return tr("TOMORROW", "DEMAIN") }
        let f = DateFormatter()
        f.locale = L10n.current.locale
        f.dateFormat = "EEEE"
        return f.string(from: date).uppercased(with: L10n.current.locale)
    }

    static func yesNo(_ value: Bool) -> String { value ? tr("Yes", "Oui") : tr("No", "Non") }
    static func available(_ value: Bool) -> String { value ? tr("Available", "Disponible") : tr("Not available", "Non disponible") }
}

// MARK: - Screen

struct LiveTVScreen: View {
    let channels: [Channel]
    let focus: FocusState<Int?>.Binding
    /// Focused row of the "Upcoming" panel (right arrow from a channel moves there).
    let upcomingFocus: FocusState<Int?>.Binding
    let isPlayerOpen: Bool
    /// Index of the channel to open, plus the running preview when it can zoom into the player.
    let onPlay: (Int, LiveHandoff?) -> Void
    /// Called when the user presses left on any channel (opens the side menu).
    var onLeft: () -> Void = {}
    /// Told when the layout editor opens or closes (the side menu's left-edge catcher must step aside).
    var onEditingChange: (Bool) -> Void = { _ in }

    @Environment(AppModel.self) private var model
    @Environment(EPGStore.self) private var epg

    @State private var focusedChannel: Channel?
    /// False while "Upcoming" has focus: the channel column slides away and the preview grows.
    @State private var showChannels = true
    @State private var preview: VLCController?
    @State private var previewChannel: Channel?
    @State private var previewTask: Task<Void, Never>?
    /// Ad detector for the preview; the full-screen player has its own (same per-channel memory).
    @State private var previewDetector = LogoAdDetector()
    /// Preview rectangle in screen coordinates (start of the zoom).
    @State private var previewFrame: CGRect = .zero
    /// Handoff of the player that is open now (nil when it opened without a zoom).
    @State private var openHandoff: LiveHandoff?
    /// Bumped to rebuild the preview's video view after the player borrowed it.
    @State private var previewEpoch = 0
    /// Channel to scroll the list to (then focus), e.g. the last one watched in full screen.
    @State private var scrollTarget: Int?
    /// Saved custom layouts (nil = automatic layout), one per state.
    @State private var customChannels: [LiveSection: CGRect]? = LiveLayoutStore.load(showChannels: true)
    @State private var customFocus: [LiveSection: CGRect]? = LiveLayoutStore.load(showChannels: false)
    /// Size of the screen area and frames of the sections, in the "liveRoot" coordinate space.
    @State private var rootSize: CGSize = .zero
    @State private var sectionFrames: [LiveSection: CGRect] = [:]
    /// Non-nil while the layout editor is open (holds the draft).
    @State private var editor: LiveLayoutEditor?
    /// True once the editor owns focus: channel cards and Upcoming rows can no longer take it.
    @State private var controlsLocked = false
    @State private var channelFocusBeforeEdit: Int?
    @State private var upcomingFocusBeforeEdit: Int?

    init(channels: [Channel], focus: FocusState<Int?>.Binding, upcomingFocus: FocusState<Int?>.Binding,
         isPlayerOpen: Bool, onLeft: @escaping () -> Void = {},
         onEditingChange: @escaping (Bool) -> Void = { _ in }, onPlay: @escaping (Int, LiveHandoff?) -> Void) {
        self.channels = channels
        self.focus = focus
        self.upcomingFocus = upcomingFocus
        self.isPlayerOpen = isPlayerOpen
        self.onLeft = onLeft
        self.onEditingChange = onEditingChange
        self.onPlay = onPlay
    }

    /// The channel whose info is shown (the focused one, else the first of the list).
    private var shown: Channel? {
        if let focusedChannel, let match = channels.first(where: { $0.id == focusedChannel.id }) { return match }
        return channels.first
    }

    private var editing: Bool { editor != nil }

    /// Rects to draw: the draft while editing, else the saved layout of the current state (nil = automatic).
    private var activeRects: [LiveSection: CGRect]? {
        if let editor { return editor.rects }
        return showChannels ? customChannels : customFocus
    }

    var body: some View {
        ZStack {
            Group {
                if let rects = activeRects {
                    customLayout(rects)
                } else {
                    autoLayout
                }
            }
            // While editing, the overlay is the only thing that can take focus.
            .disabled(controlsLocked)

            if editor != nil {
                LiveLayoutEditorOverlay(
                    editor: Binding(get: { editor ?? LiveLayoutEditor(rects: [:], sections: []) },
                                    set: { editor = $0 }),
                    size: rootSize,
                    onSave: saveEdit,
                    // The overlay's 0.5 s "never got focus" check can fire after the editor was already
                    // closed: ignore it then, or it would re-run endEdit and steal focus back.
                    onCancel: { if editor != nil { endEdit() } },
                    onReset: resetEdit,
                    onReady: { if editor != nil { controlsLocked = true } }
                )
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // Use the full height too: tvOS keeps ~60 pt free at the top by default.
        .ignoresSafeArea(edges: .top)
        .coordinateSpace(name: "liveRoot")
        .onGeometryChange(for: CGSize.self) { proxy in
            proxy.size
        } action: { size in
            rootSize = size
        }
        // Play/Pause anywhere on the screen starts the layout editor (the overlay handles it once open).
        .onChange(of: editing) { _, isEditing in onEditingChange(isEditing) }
        .onPlayPauseCommand(perform: (isPlayerOpen || editing) ? nil : { beginEdit() })
        .onAppear {
            customChannels = LiveLayoutStore.load(showChannels: true)
            customFocus = LiveLayoutStore.load(showChannels: false)
        }
        .task(id: shown?.id) {
            guard let channel = shown, let client = model.client else { return }
            await epg.request(streamID: channel.id, client: client)
        }
        .onChange(of: focus.wrappedValue) { _, newValue in
            guard let newValue, let channel = channels.first(where: { $0.id == newValue }) else { return }
            focusedChannel = channel
            schedulePreview(channel)
        }
        .task(id: previewDetectorKey) {
            guard !DemoMode.isOn, model.playerEngine == .vlc, !isPlayerOpen,
                  let controller = preview, let channel = previewChannel else {
                previewDetector.stop()
                return
            }
            await previewDetector.run(controller: controller, channelID: channel.id, channelName: channel.name) { model.log($0) }
        }
        .onChange(of: isPlayerOpen) { _, open in
            if open {
                // The player's own detector takes over the controller: release it first.
                previewDetector.stop()
                // With a handoff the player uses the preview's controller: keep it alive.
                if openHandoff == nil { stopPreview() } else { previewTask?.cancel() }
            } else if let handoff = openHandoff {
                openHandoff = nil
                // The player borrowed the video view: rebuild the preview's so it goes back in.
                previewEpoch += 1
                // The user may have zapped in the player: the controller plays another channel.
                previewChannel = channels.first(where: { $0.id == handoff.playingID })
                selectLastWatched()
                if let channel = shown { schedulePreview(channel) }
            } else {
                selectLastWatched()
                if let channel = shown { schedulePreview(channel) }
            }
        }
        .onChange(of: upcomingFocus.wrappedValue) { _, newValue in
            // The layout editor takes focus away on purpose: keep the current state meanwhile.
            guard !editing else { return }
            if newValue != nil {
                withAnimation(.easeInOut(duration: 0.25)) { showChannels = false }
            } else if focus.wrappedValue == nil && !showChannels {
                // Focus left "Upcoming" for somewhere else (e.g. the tab bar): show the channels again.
                withAnimation(.easeInOut(duration: 0.25)) { showChannels = true }
            }
        }
        .onDisappear {
            if !isPlayerOpen { stopPreview() }
            // Never leave the editor (and the side menu's catcher) locked when the screen goes away.
            if editor != nil { editor = nil; controlsLocked = false }
            onEditingChange(false)
        }
    }

    // MARK: Layouts

    /// Default layout: channel column, then Upcoming and preview + Now on air sharing the rest.
    private var autoLayout: some View {
        HStack(alignment: .top, spacing: 24) {
            if showChannels {
                measured(channelList, .channels)
                    .frame(width: 480)
                    .transition(.move(edge: .leading).combined(with: .opacity))
            }

            // "Upcoming", the preview and "Now on air" share the rest of the screen with no empty space:
            // the preview is as big as possible (exactly 16:9) while "Now on air" keeps room below it,
            // and "Upcoming" takes whatever width is left.
            GeometryReader { geo in
                let spacing: CGFloat = 24
                let infoMin: CGFloat = 230
                let upcomingMin: CGFloat = 400
                let byWidth = geo.size.width - upcomingMin - spacing
                let byHeight = (geo.size.height - 20 - infoMin) * 16 / 9
                let previewWidth = max(0, min(byWidth, byHeight))
                let previewHeight = previewWidth * 9 / 16

                HStack(alignment: .top, spacing: spacing) {
                    // Right arrow from a channel lands here.
                    measured(upcomingPanel, .upcoming)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)

                    VStack(spacing: 20) {
                        measured(previewPanel, .preview)
                            .frame(width: previewWidth, height: previewHeight)

                        measured(nowOnAirPanel, .nowOnAir)
                            .frame(width: previewWidth)
                            .frame(maxHeight: .infinity)
                    }
                    .frame(width: previewWidth)
                    .frame(maxHeight: .infinity, alignment: .top)
                }
            }
            .padding(.trailing, 40)
        }
        .padding(.top, 40)
        .padding(.bottom, 40)
    }

    /// User layout: every section at its own absolute frame (reference rect scaled to the screen).
    private func customLayout(_ rects: [LiveSection: CGRect]) -> some View {
        ZStack(alignment: .topLeading) {
            if showChannels, rects[.channels] != nil {
                placed(measured(channelList, .channels), .channels, rects)
                    .transition(.opacity)
            }
            placed(measured(upcomingPanel, .upcoming), .upcoming, rects)
            placed(measured(previewPanel, .preview), .preview, rects)
            placed(measured(nowOnAirPanel, .nowOnAir), .nowOnAir, rects)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func placed<V: View>(_ view: V, _ section: LiveSection, _ rects: [LiveSection: CGRect]) -> some View {
        let f = LiveLayoutStore.frame(for: section, rect: rects[section] ?? .zero, in: rootSize)
        return view
            .frame(width: f.width, height: f.height)
            .position(x: f.midX, y: f.midY)
    }

    /// Reports the section's frame in the screen's coordinate space (seed of the editor).
    private func measured<V: View>(_ view: V, _ section: LiveSection) -> some View {
        view.onGeometryChange(for: CGRect.self) { proxy in
            proxy.frame(in: .named("liveRoot"))
        } action: { frame in
            sectionFrames[section] = frame
        }
    }

    private var upcomingPanel: some View {
        UpcomingPanel(channel: shown, focus: upcomingFocus) {
            // Left from the list: bring the channels back and focus the channel that was selected.
            withAnimation(.easeInOut(duration: 0.25)) { showChannels = true }
            if let id = shown?.id {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { focus.wrappedValue = id }
            }
        }
    }

    /// Changes whenever the preview detector has to (re)start or stop.
    private var previewDetectorKey: String {
        "\(previewChannel?.id ?? -1)|\(preview != nil)|\(isPlayerOpen)|\(model.playerEngine == .vlc)"
    }

    private var previewPanel: some View {
        LivePreviewPanel(channel: previewChannel ?? shown, controller: preview, epoch: previewEpoch,
                         adLowered: previewDetector.isLowered, adPercent: previewDetector.loweredPercent)
            .onGeometryChange(for: CGRect.self) { proxy in
                proxy.frame(in: .global)
            } action: { frame in
                previewFrame = frame
            }
    }

    private var nowOnAirPanel: some View {
        NowOnAirPanel(channel: shown)
    }

    // MARK: Layout editor

    private func beginEdit() {
        guard rootSize.width > 0, rootSize.height > 0 else { return }
        let sections = LiveSection.sections(showChannels: showChannels)
        let rects = activeRects ?? LiveLayoutStore.seed(showChannels: showChannels, frames: sectionFrames, size: rootSize)
        channelFocusBeforeEdit = focus.wrappedValue
        upcomingFocusBeforeEdit = upcomingFocus.wrappedValue
        editor = LiveLayoutEditor(rects: rects, sections: sections)
    }

    /// Play/Pause: keep the draft as the saved layout of the current state.
    private func saveEdit() {
        guard let editor else { return }
        LiveLayoutStore.save(editor.rects, showChannels: showChannels)
        if showChannels { customChannels = editor.rects } else { customFocus = editor.rects }
        endEdit()
    }

    /// "Reset layout": forget the saved layout of the current state (back to the automatic one).
    private func resetEdit() {
        LiveLayoutStore.clear(showChannels: showChannels)
        if showChannels { customChannels = nil } else { customFocus = nil }
        endEdit()
    }

    /// Closes the editor (Back cancels: the saved layout was never touched) and gives focus back.
    private func endEdit() {
        controlsLocked = false
        editor = nil
        let inUpcoming = !showChannels
        let upcomingRow = upcomingFocusBeforeEdit ?? 0
        let channelID = channelFocusBeforeEdit ?? shown?.id
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
            guard editor == nil else { return }
            if inUpcoming {
                upcomingFocus.wrappedValue = upcomingRow
            } else if let channelID {
                focus.wrappedValue = channelID
            }
        }
    }

    private var channelList: some View {
        ScrollViewReader { proxy in
        ScrollView {
            LazyVStack(spacing: 14) {
                ForEach(Array(channels.enumerated()), id: \.element.id) { index, channel in
                    LiveChannelCard(channel: channel, position: index + 1, focus: focus) {
                        let handoff = makeHandoff(for: channel)
                        openHandoff = handoff
                        onPlay(index, handoff)
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 20)
        }
        .onAppear {
            // Coming back from "Upcoming": start on the channel that was selected.
            if let id = shown?.id { proxy.scrollTo(id, anchor: .center) }
        }
        .onChange(of: scrollTarget) { _, id in
            guard let id else { return }
            proxy.scrollTo(id, anchor: .center)
            // The row exists once scrolled into view (lazy list): then give it focus.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                focus.wrappedValue = id
                scrollTarget = nil
            }
        }
        }
        // Left on any channel opens the side menu, right goes to the "Upcoming" list,
        // whatever the channel's position in the list.
        .onMoveCommand { direction in
            switch direction {
            case .left: onLeft()
            case .right:
                // No programme rows to land on: stay on the channel. Otherwise the channel column would
                // slide away and leave nothing focusable.
                guard let id = shown?.id, !epg.upcoming(for: id, after: Date(), limit: 1).isEmpty else { break }
                DispatchQueue.main.async { upcomingFocus.wrappedValue = 0 }
            default: break
            }
        }
    }

    // MARK: Preview control

    private func schedulePreview(_ channel: Channel) {
        previewTask?.cancel()
        guard !isPlayerOpen else { return }
        previewTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 800_000_000)
            if Task.isCancelled || isPlayerOpen { return }
            startPreview(channel)
        }
    }

    private func startPreview(_ channel: Channel) {
        if previewChannel?.id == channel.id, preview != nil { return }
        guard let url = model.client?.streamURL(for: channel, format: .ts) else { return }
        let controller = preview ?? VLCController()
        preview = controller
        previewChannel = channel
        controller.load(url)
    }

    /// The preview can zoom into the player only when it is already playing this very channel (VLC engine).
    private func makeHandoff(for channel: Channel) -> LiveHandoff? {
        guard model.playerEngine == .vlc,
              let controller = preview,
              previewChannel?.id == channel.id,
              previewFrame.width > 0, previewFrame.height > 0 else { return nil }
        if case .ended = controller.status { return nil }
        return LiveHandoff(controller: controller, channelID: channel.id, frame: previewFrame) {
            // Player is about to close: put the video view back into the preview.
            previewEpoch += 1
        }
    }

    /// After the full-screen player closes: select the channel last watched there (the user may
    /// have zapped with up/down), showing the channel list if "Upcoming" had it hidden.
    private func selectLastWatched() {
        guard let id = LastLivePlay.channelID, channels.contains(where: { $0.id == id }) else { return }
        if let channel = channels.first(where: { $0.id == id }) { focusedChannel = channel }
        if !showChannels { withAnimation(.easeInOut(duration: 0.25)) { showChannels = true } }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { scrollTarget = id }
    }

    private func stopPreview() {
        previewTask?.cancel()
        previewTask = nil
        previewDetector.stop()
        preview?.shutdown()
        preview = nil
        previewChannel = nil
    }
}

// MARK: - Channel card

struct LiveChannelCard: View {
    let channel: Channel
    var position: Int? = nil
    let focus: FocusState<Int?>.Binding
    let onPlay: () -> Void

    @Environment(AppModel.self) private var model
    @Environment(EPGStore.self) private var epg
    /// True when the card is too narrow for text (channel column shrunk in the layout editor): logo only.
    @State private var logoOnly = false

    var body: some View {
        let isFavorite = model.isFavorite(channel)
        Button(action: onPlay) {
            HStack(spacing: 0) {
                ChannelLogo(url: channel.iconURLValue)
                    .frame(width: 110, height: 60)
                    .frame(width: 130)
                    .frame(maxWidth: logoOnly ? .infinity : 130)

                if !logoOnly {
                    TimelineView(.periodic(from: .now, by: 30)) { context in
                        info(at: context.date)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.trailing, 16)
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: 135)
            .onGeometryChange(for: CGFloat.self) { proxy in
                proxy.size.width
            } action: { width in
                let narrow = width < 280
                if narrow != logoOnly { logoOnly = narrow }
            }
        }
        .buttonStyle(LiveCardButtonStyle())
        .focused(focus, equals: channel.id)
        .accessibilityIdentifier("channel.\(channel.id)")
        .task {
            guard let client = model.client else { return }
            await epg.request(streamID: channel.id, client: client)
        }
        .contextMenu {
            Button {
                model.toggleFavorite(channel)
            } label: {
                if isFavorite {
                    Label(tr("Remove from Favorites", "Retirer des favoris"), systemImage: "star.slash")
                } else {
                    Label(tr("Add to Favorites", "Ajouter aux favoris"), systemImage: "star")
                }
            }
        }
    }

    private func info(at date: Date) -> some View {
        let now = epg.current(for: channel.id, at: date)
        return VStack(alignment: .leading, spacing: 4) {
            Text((position.map { "\($0)  " } ?? "") + channel.name.uppercased())
                .font(.system(size: 26, weight: .bold))
                .lineLimit(1)

            HStack(spacing: 8) {
                QualityBadge(text: LiveStyle.quality(for: channel.name))
                Text(now?.title ?? " ")
                    .font(.system(size: 20))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Text(now.map { LiveStyle.range($0) } ?? " ")
                .font(.system(size: 20))
                .foregroundStyle(.secondary)
                .lineLimit(1)

            LiveProgressBar(value: now?.progress(at: date) ?? 0, visible: now != nil)
                .padding(.top, 2)
        }
    }
}

struct QualityBadge: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: 14, weight: .bold))
            .foregroundStyle(.white.opacity(0.85))
            .padding(.horizontal, 6)
            .padding(.vertical, 1)
            .overlay(RoundedRectangle(cornerRadius: 4).stroke(Color.white.opacity(0.6), lineWidth: 1.5))
    }
}

struct LiveProgressBar: View {
    let value: Double
    var visible: Bool = true

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.25))
                if visible {
                    Capsule()
                        .fill(LiveStyle.accent)
                        .frame(width: proxy.size.width * CGFloat(min(max(value, 0), 1)))
                }
            }
        }
        .frame(height: 6)
    }
}

struct LiveCardButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        LiveCardBody(configuration: configuration)
    }
}

private struct LiveCardBody: View {
    let configuration: ButtonStyleConfiguration
    @Environment(\.isFocused) private var isFocused

    var body: some View {
        configuration.label
            .foregroundStyle(.white)
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.white.opacity(0.07)))
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(Color.white, lineWidth: isFocused ? 3 : 0)
            )
            .scaleEffect(isFocused ? 1.03 : 1)
            .animation(.easeOut(duration: 0.15), value: isFocused)
    }
}

// MARK: - Preview

struct LivePreviewPanel: View {
    let channel: Channel?
    let controller: VLCController?
    /// Changing it rebuilds the video view, taking VLC's view back after the player used it.
    var epoch: Int = 0
    /// True while the ad detector has lowered the volume (small pill at the top right).
    var adLowered = false
    var adPercent = 0

    var body: some View {
        ZStack {
            Color.black
            if let controller {
                VLCVideoView(controller: controller)
                    .id(epoch)
                PreviewOverlay(controller: controller, channel: channel)
            } else {
                if let channel {
                    ChannelLogo(url: channel.iconURLValue)
                        .frame(width: 260, height: 160)
                        .opacity(0.35)
                }
                ProgressView()
                    .scaleEffect(1.5)
            }
        }
        .overlay(alignment: .topTrailing) {
            if controller != nil && adLowered {
                Text(adPercent >= 100
                     ? tr("🔇 Muted · Ad", "🔇 Muet · Pub")
                     : tr("🔉 −\(adPercent)% · Ad", "🔉 −\(adPercent) % · Pub"))
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 5)
                    .background(Capsule().fill(Color.black.opacity(0.6)))
                    .padding(14)
                    .transition(.opacity)
                    .allowsHitTesting(false)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}

private struct PreviewOverlay: View {
    let controller: VLCController
    let channel: Channel?

    var body: some View {
        let status = controller.status
        ZStack(alignment: .topLeading) {
            switch status {
            case .playing:
                Color.clear
            case .ended:
                ZStack {
                    Color.black
                    VStack(spacing: 18) {
                        ChannelLogo(url: channel?.iconURLValue)
                            .frame(width: 320, height: 190)
                        Text(tr("Preview unavailable", "Aperçu indisponible"))
                            .font(.system(size: 26, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.7))
                    }
                }
            case .idle, .loading:
                ZStack {
                    Color.black
                    ProgressView().scaleEffect(1.5)
                }
            }

            TimelineView(.periodic(from: .now, by: 1)) { _ in
                badges(playing: status == .playing)
            }
            .padding(18)
        }
    }

    @ViewBuilder
    private func badges(playing: Bool) -> some View {
        HStack(spacing: 10) {
            Text("● LIVE")
                .font(.system(size: 18, weight: .heavy))
                .foregroundStyle(.white)
                .padding(.horizontal, 12)
                .padding(.vertical, 5)
                .background(Capsule().fill(Color.red))

            if playing {
                let height = controller.videoSize.height
                if height > 0 {
                    badge(height >= 2000 ? "4K" : (height >= 1000 ? "FHD" : (height >= 700 ? "HD" : "SD")))
                }
                if let fps = controller.frameRate {
                    badge("\(Int(fps.rounded())) FPS")
                }
            }
        }
    }

    private func badge(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 18, weight: .bold))
            .foregroundStyle(.white)
            .padding(.horizontal, 12)
            .padding(.vertical, 5)
            .background(Capsule().fill(Color.black.opacity(0.65)))
    }
}

// MARK: - Now on air

struct NowOnAirPanel: View {
    let channel: Channel?

    @Environment(AppModel.self) private var model
    @Environment(EPGStore.self) private var epg

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { context in
            content(at: context.date)
        }
        .padding(22)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color.white.opacity(0.06)))
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    @ViewBuilder
    private func content(at date: Date) -> some View {
        let entry = channel.flatMap { epg.current(for: $0.id, at: date) }
        let hasArchive = channel?.tvArchive == true

        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                RoundedRectangle(cornerRadius: 3)
                    .fill(LiveStyle.accent)
                    .frame(width: 6, height: 26)
                Text(tr("NOW ON AIR", "EN ONDES"))
                    .font(.system(size: 22, weight: .bold))
            }

            if let entry {
                Text(entry.title)
                    .font(.system(size: 34, weight: .bold))
                    .lineLimit(1)
                if !entry.detail.isEmpty {
                    Text(entry.detail)
                        .font(.system(size: 18))
                        .foregroundStyle(.white.opacity(0.7))
                        .lineLimit(3)
                }
                HStack(spacing: 10) {
                    InfoChip(icon: "clock", caption: tr("Time", "Heure"), value: LiveStyle.range(entry))
                    InfoChip(icon: "hourglass", caption: tr("Duration", "Durée"), value: LiveStyle.minutesText(entry))
                    InfoChip(icon: "clock.arrow.circlepath", caption: tr("Catch-up", "Rattrapage"), value: LiveStyle.available(hasArchive))
                }
            } else {
                Text(channel?.name ?? " ")
                    .font(.system(size: 34, weight: .bold))
                    .lineLimit(1)
                Text(tr("No program information", "Aucune information sur le programme"))
                    .font(.system(size: 18))
                    .foregroundStyle(.white.opacity(0.7))
            }

            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

struct InfoChip: View {
    let icon: String
    let caption: String
    let value: String

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 20))
                .foregroundStyle(LiveStyle.accent)
            VStack(alignment: .leading, spacing: 0) {
                Text(caption)
                    .font(.system(size: 14))
                    .foregroundStyle(.white.opacity(0.55))
                Text(value)
                    .font(.system(size: 18, weight: .semibold))
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.white.opacity(0.08)))
    }
}

struct FunctionChip: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: 16, weight: .medium))
            .lineLimit(1)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.white.opacity(0.08)))
    }
}

// MARK: - Upcoming

struct UpcomingPanel: View {
    let channel: Channel?
    let focus: FocusState<Int?>.Binding
    var onLeft: () -> Void = {}

    @Environment(EPGStore.self) private var epg

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { context in
            content(at: context.date)
        }
        .padding(22)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color.white.opacity(0.06)))
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .focusSection()
    }

    @ViewBuilder
    private func content(at date: Date) -> some View {
        let list = channel.map { epg.upcoming(for: $0.id, after: date, limit: 40) } ?? []

        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                RoundedRectangle(cornerRadius: 3)
                    .fill(LiveStyle.accent)
                    .frame(width: 6, height: 26)
                Text(tr("UPCOMING", "À VENIR"))
                    .font(.system(size: 22, weight: .bold))
            }
            .padding(.bottom, 2)

            if list.isEmpty {
                Text(tr("No program information", "Aucune information sur le programme"))
                    .font(.system(size: 18))
                    .foregroundStyle(.white.opacity(0.6))
            }

            // Scrollable with up/down once a row has focus (right arrow from a channel).
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(Array(list.enumerated()), id: \.element.id) { index, entry in
                        Button {} label: {
                            HStack(spacing: 12) {
                                VStack(alignment: .leading, spacing: 0) {
                                    Text(LiveStyle.dayLabel(entry.start))
                                        .font(.system(size: 13, weight: .bold))
                                        .foregroundStyle(LiveStyle.accent)
                                        .lineLimit(1)
                                    Text(LiveStyle.time(entry.start))
                                        .font(.system(size: 20, weight: .bold))
                                }
                                .frame(width: 110, alignment: .leading)

                                Text(entry.title)
                                    .font(.system(size: 20, weight: .bold))
                                    .lineLimit(1)

                                Spacer(minLength: 8)

                                Text(LiveStyle.minutesText(entry))
                                    .font(.system(size: 17))
                                    .opacity(0.7)
                                    .lineLimit(1)
                            }
                        }
                        .buttonStyle(UpcomingRowStyle())
                        .focused(focus, equals: index)
                        .accessibilityIdentifier("upcoming.\(index)")
                    }
                }
                .padding(.vertical, 4)
                .padding(.horizontal, 6)
            }
            .scrollClipDisabled()
            .onMoveCommand { direction in
                if direction == .left { onLeft() }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

/// Row of the "Upcoming" list: dark normally, white with dark text when focused.
private struct UpcomingRowStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        UpcomingRowBody(configuration: configuration)
    }
}

private struct UpcomingRowBody: View {
    let configuration: ButtonStyleConfiguration
    @Environment(\.isFocused) private var isFocused

    var body: some View {
        configuration.label
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .foregroundStyle(isFocused ? Color.black : Color.white)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(isFocused ? Color.white : Color.white.opacity(0.06))
            )
            .scaleEffect(isFocused ? 1.02 : 1)
            .animation(.easeOut(duration: 0.15), value: isFocused)
    }
}
