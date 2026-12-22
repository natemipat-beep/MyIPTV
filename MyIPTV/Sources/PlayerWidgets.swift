import SwiftUI

// Optional texts over the full-screen Live TV player (clock, date, channel, time left, own text).
// Turned on in the player: ⚙ → On-screen info. "Edit positions" there moves them and changes their size.
// They never take focus: while editing, the player's own "screen" target receives the remote.

// MARK: - Model

enum PlayerWidgetKind: String, CaseIterable, Identifiable {
    case clock, date, channel, timeLeft, customText
    /// "Volume lowered during an ad". Not in the menu: it shows by itself while the ad volume feature is on.
    case adBadge
    /// What the ad volume feature knows of the channel's logo (saved, learning, confirming…), with the banner.
    case logoStatus

    /// Those the user turns on and off.
    static let optional: [PlayerWidgetKind] = [.clock, .date, .channel, .timeLeft, .customText]

    var id: String { rawValue }

    var title: String {
        switch self {
        case .clock: return tr("Clock", "Heure")
        case .date: return tr("Date", "Date")
        case .channel: return tr("Current channel", "Chaîne en cours")
        case .timeLeft: return tr("Time left", "Temps restant")
        case .customText: return tr("Your own text", "Votre texte")
        case .adBadge: return tr("Ad volume badge", "Badge du volume des pubs")
        case .logoStatus: return tr("Logo status", "État du logo")
        }
    }

    /// Follows the common size when "Same text size" is on. Your own text always keeps its own.
    var sharesSize: Bool { self != .customText && !isAdMessage }

    var isAdMessage: Bool { self == .adBadge || self == .logoStatus }

    /// Center in a 1920×1080 space. A widget at the edge (12 or 1908) stays flush with it whatever its width.
    var defaultPosition: CGPoint {
        switch self {
        case .clock: return CGPoint(x: 1908, y: 80)
        case .date: return CGPoint(x: 1908, y: 150)
        case .channel: return CGPoint(x: 12, y: 90)
        case .timeLeft: return CGPoint(x: 12, y: 160)
        case .customText: return CGPoint(x: 960, y: 80)
        case .adBadge: return CGPoint(x: 1745, y: 76)
        case .logoStatus: return CGPoint(x: 12, y: 70)
        }
    }
}

enum PlayerWidgetMode: Int, Codable {
    case off, always, withBanner

    var label: String {
        switch self {
        case .off: return tr("Off", "Désactivé")
        case .always: return tr("Always shown", "Toujours affiché")
        case .withBanner: return tr("Only with the channel banner", "Seulement avec le bandeau")
        }
    }

    var next: PlayerWidgetMode {
        switch self {
        case .off: return .always
        case .always: return .withBanner
        case .withBanner: return .off
        }
    }
}

struct PlayerWidget: Codable, Equatable {
    var mode: PlayerWidgetMode = .off
    var x: Double
    var y: Double
    var scale: Double = 1

    var position: CGPoint { CGPoint(x: x, y: y) }
}

@Observable
final class PlayerWidgetStore {
    static let shared = PlayerWidgetStore()

    private static let widgetsKey = "player.widgets"
    private static let clockKey = "player.widgets.clock24"
    private static let sameSizeKey = "player.widgets.sameSize"
    private static let sharedScaleKey = "player.widgets.sharedScale"
    private static let opacityKey = "player.widgets.opacity"
    private static let blackTextKey = "player.widgets.blackText"
    static let customTextKey = "player.widgets.text"

    private(set) var widgets: [PlayerWidgetKind: PlayerWidget]
    var uses24Hours: Bool {
        didSet { UserDefaults.standard.set(uses24Hours, forKey: Self.clockKey) }
    }
    /// Clock, date, channel (name and logo) and time left all at one size. Their own sizes are kept for when
    /// this is turned off again.
    var sameSize: Bool {
        didSet { UserDefaults.standard.set(sameSize, forKey: Self.sameSizeKey) }
    }
    private(set) var sharedScale: Double
    /// How solid the texts are, in percent. Translucent by default: softer on the eyes, and easier on
    /// the screen when a text stays at the same place for hours.
    private(set) var opacityPercent: Int
    /// Black letters with a light halo instead of white ones with a dark shadow.
    var blackText: Bool {
        didSet { UserDefaults.standard.set(blackText, forKey: Self.blackTextKey) }
    }

