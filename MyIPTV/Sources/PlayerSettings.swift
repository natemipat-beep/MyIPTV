import SwiftUI

// Player settings (saved in UserDefaults) and the shared round-button / popover-menu UI
// used by the VLC player overlays (movies and live TV).

// MARK: - Setting kinds

/// One row of the player's Settings menu.
enum PlayerSettingKind: String, CaseIterable, Identifiable {
    case subtitleSize, subtitleStyle, networkCaching, seekInterval
    case preferredAudio, preferredSubtitles, subtitleDelay, audioDelay
    /// Live TV only: automatic ad volume (shown when the player has a detector).
    case adVolume
    /// Stops playback after a while (shown when the player has a sleep timer).
    case sleepTimer
    /// Live TV only: clock, date… over the video (PlayerWidgets.swift; has its own page).
    case onScreenInfo

    var id: String { rawValue }

    var title: String {
        switch self {
        case .subtitleSize: return tr("Subtitle size", "Taille des sous-titres")
        case .subtitleStyle: return tr("Subtitle style", "Style des sous-titres")
        case .networkCaching: return tr("Network caching", "Mise en mémoire tampon")
        case .seekInterval: return tr("Seek interval", "Intervalle de saut")
        case .preferredAudio: return tr("Preferred audio", "Audio préférée")
        case .preferredSubtitles: return tr("Preferred subtitles", "Sous-titres préférés")
        case .subtitleDelay: return tr("Subtitle delay", "Décalage des sous-titres")
        case .audioDelay: return tr("Audio delay", "Décalage audio")
        case .adVolume: return tr("Ad volume", "Volume des pubs")
        case .sleepTimer: return tr("Sleep timer", "Minuterie de mise en veille")
        case .onScreenInfo: return tr("On-screen info", "Infos à l’écran")
        }
    }

    /// Note shown under the choices when the change only applies to the next video.
    var footer: String? {
        switch self {
        case .subtitleSize, .subtitleStyle, .networkCaching:
            return tr("Applies to the next video", "S’applique à la prochaine vidéo")
        case .adVolume:
            return tr("Show the logo while it is visible: you point at it with a cross. Turn the feature on in Settings → Live TV",
                      "Indiquez le logo quand il est visible : vous le visez avec une croix. Activez la fonction dans Réglages → Télé en direct")
        default:
            return nil
        }
    }

    /// Delays are per playback and kept by the player, not in UserDefaults.
    var isDelay: Bool { self == .subtitleDelay || self == .audioDelay }

