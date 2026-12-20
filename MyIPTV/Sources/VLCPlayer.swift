import SwiftUI
import UIKit
import VLCKitSPM

// VLC-based video engine (VLCKit 3.6). Plays the provider's original .ts live streams,
// the same engine IPTVX uses as its "VLC" player.

/// What VLC reports. Only read and written on the main thread.
enum VLCStatus: Equatable {
    case idle
    case loading
    case playing
    case ended(String)
}

/// Owns one VLC media player. Create it once per player screen and call `shutdown()` when done.
final class VLCController: NSObject, VLCMediaPlayerDelegate {
    /// Main thread only.
    private(set) var status: VLCStatus = .idle

    /// The view VLC draws video into.
    let videoView: UIView = {
        let view = UIView()
        view.backgroundColor = .black
        return view
    }()

    private let player = VLCMediaPlayer()

    override init() {
        super.init()
        player.drawable = videoView
        player.delegate = self
    }

    /// Current playback position in milliseconds. It keeps increasing while video plays,
    /// which is a more reliable "is it playing?" signal than VLC's state for live streams.
    var positionMs: Int32 {
        let time: VLCTime? = player.time
        return time?.intValue ?? 0
    }

    /// Total length in milliseconds for movies and episodes (0 for live TV or while loading).
    var lengthMs: Int32 {
        let length: VLCTime? = player.media?.length
        return length?.intValue ?? 0
    }

    /// Skip forward (positive) or back (negative) by a number of seconds.
    func jump(seconds: Int32) {
        if seconds >= 0 {
            player.jumpForward(seconds)
        } else {
            player.jumpBackward(-seconds)
        }
    }

    /// Jump to an absolute position in milliseconds (movies and episodes only).
    func seek(toMs ms: Int32) {
        player.time = VLCTime(int: ms)
    }

    func load(_ url: URL) {
        status = .loading
        let media = VLCMedia(url: url)
        media.addOption(":network-caching=2000")
        media.addOption(":live-caching=2000")
        media.addOption(":http-reconnect")
        media.addOption(":http-user-agent=VLC/3.0.20 LibVLC/3.0.20")
        player.media = media
        player.play()
    }

    func setPaused(_ paused: Bool) {
        if paused {
            player.pause()
        } else {
            player.play()
        }
    }

    func shutdown() {
        player.delegate = nil
        player.stop()
    }

    // MARK: VLCMediaPlayerDelegate

    func mediaPlayerStateChanged(_ aNotification: Notification) {
        let state = player.state
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if state == .playing {
                self.status = .playing
            } else if state == .opening {
                self.status = .loading
            } else if state == .ended {
                self.status = .ended("stream ended")
            } else if state == .error {
                self.status = .ended("VLC could not open the stream")
            }
            // Buffering, paused, stopped and track changes are handled by the
            // position check in PlayerScreen instead.
        }
    }
}

// MARK: - SwiftUI bridge

struct VLCVideoView: UIViewRepresentable {
    let controller: VLCController

    func makeUIView(context: Context) -> UIView {
        controller.videoView
    }

    func updateUIView(_ uiView: UIView, context: Context) {}
}
