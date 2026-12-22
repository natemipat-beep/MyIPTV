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

/// One audio or subtitle track. `id` is VLC's track index (-1 on the subtitle list means "Off").
struct MediaTrack: Identifiable, Hashable {
    let id: Int32
    let name: String
}

/// Owns one VLC media player. Create it once per player screen and call `shutdown()` when done.
@Observable
final class VLCController: NSObject, VLCMediaPlayerDelegate {
    /// Audio tracks of the current stream (real tracks only).
    private(set) var audioTracks: [MediaTrack] = []
    /// Subtitle tracks, including an "Off" entry with id -1.
    private(set) var subtitleTracks: [MediaTrack] = []
    private(set) var currentAudio: Int32 = -1
    private(set) var currentSubtitle: Int32 = -1

    @ObservationIgnored private var appliedSavedAudio = false
    @ObservationIgnored private var appliedSavedSubtitle = false
    @ObservationIgnored private var loadGeneration = 0

    /// Main thread only.
    private(set) var status: VLCStatus = .idle

    /// Subtitle / audio delay in milliseconds. Per playback, never saved.
    private(set) var subtitleDelayMs = 0
    private(set) var audioDelayMs = 0

    /// The view VLC draws video into.
    let videoView: UIView = {
        let view = UIView()
        view.backgroundColor = .black
        return view
    }()

    @ObservationIgnored private let player = VLCMediaPlayer()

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

    /// Size of the decoded video in pixels (zero until known).
    var videoSize: CGSize { player.videoSize }

