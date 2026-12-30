import SwiftUI
import AVFoundation
import Combine
import UIKit

/// Full-screen live player.
/// Remote: up/down = change channel (while the buttons and menus are hidden), left/right or click =
/// show info and the round buttons (favourite, audio & subtitles, settings), play/pause = pause,
/// Menu/Back = close menu, then hide the buttons, then leave.
struct PlayerScreen: View {
    let channels: [Channel]
    /// Live TV preview handed over for the zoom transition (nil = plain full-screen start).
    let handoff: LiveHandoff?
    /// Lets the presenting screen know whether this player is really on screen (focus watchdog).
    let presence: PlayerPresence?

    @Environment(AppModel.self) private var model
    @Environment(EPGStore.self) private var epg
    @Environment(LineupStore.self) private var lineup
    @Environment(\.dismiss) private var dismiss

    @State private var index: Int
    // A queue player lets us line up the next chunk of the stream before the current one ends.
    @State private var player = AVQueuePlayer()
    // VLC engine (default): plays the original .ts stream.
    // Set in init: the preview's controller when handed off, else a new one.
    @State private var vlc: VLCController
    /// False while the video still sits in the preview rectangle (zoom transition only).
    @State private var zoomed: Bool
    @State private var backdropOpacity: Double
    /// Banner, buttons and menus fade in after the zoom and out before the reverse zoom.
    @State private var controlsOpacity: Double
    @State private var closing = false
    /// Bumped to rebuild the invisible "screen" focus target if focus cannot land on it.
    @State private var screenFocusEpoch = 0
    /// True until the first stream start: a handed-off controller is already playing, so don't reload.
    @State private var handoffPending: Bool
    /// Lowers the volume during ads (logo detection). Owned by this screen, not by the controller.
    @State private var adDetector = LogoAdDetector()
    @State private var sleepTimer = SleepTimer()

    private var useVLC: Bool { model.playerEngine == .vlc }
    @State private var state: PlaybackState = .loading
    @State private var showBanner = true
    @State private var bannerHideTask: Task<Void, Never>?
    @State private var menu: LiveMenu?
    @State private var settingsPage: PlayerSettingKind?
    /// True while the round buttons are shown and focusable (VLC engine only).
    @State private var buttonsActive = false
    @State private var lastButton: LiveFocus = .tracks
    @FocusState private var focus: LiveFocus?
    /// What the ad button does: decided when the buttons get the remote, so that it cannot turn into the opposite
    /// just before it is pressed.
    @State private var adButtonLowers = false
    /// Round button the focus was on, and since when: tells whether the system has already moved it.
    @State private var settledButton: (target: LiveFocus?, since: Date) = (nil, .distantPast)
    /// Moving the on-screen info (clock, date…): the "screen" target keeps focus and gets the remote.
    @State private var widgetEditor: PlayerWidgetEditor?
    /// Placing the frame on the channel's logo (same way of using the remote).
    @State private var logoFrame: LogoFrameEditor?
    @State private var lastLogoFrame: LogoBox?

    /// Something is being placed over the video: the arrows, OK, Play/Pause and Back belong to it.
    private var isPlacing: Bool { widgetEditor != nil || logoFrame != nil }

    private enum LiveMenu { case tracks, settings }

    private enum LiveFocus: Hashable {
        case screen, favorite, tracks, settings
        /// "Not an ad" while the sound is lowered, "This is an ad" otherwise.
        case adButton
        /// Buttons of the "is this the channel logo?" card.
        case confirmYes, confirmNo
    }

    private enum PlaybackState: Equatable {
        case loading, buffering, reconnecting, playing, paused, failed(String)
    }

    /// Seconds of continuous stalling before the stream is reopened.
    private let stallTimeout: TimeInterval = 5
    /// When a provider sends fixed-length chunks, fetch the next one this many seconds before the end.
    private let prefetchLead: Double = 8
    /// Consecutive reconnect attempts before giving up.
    private let maxReconnects = 6

    private let zoomAnimation = Animation.spring(duration: 0.4, bounce: 0)

    init(channels: [Channel], startIndex: Int, handoff: LiveHandoff? = nil, presence: PlayerPresence? = nil) {
        self.channels = channels
        self.handoff = handoff
        self.presence = presence
        _vlc = State(initialValue: handoff?.controller ?? VLCController())
        _zoomed = State(initialValue: handoff == nil)
        _backdropOpacity = State(initialValue: handoff == nil ? 1 : 0)
        _controlsOpacity = State(initialValue: handoff == nil ? 1 : 0)
        _handoffPending = State(initialValue: handoff != nil)
        _index = State(initialValue: min(max(startIndex, 0), max(channels.count - 1, 0)))
    }

    private var channel: Channel? {
        channels.indices.contains(index) ? channels[index] : nil
    }

    /// The logo confirmation overlay is up (it owns the remote).
    private var confirmingLogo: Bool {
        useVLC && !closing && adDetector.templateToConfirm != nil
    }

