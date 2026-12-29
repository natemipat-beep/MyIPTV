import SwiftUI

/// The episodes of a series in play order, and which one is playing (for "Next episode").
struct EpisodeQueue {
    let series: SeriesItem
    let episodes: [Episode]
    let index: Int
}

private enum OnDemandFocus: Hashable {
    case screen
    case playNow
    case cancel
    case favorite
    case tracks
    case speed
    case settings
    case timeline

    var isOverlayControl: Bool {
        switch self {
        case .favorite, .tracks, .speed, .settings, .timeline: return true
        default: return false
        }
    }
}

private enum OnDemandMenu: Hashable {
    case tracks
    case speed
    case settings
}

/// Full-screen player for movies and episodes (VLC).
/// Remote: overlay hidden: left/right = jump by the seek interval, up/down = show the overlay,
/// click or play/pause = pause. Overlay visible: focus is on the round buttons (favourite,
/// audio & subtitles, speed, settings); down reaches the timeline (left/right scrub, click applies).
/// Paused: focus goes to the timeline and sliding the finger moves along it (OK or play = play from
/// there, Back = return to where it was paused).
/// Menu/Back = close menu, then hide overlay, then leave (or cancel the "next episode" countdown).
struct OnDemandPlayerScreen: View {
    let onFinished: (() -> Void)?

    @Environment(AppModel.self) private var model
    @Environment(PlaybackProgressStore.self) private var progressStore
    @Environment(\.dismiss) private var dismiss

    @State private var currentTitle: String
    @State private var currentURL: URL
    @State private var currentKey: String?
    @State private var currentTemplate: PlaybackEntry?
    @State private var pendingStartMs: Int32?
    @State private var queue: EpisodeQueue?
    @State private var queueIndex: Int
    @State private var loadToken = 0

    @State private var vlc = VLCController()
    @State private var isLoading = true
    @State private var isPaused = false
    @State private var isFinished = false
    @State private var playbackEnded = false
    @State private var failure: String?
    @State private var positionMs: Int32 = 0
    @State private var lengthMs: Int32 = 0
    @State private var showControls = true
    @State private var hideTask: Task<Void, Never>?
    @State private var didReportFinished = false
    @State private var nextCountdown: Int?
    @State private var countdownStartedAt: Date?
    @State private var countdownDismissed = false
    @State private var menu: OnDemandMenu?
    @State private var settingsPage: PlayerSettingKind?
    @State private var sleepTimer = SleepTimer()
    @State private var lastButton: OnDemandFocus = .tracks
    @State private var scrubTargetMs: Int32?
    @State private var scrubTask: Task<Void, Never>?
    @State private var scrubPresses: [Date] = []
    /// Position chosen by sliding the finger while paused; kept until OK/play (go there) or Back (cancel).
    @State private var swipeSeeking = false
    @State private var swipeTargetMs: Double = 0
    @State private var lastSwipeAt = Date.distantPast
    /// The last arrow step on the timeline: undone if it turns out to be the start of a slide.
    @State private var lastArrowStep: (at: Date, before: Int32?)?
    @State private var skipBadge: String?
    @State private var badgeTask: Task<Void, Never>?
    @State private var speedIndex = 1
    @FocusState private var focus: OnDemandFocus?
    /// Bumped to rebuild the invisible "screen" focus target if focus cannot land on it.
    @State private var screenFocusEpoch = 0

    private static let countdownSeconds = 10
    private static let nextEpisodeLeadMs: Int32 = 30_000
    private static let speeds: [(rate: Float, label: String)] = [
        (0.75, "0.75×"), (1.0, "1×"), (1.25, "1.25×"), (1.5, "1.5×"), (2.0, "2×")
    ]

    init(title: String,
         url: URL,
         onFinished: (() -> Void)? = nil,
         resumeKey: String? = nil,
         startAtMs: Int32? = nil,
         entryTemplate: PlaybackEntry? = nil,
         queue: EpisodeQueue? = nil) {
        self.onFinished = onFinished
        _queue = State(initialValue: queue)
        _currentTitle = State(initialValue: title)
        _currentURL = State(initialValue: url)
        _currentKey = State(initialValue: resumeKey ?? entryTemplate?.key)
        _currentTemplate = State(initialValue: entryTemplate)
        _pendingStartMs = State(initialValue: (startAtMs ?? 0) > 0 ? startAtMs : nil)
        _queueIndex = State(initialValue: queue?.index ?? 0)
    }

