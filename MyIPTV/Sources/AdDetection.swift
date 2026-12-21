import SwiftUI
import UIKit
import CoreGraphics

// Lowers the volume of a live channel while its logo is hidden (most channels hide their
// logo during ads). Once a second a small snapshot of the picture is compared with the
// channel's learned logo. The logo is learned in about a minute of normal viewing.

// MARK: - Settings

enum AdSettings {
    static let enabledKey = "ads.autoLower"
    static let percentKey = "ads.lowerPercent"
    static let disabledKey = "ads.disabledChannels"
    static let percentChoices = [10, 20, 30, 40, 50, 60, 70, 80, 90, 100]
    static var enabled: Bool { UserDefaults.standard.bool(forKey: enabledKey) }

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

struct LogoTemplate: Codable, Sendable {
    var version = 1
    var corner: Int
    /// Indices inside the corner region (y * cornerWidth + x).
    var mask: [Int]
    /// Reference edge strength for each mask pixel.
    var ref: [Float]
    /// True once the candidate has been seen in most checks of the confirmation phase.
    /// Templates saved by earlier versions have no such field and decode as false.
    var confirmed = false

    init(corner: Int, mask: [Int], ref: [Float], confirmed: Bool = false) {
        self.corner = corner
        self.mask = mask
        self.ref = ref
        self.confirmed = confirmed
    }

    private enum CodingKeys: String, CodingKey { case version, corner, mask, ref, confirmed }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try c.decodeIfPresent(Int.self, forKey: .version) ?? 1
        corner = try c.decode(Int.self, forKey: .corner)
        mask = try c.decode([Int].self, forKey: .mask)
        ref = try c.decode([Float].self, forKey: .ref)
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

private enum LogoGeometry {
    static let width = 256
    static let height = 144
    static let cornerWidth = 56    // about 22 %
    static let cornerHeight = 32   // about 22 %
    static let cornerCount = cornerWidth * cornerHeight

