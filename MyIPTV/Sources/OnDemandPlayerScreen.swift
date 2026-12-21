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
}

/// Full-screen player for movies and episodes (VLC).
/// Remote: controls hidden: left/right = jump 10 s, up = show controls, down = Audio & Subtitles.
/// Controls visible: left/right = move the scrub position (click or 1 s pause applies it),
/// up = change speed, down = Audio & Subtitles, click or play/pause = pause.
/// Menu/Back = close (or cancel the "next episode" countdown).
struct OnDemandPlayerScreen: View {
    let onFinished: (() -> Void)?
    let queue: EpisodeQueue?

    @Environment(AppModel.self) private var model
    @Environment(PlaybackProgressStore.self) private var progressStore
    @Environment(\.dismiss) private var dismiss

    @State private var currentTitle: String
    @State private var currentURL: URL
    @State private var currentKey: String?
    @State private var currentTemplate: PlaybackEntry?
    @State private var pendingStartMs: Int32?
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
    @State private var showTracks = false
    @State private var scrubTargetMs: Int32?
    @State private var scrubTask: Task<Void, Never>?
    @State private var scrubPresses: [Date] = []
    @State private var skipBadge: String?
    @State private var badgeTask: Task<Void, Never>?
    @State private var speedIndex = 1
    @FocusState private var focus: OnDemandFocus?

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
        self.queue = queue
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
                }
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }

            if showTracks {
                HStack {
                    Spacer()
                    TrackPanel(controller: vlc) { closeTracks() }
                }
                .padding(.trailing, 80)
                .transition(.move(edge: .trailing).combined(with: .opacity))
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
                    }
                }
                .padding(.horizontal, 90)
                .padding(.bottom, 260)
            }
        }
        .ignoresSafeArea()
        .focusable()
        .focused($focus, equals: .screen)
        .focusEffectDisabled()
        .onAppear { focus = .screen }
        .onMoveCommand { direction in
            if showTracks { return }
            switch direction {
            case .left:
                handleSeek(-1)
            case .right:
                handleSeek(1)
            case .down:
                openTracks()
            case .up:
                if showControls { cycleSpeed() }
                revealControls()
            default:
                revealControls()
            }
        }
        .onPlayPauseCommand { togglePause() }
        .onTapGesture {
            if scrubTargetMs != nil { applyScrub() } else { togglePause() }
        }
        .onExitCommand {
            if showTracks {
                closeTracks()
            } else if nextCountdown != nil {
                cancelCountdown()
            } else {
                dismiss()
            }
        }
        .task(id: loadToken) { await play() }
        .onDisappear {
            hideTask?.cancel()
            scrubTask?.cancel()
            badgeTask?.cancel()
            if !playbackEnded {
                let position = vlc.positionMs
                let length = vlc.lengthMs > 0 ? vlc.lengthMs : lengthMs
                if length > 0 && Double(position) >= Double(length) * 0.9 {
                    reportFinished()
                }
                saveProgress(position: position, length: length)
            }
            vlc.shutdown()
        }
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
        GeometryReader { proxy in
            let width = proxy.size.width
            let x = width * CGFloat(displayProgress)
            ZStack(alignment: .bottomLeading) {
                Capsule().fill(Color.white.opacity(0.3)).frame(height: 8)
                Capsule().fill(Color.white).frame(width: x, height: 8)
                Circle()
                    .fill(Color.white)
                    .frame(width: 26, height: 26)
                    .offset(x: x - 13, y: 9)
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

            timeline

            HStack {
                Text(format(displayMs))
                Spacer()
                Text(tr("◀︎ ▶︎ Seek   ▲ Speed   ▼ Audio & Subtitles", "◀︎ ▶︎ Avancer/reculer   ▲ Vitesse   ▼ Audio et sous-titres"))
                    .foregroundStyle(.secondary)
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

    private func format(_ ms: Int32) -> String {
        PlaybackFormat.clock(ms: Int(ms))
    }

    // MARK: Seeking and speed

    /// direction: -1 = back, +1 = forward.
    private func handleSeek(_ direction: Int32) {
        guard failure == nil, !isFinished else { return }
        if !showControls {
            // Overlay hidden: immediate jump.
            vlc.jump(seconds: direction * 10)
            showSkipBadge(direction < 0 ? "−10" : "+10")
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
        revealControls()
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

    private func cycleSpeed() {
        speedIndex = (speedIndex + 1) % Self.speeds.count
        vlc.setRate(Self.speeds[speedIndex].rate)
    }

    // MARK: Actions

    private func reportFinished() {
        guard !didReportFinished else { return }
        didReportFinished = true
        onFinished?()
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

    /// Loads the next episode in this same screen. Returns false if there is none to play.
    @discardableResult
    private func advanceToNext() -> Bool {
        guard let queue, hasNext else { return false }
        let next = queue.episodes[queueIndex + 1]
        guard let url = model.client?.episodeURL(for: next) else {
            cancelCountdown()
            return false
        }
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
        scrubTask?.cancel()
        scrubTargetMs = nil
        speedIndex = 1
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

    private func openTracks() {
        hideTask?.cancel()
        withAnimation(.easeOut(duration: 0.25)) {
            showTracks = true
            showControls = false
        }
    }

    private func closeTracks() {
        withAnimation(.easeIn(duration: 0.2)) { showTracks = false }
        focus = .screen
        revealControls()
    }

    private func togglePause() {
        guard failure == nil, !isFinished else { return }
        isPaused.toggle()
        vlc.setPaused(isPaused)
        revealControls()
    }

    private func revealControls() {
        withAnimation(.easeOut(duration: 0.25)) { showControls = true }
        hideTask?.cancel()
        hideTask = Task {
            try? await Task.sleep(for: .seconds(5))
            guard !Task.isCancelled, !isPaused else { return }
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
                    if let key = currentKey { progressStore.remove(key) }
                    playbackEnded = true
                    if hasNext && !countdownDismissed {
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