    /// Frame rate of the first video track, when VLC reports it.
    var frameRate: Double? {
        guard let tracks = player.media?.tracksInformation as? [[String: Any]] else { return nil }
        for track in tracks {
            guard let num = (track["frame_rate_num"] as? NSNumber)?.doubleValue,
                  let den = (track["frame_rate_den"] as? NSNumber)?.doubleValue,
                  num > 0, den > 0 else { continue }
            return num / den
        }
        return nil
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

    /// Playback speed (1.0 = normal).
    var rate: Float { player.rate }

    func setRate(_ r: Float) {
        player.rate = r
    }

    /// True while VLC is actually playing (not paused).
    var isPlaying: Bool { player.isPlaying }

    func load(_ url: URL) {
        if DemoMode.isOn {
            // UI tests: never open a stream. The status stays "loading" and the UI must still work.
            status = .loading
            loadGeneration += 1
            return
        }
        status = .loading
        loadGeneration += 1
        appliedSavedAudio = false
        appliedSavedSubtitle = false
        audioTracks = []
        subtitleTracks = []
        let media = VLCMedia(url: url)
        let caching = PlayerSettings.networkCaching
        media.addOption(":network-caching=\(caching)")
        media.addOption(":live-caching=\(caching)")
        media.addOption(":sub-text-scale=\(PlayerSettings.subtitleSize)")
        for option in PlayerSettings.subtitleStyleOptions { media.addOption(option) }
        media.addOption(":http-reconnect")
        media.addOption(":http-user-agent=VLC/3.0.20 LibVLC/3.0.20")
        player.media = media
        player.play()
        reapplyVolume()
    }

    // MARK: Delays (VLCKit 3 takes microseconds)

    func setSubtitleDelay(ms: Int) {
        subtitleDelayMs = ms
        player.currentVideoSubTitleDelay = ms * 1000
    }

    func setAudioDelay(ms: Int) {
        audioDelayMs = ms
        player.currentAudioPlaybackDelay = ms * 1000
    }

    func resetDelays() {
        setSubtitleDelay(ms: 0)
        setAudioDelay(ms: 0)
    }

    /// VLC may reset delays when a stream (re)opens: put the chosen ones back.
    private func reapplyDelays() {
        if subtitleDelayMs != 0 { player.currentVideoSubTitleDelay = subtitleDelayMs * 1000 }
        if audioDelayMs != 0 { player.currentAudioPlaybackDelay = audioDelayMs * 1000 }
    }

    // MARK: Preferred languages

    private static func words(_ text: String) -> Set<String> {
        Set(text.lowercased()
            .components(separatedBy: CharacterSet.letters.inverted)
            .filter { !$0.isEmpty })
    }

    /// preference: 1 = French, 2 = English, 3 = original (first track, audio only).
    private static func pickTrack(preference: Int, in tracks: [MediaTrack], allowOriginal: Bool) -> MediaTrack? {
        let real = tracks.filter { $0.id >= 0 }
        switch preference {
        case 1:
            let keys: Set<String> = ["fr", "fre", "fra", "français", "francais", "french"]
            return real.first { !words($0.name).isDisjoint(with: keys) }
        case 2:
            let keys: Set<String> = ["en", "eng", "english", "anglais"]
            return real.first { !words($0.name).isDisjoint(with: keys) }
        case 3:
            return allowOriginal ? real.first : nil
        default:
            return nil
        }
    }

    /// Applies the "Preferred audio" setting right now (used when it is changed in the menu).
    func applyPreferredAudio() {
        guard let track = Self.pickTrack(preference: PlayerSettings.preferredAudio, in: audioTracks, allowOriginal: true),
              track.id != currentAudio else { return }
        selectAudio(track.id)
    }

    /// Applies the "Preferred subtitles" setting right now (None turns subtitles off).
    func applyPreferredSubtitles() {
        let preference = PlayerSettings.preferredSubtitles
        if preference == 0 {
            if currentSubtitle >= 0 { selectSubtitle(-1) }
            return
        }
        guard let track = Self.pickTrack(preference: preference, in: subtitleTracks, allowOriginal: false),
              track.id != currentSubtitle else { return }
        selectSubtitle(track.id)
    }

    func setPaused(_ paused: Bool) {
        if paused {
            player.pause()
        } else {
            player.play()
        }
    }

    // MARK: Audio and subtitle tracks

    /// Reads the tracks VLC currently knows about and applies the remembered choice once.
    func refreshTracks() {
        let audioIDs = ((player.audioTrackIndexes as [Any]?) ?? []).compactMap { ($0 as? NSNumber)?.int32Value }
        let audioNames = ((player.audioTrackNames as [Any]?) ?? []).map { "\($0)" }
        var audio: [MediaTrack] = []
        for (i, id) in audioIDs.enumerated() where id >= 0 {
            audio.append(MediaTrack(id: id, name: i < audioNames.count ? audioNames[i] : "Track \(audio.count + 1)"))
        }

        let subIDs = ((player.videoSubTitlesIndexes as [Any]?) ?? []).compactMap { ($0 as? NSNumber)?.int32Value }
        let subNames = ((player.videoSubTitlesNames as [Any]?) ?? []).map { "\($0)" }
        var subs: [MediaTrack] = []
        for (i, id) in subIDs.enumerated() {
            let name = id < 0 ? "Off" : (i < subNames.count ? subNames[i] : "Subtitle \(subs.count + 1)")
            subs.append(MediaTrack(id: id, name: name))
        }
        if !subs.isEmpty && !subs.contains(where: { $0.id < 0 }) {
            subs.insert(MediaTrack(id: -1, name: "Off"), at: 0)
        }

        audioTracks = audio
        subtitleTracks = subs
        currentAudio = player.currentAudioTrackIndex
        currentSubtitle = player.currentVideoSubTitleIndex

        let defaults = UserDefaults.standard
        if !appliedSavedAudio, !audio.isEmpty {
            appliedSavedAudio = true
            if let saved = defaults.string(forKey: "player.audioName"),
               let match = audio.first(where: { $0.name == saved }) {
                if match.id != currentAudio {
                    player.currentAudioTrackIndex = match.id
                    currentAudio = match.id
                }
            } else if let pick = Self.pickTrack(preference: PlayerSettings.preferredAudio, in: audio, allowOriginal: true),
                      pick.id != currentAudio {
                player.currentAudioTrackIndex = pick.id
                currentAudio = pick.id
            }
        }
        if !appliedSavedSubtitle, subs.contains(where: { $0.id >= 0 }) {
            appliedSavedSubtitle = true
            if let saved = defaults.string(forKey: "player.subtitleName"), saved != "Off",
               let match = subs.first(where: { $0.name == saved }) {
                if match.id != currentSubtitle {
                    player.currentVideoSubTitleIndex = match.id
                    currentSubtitle = match.id
                }
            } else {
                let preference = PlayerSettings.preferredSubtitles
                if preference == 0 {
                    if currentSubtitle >= 0 {
                        player.currentVideoSubTitleIndex = -1
                        currentSubtitle = -1
                    }
                } else if let pick = Self.pickTrack(preference: preference, in: subs, allowOriginal: false),
                          pick.id != currentSubtitle {
                    player.currentVideoSubTitleIndex = pick.id
                    currentSubtitle = pick.id
                }
            }
        }
    }

    func selectAudio(_ id: Int32) {
        appliedSavedAudio = true
        player.currentAudioTrackIndex = id
        if let track = audioTracks.first(where: { $0.id == id }) {
            UserDefaults.standard.set(track.name, forKey: "player.audioName")
        }
        refreshTracks()
    }

    func selectSubtitle(_ id: Int32) {
        appliedSavedSubtitle = true
        player.currentVideoSubTitleIndex = id
        if let track = subtitleTracks.first(where: { $0.id == id }) {
            UserDefaults.standard.set(track.name, forKey: "player.subtitleName")
        }
        refreshTracks()
    }

    /// Tracks show up late in .ts streams, so look again a few times after playback starts.
    private func scheduleTrackRefreshes() {
        reapplyDelays()
        reapplyVolume()
        refreshTracks()
        let generation = loadGeneration
        for delay in [3.0, 8.0] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self, self.loadGeneration == generation else { return }
                self.refreshTracks()
            }
        }
    }

    // MARK: Volume (used by the ad-volume feature)

    /// 1.0 = normal volume, 0 = muted. VLC's audio volume is 0...200 with 100 = normal.
    @ObservationIgnored var volumeScale: Double = 1.0 {
        didSet { applyVolume() }
    }

    /// Number of the ad detector run in charge of `volumeScale`. The preview and the full-screen player share this
    /// controller, each with its own detector: the last one to start is in charge.
    @ObservationIgnored var adVolumeClaim = 0

    private func applyVolume() {
        let audio: VLCAudio? = player.audio
        let value = Int32(max(0, min(200, (100 * volumeScale).rounded())))
        audio?.volume = value
    }

    /// VLC may reset the volume when a stream (re)opens: put a lowered one back.
    private func reapplyVolume() {
        if volumeScale != 1.0 { applyVolume() }
    }

    // MARK: Snapshots

    /// Takes a small snapshot of the current video and returns the PNG bytes (nil when there is no picture
    /// or the file did not appear in about 500 ms). VLC writes the file asynchronously.
    @MainActor
    func captureSnapshotData(width: Int = 480) async -> Data? {
        guard player.isPlaying, player.hasVideoOut else { return nil }
        let size = player.videoSize
        guard size.width > 0, size.height > 0 else { return nil }
        let path = (NSTemporaryDirectory() as NSString).appendingPathComponent("logo-snap-\(UUID().uuidString).png")
        let manager = FileManager.default
        player.saveVideoSnapshot(at: path, withWidth: Int32(width), andHeight: 0)
        var lastSize: UInt64 = 0
        var data: Data?
        for _ in 0..<10 {
            try? await Task.sleep(for: .milliseconds(50))
            if let attributes = try? manager.attributesOfItem(atPath: path),
               let bytes = (attributes[.size] as? NSNumber)?.uint64Value, bytes > 0 {
                // Same size twice in a row: the file is complete.
                if bytes == lastSize {
                    data = try? Data(contentsOf: URL(fileURLWithPath: path))
                    break
                }
                lastSize = bytes
            }
        }
        try? manager.removeItem(atPath: path)
        return data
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
                let wasPlaying = self.status == .playing
                self.status = .playing
                if !wasPlaying { self.scheduleTrackRefreshes() }
            } else if state == .opening {
                self.status = .loading
            } else if state == .ended {
                self.status = .ended("stream ended")
            } else if state == .error {
                self.status = .ended(tr("VLC could not open the stream", "VLC n’a pas pu ouvrir le flux"))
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

// MARK: - Audio & Subtitles panel

/// Right-side card listing audio and subtitle tracks. Menu/Back closes it.
struct TrackPanel: View {
    let controller: VLCController
    let onClose: () -> Void

    @FocusState private var focusedRow: String?

    private var realSubtitles: [MediaTrack] { controller.subtitleTracks.filter { $0.id >= 0 } }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 12) {
                Image(systemName: "captions.bubble")
                Text(tr("Audio & Subtitles", "Audio et sous-titres"))
            }
            .font(.title3.bold())

            Text(tr("Audio", "Audio"))
                .font(.headline)
                .foregroundStyle(.secondary)
            if controller.audioTracks.count <= 1 {
                Text(tr("Only one track", "Une seule piste"))
                    .foregroundStyle(.secondary)
            }
            ForEach(controller.audioTracks) { track in
                row(track, selected: track.id == controller.currentAudio, key: "a\(track.id)") {
                    controller.selectAudio(track.id)
                }
            }

            Text(tr("Subtitles", "Sous-titres"))
                .font(.headline)
                .foregroundStyle(.secondary)
                .padding(.top, 8)
            if realSubtitles.isEmpty {
                Text(tr("None available", "Aucun"))
                    .foregroundStyle(.secondary)
            } else {
                ForEach(controller.subtitleTracks) { track in
                    row(track, selected: track.id == controller.currentSubtitle, key: "s\(track.id)") {
                        controller.selectSubtitle(track.id)
                    }
                }
            }

            // While the stream has not reported any track yet the panel would hold no focusable row and the
            // player (whose own focus is off while this panel is open) would ignore every button.
            if controller.audioTracks.isEmpty && realSubtitles.isEmpty {
                Button(tr("Close", "Fermer")) { onClose() }
                    .focused($focusedRow, equals: "close")
            }
        }
        .padding(36)
        .frame(width: 640, alignment: .leading)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .onExitCommand { onClose() }
        .onAppear {
            controller.refreshTracks()
            DispatchQueue.main.async {
                if controller.audioTracks.contains(where: { $0.id == controller.currentAudio }) {
                    focusedRow = "a\(controller.currentAudio)"
                } else if let first = controller.audioTracks.first {
                    focusedRow = "a\(first.id)"
                } else if let first = realSubtitles.first {
                    focusedRow = "s\(first.id)"
                } else {
                    focusedRow = "close"
                }
            }
        }
    }

    private func row(_ track: MediaTrack, selected: Bool, key: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                Text(track.id < 0 ? tr("Off", "Désactivés") : track.name)
                    .lineLimit(1)
                Spacer()
                if selected {
                    Image(systemName: "checkmark")
                }
            }
            .frame(maxWidth: .infinity)
        }
        .focused($focusedRow, equals: key)
    }
}
