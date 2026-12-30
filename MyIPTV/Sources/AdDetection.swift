import Foundation
import SwiftUI
import UIKit
import CoreGraphics

// Lowers the volume of a live channel while its logo is hidden (most channels hide their
// logo during ads). Once a second a small snapshot of the picture is compared with the
// channel's learned logo. The logo is learned from the edges that persist in a corner over about 90 valid frames,
// plus the pixels that stay "whitish and brighter than around" (translucent white logos).
// A channel can keep several logos (e.g. another one during the news): any of them counts.
// A logo that is not seen may only be blending into the background: other clues are weighed (AdScore.swift).

// MARK: - Settings

enum AdSettings {
    static let enabledKey = "ads.autoLower"
    static let percentKey = "ads.lowerPercent"
    static let disabledKey = "ads.disabledChannels"
    static let showDetailsKey = "ads.showDetails"
    static let percentChoices = [10, 20, 30, 40, 50, 60, 70, 80, 90, 100]

    static var enabled: Bool { UserDefaults.standard.bool(forKey: enabledKey) }

    /// The technical line about the logo detection, shown with the live banner (off by default).
    static var showDetails: Bool {
        get { UserDefaults.standard.bool(forKey: showDetailsKey) }
        set { UserDefaults.standard.set(newValue, forKey: showDetailsKey) }
    }

    /// 10...100 (100 = muted during ads). Default 30.
    static var percent: Int {
        let stored = (UserDefaults.standard.object(forKey: percentKey) as? Int) ?? 30
        return min(max(stored, 10), 100)
    }

    static func isDisabled(channel id: Int) -> Bool {
        (UserDefaults.standard.stringArray(forKey: disabledKey) ?? []).contains(String(id))
    }

    static func setDisabled(_ disabled: Bool, channel id: Int) {
        var set = Set(UserDefaults.standard.stringArray(forKey: disabledKey) ?? [])
        if disabled { set.insert(String(id)) } else { set.remove(String(id)) }
        UserDefaults.standard.set(Array(set).sorted(), forKey: disabledKey)
    }
}

// MARK: - Image math (plain arrays, runs off the main thread)

/// A learned logo: the pixels (corner coordinates, 480x270 scale) that keep an edge, and the
/// edge orientation bin (0...3) each of them has.
struct LogoTemplate: Codable, Sendable, Equatable {
    /// 2 = persistent-edge masks at 480x270 scale. Version 1 templates are discarded.
    var version = 2
    var corner: Int
    /// Indices inside the corner region (y * cornerWidth + x).
    var mask: [Int]
    /// Dominant edge orientation bin (0...3) of each mask pixel; 4 = no persistent edge (white cue only).
    var orient: [UInt8]
    /// Mask pixels (corner indices) found by the white cue; empty for templates saved without it.
    var white: [Int] = []
    /// True once the candidate has been seen in most checks of the confirmation phase.
    var confirmed = false

    init(corner: Int, mask: [Int], orient: [UInt8], white: [Int] = [], confirmed: Bool = false) {
        self.corner = corner
        self.mask = mask
        self.orient = orient
        self.white = white
        self.confirmed = confirmed
    }

    private enum CodingKeys: String, CodingKey { case version, corner, mask, orient, white, confirmed }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try c.decodeIfPresent(Int.self, forKey: .version) ?? 1
        corner = try c.decode(Int.self, forKey: .corner)
        mask = try c.decode([Int].self, forKey: .mask)
        orient = try c.decodeIfPresent([UInt8].self, forKey: .orient) ?? []
        white = try c.decodeIfPresent([Int].self, forKey: .white) ?? []
        confirmed = try c.decodeIfPresent(Bool.self, forKey: .confirmed) ?? false
    }
}

/// A rejected candidate (a temporary overlay): corner plus bounding box in corner coordinates.
struct RejectedLogo: Sendable {
    var corner: Int
    var minX: Int
    var maxX: Int
    var minY: Int
    var maxY: Int

    func contains(x: Int, y: Int, margin: Int) -> Bool {
        x >= minX - margin && x <= maxX + margin && y >= minY - margin && y <= maxY + margin
    }
}

/// The place of the logo shown by the user (same shape: a corner and a box in it).
typealias LogoBox = RejectedLogo

private enum LogoGeometry {
    static let width = 480
    static let height = 270
    static let cornerWidth = 115    // 24 % of the width
    static let cornerHeight = 70    // about 26 % of the height
    static let cornerCount = cornerWidth * cornerHeight

    static func origin(_ corner: Int) -> (x: Int, y: Int) {
        switch corner {
        case 0: return (0, 0)
        case 1: return (width - cornerWidth, 0)
        case 2: return (0, height - cornerHeight)
        default: return (width - cornerWidth, height - cornerHeight)
        }
    }

    static func englishName(_ corner: Int) -> String {
        switch corner {
        case 0: return "top-left"
        case 1: return "top-right"
        case 2: return "bottom-left"
        default: return "bottom-right"
        }
    }

    /// Bounding box (corner coordinates) of mask indices.
    static func bounds(_ mask: [Int]) -> (minX: Int, maxX: Int, minY: Int, maxY: Int)? {
        guard !mask.isEmpty else { return nil }
        var minX = cornerWidth, maxX = 0, minY = cornerHeight, maxY = 0
        for p in mask {
            let x = p % cornerWidth
            let y = p / cornerWidth
            minX = min(minX, x)
            maxX = max(maxX, x)
            minY = min(minY, y)
            maxY = max(maxY, y)
        }
        return (minX, maxX, minY, maxY)
    }
}

/// Geometry of a template for drawing: unit coordinates (0...1) of the video picture.
extension LogoTemplate {
    var unitCells: [CGRect] {
        let o = LogoGeometry.origin(corner)
        let w = CGFloat(LogoGeometry.width)
        let h = CGFloat(LogoGeometry.height)
        return mask.map { p in
            CGRect(x: CGFloat(o.x + p % LogoGeometry.cornerWidth) / w,
                   y: CGFloat(o.y + p / LogoGeometry.cornerWidth) / h,
                   width: 1 / w, height: 1 / h)
        }
    }

    var unitBounds: CGRect? {
        guard let box = LogoGeometry.bounds(mask) else { return nil }
        let o = LogoGeometry.origin(corner)
        let w = CGFloat(LogoGeometry.width)
        let h = CGFloat(LogoGeometry.height)
        return CGRect(x: CGFloat(o.x + box.minX) / w, y: CGFloat(o.y + box.minY) / h,
                      width: CGFloat(box.maxX - box.minX + 1) / w, height: CGFloat(box.maxY - box.minY + 1) / h)
    }

    /// Without the border of a black band, which logos saved by older versions may include: it is also there
    /// in a film trailer without the logo. The logo itself must remain, or nothing is removed.
    fileprivate var withoutBandBorder: LogoTemplate {
        guard orient.count == mask.count, let box = LogoGeometry.bounds(mask) else { return self }
        let w = LogoGeometry.cornerWidth
        let h = LogoGeometry.cornerHeight
        var rows = [Int](repeating: 0, count: h)
        var columns = [Int](repeating: 0, count: w)
        var edges = 0
        for (k, p) in mask.enumerated() where orient[k] <= 3 {
            edges += 1
            if orient[k] == 2 { rows[p / w] += 1 }
            if orient[k] == 0 { columns[p % w] += 1 }
        }
        let across = Int(LogoTuning.borderCoverage * Double(w))
        let down = Int(LogoTuning.borderCoverage * Double(h))
        let boxWidth = box.maxX - box.minX + 1
        // Across the whole frame placed by the user, or at least across most of the corner.
        let framed = boxWidth >= 20 ? min(across, boxWidth * 4 / 5) : across
        for (limit, least) in [(framed, max(LogoTuning.minMaskPixels, edges * 2 / 5)), (across, LogoTuning.clueMinPixels)] {
            let lineRows = rows.indices.filter { rows[$0] >= limit }
            let lineColumns = columns.indices.filter { columns[$0] >= down }
            if lineRows.isEmpty && lineColumns.isEmpty { continue }
            func isNear(_ p: Int, _ reach: Int) -> Bool {
                lineRows.contains { abs($0 - p / w) <= reach } || lineColumns.contains { abs($0 - p % w) <= reach }
            }
            // The bright side of the border counts as white a little further.
            let keptWhite = white.filter { !isNear($0, LogoTuning.whiteRadius) }
            let whiteSet = Set(keptWhite)
            var keptMask: [Int] = []
            var keptOrient: [UInt8] = []
            var keptEdges = 0
            for (k, p) in mask.enumerated() {
                if orient[k] <= 3 {
                    if isNear(p, 1) { continue }
                    keptEdges += 1
                } else if !whiteSet.contains(p) {
                    continue
                }
                keptMask.append(p)
                keptOrient.append(orient[k])
            }
            if keptEdges >= least {
                return LogoTemplate(corner: corner, mask: keptMask, orient: keptOrient, white: keptWhite, confirmed: confirmed)
            }
        }
        return self
    }

    /// True when both are in the same corner and their bounding boxes intersect.
    fileprivate func overlaps(_ other: LogoTemplate) -> Bool {
        guard corner == other.corner, let a = LogoGeometry.bounds(mask),
              let b = LogoGeometry.bounds(other.mask) else { return false }
        return a.minX <= b.maxX && b.minX <= a.maxX && a.minY <= b.maxY && b.minY <= a.maxY
    }
}

// MARK: - Frame placed by the user

/// "Show where the logo is": a crosshair placed on the logo with the remote, then a frame opened around it.
/// It stays in the four corner areas the detector studies, and jumps to the next one past the inner limit.
struct LogoFrameEditor {
    enum Mode { case aim, resize, move }

    /// One more logo of the channel ("Add another logo").
    let adding: Bool
    private(set) var mode: Mode = .aim
    private var corner: Int
    /// Crosshair, in pixels of the corner area.
    private var x: Int
    private var y: Int
    private var halfWidth: Int
    private var halfHeight: Int
    /// Where the user put the cross (fitting the frame moves its center).
    fileprivate private(set) var aimed: (corner: Int, x: Int, y: Int)
    /// The frame was sized around the logo by the app.
    private(set) var isFitted = false
    /// The user changed the size: the app leaves it alone until the cross moves again.
    private var isAdjusted: Bool

    private static let aimStep = 4
    private static let sizeStep = 2
    private static let moveStep = 2

    init(adding: Bool, box: LogoBox, keepsSize: Bool = false) {
        self.adding = adding
        isAdjusted = keepsSize
        let centerX = (box.minX + box.maxX) / 2
        let centerY = (box.minY + box.maxY) / 2
        corner = box.corner
        x = centerX
        y = centerY
        aimed = (box.corner, centerX, centerY)
        halfWidth = max((box.maxX - box.minX) / 2, 7)
        halfHeight = max((box.maxY - box.minY) / 2, 5)
    }

    /// OK: crosshair → frame, then between sizing and moving it.
    mutating func ok() { mode = mode == .resize ? .move : .resize }

    /// Back from the frame.
    mutating func backToCross() { mode = .aim }

    mutating func handle(_ direction: MoveCommandDirection) {
        switch mode {
        case .aim:
            aim(direction)
            aimed = (corner, x, y)
            isFitted = false
            isAdjusted = false
        case .resize:
            resize(direction)
            isAdjusted = true
        case .move:
            move(direction)
            isAdjusted = true
        }
    }

    /// The app may size the frame.
    var acceptsFit: Bool { mode != .aim && !isAdjusted }

    /// Puts the frame around what was found under the cross.
    fileprivate mutating func fit(to box: LogoBox) {
        corner = box.corner
        x = (box.minX + box.maxX) / 2
        y = (box.minY + box.maxY) / 2
        halfWidth = max(box.maxX - x, 7)
        halfHeight = max(box.maxY - y, 5)
        isFitted = true
    }

    private mutating func aim(_ direction: MoveCommandDirection) {
        let lastX = LogoGeometry.cornerWidth - 1
        let lastY = LogoGeometry.cornerHeight - 1
        let s = Self.aimStep
        // Corners: 0 top-left, 1 top-right, 2 bottom-left, 3 bottom-right.
        let isRight = corner == 1 || corner == 3
        let isBottom = corner >= 2
        switch direction {
        case .left:
            if x > 0 {
                x = max(x - s, 0)
            } else if isRight {
                corner -= 1
                x = lastX
            }
        case .right:
            if x < lastX {
                x = min(x + s, lastX)
            } else if !isRight {
                corner += 1
                x = 0
            }
        case .up:
            if y > 0 {
                y = max(y - s, 0)
            } else if isBottom {
                corner -= 2
                y = lastY
            }
        case .down:
            if y < lastY {
                y = min(y + s, lastY)
            } else if !isBottom {
                corner += 2
                y = 0
            }
        @unknown default: return
        }
    }

    /// The whole frame, inside its corner area (the cross goes to another corner).
    private mutating func move(_ direction: MoveCommandDirection) {
        let s = Self.moveStep
        switch direction {
        case .left: x = max(x - s, min(halfWidth, x))
        case .right: x = min(x + s, max(LogoGeometry.cornerWidth - 1 - halfWidth, x))
        case .up: y = max(y - s, min(halfHeight, y))
        case .down: y = min(y + s, max(LogoGeometry.cornerHeight - 1 - halfHeight, y))
        @unknown default: return
        }
    }

    /// The frame grows and shrinks on both sides of the crosshair.
    private mutating func resize(_ direction: MoveCommandDirection) {
        switch direction {
        case .left: halfWidth = max(halfWidth - Self.sizeStep, 7)
        case .right: halfWidth = min(halfWidth + Self.sizeStep, LogoGeometry.cornerWidth)
        case .up: halfHeight = max(halfHeight - Self.sizeStep, 5)
        case .down: halfHeight = min(halfHeight + Self.sizeStep, LogoGeometry.cornerHeight)
        @unknown default: return
        }
    }

