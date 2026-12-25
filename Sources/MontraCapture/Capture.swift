import Foundation
import MontraCore
import MontraSimulator

public struct CaptureResult: Encodable, Sendable {
    public var captured = 0
    /// Taken from the store with `--cached`.
    public var reused = 0
    /// Of `captured`, those that differed from the earlier image too little to see, so that one was kept.
    public var kept = 0
    /// The project's own images, taken from a screen's `file`.
    public var copied = 0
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

    /// - simulators: simulators (name or udid) to use for a device instead of the config's. Several share its languages.
    public func run(_ selection: Selection = Selection(), simulators: [String: [String]] = [:], build: Bool = true,
                    cached: Bool = false) throws -> CaptureResult {
        let shots = try Plan.shots(project, selection)
        let lanes = try Plan.lanes(project.config, shots.filter { $0.file == nil }, simulators: simulators)
        let results = Collected()
        // First, because a missing file shows at once and a capture takes minutes.
        for shot in shots where shot.file != nil { copy(shot, needed: selection.used?.contains(shot.path) ?? false, results) }
        if !lanes.isEmpty { try take(lanes, results, build: build, cached: cached) }

        // What worked is kept even when something else failed.
        var (result, images) = results.value
        let earlier = RawManifest.load(from: project.raw) ?? RawManifest(images: [])
        // Everything the config describes, not only this run's part.
        let wanted = Set(try Plan.shots(project, Selection()).map(\.path))
        try earlier.merging(images, wanted: wanted, raw: project.raw).save(to: project.raw)
        // Images of a screen, locale or device that left the config. The store still has them.
        for image in earlier.images where !wanted.contains(image.path) {
            try? FileManager.default.removeItem(at: project.raw.appending(path: image.path))
        }
        result.manifest = project.raw.appending(path: "manifest.json").path
        result.problems += Plan.problems(images)
        let total = lanes.map(\.shots.count).reduce(0, +), taken = images.count { $0.source == nil }
        if stop.requested, taken < total {
            result.problems.append(MontraError(.runFailed, "stopped with \(taken) of \(total) images",
                                               fix: "Run it again. --cached keeps the images already taken."))
        }
        return result
    }

    /// Screens can look different in another iOS version.
    static func mix(_ devices: [SimulatorDevice]) -> String? {
        let versions = Set(devices.map(\.runtime)).sorted()
        return versions.count < 2 ? nil : "the simulators have different versions: \(versions.joined(separator: ", ")). Set \"ios\" in \(Project.configPath) to choose one"
    }

    /// Puts the project's own image of a screen where the captures are.
    private func copy(_ shot: Shot, needed: Bool, _ results: Collected) {
        let source = shot.file!, file = project.root.appending(path: source), field = "screens.\(shot.screen).file"
        do {
            guard let png = try? Data(contentsOf: file) else {
                // Not every screen has one for every language and device; only a slide makes it a problem.
                if needed { throw MontraError(.missing, "no such file, for \(shot.path)", file: source, field: field, fix: "Add it, or correct the path.") }
                return results.warn("no \(source), so there is no \(shot.path)")
            }
            guard png.starts(with: [0x89, 0x50, 0x4E, 0x47]) else { throw MontraError(.badConfig, "not a PNG", file: source, field: field, fix: "Convert it to PNG.") }
            let pixels = try Pixels(png: png), sha = try store.add(png)
            try store.clone(sha, to: project.raw.appending(path: shot.path))
            results.add(RawManifest.Image(
                screen: shot.screen, locale: shot.locale, device: shot.device, appearance: shot.appearance, path: shot.path,
                width: pixels.width, height: pixels.height, sha256: sha, pixels: pixels.fingerprint, build: "", simulator: "", runtime: "",
                arguments: [], capturedAt: Project.modified(file) ?? Date(), source: source))
        } catch { results.fail(error as? MontraError ?? MontraError(.runFailed, error.localizedDescription, file: source, fix: "Run it again.")) }
    }

    private func take(_ lanes: [Lane], _ results: Collected, build: Bool, cached: Bool) throws {
        let available = try simctl.devices()
        let found = try lanes.map { lane in
            guard let device = Simctl.find(lane.simulator, ios: project.config.ios, in: available) else {
                throw MontraError(.missing, "no simulator called \"\(lane.simulator)\"\(project.config.ios.map { " with iOS \($0)" } ?? "")", field: "devices",
                                  fix: "Create it in Xcode, or pass --simulator <device>=<udid>.")
            }
            return device
        }
        if let mix = Self.mix(found) { results.warn(mix) }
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

        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = max(1, parallel)
        for (lane, device) in zip(lanes, found) {
            queue.addOperation {
                LaneRun(capture: self, device: device, fingerprint: fingerprint, cached: cached, results: results).run(lane.shots)
            }
        }
        queue.waitUntilAllOperationsAreFinished()
    }
}

