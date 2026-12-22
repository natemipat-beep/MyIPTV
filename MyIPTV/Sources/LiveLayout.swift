import SwiftUI

// User-editable layout of the Live TV screen ("Edit layout" mode, driven by the Siri Remote).
// Rects are stored in a 1920×1080 reference space and scaled to the real size when drawn.

/// The movable blocks of the Live TV screen.
enum LiveSection: String, CaseIterable {
    case channels, upcoming, preview, nowOnAir

    var title: String {
        switch self {
        case .channels: return tr("Channels", "Chaînes")
        case .upcoming: return tr("Upcoming", "À venir")
        case .preview: return tr("Preview", "Aperçu")
        case .nowOnAir: return tr("Now on air", "En ondes")
        }
    }

    /// Smallest size (reference space) a section can be resized to.
    var minSize: CGSize {
        switch self {
        // Channels can shrink down to a thin column of small logos (narrow cards hide their text,
        // then get smaller with the column).
        case .channels: return CGSize(width: 90, height: 300)
        case .upcoming: return CGSize(width: 300, height: 300)
        case .preview: return CGSize(width: 480, height: 270)
        case .nowOnAir: return CGSize(width: 400, height: 200)
        }
    }

    /// Sections shown in each state ("with channels" or "focus" without the channel list).
    static func sections(showChannels: Bool) -> [LiveSection] {
        showChannels ? [.channels, .upcoming, .preview, .nowOnAir] : [.upcoming, .preview, .nowOnAir]
    }
}

// MARK: - Text size

private struct LiveTextScaleKey: EnvironmentKey {
    static let defaultValue: CGFloat = 1
}

extension EnvironmentValues {
    /// Text size of the Live TV section a view is in (1 = 100%).
    var liveTextScale: CGFloat {
        get { self[LiveTextScaleKey.self] }
        set { self[LiveTextScaleKey.self] = newValue }
    }
}

// MARK: - Storage

/// Saved layouts (JSON in UserDefaults): one for "with channels", one for "focus".
enum LiveLayoutStore {
    static let reference = CGSize(width: 1920, height: 1080)

    private static func key(showChannels: Bool) -> String {
        showChannels ? "liveLayout.channels" : "liveLayout.focus"
    }

    /// The saved layout, or nil when there is none (or it is incomplete): the automatic layout is used.
    static func load(showChannels: Bool) -> [LiveSection: CGRect]? {
        guard let data = UserDefaults.standard.data(forKey: key(showChannels: showChannels)),
              let raw = try? JSONDecoder().decode([String: CGRect].self, from: data) else { return nil }
        var result: [LiveSection: CGRect] = [:]
        for section in LiveSection.sections(showChannels: showChannels) {
            guard let rect = raw[section.rawValue], rect.width > 0, rect.height > 0 else { return nil }
            result[section] = normalize(section, rect)
        }
        return alignTops(result)
    }

    static func save(_ rects: [LiveSection: CGRect], showChannels: Bool) {
        var raw: [String: CGRect] = [:]
        for (section, rect) in rects { raw[section.rawValue] = rect }
        if let data = try? JSONEncoder().encode(raw) {
            UserDefaults.standard.set(data, forKey: key(showChannels: showChannels))
        }
    }

    static func clear(showChannels: Bool) {
        UserDefaults.standard.removeObject(forKey: key(showChannels: showChannels))
    }

    /// Settings → Live TV → "Reset layout".
    static func clearAll() {
        clear(showChannels: true)
        clear(showChannels: false)
        saveTextScales([:])
    }

    // MARK: Text size

    static let textScaleRange: ClosedRange<CGFloat> = 0.7...1.6
    private static let textScaleKey = "liveLayout.textScales"

    static func loadTextScales() -> [LiveSection: CGFloat] {
        let raw = UserDefaults.standard.dictionary(forKey: textScaleKey) as? [String: Double] ?? [:]
        var result: [LiveSection: CGFloat] = [:]
        for (name, value) in raw {
            guard let section = LiveSection(rawValue: name) else { continue }
            result[section] = min(max(CGFloat(value), textScaleRange.lowerBound), textScaleRange.upperBound)
        }
        return result
    }

    static func saveTextScales(_ scales: [LiveSection: CGFloat]) {
        var raw: [String: Double] = [:]
        for (section, scale) in scales { raw[section.rawValue] = Double(scale) }
        UserDefaults.standard.set(raw, forKey: textScaleKey)
    }

    // MARK: Geometry