    private init() {
        var result: [PlayerWidgetKind: PlayerWidget] = [:]
        var saved: [String: PlayerWidget] = [:]
        if let data = UserDefaults.standard.data(forKey: Self.widgetsKey),
           let raw = try? JSONDecoder().decode([String: PlayerWidget].self, from: data) {
            saved = raw
        }
        for kind in PlayerWidgetKind.allCases {
            let start = kind.defaultPosition
            result[kind] = saved[kind.rawValue] ?? PlayerWidget(x: Double(start.x), y: Double(start.y))
        }
        widgets = result
        uses24Hours = UserDefaults.standard.object(forKey: Self.clockKey) as? Bool ?? true
        sameSize = UserDefaults.standard.bool(forKey: Self.sameSizeKey)
        let scale = UserDefaults.standard.object(forKey: Self.sharedScaleKey) as? Double ?? 1
        sharedScale = min(max(scale, 0.5), 2.5)
        let opacity = UserDefaults.standard.object(forKey: Self.opacityKey) as? Int ?? 60
        opacityPercent = min(max(opacity, 40), 100)
        blackText = UserDefaults.standard.bool(forKey: Self.blackTextKey)
    }

    /// 100 → 80 → 60 → 40 → 100.
    func cycleOpacity() {
        opacityPercent = opacityPercent <= 40 ? 100 : opacityPercent - 20
        UserDefaults.standard.set(opacityPercent, forKey: Self.opacityKey)
    }

    func widget(_ kind: PlayerWidgetKind) -> PlayerWidget {
        let start = kind.defaultPosition
        return widgets[kind] ?? PlayerWidget(x: Double(start.x), y: Double(start.y))
    }

    /// Widgets turned on, always or with the banner.
    var enabledKinds: [PlayerWidgetKind] {
        PlayerWidgetKind.optional.filter { widget($0).mode != .off }
    }

    /// Everything that can be moved: the widgets turned on, and the two ad volume messages while that feature is on.
    var placeableKinds: [PlayerWidgetKind] {
        enabledKinds + (AdSettings.enabled ? [.adBadge, .logoStatus] : [])
    }

    var statusLabel: String {
        let count = enabledKinds.count
        return count == 0 ? tr("Off", "Désactivé") : tr("\(count) on", "\(count) activé(s)")
    }

    func cycleMode(_ kind: PlayerWidgetKind) {
        var changed = widget(kind)
        changed.mode = changed.mode.next
        widgets[kind] = changed
        save()
    }

    /// Positions and sizes from the editor.
    func apply(_ editor: PlayerWidgetEditor) {
        for (kind, widget) in editor.widgets { widgets[kind] = widget }
        sharedScale = editor.sharedScale
        UserDefaults.standard.set(sharedScale, forKey: Self.sharedScaleKey)
        save()
    }

    private func save() {
        var raw: [String: PlayerWidget] = [:]
        for (kind, widget) in widgets { raw[kind.rawValue] = widget }
        if let data = try? JSONEncoder().encode(raw) {
            UserDefaults.standard.set(data, forKey: Self.widgetsKey)
        }
    }
}

// MARK: - Geometry

enum PlayerWidgetGeometry {
    static let reference = CGSize(width: 1920, height: 1080)
    static let marginX: CGFloat = 12
    static let marginY: CGFloat = 4

    /// Center really used for a widget of this size: always fully inside the margins.
    static func center(_ position: CGPoint, size: CGSize) -> CGPoint {
        CGPoint(x: clamp(position.x, half: size.width / 2, margin: marginX, length: reference.width),
                y: clamp(position.y, half: size.height / 2, margin: marginY, length: reference.height))
    }