    /// The frame, cut at the limits of the corner area.
    var box: LogoBox {
        LogoBox(corner: corner,
                minX: max(x - halfWidth, 0), maxX: min(x + halfWidth, LogoGeometry.cornerWidth - 1),
                minY: max(y - halfHeight, 0), maxY: min(y + halfHeight, LogoGeometry.cornerHeight - 1))
    }

    /// Unit coordinates (0...1) of the video picture.
    var unitRect: CGRect {
        let frame = box
        let o = LogoGeometry.origin(corner)
        let w = CGFloat(LogoGeometry.width)
        let h = CGFloat(LogoGeometry.height)
        return CGRect(x: CGFloat(o.x + frame.minX) / w, y: CGFloat(o.y + frame.minY) / h,
                      width: CGFloat(frame.maxX - frame.minX + 1) / w,
                      height: CGFloat(frame.maxY - frame.minY + 1) / h)
    }

    var unitCrosshair: CGPoint {
        let o = LogoGeometry.origin(corner)
        return CGPoint(x: (CGFloat(o.x + x) + 0.5) / CGFloat(LogoGeometry.width),
                       y: (CGFloat(o.y + y) + 0.5) / CGFloat(LogoGeometry.height))
    }

    var isAtBottom: Bool { corner >= 2 }

    var title: String {
        let name = adding ? tr("Another logo", "Autre logo") : tr("Channel logo", "Logo de la chaîne")
        if mode == .aim { return name + " · " + tr("Aim", "Viser") }
        if isFitted && !isAdjusted { return name + " · " + tr("Automatic frame", "Cadre automatique") }
        return name + " · " + tr("Frame", "Cadre")
    }

    var helpText: String {
        switch mode {
        case .aim:
            return tr("Arrows: put the cross on the center of the logo · OK: next · Back: cancel",
                      "Flèches : placer la croix au centre du logo · OK : suivant · Retour : annuler")
        case .resize:
            return tr("Arrows: size · OK: move the frame · Play/Pause: confirm · Back: the cross",
                      "Flèches : taille · OK : déplacer le cadre · Lecture/Pause : valider · Retour : la croix")
        case .move:
            return tr("Arrows: move · OK: size the frame · Play/Pause: confirm · Back: the cross",
                      "Flèches : déplacer · OK : taille du cadre · Lecture/Pause : valider · Retour : la croix")
        }
    }
}

private enum LogoTuning {
    /// Valid frames in the rolling learning window.
    static let learnFrames = 90
    /// Frames needed before the diagnostics ("best corner") are computed.
    static let minDiagFrames = 10
    static let minMaskPixels = 25
    static let maxMaskFraction = 0.35
    /// Edge present when the Sobel magnitude (|gx| + |gy|) is at least max(floor, relative x the
    /// 90th percentile of the corner in that frame).
    static let edgeFloor = 12
    static let edgeRelative = 0.25
    static let edgePercentile = 0.9
    /// Persistent pixel: edge in this share of the window, with the same orientation in this share of those frames.
    static let persistFraction = 0.75
    static let orientFraction = 0.7
    /// Isolated pixels are dropped: at least this many persistent neighbours in the 5x5 around.
    static let minNeighbours = 3
    /// Logo present when this share of the edge pixels shows an edge with the learned orientation...
    static let presentFraction: Float = 0.45
    /// ...or this share of the white pixels is white-over (needs at least `minMaskPixels` of them).
    static let whitePresentFraction: Float = 0.45
    /// Border of a black band (or any fixed line across the picture): an edge along the line in this share of
    /// the frames, over this share of the corner, and also at the corner's inner end, where logos do not reach.
    static let borderPersistFraction = 0.5
    static let borderCoverage = 0.65
    static let borderInnerCoverage = 0.5
    /// The glow next to a border: rows (or columns) within this distance that still reach the inner end.
    static let borderReach = 4
    static let borderGlowCoverage = 0.3
    /// White-over: brighter than the mean of the (2r+1) x (2r+1) box around by at least
    /// max(whiteMinLift, whiteStdShare x corner luma std), with max(r,g,b) - min(r,g,b) <= whiteMaxSaturation.
    static let whiteRadius = 4
    static let whiteMinLift: Float = 8
    static let whiteStdShare: Float = 0.15
    static let whiteMaxSaturation = 40
    static let darkFrameMean: Float = 12
    static let flatFrameStd: Float = 5
    /// "No logo found" is only shown after this long without a candidate (learning goes on anyway).
    static let noLogoAfter: TimeInterval = 600
    /// Confirmation: valid checks to observe, and the share of them the candidate must be present in.
    static let confirmChecks = 300
    static let confirmMinFraction = 0.8
    static var confirmMaxAbsent: Int {
        confirmChecks - Int((Double(confirmChecks) * confirmMinFraction).rounded(.up))
    }
    /// Ad breaks during confirmation must not reject the real logo: the candidate is confirmed once it
    /// has been SEEN in this many checks (4 min), and only rejected if it is seen in under 30 % of checks
    /// after 5 min, or never reaches the target within 20 min.
    static let confirmPresentTarget = 240
    static let confirmGiveUpChecks = 1200
    static let confirmEarlyRejectFraction = 0.3
    /// Manual "learn the logo now": valid frames to collect, time limit, and the stricter thresholds.
    static let quickFrames = 20
    static let quickTimeout: TimeInterval = 60
    /// Inside a frame placed by the user, fainter and smaller logos are accepted (the user checks the trace).
    static let framedPersistFraction = 0.6
    static let framedOrientFraction = 0.55
    static let framedMinMaskPixels = 15
    /// Sizing the frame by itself: pictures needed, the share of them a pixel must keep its edge in, how far
    /// from the cross the logo may start, and the gaps allowed between its parts (letters, icon).
    static let fitMinFrames = 3
    static let fitFraction = 0.7
    static let fitReach = 20
    static let fitGapX = 6
    static let fitGapY = 4
    static let fitMargin = 3
    static let fitMaxFraction = 0.5
    /// The size is refined with each new picture until this many.
    static let fitFrames = 15
    static let quickPersistFraction = 0.7
    static let quickOrientFraction = 0.65
    static let quickMessageDuration: TimeInterval = 30
    /// Manual learn with an automatic candidate already waiting: the user says the logo is on screen,
    /// so the candidate is confirmed if it matched in at least this share of the quick frames.
    static let quickCandidateShare = 0.6
    static let maxLogos = 4
    static let maxRejected = 12
    static let rejectMargin = 4
    /// Slow sanity check while active.
    static let slowWindow: TimeInterval = 1800
    static let slowMinSpan: TimeInterval = 1500
    static let slowMaxAbsentFraction = 0.6
    /// Clues while the logo is not seen. Faint: edges down to this strength, with the learned orientation in this
    /// share of the pixels.
    static let faintFloor = 6
    static let faintFraction: Float = 0.6
    static let clueMinPixels = 15
    /// Average of the last pictures without the logo: how many, and what counts as the logo in it.
    static let stackFrames = 8
    static let stackMinFrames = 5
    static let stackFloor = 8
    static let stackFraction: Float = 0.55
    /// Usual brightness of the logo: a pixel is part of it when it hardly varies while the logo is seen.
    static let toneMinChecks = 30
    static let toneMaxChecks = 600
    static let toneMaxStd: Float = 14
    static let toneTolerance: Float = 22
    static let toneFraction: Float = 0.7
    /// Background too bright to see a white logo.
    static let brightLuma = 200
    static let brightFraction: Float = 0.7
    /// A logo known to be darker than this stands out on a bright background.
    static let brightMinLogo: Float = 130
    /// The scene changed: average difference of a 16x9 version of the picture, and how little it still looks alike.
    static let cutDifference: Float = 14
    static let cutLikeness: Float = 0.6
    /// The logo may go a moment after the change of scene.
    static let cutMemory = 3
    /// Parts darker than this in both pictures (black bands) do not count, if enough others are left.
    static let cutDark: Float = 24
    static let cutMinCells = 36
    /// Checks a black or flat picture is only a transition; after that the logo is looked for in it too.
    static let darkPatience = 2
    /// The logo and a background that never changes (black band) differ by more than this.
    static let toneContrast: Float = 60
}