    static func origin(_ corner: Int) -> (x: Int, y: Int) {
        switch corner {
        case 0: return (0, 0)
        case 1: return (width - cornerWidth, 0)
        case 2: return (0, height - cornerHeight)
        default: return (width - cornerWidth, height - cornerHeight)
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
private enum LogoTuning {
    static let learnSamples = 60
    static let minMaskPixels = 40
    static let maxMaskFraction = 0.4
    static let minEdgeMean: Float = 40
    static let maxLumaStd: Float = 18
    static let maxEdgeVariation: Float = 0.35
    static let presentFraction: Float = 0.5
    static let presentCorrelation: Float = 0.30
    static let darkFrameMean: Float = 12
    static let flatFrameStd: Float = 5
    /// Confirmation: valid checks to observe, and the share of them the candidate must be present in.
    static let confirmChecks = 300
    static let confirmMinFraction = 0.8
    static var confirmMaxAbsent: Int {
        confirmChecks - Int((Double(confirmChecks) * confirmMinFraction).rounded(.up))
    }
    static let maxRejected = 12
    static let rejectMargin = 2
    /// Slow sanity check while active.
    static let slowWindow: TimeInterval = 1800
    static let slowMinSpan: TimeInterval = 1500
    static let slowMaxAbsentFraction = 0.6
}

private enum LogoMath {
    /// PNG bytes -> 256x144 grayscale luminance (0...255).
    static func decode(_ data: Data) -> [Float]? {
        guard let image = UIImage(data: data)?.cgImage else { return nil }
        let w = LogoGeometry.width
        let h = LogoGeometry.height
        var bytes = [UInt8](repeating: 0, count: w * h)
        let drawn = bytes.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: w, height: h,
                                          bitsPerComponent: 8, bytesPerRow: w,
                                          space: CGColorSpaceCreateDeviceGray(),
                                          bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            context.interpolationQuality = .medium
            context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard drawn else { return nil }
        return bytes.map { Float($0) }
    }

    /// Simple gradient magnitude |dx| + |dy| (central differences); borders are 0.
    static func edges(_ luma: [Float]) -> [Float] {
        let w = LogoGeometry.width
        let h = LogoGeometry.height
        var out = [Float](repeating: 0, count: w * h)
        for y in 1..<(h - 1) {
            for x in 1..<(w - 1) {
                let i = y * w + x
                out[i] = abs(luma[i + 1] - luma[i - 1]) + abs(luma[i + w] - luma[i - w])
            }
        }
        return out
    }

    static func corner(_ grid: [Float], _ corner: Int) -> [Float] {
        let o = LogoGeometry.origin(corner)
        var out = [Float](repeating: 0, count: LogoGeometry.cornerCount)
        for y in 0..<LogoGeometry.cornerHeight {
            let src = (o.y + y) * LogoGeometry.width + o.x
            let dst = y * LogoGeometry.cornerWidth
            for x in 0..<LogoGeometry.cornerWidth { out[dst + x] = grid[src + x] }
        }
        return out
    }

    static func frameStats(_ luma: [Float]) -> (mean: Float, std: Float) {
        var sum: Float = 0
        for v in luma { sum += v }
        let mean = sum / Float(luma.count)
        var sq: Float = 0
        for v in luma { sq += (v - mean) * (v - mean) }
        return (mean, (sq / Float(luma.count)).squareRoot())
    }

    /// Correlation of the current corner edges with the template, and the share of
    /// mask pixels that still show at least half of the reference edge.
    static func score(_ template: LogoTemplate, edges: [Float]) -> (correlation: Float, fraction: Float) {
        let corner = Self.corner(edges, template.corner)
        var map = [Float](repeating: 0, count: LogoGeometry.cornerCount)
        var hits = 0
        for (k, index) in template.mask.enumerated() where index < map.count {
            map[index] = template.ref[k]
            if corner[index] >= 0.5 * template.ref[k] { hits += 1 }
        }
        let n = Float(map.count)
        var meanA: Float = 0
        var meanB: Float = 0
        for i in 0..<map.count { meanA += corner[i]; meanB += map[i] }
        meanA /= n
        meanB /= n
        var cov: Float = 0
        var varA: Float = 0
        var varB: Float = 0
        for i in 0..<map.count {
            let a = corner[i] - meanA
            let b = map[i] - meanB
            cov += a * b
            varA += a * a
            varB += b * b
        }
        let denominator = (varA * varB).squareRoot()
        let correlation = denominator > 0 ? cov / denominator : 0
        let fraction = template.mask.isEmpty ? 0 : Float(hits) / Float(template.mask.count)
        return (correlation, fraction)
    }
}

/// Running statistics per corner pixel while learning a channel's logo.
private struct LogoLearner: Sendable {
    var count = 0
    var lumaMean = [Float](repeating: 0, count: 4 * LogoGeometry.cornerCount)
    var lumaM2 = [Float](repeating: 0, count: 4 * LogoGeometry.cornerCount)
    var edgeMean = [Float](repeating: 0, count: 4 * LogoGeometry.cornerCount)
    var edgeM2 = [Float](repeating: 0, count: 4 * LogoGeometry.cornerCount)

    mutating func reset() { self = LogoLearner() }

    mutating func add(luma: [Float], edges: [Float]) {
        count += 1
        let n = Float(count)
        for c in 0..<4 {
            let o = LogoGeometry.origin(c)
            for y in 0..<LogoGeometry.cornerHeight {
                for x in 0..<LogoGeometry.cornerWidth {
                    let g = (o.y + y) * LogoGeometry.width + o.x + x
                    let i = c * LogoGeometry.cornerCount + y * LogoGeometry.cornerWidth + x
                    let l = luma[g]
                    let dl = l - lumaMean[i]
                    lumaMean[i] += dl / n
                    lumaM2[i] += dl * (l - lumaMean[i])
                    let e = edges[g]
                    let de = e - edgeMean[i]
                    edgeMean[i] += de / n
                    edgeM2[i] += de * (e - edgeMean[i])
                }
            }
        }
    }
    /// The best stable-edge template: per corner a mask without the rejected areas and without
    /// isolated pixels, preferring compact, solid blobs close to the screen edge (tie-break: edge strength).
    func candidate(excluding rejected: [RejectedLogo]) -> LogoTemplate? {
        guard count >= 2 else { return nil }
        let n = Float(count)
        let w = LogoGeometry.cornerWidth
        let h = LogoGeometry.cornerHeight
        var best: LogoTemplate?
        var bestScore: Float = -1
        for c in 0..<4 {
            let boxes = rejected.filter { $0.corner == c }
            var flags = [Bool](repeating: false, count: LogoGeometry.cornerCount)
            for p in 0..<LogoGeometry.cornerCount {
                let x = p % w
                let y = p / w
                if boxes.contains(where: { $0.contains(x: x, y: y, margin: LogoTuning.rejectMargin) }) { continue }
                let i = c * LogoGeometry.cornerCount + p
                let mean = edgeMean[i]
                guard mean >= LogoTuning.minEdgeMean else { continue }
                let lumaStd = (lumaM2[i] / n).squareRoot()
                let edgeStd = (edgeM2[i] / n).squareRoot()
                if lumaStd <= LogoTuning.maxLumaStd || edgeStd / mean <= LogoTuning.maxEdgeVariation {
                    flags[p] = true
                }
            }
            var mask: [Int] = []
            var ref: [Float] = []
            for p in 0..<LogoGeometry.cornerCount where flags[p] {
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
                if neighbours >= 2 {
                    mask.append(p)
                    ref.append(edgeMean[c * LogoGeometry.cornerCount + p])
                }
            }
            guard mask.count >= LogoTuning.minMaskPixels,
                  Double(mask.count) <= LogoTuning.maxMaskFraction * Double(LogoGeometry.cornerCount),
                  let box = LogoGeometry.bounds(mask) else { continue }
            let area = Float((box.maxX - box.minX + 1) * (box.maxY - box.minY + 1))
            let fill = Float(mask.count) / area
            let dx = (c == 0 || c == 2) ? box.minX : (w - 1 - box.maxX)
            let dy = (c == 0 || c == 1) ? box.minY : (h - 1 - box.maxY)
            let proximity = max(0, 1 - (Float(dx) / Float(w) + Float(dy) / Float(h)) / 2)
            var refSum: Float = 0
            for r in ref { refSum += r }
            let strength = min(refSum / Float(ref.count) / 200, 1)
            let score = 0.5 * fill + 0.3 * proximity + 0.2 * strength
            if score > bestScore {
                bestScore = score
                best = LogoTemplate(corner: c, mask: mask, ref: ref)
            }
        }
        return best
    }
}

private struct AnalyzerState: Sendable {
    var learner = LogoLearner()
    var template: LogoTemplate?
    /// True while `template` is only a candidate that has to prove itself.
    var confirming = false
    var confirmChecks = 0
    var confirmPresent = 0
    var rejected: [RejectedLogo] = []
}

private enum Verdict: Sendable {
    case unknown
    case learning
    case learned(LogoTemplate)
    case confirming
    case confirmed(LogoTemplate)
    case rejected
    case noLogoYet
    case present
    case absent
}

private func analyze(_ data: Data, state: AnalyzerState) -> (AnalyzerState, Verdict) {
    var state = state
    guard let luma = LogoMath.decode(data) else { return (state, .unknown) }
    let stats = LogoMath.frameStats(luma)
    // Black or flat frames (transitions, fades): say nothing.
    if stats.mean < LogoTuning.darkFrameMean || stats.std < LogoTuning.flatFrameStd { return (state, .unknown) }
    let edges = LogoMath.edges(luma)

    if let template = state.template {
        let s = LogoMath.score(template, edges: edges)
        let present = s.fraction >= LogoTuning.presentFraction && s.correlation >= LogoTuning.presentCorrelation
        if state.confirming {
            state.confirmChecks += 1
            if present { state.confirmPresent += 1 }
            let absent = state.confirmChecks - state.confirmPresent
            if absent > LogoTuning.confirmMaxAbsent {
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
                return (state, .rejected)
            }
            if state.confirmChecks >= LogoTuning.confirmChecks {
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
        return (state, present ? .present : .absent)
    }

    state.learner.add(luma: luma, edges: edges)
    if state.learner.count >= LogoTuning.learnSamples {
        if let found = state.learner.candidate(excluding: state.rejected) {
            state.learner.reset()
            state.template = found
            state.confirming = true
            state.confirmChecks = 0
            state.confirmPresent = 0
            return (state, .learned(found))
        }
        // Nothing stable enough: start another window.
        state.learner.reset()
        return (state, .noLogoYet)
    }
    return (state, .learning)
}
// MARK: - Detector

@MainActor
@Observable
final class LogoAdDetector {
    enum Status { case off, learning, confirming, active, noLogo, disabled }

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
    @ObservationIgnored private var failStreak = 0
    @ObservationIgnored private var loggedCaptureResult = false

    /// One line for the banner, e.g. "Ads: Learning logo… · pictures 42 ✓ 0 ✗".
    var diagnosticsLine: String {
        var parts = [tr("Ads", "Pubs") + " : " + statusLabel,
                     tr("pictures", "images") + " \(shotsOK) ✓ \(shotsFailed) ✗"]
        if framesUnknown > 0 { parts.append(tr("dark/unreadable", "sombres/illisibles") + " \(framesUnknown)") }
        if checksPresent + checksAbsent > 0 {
            parts.append(tr("logo", "logo") + " \(checksPresent) ✓ \(checksAbsent) ✗")
        }
        return parts.joined(separator: " · ")
    }
    private(set) var loweredPercent = 0

    @ObservationIgnored private var controller: VLCController?
    @ObservationIgnored private var channelID = 0
    @ObservationIgnored private var channelName = ""
    @ObservationIgnored private var log: (String) -> Void = { _ in }
    @ObservationIgnored private var state = AnalyzerState()
    @ObservationIgnored private var templates: [String: LogoTemplate]?
    /// Rejected candidates per channel, kept for the session only.
    @ObservationIgnored private var rejectedByChannel: [Int: [RejectedLogo]] = [:]
    /// Recent checks while active (time, logo present), for the 30-minute sanity check.
    @ObservationIgnored private var recent: [(time: Date, present: Bool)] = []
    @ObservationIgnored private var presentStreak = 0
    @ObservationIgnored private var absentStreak = 0
    @ObservationIgnored private var absentSince: Date?
    @ObservationIgnored private var warmup = 0
    @ObservationIgnored private var wasPlaying = false
    @ObservationIgnored private var rampTask: Task<Void, Never>?
    /// Bumped by every run, so a cancelled older run cannot clean up after a newer one.
    @ObservationIgnored private var runToken = 0

    var statusLabel: String {
        switch status {
        case .off: return tr("Off", "Désactivé")
        case .learning: return tr("Learning logo…", "Apprentissage du logo…")
        case .confirming: return tr("Confirming logo…", "Confirmation du logo…")
        case .active: return tr("Active", "Actif")
        case .noLogo: return tr("No logo found", "Aucun logo trouvé")
        case .disabled: return tr("Off for this channel", "Désactivé pour cette chaîne")
        }
    }

    var channelDisabled: Bool { AdSettings.isDisabled(channel: channelID) }

    // MARK: Menu actions

    /// 0 = off for this channel, 1 = on, 2 = forget the learned logo and learn again.
    func applyMenuChoice(_ value: Int) {
        switch value {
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

    /// Status to show when nothing special happened: by what the analyzer currently holds.
    private var restingStatus: Status {
        guard state.template != nil else { return .learning }
        return state.confirming ? .confirming : .active
    }

    // MARK: Lifecycle

    /// Runs until the surrounding task is cancelled (channel change, player closed); always restores the volume.
    func run(controller: VLCController, channelID: Int, channelName: String, log: @escaping (String) -> Void) async {
        restoreNow()
        runToken += 1
        let token = runToken
        self.controller = controller
        self.channelID = channelID
        self.channelName = channelName
        self.log = log
        state = AnalyzerState()
        presentStreak = 0
        absentStreak = 0
        absentSince = nil
        warmup = 3
        wasPlaying = false
        isLowered = false
        status = .off
        shotsOK = 0
        shotsFailed = 0
        framesUnknown = 0
        checksPresent = 0
        checksAbsent = 0
        failStreak = 0
        loggedCaptureResult = false
        if templates == nil { templates = Self.loadTemplates() }
        recent = []
        state.rejected = rejectedByChannel[channelID] ?? []
        if let saved = templates?[String(channelID)] {
            state.template = saved
            // Templates from earlier versions are unconfirmed: prove them first.
            state.confirming = !saved.confirmed
        }

        while !Task.isCancelled && token == runToken {
            let started = Date()
            await tick()
            if Task.isCancelled || token != runToken { break }
            let wait = max(0.1, 1.0 - Date().timeIntervalSince(started))
            try? await Task.sleep(for: .seconds(wait))
        }
        if token == runToken { stop() }
    }

    /// Restores the normal volume and forgets the controller.
    func stop() {
        restoreNow()
        controller?.volumeScale = 1.0
        controller = nil
        status = .off
    }

    // MARK: One check

    private func tick() async {
        guard let controller else { return }
        let token = runToken
        if !AdSettings.enabled {
            if isLowered || status != .off { restoreNow() }
            status = .off
            return
        }
        if AdSettings.isDisabled(channel: channelID) {
            if isLowered { restoreNow() }
            status = .disabled
            return
        }
        if status == .off || status == .disabled { status = restingStatus }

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
        let (newState, verdict) = await Task.detached(priority: .utility) {
            analyze(data, state: snapshotState)
        }.value
        if Task.isCancelled { return }
        // The channel may have been switched while analysing.
        guard token == runToken, self.controller === controller else { return }
        state = newState
        rejectedByChannel[channelID] = newState.rejected

        switch verdict {
        case .present: checksPresent += 1
        case .absent: checksAbsent += 1
        case .unknown: framesUnknown += 1
        default: break
        }

        switch verdict {
        case .unknown:
            break
        case .learning:
            if status != .noLogo { status = .learning }
        case .noLogoYet:
            status = .noLogo
        case .learned(let template):
            // Candidate only: no volume change and nothing saved until it is confirmed.
            status = .confirming
            log("Logo candidate for \(channelName) (corner \(template.corner), \(template.mask.count) px), confirming")
        case .confirming:
            status = .confirming
        case .confirmed(let template):
            templates?[String(channelID)] = template
            Self.saveTemplates(templates ?? [:])
            status = .active
            recent = []
            log("Logo confirmed for \(channelName) (corner \(template.corner), \(template.mask.count) px)")
        case .rejected:
            templates?[String(channelID)] = nil
            Self.saveTemplates(templates ?? [:])
            status = .learning
            log("Logo candidate rejected (temporary overlay) for \(channelName)")
        case .present:
            status = .active
            noteCheck(present: true)
            presentStreak += 1
            absentStreak = 0
            absentSince = nil
            if presentStreak >= 2 && isLowered { raise() }
        case .absent:
            status = .active
            absentStreak += 1
            presentStreak = 0
            noteCheck(present: false)
            let since = absentSince ?? Date()
            absentSince = since
            if slowCheckFailed() {
                if isLowered { raise() }
                discardTemplate(reason: "logo absent for most of the last 30 minutes")
            } else if Date().timeIntervalSince(since) > 600 {
                // Logo gone for over 10 minutes: the learned logo is probably out of date.
                if isLowered { raise() }
                discardTemplate(reason: "logo absent for more than 10 minutes")
            } else if absentStreak >= 4 && !isLowered {
                lower()
            }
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

    private func lower() {
        loweredPercent = AdSettings.percent
        withAnimation(.easeInOut(duration: 0.3)) { isLowered = true }
        ramp(to: 1.0 - Double(loweredPercent) / 100.0)
        log("Ad detected on \(channelName): volume -\(loweredPercent) %")
    }

    private func raise() {
        withAnimation(.easeInOut(duration: 0.3)) { isLowered = false }
        ramp(to: 1.0)
        log("Ad over on \(channelName): volume restored")
    }

    /// Immediate restore (stop, setting off, channel disabled).
    private func restoreNow() {
        rampTask?.cancel()
        rampTask = nil
        controller?.volumeScale = 1.0
        if isLowered { withAnimation(.easeInOut(duration: 0.3)) { isLowered = false } }
        presentStreak = 0
        absentStreak = 0
        absentSince = nil
    }

    /// Smooth change over about half a second.
    private func ramp(to target: Double) {
        rampTask?.cancel()
        guard let controller else { return }
        let start = controller.volumeScale
        rampTask = Task { [weak controller] in
            let steps = 5
            for step in 1...steps {
                try? await Task.sleep(for: .milliseconds(100))
                if Task.isCancelled { return }
                controller?.volumeScale = start + (target - start) * Double(step) / Double(steps)
            }
        }
    }

    private func discardTemplate(reason: String) {
        templates?[String(channelID)] = nil
        Self.saveTemplates(templates ?? [:])
        if reason == "re-learning requested" { rejectedByChannel[channelID] = nil }
        state = AnalyzerState()
        state.rejected = rejectedByChannel[channelID] ?? []
        recent = []
        presentStreak = 0
        absentStreak = 0
        absentSince = nil
        status = .learning
        log("Logo template dropped for \(channelName): \(reason)")
    }

    // MARK: Storage (Caches/logo-templates.json)

    private static var fileURL: URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("logo-templates.json")
    }

    private static func loadTemplates() -> [String: LogoTemplate] {
        guard let url = fileURL, let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode([String: LogoTemplate].self, from: data) else { return [:] }
        return decoded.filter { $0.value.version == 1 }
    }

    private static func saveTemplates(_ templates: [String: LogoTemplate]) {
        guard let url = fileURL, let data = try? JSONEncoder().encode(templates) else { return }
        try? data.write(to: url, options: .atomic)
    }
}
