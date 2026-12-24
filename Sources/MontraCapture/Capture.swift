import Foundation
import MontraCore
import MontraSimulator

public struct CaptureResult: Encodable, Sendable {
    public var captured = 0
    /// Taken from the store with `--cached`.
    public var reused = 0
    public var manifest = ""
    public var warnings: [String] = []
    public var problems: [MontraError] = []
}

/// The capture stage: reads the config, writes `.montra/raw` and its manifest.
public struct Capture: Sendable {
    public var project: Project
    public var store: Store
    public var simctl: Simctl
    /// Allows erasing an app that was on the simulator before montra.
    public var replaceApp = false
    /// Simulators running at the same time. Each takes several GB of memory.
    public var parallel = 2
    /// Ends the run early: what was captured is kept, and the simulators are put back.
    public var stop = Stop()
    var clock = Clock.real
    var posePause = 0.5

    public init(project: Project, store: Store, simctl: Simctl = Simctl()) {
        (self.project, self.store, self.simctl) = (project, store, simctl)
    }

    /// - simulators: a simulator (name or udid) to use for a device instead of the config's.
    public func run(_ selection: Selection = Selection(), simulators: [String: String] = [:], build: Bool = true,
                    cached: Bool = false) throws -> CaptureResult {
        let lanes = try Plan.lanes(project.config, selection, simulators: simulators)
        let available = try simctl.devices()
        let found = try lanes.map { lane in
            guard let device = Simctl.find(lane.simulator, in: available) else {
                throw MontraError(.missing, "no simulator called \"\(lane.simulator)\"", field: "devices",
                                  fix: "Create it in Xcode, or pass --simulator <device>=<udid>.")
            }
            return device
        }
        // Two names can lead to the same simulator.
        guard Set(found.map(\.udid)).count == found.count else {
            throw MontraError(.badConfig, "two devices use the same simulator by different names", field: "devices",
                              fix: "Name the simulator the same way in both.")
        }

        if build, let command = project.config.app.build {
            progress("build  \(command.joined(separator: " "))")
            try simctl.runner.stopping(at: stop).check(command, in: project.root, timeout: 7200, fix: "Run app.build by hand in the project folder.")
        }
        guard FileManager.default.fileExists(atPath: project.product.path) else {
            throw MontraError(.missing, "the built app isn't there", file: project.product.path, field: "app.product",
                              fix: "Correct app.product, or add the app.build command that makes it.")
        }
        let fingerprint = try Fingerprint.of(folder: project.product)

        let results = Collected()
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = max(1, parallel)
        for (lane, device) in zip(lanes, found) {
            queue.addOperation {
                LaneRun(capture: self, device: device, fingerprint: fingerprint, cached: cached, results: results).run(lane.shots)
            }
        }
        queue.waitUntilAllOperationsAreFinished()

        // What worked is kept even when something else failed.
        var (result, images) = results.value
        let earlier = RawManifest.load(from: project.raw) ?? RawManifest(images: [])
        // Everything the config describes, not only this run's part.
        let wanted = Set(try Plan.lanes(project.config, Selection(), simulators: [:]).flatMap(\.shots).map(\.path))
        try earlier.merging(images, wanted: wanted, raw: project.raw).save(to: project.raw)
        // Images of a screen, locale or device that left the config. The store still has them.
        for image in earlier.images where !wanted.contains(image.path) {
            try? FileManager.default.removeItem(at: project.raw.appending(path: image.path))
        }
        result.manifest = project.raw.appending(path: "manifest.json").path
        result.problems += Plan.problems(images)
        let total = lanes.map(\.shots.count).reduce(0, +)
        if stop.requested, images.count < total {
            result.problems.append(MontraError(.runFailed, "stopped with \(images.count) of \(total) images",
                                               fix: "Run it again. --cached keeps the images already taken."))
        }
        return result
    }
}