    var body: some View {
        ZStack {
            // Opaque black (the cover itself is clear so the zoom shows the Live TV screen behind).
            Color.black.opacity(backdropOpacity)

            UITestMarker(id: "player.live")   // invisible, UI tests only

            // The "screen" focus target is its own invisible view, NOT the container holding the round
            // buttons: a focusable parent around focusable buttons could leave nothing focused when the
            // buttons hid (remote frozen). Rebuilt via screenFocusEpoch if focus still can't land.
            Color.clear
                .contentShape(Rectangle())
                .focusable((!buttonsActive || sleepTimer.warningShown) && menu == nil && !confirmingLogo)
                .focused($focus, equals: .screen)
                .focusEffectDisabled()
                .id(screenFocusEpoch)
                .onTapGesture {
                    guard menu == nil, !confirmingLogo else { return }
                    // Sleep warning: OK means "continue watching".
                    if sleepTimer.warningShown {
                        sleepTimer.extend()
                        return
                    }
                    if isPlacing {
                        widgetEditor?.ok()
                        logoFrame?.ok()
                        fitLogoFrame()
                        return
                    }
                    if buttonsActive {
                        // Buttons shown but focus stuck here: hand it to the buttons.
                        focus = lastButton
                    } else {
                        activateButtons()
                    }
                }

            videoLayer

            ZStack {
            switch state {
            case .loading, .buffering:
                ProgressView()
                    .scaleEffect(1.5)
            case .reconnecting:
                VStack(spacing: 24) {
                    ProgressView()
                        .scaleEffect(1.5)
                    Text(tr("Reconnecting…", "Reconnexion…"))
                        .font(.title3)
                        .foregroundStyle(.white.opacity(0.85))
                }
            case .failed(let message):
                VStack(spacing: 20) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 70))
                        .foregroundStyle(.orange)
                    Text(tr("Can't play this channel", "Impossible de lire cette chaîne"))
                        .font(.title2.bold())
                    Text(message)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 1100)
                    Text(tr("Press up or down to try another channel.", "Appuyez sur haut ou bas pour essayer une autre chaîne."))
                        .foregroundStyle(.secondary)
                }
            case .paused:
                Image(systemName: "pause.fill")
                    .font(.system(size: 90))
                    .foregroundStyle(.white.opacity(0.85))
            case .playing:
                EmptyView()
            }

            // Clock, date… (hidden behind the menus) and the ad volume messages.
            if let channel, !confirmingLogo, logoFrame == nil {
                PlayerWidgetsLayer(channel: channel,
                                   bannerShown: showBanner,
                                   adPercent: useVLC && adDetector.isLowered ? adDetector.loweredPercent : nil,
                                   logoStatus: logoStatusText,
                                   adMessagesOnly: menu != nil,
                                   editor: $widgetEditor)
                    .transition(.opacity)
            }

            if let logoFrame, menu == nil {
                LogoFrameOverlay(editor: logoFrame, aspect: videoAspect)
            }

            if showBanner, !confirmingLogo, !isPlacing, let channel {
                VStack {
                    Spacer()
                    ZStack(alignment: .bottomTrailing) {
                        ChannelBanner(channel: channel,
                                      position: index + 1,
                                      total: channels.count,
                                      isFavorite: false,  // Live TV favourites were dropped
                                      now: epg.current(for: channel.id),
                                      next: epg.next(for: channel.id),
                                      showTrackHint: useVLC)
                        // The round buttons show whenever the banner does; they take focus once
                        // activated (OK, left or right), so up/down still change channel meanwhile.
                        if useVLC {
                            buttonRow(for: channel)
                                .disabled(menu != nil || !buttonsActive)
                                .padding(.trailing, 90)
                                .padding(.bottom, 70)
                        }
                    }
                }
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }

            if useVLC && menu == .tracks {
                HStack {
                    Spacer()
                    TrackPanel(controller: vlc) { closeMenu() }
                }
                .padding(.trailing, 80)
                .transition(.move(edge: .trailing).combined(with: .opacity))
            } else if useVLC && menu == .settings {
                VStack {
                    Spacer()
                    HStack {
                        Spacer()
                        PlayerSettingsMenu(controller: vlc, includeSeekInterval: false, page: $settingsPage, adDetector: adDetector,
                                           sleepTimer: sleepTimer, onEditWidgets: { startWidgetEditor(moving: $0) },
                                           onFrameLogo: { startLogoFrame(adding: $0) })
                    }
                }
                .padding(.trailing, 90)
                .padding(.bottom, 190)
                .transition(.opacity)
            }

            logoQuestionLayer

            if sleepTimer.warningShown {
                SleepWarningBanner(seconds: sleepTimer.remaining)
            }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .opacity(controlsOpacity)
        }
        .ignoresSafeArea()
        .onAppear {
            presence?.isOnScreen = true
            focus = .screen
            startZoomIn()
            // "End of the show": the programme on air on the channel watched when it is chosen.
            sleepTimer.configure(content: .show) { [epg] in
                channel.flatMap { epg.current(for: $0.id)?.end }
            }
        }
        .onChange(of: sleepTimer.warningShown) { _, shown in
            if shown { showSleepWarning() }
        }
        .onChange(of: sleepTimer.firedCount) { _, _ in sleepTimerFired() }
        .onChange(of: buttonsActive) { _, active in
            // The buttons are enabled in the same update: give it a moment, then retry once, so focus
            // never stays on the (now non-focusable) screen while the buttons are active.
            for delay in [0.05, 0.3] {
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                    guard menu == nil, !confirmingLogo, buttonsActive == active else { return }
                    let target: LiveFocus = active ? lastButton : .screen
                    if focus != target { focus = target }
                }
            }
        }
        .onChange(of: focus) { _, new in
            settledButton = (new, Date())
            guard let new, new != .screen, new != .confirmYes, new != .confirmNo else { return }
            lastButton = new
            if buttonsActive { revealBanner() }
        }
        .onChange(of: confirmingLogo) { _, confirming in
            logoQuestionChanged(confirming)
        }
        .onChange(of: adDetector.framingCount) { fitLogoFrame() }
        .onChange(of: logoFrame == nil) { _, closed in
            if closed { adDetector.endFraming() }
        }
        .onChange(of: adDetector.transientMessage) { _, message in
            // E.g. "Logo not found" after "No, try again", when the menu is already closed.
            if message != nil && menu == nil && !closing { revealBanner() }
        }
        .onMoveCommand { direction in
            // Logo question: only move between its two buttons (never change channel).
            if confirmingLogo {
                switch direction {
                case .left: focus = .confirmYes
                case .right: focus = .confirmNo
                default: break
                }
                return
            }
            if isPlacing {
                if !sleepTimer.warningShown {
                    widgetEditor?.handle(direction)
                    logoFrame?.handle(direction)
                }
                return
            }
            // Round buttons shown: left/right move between them explicitly (the focus engine did not
            // reliably move from 💬 to ⚙). Setting the target directly is idempotent if it also moved.
            if buttonsActive && menu == nil {
                guard showsAdButton else {
                    switch direction {
                    case .right: focus = .settings
                    case .left: focus = .tracks
                    default: break
                    }
                    return
                }
                // Three buttons: one step, unless the system has just made it.
                let row: [LiveFocus] = [.adButton, .tracks, .settings]
                guard direction == .left || direction == .right, focus == settledButton.target,
                      Date().timeIntervalSince(settledButton.since) > 0.1,
                      let current = focus, let place = row.firstIndex(of: current) else { return }
                focus = row[min(max(place + (direction == .right ? 1 : -1), 0), row.count - 1)]
                return
            }
            // Only while the buttons and menus are hidden.
            // (focus may briefly be nil, e.g. right after a menu closed: the arrows must still work.)
            guard focus == .screen || focus == nil, menu == nil else { return }
            switch direction {
            case .up: zap(by: -1)
            case .down: zap(by: 1)
            default: if !sleepTimer.warningShown { activateButtons() }
            }
        }
        .onPlayPauseCommand {
            if logoFrame?.mode == .aim {
                logoFrame?.ok()
                fitLogoFrame()
            } else if let frame = logoFrame {
                logoFrame = nil
                lastLogoFrame = frame.box
                adDetector.learnLogo(in: frame.box, adding: frame.adding)
                // Shows the progress of the learning.
                revealBanner()
            } else if widgetEditor != nil {
                endWidgetEditor(save: true)
            } else if !confirmingLogo {
                togglePause()
            }
        }
        .onExitCommand {
            if sleepTimer.warningShown {
                // Closes the warning only: never leaves on this press.
                sleepTimer.extend()
            } else if confirmingLogo {
                adDetector.cancelConfirmation()
            } else if let frame = logoFrame, frame.mode != .aim {
                logoFrame?.backToCross()
            } else if logoFrame != nil {
                logoFrame = nil
            } else if widgetEditor != nil {
                endWidgetEditor(save: false)
            } else if settingsPage != nil {
                settingsPage = nil
            } else if menu != nil {
                closeMenu()
            } else if buttonsActive || showBanner {
                // Back with the channel banner on screen only hides it; the next Back leaves.
                hideBanner()
            } else {
                leave()
            }
        }
        .task(id: index) { await play() }
        .task(id: index) {
            guard let channel, let client = model.client else { return }
            await epg.request(streamID: channel.id, client: client)
        }
        .task(id: channel?.id) { await trackWatchTime() }
        .task { await focusWatchdog() }
        .task(id: channel?.id) {
            guard useVLC, let channel else { return }
            guard !DemoMode.isOn else { return }   // demo mode: ad detection does nothing
            await adDetector.run(controller: vlc, channelID: channel.id, channelName: channel.name) { model.log($0) }
        }
        .onDisappear {
            presence?.isOnScreen = false
            presence?.closingSince = nil
            bannerHideTask?.cancel()
            sleepTimer.cancel()
            // Puts the sound back to normal, unless the preview goes on with a lowered volume (still in an ad).
            adDetector.stop()
            // A handed-off controller belongs to the Live TV preview, which keeps playing.
            if handoff == nil { vlc.shutdown() }
            player.pause()
            player.removeAllItems()
        }
    }

    // MARK: On-screen info

    /// With the banner: only short messages, or the whole technical line if the user asked for the details.
    private var logoStatusText: String? {
        // Editor: something to place, even with nothing to say.
        if widgetEditor != nil { return AdSettings.showDetails ? adDetector.diagnosticsLine : "" }
        guard useVLC, showBanner, !confirmingLogo, !isPlacing, AdSettings.enabled else { return nil }
        return AdSettings.showDetails ? adDetector.diagnosticsLine : adDetector.shortMessage
    }

    /// Small icon beside the round buttons while the ad volume is not ready on this channel.
    private var adVolumeSymbol: String? {
        guard AdSettings.enabled, state == .playing else { return nil }
        return adDetector.bannerSymbol
    }

    /// From the ⚙ menu: closes everything and gives the remote to the editor, through the screen target.
    private func startWidgetEditor(moving selected: PlayerWidgetKind? = nil) {
        guard !confirmingLogo, !closing, let editor = PlayerWidgetEditor(store: .shared, selected: selected) else { return }
        settingsPage = nil
        withAnimation(.easeIn(duration: 0.2)) {
            menu = nil
            widgetEditor = editor
        }
        giveRemoteToPlacing()
    }

    /// From the ⚙ menu, or after "No" to the logo found in the frame.
    private func startLogoFrame(adding: Bool) {
        guard useVLC, !closing else { return }
        settingsPage = nil
        withAnimation(.easeIn(duration: 0.2)) {
            menu = nil
            logoFrame = LogoFrameEditor(adding: adding, box: adDetector.startingFrame(adding: adding))
        }
        adDetector.beginFraming()
        giveRemoteToPlacing()
    }

    /// The frame takes the size of the logo under the cross; the arrows then adjust it if needed.
    private func fitLogoFrame() {
        guard var frame = logoFrame, frame.acceptsFit else { return }
        adDetector.fit(&frame)
        withAnimation(.easeOut(duration: 0.2)) { logoFrame = frame }
    }

    private func giveRemoteToPlacing() {
        hideBanner()
        for delay in [0.05, 0.3] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                guard isPlacing, menu == nil, !confirmingLogo, !closing else { return }
                if focus != .screen { focus = .screen }
            }
        }
    }

    private func endWidgetEditor(save: Bool) {
        if save, let widgetEditor { PlayerWidgetStore.shared.apply(widgetEditor) }
        withAnimation(.easeOut(duration: 0.2)) { widgetEditor = nil }
    }

    // MARK: Sleep timer

    /// Last minute: close the menu and buttons so that OK reaches the screen target.
    private func showSleepWarning() {
        // The logo question owns the remote: leave it (Back still extends the timer).
        guard !confirmingLogo, !closing else { return }
        settingsPage = nil
        withAnimation(.easeIn(duration: 0.2)) { menu = nil }
        hideBanner()
        for delay in [0.05, 0.3] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                guard sleepTimer.warningShown, menu == nil, !confirmingLogo, !closing else { return }
                if focus != .screen { focus = .screen }
            }
        }
    }

    private func sleepTimerFired() {
        guard !closing else { return }
        widgetEditor = nil
        logoFrame = nil
        model.log("Sleep timer: stopped playback")
        SleepTimer.firedAt = Date()
        // .paused also stops the stream watchdog from reopening the stream.
        state = .paused
        if useVLC {
            vlc.setPaused(true)
            // A handed-off controller stays paused in the preview: reload it on the next full screen.
            if handoff != nil { SleepTimer.pausedController = vlc }
        } else {
            player.pause()
        }
        settingsPage = nil
        menu = nil
        hideBanner()
        leave()
    }

    // MARK: Logo confirmation

    /// Display shape of the video: from the detector's snapshot, else VLC's video size, else 16:9.
    private var videoAspect: CGFloat {
        if adDetector.candidateAspect > 0 { return CGFloat(adDetector.candidateAspect) }
        let size = vlc.videoSize
        return size.width > 0 && size.height > 0 ? size.width / size.height : 16.0 / 9.0
    }

    /// Traced candidate logo over the video, and the question.
    @ViewBuilder
    private var logoQuestionLayer: some View {
        if confirmingLogo, let template = adDetector.templateToConfirm {
            LogoOutline(template: template, aspect: videoAspect)
            logoQuestionCard
        }
    }

    private var logoQuestionCard: some View {
        VStack {
            Spacer()
            VStack(spacing: 28) {
                Text(adDetector.confirmingAddedLogo
                     ? tr("Is this the channel's other logo?", "Est-ce l'autre logo de la chaîne ?")
                     : tr("Is this the channel logo?", "Est-ce le logo de la chaîne ?"))
                    .font(.system(size: 34, weight: .bold))
                HStack(spacing: 32) {
                    Button(tr("Yes, save it", "Oui, l'enregistrer")) { adDetector.confirmCandidate() }
                        .focused($focus, equals: .confirmYes)
                    Button(tr("No, try again", "Non, réessayer")) { refuseLogo() }
                        .focused($focus, equals: .confirmNo)
                }
            }
            .padding(.horizontal, 48)
            .padding(.vertical, 36)
            .background(RoundedRectangle(cornerRadius: 22, style: .continuous).fill(Color.black.opacity(0.75)))
            .padding(.bottom, 80)
        }
    }

    /// "No, try again": a logo found in the user's frame brings that frame back, slightly wrong places are common.
    private func refuseLogo() {
        guard adDetector.confirmingFramedLogo else {
            adDetector.rejectCandidate()
            return
        }
        let adding = adDetector.confirmingAddedLogo
        let last = lastLogoFrame
        adDetector.refuseFramedCandidate()
        startLogoFrame(adding: adding)
        // Same size as before: the automatic one was refused. It is sized again once the cross moves.
        if let last { logoFrame = LogoFrameEditor(adding: adding, box: last, keepsSize: true) }
    }

    /// Opening the question closes the menu, banner and buttons; closing it gives the screen its focus back.
    private func logoQuestionChanged(_ confirming: Bool) {
        if confirming {
            widgetEditor = nil
            logoFrame = nil
            bannerHideTask?.cancel()
            settingsPage = nil
            withAnimation(.easeIn(duration: 0.2)) {
                menu = nil
                showBanner = false
                buttonsActive = false
            }
        } else if !closing, !isPlacing {
            // Shows the outcome: "Logo saved", or the progress of the new try.
            revealBanner()
        }
        // Same as for the round buttons: give the new focus targets a moment, then retry once.
        for delay in [0.05, 0.3] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                guard confirmingLogo == confirming, menu == nil, !closing else { return }
                if confirming {
                    if focus != .confirmYes && focus != .confirmNo { focus = .confirmYes }
                } else if !buttonsActive && focus != .screen {
                    focus = .screen
                }
            }
        }
    }

    // MARK: Zoom transition

    /// The video: full screen, or (with a handoff, before zooming in / while zooming out) the preview rectangle.
    private var videoLayer: some View {
        GeometryReader { geo in
            let rect = videoRect(in: geo.size)
            ZStack {
                if useVLC {
                    VLCVideoView(controller: vlc)
                } else {
                    PlayerLayerView(player: player)
                }
            }
            .frame(width: rect.width, height: rect.height)
            .clipShape(RoundedRectangle(cornerRadius: zoomed ? 0 : 16, style: .continuous))
            .position(x: rect.midX, y: rect.midY)
        }
        .ignoresSafeArea()
    }

    private func videoRect(in size: CGSize) -> CGRect {
        if let handoff, !zoomed { return handoff.frame }
        return CGRect(origin: .zero, size: size)
    }

    /// Grows the video from the preview rectangle to full screen, then fades the controls in.
    private func startZoomIn() {
        guard handoff != nil, !zoomed else { return }
        // Next run-loop turn, so the first layout (video in the preview rectangle) is on screen first.
        DispatchQueue.main.async {
            withAnimation(zoomAnimation) {
                zoomed = true
                backdropOpacity = 1
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                withAnimation(.easeOut(duration: 0.25)) { controlsOpacity = 1 }
            }
        }
    }

    /// Back at the top level: with a handoff, fade the controls, shrink the video into the preview, then close.
    private func leave() {
        guard let handoff, useVLC else {
            dismiss()
            return
        }
        guard !closing else { return }
        closing = true
        presence?.closingSince = Date()
        bannerHideTask?.cancel()
        withAnimation(.easeIn(duration: 0.15)) { controlsOpacity = 0 }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
            withAnimation(zoomAnimation) {
                zoomed = false
                backdropOpacity = 0
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) {
                // The preview takes its video view back, then the (now empty, clear) cover closes without animation.
                handoff.reclaim()
                var transaction = Transaction()
                transaction.disablesAnimations = true
                withTransaction(transaction) {
                    dismiss()
                    // Also clear the presenting screen's session: if dismiss() is ignored, an invisible
                    // (clear) player would otherwise stay on top and swallow every remote press.
                    handoff.close()
                }
                // Safety net: still on screen a second later? Allow Back again and retry.
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                    restoreAfterFailedLeave()
                    handoff.close()
                }
            }
        }
    }

    /// The leave animation ran but this screen is still here: make it visible and usable again
    /// (otherwise it would sit on top as an invisible, clear cover that swallows every remote press).
    private func restoreAfterFailedLeave() {
        closing = false
        presence?.closingSince = nil
        withAnimation(.easeOut(duration: 0.2)) {
            zoomed = true
            backdropOpacity = 1
            controlsOpacity = 1
        }
    }

    /// Safety net, once a second (main actor): a "leave" that has not finished after 2 s is retried, and a
    /// visible player (no menu, not closing) where nothing has focus for 2 checks in a row gets focus back.
    @MainActor
    private func focusWatchdog() async {
        var closingTicks = 0
        var noFocusTicks = 0
        var recoveries = 0
        while !Task.isCancelled {
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            if Task.isCancelled { return }
            ContentUpdater.shared.playerIsOpen()

            if closing {
                noFocusTicks = 0
                closingTicks += 1
                if closingTicks > 2 {
                    closingTicks = 0
                    model.log("Focus watchdog: player stuck closing, dismissing again")
                    if !DemoMode.isOn { ErrorReporter.autoReport(reason: "Focus watchdog: player stuck closing, dismissing again", model: model) }
                    dismiss()
                    handoff?.close()
                    restoreAfterFailedLeave()
                }
                continue
            }
            closingTicks = 0

            // Menus own their own focus states (not observable here): only check the plain player.
            guard menu == nil else { noFocusTicks = 0; continue }
            // Also a trap: round buttons active but focus still on the (non-focusable) screen target.
            // While the logo question is up, focus belongs on one of its two buttons.
            let confirming = confirmingLogo
            let onQuestion: Bool = focus == .confirmYes || focus == .confirmNo
            let trapped: Bool = focus == nil || (buttonsActive && focus == .screen)
            if confirming ? !onQuestion : trapped {
                noFocusTicks += 1
                if noFocusTicks >= 2 {
                    noFocusTicks = 0
                    // Second rescue in a row: rebuild the screen target first.
                    recoveries += 1
                    if recoveries >= 2 { screenFocusEpoch += 1 }
                    model.log("Focus watchdog: player had no focus, recovered")
                    if !DemoMode.isOn { ErrorReporter.autoReport(reason: "Focus watchdog: player had no focus, recovered", model: model) }
                    focus = confirming ? .confirmYes : (buttonsActive ? lastButton : .screen)
                }
            } else {
                noFocusTicks = 0
                recoveries = 0
            }
        }
    }

    // MARK: Watch time

    /// Adds the time the current channel is really playing (not paused, loading or failed) to the lineup ordering.
    /// Runs for one channel; SwiftUI cancels it when the channel changes or the player closes,
    /// and the last partial interval is counted then, so nothing is lost or counted twice.
    private func trackWatchTime() async {
        guard let id = channel?.id else { return }
        var last = Date()
        while true {
            do {
                try await Task.sleep(for: .seconds(15))
            } catch {
                if state == .playing { lineup.addWatchTime(channelID: id, seconds: Date().timeIntervalSince(last)) }
                return
            }
            let now = Date()
            if state == .playing { lineup.addWatchTime(channelID: id, seconds: now.timeIntervalSince(last)) }
            last = now
        }
    }

    // MARK: Actions

    private func zap(by step: Int) {
        guard channels.count > 1 else { return }
        index = (index + step + channels.count) % channels.count
        revealBanner()
    }

    /// Shows the info banner with the round buttons focused (VLC); the AVPlayer engine only shows the banner.
    private func activateButtons() {
        guard useVLC else {
            revealBanner()
            return
        }
        revealBanner()
        // Sound lowered: "Not an ad" is ready to be pressed.
        adButtonLowers = !adDetector.isLowered
        if adDetector.isLowered {
            lastButton = .adButton
        } else if lastButton == .adButton {
            lastButton = .tracks
        }
        buttonsActive = true
    }

    private func hideBanner() {
        bannerHideTask?.cancel()
        withAnimation(.easeIn(duration: 0.3)) {
            showBanner = false
            buttonsActive = false
        }
    }

    private func openMenu(_ kind: LiveMenu) {
        bannerHideTask?.cancel()
        settingsPage = nil
        lastButton = kind == .tracks ? .tracks : .settings
        withAnimation(.easeOut(duration: 0.25)) {
            menu = kind
            if kind == .tracks {
                showBanner = false
                buttonsActive = false
            }
        }
    }

    private func closeMenu() {
        guard menu != nil else { return }
        let wasTracks = menu == .tracks
        settingsPage = nil
        withAnimation(.easeIn(duration: 0.2)) { menu = nil }
        if wasTracks {
            // The panel had hidden the banner: bring it back with the buttons.
            activateButtons()
        } else {
            revealBanner()
            let target = lastButton
            DispatchQueue.main.async { focus = target }
        }
    }

    private func roundButton(_ symbol: String, _ target: LiveFocus, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
        }
        .buttonStyle(PlayerRoundButtonStyle())
        .focused($focus, equals: target)
    }

    /// Stays while it has the focus, whatever happens meanwhile.
    private var showsAdButton: Bool {
        adDetector.isLowered || adDetector.canMarkAd || (buttonsActive && lastButton == .adButton)
    }

    private func pressAdButton() {
        if adButtonLowers { adDetector.markAd() } else { adDetector.notAnAd() }
        lastButton = .tracks
        buttonsActive = false
    }

    private func buttonRow(for channel: Channel) -> some View {
        // Live TV: subtitles/audio and settings only (no favourite heart).
        HStack(spacing: 24) {
            if let adVolumeSymbol {
                Image(systemName: adVolumeSymbol)
                    .font(.system(size: 26, weight: .medium))
                    .foregroundStyle(.white.opacity(0.55))
                    .accessibilityLabel(tr("Ad volume not ready", "Volume des pubs pas encore prêt"))
            }
            if showsAdButton {
                let lowers = buttonsActive ? adButtonLowers : !adDetector.isLowered
                if buttonsActive && focus == .adButton {
                    Text(lowers ? tr("This is an ad", "C’est une pub") : tr("Not an ad", "Pas une pub"))
                        .font(.system(size: 26, weight: .semibold))
                        .foregroundStyle(.white)
                }
                roundButton(lowers ? "speaker.slash" : "speaker.wave.2", .adButton) { pressAdButton() }
                    .accessibilityLabel(lowers ? tr("This is an ad: lower the sound", "C’est une pub : baisser le son")
                                        : tr("Not an ad: normal sound", "Pas une pub : son normal"))
            }
            roundButton("captions.bubble", .tracks) { openMenu(.tracks) }
            roundButton("gearshape", .settings) { openMenu(.settings) }
        }
    }

    private func togglePause() {
        if useVLC {
            if state == .paused {
                // Live TV: reload so playback resumes at "now", not where it was paused.
                state = .loading
                if let channel, let url = model.client?.streamURL(for: channel, format: .ts) {
                    vlc.load(url)
                }
            } else {
                vlc.setPaused(true)
                state = .paused
                revealBanner()
            }
            return
        }
        if state == .paused {
            // Live TV: jump back to "now" instead of resuming from where it was paused.
            player.currentItem?.seek(to: .positiveInfinity, completionHandler: nil)
            player.play()
            state = .buffering
        } else {
            player.pause()
            state = .paused
            revealBanner()
        }
    }

    private func revealBanner() {
        withAnimation(.easeOut(duration: 0.25)) { showBanner = true }
        bannerHideTask?.cancel()
        bannerHideTask = Task {
            try? await Task.sleep(for: .seconds(6))
            guard !Task.isCancelled, menu == nil else { return }
            withAnimation(.easeIn(duration: 0.4)) {
                showBanner = false
                buttonsActive = false
            }
        }
    }

    private func play() async {
        // Remembered for the Live TV list: it selects the last channel watched here.
        LastLivePlay.channelID = channel?.id
        if useVLC {
            await playWithVLC()
            return
        }
        guard let channel, let url = model.client?.streamURL(for: channel, format: .m3u8) else {
            state = .failed(tr("Missing login details.", "Identifiants de connexion manquants."))
            return
        }
        state = .loading
        revealBanner()
        model.addRecent(channel)
        openStream(url)

        // Watchdog: once a second, look at what the player is really doing.
        // The spinner only shows while video is actually waiting, and a stream that
        // stalls or ends is reopened automatically. Cancelled when the channel changes.
        var reconnects = 0
        var waitingSince: Date?
        var loggedChunked = false

        while !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(500))
            if Task.isCancelled { return }
            if state == .paused { waitingSince = nil; continue }
            var needsReconnect = false
            var reason = ""

            if let item = player.currentItem {
            // A finite duration means the provider sends a fixed chunk instead of a live playlist.
            let duration = item.duration
            let isChunk = duration.isNumeric && duration.seconds > 0
            let remaining = isChunk ? duration.seconds - item.currentTime().seconds : .infinity

            if isChunk && !loggedChunked {
                loggedChunked = true
                model.log("\(channel.name): provider sends \(Int(duration.seconds))s chunks, chaining them")
            }

            // Line up the next chunk before this one ends, so playback continues without a gap.
            if isChunk && remaining < prefetchLead && player.items().count < 2 {
                player.insert(makeItem(url), after: nil)
            }

            if item.status == .failed {
                needsReconnect = true
                reason = item.error?.localizedDescription ?? tr("Unknown playback error.", "Erreur de lecture inconnue.")
                if let detail = networkErrorDetail(item) { reason += " (\(detail))" }
            } else {
                switch player.timeControlStatus {
                case .playing:
                    state = .playing
                    waitingSince = nil
                    reconnects = 0
                default:
                    if state == .playing { state = .buffering }
                    let since = waitingSince ?? Date()
                    waitingSince = since
                    let stalledFor = Date().timeIntervalSince(since)
                    if isChunk && remaining < 0.5 {
                        if player.items().count >= 2 {
                            // Next chunk is already lined up: switch to it.
                            player.advanceToNextItem()
                            player.play()
                            waitingSince = nil
                        } else {
                            needsReconnect = true
                            reason = tr("chunk ended", "segment terminé")
                        }
                    } else if player.timeControlStatus == .paused && stalledFor > 1 {
                        // Not waiting for data but stopped: the live stream ended. Reopen right away.
                        needsReconnect = true
                        reason = tr("stream ended", "flux terminé")
                        if let detail = networkErrorDetail(item) { reason += " (\(detail))" }
                    } else if stalledFor > stallTimeout {
                        needsReconnect = true
                        reason = tr("stream stalled", "flux bloqué")
                        if let detail = networkErrorDetail(item) { reason += " (\(detail))" }
                    }
                }
            }
            } else {
                // The queue player dropped the stream because it ended: reopen it right away.
                needsReconnect = true
                reason = tr("stream ended", "flux terminé")
            }

            if needsReconnect {
                if reconnects >= maxReconnects {
                    state = .failed(reason)
                    model.log("Gave up on \(channel.name): \(reason)")
                    return
                }
                reconnects += 1
                model.log("Reconnecting \(channel.name) (\(reconnects)/\(maxReconnects)): \(reason)")
                state = .reconnecting
                waitingSince = nil
                // First retry is immediate; later ones wait a little so we don't hammer the provider.
                if reconnects > 1 {
                    try? await Task.sleep(for: .seconds(Double(min(reconnects - 1, 3))))
                    if Task.isCancelled { return }
                }
                if state == .paused { continue }
                openStream(url)
            }
        }
    }

    /// VLC path: load the .ts stream and reopen it if it ends, errors, or stops advancing.
    private func playWithVLC() async {
        guard let channel, let url = model.client?.streamURL(for: channel, format: .ts) else {
            state = .failed(tr("Missing login details.", "Identifiants de connexion manquants."))
            return
        }
        // Handed-off preview already plays this channel: keep it running instead of reloading.
        let reuse = handoffPending && handoff?.channelID == channel.id && SleepTimer.pausedController !== vlc
        if SleepTimer.pausedController === vlc { SleepTimer.pausedController = nil }
        handoffPending = false
        handoff?.playingID = channel.id
        state = reuse && vlc.status == .playing ? .playing : .loading
        revealBanner()
        model.addRecent(channel)
        if !reuse { vlc.load(url) }

        var reconnects = 0
        var lastPosition: Int32 = -1
        var lastProgress = Date()
        var hasPlayed = false

        while !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(500))
            if Task.isCancelled { return }
            if state == .paused { lastProgress = Date(); continue }

            var trouble: String?
            let position = vlc.positionMs

            if case .ended(let why) = vlc.status {
                trouble = why
            } else if position != lastPosition && position > 0 {
                // The picture is moving: we're playing.
                lastPosition = position
                lastProgress = Date()
                hasPlayed = true
                state = .playing
                reconnects = 0
            } else {
                let stuckFor = Date().timeIntervalSince(lastProgress)
                if hasPlayed && stuckFor > 1.5 && state == .playing { state = .buffering }
                // Opening a stream can take a while; a stream that was playing gets less patience.
                let limit: TimeInterval = hasPlayed ? 10 : 20
                if stuckFor > limit {
                    trouble = hasPlayed ? tr("stream froze for \(Int(limit))s", "flux figé depuis \(Int(limit)) s") : tr("no picture after \(Int(limit))s", "aucune image après \(Int(limit)) s")
                }
            }

            guard let reason = trouble else { continue }

            if reconnects >= maxReconnects {
                state = .failed(reason)
                model.log("Gave up on \(channel.name): \(reason)")
                return
            }
            reconnects += 1
            model.log("Reconnecting \(channel.name) (\(reconnects)/\(maxReconnects)) [VLC]: \(reason)")
            state = .reconnecting
            if reconnects > 1 {
                try? await Task.sleep(for: .seconds(Double(min(reconnects - 1, 3))))
                if Task.isCancelled { return }
            }
            // Stopped meanwhile (pause, sleep timer): don't restart the stream.
            if state == .paused { continue }
            lastPosition = -1
            lastProgress = Date()
            hasPlayed = false
            vlc.load(url)
        }
    }

    private func makeItem(_ url: URL) -> AVPlayerItem {
        let item = AVPlayerItem(url: url)
        item.preferredForwardBufferDuration = 10
        return item
    }

    private func openStream(_ url: URL) {
        player.automaticallyWaitsToMinimizeStalling = true
        // Keep an ended stream in place (instead of dropping it) so the watchdog always sees it.
        player.actionAtItemEnd = .pause
        player.removeAllItems()
        player.insert(makeItem(url), after: nil)
        player.play()
    }

    /// The most recent network problem the player recorded, e.g. "HTTP 403".
    private func networkErrorDetail(_ item: AVPlayerItem) -> String? {
        guard let event = item.errorLog()?.events.last else { return nil }
        var parts: [String] = []
        if event.errorStatusCode != 0 { parts.append("code \(event.errorStatusCode)") }
        if let comment = event.errorComment, !comment.isEmpty { parts.append(comment) }
        return parts.isEmpty ? nil : parts.joined(separator: ", ")
    }
}