    private static func clamp(_ value: CGFloat, half: CGFloat, margin: CGFloat, length: CGFloat) -> CGFloat {
        let low = margin + half
        let high = length - margin - half
        return low > high ? length / 2 : min(max(value, low), high)
    }
}

private struct PlayerWidgetPositionKey: LayoutValueKey {
    static let defaultValue = CGPoint(x: 960, y: 540)
}

/// The ad volume messages come and go: they make way for the texts that are always there.
private struct PlayerWidgetYieldsKey: LayoutValueKey {
    static let defaultValue = false
}

/// Puts each widget at its place. While the banner is up, the widgets of the lower half move together out of
/// its way.
private struct PlayerWidgetsLayout: Layout {
    var bottomInset: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        proposal.replacingUnspecifiedDimensions(by: PlayerWidgetGeometry.reference)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard bounds.width > 0, bounds.height > 0 else { return }
        let sx = bounds.width / PlayerWidgetGeometry.reference.width
        let sy = bounds.height / PlayerWidgetGeometry.reference.height
        let offered = ProposedViewSize(width: bounds.width - 2 * PlayerWidgetGeometry.marginX * sx, height: nil)

        var frames: [CGRect] = []
        for subview in subviews {
            let size = subview.sizeThatFits(offered)
            let center = PlayerWidgetGeometry.center(subview[PlayerWidgetPositionKey.self],
                                                     size: CGSize(width: size.width / sx, height: size.height / sy))
            frames.append(CGRect(x: center.x * sx - size.width / 2, y: center.y * sy - size.height / 2,
                                 width: size.width, height: size.height))
        }
        let middle = bounds.height / 2
        let lowest = frames.filter { $0.midY >= middle }.map(\.maxY).max() ?? 0
        let up = bottomInset > 0 ? max(lowest - (bounds.height - bottomInset), 0) : 0

        for index in frames.indices where frames[index].midY >= middle {
            frames[index].origin.y -= up
        }
        for (index, subview) in subviews.enumerated() where subview[PlayerWidgetYieldsKey.self] {
            // Below what it would cover in the upper half, above it in the lower half.
            let goesDown = frames[index].midY < middle
            for _ in frames.indices {
                guard let other = frames.indices.first(where: { $0 != index && frames[$0].intersects(frames[index]) })
                else { break }
                frames[index].origin.y = goesDown ? frames[other].maxY + 8 * sy
                    : frames[other].minY - 8 * sy - frames[index].height
            }
        }
        for (index, subview) in subviews.enumerated() {
            subview.place(at: CGPoint(x: bounds.minX + frames[index].midX, y: bounds.minY + frames[index].midY),
                          anchor: .center, proposal: offered)
        }
    }
}

// MARK: - Editor state

struct PlayerWidgetEditor {
    enum Mode { case pick, move, size }

    static let step: Double = 20

    var widgets: [PlayerWidgetKind: PlayerWidget]
    let kinds: [PlayerWidgetKind]
    var target: PlayerWidgetKind
    var mode: Mode = .pick
    let sameSize: Bool
    private(set) var sharedScale: Double
    /// Measured on screen, to know where a widget really is.
    var sizes: [PlayerWidgetKind: CGSize] = [:]

    /// Nil when there is nothing to move. With `selected`, that one is ready to be moved.
    init?(store: PlayerWidgetStore, selected: PlayerWidgetKind? = nil) {
        let kinds = store.placeableKinds
        guard let first = kinds.first else { return nil }
        self.kinds = kinds
        self.target = first
        self.sameSize = store.sameSize
        self.sharedScale = store.sharedScale
        self.widgets = Dictionary(uniqueKeysWithValues: kinds.map { ($0, store.widget($0)) })
        // Only one: start moving it right away.
        if kinds.count == 1 { mode = .move }
        if let selected, kinds.contains(selected) {
            target = selected
            mode = .move
        }
    }

    /// The size being changed is the common one.
    private var resizesTogether: Bool { sameSize && target.sharesSize }