enum StatusBar {
    /// "9:41" as a full date, because an iPad also shows the day: the day the first iPhone was shown. Anything else
    /// passes through. simctl only accepts this exact ISO form, milliseconds and Z included.
    static func time(_ text: String, zone: TimeZone = .current) -> String {
        let parts = text.split(separator: ":").map { Int($0) }
        guard parts.count == 2, let hour = parts[0], let minute = parts[1], (0..<24).contains(hour), (0..<60).contains(minute) else { return text }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let date = calendar.date(from: DateComponents(year: 2007, month: 1, day: 9, hour: hour, minute: minute))!
        return date.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true))
    }
}

/// What the lanes gather.
private final class Collected: @unchecked Sendable {
    private let lock = NSLock()
    private var result = CaptureResult()
    private var images: [RawManifest.Image] = []
    var value: (CaptureResult, [RawManifest.Image]) { lock.withLock { (result, images) } }
    func add(_ image: RawManifest.Image, reused: Bool) {
        lock.withLock { images.append(image); if reused { result.reused += 1 } else { result.captured += 1 } }
    }
    func fail(_ error: MontraError) { lock.withLock { result.problems.append(error) } }
    func warn(_ warning: String) { lock.withLock { if !result.warnings.contains(warning) { result.warnings.append(warning) } } }
}

private struct LaneRun {
    var capture: Capture
    var device: SimulatorDevice
    var fingerprint: String
    var cached: Bool
    var results: Collected

    private var stop: Stop { capture.stop }
    /// Stops when asked to. `cleanup` doesn't, so it can still put things back.
    private var simctl: Simctl { Simctl(runner: capture.simctl.runner.stopping(at: stop)) }
    private var cleanup: Simctl { capture.simctl }
    private var bundle: String { capture.project.config.app.bundleId }
    private var reduceMotion: Bool { capture.project.config.capture?.reduceMotion ?? true }
    private var time: String { StatusBar.time(capture.project.config.statusBar?.time ?? "9:41") }

    /// Everything that decides how a capture looks, except the app's build.
    private struct Recipe: Encodable {
        var bundle, runtime, simulator, screen, locale, appearance, pose, time: String
        var arguments: [String]
        var reduceMotion: Bool
        var orientation: Config.Orientation?
    }

    private func recipe(_ shot: Shot) throws -> String {
        Fingerprint.of(try JSON.encoder().encode(Recipe(
            bundle: bundle, runtime: device.runtime, simulator: capture.project.config.devices[shot.device]!.simulator,
            screen: shot.screen, locale: shot.locale, appearance: shot.appearance.rawValue, pose: shot.pose?.rawValue ?? "",
            time: time, arguments: shot.arguments, reduceMotion: reduceMotion, orientation: shot.orientation)))
    }

    func run(_ shots: [Shot]) {
        do {
            let missing = cached ? try shots.filter { try !reuse($0) } : shots
            guard !missing.isEmpty else { return }
            try capture.store.withLock(device.udid, busy: MontraError(
                .runFailed, "another montra run is using \(device.name)", fix: "Wait for it, or pass --simulator with another one.")) {
                try take(missing)
            }
        } catch { fail(error, nil) }
    }

    private func fail(_ error: any Error, _ shot: Shot?) {
        if stop.requested { return } // Reported once, for the whole run.
        var failure = error as? MontraError ?? MontraError(.runFailed, error.localizedDescription, fix: "Run it again.")
        failure.message = "\(shot?.path ?? device.name): \(failure.message)"
        progress("FAILED \(failure.message)")
        results.fail(failure)
    }

    private func reuse(_ shot: Shot) throws -> Bool {
        guard let entry = capture.store.recall(try recipe(shot), as: RawManifest.Image.self) else { return false }
        var image = entry.details
        (image.device, image.path) = (shot.device, shot.path)
        try capture.store.clone(entry.sha256, to: capture.project.raw.appending(path: shot.path))
        if image.build != fingerprint { results.warn("Some reused captures come from another build of the app; run without --cached to retake them.") }
        results.add(image, reused: true)
        return true
    }