    var choices: [PlayerChoice] {
        switch self {
        case .subtitleSize:
            return [PlayerChoice(value: 75, label: tr("Small", "Petite")),
                    PlayerChoice(value: 100, label: tr("Normal", "Normale")),
                    PlayerChoice(value: 130, label: tr("Large", "Grande")),
                    PlayerChoice(value: 160, label: tr("Extra large", "Très grande"))]
        case .subtitleStyle:
            return [PlayerChoice(value: 0, label: tr("Default", "Par défaut")),
                    PlayerChoice(value: 1, label: tr("White on dark box", "Blanc sur fond sombre")),
                    PlayerChoice(value: 2, label: tr("Yellow", "Jaune"))]
        case .networkCaching:
            return [PlayerChoice(value: 1000, label: tr("Low (1 s)", "Faible (1 s)")),
                    PlayerChoice(value: 2000, label: tr("Default (2 s)", "Par défaut (2 s)")),
                    PlayerChoice(value: 5000, label: tr("High (5 s)", "Élevée (5 s)")),
                    PlayerChoice(value: 10000, label: tr("Very high (10 s)", "Très élevée (10 s)"))]
        case .seekInterval:
            return [5, 10, 15, 30].map { PlayerChoice(value: $0, label: "\($0) s") }
        case .preferredAudio:
            return [PlayerChoice(value: 0, label: tr("Automatic", "Automatique")),
                    PlayerChoice(value: 1, label: tr("French", "Français")),
                    PlayerChoice(value: 2, label: tr("English", "Anglais")),
                    PlayerChoice(value: 3, label: tr("Original", "Originale"))]
        case .preferredSubtitles:
            return [PlayerChoice(value: 0, label: tr("None", "Aucun")),
                    PlayerChoice(value: 1, label: tr("French", "Français")),
                    PlayerChoice(value: 2, label: tr("English", "Anglais"))]
        case .subtitleDelay:
            return stride(from: -5000, through: 5000, by: 500).map {
                PlayerChoice(value: $0, label: PlayerSettings.delayLabel($0))
            }
        case .audioDelay:
            return stride(from: -2000, through: 2000, by: 100).map {
                PlayerChoice(value: $0, label: PlayerSettings.delayLabel($0))
            }
        case .adVolume:
            // One of the first two is listed, depending on the sound (see PlayerSettingsMenu.choices).
            return [PlayerChoice(value: 9, label: tr("Not an ad: normal sound", "Pas une pub : son normal")),
                    PlayerChoice(value: 10, label: tr("This is an ad: lower the sound", "C’est une pub : baisser le son")),
                    PlayerChoice(value: 3, label: tr("Show where the logo is", "Indiquer où est le logo")),
                    // Only listed while a candidate exists (see PlayerSettingsMenu.choices).
                    PlayerChoice(value: 4, label: tr("Check the found logo", "Vérifier le logo trouvé")),
                    // Only listed with a saved logo and room for one more (same place).
                    PlayerChoice(value: 5, label: tr("Add another logo", "Ajouter un autre logo")),
                    PlayerChoice(value: 1, label: tr("On for this channel", "Actif pour cette chaîne")),
                    PlayerChoice(value: 0, label: tr("Off for this channel", "Désactivé pour cette chaîne")),
                    PlayerChoice(value: 2, label: tr("Forget and find it automatically", "Oublier et chercher automatiquement")),
                    // Only listed while the feature is on (same place).
                    PlayerChoice(value: 6, label: tr("Move the badge", "Déplacer le badge")),
                    PlayerChoice(value: 7, label: tr("Move the logo status", "Déplacer l’état du logo")),
                    PlayerChoice(value: 8, label: tr("Show details", "Afficher les détails")),
                    // Only listed when there are some.
                    PlayerChoice(value: 11, label: tr("Forget the saved ads", "Oublier les pubs enregistrées"))]
        case .sleepTimer:
            // -1 = end of the show / video (PlayerSettingsMenu.choices puts the exact wording).
            return [PlayerChoice(value: 0, label: tr("Off", "Désactivée"))]
                + [15, 30, 60, 90].map { PlayerChoice(value: $0, label: "\($0) min") }
                + [PlayerChoice(value: -1, label: tr("End of the video", "Fin de la vidéo"))]
        case .onScreenInfo:
            return []
        }
    }
}

struct PlayerChoice: Identifiable, Hashable {
    let value: Int
    let label: String
    var id: Int { value }
}

// MARK: - Stored settings

enum PlayerSettings {
    static let subtitleSizeKey = "player.subtitleSize"
    static let subtitleStyleKey = "player.subtitleStyle"
    static let networkCachingKey = "player.networkCaching"
    static let seekIntervalKey = "player.seekInterval"
    static let preferredAudioKey = "player.preferredAudio"
    static let preferredSubtitlesKey = "player.preferredSubtitles"

    private static func int(_ key: String, default value: Int) -> Int {
        (UserDefaults.standard.object(forKey: key) as? Int) ?? value
    }

    /// VLC text scale in percent: 75 / 100 / 130 / 160.
    static var subtitleSize: Int {
        get { int(subtitleSizeKey, default: 100) }
        set { UserDefaults.standard.set(newValue, forKey: subtitleSizeKey) }
    }
    /// 0 = default, 1 = white on dark box, 2 = yellow.
    static var subtitleStyle: Int {
        get { int(subtitleStyleKey, default: 0) }
        set { UserDefaults.standard.set(newValue, forKey: subtitleStyleKey) }
    }
    /// Milliseconds: 1000 / 2000 / 5000 / 10000.
    static var networkCaching: Int {
        get { int(networkCachingKey, default: 2000) }
        set { UserDefaults.standard.set(newValue, forKey: networkCachingKey) }
    }
    /// Seconds: 5 / 10 / 15 / 30.
    static var seekInterval: Int {
        get { int(seekIntervalKey, default: 10) }
        set { UserDefaults.standard.set(newValue, forKey: seekIntervalKey) }
    }
    /// 0 = automatic, 1 = French, 2 = English, 3 = original (first track).
    static var preferredAudio: Int {
        get { int(preferredAudioKey, default: 0) }
        set { UserDefaults.standard.set(newValue, forKey: preferredAudioKey) }
    }
    /// 0 = none, 1 = French, 2 = English.
    static var preferredSubtitles: Int {
        get { int(preferredSubtitlesKey, default: 0) }
        set { UserDefaults.standard.set(newValue, forKey: preferredSubtitlesKey) }
    }