    /// What the arrows act on now: the chosen widget, or all those that share its size.
    func isActive(_ kind: PlayerWidgetKind) -> Bool {
        kind == target || (mode == .size && resizesTogether && kind.sharesSize)
    }

    func center(_ kind: PlayerWidgetKind) -> CGPoint {
        PlayerWidgetGeometry.center(widgets[kind]?.position ?? kind.defaultPosition, size: sizes[kind] ?? .zero)
    }

    /// OK: choose → move → text size → choose.
    mutating func ok() {
        switch mode {
        case .pick: mode = .move
        case .move: mode = .size
        case .size: mode = kinds.count == 1 ? .move : .pick
        }
    }

    mutating func handle(_ direction: MoveCommandDirection) {
        switch mode {
        case .pick: pick(direction)
        case .move: move(direction)
        case .size: resize(direction)
        }
    }

    private mutating func pick(_ direction: MoveCommandDirection) {
        let from = center(target)
        var best: PlayerWidgetKind?
        var bestScore = CGFloat.greatestFiniteMagnitude
        for kind in kinds where kind != target {
            let to = center(kind)
            let dx = to.x - from.x, dy = to.y - from.y
            var ahead: CGFloat = 0
            var aside: CGFloat = 0
            switch direction {
            case .left: ahead = -dx; aside = abs(dy)
            case .right: ahead = dx; aside = abs(dy)
            case .up: ahead = -dy; aside = abs(dx)
            case .down: ahead = dy; aside = abs(dx)
            @unknown default: continue
            }
            guard ahead > 1 else { continue }
            let score = ahead + 2 * aside
            if score < bestScore {
                bestScore = score
                best = kind
            }
        }
        if let best { target = best }
    }

    private mutating func move(_ direction: MoveCommandDirection) {
        guard var widget = widgets[target] else { return }
        // From where it is seen, not from a stored value beyond the edge.
        let from = center(target)
        var to = from
        let step = CGFloat(Self.step)
        switch direction {
        case .left: to.x -= step
        case .right: to.x += step
        case .up: to.y -= step
        case .down: to.y += step
        @unknown default: return
        }
        let allowed = PlayerWidgetGeometry.center(to, size: sizes[target] ?? .zero)
        // Only the moved direction changes. At the edge, the edge itself is stored: the widget then stays
        // flush with it when its text gets longer or shorter.
        if to.x != from.x {
            let edge = to.x > from.x ? PlayerWidgetGeometry.reference.width - PlayerWidgetGeometry.marginX
                : PlayerWidgetGeometry.marginX
            widget.x = Double(allowed.x == to.x ? to.x : edge)
        } else {
            let edge = to.y > from.y ? PlayerWidgetGeometry.reference.height - PlayerWidgetGeometry.marginY
                : PlayerWidgetGeometry.marginY
            widget.y = Double(allowed.y == to.y ? to.y : edge)
        }
        widgets[target] = widget
    }

    /// Up/right bigger, down/left smaller, 10% at a time.
    private mutating func resize(_ direction: MoveCommandDirection) {
        guard var widget = widgets[target] else { return }
        let change = (direction == .up || direction == .right) ? 0.1 : -0.1
        let scale = resizesTogether ? sharedScale : widget.scale
        let changed = min(max(((scale + change) * 10).rounded() / 10, 0.5), 2.5)
        if resizesTogether {
            sharedScale = changed
        } else {
            widget.scale = changed
            widgets[target] = widget
        }
    }

    var modeLabel: String {
        switch mode {
        case .pick: return target.title
        case .move: return target.title + " · " + tr("Move", "Déplacer")
        case .size:
            let scale = resizesTogether ? sharedScale : (widgets[target]?.scale ?? 1)
            let percent = Int((scale * 100).rounded())
            return (resizesTogether ? tr("Same size", "Même taille") : target.title) + " · " + tr("Text size \(percent)%", "Taille du texte \(percent) %")
        }
    }