    /// Channels and Upcoming placed nearly level with the preview (up to three editor steps) start exactly
    /// at its top; their bottom does not move.
    static func alignTops(_ rects: [LiveSection: CGRect]) -> [LiveSection: CGRect] {
        guard let top = rects[.preview]?.minY else { return rects }
        var result = rects
        for section in [LiveSection.channels, .upcoming] {
            guard let rect = rects[section], abs(rect.minY - top) <= 60 else { continue }
            result[section] = normalize(section, CGRect(x: rect.minX, y: top, width: rect.width, height: rect.maxY - top))
        }
        return result
    }

    /// Min size, 16:9 for the preview, and fully inside the reference screen.
    static func normalize(_ section: LiveSection, _ rect: CGRect) -> CGRect {
        var w = max(rect.width, section.minSize.width)
        var h = max(rect.height, section.minSize.height)
        if section == .preview {
            w = min(w, reference.width)
            h = w * 9 / 16
            if h > reference.height { h = reference.height; w = h * 16 / 9 }
        } else {
            w = min(w, reference.width)
            h = min(h, reference.height)
        }
        let x = min(max(rect.minX, 0), reference.width - w)
        let y = min(max(rect.minY, 0), reference.height - h)
        return CGRect(x: x, y: y, width: w, height: h)
    }

    /// Plain default used when a section could not be measured.
    private static func fallback(_ section: LiveSection, showChannels: Bool) -> CGRect {
        let left: CGFloat = showChannels ? 504 : 0
        switch section {
        case .channels: return CGRect(x: 0, y: 40, width: 480, height: 1000)
        case .upcoming: return CGRect(x: left, y: 40, width: 560, height: 1000)
        case .preview: return CGRect(x: left + 584, y: 40, width: 760, height: 427.5)
        case .nowOnAir: return CGRect(x: left + 584, y: 487, width: 760, height: 553)
        }
    }

    /// Editable rects built from the sections' measured frames (real points) of the automatic layout.
    static func seed(showChannels: Bool, frames: [LiveSection: CGRect], size: CGSize) -> [LiveSection: CGRect] {
        let sx = size.width / reference.width
        let sy = size.height / reference.height
        var result: [LiveSection: CGRect] = [:]
        for section in LiveSection.sections(showChannels: showChannels) {
            if let f = frames[section], f.width > 1, f.height > 1, sx > 0, sy > 0 {
                result[section] = normalize(section, CGRect(x: f.minX / sx, y: f.minY / sy,
                                                            width: f.width / sx, height: f.height / sy))
            } else {
                result[section] = normalize(section, fallback(section, showChannels: showChannels))
            }
        }
        return result
    }

    /// Real-size frame of a reference rect. The preview keeps 16:9 whatever the screen's aspect ratio.
    static func frame(for section: LiveSection, rect: CGRect, in size: CGSize) -> CGRect {
        let sx = size.width / reference.width
        let sy = size.height / reference.height
        let w = max(rect.width * sx, 0)
        let h = section == .preview ? w * 9 / 16 : max(rect.height * sy, 0)
        return CGRect(x: rect.minX * sx, y: rect.minY * sy, width: w, height: h)
    }
}

// MARK: - Editor state machine

enum LiveEditMode { case pick, move, resize, textSize }

enum LiveEditTarget: Equatable {
    case section(LiveSection)
    /// The "Reset layout" button of the help bar.
    case reset
}

struct LiveLayoutEditor {
    var rects: [LiveSection: CGRect]
    let sections: [LiveSection]
    var scales: [LiveSection: CGFloat]
    var target: LiveEditTarget
    var mode: LiveEditMode = .pick
    private var lastSection: LiveSection

    static let step: CGFloat = 20

    init(rects: [LiveSection: CGRect], sections: [LiveSection], scales: [LiveSection: CGFloat] = [:]) {
        self.rects = rects
        self.scales = scales
        self.sections = sections
        let first = sections.first ?? .preview
        self.lastSection = first
        self.target = .section(first)
    }

    /// OK: pick → move → resize → text size (not for the preview) → pick. Returns true when "Reset layout" was chosen.
    mutating func ok() -> Bool {
        switch target {
        case .reset:
            return true
        case .section(let section):
            switch mode {
            case .pick: mode = .move
            case .move: mode = .resize
            case .resize: mode = section == .preview ? .pick : .textSize
            case .textSize: mode = .pick
            }
            return false
        }
    }

    mutating func handle(_ direction: MoveCommandDirection) {
        guard case .section(let section) = target else {
            // On the Reset button: up goes back to the last section.
            if direction == .up { target = .section(lastSection) }
            return
        }
        switch mode {
        case .pick: pick(from: section, direction)
        case .move: move(section, direction)
        case .resize: resize(section, direction)
        case .textSize: changeTextSize(section, direction)
        }
    }