    /// Media options (VLC freetype) for the chosen subtitle style.
    static var subtitleStyleOptions: [String] {
        switch subtitleStyle {
        case 1:
            return [":freetype-color=16777215", ":freetype-background-opacity=160", ":freetype-background-color=0"]
        case 2:
            return [":freetype-color=16776960"]
        default:
            return []
        }
    }

    /// Value of a stored (non-delay) setting.
    static func value(_ kind: PlayerSettingKind) -> Int {
        switch kind {
        case .subtitleSize: return subtitleSize
        case .subtitleStyle: return subtitleStyle
        case .networkCaching: return networkCaching
        case .seekInterval: return seekInterval
        case .preferredAudio: return preferredAudio
        case .preferredSubtitles: return preferredSubtitles
        case .subtitleDelay, .audioDelay, .adVolume, .sleepTimer, .onScreenInfo: return 0
        }
    }

    static func set(_ kind: PlayerSettingKind, _ newValue: Int) {
        switch kind {
        case .subtitleSize: subtitleSize = newValue
        case .subtitleStyle: subtitleStyle = newValue
        case .networkCaching: networkCaching = newValue
        case .seekInterval: seekInterval = newValue
        case .preferredAudio: preferredAudio = newValue
        case .preferredSubtitles: preferredSubtitles = newValue
        case .subtitleDelay, .audioDelay, .adVolume, .sleepTimer, .onScreenInfo: break
        }
    }

    /// "+0.5 s", "-1.2 s", "0 s".
    static func delayLabel(_ ms: Int) -> String {
        if ms == 0 { return "0 s" }
        var text = String(format: "%+.1f s", Double(ms) / 1000.0)
        if L10n.current == .french { text = text.replacingOccurrences(of: ".", with: ",") }
        return text
    }

    /// Text shown as the current value of a row.
    static func valueLabel(_ kind: PlayerSettingKind, value: Int) -> String {
        if kind.isDelay { return delayLabel(value) }
        return kind.choices.first(where: { $0.value == value })?.label ?? "\(value)"
    }
}

// MARK: - Round icon buttons

/// Round translucent button; white with a black icon when focused.
struct PlayerRoundButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        PlayerRoundButtonBody(configuration: configuration)
    }
}

private struct PlayerRoundButtonBody: View {
    let configuration: ButtonStyleConfiguration
    @Environment(\.isFocused) private var isFocused

    var body: some View {
        ZStack {
            if isFocused {
                Circle().fill(Color.white)
            } else {
                Circle().fill(.ultraThinMaterial)
                Circle().fill(Color.black.opacity(0.35))
            }
            configuration.label
                .font(.system(size: 30, weight: .semibold))
                .foregroundStyle(isFocused ? Color.black : Color.white)
        }
        .frame(width: 70, height: 70)
        .scaleEffect(isFocused ? 1.1 : 1)
        .shadow(color: .black.opacity(isFocused ? 0.4 : 0), radius: 12, y: 6)
        .animation(.easeOut(duration: 0.15), value: isFocused)
    }
}

// MARK: - Menu card

/// Dark translucent card (width 560, corner 22, up to 70% of the screen high, scrollable).
struct PlayerMenuContainer<Content: View>: View {
    private let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        ViewThatFits(in: .vertical) {
            content
            ScrollView { content }
        }
        .frame(width: 560)
        .frame(maxHeight: 756)
        .background(RoundedRectangle(cornerRadius: 22, style: .continuous).fill(Color.black.opacity(0.55)))
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
    }
}

/// One menu row: bold title, value below, optional chevron or checkmark. White when focused.
struct PlayerMenuRowStyle: ButtonStyle {
    let title: String
    var value: String? = nil
    var chevron = false
    var checked = false

    func makeBody(configuration: Configuration) -> some View {
        PlayerMenuRowBody(title: title, value: value, chevron: chevron, checked: checked)
    }
}