private enum LogoMath {
    /// PNG bytes -> 480x270 luminance and saturation (0...255).
    static func decode(_ data: Data) -> LogoFrame? {
        guard let image = UIImage(data: data)?.cgImage, image.height > 0 else { return nil }
        let w = LogoGeometry.width
        let h = LogoGeometry.height
        var rgba = [UInt8](repeating: 0, count: w * h * 4)
        let drawn = rgba.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: w, height: h,
                                          bitsPerComponent: 8, bytesPerRow: w * 4,
                                          space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }
            context.interpolationQuality = .medium
            context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard drawn else { return nil }
        var luma = [UInt8](repeating: 0, count: w * h)
        var saturation = [UInt8](repeating: 0, count: w * h)
        for i in 0..<(w * h) {
            let r = Int(rgba[i * 4])
            let g = Int(rgba[i * 4 + 1])
            let b = Int(rgba[i * 4 + 2])
            luma[i] = UInt8((299 * r + 587 * g + 114 * b) / 1000)
            saturation[i] = UInt8(max(r, g, b) - min(r, g, b))
        }
        return LogoFrame(luma: luma, saturation: saturation,
                         aspect: Double(image.width) / Double(image.height))
    }

    /// Codes of one corner: low 3 bits = edge code (see `edgeCodes`), `whiteBit` = white-over.
    static let whiteBit: UInt8 = 8

    static func frameCodes(_ frame: LogoFrame, corner: Int) -> [UInt8] {
        var codes = edgeCodes(frame.luma, corner: corner)
        let w = LogoGeometry.width
        let h = LogoGeometry.height
        let cw = LogoGeometry.cornerWidth
        let ch = LogoGeometry.cornerHeight
        let r = LogoTuning.whiteRadius
        let o = LogoGeometry.origin(corner)
        // Integral image of the corner plus the margin the box mean needs.
        let left = max(o.x - r, 0), right = min(o.x + cw + r, w)
        let top = max(o.y - r, 0), bottom = min(o.y + ch + r, h)
        let iw = right - left + 1
        var integral = [Int](repeating: 0, count: iw * (bottom - top + 1))
        for y in top..<bottom {
            var rowSum = 0
            for x in left..<right {
                rowSum += Int(frame.luma[y * w + x])
                let i = (y - top + 1) * iw + (x - left + 1)
                integral[i] = integral[i - iw] + rowSum
            }
        }
        var sum = 0
        var squares = 0
        for y in o.y..<(o.y + ch) {
            for x in o.x..<(o.x + cw) {
                let v = Int(frame.luma[y * w + x])
                sum += v
                squares += v * v
            }
        }
        let count = Float(cw * ch)
        let mean = Float(sum) / count
        let std = max(0, Float(squares) / count - mean * mean).squareRoot()
        let threshold = max(LogoTuning.whiteMinLift, LogoTuning.whiteStdShare * std)
        for y in 0..<ch {
            let py = o.y + y
            let y0 = max(py - r, top) - top
            let y1 = min(py + r + 1, bottom) - top
            for x in 0..<cw {
                let px = o.x + x
                let i = py * w + px
                if Int(frame.saturation[i]) > LogoTuning.whiteMaxSaturation { continue }
                let x0 = max(px - r, left) - left
                let x1 = min(px + r + 1, right) - left
                let box = integral[y1 * iw + x1] - integral[y0 * iw + x1] - integral[y1 * iw + x0] + integral[y0 * iw + x0]
                let lift = Float(frame.luma[i]) - Float(box) / Float((x1 - x0) * (y1 - y0))
                if lift >= threshold { codes[y * cw + x] |= whiteBit }
            }
        }
        return codes
    }

    /// Codes of the 4 corners, one after the other.
    static func allCodes(_ frame: LogoFrame) -> [UInt8] {
        var codes: [UInt8] = []
        codes.reserveCapacity(4 * LogoGeometry.cornerCount)
        for c in 0..<4 { codes.append(contentsOf: frameCodes(frame, corner: c)) }
        return codes
    }

    static func frameStats(_ luma: [UInt8]) -> (mean: Float, std: Float) {
        var sum = 0
        for v in luma { sum += Int(v) }
        let mean = Float(sum) / Float(luma.count)
        var sq: Float = 0
        for v in luma {
            let d = Float(v) - mean
            sq += d * d
        }
        return (mean, (sq / Float(luma.count)).squareRoot())
    }

    /// Edge codes of one corner: 0 = no edge, 1...4 = edge with orientation bin 0...3 (+1).
    /// Sobel gradient; an edge is a magnitude >= max(floor, relative x 90th percentile of this corner).
    /// Orientation bins (undirected): 0 horizontal gradient, 1 diagonal, 2 vertical gradient, 3 other diagonal.
    /// `floor`: other smallest magnitude; `relative` false: any edge above it counts, however busy the corner is.
    static func edgeCodes(_ luma: [UInt8], corner: Int, floor: Int = LogoTuning.edgeFloor, relative: Bool = true) -> [UInt8] {
        let w = LogoGeometry.width
        let h = LogoGeometry.height
        let cw = LogoGeometry.cornerWidth
        let ch = LogoGeometry.cornerHeight
        let o = LogoGeometry.origin(corner)
        var gxs = [Int16](repeating: 0, count: cw * ch)
        var gys = [Int16](repeating: 0, count: cw * ch)
        var histogram = [Int](repeating: 0, count: 2048)
        for y in 0..<ch {
            let py = o.y + y
            for x in 0..<cw {
                let px = o.x + x
                var gx = 0
                var gy = 0
                if px >= 1 && px <= w - 2 && py >= 1 && py <= h - 2 {
                    let i = py * w + px
                    let tl = Int(luma[i - w - 1]), tc = Int(luma[i - w]), tr0 = Int(luma[i - w + 1])
                    let ml = Int(luma[i - 1]), mr = Int(luma[i + 1])
                    let bl = Int(luma[i + w - 1]), bc = Int(luma[i + w]), br = Int(luma[i + w + 1])
                    gx = (tr0 + 2 * mr + br) - (tl + 2 * ml + bl)
                    gy = (bl + 2 * bc + br) - (tl + 2 * tc + tr0)
                }
                let p = y * cw + x
                gxs[p] = Int16(gx)
                gys[p] = Int16(gy)
                histogram[min(abs(gx) + abs(gy), 2047)] += 1
            }
        }
        let total = cw * ch
        let target = Int((Double(total) * LogoTuning.edgePercentile).rounded(.up))
        var cumulative = 0
        var percentile = 0
        for v in 0..<histogram.count {
            cumulative += histogram[v]
            if cumulative >= target {
                percentile = v
                break
            }
        }
        let threshold = relative
            ? max(floor, Int((LogoTuning.edgeRelative * Double(percentile)).rounded(.up))) : floor
        var codes = [UInt8](repeating: 0, count: total)
        for p in 0..<total {
            let gx = Int(gxs[p])
            let gy = Int(gys[p])
            let ax = abs(gx)
            let ay = abs(gy)
            if ax + ay < threshold { continue }
            let bin: Int
            if ay * 5 < ax * 2 {
                bin = 0
            } else if ax * 5 < ay * 2 {
                bin = 2
            } else if (gx > 0) == (gy > 0) {
                bin = 1
            } else {
                bin = 3
            }
            codes[p] = UInt8(bin + 1)
        }
        return codes
    }

    /// Both cues against the codes of the template's corner: share of edge pixels with the learned
    /// orientation, share of white pixels that are white-over, and whether the logo counts as present.
    static func match(_ template: LogoTemplate, codes: [UInt8]) -> (edge: Float, white: Float, present: Bool) {
        guard template.orient.count == template.mask.count else { return (0, 0, false) }
        var edgeTotal = 0
        var edgeHits = 0
        for (k, index) in template.mask.enumerated() where index < codes.count {
            if template.orient[k] > 3 { continue }
            edgeTotal += 1
            if Int(codes[index] & 7) == Int(template.orient[k]) + 1 { edgeHits += 1 }
        }
        var whiteHits = 0
        for index in template.white where index < codes.count {
            if codes[index] & whiteBit != 0 { whiteHits += 1 }
        }
        let edge = edgeTotal > 0 ? Float(edgeHits) / Float(edgeTotal) : 0
        let white = template.white.isEmpty ? 0 : Float(whiteHits) / Float(template.white.count)
        let whiteUsable = template.white.count >= LogoTuning.minMaskPixels
        // A handful of edge pixels next to a usable white cue says nothing on its own.
        let edgeUsable = edgeTotal >= LogoTuning.minMaskPixels || !whiteUsable
        let present = (edgeUsable && edge >= LogoTuning.presentFraction)
            || (whiteUsable && white >= LogoTuning.whitePresentFraction)
        return (edge, white, present)
    }

    // MARK: Clues while the logo is not seen

    /// Share of the logo's edge pixels with the learned orientation (0 when it has too few of them).
    static func edgeShare(_ template: LogoTemplate, codes: [UInt8]) -> Float {
        guard template.orient.count == template.mask.count else { return 0 }
        var total = 0
        var hits = 0
        for (k, index) in template.mask.enumerated() where index < codes.count && template.orient[k] <= 3 {
            total += 1
            if Int(codes[index] & 7) == Int(template.orient[k]) + 1 { hits += 1 }
        }
        return total >= LogoTuning.clueMinPixels ? Float(hits) / Float(total) : 0
    }

    /// The place of a white logo is too bright to see it.
    static func isBrightBehind(_ template: LogoTemplate, frame: LogoFrame) -> Bool {
        guard template.white.count >= LogoTuning.minMaskPixels else { return false }
        let o = LogoGeometry.origin(template.corner)
        var hits = 0
        for p in template.white {
            let i = (o.y + p / LogoGeometry.cornerWidth) * LogoGeometry.width + o.x + p % LogoGeometry.cornerWidth
            guard i < frame.luma.count else { continue }
            if Int(frame.luma[i]) >= LogoTuning.brightLuma, Int(frame.saturation[i]) <= LogoTuning.whiteMaxSaturation {
                hits += 1
            }
        }
        return Float(hits) >= LogoTuning.brightFraction * Float(template.white.count)
    }

    /// Average of several pictures, in one corner only (and the pixels just around it).
    static func average(_ lumas: [[UInt8]], corner: Int) -> [UInt8] {
        let w = LogoGeometry.width
        let h = LogoGeometry.height
        let o = LogoGeometry.origin(corner)
        var out = [UInt8](repeating: 0, count: w * h)
        guard !lumas.isEmpty else { return out }
        for y in max(o.y - 1, 0)..<min(o.y + LogoGeometry.cornerHeight + 1, h) {
            for x in max(o.x - 1, 0)..<min(o.x + LogoGeometry.cornerWidth + 1, w) {
                let i = y * w + x
                var sum = 0
                for luma in lumas { sum += Int(luma[i]) }
                out[i] = UInt8((sum + lumas.count / 2) / lumas.count)
            }
        }
        return out
    }

    /// The picture reduced to 16x9 averages, to compare two scenes.
    static func scene(_ luma: [UInt8]) -> [Float] {
        let cell = LogoGeometry.width / 16
        var sums = [Int](repeating: 0, count: 16 * 9)
        for y in 0..<(9 * cell) {
            for x in 0..<(16 * cell) { sums[(y / cell) * 16 + x / cell] += Int(luma[y * LogoGeometry.width + x]) }
        }
        return sums.map { Float($0) / Float(cell * cell) }
    }

    static func isOtherScene(_ first: [Float], _ second: [Float]) -> Bool {
        guard first.count == second.count, !first.isEmpty else { return true }
        let lit = first.indices.filter { first[$0] >= LogoTuning.cutDark || second[$0] >= LogoTuning.cutDark }
        let used = lit.count >= LogoTuning.cutMinCells ? lit : Array(first.indices)
        let a = used.map { first[$0] }
        let b = used.map { second[$0] }
        let n = Float(a.count)
        let meanA = a.reduce(0, +) / n
        let meanB = b.reduce(0, +) / n
        var difference: Float = 0
        var ab: Float = 0
        var aa: Float = 0
        var bb: Float = 0
        for i in 0..<a.count {
            difference += abs(a[i] - b[i])
            let da = a[i] - meanA
            let db = b[i] - meanB
            ab += da * db
            aa += da * da
            bb += db * db
        }
        guard difference / n >= LogoTuning.cutDifference else { return false }
        let spread = (aa * bb).squareRoot()
        return spread <= 0 || ab / spread < LogoTuning.cutLikeness
    }
}

/// Usual brightness of each pixel around a logo, learned while the logo is seen. The pixels of the logo itself
/// hardly vary, those of the background do.
private struct LogoTone: Sendable {
    /// The logo it belongs to.
    let corner: Int
    let mask: [Int]
    private let pixels: [Int]
    private var mean: [Float]
    private var variance: [Float]
    private var checks = 0

    init?(_ template: LogoTemplate) {
        guard let box = LogoGeometry.bounds(template.mask) else { return nil }
        corner = template.corner
        mask = template.mask
        let o = LogoGeometry.origin(template.corner)
        var places: [Int] = []
        for y in box.minY...box.maxY {
            for x in box.minX...box.maxX { places.append((o.y + y) * LogoGeometry.width + o.x + x) }
        }
        pixels = places
        mean = [Float](repeating: 0, count: places.count)
        variance = [Float](repeating: 0, count: places.count)
    }

    func belongs(to template: LogoTemplate) -> Bool { corner == template.corner && mask == template.mask }

    mutating func add(_ luma: [UInt8]) {
        checks = min(checks + 1, LogoTuning.toneMaxChecks)
        let share = 1 / Float(checks)
        for (k, i) in pixels.enumerated() {
            let d = Float(luma[i]) - mean[k]
            mean[k] += share * d
            variance[k] = (1 - share) * (variance[k] + share * d * d)
        }
    }

    /// The pixels of the logo itself: those that hardly vary, without the background when that one never changes
    /// either (black band). The brighter part is the logo then.
    private var logoPixels: [Int] {
        guard checks >= LogoTuning.toneMinChecks else { return [] }
        let limit = LogoTuning.toneMaxStd * LogoTuning.toneMaxStd
        let steady = mean.indices.filter { variance[$0] < limit }
        guard steady.count >= LogoTuning.clueMinPixels else { return [] }
        let sorted = steady.map { mean[$0] }.sorted()
        let low = sorted[(sorted.count - 1) * 3 / 100]
        let high = sorted[(sorted.count - 1) * 97 / 100]
        guard high - low >= LogoTuning.toneContrast else { return steady }
        let bright = steady.filter { mean[$0] > (low + high) / 2 }
        return bright.count >= LogoTuning.clueMinPixels ? bright : []
    }

    /// Average brightness of the logo (nil = not known yet, or it varies with the background).
    var brightness: Float? {
        let logo = logoPixels
        guard !logo.isEmpty else { return nil }
        return logo.reduce(Float(0)) { $0 + mean[$1] } / Float(logo.count)
    }

    /// The logo may be there: its pixels have their usual brightness.
    func matches(_ luma: [UInt8]) -> Bool {
        let logo = logoPixels
        guard !logo.isEmpty else { return false }
        let hits = logo.filter { abs(Float(luma[pixels[$0]]) - mean[$0]) <= LogoTuning.toneTolerance }.count
        return Float(hits) >= LogoTuning.toneFraction * Float(logo.count)
    }
}

/// One decoded snapshot at 480x270.
private struct LogoFrame: Sendable {
    var luma: [UInt8]
    var saturation: [UInt8]
    /// Width / height of the snapshot (the video's display shape).
    var aspect: Double
}

private struct LearnResult: Sendable {
    var template: LogoTemplate?
    /// Corner with the most persistent pixels (even when it does not qualify), and that count.
    var bestCorner = 3
    var bestCount = 0
    /// How many of the best corner's pixels come from the white cue.
    var bestWhite = 0
    /// Cleaned persistent pixels of each corner.
    var masks: [[Int]] = [[], [], [], []]
}

/// Rolling window of the last `learnFrames` valid frames: per corner pixel, how often an edge
/// was present (and with which orientation) and how often it was white-over.
private struct LogoLearner: Sendable {
    /// Codes of each frame in the window (4 corners x cornerCount).
    var frames: [[UInt8]] = []
    var edgeCount = [UInt16](repeating: 0, count: 4 * LogoGeometry.cornerCount)
    /// Index (corner * cornerCount + p) * 4 + bin.
    var binCount = [UInt16](repeating: 0, count: 16 * LogoGeometry.cornerCount)
    var whiteCount = [UInt16](repeating: 0, count: 4 * LogoGeometry.cornerCount)

    var count: Int { frames.count }

    mutating func reset() { self = LogoLearner() }

    mutating func add(_ codes: [UInt8]) {
        guard codes.count == 4 * LogoGeometry.cornerCount else { return }
        if frames.count >= LogoTuning.learnFrames {
            let old = frames.removeFirst()
            for i in 0..<old.count where old[i] > 0 {
                let edge = Int(old[i] & 7)
                if edge > 0 {
                    edgeCount[i] &-= 1
                    binCount[i * 4 + edge - 1] &-= 1
                }
                if old[i] & LogoMath.whiteBit != 0 { whiteCount[i] &-= 1 }
            }
        }
        for i in 0..<codes.count where codes[i] > 0 {
            let edge = Int(codes[i] & 7)
            if edge > 0 {
                edgeCount[i] &+= 1
                binCount[i * 4 + edge - 1] &+= 1
            }
            if codes[i] & LogoMath.whiteBit != 0 { whiteCount[i] &+= 1 }
        }
        frames.append(codes)
    }

    /// Rows and columns of a corner taken by the border of the picture (black bands above, below or beside it).
    /// It never moves, so it would otherwise be learned as a part of the logo.
    private func borderLines(corner c: Int) -> (rows: [Bool], columns: [Bool]) {
        let w = LogoGeometry.cornerWidth
        let h = LogoGeometry.cornerHeight
        let offset = c * LogoGeometry.cornerCount
        let minCount = max(Int((Double(frames.count) * LogoTuning.borderPersistFraction).rounded(.up)), 1)
        // The inner end is on the right for the left corners, at the bottom for the top corners.
        let innerX = (c == 0 || c == 2) ? (w - w / 6)..<w : 0..<(w / 6)
        let innerY = (c == 0 || c == 1) ? (h - h / 6)..<h : 0..<(h / 6)

        /// Bin 2: gradient across a horizontal line; bin 0: across a vertical one.
        func isOnLine(_ x: Int, _ y: Int, bin: Int) -> Bool {
            let i = offset + y * w + x
            return Int(binCount[i * 4 + bin]) >= minCount || Int(whiteCount[i]) >= minCount
        }

        var rowShare = [Double](repeating: 0, count: h)
        var rowInner = [Double](repeating: 0, count: h)
        for y in 0..<h {
            var all = 0
            var inner = 0
            for x in 0..<w where isOnLine(x, y, bin: 2) {
                all += 1
                if innerX.contains(x) { inner += 1 }
            }
            rowShare[y] = Double(all) / Double(w)
            rowInner[y] = Double(inner) / Double(innerX.count)
        }
        var columnShare = [Double](repeating: 0, count: w)
        var columnInner = [Double](repeating: 0, count: w)
        for x in 0..<w {
            var all = 0
            var inner = 0
            for y in 0..<h where isOnLine(x, y, bin: 0) {
                all += 1
                if innerY.contains(y) { inner += 1 }
            }
            columnShare[x] = Double(all) / Double(h)
            columnInner[x] = Double(inner) / Double(innerY.count)
        }
        return (Self.borderFlags(share: rowShare, inner: rowInner),
                Self.borderFlags(share: columnShare, inner: columnInner))
    }

    private static func borderFlags(share: [Double], inner: [Double]) -> [Bool] {
        let count = share.count
        var flags = [Bool](repeating: false, count: count)
        for i in 0..<count
        where share[i] >= LogoTuning.borderCoverage && inner[i] >= LogoTuning.borderInnerCoverage {
            flags[i] = true
            for direction in [-1, 1] {
                for distance in 1...LogoTuning.borderReach {
                    let j = i + direction * distance
                    guard j >= 0, j < count else { break }
                    // The next line always goes (blurred border); further only while the glow lasts.
                    if distance > 1 && inner[j] < LogoTuning.borderGlowCoverage { break }
                    flags[j] = true
                }
            }
        }
        return flags
    }

