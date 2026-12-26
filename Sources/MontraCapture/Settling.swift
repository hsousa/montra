import Foundation
import MontraCore

/// Time, so tests don't wait.
struct Clock: Sendable {
    var now: @Sendable () -> TimeInterval
    var sleep: @Sendable (TimeInterval) -> Void
    static let real = Clock(now: { ProcessInfo.processInfo.systemUptime }, sleep: { Thread.sleep(forTimeInterval: $0) })
}

/// When a screen is ready: identical for `stableFor` seconds, or after a fixed `delay` if it never stops moving.
struct Settling: Equatable {
    var after = 1.0
    /// Two seconds also outlasts the home indicator, which shows after a launch and then fades.
    var stableFor = 2.0
    var timeout = 20.0
    var delay: Double?
    /// The same for a screen opened in a running app, which has no launch screen or home indicator to wait for.
    /// So the config's `after` for all screens, which is as long as a launch takes, doesn't count; the screen's own does.
    var opened: (after: Double, stableFor: Double) { (ownAfter ?? 0, askedStableFor ?? 1) }
    private var ownAfter, askedStableFor: Double?

    init(_ common: Config.Settle?, _ screen: Config.Settle?) {
        (ownAfter, askedStableFor) = (screen?.after, screen?.stableFor ?? common?.stableFor)
        after = screen?.after ?? common?.after ?? after
        stableFor = askedStableFor ?? stableFor
        timeout = screen?.timeout ?? common?.timeout ?? timeout
        delay = screen?.delay ?? common?.delay
    }

    /// - before: what the app showed before it was asked for this screen. A slow app still shows it.
    func wait(for screen: String, clock: Clock, before: Pixels? = nil, shoot: () throws -> Data) throws -> (png: Data, pixels: Pixels) {
        clock.sleep(delay ?? after)
        let deadline = clock.now() + timeout
        /// One without the Dynamic Island and the home indicator. Those with either say nothing about whether the screen moves.
        func take() throws -> (Data, Pixels) {
            while true {
                let png = try shoot(), pixels = try Pixels(png: png)
                if !pixels.hasIsland, !pixels.hasIndicator { return (png, pixels) }
                if clock.now() > deadline {
                    if !pixels.hasIsland {
                        throw MontraError(.runFailed, "the home indicator stayed in the picture for \(Int(timeout)) s", field: "screens.\(screen)",
                                          fix: "Restart the simulator, and capture it again without booting others meanwhile.")
                    }
                    throw MontraError(.runFailed, "the Dynamic Island stayed in the picture for \(Int(timeout)) s", field: "screens.\(screen)",
                                      fix: "Close whatever else shows or photographs this simulator, and capture it again; raise settle.timeout if the Mac is busy.")
                }
                clock.sleep(0.25)
            }
        }
        if delay != nil { return try take() }
        var (png, pixels) = try take()
        var since = clock.now()
        while true {
            if clock.now() > deadline {
                if pixels.isBlank {
                    throw MontraError(.runFailed, "still a blank screen after \(Int(after + timeout)) s", field: "screens.\(screen)",
                                      fix: "Check that the app opens this screen; raise settle.timeout if the Mac is busy.")
                }
                if let before, pixels.looksLike(before) {
                    throw MontraError(.runFailed, "the app still showed the screen before this one after \(Int(after + timeout)) s", field: "screens.\(screen)",
                                      fix: "Check that the screen's url opens it in the running app, and that the app follows dark mode while it runs.")
                }
                throw MontraError(.runFailed, "the screen never stopped moving in \(Int(timeout)) s", field: "screens.\(screen)",
                                  fix: "Add launch arguments that hold it still, or set its settle.delay.")
            }
            clock.sleep(0.25)
            let (next, nextPixels) = try take(), time = clock.now()
            if nextPixels != pixels { (png, pixels, since) = (next, nextPixels, time) }
            else if time - since >= stableFor, !pixels.isBlank, before.map({ !pixels.looksLike($0) }) ?? true { return (png, pixels) }
        }
    }
}
