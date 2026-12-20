import SwiftUI
import UIKit
import Libmpv

// MPV-based video engine (FFmpeg inside). Plays the provider's original .ts live streams,
// which avoids the expiring HLS addresses that made Apple's player drop every minute.
// Based on the tvOS demo in the MPVKit repository (Metal + MoltenVK rendering).

/// What the MPV engine is doing. Only read and written on the main thread.
enum MPVStatus: Equatable {
    case idle
    case loading
    case playing
    case buffering
    case ended(String)
}

/// Works around MoltenVK briefly setting the drawable size to 1×1, which causes flicker.
final class MPVMetalLayer: CAMetalLayer {
    override var drawableSize: CGSize {
        get { super.drawableSize }
        set {
            if Int(newValue.width) > 1 && Int(newValue.height) > 1 {
                super.drawableSize = newValue
            }
        }
    }
}

/// Owns one libmpv instance. Create it once per player screen and call `shutdown()` when done.
final class MPVController {
    /// Main thread only.
    private(set) var status: MPVStatus = .idle
    /// MPV's own recent warning/error messages, newest last. Main thread only.
    private(set) var recentMessages: [String] = []

    private var mpv: OpaquePointer?
    private let queue = DispatchQueue(label: "mpv.events", qos: .userInitiated)
    private var pendingURL: URL?

    deinit { shutdown() }

    // MARK: Setup

    /// Called by the video view once its Metal layer exists.
    func attach(layer: CAMetalLayer) {
        guard mpv == nil, let handle = mpv_create() else { return }
        mpv = handle

        // mpv draws into this layer (pointer passed as an int64, as in the MPVKit demo).
        var layerRef = layer
        mpv_set_option(handle, "wid", MPV_FORMAT_INT64, &layerRef)

        let options: [(String, String)] = [
            // Video output, as in the MPVKit tvOS demo.
            ("vo", "gpu-next"),
            ("gpu-api", "vulkan"),
            ("gpu-context", "moltenvk"),
            ("hwdec", "videotoolbox"),
            ("video-rotate", "no"),
            // Stay alive between streams; we decide when to reload.
            ("idle", "yes"),
            ("keep-open", "no"),
            ("terminal", "no"),
            // Network and buffering for live IPTV.
            ("user-agent", "VLC/3.0.20 LibVLC/3.0.20"),
            ("network-timeout", "10"),
            ("cache", "yes"),
            ("cache-secs", "20"),
            ("demuxer-max-bytes", "50MiB"),
            ("demuxer-readahead-secs", "10"),
            ("stream-lavf-o", "reconnect=1,reconnect_streamed=1,reconnect_delay_max=5"),
            ("demuxer-lavf-o", "fflags=+discardcorrupt"),
            // Subtitles are not used for live TV.
            ("sid", "no"),
        ]
        for (name, value) in options {
            mpv_set_option_string(handle, name, value)
        }

        // Collect warnings and errors so failures can be shown in Settings → Recent Errors.
        mpv_request_log_messages(handle, "warn")
        guard mpv_initialize(handle) >= 0 else {
            mpv_terminate_destroy(handle)
            mpv = nil
            status = .ended("MPV could not start")
            return
        }

        mpv_observe_property(handle, 0, "paused-for-cache", MPV_FORMAT_FLAG)

        mpv_set_wakeup_callback(handle, { context in
            guard let context else { return }
            let controller = Unmanaged<MPVController>.fromOpaque(context).takeUnretainedValue()
            controller.readEvents()
        }, Unmanaged.passUnretained(self).toOpaque())

        if let url = pendingURL {
            pendingURL = nil
            load(url)
        }
    }

    // MARK: Control (main thread)

    func load(_ url: URL) {
        status = .loading
        recentMessages = []
        guard mpv != nil else {
            pendingURL = url
            return
        }
        command(["loadfile", url.absoluteString, "replace"])
        setPaused(false)
    }

    func setPaused(_ paused: Bool) {
        guard let handle = mpv else { return }
        mpv_set_property_string(handle, "pause", paused ? "yes" : "no")
    }