    /// The box around the logo nearest to a point of a corner; nil when nothing fixed is found there.
    func fittedBox(corner c: Int, x startX: Int, y startY: Int) -> LogoBox? {
        let n = frames.count
        guard n >= LogoTuning.fitMinFrames else { return nil }
        let w = LogoGeometry.cornerWidth
        let h = LogoGeometry.cornerHeight
        let cc = LogoGeometry.cornerCount
        let minCount = Int((Double(n) * LogoTuning.fitFraction).rounded(.up))
        let border = borderLines(corner: c)
        var flags = [Bool](repeating: false, count: cc)
        for p in 0..<cc where !border.rows[p / w] && !border.columns[p % w] {
            let i = c * cc + p
            if Int(whiteCount[i]) >= minCount {
                flags[p] = true
            } else {
                // The same orientation every time: moving pictures rarely do that.
                flags[p] = (0..<4).contains { Int(binCount[i * 4 + $0]) >= minCount }
            }
        }
        // Isolated pixels are not a logo.
        var solid = [Bool](repeating: false, count: cc)
        for p in 0..<cc where flags[p] {
            let x = p % w
            let y = p / w
            var neighbours = -1     // the pixel itself
            for ny in max(y - 2, 0)...min(y + 2, h - 1) {
                for nx in max(x - 2, 0)...min(x + 2, w - 1) where flags[ny * w + nx] { neighbours += 1 }
            }
            solid[p] = neighbours >= LogoTuning.minNeighbours
        }
        // Nearest pixel to the cross.
        var start: Int?
        var bestDistance = LogoTuning.fitReach * LogoTuning.fitReach + 1
        for p in 0..<cc where solid[p] {
            let dx = p % w - startX
            let dy = p / w - startY
            let distance = dx * dx + dy * dy
            if distance < bestDistance {
                bestDistance = distance
                start = p
            }
        }
        guard let start else { return nil }
        // Everything connected to it, over small gaps.
        var pending = [start]
        solid[start] = false
        var found: [Int] = []
        while let p = pending.popLast() {
            found.append(p)
            let x = p % w
            let y = p / w
            for ny in max(y - LogoTuning.fitGapY, 0)...min(y + LogoTuning.fitGapY, h - 1) {
                for nx in max(x - LogoTuning.fitGapX, 0)...min(x + LogoTuning.fitGapX, w - 1)
                where solid[ny * w + nx] {
                    solid[ny * w + nx] = false
                    pending.append(ny * w + nx)
                }
            }
        }
        guard found.count >= LogoTuning.framedMinMaskPixels, let box = LogoGeometry.bounds(found) else { return nil }
        // A still picture: everything is fixed for now, nothing can be told apart yet.
        let share = Double((box.maxX - box.minX + 1) * (box.maxY - box.minY + 1)) / Double(cc)
        guard share <= LogoTuning.fitMaxFraction else { return nil }
        let margin = LogoTuning.fitMargin
        return LogoBox(corner: c, minX: max(box.minX - margin, 0), maxX: min(box.maxX + margin, w - 1),
                       minY: max(box.minY - margin, 0), maxY: min(box.maxY + margin, h - 1))
    }

    /// Persistent pixels per corner and, when the window is full, the best candidate template:
    /// score = 0.5 x compactness + 0.3 x proximity to the screen edge + 0.2 x persistence.
    func evaluate(excluding rejected: [RejectedLogo],
                  persist: Double = LogoTuning.persistFraction,
                  orient orientMin: Double = LogoTuning.orientFraction,
                  requiredFrames: Int = LogoTuning.learnFrames,
                  only area: LogoBox? = nil) -> LearnResult {
        var result = LearnResult()
        let n = frames.count
        guard n >= LogoTuning.minDiagFrames else { return result }
        let w = LogoGeometry.cornerWidth
        let h = LogoGeometry.cornerHeight
        let cc = LogoGeometry.cornerCount
        let minEdge = Int((Double(n) * persist).rounded(.up))
        let full = n >= requiredFrames
        var bestScore: Float = -1
        let minMask = area == nil ? LogoTuning.minMaskPixels : LogoTuning.framedMinMaskPixels
        for c in 0..<4 {
            if let area, area.corner != c { continue }
            let boxes = rejected.filter { $0.corner == c }
            let border = borderLines(corner: c)
            var flags = [Bool](repeating: false, count: cc)
            var whiteFlags = [Bool](repeating: false, count: cc)
            var dominant = [UInt8](repeating: 4, count: cc)
            for p in 0..<cc {
                let i = c * cc + p
                let e = Int(edgeCount[i])
                let wc = Int(whiteCount[i])
                let edgePersistent = e > 0 && e >= minEdge
                let whitePersistent = wc > 0 && wc >= minEdge
                if !edgePersistent && !whitePersistent { continue }
                let x = p % w
                let y = p / w
                if border.rows[y] || border.columns[x] { continue }
                if let area, !area.contains(x: x, y: y, margin: 0) { continue }
                if boxes.contains(where: { $0.contains(x: x, y: y, margin: LogoTuning.rejectMargin) }) { continue }
                if whitePersistent {
                    flags[p] = true
                    whiteFlags[p] = true
                }
                if !edgePersistent { continue }
                var bestBin = 0
                var bestBinCount = 0
                for b in 0..<4 {
                    let v = Int(binCount[i * 4 + b])
                    if v > bestBinCount {
                        bestBinCount = v
                        bestBin = b
                    }
                }
                if Double(bestBinCount) >= orientMin * Double(e) {
                    flags[p] = true
                    dominant[p] = UInt8(bestBin)
                }
            }
            var mask: [Int] = []
            var orient: [UInt8] = []
            var white: [Int] = []
            var persistenceSum: Float = 0
            for p in 0..<cc where flags[p] {
                let x = p % w
                let y = p / w
                var neighbours = 0
                for dy in -2...2 {
                    for dx in -2...2 where dx != 0 || dy != 0 {
                        let nx = x + dx
                        let ny = y + dy
                        if nx >= 0, nx < w, ny >= 0, ny < h, flags[ny * w + nx] { neighbours += 1 }
                    }
                }
                if neighbours >= LogoTuning.minNeighbours {
                    mask.append(p)
                    orient.append(dominant[p])
                    if whiteFlags[p] { white.append(p) }
                    persistenceSum += Float(max(edgeCount[c * cc + p], whiteCount[c * cc + p])) / Float(n)
                }
            }
            result.masks[c] = mask
            if mask.count > result.bestCount {
                result.bestCount = mask.count
                result.bestCorner = c
                result.bestWhite = white.count
            }
            guard full,
                  mask.count >= minMask,
                  Double(mask.count) <= LogoTuning.maxMaskFraction * Double(cc),
                  let box = LogoGeometry.bounds(mask) else { continue }
            let area = Float((box.maxX - box.minX + 1) * (box.maxY - box.minY + 1))
            let compactness = Float(mask.count) / area
            let dx = (c == 0 || c == 2) ? box.minX : (w - 1 - box.maxX)
            let dy = (c == 0 || c == 1) ? box.minY : (h - 1 - box.maxY)
            let proximity = max(0, 1 - (Float(dx) / Float(w) + Float(dy) / Float(h)) / 2)
            let persistence = persistenceSum / Float(mask.count)
            let score = 0.5 * compactness + 0.3 * proximity + 0.2 * persistence
            if score > bestScore {
                bestScore = score
                result.template = LogoTemplate(corner: c, mask: mask, orient: orient, white: white)
            }
        }
        return result
    }

    /// ASCII map (48 x 20) of the edge (or white-over) persistence of one corner; 'O' marks mask pixels.
    func heatmapRows(corner c: Int, mask: Set<Int>, white: Bool = false) -> [String] {
        let counts = white ? whiteCount : edgeCount
        let cols = 48
        let rows = 20
        let cw = LogoGeometry.cornerWidth
        let ch = LogoGeometry.cornerHeight
        let cc = LogoGeometry.cornerCount
        let ramp = Array(" .:-=+*#%@")
        let n = max(frames.count, 1)
        var lines: [String] = []
        for r in 0..<rows {
            let y0 = r * ch / rows
            let y1 = min(ch, max(y0 + 1, (r + 1) * ch / rows))
            var line = "|"
            for q in 0..<cols {
                let x0 = q * cw / cols
                let x1 = min(cw, max(x0 + 1, (q + 1) * cw / cols))
                var maxEdges = 0
                var inMask = false
                for y in y0..<y1 {
                    for x in x0..<x1 {
                        let p = y * cw + x
                        maxEdges = max(maxEdges, Int(counts[c * cc + p]))
                        if mask.contains(p) { inMask = true }
                    }
                }
                if inMask {
                    line.append("O")
                } else {
                    let level = min(9, Int(Float(maxEdges) / Float(n) * 10))
                    line.append(ramp[level])
                }
            }
            line.append("|")
            lines.append(line)
        }
        return lines
    }
}

private struct AnalyzerState: Sendable {
    var learner = LogoLearner()
    var template: LogoTemplate?
    /// The channel's other confirmed logos (only filled next to a confirmed `template`).
    var extras: [LogoTemplate] = []
    /// Number (1...) of the logo that matched last among `template` + `extras` (0 = none yet).
    var lastMatched = 0
    /// True while `template` is only a candidate that has to prove itself.
    var confirming = false
    var confirmChecks = 0
    var confirmPresent = 0
    var rejected: [RejectedLogo] = []
    /// Fresh learner of a manual "learn the logo now" run (nil when none is running).
    var quickLearner: LogoLearner?
    /// During a manual learn: frames where the automatic candidate (if any) was seen.
    var quickCandidateHits = 0
    /// The manual learn looks for one more logo ("Add another logo").
    var quickAdding = false
    /// The channel already has saved logos: what a manual learn finds waits for the user's answer only.
    var quickKeepsSaved = false
    /// The manual learn only studies this frame, placed by the user.
    var quickArea: LogoBox?
    /// Boxes of the saved logos, skipped while looking for one more.
    var quickExcluded: [RejectedLogo] = []
    /// Pictures collected while the user places the frame, to size it (nil otherwise).
    var framing: LogoLearner?
    /// Learning diagnostics: corner with the most persistent pixels, and that count.
    var bestCorner = 3
    var bestCount = 0
    var bestWhite = 0
    /// Share of edge / white pixels matching in the last check (0 while learning).
    var lastFraction: Float = 0
    var lastWhiteFraction: Float = 0
    /// Width / height of the last snapshot (0 before the first one).
    var aspect: Double = 0
    /// Clues for a logo that is not seen: usual brightness of the logos, last scene, checks since the scene
    /// changed, whether it changed since the logo was seen, and the last pictures without the logo.
    var tones: [LogoTone] = []
    var scene: [Float]?
    var checksSinceCut = 100
    var changedSinceSeen = false
    var goneLumas: [[UInt8]] = []
    /// Black or flat pictures in a row.
    var darkChecks = 0
    /// Fingerprint of the last picture, to recognize the ads the user pointed out (nil = too plain).
    var picture: AdPicture?

    /// Compares the scene with the one of the check before.
    mutating func noteScene(_ luma: [UInt8]) {
        let new = LogoMath.scene(luma)
        let changed = scene.map { LogoMath.isOtherScene($0, new) } ?? false
        checksSinceCut = changed ? 0 : checksSinceCut + 1
        scene = new
    }

    /// The logo was seen: learns its brightness.
    mutating func noteSeen(_ logo: LogoTemplate, luma: [UInt8]) {
        changedSinceSeen = false
        goneLumas = []
        if let k = tones.firstIndex(where: { $0.belongs(to: logo) }) {
            tones[k].add(luma)
        } else if var tone = LogoTone(logo) {
            tone.add(luma)
            tones.append(tone)
            if tones.count > LogoTuning.maxLogos { tones.removeFirst() }
        }
    }

    /// None of the logos was seen: why could that be?
    mutating func clues(_ logos: [LogoTemplate], frame: LogoFrame) -> LogoGoneClues {
        if checksSinceCut <= LogoTuning.cutMemory { changedSinceSeen = true }
        goneLumas.append(frame.luma)
        if goneLumas.count > LogoTuning.stackFrames { goneLumas.removeFirst() }
        var clues = LogoGoneClues()
        clues.sceneChanged = changedSinceSeen
        var faintCodes: [Int: [UInt8]] = [:]
        var stackCodes: [Int: [UInt8]] = [:]
        for logo in logos {
            let corner = logo.corner
            let tone = tones.first { $0.belongs(to: logo) }
            if let tone, tone.matches(frame.luma) { clues.sameTone = true }
            if (tone?.brightness ?? 255) >= LogoTuning.brightMinLogo, LogoMath.isBrightBehind(logo, frame: frame) {
                clues.brightBehind = true
            }
            let faint = faintCodes[corner]
                ?? LogoMath.edgeCodes(frame.luma, corner: corner, floor: LogoTuning.faintFloor, relative: false)
            faintCodes[corner] = faint
            if LogoMath.edgeShare(logo, codes: faint) >= LogoTuning.faintFraction { clues.faint = true }
            if goneLumas.count >= LogoTuning.stackMinFrames {
                let stack = stackCodes[corner]
                    ?? LogoMath.edgeCodes(LogoMath.average(goneLumas, corner: corner), corner: corner,
                                          floor: LogoTuning.stackFloor)
                stackCodes[corner] = stack
                if LogoMath.edgeShare(logo, codes: stack) >= LogoTuning.stackFraction { clues.stacked = true }
            }
        }
        return clues
    }
}

/// What survives between two runs of the detector on the same channel (process lifetime).
private struct SavedChannelState {
    var state: AnalyzerState
    var learningSince: Date
    var savedAt: Date
}