private struct PlayerMenuRowBody: View {
    let title: String
    let value: String?
    let chevron: Bool
    let checked: Bool
    @Environment(\.isFocused) private var isFocused

    var body: some View {
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.system(size: 28, weight: .bold))
                    .lineLimit(1)
                if let value {
                    Text(value)
                        .font(.system(size: 24))
                        .foregroundStyle(isFocused ? Color.black.opacity(0.6) : Color.white.opacity(0.6))
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 12)
            if checked {
                Image(systemName: "checkmark")
                    .font(.system(size: 26, weight: .semibold))
            }
            if chevron {
                Image(systemName: "chevron.right")
                    .font(.system(size: 24, weight: .semibold))
            }
        }
        .foregroundStyle(isFocused ? Color.black : Color.white)
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(isFocused ? Color.white : Color.clear)
        )
        .animation(.easeOut(duration: 0.12), value: isFocused)
    }
}

// MARK: - Choice list (speed menu and settings sub-lists)

/// Header with the setting name, then one checkable row per choice. Picking calls `onPick`.
struct PlayerChoiceList: View {
    let title: String
    let choices: [PlayerChoice]
    let selected: Int
    var footer: String? = nil
    let onPick: (Int) -> Void

    @FocusState private var focused: Int?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.system(size: 30, weight: .bold))
                .padding(.horizontal, 20)
                .padding(.bottom, 8)
            ForEach(choices) { choice in
                Button { onPick(choice.value) } label: { EmptyView() }
                    .buttonStyle(PlayerMenuRowStyle(title: choice.label, checked: choice.value == selected))
                    .focused($focused, equals: choice.value)
            }
            if let footer {
                Text(footer)
                    .font(.system(size: 22))
                    .foregroundStyle(.white.opacity(0.6))
                    .padding(.horizontal, 20)
                    .padding(.top, 8)
            }
        }
        .padding(16)
        .onAppear {
            DispatchQueue.main.async {
                focused = choices.contains(where: { $0.value == selected }) ? selected : choices.first?.value
            }
        }
    }
}

// MARK: - Settings menu

/// Main settings list. `page` is the open sub-list (owned by the player screen, which
/// closes it first when Menu/Back is pressed).
struct PlayerSettingsMenu: View {
    let controller: VLCController
    let includeSeekInterval: Bool
    @Binding var page: PlayerSettingKind?
    /// Live TV only: adds the "Ad volume" row.
    var adDetector: LogoAdDetector? = nil
    /// Adds the "Sleep timer" row.
    var sleepTimer: SleepTimer? = nil
    /// Live TV only: adds the "On-screen info" row; called to edit the positions.
    /// Opens the editor, with this one ready to be moved if given.
    var onEditWidgets: ((PlayerWidgetKind?) -> Void)? = nil
    /// Live TV only: places the frame on the logo (true = one more logo of the channel).
    var onFrameLogo: ((Bool) -> Void)? = nil

    @State private var lastOpened: PlayerSettingKind?

    private var kinds: [PlayerSettingKind] {
        PlayerSettingKind.allCases.filter {
            (includeSeekInterval || $0 != .seekInterval) && ($0 != .adVolume || adDetector != nil)
                && ($0 != .sleepTimer || sleepTimer != nil)
                && ($0 != .onScreenInfo || onEditWidgets != nil)
        }
    }

    private func current(_ kind: PlayerSettingKind) -> Int {
        switch kind {
        case .subtitleDelay: return controller.subtitleDelayMs
        case .audioDelay: return controller.audioDelayMs
        case .adVolume: return (adDetector?.channelDisabled ?? false) ? 0 : 1
        case .sleepTimer:
            switch sleepTimer?.mode ?? .off {
            case .off: return 0
            case .minutes(let minutes): return minutes
            case .endOfProgram, .endOfEpisode: return -1
            }
        default: return PlayerSettings.value(kind)
        }
    }

