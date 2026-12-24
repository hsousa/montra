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
    var clock = Clock.real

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
            try simctl.runner.check(command, in: project.root, timeout: 7200, fix: "Run app.build by hand in the project folder.")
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
        let manifest = (RawManifest.load(from: project.raw) ?? RawManifest(images: [])).merging(images, raw: project.raw)
        try manifest.save(to: project.raw)
        result.manifest = project.raw.appending(path: "manifest.json").path
        result.problems += Plan.problems(images)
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

    private var simctl: Simctl { capture.simctl }
    private var bundle: String { capture.project.config.app.bundleId }
    private var reduceMotion: Bool { capture.project.config.capture?.reduceMotion ?? true }
    private var time: String { StatusBar.time(capture.project.config.statusBar?.time ?? "9:41") }

    /// Everything that decides how a capture looks, except the app's build.
    private struct Recipe: Encodable {
        var bundle, runtime, simulator, screen, locale, appearance, pose, time: String
        var arguments: [String]
        var reduceMotion: Bool
    }

    private func recipe(_ shot: Shot) throws -> String {
        Fingerprint.of(try JSON.encoder().encode(Recipe(
            bundle: bundle, runtime: device.runtime, simulator: capture.project.config.devices[shot.device]!.simulator,
            screen: shot.screen, locale: shot.locale, appearance: shot.appearance.rawValue, pose: shot.pose?.rawValue ?? "",
            time: time, arguments: shot.arguments, reduceMotion: reduceMotion)))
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
        if !device.booted { progress("boot   \(device.name)"); try simctl.boot(device.udid) }
        defer { if !device.booted { try? simctl.shutdown(device.udid) } }
        // Each shot reinstalls the app, which would erase the data of one somebody uses here.
        // One montra left behind is fine: a simulator shut down right after an uninstall can bring the app back.
        if let container = try container(), !capture.replaceApp, container != (try? String(contentsOf: ours, encoding: .utf8)) {
            throw MontraError(.runFailed, "the app is already installed there, and capturing would erase its data",
                              fix: "Pass --simulator with a simulator kept for captures, or --replace-app to erase it.")
        }
        // Leave the simulator as it was found.
        let before = ["appearance", "content_size"].map { ($0, try? simctl.call("ui", device.udid, $0)) }
        let motion = ["com.apple.Accessibility", "ReduceMotionEnabled"]
        let reducedBefore = (try? simctl.call("spawn", device.udid, "defaults", "read", motion[0], motion[1]))?.contains("1") ?? false
        defer {
            _ = try? simctl.call("uninstall", device.udid, bundle)
            _ = try? simctl.call("status_bar", device.udid, "clear")
            _ = try? simctl.call("spawn", device.udid, "defaults", "write", motion[0], motion[1], "-bool", reducedBefore ? "YES" : "NO")
            for (setting, value) in before {
                if let value = value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty {
                    _ = try? simctl.call("ui", device.udid, setting, value)
                }
            }
        }
        try prepare()
        var pose: Config.Pose?, appearance: Config.Appearance?
        func shoot(_ shot: Shot) throws {
            if let wanted = shot.pose, wanted != pose {
                try DuoPose.set(wanted, on: device.udid, simctl: simctl, cache: capture.store.root.appending(path: "tools"), size: Pixels.size)
                pose = wanted
            }
            if shot.appearance != appearance {
                try simctl.call("ui", device.udid, "appearance", shot.appearance.rawValue)
                appearance = shot.appearance
            }
            try take(shot)
        }
        for shot in shots {
            do {
                do { try shoot(shot) } catch {
                    // A busy Mac can drop a request or a whole simulator: set everything up again, once.
                    progress("retry  \(shot.path): \((error as? MontraError)?.message ?? error.localizedDescription)")
                    try simctl.boot(device.udid)
                    try prepare()
                    (pose, appearance) = (nil, nil)
                    try shoot(shot)
                }
            } catch { fail(error, shot) }
        }
    }

    /// The data folder of the installed app, which is new with each install; nil when it isn't installed.
    private func container() throws -> String? {
        let result = try simctl.runner.run(["xcrun", "simctl", "get_app_container", device.udid, bundle, "data"], in: nil, timeout: 60)
        return result.status == 0 ? result.output : nil
    }

    /// Remembers which install montra made.
    private var ours: URL { capture.store.root.appending(path: "installed/\(device.udid)-\(bundle)") }

    private func prepare() throws {
        if reduceMotion {
            try simctl.call("spawn", device.udid, "defaults", "write", "com.apple.Accessibility", "ReduceMotionEnabled", "-bool", "YES")
        }
        try simctl.call("status_bar", device.udid, "override", "--time", time, "--dataNetwork", "wifi", "--wifiMode", "active",
                        "--wifiBars", "3", "--cellularMode", "active", "--cellularBars", "4", "--operatorName", "",
                        "--batteryState", "discharging", "--batteryLevel", "100")
        try simctl.call("ui", device.udid, "content_size", "large")
    }

    private func take(_ shot: Shot) throws {
        // A fresh install every time: nothing one screen saves can show up in the next, or in the next run.
        _ = try? simctl.call("uninstall", device.udid, bundle)
        try simctl.call("install", device.udid, capture.project.product.path, timeout: 180)
        try FileManager.default.createDirectory(at: ours.deletingLastPathComponent(), withIntermediateDirectories: true)
        try (try container() ?? "").write(to: ours, atomically: true, encoding: .utf8)
        try simctl.runner.check(["xcrun", "simctl", "launch", "--terminate-running-process", device.udid, bundle] + shot.arguments,
                                fix: "Check that the app launches on this simulator.")
        let display = shot.pose.map { DuoPose($0).display }
        var (png, pixels) = try shot.settling.wait(for: shot.screen, clock: capture.clock) {
            try simctl.screenshot(device.udid, display: display)
        }
        if let expected = shot.pose.map({ DuoPose($0) }), (pixels.width, pixels.height) != (expected.width, expected.height) {
            throw MontraError(.runFailed, "the image is \(pixels.width)x\(pixels.height), not \(expected.width)x\(expected.height)",
                              fix: "Capture it again; the Duo changed pose.")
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
    /// `montra pose`.
    public static func fold(_ pose: Config.Pose, on udid: String, simctl: Simctl, store: Store) throws {
        try DuoPose.set(pose, on: udid, simctl: simctl, cache: store.root.appending(path: "tools"), size: Pixels.size)
    }
}