/// What the lanes gather.
private final class Collected: @unchecked Sendable {
    private let lock = NSLock()
    private var result = CaptureResult()
    private var images: [RawManifest.Image] = []
    var value: (CaptureResult, [RawManifest.Image]) { lock.withLock { (result, images) } }
    func add(_ image: RawManifest.Image, reused: Bool = false) {
        lock.withLock {
            images.append(image)
            if image.source != nil { result.copied += 1 } else if reused { result.reused += 1 } else { result.captured += 1; if image.retake != nil { result.kept += 1 } }
        }
    }
    func fail(_ error: MontraError) { lock.withLock { result.problems.append(error) } }
    func warn(_ warning: String) { lock.withLock { if !result.warnings.contains(warning) { result.warnings.append(warning) } } }
}

/// How a simulator is held right now; nil when not known.
private final class Held {
    struct Turn: Equatable { var orientation: Config.Orientation?; var pose: Config.Pose? }
    var pose: Config.Pose?
    var appearance: Config.Appearance?
    var turned: Turn?
    /// A shot that needed a turn, to be undone at the end.
    var turnBack: Shot?
    func forget() { (pose, appearance, turned) = (nil, nil, nil) }
}

/// The images a test run left out, each with its reason.
private struct TestFailure: LocalizedError {
    var shots: [(Shot, any Error)]
    var errorDescription: String? { shots.first.map { ($0.1 as? MontraError)?.message ?? $0.1.localizedDescription } }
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
    private var permissions: [String] { capture.project.config.capture?.permissions ?? [] }
    private var time: String { config.statusBar?.time ?? config.clock.map { String($0.suffix(5)) } ?? "9:41" }
    private var config: Config { capture.project.config }
    /// The day in an iPad's status bar is the system's, so an iPad gets a fixed one when the config names none: the first iPhone's.
    private var systemClock: String? {
        guard device.isPad else { return config.clock }
        return config.clock ?? (Config.moment("2007-01-09T" + time) == nil ? "2007-01-09T09:41" : "2007-01-09T" + time)
    }
    private var tools: URL { capture.store.root.appending(path: "tools") }

    /// Everything that decides how a capture looks, except the app's build.
    private struct Recipe: Encodable {
        var bundle, runtime, simulator, screen, locale, appearance, pose, time: String
        var arguments: [String]
        var reduceMotion: Bool
        var orientation: Config.Orientation?
        var clock: String?
        var permissions: [String]
        var test: String?
    }