private enum Verdict: Sendable {
    case unknown
    /// The user is placing the frame: pictures are only collected.
    case framing
    case learning
    case learned(LogoTemplate)
    case confirming
    case confirmed(LogoTemplate)
    case rejected
    case quickProgress
    /// A manual learn found a logo: the user has to confirm it on screen.
    case quickCandidate(LogoTemplate)
    case quickFailed
    case present
    /// None of the logos is seen: gone, or hidden by the background.
    case absent(LogoGoneClues)
}

/// Looks for the channel's saved logos. `transition`: a black or flat picture, where a missing logo says nothing.
private func checkSavedLogos(_ frame: LogoFrame, state: inout AnalyzerState, transition: Bool) -> Verdict {
    // Present when any of the channel's logos matches.
    guard let template = state.template else { return .unknown }
    var cornerCodes: [Int: [UInt8]] = [:]
    var shown: (edge: Float, white: Float) = (0, 0)
    var present = false
    let logos = [template] + state.extras
    for (index, logo) in logos.enumerated() {
        let codes = cornerCodes[logo.corner] ?? LogoMath.frameCodes(frame, corner: logo.corner)
        cornerCodes[logo.corner] = codes
        let match = LogoMath.match(logo, codes: codes)
        if match.present {
            shown = (match.edge, match.white)
            state.lastMatched = index + 1
            state.noteSeen(logo, luma: frame.luma)
            present = true
            break
        }
        // None so far: the diagnostics keep the closest one.
        if max(match.edge, match.white) > max(shown.edge, shown.white) { shown = (match.edge, match.white) }
    }
    state.lastFraction = shown.edge
    state.lastWhiteFraction = shown.white
    if present { return .present }
    if transition { return .unknown }
    return .absent(state.clues(logos, frame: frame))
}

private func analyze(_ data: Data, state: AnalyzerState) -> (AnalyzerState, Verdict) {
    var state = state
    guard let frame = LogoMath.decode(data) else { return (state, .unknown) }
    state.aspect = frame.aspect
    state.picture = AdPicture(luma: frame.luma, saturation: frame.saturation,
                              width: LogoGeometry.width, height: LogoGeometry.height)
    let stats = LogoMath.frameStats(frame.luma)
    // Black or flat frames (transitions, fades): say nothing.
    if stats.mean < LogoTuning.darkFrameMean || stats.std < LogoTuning.flatFrameStd {
        // Going through black is a change of scene.
        state.scene = nil
        state.checksSinceCut = 0
        state.darkChecks += 1
        guard state.template != nil, !state.confirming, state.framing == nil, state.quickLearner == nil else {
            return (state, .unknown)
        }
        // A dark film or trailer rather than a transition: the logo would be visible.
        let verdict = checkSavedLogos(frame, state: &state, transition: state.darkChecks <= LogoTuning.darkPatience)
        return (state, verdict)
    }
    state.darkChecks = 0
    if state.scene == nil {
        state.scene = LogoMath.scene(frame.luma)
        state.checksSinceCut += 1
    } else {
        state.noteScene(frame.luma)
    }

    if state.framing != nil {
        state.framing?.add(LogoMath.allCodes(frame))
        return (state, .framing)
    }

    // Manual quick learn: a fresh learner, nothing else is checked meanwhile.
    if var quick = state.quickLearner {
        quick.add(LogoMath.allCodes(frame))
        if let candidate = state.template,
           LogoMath.match(candidate, codes: LogoMath.frameCodes(frame, corner: candidate.corner)).present {
            state.quickCandidateHits += 1
        }
        if quick.count < LogoTuning.quickFrames {
            state.quickLearner = quick
            return (state, .quickProgress)
        }
        // A user-started learn begins with no rejected boxes; "No, try again" keeps the refused ones.
        let result = quick.evaluate(excluding: state.rejected + state.quickExcluded,
                                    persist: state.quickArea == nil ? LogoTuning.quickPersistFraction
                                        : LogoTuning.framedPersistFraction,
                                    orient: state.quickArea == nil ? LogoTuning.quickOrientFraction
                                        : LogoTuning.framedOrientFraction,
                                    requiredFrames: LogoTuning.quickFrames,
                                    only: state.quickArea)
        state.quickLearner = nil
        state.bestCorner = result.bestCorner
        state.bestCount = result.bestCount
        state.bestWhite = result.bestWhite
        // Nothing is saved here: the user confirms the traced boundary first. On a channel without
        // a saved logo it is meanwhile an ordinary candidate, so automatic confirmation goes on if
        // the question is dismissed. It never becomes an extra logo by itself.
        if let found = result.template {
            if !state.quickKeepsSaved {
                state.template = found
                state.extras = []
                state.confirming = true
                state.confirmChecks = 0
                state.confirmPresent = 0
            }
            state.learner = quick
            state.quickCandidateHits = 0
            return (state, .quickCandidate(found))
        }
        // No fresh shape, but the existing logo was seen while the user says the logo is on screen: ask about it.
        // Not when adding one, nor with several logos (a "Yes" would drop the others).
        if state.quickArea == nil, !state.quickAdding, state.extras.isEmpty, let candidate = state.template,
           Double(state.quickCandidateHits) >= Double(LogoTuning.quickFrames) * LogoTuning.quickCandidateShare {
            state.quickCandidateHits = 0
            return (state, .quickCandidate(candidate))
        }
        state.quickCandidateHits = 0
        return (state, .quickFailed)
    }

    if let template = state.template {
        if !state.confirming {
            let verdict = checkSavedLogos(frame, state: &state, transition: false)
            return (state, verdict)
        }
        let match = LogoMath.match(template, codes: LogoMath.frameCodes(frame, corner: template.corner))
        state.lastFraction = match.edge
        state.lastWhiteFraction = match.white
        let present = match.present
        state.confirmChecks += 1
        if present { state.confirmPresent += 1 }
        let seenShare = Double(state.confirmPresent) / Double(max(state.confirmChecks, 1))
        let tooRare = state.confirmChecks >= LogoTuning.confirmChecks
            && seenShare < LogoTuning.confirmEarlyRejectFraction
        if tooRare || state.confirmChecks >= LogoTuning.confirmGiveUpChecks {
            // Too often missing: a temporary overlay, not the channel logo.
            if let box = LogoGeometry.bounds(template.mask) {
                state.rejected.append(RejectedLogo(corner: template.corner, minX: box.minX, maxX: box.maxX,
                                                   minY: box.minY, maxY: box.maxY))
                if state.rejected.count > LogoTuning.maxRejected { state.rejected.removeFirst() }
            }
            state.template = nil
            state.confirming = false
            state.confirmChecks = 0
            state.confirmPresent = 0
            state.learner.reset()
            state.bestCount = 0
            return (state, .rejected)
        }
        if state.confirmPresent >= LogoTuning.confirmPresentTarget
            && state.confirmChecks >= LogoTuning.confirmChecks {
            var confirmed = template
            confirmed.confirmed = true
            state.template = confirmed
            state.confirming = false
            state.confirmChecks = 0
            state.confirmPresent = 0
            return (state, .confirmed(confirmed))
        }
        return (state, .confirming)
    }

    // Learning: a rolling window of the last valid frames, so an ad break cannot spoil it for good.
    state.learner.add(LogoMath.allCodes(frame))
    let result = state.learner.evaluate(excluding: state.rejected)
    state.bestCorner = result.bestCorner
    state.bestCount = result.bestCount
    state.bestWhite = result.bestWhite
    if let found = result.template {
        // The learner is kept (frozen) for the heat map; it is reset when the candidate is rejected.
        state.template = found
        state.confirming = true
        state.confirmChecks = 0
        state.confirmPresent = 0
        return (state, .learned(found))
    }
    return (state, .learning)
}

// MARK: - Detector

@MainActor
@Observable
final class LogoAdDetector {
    enum Status: Equatable {
        case off, learning, quickLearning, confirming, active, noLogo, disabled
        /// The user is asked "is this the logo?"; nothing is checked until the answer.
        case awaitingConfirmation(LogoTemplate)
    }

    private(set) var status: Status = .off
    /// True while the volume is lowered (drives the pill in the player).
    private(set) var isLowered = false
    /// Diagnostics shown in the player banner: pictures captured / failed, dark-or-flat frames,
    /// and logo seen / missing checks since this channel started.
    private(set) var shotsOK = 0
    private(set) var shotsFailed = 0
    private(set) var framesUnknown = 0
    private(set) var checksPresent = 0
    private(set) var checksAbsent = 0
    /// Among the missing ones: the logo may only be hidden by the background.
    private(set) var checksUnsure = 0
    /// Learning diagnostics: corner with the most persistent edge pixels, its count, frames in the window.
    private(set) var learnBestCorner = 3
    private(set) var learnBestCount = 0
    private(set) var learnBestWhite = 0
    private(set) var learnFrames = 0
    /// Width / height of the snapshots, to place the traced logo over the video (0 = unknown).
    private(set) var candidateAspect: Double = 0
    /// Valid frames collected by a manual quick learn, and a short message shown in the status label.
    private(set) var quickCount = 0
    private(set) var transientMessage: String?
    /// The open "is this the logo?" question is about one more logo of the channel.
    private(set) var confirmingAddedLogo = false
    /// Number (1...) of the channel logo that matched last (0 = none yet).
    private(set) var matchedLogo = 0
    @ObservationIgnored private var quickStarted = Date()
    @ObservationIgnored private var messageTask: Task<Void, Never>?
    /// Bumped when the menu changes the analyzer state, so an analysis already running cannot overwrite it.
    @ObservationIgnored private var stateEpoch = 0
    @ObservationIgnored private var learningSince = Date()
    @ObservationIgnored private var failStreak = 0
    @ObservationIgnored private var loggedCaptureResult = false

    /// Icon of the live banner while the ad volume cannot work on this channel yet; nil when all is well.
    var bannerSymbol: String? {
        switch status {
        case .learning, .quickLearning, .confirming, .awaitingConfirmation: return "waveform.badge.magnifyingglass"
        case .noLogo: return "speaker.badge.exclamationmark"
        case .off, .active, .disabled: return nil
        }
    }

    /// What the user should read: the answer to something they asked for, or how far it is.
    var shortMessage: String? {
        if let transientMessage { return transientMessage }
        return status == .quickLearning ? statusLabel : nil
    }

    /// One line for the banner ("Show details"), e.g. "Ads: Learning logo… · pictures 42 ✓ 0 ✗".
    var diagnosticsLine: String {
        var parts = [tr("Ads", "Pubs") + " : " + statusLabel,
                     tr("pictures", "images") + " \(shotsOK) ✓ \(shotsFailed) ✗"]
        if framesUnknown > 0 { parts.append(tr("dark/unreadable", "sombres/illisibles") + " \(framesUnknown)") }
        if checksPresent + checksAbsent > 0 {
            parts.append(tr("logo", "logo") + " \(checksPresent) ✓ \(checksAbsent) ✗ \(checksUnsure) ?")
        }
        if !state.extras.isEmpty && matchedLogo > 0 {
            parts.append(tr("logo", "logo") + " \(matchedLogo)/\(state.extras.count + 1)")
        }
        if status == .learning || status == .noLogo {
            if learnFrames >= LogoTuning.minDiagFrames {
                let best: String = tr("best", "meilleur") + ": " + cornerLabel(learnBestCorner)
                let white: String = tr("white", "blanc") + " \(learnBestWhite)"
                let need: String = tr("need", "min") + " \(LogoTuning.minMaskPixels)"
                parts.append("\(best) \(learnBestCount) px (\(white), \(need))")
            } else {
                parts.append(tr("frames", "images") + " \(learnFrames)/\(LogoTuning.learnFrames)")
            }
        }
        return parts.joined(separator: " · ")
    }
    private(set) var loweredPercent = 0

    private func cornerLabel(_ corner: Int) -> String {
        switch corner {
        case 0: return tr("top-left", "haut gauche")
        case 1: return tr("top-right", "haut droite")
        case 2: return tr("bottom-left", "bas gauche")
        default: return tr("bottom-right", "bas droite")
        }
    }

    @ObservationIgnored private var controller: VLCController?
    @ObservationIgnored private var channelID = 0
    @ObservationIgnored private var channelName = ""
    @ObservationIgnored private var log: (String) -> Void = { _ in }
    @ObservationIgnored private var state = AnalyzerState()
    @ObservationIgnored private var templates: [String: [LogoTemplate]]?
    /// Rejected candidates per channel, kept for the session only.
    @ObservationIgnored private var rejectedByChannel: [Int: [RejectedLogo]] = [:]
    /// Learning / confirmation progress per channel, kept for the whole process so that leaving and
    /// re-entering the full-screen player (or the preview) does not restart from zero.
    private static var savedStates: [Int: SavedChannelState] = [:]
    private static let maxSavedChannels = 6
    private static let savedStateLifetime: TimeInterval = 3600
    /// Heat map + diagnostics of the last detector that stopped (for manual reports sent when no player is open).
    static var lastHeatmap: String?
    /// Recent checks while active (time, logo present), for the 30-minute sanity check.
    @ObservationIgnored private var recent: [(time: Date, present: Bool)] = []
    @ObservationIgnored private var presentStreak = 0
    /// The logo is clearly gone since then (nil while it is seen, or may only be hidden).
    @ObservationIgnored private var absentSince: Date?
    @ObservationIgnored private var score = AdScore()
    @ObservationIgnored private var loweredSince: Date?
    /// End of the last ad break, and checks with the logo seen since.
    @ObservationIgnored private var breakEnd: Date?
    @ObservationIgnored private var seenSinceBreak = 0
    /// One letter per check, the newest last (see `trailLegend`), and the last decisions: for the reports.
    @ObservationIgnored private var trail: [String] = []
    @ObservationIgnored private var decisions: [String] = []
    private static let trailLegend = "R saved ad recognized, P logo seen, A gone, a gone but same scene, T logo's brightness, W bright background,"
        + " F faint logo, S seen in the average, - black"