/// The crosshair, then the frame, that the user places on the logo.
private struct LogoFrameOverlay: View {
    let editor: LogoFrameEditor
    /// Video width / height.
    let aspect: CGFloat

    var body: some View {
        ZStack {
            GeometryReader { geo in
                let video = LogoOutline.fitted(aspect: aspect, in: geo.size)
                let unit = editor.unitRect
                let frame = CGRect(x: video.minX + unit.minX * video.width, y: video.minY + unit.minY * video.height,
                                   width: unit.width * video.width, height: unit.height * video.height)
                let cross = CGPoint(x: video.minX + editor.unitCrosshair.x * video.width,
                                    y: video.minY + editor.unitCrosshair.y * video.height)
                Canvas { context, size in
                    if editor.mode == .aim {
                        // Lines across the screen, open in the middle so that the logo stays visible.
                        let gap: CGFloat = 26
                        var lines = Path()
                        lines.move(to: CGPoint(x: 0, y: cross.y))
                        lines.addLine(to: CGPoint(x: cross.x - gap, y: cross.y))
                        lines.move(to: CGPoint(x: cross.x + gap, y: cross.y))
                        lines.addLine(to: CGPoint(x: size.width, y: cross.y))
                        lines.move(to: CGPoint(x: cross.x, y: 0))
                        lines.addLine(to: CGPoint(x: cross.x, y: cross.y - gap))
                        lines.move(to: CGPoint(x: cross.x, y: cross.y + gap))
                        lines.addLine(to: CGPoint(x: cross.x, y: size.height))
                        lines.addEllipse(in: CGRect(x: cross.x - gap, y: cross.y - gap, width: 2 * gap, height: 2 * gap))
                        context.stroke(lines, with: .color(.black.opacity(0.6)), lineWidth: 7)
                        context.stroke(lines, with: .color(LiveStyle.accent), lineWidth: 3)
                        let dot = CGRect(x: cross.x - 3, y: cross.y - 3, width: 6, height: 6)
                        context.fill(Path(ellipseIn: dot), with: .color(LiveStyle.accent))
                        return
                    }
                    // Darker around the frame, the picture untouched inside.
                    var around = Path(CGRect(origin: .zero, size: size))
                    around.addRect(frame)
                    context.fill(around, with: .color(.black.opacity(0.45)), style: FillStyle(eoFill: true))
                    context.stroke(Path(roundedRect: frame.insetBy(dx: -3, dy: -3), cornerRadius: 6),
                                   with: .color(LiveStyle.accent), lineWidth: 5)
                }
                if editor.mode != .aim {
                    // On the side of the frame that faces the middle of the screen.
                    LogoFrameModeBadge(isMoving: editor.mode == .move)
                        .position(x: min(max(frame.midX, 150), geo.size.width - 150),
                                  y: editor.isAtBottom ? frame.minY - 45 : frame.maxY + 45)
                }
            }
            PlayerEditorHelpBar(title: editor.title, text: editor.helpText, atTop: editor.isAtBottom)
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
    }
}

/// Next to the logo frame: what the arrows do now.
private struct LogoFrameModeBadge: View {
    let isMoving: Bool

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: isMoving ? "arrow.up.and.down.and.arrow.left.and.right"
                  : "arrow.up.left.and.arrow.down.right")
            Text(isMoving ? tr("Moving", "Déplacement") : tr("Sizing", "Taille"))
        }
        .font(.system(size: 26, weight: .bold))
        .foregroundStyle(.black)
        .lineLimit(1)
        .padding(.horizontal, 20)
        .padding(.vertical, 10)
        .background(Capsule().fill(LiveStyle.accent))
        .fixedSize()
    }
}

