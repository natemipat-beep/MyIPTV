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

/// Focusable windows of the Live TV screen that LiveTVScreen tracks itself.
private enum LiveWindow: Hashable {
    case preview, nowOnAir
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
    /// Told when the preview, "Now on air" or a details sheet owns focus (the focus states that
    /// the host cannot see through `focus` and `upcomingFocus`).
    var onWindowFocusChange: (Bool) -> Void = { _ in }

    @Environment(AppModel.self) private var model
    @Environment(EPGStore.self) private var epg

    @State private var focusedChannel: Channel?
    /// Preview / "Now on air" focus.
    @FocusState private var windowFocus: LiveWindow?
    /// Last focused "Upcoming" row, and the one to go back to from the preview or "Now on air".
    @State private var lastUpcomingRow = 0
    @State private var returnRow = 0
    /// Set right after the player closed, so a restored window focus does not hide the channels again.
    @State private var returningToChannels = false
    /// Details sheet (OK on "Now on air" or on an "Upcoming" row).
    @State private var detail: LiveDetail?
    /// True from the sheet's opening until focus is back on the screen.
    @State private var detailOpen = false
    /// Upcoming row the sheet was opened from (nil = "Now on air").
    @State private var detailRow: Int?
    @State private var detailChannel: Channel?
    @State private var watchLiveAfterDetail = false
    /// True while a catch-up stream plays from the sheet: the preview must stay stopped.
    @State private var catchUpActive = false
    /// False while "Upcoming", the preview or "Now on air" has focus: the channel column slides away
    /// and the preview grows.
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
    /// Text size of each section, set in the layout editor (none = 100%).
    @State private var textScales: [LiveSection: CGFloat] = LiveLayoutStore.loadTextScales()
    /// Size of the screen area and frames of the sections, in the "liveRoot" coordinate space.
    @State private var rootSize: CGSize = .zero
    @State private var sectionFrames: [LiveSection: CGRect] = [:]
    /// Non-nil while the layout editor is open (holds the draft).
    @State private var editor: LiveLayoutEditor?
    /// True once the editor owns focus: channel cards and Upcoming rows can no longer take it.
    @State private var controlsLocked = false
    @State private var channelFocusBeforeEdit: Int?
    @State private var upcomingFocusBeforeEdit: Int?
    @State private var windowFocusBeforeEdit: LiveWindow?