    // Ads pointed out by the user (AdLibrary.swift).
    @ObservationIgnored private var tracker = AdTracker()
    /// The sound stays lowered at least until then: ad pointed out or recognized, whatever the logo says.
    @ObservationIgnored private var sureUntil: Date?
    /// The saved ad recognized last: "Not an ad" forgets it.
    @ObservationIgnored private var recognized: (ad: UUID, date: Date)?
    private struct AdRecord {
        var date: Date
        var picture: AdPicture?
        /// The channel's logo was seen in it.
        var logoSeen: Bool
    }
    /// The last seconds, always kept: they belong to the ad too when the user points it out.
    @ObservationIgnored private var latest: [AdRecord] = []
    /// Pictures of the ad being saved, and until when (nil = none).
    @ObservationIgnored private var recording: [AdRecord]?
    @ObservationIgnored private var recordUntil = Date()
    private static let recordBefore: TimeInterval = 4
    private static let recordTime: TimeInterval = 20

    private var isSureOfAd: Bool { sureUntil.map { $0 > Date() } ?? false }

    /// What the detector knows about a channel besides its logos, shared by the preview and the full screen.
    private struct ChannelMemory {
        var tones: [LogoTone]
        var breakEnd: Date?
        var seenSinceBreak: Int
        var holdUntilSeen: Bool
        var trail: [String]
        var decisions: [String]
        var date: Date
    }
    private static var memories: [Int: ChannelMemory] = [:]
    private static let memoryLifetime: TimeInterval = 900

    private func remember() {
        guard channelID != 0 else { return }
        Self.memories[channelID] = ChannelMemory(tones: state.tones, breakEnd: breakEnd, seenSinceBreak: seenSinceBreak,
                                                 holdUntilSeen: holdUntilSeen, trail: trail, decisions: decisions, date: Date())
        if Self.memories.count > Self.maxSavedChannels {
            let oldest = Self.memories.min { $0.value.date < $1.value.date }?.key
            if let oldest { Self.memories[oldest] = nil }
        }
    }

    /// The brightness of the logos is kept for as long as the app runs, the rest only for a moment.
    private func recall() {
        let memory = Self.memories[channelID]
        state.tones = memory?.tones ?? []
        let fresh = memory.flatMap { Date().timeIntervalSince($0.date) < Self.memoryLifetime ? $0 : nil }
        breakEnd = fresh?.breakEnd
        seenSinceBreak = fresh?.seenSinceBreak ?? 0
        holdUntilSeen = fresh?.holdUntilSeen ?? false
        trail = fresh?.trail ?? []
        decisions = memory?.decisions ?? []
        score.reset()
    }

    private func note(_ letter: String) {
        trail.append(letter)
        if trail.count > 60 { trail.removeFirst(trail.count - 60) }
    }

    private func noteDecision(_ text: String) {
        let time = Date().formatted(date: .omitted, time: .standard)
        decisions.append("\(time) \(text) [\(trail.suffix(30).joined())]")
        if decisions.count > 20 { decisions.removeFirst(decisions.count - 20) }
        log("\(text) (\(channelName)) [\(trail.suffix(30).joined())]")
    }
    /// Set after a very long absence: no lowering until one of the saved logos is seen again.
    @ObservationIgnored private var holdUntilSeen = false
    @ObservationIgnored private var warmup = 0
    @ObservationIgnored private var wasPlaying = false
    @ObservationIgnored private var rampTask: Task<Void, Never>?

    /// The volume lowered right now, for the detector that takes over when the same channel goes from the preview
    /// to the full screen or back: it stays lowered instead of starting from zero.
    private struct CarriedLowering {
        var channelID: Int
        var percent: Int
        var absentSince: Date?
        var loweredSince: Date?
        var sureUntil: Date?
        var recognized: (ad: UUID, date: Date)?
        var date: Date
    }
    private static var carried: CarriedLowering?
    private static let carryLifetime: TimeInterval = 5
    private static var lastClaim = 0
    @ObservationIgnored private var claim = 0

    /// This detector decides the volume of its controller (no other one took over).
    private var isInCharge: Bool { controller.map { $0.adVolumeClaim == claim } ?? false }

    private func carryLowering() {
        Self.carried = CarriedLowering(channelID: channelID, percent: loweredPercent, absentSince: absentSince,
                                         loweredSince: loweredSince, sureUntil: sureUntil, recognized: recognized, date: Date())
    }

    /// Bumped by every run, so a cancelled older run cannot clean up after a newer one.
    @ObservationIgnored private var runToken = 0

    var statusLabel: String {
        if let transientMessage { return transientMessage }
        switch status {
        case .off: return tr("Off", "Désactivé")
        case .learning: return tr("Learning logo…", "Apprentissage du logo…")
        case .quickLearning:
            return tr("Learning the logo… (\(quickCount)/\(LogoTuning.quickFrames))",
                      "Apprentissage du logo… (\(quickCount)/\(LogoTuning.quickFrames))")
        case .confirming: return tr("Confirming logo…", "Confirmation du logo…")
        case .awaitingConfirmation:
            return tr("Is this the logo? Confirm on screen", "Est-ce le logo ? Confirmez à l'écran")
        case .active:
            if let template = state.template, template.confirmed, !state.confirming {
                if !state.extras.isEmpty {
                    let corners = ([template] + state.extras).map { cornerLabel($0.corner) }.joined(separator: ", ")
                    let count = state.extras.count + 1
                    return tr("Logos saved: \(count) (\(corners))", "Logos enregistrés : \(count) (\(corners))")
                }
                return tr("Logo saved: ", "Logo enregistré : ") + cornerLabel(template.corner)
            }
            return tr("Active", "Actif")
        case .noLogo: return tr("No logo found", "Aucun logo trouvé")
        case .disabled: return tr("Off for this channel", "Désactivé pour cette chaîne")
        }
    }

    var channelDisabled: Bool { AdSettings.isDisabled(channel: channelID) }

    /// "This is an ad" can be offered: the feature works on this channel and the sound is normal.
    var canMarkAd: Bool {
        guard AdSettings.enabled, !isLowered else { return false }
        switch status {
        case .off, .disabled, .quickLearning, .awaitingConfirmation: return false
        case .learning, .confirming, .active, .noLogo: return true
        }
    }

    /// The logo the user is being asked about (nil when no question is open).
    var templateToConfirm: LogoTemplate? {
        if case .awaitingConfirmation(let template) = status { return template }
        return nil
    }

    /// An automatic candidate is being confirmed: the menu can offer "Check the found logo".
    var canCheckCandidate: Bool { status == .confirming }

    /// The channel has a saved logo and room for another: the menu can offer "Add another logo".
    var canAddLogo: Bool { (1..<LogoTuning.maxLogos).contains(savedLogos.count) }

    /// The current channel's confirmed logos.
    private var savedLogos: [LogoTemplate] {
        (templates?[String(channelID)] ?? []).filter(\.confirmed)
    }

    /// Puts the channel's saved logos back in the analyzer (nothing changes when there are none).
    private func loadSavedLogos() {
        guard let saved = templates?[String(channelID)], let first = saved.first else { return }
        state.template = first
        state.extras = Array(saved.dropFirst())
        state.lastMatched = 0
        matchedLogo = 0
        // Unconfirmed templates have to prove themselves first.
        state.confirming = !first.confirmed
        state.confirmChecks = 0
        state.confirmPresent = 0
    }

    // MARK: Menu actions

    /// 0 = off for this channel, 1 = on, 2 = forget the learned logo and learn again,
    /// 3 = learn the logo now (it must be visible on screen; replaces all the channel's logos),
    /// 4 = check the found candidate on screen, 5 = add another logo (it must be visible on screen).
    func applyMenuChoice(_ value: Int) {
        switch value {
        case 3:
            startQuickLearn(adding: false)
        case 5:
            guard canAddLogo else { return }
            startQuickLearn(adding: true)
        case 4:
            guard state.confirming, let template = state.template else { return }
            stateEpoch += 1
            messageTask?.cancel()
            transientMessage = nil
            state.quickAdding = false
            state.quickArea = nil
            askToConfirm(template)
        case 0:
            AdSettings.setDisabled(true, channel: channelID)
            restoreNow()
            status = .disabled
            log("Ad volume off for \(channelName)")
        case 1:
            AdSettings.setDisabled(false, channel: channelID)
            status = restingStatus
        default:
            AdSettings.setDisabled(false, channel: channelID)
            restoreNow()
            discardTemplate(reason: "re-learning requested")
        }
    }

    /// The user says this is not an ad: normal sound at once, until the logo has been seen again.
    func notAnAd() {
        guard isLowered else { return }
        noteDecision("WRONG, not an ad says the user")
        recording = nil
        latest = []
        tracker.reset()
        if let recognized, isSureOfAd || Date().timeIntervalSince(recognized.date) < 15 {
            AdLibrary.shared.remove(recognized.ad)
            log("Saved ad forgotten")
        }
        recognized = nil
        raise(reason: nil)
        // The next break is not expected right away.
        breakEnd = Date()
        holdUntilSeen = true
        remember()
        showMessage(tr("Sound back to normal until the logo is seen again", "Son normal jusqu’à ce que le logo soit revu"))
    }

    /// The user says this is an ad: lowers the sound at once and remembers the ad.
    func markAd() {
        guard AdSettings.enabled, !channelDisabled, controller != nil, isInCharge else { return }
        let now = Date()
        recording = latest.filter { now.timeIntervalSince($0.date) <= Self.recordBefore }
        recordUntil = now.addingTimeInterval(Self.recordTime)
        sureUntil = recordUntil
        holdUntilSeen = false
        absentSince = nil
        presentStreak = 0
        score.reset()
        if isLowered { noteDecision("MISSED, this is an ad says the user") } else { lower(reason: "MISSED, this is an ad says the user") }
        carryLowering()
        remember()
        showMessage(tr("Sound lowered, this ad will be recognized next time",
                       "Son baissé, cette pub sera reconnue la prochaine fois"))
    }

    /// Keeps the pictures of the ad being saved, and lowers the sound when a saved ad is recognized.
    private func followAds(_ hits: [AdHit], logoSeen: Bool) {
        let now = Date()
        let record = AdRecord(date: now, picture: state.picture, logoSeen: logoSeen)
        latest.append(record)
        latest.removeAll { now.timeIntervalSince($0.date) > Self.recordBefore }
        if recording != nil {
            recording?.append(record)
            // The logo is back for good after having been away: the ad is over.
            let records = recording ?? []
            let over = records.count - Self.adPart(of: records).upperBound >= 6
            if now >= recordUntil || over {
                finishRecording()
                if over { sureUntil = nil }
            }
            return
        }
        guard let picture = state.picture, let found = tracker.add(hits, picture: picture, at: now),
              let ad = AdLibrary.shared.ads.first(where: { $0.id == found.ad }) else { return }
        note("R")
        // Until the end of what is known of it.
        sureUntil = now.addingTimeInterval(min(max(ad.duration - found.time, 0), 30) + 1.5)
        if recognized?.ad != ad.id || !isLowered { AdLibrary.shared.markSeen(ad.id) }
        recognized = (ad.id, now)
        if !isLowered {
            presentStreak = 0
            lower(reason: "Saved ad recognized")
        }
    }

    /// The records of the ad itself, without the end of the show before it and the start of the one after: there
    /// the logo is seen. Everything when the logo also shows during the ad (some channels keep it on).
    private static func adPart(of records: [AdRecord]) -> Range<Int> {
        let all = 0..<records.count
        guard let first = records.firstIndex(where: { !$0.logoSeen }),
              let last = records.lastIndex(where: { !$0.logoSeen }) else { return all }
        let part = first..<(last + 1)
        let without = records[part].filter { !$0.logoSeen }.count
        return part.count >= 4 && without * 10 >= part.count * 6 ? part : all
    }

    /// Saves the ad with the pictures collected so far.
    private func finishRecording() {
        guard let recorded = recording else { return }
        recording = nil
        let records = Array(recorded[Self.adPart(of: recorded)])
        guard let start = records.first?.date else { return }
        let samples = records.compactMap { record in
            record.picture.map { SavedAd.Sample(time: record.date.timeIntervalSince(start), picture: $0) }
        }
        if let saved = AdLibrary.shared.add(samples, channel: channelName) {
            // "Not an ad" soon after also forgets it.
            recognized = (saved, Date())
            log("Ad saved from \(channelName): \(samples.count) pictures")
        } else {
            log("Ad not saved from \(channelName): pictures too plain")
        }
    }

    /// End of a sure ad: the logo decides again, or the sound comes back where there is none to look for.
    private func endSureAd() {
        guard let until = sureUntil, until <= Date() else { return }
        sureUntil = nil
        presentStreak = 0
        guard isLowered else { return }
        if state.template == nil || state.confirming || holdUntilSeen { raise(reason: "Sound back, end of the ad") }
    }

    /// Where the frame starts: around the logo already known or found, else in the likeliest corner.
    func startingFrame(adding: Bool) -> LogoBox {
        candidateAspect = state.aspect
        if !adding, let template = state.template, let box = LogoGeometry.bounds(template.mask) {
            let margin = 5
            return LogoBox(corner: template.corner,
                           minX: max(box.minX - margin, 0), maxX: min(box.maxX + margin, LogoGeometry.cornerWidth - 1),
                           minY: max(box.minY - margin, 0), maxY: min(box.maxY + margin, LogoGeometry.cornerHeight - 1))
        }
        return LogoBox(corner: min(max(learnBestCorner, 0), 3), minX: 36, maxX: 77, minY: 24, maxY: 47)
    }

    /// Pictures collected since the frame was opened (observed by the player to size the frame).
    private(set) var framingCount = 0

    /// The frame is on screen: collects pictures to size it; nothing else is checked meanwhile.
    func beginFraming() {
        stateEpoch += 1
        state.framing = LogoLearner()
        framingCount = 0
    }

    func endFraming() {
        guard state.framing != nil else { return }
        stateEpoch += 1
        state.framing = nil
        framingCount = 0
    }