/// The candidate logo's pixels and a frame around them, over the aspect-fitted video.
private struct LogoOutline: View {
    let template: LogoTemplate
    /// Video width / height.
    let aspect: CGFloat

    var body: some View {
        GeometryReader { geo in
            let video = Self.fitted(aspect: aspect, in: geo.size)
            Canvas { context, _ in
                func place(_ unit: CGRect) -> CGRect {
                    CGRect(x: video.minX + unit.minX * video.width, y: video.minY + unit.minY * video.height,
                           width: unit.width * video.width, height: unit.height * video.height)
                }
                var pixels = Path()
                for cell in template.unitCells { pixels.addRect(place(cell)) }
                context.fill(pixels, with: .color(LiveStyle.accent.opacity(0.85)))
                if let bounds = template.unitBounds {
                    let frame = Path(roundedRect: place(bounds).insetBy(dx: -8, dy: -8), cornerRadius: 8)
                    context.stroke(frame, with: .color(LiveStyle.accent), lineWidth: 3)
                }
            }
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
    }

    static func fitted(aspect: CGFloat, in size: CGSize) -> CGRect {
        guard aspect > 0, size.width > 0, size.height > 0 else { return CGRect(origin: .zero, size: size) }
        var width = size.width
        var height = width / aspect
        if height > size.height {
            height = size.height
            width = height * aspect
        }
        return CGRect(x: (size.width - width) / 2, y: (size.height - height) / 2, width: width, height: height)
    }
}

/// Bottom info bar shown when changing channel.
private struct ChannelBanner: View {
    let channel: Channel
    let position: Int
    let total: Int
    let isFavorite: Bool
    let now: EPGEntry?
    let next: EPGEntry?
    var showTrackHint = false