    init(_ item: OnDemandPlayback) {
        self.init(title: item.title,
                  url: item.url,
                  onFinished: item.onFinished,
                  resumeKey: item.resumeKey,
                  startAtMs: item.startAtMs,
                  entryTemplate: item.template,
                  queue: item.queue)
    }

    private var hasNext: Bool {
        guard let queue else { return false }
        return queueIndex + 1 < queue.episodes.count
    }

    var body: some View {
        ZStack {
            Color.black

            VLCVideoView(controller: vlc)

            RemoteSwipeReader(isActive: canSwipeSeek,
                              onBegan: swipeBegan,
                              onMoved: swipeMoved,
                              onEnded: { lastSwipeAt = Date() })

            // The "screen" focus target is its own invisible view, not the container of the buttons
            // and timeline (a focusable parent around focusable controls could leave nothing focused).
            Color.clear
                .contentShape(Rectangle())
                .focusable((!showControls || sleepTimer.warningShown) && menu == nil)
                .focused($focus, equals: .screen)
                .focusEffectDisabled()
                .id(screenFocusEpoch)
                .onTapGesture {
                    // Sleep warning: OK means "continue watching".
                    if sleepTimer.warningShown && menu == nil {
                        sleepTimer.extend()
                        return
                    }
                    // Select with the overlay hidden (buttons and timeline handle their own clicks).
                    guard !showControls, menu == nil else { return }
                    togglePause()
                }

            if let failure {
                VStack(spacing: 20) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 70))
                        .foregroundStyle(.orange)
                    Text(tr("Can't play this video", "Impossible de lire cette vidéo"))
                        .font(.title2.bold())
                    Text(failure)
                        .foregroundStyle(.secondary)
                }
            } else if isFinished {
                VStack(spacing: 20) {
                    Image(systemName: "checkmark.circle")
                        .font(.system(size: 70))
                    Text(tr("Finished", "Terminé"))
                        .font(.title2.bold())
                    Text(tr("Press Back to return.", "Appuyez sur Retour pour revenir."))
                        .foregroundStyle(.secondary)
                }
            } else if isLoading {
                ProgressView()
                    .scaleEffect(1.5)
            } else if isPaused {
                Image(systemName: "pause.fill")
                    .font(.system(size: 90))
                    .foregroundStyle(.white.opacity(0.85))
            }

            if showControls {
                VStack {
                    Spacer()
                    controls
                        .disabled(menu != nil || sleepTimer.warningShown)
                }
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }

            if menu == .tracks {
                HStack {
                    Spacer()
                    TrackPanel(controller: vlc) { closeMenu() }
                }
                .padding(.trailing, 80)
                .transition(.move(edge: .trailing).combined(with: .opacity))
            } else if let menu {
                VStack {
                    Spacer()
                    HStack {
                        Spacer()
                        menuCard(menu)
                    }
                }
                .padding(.trailing, 90)
                .padding(.bottom, 290)
                .transition(.opacity)
            }

            if let skipBadge {
                Text(skipBadge)
                    .font(.system(size: 44, weight: .bold).monospacedDigit())
                    .padding(.horizontal, 30)
                    .padding(.vertical, 14)
                    .background(Capsule().fill(Color.black.opacity(0.65)))
                    .transition(.opacity)
            }

            if nextCountdown != nil {
                VStack {
                    Spacer()
                    HStack {
                        Spacer()
                        nextEpisodeOverlay
                            .disabled(sleepTimer.warningShown)
                    }
                }
                .padding(.horizontal, 90)
                .padding(.bottom, 260)
            }

            if sleepTimer.warningShown {
                SleepWarningBanner(seconds: sleepTimer.remaining)
            }
        }
        .ignoresSafeArea()
        .onAppear {
            DispatchQueue.main.async {
                focus = showControls ? lastButton : .screen
            }
            configureSleepTimer()
        }
        .onChange(of: sleepTimer.warningShown) { _, shown in sleepWarningChanged(shown) }
        .onChange(of: sleepTimer.firedCount) { _, _ in sleepTimerFired() }
        .onChange(of: sleepTimer.mode) { _, mode in
            // "End of the episode": don't go on to the next one.
            if mode == .endOfEpisode && nextCountdown != nil {
                nextCountdown = nil
                countdownStartedAt = nil
            }
        }
        .onChange(of: showControls) { _, shown in
            DispatchQueue.main.async {
                guard menu == nil else { return }
                if shown {
                    focus = isPaused && nextCountdown == nil ? .timeline : lastButton
                } else if nextCountdown == nil {
                    focus = .screen
                }
            }
        }
        .onChange(of: focus) { _, new in
            guard let new, new.isOverlayControl else { return }
            if new != .timeline { lastButton = new }
            if showControls { revealControls() }
        }
        .onMoveCommand { direction in
            // Only for the hidden state: with the overlay shown, the focus engine moves between buttons.
            // (focus may briefly be nil, e.g. right after a menu closed: the arrows must still work.)
            guard focus == .screen || focus == nil, !showControls, menu == nil else { return }
            // Paused with the overlay hidden: bring the timeline back, ready for sliding.
            if isPaused {
                if !sleepTimer.warningShown { revealControls() }
                return
            }
            switch direction {
            case .left:
                handleSeek(-1)
            case .right:
                handleSeek(1)
            default:
                if !sleepTimer.warningShown { revealControls() }
            }
        }
        .onPlayPauseCommand {
            // Using the remote during the sleep warning also means "continue watching".
            if sleepTimer.warningShown { sleepTimer.extend() }
            togglePause()
        }
        .onExitCommand {
            if sleepTimer.warningShown {
                // Closes the warning only: never leaves on this press.
                sleepTimer.extend()
            } else if settingsPage != nil {
                settingsPage = nil
            } else if menu != nil {
                closeMenu()
            } else if nextCountdown != nil {
                cancelCountdown()
            } else if swipeSeeking {
                cancelSwipeSeek()
            } else if showControls && failure == nil && !isFinished {
                hideControls()
            } else {
                dismiss()
            }
        }
        .task(id: loadToken) { await play() }
        .task { await focusWatchdog() }
        .task { await loadQueue() }
        .onDisappear {
            hideTask?.cancel()
            scrubTask?.cancel()
            badgeTask?.cancel()
            sleepTimer.cancel()
            if !playbackEnded {
                let position = vlc.positionMs
                let length = vlc.lengthMs > 0 ? vlc.lengthMs : lengthMs
                if length > 0 && Double(position) >= Double(length) * 0.9 {
                    reportFinished()
                    if markEpisodeWatched() {
                        vlc.shutdown()
                        return
                    }
                }
                saveProgress(position: position, length: length)
            }
            vlc.shutdown()
        }
    }

    // MARK: Focus watchdog

    /// Once a second (main actor): if the plain player (no menu open) has had no focus for 2 checks in a
    /// row, give focus back to what is on screen, so the remote never goes dead.
    @MainActor
    private func focusWatchdog() async {
        var noFocusTicks = 0
        var recoveries = 0
        while !Task.isCancelled {
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            if Task.isCancelled { return }
            ContentUpdater.shared.playerIsOpen()
            // Menus (tracks, speed, settings) own their own focus states, which cannot be seen from here.
            guard menu == nil else { noFocusTicks = 0; continue }
            if focus == nil {
                noFocusTicks += 1
                if noFocusTicks >= 2 {
                    noFocusTicks = 0
                    recoveries += 1
                    if recoveries >= 2 { screenFocusEpoch += 1 }
                    model.log("Focus watchdog: movie player had no focus, recovered")
                    if !DemoMode.isOn { ErrorReporter.autoReport(reason: "Focus watchdog: movie player had no focus, recovered", model: model) }
                    if sleepTimer.warningShown {
                        focus = .screen
                    } else if nextCountdown != nil {
                        focus = .playNow
                    } else {
                        // (the favourite button only exists for movies)
                        let button = (lastButton == .favorite && favoriteMovie == nil) ? OnDemandFocus.tracks : lastButton
                        focus = showControls ? button : .screen
                    }
                }
            } else {
                recoveries = 0
                noFocusTicks = 0
            }
        }
    }

    // MARK: Sleep timer

    private func configureSleepTimer() {
        let content: SleepTimer.Content
        if let template = currentTemplate {
            content = template.isEpisode ? .episode : .movie
        } else {
            content = queue != nil ? .episode : .video
        }
        sleepTimer.configure(content: content) { [vlc] in
            if case .ended(let why) = vlc.status, why == "stream ended" { return Date() }
            let length = vlc.lengthMs
            let position = vlc.positionMs
            guard length > 0, position > 0 else { return nil }
            let rate = vlc.rate > 0 ? Double(vlc.rate) : 1
            return Date().addingTimeInterval(Double(max(length - position, 0)) / 1000 / rate)
        }
    }

    /// Last minute: close menus and controls so that OK reaches the screen target; after
    /// "continue watching", give the focus back to what is on screen.
    private func sleepWarningChanged(_ shown: Bool) {
        if shown {
            settingsPage = nil
            withAnimation(.easeIn(duration: 0.2)) { menu = nil }
            if failure == nil && !isFinished { hideControls() }
        }
        for delay in [0.05, 0.3] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                guard sleepTimer.warningShown == shown, menu == nil else { return }
                let target: OnDemandFocus
                if shown {
                    target = .screen
                } else if nextCountdown != nil {
                    // Keep "Cancel" if the user already moved there.
                    target = focus == .cancel ? .cancel : .playNow
                } else if showControls {
                    // Don't pull the focus off a button or the timeline.
                    if focus?.isOverlayControl == true { return }
                    target = lastButton
                } else {
                    target = .screen
                }
                if focus != target { focus = target }
            }
        }
    }

    /// Time is up: close like Back does (onDisappear saves the progress).
    private func sleepTimerFired() {
        model.log("Sleep timer: stopped playback")
        nextCountdown = nil
        countdownStartedAt = nil
        countdownDismissed = true
        vlc.setPaused(true)
        isPaused = true
        dismiss()
    }

    // MARK: Pieces

    private var subtitleLine: String? {
        guard let queue, queue.episodes.indices.contains(queueIndex) else { return nil }
        let ep = queue.episodes[queueIndex]
        return "S\(ep.season)E\(ep.number) · \(ep.title)"
    }

    private var displayMs: Int32 { scrubTargetMs ?? positionMs }

    private var displayProgress: Double {
        guard lengthMs > 0 else { return 0 }
        return min(max(Double(displayMs) / Double(lengthMs), 0), 1)
    }

    private var timeline: some View {
        let focused = focus == .timeline
        let barHeight: CGFloat = focused ? 12 : 8
        let knob: CGFloat = focused ? 34 : 26
        return GeometryReader { proxy in
            let width = proxy.size.width
            let x = width * CGFloat(displayProgress)
            ZStack(alignment: .bottomLeading) {
                Capsule().fill(Color.white.opacity(0.3)).frame(height: barHeight)
                Capsule().fill(Color.white).frame(width: x, height: barHeight)
                Circle()
                    .fill(Color.white)
                    .frame(width: knob, height: knob)
                    .offset(x: x - knob / 2, y: knob / 2 - barHeight / 2 + 4)
                if swipeSeeking && lengthMs > 0 {
                    // Where it was paused.
                    Capsule()
                        .fill(Color.white)
                        .frame(width: 5, height: 26)
                        .offset(x: width * CGFloat(progress) - 2.5, y: 7)
                }
                if scrubTargetMs != nil {
                    Text(format(displayMs))
                        .font(.system(size: 26, weight: .semibold).monospacedDigit())
                        .frame(width: 140)
                        .offset(x: min(max(x - 70, 0), max(width - 140, 0)), y: -26)
                }
            }
            .frame(maxHeight: .infinity, alignment: .bottom)
        }
        .frame(height: 70)
        .animation(.easeOut(duration: 0.15), value: focused)
        .focusable()
        .focused($focus, equals: .timeline)
        .focusEffectDisabled()
        .onMoveCommand { direction in
            // A slide also arrives here as an arrow: the finger already moves the position.
            if isPaused, Date().timeIntervalSince(lastSwipeAt) < 0.4 { return }
            switch direction {
            case .left, .right:
                lastArrowStep = (Date(), scrubTargetMs)
                handleSeek(direction == .left ? -1 : 1)
            case .down:
                if !swipeSeeking { focus = lastButton }
            default: break
            }
        }
        .onTapGesture {
            if scrubTargetMs != nil && !swipeSeeking { applyScrub() } else { togglePause() }
        }
    }

    /// The movie being played, when this is a movie (not an episode) that can be a favourite.
    private var favoriteMovie: VODItem? {
        guard let template = currentTemplate, !template.isEpisode else { return nil }
        return template.makeMovie()
    }

    private func roundButton(_ symbol: String, _ target: OnDemandFocus, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
        }
        .buttonStyle(PlayerRoundButtonStyle())
        .focused($focus, equals: target)
    }

    private var buttonRow: some View {
        HStack(spacing: 24) {
            Spacer()
            if let movie = favoriteMovie {
                roundButton(model.isFavorite(movie: movie) ? "heart.fill" : "heart", .favorite) {
                    model.toggleFavorite(movie: movie)
                }
            }
            roundButton("captions.bubble", .tracks) { openMenu(.tracks) }
            roundButton("gauge.with.dots.needle.50percent", .speed) { openMenu(.speed) }
            roundButton("gearshape", .settings) { openMenu(.settings) }
        }
        .onMoveCommand { direction in
            if direction == .up { focus = .timeline }
        }
    }

    @ViewBuilder
    private func menuCard(_ kind: OnDemandMenu) -> some View {
        switch kind {
        case .speed:
            PlayerMenuContainer {
                PlayerChoiceList(title: tr("Speed", "Vitesse"),
                                 choices: Self.speeds.enumerated().map { PlayerChoice(value: $0.offset, label: $0.element.label) },
                                 selected: speedIndex) { index in
                    speedIndex = index
                    vlc.setRate(Self.speeds[index].rate)
                    closeMenu()
                }
            }
        case .settings:
            PlayerSettingsMenu(controller: vlc, includeSeekInterval: true, page: $settingsPage,
                               sleepTimer: sleepTimer)
        case .tracks:
            EmptyView()
        }
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .bottom, spacing: 30) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(currentTitle)
                        .font(.system(size: 36, weight: .bold))
                        .lineLimit(1)
                    if let subtitleLine {
                        Text(subtitleLine)
                            .font(.system(size: 26))
                            .foregroundStyle(.white.opacity(0.7))
                            .lineLimit(1)
                    }
                }
                Spacer()
                HStack(spacing: 24) {
                    Image(systemName: isPaused ? "play.fill" : "pause.fill")
                        .font(.system(size: 34))
                    if speedIndex != 1 {
                        HStack(spacing: 8) {
                            Image(systemName: "speedometer")
                            Text(Self.speeds[speedIndex].label)
                        }
                        .font(.system(size: 26, weight: .semibold))
                        .padding(.horizontal, 18)
                        .padding(.vertical, 8)
                        .background(Capsule().fill(Color.white.opacity(0.18)))
                    }
                }
            }

            buttonRow
                .disabled(swipeSeeking)
                .opacity(swipeSeeking ? 0.3 : 1)

            timeline

            HStack {
                Text(format(displayMs))
                Spacer()
                Text(timelineHint)
                    .foregroundStyle(.secondary)
                    .opacity(focus == .timeline ? 1 : 0)
                Spacer()
                Text(lengthMs > 0 ? "-" + format(max(lengthMs - displayMs, 0)) : "")
            }
            .font(.system(size: 24).monospacedDigit())
        }
        .padding(.horizontal, 90)
        .padding(.top, 60)
        .padding(.bottom, 60)
        .background(
            LinearGradient(colors: [.clear, .black.opacity(0.9)], startPoint: .top, endPoint: .bottom)
        )
    }

    @ViewBuilder
    private var nextEpisodeOverlay: some View {
        if let seconds = nextCountdown, let queue, hasNext {
            let next = queue.episodes[queueIndex + 1]
            VStack(alignment: .trailing, spacing: 20) {
                Text(tr("Next: S\(next.season)E\(next.number) \(next.title) — starting in \(seconds) s", "Ensuite : S\(next.season)E\(next.number) \(next.title) — début dans \(seconds) s"))
                    .font(.system(size: 28, weight: .semibold))
                    .lineLimit(2)
                    .multilineTextAlignment(.trailing)
                HStack(spacing: 24) {
                    Button(tr("Play Now", "Lire maintenant")) {
                        _ = advanceToNext()
                    }
                    .focused($focus, equals: .playNow)

                    Button(tr("Cancel", "Annuler")) {
                        cancelCountdown()
                    }
                    .focused($focus, equals: .cancel)
                }
            }
            .padding(36)
            .background(RoundedRectangle(cornerRadius: 24, style: .continuous).fill(Color.black.opacity(0.8)))
        }
    }

    private var progress: Double {
        guard lengthMs > 0 else { return 0 }
        return min(max(Double(positionMs) / Double(lengthMs), 0), 1)
    }

    private var timelineHint: String {
        if swipeSeeking {
            return tr("OK: play from here  ·  Back: cancel", "OK : lire à partir d'ici  ·  Retour : annuler")
        }
        if isPaused {
            return tr("Slide your finger ◀︎ ▶︎ to seek", "Glissez le doigt ◀︎ ▶︎ pour avancer/reculer")
        }
        return tr("◀︎ ▶︎ Seek", "◀︎ ▶︎ Avancer/reculer")
    }

    private func format(_ ms: Int32) -> String {
        PlaybackFormat.clock(ms: Int(ms))
    }

    // MARK: Seeking and speed

    /// direction: -1 = back, +1 = forward.
    private func handleSeek(_ direction: Int32) {
        guard failure == nil, !isFinished else { return }
        if !showControls {
            // Overlay hidden: immediate jump by the seek interval.
            let interval = Int32(PlayerSettings.seekInterval)
            vlc.jump(seconds: direction * interval)
            showSkipBadge(direction < 0 ? "−\(interval)" : "+\(interval)")
            return
        }
        // Overlay visible: move a preview position, applied on click or after 1 s.
        let now = Date()
        scrubPresses = scrubPresses.filter { now.timeIntervalSince($0) < 1.0 } + [now]
        let step: Int32 = scrubPresses.count > 3 ? 30_000 : 10_000
        var target = (scrubTargetMs ?? positionMs) + direction * step
        if lengthMs > 0 { target = min(target, max(lengthMs - 1_000, 0)) }
        target = max(target, 0)
        scrubTargetMs = target
        revealControls()
        scrubTask?.cancel()
        if swipeSeeking {
            // Fine adjustment after a slide: still waits for OK.
            swipeTargetMs = Double(target)
            return
        }
        scrubTask = Task {
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            applyScrub()
        }
    }

    private func applyScrub() {
        scrubTask?.cancel()
        scrubPresses = []
        guard let target = scrubTargetMs else { return }
        vlc.seek(toMs: target)
        positionMs = target
        scrubTargetMs = nil
        swipeSeeking = false
        revealControls()
    }

    // MARK: Sliding the finger while paused

    private var canSwipeSeek: Bool {
        isPaused && focus == .timeline && showControls && menu == nil && nextCountdown == nil
            && !sleepTimer.warningShown && failure == nil && !isFinished && !isLoading && lengthMs > 0
    }

    private func swipeBegan() {
        guard canSwipeSeek else { return }
        lastSwipeAt = Date()
        if let step = lastArrowStep, Date().timeIntervalSince(step.at) < 0.4 {
            scrubTargetMs = step.before
        }
        lastArrowStep = nil
        scrubTask?.cancel()
        scrubPresses = []
        let start = scrubTargetMs ?? positionMs
        swipeTargetMs = Double(start)
        scrubTargetMs = start
        swipeSeeking = true
    }

    private func swipeMoved(distance: Double, speed: Double) {
        guard swipeSeeking, canSwipeSeek else { return }
        lastSwipeAt = Date()
        let moved = swipeTargetMs + SwipeSeek.milliseconds(distance: distance, speed: speed, lengthMs: lengthMs)
        swipeTargetMs = min(max(moved, 0), Double(max(lengthMs - 1_000, 0)))
        scrubTargetMs = Int32(swipeTargetMs)
    }

    private func cancelSwipeSeek() {
        scrubTask?.cancel()
        scrubTargetMs = nil
        swipeSeeking = false
        lastArrowStep = nil
    }

    private func showSkipBadge(_ text: String) {
        badgeTask?.cancel()
        withAnimation(.easeOut(duration: 0.15)) { skipBadge = text }
        badgeTask = Task {
            try? await Task.sleep(for: .milliseconds(900))
            guard !Task.isCancelled else { return }
            withAnimation(.easeIn(duration: 0.25)) { skipBadge = nil }
        }
    }


    // MARK: Actions

    private func reportFinished() {
        guard !didReportFinished else { return }
        didReportFinished = true
        onFinished?()
    }

    /// Remembers the current episode as watched and forgets its position. False for a movie.
    @discardableResult
    private func markEpisodeWatched() -> Bool {
        guard let entry = currentTemplate, entry.seriesID != nil, entry.episodeID != nil else { return false }
        model.episodeFinished(entry, in: queue)
        progressStore.remove(entry.key)
        return true
    }

    /// Stores the position, or forgets the item once it is (nearly) finished.
    private func saveProgress(position: Int32, length: Int32) {
        guard let key = currentKey, var entry = currentTemplate, pendingStartMs == nil, length > 0 else { return }
        if Double(position) >= Double(length) * 0.95 {
            progressStore.remove(key)
            return
        }
        guard position >= 15_000 else { return }
        entry.positionMs = Int(position)
        entry.lengthMs = Int(length)
        entry.updatedAt = Date()
        progressStore.save(entry)
    }

    private func startCountdown() {
        nextCountdown = Self.countdownSeconds
        countdownStartedAt = Date()
        focus = .playNow
    }

    private func cancelCountdown() {
        nextCountdown = nil
        countdownStartedAt = nil
        countdownDismissed = true
        focus = .screen
    }

    /// An episode started from Home or the Top Shelf comes alone: gets the others, so the next one can follow.
    private func loadQueue() async {
        guard queue == nil, let entry = currentTemplate, let series = entry.makeSeries(),
              let client = model.client,
              let detail = try? await client.seriesDetail(seriesID: series.id), !Task.isCancelled else { return }
        let episodes = detail.orderedEpisodes
        guard let index = episodes.firstIndex(where: { $0.id == entry.episodeID }) else { return }
        queueIndex = index
        queue = EpisodeQueue(series: series, episodes: episodes, index: index)
    }

    /// Loads the next episode in this same screen. Returns false if there is none to play.
    @discardableResult
    private func advanceToNext() -> Bool {
        guard let queue, hasNext else { return false }
        let next = queue.episodes[queueIndex + 1]
        guard let url = model.client?.episodeURL(for: next) else {
            cancelCountdown()
            return false
        }
        // Reached from the countdown, in the last seconds of the episode.
        markEpisodeWatched()
        if let key = currentKey { progressStore.remove(key) }
        let template = PlaybackEntry.episode(series: queue.series, episode: next)
        let saved = progressStore.entry(for: template.key)

        queueIndex += 1
        currentTitle = template.title
        currentURL = url
        currentKey = template.key
        currentTemplate = template
        if let saved, saved.positionMs > 0 {
            pendingStartMs = Int32(clamping: saved.positionMs)
        } else {
            pendingStartMs = nil
        }

        isLoading = true
        isPaused = false
        isFinished = false
        playbackEnded = false
        failure = nil
        cancelSwipeSeek()
        speedIndex = 1
        vlc.resetDelays()
        menu = nil
        settingsPage = nil
        positionMs = 0
        lengthMs = 0
        nextCountdown = nil
        countdownStartedAt = nil
        countdownDismissed = false
        focus = .screen
        showControls = true
        loadToken += 1
        return true
    }

    private func openMenu(_ kind: OnDemandMenu) {
        hideTask?.cancel()
        settingsPage = nil
        switch kind {
        case .tracks: lastButton = .tracks
        case .speed: lastButton = .speed
        case .settings: lastButton = .settings
        }
        withAnimation(.easeOut(duration: 0.25)) {
            menu = kind
            if kind == .tracks { showControls = false }
        }
    }

    private func closeMenu() {
        guard menu != nil else { return }
        settingsPage = nil
        withAnimation(.easeIn(duration: 0.2)) { menu = nil }
        revealControls()
        let target = lastButton
        DispatchQueue.main.async { focus = target }
    }

    private func hideControls() {
        hideTask?.cancel()
        cancelSwipeSeek()
        scrubPresses = []
        withAnimation(.easeIn(duration: 0.3)) { showControls = false }
    }

    private func togglePause() {
        guard failure == nil, !isFinished else { return }
        // A position was chosen by sliding: play from there.
        if swipeSeeking { applyScrub() }
        isPaused.toggle()
        vlc.setPaused(isPaused)
        // Paused: on the timeline, so that sliding the finger seeks.
        if isPaused, showControls, menu == nil, nextCountdown == nil { focus = .timeline }
        revealControls()
    }

    private func revealControls() {
        withAnimation(.easeOut(duration: 0.25)) { showControls = true }
        hideTask?.cancel()
        hideTask = Task {
            try? await Task.sleep(for: .seconds(6))
            guard !Task.isCancelled, !isPaused, menu == nil else { return }
            withAnimation(.easeIn(duration: 0.4)) { showControls = false }
        }
    }

    private func play() async {
        let url = currentURL
        let title = currentTitle
        vlc.load(url)
        revealControls()
        var retried = false
        var lastPosition: Int32 = -1
        var lastSave = Date()

        while !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(500))
            if Task.isCancelled { return }

            if playbackEnded {
                // The stream ended while the "next episode" countdown is running.
                if nextCountdown == nil {
                    isFinished = true
                    showControls = true
                    return
                }
            } else {
                positionMs = vlc.positionMs
                lengthMs = vlc.lengthMs
                if positionMs != lastPosition && positionMs > 0 {
                    lastPosition = positionMs
                    isLoading = false
                }

                // Resume: jump to the saved position once playback has started.
                if let start = pendingStartMs, positionMs > 0, lengthMs > 0 {
                    pendingStartMs = nil
                    if start < lengthMs - 5_000 {
                        vlc.seek(toMs: start)
                    }
                }

                // Keep the chosen speed (VLC may reset it when a new file opens).
                let wanted = Self.speeds[speedIndex].rate
                if !isLoading, !isPaused, positionMs > 0, abs(vlc.rate - wanted) > 0.01 {
                    vlc.setRate(wanted)
                }

                if Date().timeIntervalSince(lastSave) >= 10 {
                    lastSave = Date()
                    saveProgress(position: positionMs, length: lengthMs)
                }

                // Less than 30 s left: offer the next episode.
                if hasNext, nextCountdown == nil, !countdownDismissed,
                   sleepTimer.mode != .endOfEpisode,
                   pendingStartMs == nil,
                   lengthMs > 60_000, positionMs > 0,
                   lengthMs - positionMs < Self.nextEpisodeLeadMs {
                    startCountdown()
                }
            }

            if let started = countdownStartedAt, nextCountdown != nil {
                let left = Self.countdownSeconds - Int(Date().timeIntervalSince(started))
                if left <= 0 {
                    if advanceToNext() { return }
                } else if left != nextCountdown {
                    nextCountdown = left
                }
            }

            if !playbackEnded, case .ended(let why) = vlc.status {
                if why == "stream ended" {
                    reportFinished()
                    markEpisodeWatched()
                    if let key = currentKey { progressStore.remove(key) }
                    playbackEnded = true
                    if hasNext && !countdownDismissed && sleepTimer.mode != .endOfEpisode {
                        if nextCountdown == nil { startCountdown() }
                    } else {
                        isFinished = true
                        showControls = true
                        return
                    }
                } else if !retried {
                    // One retry for a hiccup when opening the file.
                    retried = true
                    model.log("Retrying \(title) [VLC]: \(why)")
                    vlc.load(url)
                } else {
                    failure = why
                    model.log("Could not play \(title) [VLC]: \(why)")
                    return
                }
            }
        }
    }
}