    init(channels: [Channel], focus: FocusState<Int?>.Binding, upcomingFocus: FocusState<Int?>.Binding,
         isPlayerOpen: Bool, onLeft: @escaping () -> Void = {},
         onEditingChange: @escaping (Bool) -> Void = { _ in },
         onWindowFocusChange: @escaping (Bool) -> Void = { _ in }, onPlay: @escaping (Int, LiveHandoff?) -> Void) {
        self.channels = channels
        self.focus = focus
        self.upcomingFocus = upcomingFocus
        self.isPlayerOpen = isPlayerOpen
        self.onLeft = onLeft
        self.onEditingChange = onEditingChange
        self.onWindowFocusChange = onWindowFocusChange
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
            textScales = LiveLayoutStore.loadTextScales()
            // Opened from the side menu, which keeps the focus: play the channel shown without waiting for a card
            // to be focused.
            if preview == nil, let channel = shown { schedulePreview(channel) }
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
            if let newValue { lastUpcomingRow = newValue }
            rightSideFocusChanged()
        }
        .onChange(of: windowFocus) { _, newValue in
            if newValue != nil { returnRow = lastUpcomingRow }
            onWindowFocusChange(newValue != nil || detailOpen)
            rightSideFocusChanged()
        }
        .onChange(of: shown?.id) { _, _ in
            lastUpcomingRow = 0
            returnRow = 0
            // No card focused yet and the list changed: the preview follows its first channel.
            if focusedChannel == nil, let channel = shown { schedulePreview(channel) }
        }
        .fullScreenCover(item: $detail, onDismiss: detailDismissed) { item in detailSheet(item) }
        .onDisappear {
            // The details sheet covering the screen is not "leaving" it.
            if !isPlayerOpen && !detailOpen {
                stopPreview()
                onWindowFocusChange(false)
            }
            // Never leave the editor (and the side menu's catcher) locked when the screen goes away.
            if editor != nil { editor = nil; controlsLocked = false }
            onEditingChange(false)
            onWindowFocusChange(false)
        }
    }

    // MARK: Focus between the windows

    /// True when "Upcoming", the preview or "Now on air" has focus.
    private var rightSideFocused: Bool { upcomingFocus.wrappedValue != nil || windowFocus != nil }

    /// Off: "Upcoming" and the other windows keep their place when they get focus.
    private static let hidesChannelsWhenRightFocused = false

    /// Hides the channel column while a window on the right has focus, shows it again otherwise.
    private func rightSideFocusChanged() {
        // The layout editor, the player and the sheet take focus away on purpose: keep the current state.
        guard !editing, !isPlayerOpen, !detailOpen else { return }
        if rightSideFocused {
            // The user wants the layout to stay put: the channel column no longer slides away.
            guard Self.hidesChannelsWhenRightFocused else { return }
            if showChannels && !returningToChannels {
                withAnimation(.easeInOut(duration: 0.25)) { showChannels = false }
            }
        } else if focus.wrappedValue == nil && !showChannels {
            // Focus left for somewhere else (e.g. the side menu): show the channels again.
            // Delayed: moving between two windows can report "no focus" for a moment.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                guard !editing, !detailOpen, !rightSideFocused, focus.wrappedValue == nil, !showChannels else { return }
                withAnimation(.easeInOut(duration: 0.25)) { showChannels = true }
            }
        }
    }

    private func focusWindow(_ window: LiveWindow) {
        DispatchQueue.main.async { windowFocus = window }
        // Hiding the channel column can rebuild the layout and drop focus: ask once more.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
            guard !editing, !detailOpen, !rightSideFocused, focus.wrappedValue == nil, !showChannels else { return }
            windowFocus = window
        }
    }

    /// Brings the channel column back and focuses the selected channel.
    private func returnToChannels() {
        withAnimation(.easeInOut(duration: 0.25)) { showChannels = true }
        if let id = shown?.id {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { focus.wrappedValue = id }
        }
    }

    private var upcomingCount: Int {
        shown.map { epg.upcoming(for: $0.id, after: Date(), limit: 40).count } ?? 0
    }

    private func focusUpcoming(row: Int) {
        let row = min(max(row, 0), max(upcomingCount - 1, 0))
        DispatchQueue.main.async { upcomingFocus.wrappedValue = row }
    }

    /// Left or right from any section: goes to the nearest one on that side of the layout on screen
    /// (the automatic one or the user's own). Nothing further left: the side menu opens.
    /// `inTopHalf`: where the focused row is, to choose between two sections one above the other.
    private func moveFocus(from section: LiveSection, _ direction: MoveCommandDirection, inTopHalf: Bool? = nil) {
        guard direction == .left || direction == .right else { return }
        guard let target = neighbour(of: section, onRight: direction == .right, inTopHalf: inTopHalf) else {
            if direction == .left { onLeft() }
            return
        }
        switch target {
        case .channels: returnToChannels()
        case .upcoming: focusUpcoming(row: section == .channels ? 0 : returnRow)
        case .preview: focusWindow(.preview)
        case .nowOnAir: focusWindow(.nowOnAir)
        }
    }

    private func neighbour(of section: LiveSection, onRight: Bool, inTopHalf: Bool?) -> LiveSection? {
        let rects = activeRects ?? LiveLayoutStore.seed(showChannels: showChannels, frames: sectionFrames, size: rootSize)
        guard let from = rects[section] else { return nil }

        func gap(_ r: CGRect) -> CGFloat { max(onRight ? r.minX - from.maxX : from.minX - r.maxX, 0) }
        var candidates = LiveSection.sections(showChannels: showChannels).filter { other in
            guard other != section, let r = rects[other] else { return false }
            // An empty list cannot take focus.
            if other == .upcoming && upcomingCount == 0 { return false }
            return onRight ? r.midX > from.maxX : r.midX < from.minX
        }
        // Sections at the same height first.
        let level = candidates.filter { other in
            guard let r = rects[other] else { return false }
            return r.minY < from.maxY && r.maxY > from.minY
        }
        if !level.isEmpty { candidates = level }

        // The nearest column; it can hold several sections (the preview above "Now on air").
        let gaps = candidates.compactMap { other in rects[other].map { gap($0) } }
        guard let nearest = gaps.min() else { return nil }
        let column = candidates.filter { other in
            guard let r = rects[other] else { return false }
            return gap(r) <= nearest + 80
        }
        // From the channel list the preview wins, whatever the position of the card.
        if section == .channels && column.contains(.preview) { return .preview }

        var y = from.midY
        if let inTopHalf { y = from.minY + from.height * (inTopHalf ? 0.25 : 0.75) }
        func distance(_ other: LiveSection) -> CGFloat {
            guard let r = rects[other] else { return .greatestFiniteMagnitude }
            return max(r.minY - y, y - r.maxY, 0)
        }
        return column.min { distance($0) < distance($1) }
    }

    /// Up/down on the preview: previous/next channel, focus staying on the preview.
    private func zapPreview(by step: Int) {
        guard channels.count > 1, let current = shown,
              let index = channels.firstIndex(where: { $0.id == current.id }) else { return }
        let channel = channels[(index + step + channels.count) % channels.count]
        focusedChannel = channel
        returnRow = 0
        lastUpcomingRow = 0
        schedulePreview(channel)
        // In a custom layout the focus engine may have moved away on the same press.
        DispatchQueue.main.async {
            if !editing && windowFocus != .preview { windowFocus = .preview }
        }
    }

    /// Opens the channel in full screen (same as OK on its card).
    private func play(_ channel: Channel) {
        guard let index = channels.firstIndex(where: { $0.id == channel.id }) else { return }
        let handoff = makeHandoff(for: channel)
        openHandoff = handoff
        onPlay(index, handoff)
    }

    // MARK: Details sheet

    private func openDetail(_ entry: EPGEntry, row: Int?) {
        guard let channel = shown else { return }
        var catchUpURL: URL?
        if row == nil, channel.tvArchive == true, entry.start <= Date() {
            catchUpURL = model.client?.timeshiftURL(for: channel, start: entry.start,
                                                    durationMinutes: max(LiveStyle.minutes(entry), 1))
        }
        detailRow = row
        detailChannel = channel
        watchLiveAfterDetail = false
        detailOpen = true
        onWindowFocusChange(true)
        detail = LiveDetail(entry: entry, isUpcoming: row != nil, catchUpURL: catchUpURL)
    }

    private func detailSheet(_ item: LiveDetail) -> some View {
        LiveDetailSheet(detail: item,
                        onWatchLive: {
                            watchLiveAfterDetail = true
                            detail = nil
                        },
                        onPlayCatchUp: {
                            // Providers often allow one stream only, and two soundtracks would mix.
                            catchUpActive = true
                            stopPreview()
                        })
    }

    private func detailDismissed() {
        catchUpActive = false
        if watchLiveAfterDetail, let channel = detailChannel {
            watchLiveAfterDetail = false
            detailOpen = false
            onWindowFocusChange(windowFocus != nil)
            play(channel)
            return
        }
        // A catch-up stream stopped the preview: start it again.
        if preview == nil, let channel = shown { schedulePreview(channel) }
        let row = detailRow
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
            // The system normally restores focus by itself.
            if !rightSideFocused && focus.wrappedValue == nil {
                if let row { upcomingFocus.wrappedValue = row } else { windowFocus = .nowOnAir }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                detailOpen = false
                onWindowFocusChange(windowFocus != nil)
                rightSideFocusChanged()
            }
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
                        measured(previewWindow, .preview)
                            .frame(width: previewWidth, height: previewHeight)

                        measured(nowOnAirWindow, .nowOnAir)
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
            placed(measured(previewWindow, .preview), .preview, rects)
            placed(measured(nowOnAirWindow, .nowOnAir), .nowOnAir, rects)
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
        .environment(\.liveTextScale, (editor?.scales ?? textScales)[section] ?? 1)
    }

    private var upcomingPanel: some View {
        UpcomingPanel(channel: shown, focus: upcomingFocus,
                      // Between the preview and "Now on air", the row's height decides.
                      onMove: { direction, inTopHalf in moveFocus(from: .upcoming, direction, inTopHalf: inTopHalf) },
                      onSelect: { entry, row in openDetail(entry, row: row) })
    }

    /// The preview as a focusable window: OK = full screen, up/down = zap, left/right = next section.
    private var previewWindow: some View {
        Button {
            if let channel = shown { play(channel) }
        } label: {
            previewPanel
        }
        .buttonStyle(LiveWindowButtonStyle())
        .focused($windowFocus, equals: .preview)
        .focusEffectDisabled()
        .onMoveCommand { direction in
            switch direction {
            case .left, .right: moveFocus(from: .preview, direction)
            case .up: zapPreview(by: -1)
            case .down: zapPreview(by: 1)
            default: break
            }
        }
        .accessibilityIdentifier("live.preview")
    }

    /// "Now on air" as a focusable window: OK = details, up = preview, left/right = next section.
    private var nowOnAirWindow: some View {
        Button {
            if let channel = shown, let entry = epg.current(for: channel.id) { openDetail(entry, row: nil) }
        } label: {
            nowOnAirPanel
        }
        .buttonStyle(LiveWindowButtonStyle())
        .focused($windowFocus, equals: .nowOnAir)
        .focusEffectDisabled()
        // Down on the preview zaps: the focus engine must not move here instead.
        .disabled(windowFocus == .preview)
        .onMoveCommand { direction in
            switch direction {
            case .up: focusWindow(.preview)
            case .left, .right: moveFocus(from: .nowOnAir, direction)
            default: break
            }
        }
        .accessibilityIdentifier("live.nowOnAir")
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
        windowFocusBeforeEdit = windowFocus
        editor = LiveLayoutEditor(rects: rects, sections: sections, scales: textScales)
    }

    /// Play/Pause: keep the draft as the saved layout of the current state.
    private func saveEdit() {
        guard let editor else { return }
        let rects = LiveLayoutStore.alignTops(editor.rects)
        LiveLayoutStore.save(rects, showChannels: showChannels)
        LiveLayoutStore.saveTextScales(editor.scales)
        textScales = editor.scales
        if showChannels { customChannels = rects } else { customFocus = rects }
        endEdit()
    }

    /// "Reset layout": forget the saved layout of the current state (back to the automatic one).
    private func resetEdit() {
        LiveLayoutStore.clear(showChannels: showChannels)
        LiveLayoutStore.saveTextScales([:])
        textScales = [:]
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
        let window = windowFocusBeforeEdit
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
            guard editor == nil else { return }
            if let window {
                windowFocus = window
            } else if inUpcoming {
                upcomingFocus.wrappedValue = upcomingRow
            } else if let channelID {
                focus.wrappedValue = channelID
            }
        }
    }

    /// Width of the channel column on screen (480 in the automatic layout).
    private var channelColumnWidth: CGFloat {
        guard rootSize.width > 0, let rect = activeRects?[.channels] else { return 480 }
        return LiveLayoutStore.frame(for: .channels, rect: rect, in: rootSize).width
    }

    private var channelList: some View {
        // A small column wastes no room: thinner margins and smaller logo cards, so more channels fit.
        let columnWidth = channelColumnWidth
        let margin: CGFloat = columnWidth < 200 ? 8 : 16
        let cardWidth = max(columnWidth - 2 * margin, 40)
        return ScrollViewReader { proxy in
        ScrollView {
            LazyVStack(spacing: columnWidth < 200 ? 8 : 14) {
                ForEach(Array(channels.enumerated()), id: \.element.id) { index, channel in
                    LiveChannelCard(channel: channel, position: index + 1, width: cardWidth, focus: focus) {
                        let handoff = makeHandoff(for: channel)
                        openHandoff = handoff
                        onPlay(index, handoff)
                    }
                }
            }
            .padding(.horizontal, margin)
            .padding(.top, 6)
            .padding(.bottom, 20)
        }
        // The first card starts at the very top of the section, level with the preview; the 6 points
        // above it only leave room for the selected card, which is slightly bigger.
        .padding(.top, -6)
        .onAppear {
            // Coming back from "Upcoming": start on the channel that was selected.
            if let id = shown?.id { proxy.scrollTo(id, anchor: .center) }
        }
        // Zapping from the preview: follow the selection without taking focus.
        .onChange(of: shown?.id) { _, id in
            guard focus.wrappedValue == nil, let id else { return }
            proxy.scrollTo(id, anchor: .center)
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
        // Left and right follow the layout, whatever the channel's position in the list
        // (left opens the side menu when the channels are on the left edge).
        .onMoveCommand { direction in moveFocus(from: .channels, direction) }
    }

    // MARK: Preview control

    private func schedulePreview(_ channel: Channel) {
        previewTask?.cancel()
        guard !isPlayerOpen, !catchUpActive else { return }
        // Sleep timer just stopped playback: keep the preview silent until the user moves again.
        if SleepTimer.justFired {
            stopPreview()
            previewChannel = nil   // so the next move by the user reloads it
            return
        }
        previewTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 800_000_000)
            if Task.isCancelled || isPlayerOpen || catchUpActive { return }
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
        // The system may have restored focus to the preview (OK on it opened the player): drop it.
        returningToChannels = true
        windowFocus = nil
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { returningToChannels = false }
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
    /// Width of the card; the logo and the height follow it when there is no room for text.
    let width: CGFloat
    let focus: FocusState<Int?>.Binding
    let onPlay: () -> Void

    /// Text size of the section (layout editor).
    @Environment(\.liveTextScale) private var textScale

    @Environment(AppModel.self) private var model
    @Environment(EPGStore.self) private var epg
    /// True when the card is too narrow for text (channel column shrunk in the layout editor): logo only.
    private var logoOnly: Bool { width < 280 }

    /// Space for the logo: tall enough for square logos to look as big as wide ones.
    private var logoSize: CGSize {
        let w = logoOnly ? min(max(width - 12, 28), 160) : 110
        return CGSize(width: w, height: w * 0.75)
    }

    private var cardHeight: CGFloat {
        logoOnly ? min(max(logoSize.width * 0.82, logoSize.width * 0.55 + 18), 135) : 135 * textScale
    }

    var body: some View {
        let isFavorite = model.isFavorite(channel)
        Button(action: onPlay) {
            HStack(spacing: 0) {
                FixedChannelLogo(url: channel.iconURLValue, size: logoSize)
                    // Drawn anew when the card changes size (the side menu opens or closes, layout editor),
                    // instead of being animated from the former size.
                    .id(logoSize.width)
                    .transition(.identity)
                    .frame(minWidth: logoOnly ? nil : 130, maxWidth: logoOnly ? .infinity : 130)

                if !logoOnly {
                    TimelineView(.periodic(from: .now, by: 30)) { context in
                        FocusReader { isFocused in
                            info(at: context.date, isFocused: isFocused)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.trailing, 16)
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: cardHeight)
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

    private func info(at date: Date, isFocused: Bool) -> some View {
        let now = epg.current(for: channel.id, at: date)
        return VStack(alignment: .leading, spacing: 4) {
            MarqueeText(text: (position.map { "\($0)  " } ?? "") + channel.name.uppercased(),
                        font: .system(size: 26 * textScale, weight: .bold), isActive: isFocused)

            HStack(spacing: 8) {
                QualityBadge(text: LiveStyle.quality(for: channel.name))
                MarqueeText(text: now?.title ?? " ", font: .system(size: 20 * textScale), isActive: isFocused)
                    .foregroundStyle(.secondary)
            }

            Text(now.map { LiveStyle.range($0) } ?? " ")
                .font(.system(size: 20 * textScale))
                .foregroundStyle(.secondary)
                .lineLimit(1)

            LiveProgressBar(value: now?.progress(at: date) ?? 0, visible: now != nil)
                .padding(.top, 2)
        }
    }
}

struct QualityBadge: View {
    let text: String

    /// Text size of the section (layout editor).
    @Environment(\.liveTextScale) private var textScale

    var body: some View {
        Text(text)
            .font(.system(size: 14 * textScale, weight: .bold))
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

    /// Text size of the section (layout editor).
    @Environment(\.liveTextScale) private var textScale

    @Environment(AppModel.self) private var model
    @Environment(EPGStore.self) private var epg
    /// Much wider than tall (layout editor): the badges share the title's row, the description gets the rest.
    @State private var isWide = false

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { context in
            content(at: context.date)
        }
        .padding(22)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color.white.opacity(0.06)))
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .onGeometryChange(for: Bool.self) { proxy in
            proxy.size.width >= 900 && proxy.size.width >= proxy.size.height * 2.5
        } action: { wide in
            isWide = wide
        }
    }

    private func badges(_ entry: EPGEntry, hasArchive: Bool) -> some View {
        HStack(spacing: 10) {
            InfoChip(icon: "clock", caption: tr("Time", "Heure"), value: LiveStyle.range(entry))
            InfoChip(icon: "hourglass", caption: tr("Duration", "Durée"), value: LiveStyle.minutesText(entry))
            InfoChip(icon: "clock.arrow.circlepath", caption: tr("Catch-up", "Rattrapage"), value: LiveStyle.available(hasArchive))
        }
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
                    .font(.system(size: 22 * textScale, weight: .bold))
            }

            if let entry {
                if isWide {
                    HStack(spacing: 24) {
                        // Less room for the title here: a long one scrolls while the window is selected.
                        FocusReader { isFocused in
                            MarqueeText(text: entry.title, font: .system(size: 34 * textScale, weight: .bold),
                                        isActive: isFocused)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        badges(entry, hasArchive: hasArchive)
                            .fixedSize()
                    }
                } else {
                    Text(entry.title)
                        .font(.system(size: 34 * textScale, weight: .bold))
                        .lineLimit(1)
                }
                if !entry.detail.isEmpty {
                    Text(entry.detail)
                        .font(.system(size: 24 * textScale))
                        .foregroundStyle(.white.opacity(0.8))
                        // As many lines as the window can hold.
                        .layoutPriority(1)
                }
                if !isWide { badges(entry, hasArchive: hasArchive) }
            } else {
                Text(channel?.name ?? " ")
                    .font(.system(size: 34 * textScale, weight: .bold))
                    .lineLimit(1)
                Text(tr("No program information", "Aucune information sur le programme"))
                    .font(.system(size: 18 * textScale))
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

    /// Text size of the section (layout editor).
    @Environment(\.liveTextScale) private var textScale
    /// Limited, so that three badges always fit.
    private var chipScale: CGFloat { min(textScale, 1.3) }

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 20 * chipScale))
                .foregroundStyle(LiveStyle.accent)
            VStack(alignment: .leading, spacing: 0) {
                Text(caption)
                    .font(.system(size: 14 * chipScale))
                    .foregroundStyle(.white.opacity(0.55))
                Text(value)
                    .font(.system(size: 18 * chipScale, weight: .semibold))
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
    /// Left or right arrow; the flag is true when the focused row is in the upper half of the visible list.
    var onMove: (MoveCommandDirection, Bool) -> Void = { _, _ in }
    var onSelect: (EPGEntry, Int) -> Void = { _, _ in }

    /// Text size of the section (layout editor).
    @Environment(\.liveTextScale) private var textScale

    @Environment(EPGStore.self) private var epg
    /// Settings → Live TV; hidden, the titles get the room.
    @AppStorage("live.upcomingDuration") private var showDuration = true
    /// Row positions inside the visible list. A plain class: scrolling must not redraw the panel.
    @State private var rows = UpcomingRowPositions()

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { context in
            content(at: context.date)
        }
        // Black on a black page: the heading is the visible top, so it starts level with the preview.
        .padding([.horizontal, .bottom], 22)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color.black))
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
                    .font(.system(size: 22 * textScale, weight: .bold))
            }
            .padding(.bottom, 2)

            if list.isEmpty {
                Text(tr("No program information", "Aucune information sur le programme"))
                    .font(.system(size: 18 * textScale))
                    .foregroundStyle(.white.opacity(0.6))
            }

            // Scrollable with up/down once a row has focus (right arrow from a channel).
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(Array(list.enumerated()), id: \.element.id) { index, entry in
                        Button {
                            onSelect(entry, index)
                        } label: {
                            HStack(spacing: 12) {
                                VStack(alignment: .leading, spacing: 0) {
                                    Text(LiveStyle.dayLabel(entry.start))
                                        .font(.system(size: 13 * textScale, weight: .bold))
                                        .foregroundStyle(LiveStyle.accent)
                                        .lineLimit(1)
                                    Text(LiveStyle.time(entry.start))
                                        .font(.system(size: 20 * textScale, weight: .bold))
                                }
                                .frame(width: 110 * textScale, alignment: .leading)

                                FocusReader { isFocused in
                                    MarqueeText(text: entry.title, font: .system(size: 20 * textScale, weight: .bold),
                                                isActive: isFocused)
                                }

                                Spacer(minLength: 0)

                                if showDuration {
                                    Text(LiveStyle.minutesText(entry))
                                        .font(.system(size: 17 * textScale))
                                        .opacity(0.7)
                                        .lineLimit(1)
                                }
                            }
                        }
                        .buttonStyle(UpcomingRowStyle())
                        .focused(focus, equals: index)
                        .accessibilityIdentifier("upcoming.\(index)")
                        .onGeometryChange(for: CGFloat.self) { proxy in
                            proxy.frame(in: .named("upcomingList")).midY
                        } action: { midY in
                            rows.midY[index] = midY
                        }
                    }
                }
                .padding(.vertical, 4)
                .padding(.horizontal, 6)
            }
            .scrollClipDisabled()
            .coordinateSpace(name: "upcomingList")
            .onGeometryChange(for: CGFloat.self) { proxy in
                proxy.size.height
            } action: { height in
                rows.height = height
            }
            .onChange(of: focus.wrappedValue) { _, row in
                if let row { rows.lastFocused = row }
            }
            .onMoveCommand { direction in
                guard direction == .left || direction == .right else { return }
                let row = focus.wrappedValue ?? rows.lastFocused
                if let midY = rows.midY[row], rows.height > 0 {
                    onMove(direction, midY < rows.height / 2)
                } else {
                    onMove(direction, row < 4)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

private final class UpcomingRowPositions {
    var midY: [Int: CGFloat] = [:]
    var height: CGFloat = 0
    var lastFocused = 0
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

// MARK: - Focusable windows

/// Preview and "Now on air": accent border and a slight zoom when focused (no system halo).
private struct LiveWindowButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        LiveWindowBody(configuration: configuration)
    }
}

private struct LiveWindowBody: View {
    let configuration: ButtonStyleConfiguration
    @Environment(\.isFocused) private var isFocused

    var body: some View {
        configuration.label
            .foregroundStyle(.white)
            .multilineTextAlignment(.leading)
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(LiveStyle.accent, lineWidth: isFocused ? 4 : 0)
            )
            .scaleEffect(isFocused ? 1.02 : 1)
            .animation(.easeOut(duration: 0.15), value: isFocused)
    }
}