    private func center(_ r: CGRect) -> CGPoint { CGPoint(x: r.midX, y: r.midY) }

    /// Nearest section in the pressed direction; down from the lowest one goes to "Reset layout".
    private mutating func pick(from current: LiveSection, _ direction: MoveCommandDirection) {
        guard let from = rects[current] else { return }
        let c = center(from)
        var best: (section: LiveSection, score: CGFloat)?
        for other in sections where other != current {
            guard let r = rects[other] else { continue }
            let dx = center(r).x - c.x
            let dy = center(r).y - c.y
            let primary: CGFloat
            let secondary: CGFloat
            switch direction {
            case .left: primary = -dx; secondary = abs(dy)
            case .right: primary = dx; secondary = abs(dy)
            case .up: primary = -dy; secondary = abs(dx)
            case .down: primary = dy; secondary = abs(dx)
            @unknown default: continue
            }
            guard primary > 1 else { continue }
            let score = primary + 2 * secondary
            if best == nil || score < best!.score { best = (other, score) }
        }
        if let best {
            target = .section(best.section)
        } else if direction == .down {
            lastSection = current
            target = .reset
        }
    }

    /// Up/right bigger, down/left smaller, 10% at a time.
    private mutating func changeTextSize(_ section: LiveSection, _ direction: MoveCommandDirection) {
        let change: CGFloat = (direction == .up || direction == .right) ? 0.1 : -0.1
        let range = LiveLayoutStore.textScaleRange
        let scale = (((scales[section] ?? 1) + change) * 10).rounded() / 10
        scales[section] = min(max(scale, range.lowerBound), range.upperBound)
    }

    private mutating func move(_ section: LiveSection, _ direction: MoveCommandDirection) {
        guard var r = rects[section] else { return }
        let s = Self.step
        switch direction {
        case .left: r.origin.x -= s
        case .right: r.origin.x += s
        case .up: r.origin.y -= s
        case .down: r.origin.y += s
        @unknown default: return
        }
        r.origin.x = min(max(r.origin.x, 0), LiveLayoutStore.reference.width - r.width)
        r.origin.y = min(max(r.origin.y, 0), LiveLayoutStore.reference.height - r.height)
        rects[section] = r
    }

    private mutating func resize(_ section: LiveSection, _ direction: MoveCommandDirection) {
        guard var r = rects[section] else { return }
        let s = Self.step
        let ref = LiveLayoutStore.reference
        if section == .preview {
            // Locked to 16:9: right/up grow, left/down shrink, width and height together.
            switch direction {
            case .right, .up: r.size.width += s
            case .left, .down: r.size.width -= s
            @unknown default: return
            }
            r.size.width = min(max(r.size.width, section.minSize.width), ref.width)
            r.size.height = r.size.width * 9 / 16
            if r.size.height > ref.height {
                r.size.height = ref.height
                r.size.width = r.size.height * 16 / 9
            }
        } else {
            // Left/right change the width, up/down the height (right and down grow).
            switch direction {
            case .left: r.size.width -= s
            case .right: r.size.width += s
            case .up: r.size.height -= s
            case .down: r.size.height += s
            @unknown default: return
            }
            r.size.width = min(max(r.size.width, section.minSize.width), ref.width)
            r.size.height = min(max(r.size.height, section.minSize.height), ref.height)
        }
        // Keep the section on screen: growing pushes it back inside.
        r.origin.x = min(max(r.origin.x, 0), ref.width - r.width)
        r.origin.y = min(max(r.origin.y, 0), ref.height - r.height)
        rects[section] = r
    }
}

// MARK: - Overlay

/// Dimmed overlay with an outline and a name on every section, the help bar and the single
/// focusable control that receives the remote's arrows, OK, Play/Pause and Back.
struct LiveLayoutEditorOverlay: View {
    @Binding var editor: LiveLayoutEditor
    let size: CGSize
    let onSave: () -> Void
    let onCancel: () -> Void
    let onReset: () -> Void
    /// Called once the overlay owns focus (the real controls can be locked then).
    let onReady: () -> Void

    @FocusState private var focused: Bool

