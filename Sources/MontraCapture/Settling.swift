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

    init(_ common: Config.Settle?, _ screen: Config.Settle?) {
        after = screen?.after ?? common?.after ?? after
        stableFor = screen?.stableFor ?? common?.stableFor ?? stableFor
        timeout = screen?.timeout ?? common?.timeout ?? timeout
        delay = screen?.delay ?? common?.delay
    }

    func wait(for screen: String, clock: Clock, shoot: () throws -> Data) throws -> (png: Data, pixels: Pixels) {
        clock.sleep(delay ?? after)
        let deadline = clock.now() + timeout
        /// One without the Dynamic Island. Those with it say nothing about whether the screen moves.
        func take() throws -> (Data, Pixels) {
            while true {
                let png = try shoot(), pixels = try Pixels(png: png)
                if !pixels.hasIsland { return (png, pixels) }
                if clock.now() > deadline {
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
                throw MontraError(.runFailed, "the screen never stopped moving in \(Int(timeout)) s", field: "screens.\(screen)",
                                  fix: "Add launch arguments that hold it still, or set its settle.delay.")
            }
            clock.sleep(0.25)
            let (next, nextPixels) = try take(), time = clock.now()
            if nextPixels != pixels { (png, pixels, since) = (next, nextPixels, time) }
            else if time - since >= stableFor, !pixels.isBlank { return (png, pixels) }
        }
    }
}
