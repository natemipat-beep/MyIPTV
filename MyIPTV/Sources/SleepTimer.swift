import SwiftUI

/// Sleep timer of one full-screen player (live TV, or movies and episodes). Never saved: it ends
/// with the player. The player reacts to `warningShown` (last 60 s) and `firedCount` (time is up).
@MainActor
@Observable
final class SleepTimer {
    enum Mode: Equatable {
        case off
        case minutes(Int)
        /// Live TV: until the programme on air (when the timer was set) ends.
        case endOfProgram
        /// Movies and episodes: until the current video ends (follows pause, seeking and speed).
        case endOfEpisode
    }

    /// What is playing, for the wording of the "End of the …" choice.
    enum Content { case show, episode, movie, video }

    /// Live TV preview controller the timer left paused: the next full-screen player must reload it.
    static weak var pausedController: VLCController?
    /// When the timer last stopped live playback: the Live TV preview must not start again on its own
    /// right after (otherwise the TV would keep playing with sound after the "sleep").
    static var firedAt: Date?
    static var justFired: Bool {
        guard let firedAt else { return false }
        return Date().timeIntervalSince(firedAt) < 20
    }

    private(set) var mode: Mode = .off
    private(set) var fireDate: Date?
    /// Seconds left, refreshed while the timer is active.
    private(set) var remaining = 0
    /// Goes up each time the time runs out.
    private(set) var firedCount = 0

    /// True during the last 60 s.
    var warningShown: Bool { fireDate != nil && remaining > 0 && remaining <= 60 }

    private var content: Content = .video
    /// When the current programme or video ends; nil when unknown.
    @ObservationIgnored private var endDate: () -> Date? = { nil }
    @ObservationIgnored private var ticker: Task<Void, Never>?

    /// Used when the end of the programme or video is unknown.
    private static let fallbackMinutes = 60

    /// Called by the player screen when it appears.
    func configure(content: Content, endDate: @escaping () -> Date?) {
        self.content = content
        self.endDate = endDate
    }

    var endMode: Mode { content == .show ? .endOfProgram : .endOfEpisode }

    var endLabel: String {
        switch content {
        case .show: return tr("End of the show", "Fin de l'émission")
        case .episode: return tr("End of the episode", "Fin de l'épisode")
        case .movie: return tr("End of the movie", "Fin du film")
        case .video: return tr("End of the video", "Fin de la vidéo")
        }
    }

    /// Time left for the settings row, e.g. "23 min".
    var statusLabel: String {
        guard fireDate != nil else { return tr("Off", "Désactivée") }
        return "\(max((remaining + 59) / 60, 1)) min"
    }

    func set(mode newMode: Mode) {
        let date: Date
        switch newMode {
        case .off:
            stop()
            return
        case .minutes(let minutes):
            date = Date().addingTimeInterval(Double(minutes) * 60)
        case .endOfProgram, .endOfEpisode:
            date = endDate() ?? Date().addingTimeInterval(Double(Self.fallbackMinutes) * 60)
        }
        mode = newMode
        fireDate = date
        update()
        startTicking()
    }

    /// "Continue watching": adds time. An "end of …" timer becomes a plain timer.
    func extend(minutes: Int = 15) {
        guard let current = fireDate else { return }
        mode = .minutes(minutes)
        fireDate = max(current, Date()).addingTimeInterval(Double(minutes) * 60)
        update()
    }

    /// Stops everything and forgets the player (called when it closes).
    func cancel() {
        stop()
        endDate = { nil }
    }

    private func stop() {
        ticker?.cancel()
        ticker = nil
        mode = .off
        fireDate = nil
        remaining = 0
    }

    private func update() {
        guard let fireDate else { return }
        let left = max(Int(fireDate.timeIntervalSinceNow.rounded(.up)), 0)
        if left != remaining { remaining = left }
    }

    private func startTicking() {
        ticker?.cancel()
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(500))
                guard !Task.isCancelled, let self else { return }
                self.tick()
            }
        }
    }

    private func tick() {
        guard fireDate != nil else { return }
        if mode == .endOfEpisode, let date = endDate() { fireDate = date }
        update()
        if let fireDate, fireDate.timeIntervalSinceNow <= 0 {
            stop()
            firedCount += 1
        }
    }
}

/// "Stopping in 45 s" capsule shown at the top of the player during the last minute.
struct SleepWarningBanner: View {
    let seconds: Int

    var body: some View {
        VStack {
            HStack(spacing: 16) {
                Image(systemName: "moon.zzz.fill")
                Text(tr("Stopping in \(seconds) s — press OK to continue watching",
                        "Arrêt dans \(seconds) s — OK pour continuer"))
                    .monospacedDigit()
            }
            .font(.system(size: 30, weight: .semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 36)
            .padding(.vertical, 18)
            .background(Capsule().fill(Color.black.opacity(0.8)))
            Spacer()
        }
        .padding(.top, 120)
        .allowsHitTesting(false)
    }
}