    var body: some View {
        ZStack {
            UITestMarker(id: "editor.overlay")   // invisible, UI tests only
            // The only focusable view: OK steps through pick / move / resize.
            Button {
                if editor.ok() { onReset() }
            } label: {
                Color.clear.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .buttonStyle(LiveEditorButtonStyle())
            .focused($focused)
            .onMoveCommand { direction in
                editor.handle(direction)
            }

            Color.black.opacity(0.35).allowsHitTesting(false)

            ForEach(editor.sections, id: \.self) { section in
                outline(section)
            }
            .allowsHitTesting(false)

            helpBar
                .frame(maxHeight: .infinity, alignment: .bottom)
                .padding(.bottom, 24)
                .allowsHitTesting(false)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .defaultFocus($focused, true)
        .onPlayPauseCommand(perform: onSave)
        .onExitCommand(perform: onCancel)
        .onAppear {
            // Two attempts, like the menu: the button may not be in the hierarchy on the first one.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { focused = true }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                focused = true
            }
            // Lock the real controls only once this overlay really owns focus; otherwise give up
            // (cancel) rather than leave a screen where nothing can be focused.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                if focused { onReady() } else { onCancel() }
            }
        }
    }

    @ViewBuilder
    private func outline(_ section: LiveSection) -> some View {
        if let rect = editor.rects[section] {
            let f = LiveLayoutStore.frame(for: section, rect: rect, in: size)
            let active = editor.target == .section(section)
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(active ? LiveStyle.accent.opacity(0.18) : Color.white.opacity(0.04))
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .strokeBorder(active ? LiveStyle.accent : Color.white.opacity(0.7),
                                      lineWidth: active ? 6 : 2)
                )
                .overlay(alignment: .topLeading) {
                    Text(label(section, active: active))
                        .font(.system(size: 22, weight: .bold))
                        .fixedSize()   // readable even over a very thin channel column
                        .foregroundStyle(.white)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 6)
                        .background(Capsule().fill(active ? LiveStyle.accent : Color.black.opacity(0.7)))
                        .padding(12)
                }
                .frame(width: f.width, height: f.height)
                .position(x: f.midX, y: f.midY)
        }
    }

    private func label(_ section: LiveSection, active: Bool) -> String {
        guard active else { return section.title }
        switch editor.mode {
        case .pick: return section.title
        case .move: return section.title + " · " + tr("Move", "Déplacer")
        case .resize:
            return section.title + " · " + tr("Resize", "Redimensionner")
                + (section == .preview ? " (16:9)" : "")
        case .textSize:
            let percent = Int(((editor.scales[section] ?? 1) * 100).rounded())
            return section.title + " · " + tr("Text size \(percent)%", "Taille du texte \(percent) %")
        }
    }

    private var helpText: String {
        switch editor.mode {
        case .pick:
            return tr("Arrows: choose · OK: move · Play/Pause: save · Back: cancel",
                      "Flèches : choisir · OK : déplacer · Lecture/Pause : enregistrer · Retour : annuler")
        case .move:
            return tr("Arrows: move · OK: resize · Play/Pause: save · Back: cancel",
                      "Flèches : déplacer · OK : redimensionner · Lecture/Pause : enregistrer · Retour : annuler")
        case .resize:
            if editor.target != .section(.preview) {
                return tr("Arrows: resize · OK: text size · Play/Pause: save · Back: cancel",
                          "Flèches : redimensionner · OK : taille du texte · Lecture/Pause : enregistrer · Retour : annuler")
            }
            return tr("Arrows: resize · OK: done · Play/Pause: save · Back: cancel",
                      "Flèches : redimensionner · OK : terminer · Lecture/Pause : enregistrer · Retour : annuler")
        case .textSize:
            return tr("Arrows: text size · OK: done · Play/Pause: save · Back: cancel",
                      "Flèches : taille du texte · OK : terminer · Lecture/Pause : enregistrer · Retour : annuler")
        }
    }

    private var helpBar: some View {
        let resetActive = editor.target == .reset
        return HStack(spacing: 24) {
            Text(helpText)
                .font(.system(size: 22, weight: .medium))
                .foregroundStyle(.white)
                .lineLimit(1)
                .minimumScaleFactor(0.6)

            // Reached with "down" from the lowest section; OK resets the current layout.
            Text(tr("Reset layout", "Réinitialiser la disposition"))
                .font(.system(size: 22, weight: .bold))
                .foregroundStyle(resetActive ? Color.black : Color.white)
                .padding(.horizontal, 18)
                .padding(.vertical, 8)
                .background(Capsule().fill(resetActive ? Color.white : Color.white.opacity(0.15)))
        }
        .padding(.horizontal, 28)
        .padding(.vertical, 14)
        .background(Capsule().fill(Color.black.opacity(0.8)))
        .padding(.horizontal, 40)
    }
}

/// Draws only the label: no focus highlight on the full-screen button.
private struct LiveEditorButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
    }
}