    /// Sizes the frame around the logo under the cross, until the user changes it.
    func fit(_ editor: inout LogoFrameEditor) {
        guard editor.acceptsFit, let framing = state.framing,
              !editor.isFitted || framing.count <= LogoTuning.fitFrames else { return }
        let aimed = editor.aimed
        if let box = framing.fittedBox(corner: aimed.corner, x: aimed.x, y: aimed.y) { editor.fit(to: box) }
    }

    /// "Show where the logo is" / "Add another logo": studies only the frame placed by the user.
    func learnLogo(in area: LogoBox, adding: Bool) {
        guard !adding || canAddLogo else { return }
        startQuickLearn(adding: adding, area: area)
    }

    /// The open question is about a logo found in the user's frame.
    var confirmingFramedLogo: Bool { templateToConfirm != nil && state.quickArea != nil }

    /// "No" to a logo found in the user's frame: forget it; the player shows the frame again.
    func refuseFramedCandidate() {
        guard templateToConfirm != nil else { return }
        stateEpoch += 1
        state.quickArea = nil
        state.quickAdding = false
        state.template = nil
        state.extras = []
        state.confirming = false
        state.confirmChecks = 0
        state.confirmPresent = 0
        state.learner.reset()
        state.bestCount = 0
        state.bestWhite = 0
        learningSince = Date()
        Self.savedStates[channelID] = nil
        loadSavedLogos()
        status = restingStatus
        log("Logo found in the frame refused by the user for \(channelName)")
    }

    private func startQuickLearn(adding: Bool, area: LogoBox? = nil) {
        AdSettings.setDisabled(false, channel: channelID)
        guard AdSettings.enabled else {
            showMessage(tr("Turn on ad volume in Settings → Live TV", "Activez le volume des pubs dans Réglages → Télé en direct"))
            return
        }
        // Restore the volume first, so the logo is learned from a normal picture and sound.
        if isLowered { restoreNow() }
        stateEpoch += 1
        messageTask?.cancel()
        transientMessage = nil
        rejectedByChannel[channelID] = nil
        Self.savedStates[channelID] = nil
        state.rejected = []
        state.quickAdding = adding
        state.quickArea = area
        beginQuickRun()
        log("Manual logo learning started for \(channelName)" + (adding ? " (another logo)" : "") + (area == nil ? "" : " in the user's frame"))
    }

    private func beginQuickRun() {
        state.quickLearner = LogoLearner()
        state.quickCandidateHits = 0
        let saved = savedLogos
        state.quickKeepsSaved = !saved.isEmpty
        // No area is excluded when adding: a news logo often sits exactly where the usual one was
        // (the usual one is gone meanwhile). The user sees the trace and confirms it.
        state.quickExcluded = []
        quickStarted = Date()
        quickCount = 0
        status = .quickLearning
    }

    // MARK: Confirmation on screen

    private func askToConfirm(_ template: LogoTemplate) {
        // Normal sound while the question is open.
        restoreNow()
        candidateAspect = state.aspect
        confirmingAddedLogo = state.quickAdding
        status = .awaitingConfirmation(template)
    }

    /// "Yes, save it".
    func confirmCandidate() {
        guard var template = templateToConfirm else { return }
        stateEpoch += 1
        template.confirmed = true
        // "Add another logo" appends; anything else replaces all the channel's logos.
        var logos = state.quickAdding ? savedLogos : []
        logos.append(template)
        logos = Array(logos.prefix(LogoTuning.maxLogos))
        state.quickArea = nil
        templates?[String(channelID)] = logos
        Self.saveTemplates(templates ?? [:])
        state.quickAdding = false
        loadSavedLogos()
        Self.savedStates[channelID] = nil
        recent = []
        presentStreak = 0
        absentSince = nil
        status = .active
        log("Logo confirmed by the user for \(channelName) (corner \(LogoGeometry.englishName(template.corner)), \(template.mask.count) px)")
    }

    /// "No, try again": the traced shape is excluded and a new quick learn starts.
    func rejectCandidate() {
        guard let template = templateToConfirm else { return }
        stateEpoch += 1
        reject(template)
        // Refusing a shape also drops a saved logo at that place (not while adding one).
        if !state.quickAdding, let saved = templates?[String(channelID)] {
            let kept = saved.filter { !$0.overlaps(template) }
            if kept.count != saved.count {
                templates?[String(channelID)] = kept.isEmpty ? nil : kept
                Self.saveTemplates(templates ?? [:])
            }
        }
        rejectedByChannel[channelID] = state.rejected
        Self.savedStates[channelID] = nil
        state.template = nil
        state.extras = []
        state.confirming = false
        state.confirmChecks = 0
        state.confirmPresent = 0
        state.learner.reset()
        state.bestCount = 0
        state.bestWhite = 0
        learningSince = Date()
        beginQuickRun()
        log("Logo candidate refused by the user for \(channelName), learning again")
    }

    /// Back: the saved logos stay as they are. Without any, the unconfirmed candidate keeps being
    /// confirmed automatically.
    func cancelConfirmation() {
        guard templateToConfirm != nil else { return }
        stateEpoch += 1
        state.quickAdding = false
        state.quickArea = nil
        if !state.confirming { loadSavedLogos() }
        status = restingStatus
    }

    private func reject(_ template: LogoTemplate) {
        guard let box = LogoGeometry.bounds(template.mask) else { return }
        state.rejected.append(RejectedLogo(corner: template.corner, minX: box.minX, maxX: box.maxX,
                                           minY: box.minY, maxY: box.maxY))
        if state.rejected.count > LogoTuning.maxRejected { state.rejected.removeFirst() }
    }

    /// Ends a quick learn that did not find the logo.
    private func failQuickLearn(reason: String) {
        stateEpoch += 1
        state.quickLearner = nil
        quickCount = 0
        state.quickAdding = false
        state.quickArea = nil
        // After "No, try again" there is no template in memory: go back to the saved logos, if any is left.
        if state.template == nil { loadSavedLogos() }
        status = restingStatus
        log("Manual logo learning failed for \(channelName): \(reason)")
        let best = learnBestCount > 0
            ? " (" + tr("best", "meilleur") + ": \(learnBestCount) px)" : ""
        showMessage(tr("Logo not found — try when the logo is clearly visible",
                       "Logo introuvable — réessayez quand le logo est bien visible") + best)
    }