    private func take(_ shots: [Shot]) throws {
        try stop.check()
        defer { if !device.booted { try? cleanup.shutdown(device.udid) } }
        if !device.booted { progress("boot   \(device.name)"); try simctl.boot(device.udid) }
        // Each shot reinstalls the app, which would erase the data of one somebody uses here.
        // One montra left behind is fine: a simulator shut down right after an uninstall can bring the app back.
        if let container = try container(), !capture.replaceApp, container != (try? String(contentsOf: ours, encoding: .utf8)) {
            throw MontraError(.runFailed, "the app is already installed there, and capturing would erase its data",
                              fix: "Pass --simulator with a simulator kept for captures, or --replace-app to erase it.")
        }
        // Leave the simulator as it was found.
        let before = ["appearance", "content_size"].map { ($0, try? simctl.call("ui", device.udid, $0)) }
        let switchesBefore = try switches.map { item in
            let read = ["xcrun", "simctl", "spawn", device.udid, "defaults", "read", item.domain, item.key]
            let result = try simctl.runner.run(read, in: nil, timeout: 60)
            return (item, result.status == 0 ? result.output.contains("1") : nil)
        }
        defer {
            _ = try? cleanup.call("uninstall", device.udid, bundle)
            _ = try? cleanup.call("status_bar", device.udid, "clear")
            for (item, value) in switchesBefore {
                if let value { try? set(item, to: value, cleanup) }
                else { _ = try? cleanup.call("spawn", device.udid, "defaults", "delete", item.domain, item.key) }
            }
            for (setting, value) in before {
                if let value = value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty {
                    _ = try? cleanup.call("ui", device.udid, setting, value)
                }
            }
        }
        try prepare()
        var pose: Config.Pose?, appearance: Config.Appearance?
        // How the simulator is held, once known.
        var turned = false, orientation: Config.Orientation?, turnedPose: Config.Pose?
        let poser = capture.poser(device.udid, simctl)
        // Set before the turn, which can happen even when the shot then fails.
        var turnBack: Shot?
        defer { if let turnBack { try? capture.poser(device.udid, cleanup).turn(nil, pose: turnBack.pose) } }
        func shoot(_ shot: Shot) throws {
            if let wanted = shot.pose, wanted != pose {
                try poser.fold(wanted)
                pose = wanted
            }
            if shot.appearance != appearance {
                try simctl.call("ui", device.udid, "appearance", shot.appearance.rawValue)
                appearance = shot.appearance
            }
            if shot.orientation != nil { turnBack = shot }
            try take(shot, poser, turn: !turned || shot.orientation != orientation || shot.pose != turnedPose)
            (turned, orientation, turnedPose) = (true, shot.orientation, shot.pose)
        }
        for shot in shots {
            try stop.check()
            do {
                do { try shoot(shot) } catch {
                    try stop.check()
                    // A busy Mac can drop a request or a whole simulator: set everything up again, once.
                    progress("retry  \(shot.path): \((error as? MontraError)?.message ?? error.localizedDescription)")
                    try simctl.boot(device.udid)
                    try prepare()
                    (pose, appearance, turned) = (nil, nil, false)
                    try shoot(shot)
                }
            } catch { fail(error, shot) }
        }
    }

    /// The data folder of the installed app, which is new with each install; nil when it isn't installed.
    private func container() throws -> String? {
        let result = try cleanup.runner.run(["xcrun", "simctl", "get_app_container", device.udid, bundle, "data"], in: nil, timeout: 60)
        return result.status == 0 ? result.output : nil
    }

    /// Remembers which install montra made.
    private var ours: URL { capture.store.root.appending(path: "installed/\(device.udid)-\(bundle)") }

    /// System settings a capture needs, put back afterwards. They take effect without a restart.
    private struct Switch { var domain, key: String; var value: Bool }
    private var switches: [Switch] {
        (reduceMotion ? [Switch(domain: "com.apple.Accessibility", key: "ReduceMotionEnabled", value: true)] : [])
            // Full-screen apps: windows add the app's name to the status bar and a resize handle to the corner.
            + (device.isPad ? ["SBChamoisWindowingEnabled", "SBMedusaMultitaskingEnabled"].map {
                Switch(domain: "com.apple.springboard", key: $0, value: false)
            } : [])
    }