    var helpText: String {
        let end = tr(" · Play/Pause: save · Back: cancel", " · Lecture/Pause : enregistrer · Retour : annuler")
        switch mode {
        case .pick: return tr("Arrows: choose · OK: move", "Flèches : choisir · OK : déplacer") + end
        case .move: return tr("Arrows: move · OK: text size", "Flèches : déplacer · OK : taille du texte") + end
        case .size: return tr("Arrows: text size · OK: done", "Flèches : taille du texte · OK : terminer") + end
        }
    }
}

// MARK: - Views

/// The widgets over the video; with an editor, all those turned on with their outline and the help bar.
struct PlayerWidgetsLayer: View {
    let channel: Channel
    let bannerShown: Bool
    /// How much the volume is lowered right now (percent); nil outside the ads.
    let adPercent: Int?
    /// Text about the channel's logo; nil while it is not shown.
    let logoStatus: String?
    /// A menu is open: only the ad volume messages stay.
    let adMessagesOnly: Bool
    @Binding var editor: PlayerWidgetEditor?

    @AppStorage(PlayerWidgetStore.customTextKey) private var customText = ""
    @Environment(EPGStore.self) private var epg
    /// Kept outside the editor too: a widget already on screen is not measured again when editing starts.
    @State private var sizes: [PlayerWidgetKind: CGSize] = [:]

    private var store: PlayerWidgetStore { PlayerWidgetStore.shared }

    private func isVisible(_ kind: PlayerWidgetKind) -> Bool {
        if editor != nil { return true }
        if kind == .adBadge { return adPercent != nil }
        if kind == .logoStatus { return logoStatus != nil }
        if adMessagesOnly { return false }
        guard store.widget(kind).mode == .always || bannerShown else { return false }
        switch kind {
        case .customText: return !customText.trimmingCharacters(in: .whitespaces).isEmpty
        case .timeLeft: return epg.current(for: channel.id) != nil
        default: return true
        }
    }

    var body: some View {
        let editing = editor != nil
        ZStack {
            if editing { Color.black.opacity(0.25) }

            // Every minute: the clock, the time left and the date.
            TimelineView(.everyMinute) { context in
                PlayerWidgetsLayout(bottomInset: bannerShown && !editing ? 330 : 0) {
                    ForEach(store.placeableKinds.filter(isVisible)) { kind in
                        item(kind, at: context.date)
                    }
                }
            }

            if let editor { helpBar(editor) }
        }
        .allowsHitTesting(false)
        .onChange(of: editor != nil) { _, isEditing in
            if isEditing { editor?.sizes = sizes }
        }
    }

    private func item(_ kind: PlayerWidgetKind, at date: Date) -> some View {
        let widget = editor?.widgets[kind] ?? store.widget(kind)
        let active = editor?.isActive(kind) ?? false
        let shares = (editor?.sameSize ?? store.sameSize) && kind.sharesSize
        let scale = shares ? (editor?.sharedScale ?? store.sharedScale) : widget.scale
        return PlayerWidgetView(kind: kind, scale: CGFloat(scale), sameSize: shares, channel: channel, date: date,
                                customText: customText, uses24Hours: store.uses24Hours,
                                adPercent: adPercent ?? AdSettings.percent, logoStatus: logoStatus ?? "",
                                placeholders: editor != nil)
            .overlay {
                if editor != nil {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(active ? LiveStyle.accent : Color.white.opacity(0.7), lineWidth: active ? 5 : 2)
                        .padding(-4)
                }
            }
            .onGeometryChange(for: CGSize.self) { proxy in
                proxy.size
            } action: { size in
                sizes[kind] = size
                editor?.sizes[kind] = size
            }
            .layoutValue(key: PlayerWidgetPositionKey.self, value: widget.position)
            // While editing they stay exactly where they are put.
            .layoutValue(key: PlayerWidgetYieldsKey.self, value: kind.isAdMessage && editor == nil)
            .transition(.opacity)
    }

    /// At the top while the chosen widget is in the lower half.
    private func helpBar(_ editor: PlayerWidgetEditor) -> some View {
        PlayerEditorHelpBar(title: editor.modeLabel, text: editor.helpText,
                            atTop: editor.center(editor.target).y > PlayerWidgetGeometry.reference.height / 2)
    }
}

