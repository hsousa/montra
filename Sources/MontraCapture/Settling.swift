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
        if let delay {
            clock.sleep(delay)
            let png = try shoot()
            return (png, try Pixels(png: png))
        }
        clock.sleep(after)
        let deadline = clock.now() + timeout
        var since = clock.now()
        var png = try shoot()
        var pixels = try Pixels(png: png)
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
            let time = clock.now()
            let next = try shoot(), nextPixels = try Pixels(png: next)
            if nextPixels != pixels { (png, pixels, since) = (next, nextPixels, time) }
            else if time - since >= stableFor, !pixels.isBlank { return (png, pixels) }
        }
    }
}