// MARK: - Scrolling text

/// Hands the focus state of the surrounding button to its content.
struct FocusReader<Content: View>: View {
    @ViewBuilder let content: (Bool) -> Content
    @Environment(\.isFocused) private var isFocused

    var body: some View { content(isFocused) }
}

/// One line of text, truncated at the end; while active, text that does not fit scrolls instead.
struct MarqueeText: View {
    let text: String
    let font: Font
    let isActive: Bool

    @State private var textWidth: CGFloat = 0
    @State private var boxWidth: CGFloat = 0
    @State private var offset: CGFloat = 0

    /// Points per second.
    private static let speed: CGFloat = 40

    private var overflow: CGFloat { max((textWidth - boxWidth).rounded(.up), 0) }
    private var scrolls: Bool { isActive && overflow > 1 }

    var body: some View {
        Text(text)
            .font(font)
            .lineLimit(1)
            .truncationMode(.tail)
            .opacity(scrolls ? 0 : 1)
            .onGeometryChange(for: CGFloat.self) { proxy in
                proxy.size.width
            } action: { width in
                boxWidth = width
            }
            // Hidden full-length copy, only to measure the text.
            .background(alignment: .leading) {
                Text(text)
                    .font(font)
                    .lineLimit(1)
                    .fixedSize()
                    .hidden()
                    .onGeometryChange(for: CGFloat.self) { proxy in
                        proxy.size.width
                    } action: { width in
                        textWidth = width
                    }
            }
            .overlay(alignment: .leading) {
                if scrolls {
                    Text(text)
                        .font(font)
                        .lineLimit(1)
                        .fixedSize()
                        .offset(x: offset)
                        .frame(width: boxWidth, alignment: .leading)
                        .clipped()
                }
            }
            .task(id: scrolls ? "\(overflow)|\(text)" : "") { await scroll() }
    }