    private func recipe(_ shot: Shot) throws -> String {
        Fingerprint.of(try JSON.encoder().encode(Recipe(
            bundle: bundle, runtime: device.runtime, simulator: capture.project.config.devices[shot.device]!.simulator,
            screen: shot.screen, locale: shot.locale, appearance: shot.appearance.rawValue, pose: shot.pose?.rawValue ?? "",
            time: time, arguments: shot.arguments, reduceMotion: reduceMotion, orientation: shot.orientation,
            clock: config.clock, permissions: permissions, test: shot.test)))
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
        (image.device, image.path, image.retake) = (shot.device, shot.path, nil)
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
        // The status bar writes the time as the system's region does, and an iPad adds the day in its language.
        let speech: [(String, String?)] = try ["AppleLanguages", "AppleLocale"].map { key in
            let result = try simctl.runner.run(["xcrun", "simctl", "spawn", device.udid, "defaults", "read", "-g", key], in: nil, timeout: 60)
            return (key, result.status == 0 ? result.output.trimmingCharacters(in: .whitespacesAndNewlines) : nil)
        }
        // `spoken` only once the simulator is ready in that language: nothing is taken from one that is half set up.
        var spoken: String?, restarted = false
        defer {
            if restarted {
                for (key, value) in speech {
                    if let value { _ = try? cleanup.call("spawn", device.udid, "defaults", "write", "-g", key, value) }
                    else { _ = try? cleanup.call("spawn", device.udid, "defaults", "delete", "-g", key) }
                }
                // Back to the real time. One that was shut down before is about to be again.
                if device.booted {
                    try? cleanup.shutdown(device.udid)
                    try? cleanup.boot(device.udid)
                }
            }
        }
        let poser = capture.poser(device.udid, simctl), held = Held()
        defer { if let turned = held.turnBack { try? capture.poser(device.udid, cleanup).turn(nil, pose: turned.pose) } }
        /// The language, fold and appearance a shot needs before its app starts.
        func ready(_ shot: Shot) throws {
            if shot.locale != spoken {
                (spoken, restarted) = (nil, true)
                held.forget()
                try speak(shot, poser)
                (spoken, held.pose) = (shot.locale, shot.pose)
            }
            if let wanted = shot.pose, wanted != held.pose {
                try poser.fold(wanted)
                held.pose = wanted
            }
            try show(shot.appearance, held)
        }
        for job in Plan.jobs(shots) {
            try stop.check()
            var missing = job
            func attempt() throws {
                try ready(missing[0])
                guard job[0].test != nil else { return try launch(job[0], poser, held) }
                do { try test(missing, poser, held) } catch let failure as TestFailure {
                    missing = failure.shots.map(\.0) // Only these again.
                    throw failure
                }
            }
            do {
                do { try attempt() } catch {
                    try stop.check()
                    // A busy Mac can drop a request or a whole simulator: set everything up again, once.
                    progress("retry  \(missing[0].path): \((error as? MontraError)?.message ?? error.localizedDescription)")
                    try simctl.boot(device.udid)
                    spoken = nil
                    try attempt()
                }
            } catch let error as TestFailure {
                for (shot, error) in error.shots { fail(error, shot) }
            } catch { for shot in missing { fail(error, shot) } }
        }
    }

    private func show(_ appearance: Config.Appearance, _ held: Held) throws {
        guard appearance != held.appearance else { return }
        try simctl.call("ui", device.udid, "appearance", appearance.rawValue)
        held.appearance = appearance
    }

    /// Turns the simulator if it isn't already held as the shot needs. The app in front decides whether the screen follows.
    private func turn(_ shot: Shot, _ poser: Poser, _ held: Held) throws -> Bool {
        let wanted = Held.Turn(orientation: shot.orientation, pose: shot.pose)
        guard held.turned != wanted else { return false }
        // Set before the turn, which can happen even when the shot then fails.
        if shot.orientation != nil { held.turnBack = shot }
        held.turned = nil
        try poser.turn(shot.orientation, pose: shot.pose)
        held.turned = wanted
        return true
    }

