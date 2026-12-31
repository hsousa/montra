import Foundation

/// What happened while the screen was recorded, in seconds from the video's first frame.
struct Take: Equatable {
    /// One step of `record`.
    struct Step: Equatable {
        var from, to: Double
        /// What the config asks to stay for.
        var wait: Double?
    }
    /// When the picture changed enough to see.
    var changes: [Double]
    /// When the app was touched, and could be heard.
    var touches: [ClosedRange<Double>] = []
    var sounds: [ClosedRange<Double>] = []
    var steps: [Step]
    /// Of the video.
    var end: Double
}

/// The parts of a recording that are kept. Between steps, montra's UI test looks for the next element: a wait nobody wants to
/// watch. Only where nothing moves and nothing is heard, or the cut would show, or be heard, as a jump.
struct Cut: Equatable {
    /// How long a still moment without a `wait` lasts, and what comes before the first step and after the last.
    static let pause = 0.5
    var kept: [ClosedRange<Double>]
    var duration: Double { kept.reduce(0) { $0 + $1.upperBound - $1.lowerBound } }

    init(kept: [ClosedRange<Double>]) { self.kept = kept }

    init(_ take: Take) {
        guard let first = take.steps.first, let last = take.steps.last else { self.init(kept: [0...max(take.end, 0)]); return }
        let busy = (take.changes.map { $0...$0 } + take.touches + take.sounds).filter { $0.lowerBound <= take.end }.sorted { $0.lowerBound < $1.lowerBound }
        // A tap lands up to two seconds after it is asked for.
        let landed = take.touches.first { first.from - 0.1...first.to + 0.5 ~= $0.lowerBound }?.lowerBound
        let start = min(max(0, first.wait == nil ? (landed ?? first.from) - Self.pause : first.from), take.end)
        // The last thing that happened, unless it goes on: then the last step says when it ends.
        let rest = busy.map(\.upperBound).max() ?? 0
        let settled = take.end - rest > Self.pause
        let end = max(start, min(take.end, settled ? max(rest, start) + (last.wait ?? Self.pause) : last.to + (last.wait == nil ? Self.pause : 0)))

        var kept: [ClosedRange<Double>] = [], from = start, reached = start
        for item in busy.filter({ $0.upperBound > start && $0.lowerBound < end }) + [end...end] {
            let gap = item.lowerBound - reached
            let asked = take.steps.reduce(0) { sum, step in
                sum + (step.wait != nil && min(step.to, item.lowerBound) - max(step.from, reached) > 0.05 ? step.wait! : 0)
            }
            let stays = max(Self.pause, asked)
            // A tenth more isn't worth a cut.
            if gap > stays + 0.1 {
                kept.append(from...reached + stays / 2)
                from = item.lowerBound - stays / 2
            }
            reached = max(reached, min(item.upperBound, end))
        }
        self.init(kept: kept + [from...end])
    }

    /// The moment of the video that is shown at a moment of what is kept.
    func source(_ time: Double) -> Double {
        var left = time
        for part in kept {
            let length = part.upperBound - part.lowerBound
            if left < length { return part.lowerBound + left }
            left -= length
        }
        return kept.last?.upperBound ?? time
    }

    /// Where a moment of the video ends up; one that was cut, at the cut.
    func place(_ time: Double) -> Double {
        kept.reduce(0) { $0 + min(max(time - $1.lowerBound, 0), $1.upperBound - $1.lowerBound) }
    }
}