    private func scroll() async {
        offset = 0
        guard scrolls else { return }
        let distance = overflow
        let duration = Double(distance / Self.speed)
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(1))
            if Task.isCancelled { return }
            withAnimation(.linear(duration: duration)) { offset = -distance }
            try? await Task.sleep(for: .seconds(duration + 1.5))
            if Task.isCancelled { return }
            offset = 0
        }
    }
}

// MARK: - Details sheet

/// What the details sheet shows.
struct LiveDetail: Identifiable {
    let id = UUID()
    let entry: EPGEntry
    let isUpcoming: Bool
    /// Catch-up stream of the programme (nil = no "Restart from the beginning").
    let catchUpURL: URL?
}

/// Programme details over the Live TV screen. Back closes it.
struct LiveDetailSheet: View {
    let detail: LiveDetail
    let onWatchLive: () -> Void
    /// Called just before the catch-up player opens.
    let onPlayCatchUp: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var catchUp: OnDemandPlayback?

    private var entry: EPGEntry { detail.entry }

    /// Day (upcoming only), time range and duration.
    private var timeLine: String {
        let times = "\(LiveStyle.range(entry))  ·  \(LiveStyle.minutesText(entry))"
        return detail.isUpcoming ? "\(LiveStyle.dayLabel(entry.start))  ·  \(times)" : times
    }

