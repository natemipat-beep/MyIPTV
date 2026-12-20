import SwiftUI
import AVFoundation
import Combine
import UIKit

/// Full-screen live player.
/// Remote: swipe/press up or down = change channel, left/right or click = show info,
/// play/pause = pause, Menu/Back = close.
struct PlayerScreen: View {
    let channels: [Channel]

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    @State private var index: Int
    @State private var player = AVPlayer()
    @State private var state: PlaybackState = .loading
    @State private var showBanner = true
    @State private var bannerHideTask: Task<Void, Never>?
    @FocusState private var focused: Bool

    private enum PlaybackState: Equatable {
        case loading, playing, paused, failed(String)
    }

    init(channels: [Channel], startIndex: Int) {
        self.channels = channels
        _index = State(initialValue: min(max(startIndex, 0), max(channels.count - 1, 0)))
    }

    private var channel: Channel? {
        channels.indices.contains(index) ? channels[index] : nil
    }

    var body: some View {
        ZStack {
            Color.black

            PlayerLayerView(player: player)

            switch state {
            case .loading:
                ProgressView()
                    .scaleEffect(1.5)
            case .failed(let message):
                VStack(spacing: 20) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 70))
                        .foregroundStyle(.orange)
                    Text("Can't play this channel")
                        .font(.title2.bold())
                    Text(message)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 1100)
                    Text("Press up or down to try another channel.")
                        .foregroundStyle(.secondary)
                }
            case .paused:
                Image(systemName: "pause.fill")
                    .font(.system(size: 90))
                    .foregroundStyle(.white.opacity(0.85))
            case .playing:
                EmptyView()
            }

            if showBanner, let channel {
                VStack {
                    Spacer()
                    ChannelBanner(channel: channel,
                                  position: index + 1,
                                  total: channels.count,
                                  isFavorite: model.isFavorite(channel))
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
            case .up: zap(by: -1)
            case .down: zap(by: 1)
            default: revealBanner()
            }
        }
        .onPlayPauseCommand { togglePause() }
        .onTapGesture { revealBanner() }
        .onExitCommand { dismiss() }
        .task(id: index) { await play() }
        .onDisappear {
            bannerHideTask?.cancel()
            player.pause()
            player.replaceCurrentItem(with: nil)
        }
    }

    // MARK: Actions

    private func zap(by step: Int) {
        guard channels.count > 1 else { return }
        index = (index + step + channels.count) % channels.count
        revealBanner()
    }

    private func togglePause() {
        if state == .paused {
            player.play()
            state = .playing
        } else if state == .playing {
            player.pause()
            state = .paused
            revealBanner()
        }
    }

    private func revealBanner() {
        withAnimation(.easeOut(duration: 0.25)) { showBanner = true }
        bannerHideTask?.cancel()
        bannerHideTask = Task {
            try? await Task.sleep(for: .seconds(5))
            guard !Task.isCancelled else { return }
            withAnimation(.easeIn(duration: 0.4)) { showBanner = false }
        }
    }

    private func play() async {
        guard let channel, let url = model.client?.streamURL(for: channel) else {
            state = .failed("Missing login details.")
            return
        }
        state = .loading
        revealBanner()
        model.addRecent(channel)

        let item = AVPlayerItem(url: url)
        player.replaceCurrentItem(with: item)
        player.play()

        // Wait for the item to become ready or fail. Cancelled automatically when the channel changes.
        for await status in item.publisher(for: \.status).values {
            if Task.isCancelled { return }
            switch status {
            case .readyToPlay:
                state = .playing
                return
            case .failed:
                let message = item.error?.localizedDescription ?? "Unknown playback error."
                state = .failed(message)
                model.log("Playback error (\(channel.name)): \(message)")
                return
            default:
                continue
            }
        }
    }
}

/// Bottom info bar shown when changing channel.
private struct ChannelBanner: View {
    let channel: Channel
    let position: Int
    let total: Int
    let isFavorite: Bool

    var body: some View {
        HStack(spacing: 36) {
            ChannelLogo(url: channel.iconURLValue)
                .frame(width: 180, height: 100)
                .padding(12)
                .background(RoundedRectangle(cornerRadius: 18).fill(Color.white.opacity(0.08)))

            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 16) {
                    Text("LIVE")
                        .font(.system(size: 20, weight: .heavy))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 4)
                        .background(Capsule().fill(Color.red))
                    if let number = channel.number {
                        Text("\(number)")
                            .font(.title3.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    if isFavorite {
                        Image(systemName: "star.fill").foregroundStyle(.yellow)
                    }
                }
                Text(channel.name)
                    .font(.system(size: 44, weight: .bold))
                    .lineLimit(1)
                Text("Channel \(position) of \(total)  ·  ▲▼ change channel")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(.horizontal, 90)
        .padding(.top, 60)
        .padding(.bottom, 70)
        .background(
            LinearGradient(colors: [.clear, .black.opacity(0.85)], startPoint: .top, endPoint: .bottom)
        )
    }
}

/// Hosts an AVPlayerLayer without Apple's default transport controls, so the remote is ours.
private struct PlayerLayerView: UIViewRepresentable {
    let player: AVPlayer

    func makeUIView(context: Context) -> PlayerUIView {
        let view = PlayerUIView()
        view.playerLayer.player = player
        view.playerLayer.videoGravity = .resizeAspect
        view.backgroundColor = .black
        return view
    }

    func updateUIView(_ uiView: PlayerUIView, context: Context) {
        if uiView.playerLayer.player !== player {
            uiView.playerLayer.player = player
        }
    }

    final class PlayerUIView: UIView {
        override class var layerClass: AnyClass { AVPlayerLayer.self }
        var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
    }
}