    private func clock(_ date: Date) -> String {
        date.formatted(.dateTime.hour().minute())
    }

    private let accent = Color(red: 1, green: 0.33, blue: 0.2)

    var body: some View {
        HStack(alignment: .center, spacing: 40) {
            ChannelLogo(url: channel.iconURLValue)
                .frame(width: 120, height: 120)

            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 16) {
                    Text(channel.name)
                        .font(.system(size: 44, weight: .bold))
                        .lineLimit(1)
                    if let number = channel.number {
                        Text("\(number)")
                            .font(.system(size: 30).monospacedDigit())
                            .foregroundStyle(.white.opacity(0.7))
                    }
                    if isFavorite {
                        Image(systemName: "star.fill").foregroundStyle(.yellow)
                    }
                    HStack(spacing: 8) {
                        Text("●")
                        Text(tr("LIVE", "EN DIRECT"))
                    }
                    .font(.system(size: 20, weight: .heavy))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 5)
                    .background(Capsule().fill(Color.red))
                }

                if let now {
                    Text(now.title)
                        .font(.system(size: 32, weight: .semibold))
                        .lineLimit(1)
                    HStack(spacing: 20) {
                        Text(clock(now.start))
                        GeometryReader { proxy in
                            ZStack(alignment: .leading) {
                                Capsule().fill(Color.white.opacity(0.3))
                                Capsule()
                                    .fill(accent)
                                    .frame(width: proxy.size.width * CGFloat(min(max(now.progress(at: Date()), 0), 1)))
                            }
                        }
                        .frame(height: 8)
                        Text(clock(now.end))
                    }
                    .font(.system(size: 24).monospacedDigit())
                    .foregroundStyle(.white.opacity(0.8))
                    .frame(maxWidth: 900)
                } else {
                    Text(tr("No programme information", "Aucune information de programme"))
                        .font(.system(size: 26))
                        .foregroundStyle(.secondary)
                }
                if let next {
                    Text(tr("Next: \(next.title)  \(clock(next.start))", "Ensuite : \(next.title)  \(clock(next.start))"))
                        .font(.system(size: 26))
                        .foregroundStyle(.white.opacity(0.7))
                        .lineLimit(1)
                }
                Text(tr("Channel \(position) of \(total)  ·  ▲▼ change channel", "Chaîne \(position) sur \(total)  ·  ▲▼ changer de chaîne") + (showTrackHint ? tr("  ·  ▶ Options", "  ·  ▶ Options") : ""))
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(.horizontal, 90)
        .padding(.top, 70)
        .padding(.bottom, 60)
        .background(
            LinearGradient(colors: [.clear, .black.opacity(0.92)], startPoint: .top, endPoint: .bottom)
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
