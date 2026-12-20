import SwiftUI

/// Full-screen player for movies and episodes (VLC).
/// Remote: left/right = skip 10 seconds, click or play/pause = pause, up/down = show controls,
/// Menu/Back = close.
struct OnDemandPlayerScreen: View {
    let title: String
    let url: URL
    var onFinished: (() -> Void)? = nil

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    @State private var vlc = VLCController()
    @State private var isLoading = true
    @State private var isPaused = false
    @State private var isFinished = false
    @State private var failure: String?
    @State private var positionMs: Int32 = 0
    @State private var lengthMs: Int32 = 0
    @State private var showControls = true
    @State private var hideTask: Task<Void, Never>?
    @State private var didReportFinished = false
    @FocusState private var focused: Bool

    var body: some View {
        ZStack {
            Color.black

            VLCVideoView(controller: vlc)

            if let failure {
                VStack(spacing: 20) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 70))
                        .foregroundStyle(.orange)
                    Text("Can't play this video")
                        .font(.title2.bold())
                    Text(failure)
                        .foregroundStyle(.secondary)
                }
            } else if isFinished {
                VStack(spacing: 20) {
                    Image(systemName: "checkmark.circle")
                        .font(.system(size: 70))
                    Text("Finished")
                        .font(.title2.bold())
                    Text("Press Back to return.")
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
        }
        .ignoresSafeArea()
        .focusable()
        .focused($focused)
        .focusEffectDisabled()
        .onAppear { focused = true }
        .onMoveCommand { direction in
            switch direction {
            case .left:
                vlc.jump(seconds: -10)
                revealControls()
            case .right:
                vlc.jump(seconds: 10)
                revealControls()
            default:
                revealControls()
            }
        }
        .onPlayPauseCommand { togglePause() }
        .onTapGesture { togglePause() }
        .onExitCommand { dismiss() }
        .task { await play() }
        .onDisappear {
            hideTask?.cancel()
            if lengthMs > 0 && Double(positionMs) >= Double(lengthMs) * 0.9 {
                reportFinished()
            }
            vlc.shutdown()
        }
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 20) {
            Text(title)
                .font(.system(size: 36, weight: .bold))
                .lineLimit(1)

            ProgressView(value: progress)
                .tint(.white)

            HStack {
                Text(format(positionMs))
                Spacer()
                Text("◀︎ 10s   ▶︎ 10s")
                    .foregroundStyle(.secondary)
                Spacer()
                Text(lengthMs > 0 ? "-" + format(max(lengthMs - positionMs, 0)) : "")
            }
            .font(.system(size: 24).monospacedDigit())
        }
        .padding(.horizontal, 90)
        .padding(.top, 60)
        .padding(.bottom, 70)
        .background(
            LinearGradient(colors: [.clear, .black.opacity(0.85)], startPoint: .top, endPoint: .bottom)
        )
    }

    private var progress: Double {
        guard lengthMs > 0 else { return 0 }
        return min(max(Double(positionMs) / Double(lengthMs), 0), 1)
    }

    private func format(_ ms: Int32) -> String {
        let total = Int(ms) / 1000
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let seconds = total % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, seconds)
        }
        return String(format: "%d:%02d", minutes, seconds)
    }

    private func reportFinished() {
        guard !didReportFinished else { return }
        didReportFinished = true
        onFinished?()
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
        vlc.load(url)
        revealControls()
        var retried = false
        var lastPosition: Int32 = -1

        while !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(500))
            if Task.isCancelled { return }

            positionMs = vlc.positionMs
            lengthMs = vlc.lengthMs
            if positionMs != lastPosition && positionMs > 0 {
                lastPosition = positionMs
                isLoading = false
            }

            if case .ended(let why) = vlc.status {
                if why == "stream ended" {
                    isFinished = true
                    reportFinished()
                    showControls = true
                    return
                }
                if !retried {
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