/// What the remote does while something is placed over the video.
struct PlayerEditorHelpBar: View {
    let title: String
    let text: String
    let atTop: Bool

    var body: some View {
        HStack(spacing: 24) {
            Text(title)
                .font(.system(size: 24, weight: .bold))
                .foregroundStyle(LiveStyle.accent)
            Text(text)
                .font(.system(size: 22, weight: .medium))
                .foregroundStyle(.white)
        }
        .lineLimit(1)
        .minimumScaleFactor(0.6)
        .padding(.horizontal, 28)
        .padding(.vertical, 14)
        .background(Capsule().fill(Color.black.opacity(0.8)))
        .padding(.horizontal, 60)
        .padding(.vertical, 50)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: atTop ? .top : .bottom)
    }
}

private struct PlayerWidgetView: View {
    let kind: PlayerWidgetKind
    let scale: CGFloat
    /// Same text size (and line height) as the other widgets.
    let sameSize: Bool
    let channel: Channel
    let date: Date
    let customText: String
    let uses24Hours: Bool
    let adPercent: Int
    let logoStatus: String
    /// Editor: something to place even without a text or guide data.
    let placeholders: Bool

    @Environment(EPGStore.self) private var epg

    /// The ad volume messages have their own dark background: always white.
    private var isBlack: Bool { PlayerWidgetStore.shared.blackText && !kind.isAdMessage }

    var body: some View {
        content
            .foregroundStyle(isBlack ? Color.black : Color.white)
            .lineLimit(1)
            // Readable over any picture: a dark shadow, or a light halo around black letters.
            .shadow(color: isBlack ? .white.opacity(0.8) : .black.opacity(0.9), radius: 3)
            .shadow(color: isBlack ? .white.opacity(0.4) : .black.opacity(0.6), radius: 10)
            // Text and shadow fade as one, so the picture shows through the letters.
            .compositingGroup()
            // The ad volume messages come and go: they stay solid.
            .opacity(kind.isAdMessage ? 1 : Double(PlayerWidgetStore.shared.opacityPercent) / 100)
    }

    /// Each widget has its own normal size, or a common one.
    private func size(_ own: CGFloat) -> CGFloat { (sameSize ? 38 : own) * scale }

    /// The logo is as tall as a line of text when the sizes are matched.
    private var logoFrame: CGSize {
        sameSize ? CGSize(width: size(38) * 2.2, height: size(38) * 1.2) : CGSize(width: 90 * scale, height: 60 * scale)
    }

    @ViewBuilder
    private var content: some View {
        switch kind {
        case .clock:
            Text(clockText)
                .font(.system(size: size(54), weight: .semibold).monospacedDigit())
        case .date:
            Text(dateText)
                .font(.system(size: size(30), weight: .medium))
        case .channel:
            HStack(spacing: 16 * scale) {
                ChannelLogo(url: channel.iconURLValue)
                    .frame(width: logoFrame.width, height: logoFrame.height)
                Text(channel.name)
                    .font(.system(size: size(34), weight: .bold))
            }
        case .timeLeft:
            Text(timeLeftText)
                .font(.system(size: size(30), weight: .medium).monospacedDigit())
        case .customText:
            Text(ownText)
                .font(.system(size: size(32), weight: .semibold))
        case .adBadge:
            Text(adPercent >= 100
                 ? tr("🔇 Muted · Ad", "🔇 Muet · Pub")
                 : tr("🔉 −\(adPercent)% · Ad", "🔉 −\(adPercent) % · Pub"))
                .font(.system(size: size(26), weight: .semibold))
                .padding(.horizontal, 22 * scale)
                .padding(.vertical, 10 * scale)
                .background(Capsule().fill(Color.black.opacity(0.6)))
        case .logoStatus:
            Text(logoStatus.isEmpty ? kind.title : logoStatus)
                .font(.system(size: size(20), weight: .medium))
                .padding(.horizontal, 16 * scale)
                .padding(.vertical, 8 * scale)
                .background(Capsule().fill(Color.black.opacity(0.6)))
        }
    }