    private func choices(_ kind: PlayerSettingKind) -> [PlayerChoice] {
        if kind == .sleepTimer, let sleepTimer {
            return kind.choices.map { $0.value == -1 ? PlayerChoice(value: -1, label: sleepTimer.endLabel) : $0 }
        }
        guard kind == .adVolume else { return kind.choices }
        return kind.choices.filter {
            ($0.value != 4 || adDetector?.canCheckCandidate == true)
                && ($0.value != 5 || adDetector?.canAddLogo == true)
                && ($0.value != 9 || adDetector?.isLowered == true)
                && ($0.value != 10 || adDetector?.canMarkAd == true)
                && ($0.value != 11 || !AdLibrary.shared.ads.isEmpty)
                && ($0.value < 6 || $0.value >= 9 || (AdSettings.enabled && onEditWidgets != nil))
        }
        .map {
            if $0.value == 11 {
                let count = AdLibrary.shared.ads.count
                return PlayerChoice(value: 11, label: tr("Forget the saved ads (\(count))", "Oublier les pubs enregistrées (\(count))"))
            }
            if $0.value == 8 && AdSettings.showDetails {
                return PlayerChoice(value: 8, label: tr("Hide details", "Masquer les détails"))
            }
            // With saved logos, showing "the" logo starts over with that one only.
            return $0.value == 3 && adDetector?.canAddLogo == true
                ? PlayerChoice(value: 3, label: tr("Replace the saved logo", "Remplacer le logo enregistré")) : $0
        }
    }

    private func pick(_ kind: PlayerSettingKind, _ value: Int) {
        switch kind {
        case .subtitleDelay:
            controller.setSubtitleDelay(ms: value)
        case .audioDelay:
            controller.setAudioDelay(ms: value)
        case .adVolume:
            if value == 8 {
                AdSettings.showDetails.toggle()
                page = nil
                return
            }
            if value >= 9 {
                switch value {
                case 9: adDetector?.notAnAd()
                case 10: adDetector?.markAd()
                default: AdLibrary.shared.removeAll()
                }
                page = nil
                return
            }
            if value >= 6 {
                onEditWidgets?(value == 6 ? PlayerWidgetKind.adBadge : PlayerWidgetKind.logoStatus)
                return
            }
            if (value == 3 || value == 5), AdSettings.enabled, let onFrameLogo {
                onFrameLogo(value == 5)
                return
            }
            adDetector?.applyMenuChoice(value)
        case .sleepTimer:
            if let sleepTimer {
                sleepTimer.set(mode: value == 0 ? .off : (value < 0 ? sleepTimer.endMode : .minutes(value)))
            }
        case .preferredAudio:
            PlayerSettings.set(kind, value)
            controller.applyPreferredAudio()
        case .preferredSubtitles:
            PlayerSettings.set(kind, value)
            controller.applyPreferredSubtitles()
        default:
            PlayerSettings.set(kind, value)
        }
        page = nil
    }

    var body: some View {
        PlayerMenuContainer {
            if page == .onScreenInfo {
                PlayerWidgetsMenu { onEditWidgets?(nil) }
            } else if let kind = page {
                PlayerChoiceList(title: kind.title,
                                 choices: choices(kind),
                                 selected: current(kind),
                                 footer: kind.footer) { value in
                    pick(kind, value)
                }
            } else {
                PlayerSettingsMainList(kinds: kinds,
                                       restore: lastOpened,
                                       valueText: { kind in
                                           if kind == .adVolume { return adDetector?.statusLabel ?? "" }
                                           if kind == .sleepTimer { return sleepTimer?.statusLabel ?? "" }
                                           if kind == .onScreenInfo { return PlayerWidgetStore.shared.statusLabel }
                                           return PlayerSettings.valueLabel(kind, value: current(kind))
                                       },
                                       onOpen: { kind in
                                           lastOpened = kind
                                           page = kind
                                       })
            }
        }
    }
}

private struct PlayerSettingsMainList: View {
    let kinds: [PlayerSettingKind]
    let restore: PlayerSettingKind?
    let valueText: (PlayerSettingKind) -> String
    let onOpen: (PlayerSettingKind) -> Void

    @FocusState private var focused: PlayerSettingKind?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(kinds) { kind in
                Button { onOpen(kind) } label: { EmptyView() }
                    .buttonStyle(PlayerMenuRowStyle(title: kind.title, value: valueText(kind), chevron: true))
                    .focused($focused, equals: kind)
            }
        }
        .padding(16)
        .onAppear {
            DispatchQueue.main.async {
                if let restore, kinds.contains(restore) {
                    focused = restore
                } else {
                    focused = kinds.first
                }
            }
        }
    }
}