    var body: some View {
        ZStack {
            Color.black.opacity(0.75).ignoresSafeArea()

            VStack(alignment: .leading, spacing: 22) {
                Text(entry.title)
                    .font(.system(size: 42, weight: .bold))
                    .lineLimit(3)
                Text(timeLine)
                    .font(.system(size: 24, weight: .semibold))
                    .foregroundStyle(LiveStyle.accent)

                description

                HStack(spacing: 30) {
                    if detail.isUpcoming {
                        Button(tr("Close", "Fermer")) { dismiss() }
                    } else {
                        if let url = detail.catchUpURL {
                            Button(tr("Restart from the beginning", "Reprendre depuis le début")) {
                                onPlayCatchUp()
                                catchUp = OnDemandPlayback(title: entry.title, url: url)
                            }
                        }
                        Button(tr("Watch live", "Regarder en direct"), action: onWatchLive)
                    }
                }
                .frame(maxWidth: .infinity)
                .focusSection()
            }
            .foregroundStyle(.white)
            .padding(50)
            .frame(width: 1100)
            .background(RoundedRectangle(cornerRadius: 28, style: .continuous).fill(Color(white: 0.1)))
        }
        .presentationBackground(.clear)
        .onExitCommand { dismiss() }
        .fullScreenCover(item: $catchUp) { item in
            OnDemandPlayerScreen(item)
        }
    }