    func shutdown() {
        guard let handle = mpv else { return }
        mpv_set_wakeup_callback(handle, nil, nil)
        mpv = nil
        queue.async {
            mpv_terminate_destroy(handle)
        }
    }

    private func command(_ args: [String]) {
        guard let handle = mpv else { return }
        var cargs: [UnsafePointer<CChar>?] = args.map { (s: String) -> UnsafePointer<CChar>? in UnsafePointer<CChar>?(strdup(s)) } + [nil]
        defer {
            for pointer in cargs {
                if let pointer { free(UnsafeMutablePointer(mutating: pointer)) }
            }
        }
        mpv_command(handle, &cargs)
    }

    // MARK: Events (mpv thread → main thread)

    fileprivate func readEvents() {
        queue.async { [weak self] in
            guard let self else { return }
            while let handle = self.mpv {
                guard let event = mpv_wait_event(handle, 0) else { break }
                if event.pointee.event_id == MPV_EVENT_NONE { break }
                self.handle(event.pointee)
            }
        }
    }

    private func handle(_ event: mpv_event) {
        switch event.event_id {
        case MPV_EVENT_START_FILE:
            publish(.loading)

        case MPV_EVENT_PLAYBACK_RESTART:
            publish(.playing)

        case MPV_EVENT_END_FILE:
            guard let data = event.data else { return }
            let info = data.assumingMemoryBound(to: mpv_event_end_file.self).pointee
            if info.reason == MPV_END_FILE_REASON_EOF {
                publish(.ended("stream ended"))
            } else if info.reason == MPV_END_FILE_REASON_ERROR {
                let message = String(cString: mpv_error_string(info.error))
                publish(.ended("error: \(message)"))
            }
            // MPV_END_FILE_REASON_STOP happens when we load a new stream: ignore.

        case MPV_EVENT_LOG_MESSAGE:
            guard let data = event.data else { return }
            let message = data.assumingMemoryBound(to: mpv_event_log_message.self).pointee
            let prefix = message.prefix.map { String(cString: $0) } ?? "mpv"
            let text = message.text.map { String(cString: $0) } ?? ""
            let line = "\(prefix): \(text.trimmingCharacters(in: .whitespacesAndNewlines))"
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.recentMessages.append(line)
                if self.recentMessages.count > 6 {
                    self.recentMessages.removeFirst(self.recentMessages.count - 6)
                }
            }

        case MPV_EVENT_PROPERTY_CHANGE:
            guard let data = event.data else { return }
            let property = data.assumingMemoryBound(to: mpv_event_property.self).pointee
            guard String(cString: property.name) == "paused-for-cache",
                  property.format == MPV_FORMAT_FLAG,
                  let value = property.data else { return }
            let buffering = value.assumingMemoryBound(to: Int32.self).pointee != 0
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                if buffering, self.status == .playing {
                    self.status = .buffering
                } else if !buffering, self.status == .buffering {
                    self.status = .playing
                }
            }

        default:
            break
        }
    }

    private func publish(_ newStatus: MPVStatus) {
        DispatchQueue.main.async { [weak self] in
            self?.status = newStatus
        }
    }
}

// MARK: - SwiftUI bridge

final class MPVViewController: UIViewController {
    private let controller: MPVController
    private let metalLayer = MPVMetalLayer()

    init(controller: MPVController) {
        self.controller = controller
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        metalLayer.frame = view.bounds
        metalLayer.contentsScale = UIScreen.main.nativeScale
        metalLayer.framebufferOnly = true
        metalLayer.backgroundColor = UIColor.black.cgColor
        view.layer.addSublayer(metalLayer)
        controller.attach(layer: metalLayer)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        metalLayer.frame = view.bounds
    }
}

struct MPVVideoView: UIViewControllerRepresentable {
    let controller: MPVController

    func makeUIViewController(context: Context) -> MPVViewController {
        MPVViewController(controller: controller)
    }

    func updateUIViewController(_ uiViewController: MPVViewController, context: Context) {}
}