    private func set(_ item: Switch, to value: Bool, _ simctl: Simctl) throws {
        try simctl.call("spawn", device.udid, "defaults", "write", item.domain, item.key, "-bool", value ? "YES" : "NO")
    }

    private func prepare() throws {
        for item in switches { try set(item, to: item.value, simctl) }
        // Go home first: launched over another app, ours would show a link back to it in the status bar.
        try simctl.call("launch", device.udid, "com.apple.springboard")
        try simctl.call("status_bar", device.udid, "override", "--time", time, "--dataNetwork", "wifi", "--wifiMode", "active",
                        "--wifiBars", "3", "--cellularMode", "active", "--cellularBars", "4", "--operatorName", "",
                        "--batteryState", "discharging", "--batteryLevel", "100")
        try simctl.call("ui", device.udid, "content_size", "large")
    }

    private func take(_ shot: Shot, _ poser: Poser, turn: Bool) throws {
        // A fresh install every time: nothing one screen saves can show up in the next, or in the next run.
        _ = try? simctl.call("uninstall", device.udid, bundle)
        try simctl.call("install", device.udid, capture.project.product.path, timeout: 180)
        try FileManager.default.createDirectory(at: ours.deletingLastPathComponent(), withIntermediateDirectories: true)
        try (try container() ?? "").write(to: ours, atomically: true, encoding: .utf8)
        try simctl.runner.check(["xcrun", "simctl", "launch", "--terminate-running-process", device.udid, bundle] + shot.arguments,
                                fix: "Check that the app launches on this simulator.")
        // After the launch: the app in front decides whether the screen follows.
        if turn { try poser.turn(shot.orientation, pose: shot.pose) }
        let display = shot.pose.map { DuoScreen($0).display }
        // Folding, turning or a fresh start can keep the home indicator up longer than a launch does.
        var settling = shot.settling
        if turn { settling.stableFor += 2 }
        var (png, pixels) = try settling.wait(for: shot.screen, clock: capture.clock) {
            try simctl.screenshot(device.udid, display: display)
        }
        if let expected = shot.pose.map({ DuoScreen($0) }),
           [pixels.width, pixels.height].sorted() != [expected.width, expected.height].sorted() {
            throw MontraError(.runFailed, "the image is \(pixels.width)x\(pixels.height), not \(expected.width)x\(expected.height)",
                              fix: "Capture it again; the Duo changed pose.")
        }
        if let orientation = shot.orientation, (pixels.width > pixels.height) != (orientation == .landscape) {
            throw MontraError(.runFailed, "the image is not \(orientation.rawValue)", field: "screens.\(shot.screen)",
                              fix: "Check that this screen of the app supports \(orientation.rawValue).")
        }
        // Keep the earlier file when nothing visible changed, so that later stages have nothing to redo.
        let recipe = try recipe(shot)
        if let earlier = capture.store.recall(recipe, as: RawManifest.Image.self),
           let old = try? Pixels(png: capture.store.read(earlier.sha256)), old.looksLike(pixels) {
            (png, pixels) = (try capture.store.read(earlier.sha256), old)
        }
        let sha = try capture.store.add(png)
        try capture.store.clone(sha, to: capture.project.raw.appending(path: shot.path))
        let image = RawManifest.Image(
            screen: shot.screen, locale: shot.locale, device: shot.device, appearance: shot.appearance, path: shot.path,
            width: pixels.width, height: pixels.height, sha256: sha, pixels: pixels.fingerprint, build: fingerprint,
            simulator: device.name, runtime: device.runtime, arguments: shot.arguments, capturedAt: Date())
        try capture.store.remember(recipe, sha256: sha, details: image)
        results.add(image, reused: false)
        progress("done   \(shot.path)")
    }
}

extension Capture {
    fileprivate func poser(_ udid: String, _ simctl: Simctl) -> Poser {
        var poser = Self.poser(udid, simctl: simctl, store: store)
        poser.pause = posePause
        return poser
    }

    /// `montra pose` uses it too.
    public static func poser(_ udid: String, simctl: Simctl, store: Store) -> Poser {
        Poser(udid: udid, simctl: simctl, cache: store.root.appending(path: "tools"), size: Pixels.size)
    }
}