    private var clockText: String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = uses24Hours ? "HH:mm" : "h:mm a"
        return formatter.string(from: date)
    }

    private var dateText: String {
        let formatter = DateFormatter()
        formatter.locale = L10n.current.locale
        formatter.setLocalizedDateFormatFromTemplate("EEEEMMMMd")
        return formatter.string(from: date)
    }

    private var timeLeftText: String {
        let seconds = epg.current(for: channel.id, at: date)?.end.timeIntervalSince(date) ?? 25 * 60
        let minutes = max(Int((seconds / 60).rounded(.up)), 1)
        return tr("\(minutes) min left", "\(minutes) min restantes")
    }

    private var ownText: String {
        let text = customText.trimmingCharacters(in: .whitespaces)
        return text.isEmpty && placeholders ? tr("Your own text", "Votre texte") : text
    }
}

// MARK: - Menu page

/// ⚙ → On-screen info: one row per widget (OK changes when it shows), the clock format and the editor.
struct PlayerWidgetsMenu: View {
    let onEdit: () -> Void

    @AppStorage(PlayerWidgetStore.customTextKey) private var customText = ""
    @FocusState private var focused: PlayerWidgetKind?

    private var store: PlayerWidgetStore { PlayerWidgetStore.shared }

    private func value(_ kind: PlayerWidgetKind) -> String {
        let mode = store.widget(kind).mode
        if kind == .customText && mode != .off && customText.trimmingCharacters(in: .whitespaces).isEmpty {
            return tr("On: type the text in Settings", "Activé : texte à taper dans Réglages")
        }
        return mode.label
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(PlayerSettingKind.onScreenInfo.title)
                .font(.system(size: 30, weight: .bold))
                .padding(.horizontal, 20)
                .padding(.bottom, 8)
            ForEach(PlayerWidgetKind.optional) { kind in
                Button { store.cycleMode(kind) } label: { EmptyView() }
                    .buttonStyle(PlayerMenuRowStyle(title: kind.title, value: value(kind),
                                                    checked: store.widget(kind).mode != .off))
                    .focused($focused, equals: kind)
            }
            Button { store.uses24Hours.toggle() } label: { EmptyView() }
                .buttonStyle(PlayerMenuRowStyle(title: tr("Clock format", "Format de l’heure"),
                                                value: store.uses24Hours ? "21:45" : "9:45 PM"))
            Button { store.sameSize.toggle() } label: { EmptyView() }
                .buttonStyle(PlayerMenuRowStyle(title: tr("Same text size", "Même taille de texte"),
                                                value: store.sameSize
                                                    ? tr("Clock, date, channel and time left", "Heure, date, chaîne et temps restant")
                                                    : tr("Off", "Désactivé"),
                                                checked: store.sameSize))
            Button { store.blackText.toggle() } label: { EmptyView() }
                .buttonStyle(PlayerMenuRowStyle(title: tr("Text color", "Couleur du texte"),
                                                value: store.blackText ? tr("Black", "Noir") : tr("White", "Blanc")))
            Button { store.cycleOpacity() } label: { EmptyView() }
                .buttonStyle(PlayerMenuRowStyle(title: tr("Text opacity", "Opacité du texte"),
                                                value: store.opacityPercent == 100
                                                    ? tr("100% (solid)", "100 % (plein)")
                                                    : tr("\(store.opacityPercent)% (translucent)",
                                                         "\(store.opacityPercent) % (translucide)")))
            if !store.placeableKinds.isEmpty {
                Button(action: onEdit) { EmptyView() }
                    .buttonStyle(PlayerMenuRowStyle(title: tr("Edit positions", "Modifier les positions"), chevron: true))
            }
        }
        .padding(16)
        .onAppear {
            DispatchQueue.main.async { focused = PlayerWidgetKind.optional.first }
        }
    }
}