    /// The full text; when it is too tall, in blocks that take focus so up/down scrolls through it.
    @ViewBuilder
    private var description: some View {
        if !entry.detail.isEmpty {
            ViewThatFits(in: .vertical) {
                Text(entry.detail)
                    .font(.system(size: 26))
                    .fixedSize(horizontal: false, vertical: true)
                ScrollView(.vertical) {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(Array(Self.blocks(entry.detail).enumerated()), id: \.offset) { _, block in
                            LiveDetailBlock(text: block)
                        }
                    }
                }
            }
            .frame(maxHeight: 480)
        }
    }

    /// Splits long text at spaces into pieces of about 300 characters.
    private static func blocks(_ text: String) -> [String] {
        var result: [String] = []
        var current = ""
        for word in text.split(separator: " ", omittingEmptySubsequences: false) {
            if !current.isEmpty && current.count + word.count > 300 {
                result.append(current)
                current = String(word)
            } else {
                current += current.isEmpty ? String(word) : " " + word
            }
        }
        if !current.isEmpty { result.append(current) }
        return result
    }
}

private struct LiveDetailBlock: View {
    let text: String
    @FocusState private var isFocused: Bool

    var body: some View {
        Text(text)
            .font(.system(size: 26))
            .fixedSize(horizontal: false, vertical: true)
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 10).fill(Color.white.opacity(isFocused ? 0.12 : 0)))
            .focusable()
            .focused($isFocused)
    }
}