    /// Restarts the simulator with the shot's language and region, and the config's date. A restart takes seconds. Restarting
    /// only the home screen is no faster, and now and then left every app without a status bar.
    private func speak(_ shot: Shot, _ poser: Poser) throws {
        progress("system \(device.name): \(shot.locale)")
        try simctl.call("spawn", device.udid, "defaults", "write", "-g", "AppleLanguages", "-array", shot.locale)
        try simctl.call("spawn", device.udid, "defaults", "write", "-g", "AppleLocale", shot.region)
        try simctl.shutdown(device.udid)
        if let moment = systemClock.flatMap({ Config.moment($0) }) {
            let library = try SimulatorTool.clock(simctl.runner, cache: tools), shift = Int(moment.timeIntervalSinceNow.rounded())
            try simctl.runner.check(["SIMCTL_CHILD_DYLD_INSERT_LIBRARIES=\(library.path)", "SIMCTL_CHILD_MONTRA_SYSTEM_CLOCK=\(shift < 0 ? "" : "+")\(shift)",
                                     "xcrun", "simctl", "boot", device.udid], timeout: 300, fix: "Run it again.")
        }
        try simctl.boot(device.udid)
        // Folded first: until then an open Duo has two live screens.
        if let pose = shot.pose { try poser.fold(pose) }
        let display = shot.pose.map { DuoScreen($0).display }
        var settling = Settling(nil, nil)
        (settling.after, settling.timeout) = (2, 60)
        _ = try settling.wait(for: "home screen", clock: capture.clock) { try simctl.screenshot(device.udid, display: display) }
        try prepare()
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

    /// A fresh install every time: nothing one screen saves can show up in the next, or in the next run.
    private func install() throws {
        _ = try? simctl.call("uninstall", device.udid, bundle)
        try simctl.call("install", device.udid, capture.project.product.path, timeout: 180)
        try FileManager.default.createDirectory(at: ours.deletingLastPathComponent(), withIntermediateDirectories: true)
        try (try container() ?? "").write(to: ours, atomically: true, encoding: .utf8)
        for service in permissions {
            try simctl.runner.check(["xcrun", "simctl", "privacy", device.udid, "grant", service, bundle],
                                    fix: "Use a name from `xcrun simctl privacy` in capture.permissions.")
        }
    }

    /// Sets the clock of one process, which starts at that moment however long the run takes.
    private func clockEnvironment() throws -> [String: String] {
        let moment = config.clock.flatMap { Config.moment($0) }
        // An app inherits the clock its simulator was started with.
        guard moment != nil || systemClock != nil else { return [:] }
        return ["DYLD_INSERT_LIBRARIES": try SimulatorTool.clock(simctl.runner, cache: tools).path,
                "MONTRA_CLOCK": moment.map { String(Int($0.timeIntervalSince1970)) } ?? "+0"]
    }

    private func launch(_ shot: Shot, _ poser: Poser, _ held: Held) throws {
        try install()
        let environment = try clockEnvironment().sorted { $0.key < $1.key }.map { "SIMCTL_CHILD_\($0)=\($1)" }
        try simctl.runner.check(environment + ["xcrun", "simctl", "launch", "--terminate-running-process", device.udid, bundle] + shot.arguments,
                                fix: "Check that the app launches on this simulator.")
        try photograph(shot, turned: try turn(shot, poser, held))
    }

    /// Runs the tests that reach `shots`, once, and takes each image when its test asks.
    private func test(_ shots: [Shot], _ poser: Poser, _ held: Held) throws {
        let bundle = try UITests.find(shots.compactMap(\.test), near: capture.project.product)
        try install()
        defer { for host in bundle.hosts { _ = try? cleanup.call("uninstall", device.udid, host) } }
        var missing = shots, errors: [String: any Error] = [:]
        let output = try UITests.run(shots, bundle, on: device, project: capture.project, runner: simctl.runner, app: clockEnvironment()) { screen in
            guard config.screens[screen] != nil else { return "no screen \"\(screen)\" in \(Project.configPath)" }
            do {
                for shot in shots where shot.screen == screen {
                    try show(shot.appearance, held)
                    do {
                        try photograph(shot, turned: try turn(shot, poser, held), launched: false)
                        missing.removeAll { $0 == shot }
                    } catch { errors[shot.path] = error }
                }
                // The test goes on as it started.
                try show(shots[0].appearance, held)
                _ = try turn(shots[0], poser, held)
            } catch { errors[screen] = error }
            let failed = shots.filter { $0.screen == screen }.compactMap { errors[$0.path] } + [errors[screen]].compactMap { $0 }
            return failed.first.map { ($0 as? MontraError)?.message ?? $0.localizedDescription }
        }
        try stop.check()
        guard !missing.isEmpty else {
            if let failure = UITests.failure(in: output, of: nil) { results.warn("A test failed after its images were taken: \(failure)") }
            return
        }
        throw TestFailure(shots: missing.map { shot in (shot, errors[shot.path] ?? errors[shot.screen] ?? UITests.missing(shot, output)) })
    }

    /// Takes the screen as it is once it holds still. `launched`: the launch screen may still be up.
    private func photograph(_ shot: Shot, turned: Bool, launched: Bool = true) throws {
        let display = shot.pose.map { DuoScreen($0).display }
        // Folding, turning or a fresh start can keep the home indicator up longer than a launch does.
        var settling = shot.settling
        if turned { settling.stableFor += 2 }
        if !launched { settling.after = 0 }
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
        let recipe = try recipe(shot), taken = pixels.fingerprint
        if let earlier = capture.store.recall(recipe, as: RawManifest.Image.self),
           let old = try? Pixels(png: capture.store.read(earlier.sha256)), old.looksLike(pixels) {
            (png, pixels) = (try capture.store.read(earlier.sha256), old)
        }
        let sha = try capture.store.add(png)
        try capture.store.clone(sha, to: capture.project.raw.appending(path: shot.path))
        let image = RawManifest.Image(
            screen: shot.screen, locale: shot.locale, device: shot.device, appearance: shot.appearance, path: shot.path,
            width: pixels.width, height: pixels.height, sha256: sha, pixels: pixels.fingerprint, build: fingerprint,
            simulator: device.name, runtime: device.runtime, arguments: shot.arguments, capturedAt: Date(),
            retake: taken == pixels.fingerprint ? nil : taken)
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
