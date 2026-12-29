import Foundation

// Decides from several clues whether an ad is on, one check per second (see AdDetection.swift).
// No clue decides alone: each one moves a score, and the sound changes only once the score is clear.

/// What one picture says when the logo is not seen in it.
struct LogoGoneClues: Sendable {
    /// The place of the logo has the logo's own brightness: it may be there, blended into the background.
    var sameTone = false
    /// A white logo over a very bright background.
    var brightBehind = false
    /// The shape of the logo is there, too faint to count as seen.
    var faint = false
    /// The logo shows in the average of the last pictures: it stays still while the scene moves.
    var stacked = false
    /// The scene changed at once (or went black) since the logo was last seen. Ads start that way; a logo that
    /// goes away while the scene goes on is probably blending in.
    var sceneChanged = false

    var cannotTell: Bool { sameTone || brightBehind || faint || stacked }

    /// One letter for the notes of the report.
    var letter: String {
        if stacked { return "S" }
        if faint { return "F" }
        if sameTone { return "T" }
        if brightBehind { return "W" }
        return sceneChanged ? "A" : "a"
    }
}

struct AdScore: Sendable {
    enum Decision { case none, lower, raise }

    /// Checks needed for a clear case.
    static let target = 4.0
    /// Weight of "gone" while the scene has not changed, or soon after an ad break: 12 checks instead of 4.
    static let weakWeight = 0.34
    /// Soon after a break: this long after it, once the logo was seen for a while (not between two ads).
    static let quietTime: TimeInterval = 180
    static let quietSeen = 20
    /// Shorter than this, it was not an ad break.
    static let shortestBreak: TimeInterval = 45
    /// After this long, an ad break is probably over: "cannot tell" starts to count for the show.
    static let usualBreak: TimeInterval = 120
    /// Gone for longer than any ad break: another logo, or none, during this show.
    static let longestBreak: TimeInterval = 360

    /// How sure it is that an ad is on, and (sound lowered) that the show is back.
    private(set) var ad = 0.0
    private(set) var show = 0.0

    mutating func reset() {
        ad = 0
        show = 0
    }

    /// The logo was not seen in this check. `loweredFor`: time since the sound went down (nil = normal sound).
    mutating func logoGone(_ clues: LogoGoneClues, loweredFor: TimeInterval?, soonAfterBreak: Bool) -> Decision {
        if let loweredFor {
            if clues.stacked {
                show += 1
            } else if clues.faint {
                show += 0.7
            } else if clues.cannotTell {
                if loweredFor >= Self.usualBreak { show += 0.5 }
            } else {
                show = max(0, show - 1)
            }
            guard show >= Self.target - 0.001 else { return .none }
            reset()
            return .raise
        }
        if clues.stacked {
            ad = max(0, ad - 1.5)
        } else if clues.faint {
            ad = max(0, ad - 0.7)
        } else if clues.cannotTell {
            ad = max(0, ad - 0.25)
        } else {
            ad += clues.sceneChanged && !soonAfterBreak ? 1 : Self.weakWeight
        }
        guard ad >= Self.target - 0.001 else { return .none }
        reset()
        return .lower
    }
}