    private func showMessage(_ text: String) {
        messageTask?.cancel()
        transientMessage = text
        messageTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(LogoTuning.quickMessageDuration))
            if Task.isCancelled { return }
            self?.transientMessage = nil
        }
    }

    /// Status to show when nothing special happened: by what the analyzer currently holds.
    private var restingStatus: Status {
        guard state.template != nil else { return .learning }
        return state.confirming ? .confirming : .active
    }

    // MARK: Lifecycle

    /// Runs until the surrounding task is cancelled (channel change, player closed); always restores the volume.
    func run(controller: VLCController, channelID: Int, channelName: String, log: @escaping (String) -> Void) async {
        ErrorReporter.activeDetector = self
        // Lowered a moment ago on this channel, by the other screen or by this one: goes on without a break.
        var inherited = Self.carried
        if let kept = inherited, kept.channelID != channelID || !AdSettings.enabled
            || AdSettings.isDisabled(channel: channelID) || Date().timeIntervalSince(kept.date) > Self.carryLifetime {
            inherited = nil
        }
        if inherited == nil || self.controller !== controller { restoreNow() }
        finishRecording()
        latest = []
        tracker.reset()
        sureUntil = inherited?.sureUntil
        recognized = inherited?.recognized
        rampTask?.cancel()
        rampTask = nil
        Self.carried = inherited
        runToken += 1
        let token = runToken
        Self.lastClaim += 1
        claim = Self.lastClaim
        controller.adVolumeClaim = claim
        self.controller = controller
        self.channelID = channelID
        self.channelName = channelName
        self.log = log
        state = AnalyzerState()
        stateEpoch += 1
        quickCount = 0
        transientMessage = nil
        messageTask?.cancel()
        learningSince = Date()
        if let kept = Self.savedStates[channelID], Date().timeIntervalSince(kept.savedAt) < Self.savedStateLifetime {
            // Same channel as before: carry on where the learning / confirmation stopped.
            state = kept.state
            learningSince = kept.learningSince
        } else {
            Self.savedStates[channelID] = nil
        }
        learnBestCorner = 3
        learnBestCount = 0
        learnBestWhite = 0
        learnFrames = 0
        candidateAspect = 0
        presentStreak = 0
        absentSince = nil
        loweredSince = nil
        warmup = 3
        wasPlaying = false
        if let inherited {
            loweredPercent = inherited.percent
            absentSince = inherited.absentSince
            loweredSince = inherited.loweredSince ?? Date()
            isLowered = true
            controller.volumeScale = 1.0 - Double(inherited.percent) / 100.0
        } else {
            isLowered = false
            controller.volumeScale = 1.0
        }
        status = .off
        shotsOK = 0
        shotsFailed = 0
        framesUnknown = 0
        checksPresent = 0
        checksAbsent = 0
        checksUnsure = 0
        failStreak = 0
        loggedCaptureResult = false
        // Read again each time: another detector (preview, player) may have changed the file.
        templates = Self.loadTemplates()
        confirmingAddedLogo = false
        matchedLogo = 0
        state.quickAdding = false
        state.quickArea = nil
        recent = []
        if let rejected = rejectedByChannel[channelID] { state.rejected = rejected }
        // The saved logos win over a kept candidate; a confirmed state always comes from the file.
        if state.template == nil || !state.confirming || !savedLogos.isEmpty { loadSavedLogos() }
        recall()
        learnBestCorner = state.bestCorner
        learnBestCount = state.bestCount
        learnBestWhite = state.bestWhite
        learnFrames = state.learner.count

        while !Task.isCancelled && token == runToken {
            let started = Date()
            await tick()
            if Task.isCancelled || token != runToken { break }
            // Twice as many pictures of an ad being saved.
            let wait = max(0.1, (recording == nil ? 1.0 : 0.5) - Date().timeIntervalSince(started))
            try? await Task.sleep(for: .seconds(wait))
        }
        if token == runToken { stop() }
    }

    /// Restores the normal volume and forgets the controller. A lowered volume is kept a little longer, in case the
    /// other screen (preview or full screen) goes on with the same channel.
    func stop() {
        if controller != nil {
            saveState()
            Self.lastHeatmap = "channel \(channelName), stopped at \(Date().formatted(date: .omitted, time: .standard))\n"
                + diagnosticsLine + "\n\n" + heatmapReport()
        }
        // A run that is still waiting for its next check must not touch anything afterwards.
        runToken += 1
        finishRecording()
        if isLowered, isInCharge, let controller {
            rampTask?.cancel()
            rampTask = nil
            carryLowering()
            let claim = self.claim
            Task { [weak controller] in
                try? await Task.sleep(for: .seconds(3))
                // Nobody took over: back to normal.
                guard let controller, controller.adVolumeClaim == claim else { return }
                controller.volumeScale = 1.0
                Self.carried = nil
            }
            withAnimation(.easeInOut(duration: 0.3)) { isLowered = false }
            presentStreak = 0
            absentSince = nil
            loweredSince = nil
            score.reset()
        } else {
            restoreNow()
        }
        controller = nil
        messageTask?.cancel()
        transientMessage = nil
        status = .off
        if ErrorReporter.activeDetector === self { ErrorReporter.activeDetector = nil }
    }

    /// Remembers the learning progress of the current channel (a confirmed logo is in the template file already).
    private func saveState() {
        guard channelID != 0 else { return }
        if state.template != nil && !state.confirming {
            Self.savedStates[channelID] = nil
            return
        }
        var saved = state
        saved.quickLearner = nil
        saved.quickArea = nil
        saved.framing = nil
        Self.savedStates[channelID] = SavedChannelState(state: saved, learningSince: learningSince, savedAt: Date())
        if Self.savedStates.count > Self.maxSavedChannels {
            let oldest = Self.savedStates.min { $0.value.savedAt < $1.value.savedAt }?.key
            if let oldest { Self.savedStates[oldest] = nil }
        }
    }

    // MARK: One check

    private func tick() async {
        // The other screen took over this controller: nothing to do any more.
        guard let controller, isInCharge else { return }
        if isLowered { carryLowering() }
        endSureAd()
        let token = runToken
        if state.quickLearner != nil, Date().timeIntervalSince(quickStarted) > LogoTuning.quickTimeout {
            failQuickLearn(reason: "timeout")
            return
        }
        if !AdSettings.enabled {
            if state.quickLearner != nil { failQuickLearn(reason: "ad volume is off") }
            if isLowered || status != .off { restoreNow() }
            status = .off
            return
        }
        if AdSettings.isDisabled(channel: channelID), state.framing == nil {
            if state.quickLearner != nil { failQuickLearn(reason: "ad volume is off for this channel") }
            if isLowered { restoreNow() }
            status = .disabled
            return
        }
        if status == .off || status == .disabled { status = restingStatus }
        // Waiting for the user's answer: no checks and no volume changes.
        if templateToConfirm != nil { return }

        let playing = controller.status == .playing && controller.isPlaying
        if !playing {
            wasPlaying = false
            return
        }
        if !wasPlaying {
            // Stream just (re)started: the first pictures may still belong to the previous channel.
            wasPlaying = true
            warmup = max(warmup, 2)
        }
        if warmup > 0 {
            warmup -= 1
            return
        }

        // Keep a lowered volume in step with the percentage chosen in Settings.
        if isLowered, AdSettings.percent != loweredPercent {
            loweredPercent = AdSettings.percent
            ramp(to: 1.0 - Double(loweredPercent) / 100.0)
        }

        guard let data = await controller.captureSnapshotData() else {
            shotsFailed += 1
            failStreak += 1
            if failStreak == 10 && !loggedCaptureResult {
                loggedCaptureResult = true
                log("Ad detection: VLC could not capture a picture of \(channelName) (10 tries in a row)")
            }
            return
        }
        shotsOK += 1
        failStreak = 0
        if !loggedCaptureResult {
            loggedCaptureResult = true
            log("Ad detection: first picture captured for \(channelName) (\(data.count) bytes)")
        }
        if Task.isCancelled { return }
        let snapshotState = state
        let epoch = stateEpoch
        let savedAds = AdLibrary.shared.ads
        let (newState, verdict, adHits) = await Task.detached(priority: .utility) { () -> (AnalyzerState, Verdict, [AdHit]) in
            let (state, verdict) = analyze(data, state: snapshotState)
            let hits = state.picture.map { AdLibrary.hits(for: $0, in: savedAds) } ?? []
            return (state, verdict, hits)
        }.value
        if Task.isCancelled { return }
        // The channel may have been switched while analysing.
        guard token == runToken, self.controller === controller, epoch == stateEpoch, isInCharge else { return }
        state = newState
        if let quick = newState.quickLearner, quickCount != quick.count { quickCount = quick.count }
        let framed = newState.framing?.count ?? 0
        if framingCount != framed { framingCount = framed }
        rejectedByChannel[channelID] = newState.rejected
        saveState()
        if learnBestCorner != newState.bestCorner { learnBestCorner = newState.bestCorner }
        if learnBestCount != newState.bestCount { learnBestCount = newState.bestCount }
        if learnBestWhite != newState.bestWhite { learnBestWhite = newState.bestWhite }
        if learnFrames != newState.learner.count { learnFrames = newState.learner.count }
        if matchedLogo != newState.lastMatched { matchedLogo = newState.lastMatched }
        if state.framing == nil, state.quickLearner == nil {
            if case .present = verdict { followAds(adHits, logoSeen: true) } else { followAds(adHits, logoSeen: false) }
        }

        switch verdict {
        case .present: checksPresent += 1
        case .absent(let clues):
            checksAbsent += 1
            if clues.cannotTell { checksUnsure += 1 }
        case .unknown:
            framesUnknown += 1
            note("-")
        default: break
        }

        switch verdict {
        case .unknown, .framing:
            break
        case .learning:
            // Keep learning on a sliding window; only say "no logo" after a long fruitless search.
            status = Date().timeIntervalSince(learningSince) > LogoTuning.noLogoAfter ? .noLogo : .learning
        case .learned(let template):
            // Candidate only: no volume change and nothing saved until it is confirmed.
            status = .confirming
            log("Logo candidate for \(channelName) (corner \(LogoGeometry.englishName(template.corner)), \(template.mask.count) px), confirming")
        case .confirming:
            status = .confirming
        case .confirmed(let template):
            // Automatic confirmation only ever fills the first logo.
            if savedLogos.isEmpty {
                templates?[String(channelID)] = [template]
                Self.saveTemplates(templates ?? [:])
            }
            status = .active
            recent = []
            log("Logo confirmed for \(channelName) (corner \(LogoGeometry.englishName(template.corner)), \(template.mask.count) px)")
        case .quickProgress:
            status = .quickLearning
        case .quickCandidate(let template):
            // Not saved yet: the player shows its outline and asks.
            quickCount = 0
            askToConfirm(template)
            log("Logo found for \(channelName) (corner \(LogoGeometry.englishName(template.corner)), \(template.mask.count) px), asking the user")
        case .quickFailed:
            failQuickLearn(reason: "no corner has a persistent logo (best \(LogoGeometry.englishName(newState.bestCorner)) \(newState.bestCount) px)")
        case .rejected:
            if savedLogos.isEmpty {
                templates?[String(channelID)] = nil
                Self.saveTemplates(templates ?? [:])
            }
            status = .learning
            learningSince = Date()
            log("Logo candidate rejected (temporary overlay) for \(channelName)")
        case .present:
            status = .active
            holdUntilSeen = false
            noteCheck(present: true)
            note("P")
            presentStreak += 1
            seenSinceBreak += 1
            absentSince = nil
            score.reset()
            if presentStreak >= 2 && isLowered && !isSureOfAd { raise(reason: "Sound back, logo seen") }
            remember()
        case .absent(let clues):
            status = .active
            presentStreak = 0
            noteCheck(present: false)
            note(clues.letter)
            let now = Date()
            let soonAfterBreak = seenSinceBreak >= AdScore.quietSeen
                && (breakEnd.map { now.timeIntervalSince($0) < AdScore.quietTime } ?? false)
            let decision: AdScore.Decision = holdUntilSeen || isSureOfAd ? .none
                : score.logoGone(clues, loweredFor: isLowered ? now.timeIntervalSince(loweredSince ?? now) : nil,
                                 soonAfterBreak: soonAfterBreak)
            // A logo that may only be hidden is not "gone for a long time".
            if clues.cannotTell && !isLowered && score.ad == 0 { absentSince = nil }
            if !clues.cannotTell && absentSince == nil { absentSince = now }
            if let since = absentSince, now.timeIntervalSince(since) > AdScore.longestBreak, !isSureOfAd {
                // Logo gone far longer than any ad break (e.g. a news show with its own logo):
                // bring the sound back and wait until a saved logo is seen again. The saved logos
                // are KEPT (the user may have confirmed them); "Add another logo" covers the new one.
                if isLowered { raise(reason: nil) }
                if !holdUntilSeen {
                    holdUntilSeen = true
                    noteDecision("Logo gone for a long time, normal sound until it is seen again")
                }
            } else if decision == .lower {
                lower(reason: "Ad detected")
            } else if decision == .raise {
                raise(reason: "Sound back, the logo is probably hidden")
            }
            remember()
        }
    }

    // MARK: Slow sanity check

    private func noteCheck(present: Bool) {
        let now = Date()
        recent.append((now, present))
        let cutoff = now.addingTimeInterval(-LogoTuning.slowWindow)
        if let firstKept = recent.firstIndex(where: { $0.time >= cutoff }), firstKept > 0 {
            recent.removeFirst(firstKept)
        }
    }

    /// True when the logo was missing from more than 60 % of the checks of the last 30 minutes.
    private func slowCheckFailed() -> Bool {
        guard let first = recent.first, Date().timeIntervalSince(first.time) >= LogoTuning.slowMinSpan,
              recent.count >= 300 else { return false }
        let absent = recent.filter { !$0.present }.count
        return Double(absent) / Double(recent.count) > LogoTuning.slowMaxAbsentFraction
    }

    // MARK: Volume

    private func lower(reason: String) {
        loweredPercent = AdSettings.percent
        withAnimation(.easeInOut(duration: 0.3)) { isLowered = true }
        loweredSince = Date()
        carryLowering()
        ramp(to: 1.0 - Double(loweredPercent) / 100.0)
        noteDecision("\(reason), sound -\(loweredPercent) %")
    }

    /// `reason`: for the report (nil = noted by the caller).
    private func raise(reason: String?) {
        withAnimation(.easeInOut(duration: 0.3)) { isLowered = false }
        // Long enough to be an ad break: the next one is not expected right away.
        if let since = loweredSince, Date().timeIntervalSince(since) >= AdScore.shortestBreak { breakEnd = Date() }
        seenSinceBreak = 0
        loweredSince = nil
        sureUntil = nil
        score.reset()
        Self.carried = nil
        ramp(to: 1.0)
        if let reason { noteDecision(reason) }
    }

    /// Immediate restore (stop, setting off, channel disabled).
    private func restoreNow() {
        rampTask?.cancel()
        rampTask = nil
        if isInCharge {
            controller?.volumeScale = 1.0
            Self.carried = nil
        }
        if isLowered { withAnimation(.easeInOut(duration: 0.3)) { isLowered = false } }
        presentStreak = 0
        absentSince = nil
        loweredSince = nil
        sureUntil = nil
        score.reset()
    }

    /// Smooth change over about half a second.
    private func ramp(to target: Double) {
        rampTask?.cancel()
        guard let controller, isInCharge else { return }
        let start = controller.volumeScale
        let claim = self.claim
        rampTask = Task { [weak controller] in
            let steps = 5
            for step in 1...steps {
                try? await Task.sleep(for: .milliseconds(100))
                if Task.isCancelled || controller?.adVolumeClaim != claim { return }
                controller?.volumeScale = start + (target - start) * Double(step) / Double(steps)
            }
        }
    }

    private func discardTemplate(reason: String) {
        templates?[String(channelID)] = nil
        Self.saveTemplates(templates ?? [:])
        if reason == "re-learning requested" { rejectedByChannel[channelID] = nil }
        Self.savedStates[channelID] = nil
        state = AnalyzerState()
        state.rejected = rejectedByChannel[channelID] ?? []
        learningSince = Date()
        learnBestCount = 0
        learnBestWhite = 0
        learnFrames = 0
        matchedLogo = 0
        recent = []
        presentStreak = 0
        absentSince = nil
        status = .learning
        log("Logo template dropped for \(channelName): \(reason)")
    }

    // MARK: Debug heat map

    /// ASCII persistence maps of the 4 corners, for tuning (included in manual reports).
    func heatmapReport() -> String {
        let learner = state.learner
        let eval = learner.evaluate(excluding: state.rejected)
        var out: [String] = []
        out.append("channel: \(channelName) (id \(channelID))")
        out.append("status: \(statusLabel) | window \(learner.count)/\(LogoTuning.learnFrames) valid frames"
                   + " | searching \(Int(Date().timeIntervalSince(learningSince))) s")
        out.append("best: \(LogoGeometry.englishName(eval.bestCorner)) \(eval.bestCount) px (need \(LogoTuning.minMaskPixels))")
        out.append("counts: pictures \(shotsOK) ok \(shotsFailed) failed | dark/unreadable \(framesUnknown)"
                   + " | logo checks \(checksPresent) present \(checksAbsent) absent, of which \(checksUnsure) unsure")
        out.append("saved ads: \(AdLibrary.shared.ads.count)")
        out.append("sound changes, newest last (\(Self.trailLegend)):")
        out.append(contentsOf: decisions.isEmpty ? ["  none"] : decisions.map { "  " + $0 })
        out.append("last checks: \(trail.joined())")
        let logos = state.template.map { [$0] + state.extras } ?? []
        if logos.isEmpty {
            out.append("template: none")
        } else {
            let phase = state.confirming
                ? "confirming \(state.confirmPresent)/\(state.confirmChecks) of \(LogoTuning.confirmChecks)"
                : "confirmed"
            for (index, logo) in logos.enumerated() {
                let size = "\(logo.mask.count) px (white \(logo.white.count))"
                out.append("template \(index + 1)/\(logos.count): \(LogoGeometry.englishName(logo.corner)) \(size) | \(phase)")
            }
            let match = String(format: "%.2f", Double(state.lastFraction))
            let white = String(format: "%.2f", Double(state.lastWhiteFraction))
            out.append("last match edge \(match) white \(white) | last logo matched \(state.lastMatched)")
        }
        out.append("rejected boxes: \(state.rejected.count)")
        let maxMask = Int(LogoTuning.maxMaskFraction * Double(LogoGeometry.cornerCount))
        out.append("thresholds: grid \(LogoGeometry.width)x\(LogoGeometry.height), corner \(LogoGeometry.cornerWidth)x\(LogoGeometry.cornerHeight);"
                   + " edge >= max(\(LogoTuning.edgeFloor), \(LogoTuning.edgeRelative) x p90)")
        out.append("persistent: edge in >= \(Int(LogoTuning.persistFraction * 100)) % of frames, orientation >= \(Int(LogoTuning.orientFraction * 100)) % of those;"
                   + " mask \(LogoTuning.minMaskPixels)...\(maxMask) px")
        let edgeShare = Int(LogoTuning.presentFraction * 100)
        let whiteShare = Int(LogoTuning.whitePresentFraction * 100)
        out.append("present: >= \(edgeShare) % of edge px or >= \(whiteShare) % of white px")
        let side = 2 * LogoTuning.whiteRadius + 1
        let lift = Int(LogoTuning.whiteMinLift)
        out.append("white-over: lift over \(side)x\(side) mean >= max(\(lift), \(LogoTuning.whiteStdShare) x std), saturation <= \(LogoTuning.whiteMaxSaturation)")
        out.append("legend: ' .:-=+*#%@' = 0..100 % persistence, O = mask")
        for c in 0..<4 {
            var maskSet = Set(eval.masks[c])
            var label = "persistent px \(eval.masks[c].count)"
            let here = logos.filter { $0.corner == c }
            if !here.isEmpty {
                maskSet = Set(here.flatMap(\.mask))
                label = "template px " + here.map { String($0.mask.count) }.joined(separator: " + ")
            }
            out.append("")
            out.append("[\(LogoGeometry.englishName(c))] \(label)")
            out.append(contentsOf: learner.heatmapRows(corner: c, mask: maskSet))
            out.append("[\(LogoGeometry.englishName(c))] white-over")
            out.append(contentsOf: learner.heatmapRows(corner: c, mask: maskSet, white: true))
        }
        return out.joined(separator: "\n")
    }

    // MARK: Storage (Caches/logo-templates-v3.json: channel id -> logos)

    private static func cacheFile(_ name: String) -> URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent(name)
    }

    private static var fileURL: URL? { cacheFile("logo-templates-v3.json") }

    private static func loadTemplates() -> [String: [LogoTemplate]] {
        guard let url = fileURL else { return [:] }
        var stored: [String: [LogoTemplate]] = [:]
        if FileManager.default.fileExists(atPath: url.path) {
            if let data = try? Data(contentsOf: url),
               let decoded = try? JSONDecoder().decode([String: [LogoTemplate]].self, from: data) {
                stored = decoded
            }
        } else if let old = cacheFile("logo-templates.json"), let data = try? Data(contentsOf: old),
                  let decoded = try? JSONDecoder().decode([String: LogoTemplate].self, from: data) {
            // One logo per channel before.
            stored = decoded.mapValues { [$0] }
        }
        return stored.compactMapValues { logos in
            let valid = logos.filter { $0.version == 2 && $0.orient.count == $0.mask.count }
            return valid.isEmpty ? nil : valid.prefix(LogoTuning.maxLogos).map(\.withoutBandBorder)
        }
    }

    private static func saveTemplates(_ templates: [String: [LogoTemplate]]) {
        guard let url = fileURL, let data = try? JSONEncoder().encode(templates) else { return }
        try? data.write(to: url, options: .atomic)
    }
}
