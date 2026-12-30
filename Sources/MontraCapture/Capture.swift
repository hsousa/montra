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
    /// The options that take only the images that failed, when others were taken.
    public var retry: String?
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
    /// - retake: records again what is recorded already. Otherwise a recording is kept until its recipe or the simulator's model changes: no two are the same.
    public func run(_ selection: Selection = Selection(), simulators: [String: [String]] = [:], build: Bool = true,
                    cached: Bool = false, retake: Bool = false) throws -> CaptureResult {
        let shots = try Plan.shots(project, selection)
        let lanes = try Plan.lanes(project.config, shots.filter { $0.file == nil }, simulators: simulators)
        // Everything the config describes, not only this run's part.
        let wanted = Set(try Plan.shots(project, Selection()).map(\.path)), raw = project.raw
        let earlier = RawManifest.load(from: raw) ?? RawManifest(images: [])
        // After each image, so that slides can be drawn while the rest is captured, and a run that is killed loses none.
        let results = Collected { image in
            try (RawManifest.load(from: raw) ?? RawManifest(images: [])).merging([image], wanted: wanted, raw: raw).save(to: raw)
        }
        // First, because a missing file shows at once and a capture takes minutes.
        for shot in shots where shot.file != nil { copy(shot, needed: selection.used?.contains(shot.path) ?? false, results) }
        if !lanes.isEmpty { try take(lanes, results, build: build, cached: cached, retake: retake) }

        // What worked is kept even when something else failed.
        var (result, images) = results.value
        try (RawManifest.load(from: raw) ?? earlier).merging(images, wanted: wanted, raw: raw).save(to: raw)
        // Images of a screen, locale or device that left the config. The store still has them.
        for image in earlier.images where !wanted.contains(image.path) {
            for file in image.files { try? FileManager.default.removeItem(at: project.raw.appending(path: file)) }
        }
        result.manifest = project.raw.appending(path: "manifest.json").path
        let found = Plan.problems(images, shots)
        result.problems += found.problems
        result.warnings += found.warnings
        if shots.contains(where: { $0.home != nil }), !stop.requested {
            let all = try Plan.shots(project, Selection()), kept = RawManifest.load(from: raw)?.images ?? images
            let ran = Set(shots.map { [$0.screen, $0.device] })
            result.warnings += Plan.oddHomes(kept.filter { ran.contains([$0.screen, $0.device]) }, all) { image in
                (try? Data(contentsOf: raw.appending(path: image.path))).flatMap { try? Pixels(png: $0) }?.fromAfar()
            }
        }
        let total = lanes.map(\.shots.count).reduce(0, +), taken = images.count { $0.source == nil }
        if stop.requested, taken < total {
            result.problems.append(MontraError(.runFailed, "stopped with \(taken) of \(total) images",
                                               fix: "Run it again. --cached keeps the images already taken."))
        }
        let there = Set(images.map(\.path)), failed = shots.filter { $0.file == nil && !there.contains($0.path) }
        if !stop.requested, taken > 0, !failed.isEmpty {
            func names(_ key: KeyPath<Shot, String>) -> String { Set(failed.map { $0[keyPath: key] }).sorted().joined(separator: ",") }
            result.retry = "--screens \(names(\.screen)) --devices \(names(\.device))"
        }
        return result
    }

    /// Simulators an earlier run made and was killed before deleting.
    private func removeLeftovers(_ devices: [SimulatorDevice]) {
        for device in devices {
            guard let match = device.name.prefixMatch(of: #/montra home (\d+) /#), let process = Int32(match.1), kill(process, 0) != 0 else { continue }
            progress("remove \(device.name)")
            if device.booted { try? simctl.shutdown(device.udid) }
            try? simctl.delete(device.udid)
        }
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
            try LFS.check(file, as: source, field: field)
            guard png.starts(with: [0x89, 0x50, 0x4E, 0x47]) else { throw MontraError(.badConfig, "not a PNG", file: source, field: field, fix: "Convert it to PNG.") }
            let pixels = try Pixels(png: png), sha = try store.add(png)
            try store.clone(sha, to: project.raw.appending(path: shot.path))
            results.add(RawManifest.Image(
                screen: shot.screen, locale: shot.locale, device: shot.device, appearance: shot.appearance, path: shot.path,
                width: pixels.width, height: pixels.height, sha256: sha, pixels: pixels.fingerprint, build: "", simulator: "", runtime: "",
                arguments: [], capturedAt: Project.modified(file) ?? Date(), source: source))
        } catch { results.fail(error as? MontraError ?? MontraError(.runFailed, error.localizedDescription, file: source, fix: "Run it again.")) }
    }

    /// Takes from the store what is there, and returns the rest. It needs neither the built app nor, when another one has the
    /// same iOS, the simulator, so that a new checkout gets its captures back without them. A simulator that is there must be
    /// the model they were taken on.
    /// - wanted: which shots to look for.
    private func reuse(_ lanes: [Lane], _ available: [SimulatorDevice], _ results: Collected, builds: inout [String: [String]], where wanted: (Shot) -> Bool) -> [Lane] {
        let newest = Simctl.newest(ios: project.config.ios, in: available)
        return lanes.compactMap { lane in
            let named = Simctl.find(lane.simulator, ios: project.config.ios, in: available)
            guard let device = named ?? newest else { return lane }
            let run = LaneRun(capture: self, device: device, fingerprint: "", results: results)
            var rest = lane, unsure: [String: [String]] = [:]
            do { rest.shots = try lane.shots.filter { shot in
                guard wanted(shot), let image = try run.reuse(shot, model: named?.type) else { return true }
                builds[image.build, default: []].append(shot.path)
                if named == nil, image.simulator != lane.simulator { unsure[image.simulator, default: []].append(shot.path) }
                return false
            } } catch { run.fail(error, nil); return nil }
            for (other, paths) in unsure.sorted(by: { $0.key < $1.key }) {
                results.warn("No simulator called \"\(lane.simulator)\" here to compare with, so these were reused though they come from \"\(other)\", which may be another model: \(paths.sorted().joined(separator: ", "))")
            }
            return rest.shots.isEmpty ? nil : rest
        }
    }

    private func take(_ lanes: [Lane], _ results: Collected, build: Bool, cached: Bool, retake: Bool) throws {
        let available = try simctl.devices()
        var builds: [String: [String]] = [:], recorded: [String: [String]] = [:]
        var lanes = cached ? reuse(lanes, available, results, builds: &builds) { $0.record == nil } : lanes
        if !retake { lanes = reuse(lanes, available, results, builds: &recorded) { $0.record != nil } }
        func compare(_ fingerprint: String) {
            let old = recorded.filter { $0.key != fingerprint }.values.flatMap { $0 }.sorted()
            if !old.isEmpty { results.warn("Recorded with another build of the app: \(old.joined(separator: ", ")). If it changed there, record again with --retake and --screens.") }
        }
        guard !lanes.isEmpty else {
            // Not built for this, so only if it is there.
            if !recorded.isEmpty, let fingerprint = try? Fingerprint.of(folder: project.product) { compare(fingerprint) }
            if !builds.isEmpty { results.warn("Every capture was reused, so the app wasn't built or looked at; run without --cached if it changed.") }
            return
        }
        let found = try lanes.map { lane in
            guard let device = Simctl.find(lane.simulator, ios: project.config.ios, in: available) else {
                throw MontraError(.missing, "no simulator called \"\(lane.simulator)\"\(project.config.ios.map { " with iOS \($0)" } ?? "")", field: "devices",
                                  fix: "Create it in Xcode, or pass --simulator <device>=<udid>.")
            }
            return device
        }
        if let mix = Self.mix(found) { results.warn(mix) }
        // Two names can lead to the same simulator.
        let shared = zip(lanes, found).filter { !$0.0.makesOne }.map { $0.1.udid }
        guard Set(shared).count == shared.count else {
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
        compare(fingerprint)
        if builds.keys.contains(where: { $0 != fingerprint }) { results.warn("Some reused captures come from another build of the app; run without --cached to retake them.") }

        if lanes.contains(where: \.makesOne) { removeLeftovers(available) }
        let waiting = Waiting(Array(zip(lanes, found))), group = DispatchGroup()
        for number in 0..<min(max(1, parallel), lanes.count) {
            // Serial queues, which always get a thread: the shared ones have none left when their threads all wait for a run.
            DispatchQueue(label: "montra.lane.\(number)").async(group: group) {
                while let (lane, device) = waiting.next() {
                    LaneRun(capture: self, device: device, fingerprint: fingerprint, results: results).run(lane.shots)
                }
            }
        }
        group.wait()
    }
}

/// The lanes no simulator has started on.
private final class Waiting: @unchecked Sendable {
    private let lock = NSLock()
    private var lanes: ArraySlice<(Lane, SimulatorDevice)>
    init(_ lanes: [(Lane, SimulatorDevice)]) { self.lanes = lanes[...] }
    func next() -> (Lane, SimulatorDevice)? { lock.withLock { lanes.popFirst() } }
}

/// What the lanes gather.
private final class Collected: @unchecked Sendable {
    private let lock = NSLock()
    private var result = CaptureResult()
    private var images: [RawManifest.Image] = []
    private let save: (RawManifest.Image) throws -> Void
    init(save: @escaping (RawManifest.Image) throws -> Void) { self.save = save }
    var value: (CaptureResult, [RawManifest.Image]) { lock.withLock { (result, images) } }
    func add(_ image: RawManifest.Image, reused: Bool = false) {
        lock.withLock {
            images.append(image)
            try? save(image) // The end of the run saves them all, and says when it can't.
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
    /// The Home Screen that is laid out, and its wallpaper.
    var arranged: Shot?
    var wallpaper: URL?
    /// The first language's Home Screens, by device, screen, look and wallpaper.
    var homes: [[String]: (locale: String, pixels: Pixels)] = [:]
    /// Whether this run installed the app and nothing else has since.
    var installed = false
    /// What the running app shows, and when it was launched.
    var shown: (shot: Shot, pixels: Pixels, launched: TimeInterval)?
    /// The running app didn't show another appearance, so each gets its own launch.
    var ignoresAppearance = false
    /// SpringBoard didn't answer about the widgets, or not whether they had drawn. Said once.
    var isSilent = false, isUnclear = false
    func forget() { (pose, appearance, turned, shown) = (nil, nil, nil, nil) }
}

/// What a simulator was like before a run, in the store until it is again: a run that is killed can't put it back itself.
struct Changed: Codable {
    struct Setting: Codable { var domain, key: String; var value: String? }
    var booted: Bool
    var settings: [Setting] = []
    /// By `simctl ui`'s names.
    var looks: [String: String] = [:]

    private static func folder(_ store: Store) -> URL { store.root.appending(path: "changed") }
    static func load(_ store: Store, _ udid: String) -> Changed? {
        (try? Data(contentsOf: folder(store).appending(path: udid))).flatMap { try? JSONDecoder().decode(Changed.self, from: $0) }
    }
    func save(_ store: Store, _ udid: String) throws {
        try FileManager.default.createDirectory(at: Self.folder(store), withIntermediateDirectories: true)
        try JSON.encoder().encode(self).write(to: Self.folder(store).appending(path: udid), options: .atomic)
    }
    static func remove(_ store: Store, _ udid: String) { try? FileManager.default.removeItem(at: folder(store).appending(path: udid)) }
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
    var results: Collected

    private var stop: Stop { capture.stop }
    /// Stops when asked to. `cleanup` doesn't, so it can still put things back.
    private var simctl: Simctl { Simctl(runner: capture.simctl.runner.stopping(at: stop)) }
    private var cleanup: Simctl { capture.simctl }
    private var bundle: String { capture.project.config.app.bundleId }
    private var reduceMotion: Bool { capture.project.config.capture?.reduceMotion ?? true }
    private var freshInstall: Bool { capture.project.config.capture?.freshInstall ?? true }
    /// The app's own URL schemes that screens use.
    private var schemes: [String] { Set(config.screens.values.compactMap(\.url).compactMap { URL(string: $0)?.scheme }).sorted() }
    /// Where iOS keeps which app may open a scheme without asking. Its alert would cover the screen. Undocumented.
    private static let approvals = "com.apple.launchservices.schemeapproval"
    private static func approval(_ scheme: String) -> String { "com.apple.CoreSimulator.CoreSimulatorBridge-->\(scheme)" }
    private var permissions: [String] { capture.project.config.capture?.permissions ?? [] }
    private var time: String { config.statusBar?.time ?? config.clock.map { String($0.suffix(5)) } ?? "9:41" }
    private var config: Config { capture.project.config }
    /// The day in an iPad's status bar is the system's, so an iPad gets a fixed one when the config names none: the first iPhone's.
    private var systemClock: String? {
        guard device.isPad else { return config.clock }
        return config.clock ?? (Config.moment("2007-01-09T" + time) == nil ? "2007-01-09T09:41" : "2007-01-09T" + time)
    }
    private var tools: URL { capture.store.root.appending(path: "tools") }

    /// Everything that decides how a capture looks, except the app's build and the simulator's model. That one is compared with
    /// the image's, since it isn't known when the simulator isn't there.
    private struct Recipe: Encodable {
        var bundle, runtime, simulator, screen, locale, appearance, pose, time: String
        var arguments: [String]
        var reduceMotion: Bool
        var orientation: Config.Orientation?
        var clock: String?
        var permissions: [String]
        var test: String?
        // Absent ones leave the recipes of other screens as they were.
        var steps: [Config.Step]?
        var parts: [String: String]?
        /// Set for a scroll with the device turned, which an app's own test may do: images from when it turned only after
        /// the scroll can be wrong.
        var turnedFirst: Bool?
        var url: String?
        /// Set when it is off.
        var freshInstall: Bool?
        var home: Config.Home?
        var wallpaper: String?
        var record: [Config.Step]?
    }

    private func recipe(_ shot: Shot) throws -> String {
        Fingerprint.of(try JSON.encoder().encode(Recipe(
            bundle: bundle, runtime: device.runtime, simulator: capture.project.config.devices[shot.device]!.simulator,
            screen: shot.screen, locale: shot.locale, appearance: shot.appearance.rawValue, pose: shot.pose?.rawValue ?? "",
            time: time, arguments: shot.arguments, reduceMotion: reduceMotion && shot.record == nil, orientation: shot.orientation,
            clock: config.clock, permissions: permissions, test: shot.test, steps: shot.steps, parts: shot.parts,
            turnedFirst: shot.isTurned && (shot.test != nil || shot.steps?.contains { $0.scrollTo != nil } == true) ? true : nil,
            url: shot.url, freshInstall: freshInstall ? nil : false,
            home: shot.home, wallpaper: try wallpaper(shot).map { Fingerprint.of(try Data(contentsOf: $0)) }, record: shot.record)))
    }

    func run(_ shots: [Shot]) {
        do {
            if shots[0].home != nil { return try onNewSimulator(shots) }
            try capture.store.withLock(device.udid, busy: MontraError(
                .runFailed, "another montra run is using \(device.name)", fix: "Wait for it, or pass --simulator with another one.")) {
                var run = self
                // Left by a run that was killed: it booted the simulator, or found it running.
                if let left = Changed.load(capture.store, device.udid), !left.booted { run.device.booted = false }
                try run.take(shots, running: device.booted)
            }
        } catch { fail(error, nil) }
    }

    /// Home Screens change a simulator's wallpaper, layout and clock for good, and a widget keeps what it drew before the
    /// clock was set. So they get a new simulator, deleted afterwards.
    private func onNewSimulator(_ shots: [Shot]) throws {
        try stop.check()
        // What is wrong with the config, before the minute this takes.
        for home in Dictionary(grouping: shots, by: \.screen).values.compactMap(\.first?.home) {
            _ = try HomeScreen.layout(home, app: bundle, widgets: HomeScreen.widgets(in: capture.project.product), others: [])
        }
        for shot in shots { _ = try wallpaper(shot) }
        progress("create \(device.name), for Home Screens")
        var made = self
        made.device = try simctl.create("montra home \(getpid()) \(device.name)", like: device)
        defer { try? cleanup.delete(made.device.udid) }
        made.device.name = device.name
        try made.take(shots, running: false)
    }

    private func wallpaper(_ shot: Shot) throws -> URL? {
        guard let path = shot.home?.wallpaper.map({ Project.fill($0, locale: shot.locale, device: shot.device, appearance: shot.appearance) }) else { return nil }
        let file = capture.project.root.appending(path: path)
        guard FileManager.default.fileExists(atPath: file.path) else {
            throw MontraError(.missing, "no such wallpaper", file: path, field: "screens.\(shot.screen).home.wallpaper", fix: "Add it, or correct the path.")
        }
        try LFS.check(file, as: path, field: "screens.\(shot.screen).home.wallpaper")
        return file
    }

    func fail(_ error: any Error, _ shot: Shot?) {
        if stop.requested { return } // Reported once, for the whole run.
        var failure = error as? MontraError ?? MontraError(.runFailed, error.localizedDescription, fix: "Run it again.")
        failure.message = "\(shot?.path ?? device.name): \(failure.message)"
        progress("FAILED \(failure.message)")
        results.fail(failure)
    }

    /// What was reused, or nil when it isn't there.
    /// - model: what it must have been taken on; nil when that isn't known, and any will do.
    func reuse(_ shot: Shot, model: String?) throws -> RawManifest.Image? {
        let recipe = try recipe(shot), raw = capture.project.raw
        func fits(_ image: RawManifest.Image) -> Bool { model == nil || image.model == model }
        guard let entry = capture.store.recall(recipe, as: RawManifest.Image.self), fits(entry.details) else {
            // It can't be made the same again, so this checkout's own counts too when the store has let go of it, or has another model's.
            guard shot.record != nil, let image = RawManifest.load(from: raw)?.images.first(where: { $0.path == shot.path }), image.recording?.recipe == recipe, fits(image),
                  image.files.allSatisfy({ FileManager.default.fileExists(atPath: raw.appending(path: $0).path) }) else { return nil }
            results.add(image, reused: true)
            return image
        }
        var image = entry.details
        (image.device, image.path, image.retake) = (shot.device, shot.path, nil)
        if image.recording != nil {
            image.recording?.recipe = recipe
            let file = raw.appending(path: shot.sound)
            if image.recording?.sound != nil {
                guard let sound = capture.store.recall(recipe + "-sound", as: String.self) else { return nil }
                try capture.store.clone(sound.sha256, to: file)
                image.recording?.sound = shot.sound
            } else { try? FileManager.default.removeItem(at: file) }
        }
        try capture.store.clone(entry.sha256, to: capture.project.raw.appending(path: shot.path))
        results.add(image, reused: true)
        return image
    }

    private func take(_ shots: [Shot], running: Bool) throws {
        try stop.check()
        defer { if !device.booted { try? cleanup.shutdown(device.udid) } }
        if !running {
            progress("boot   \(device.name)")
            if shots[0].home == nil { try simctl.boot(device.udid) } else { try start() }
        }
        // Each shot reinstalls the app, which would erase the data of one somebody uses here.
        // One montra left behind is fine: a simulator shut down right after an uninstall can bring the app back.
        if let container = try container(), !capture.replaceApp, container != (try? String(contentsOf: ours, encoding: .utf8)) {
            throw MontraError(.runFailed, "the app is already installed there, and capturing would erase its data",
                              fix: "Pass --simulator with a simulator kept for captures, or --replace-app to erase it.")
        }
        // Leave the simulator as it was found: not as a killed run left it, which its record tells apart.
        var before = Changed.load(capture.store, device.udid) ?? Changed(booted: device.booted)
        for name in ["appearance", "content_size"] where before.looks[name] == nil {
            before.looks[name] = (try? simctl.call("ui", device.udid, name))?.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        // The status bar writes the time as the system's region does, and an iPad adds the day in its language.
        for (domain, key) in switches.map({ ($0.domain, $0.key) }) + [("-g", "AppleLanguages"), ("-g", "AppleLocale")] + schemes.map({ (Self.approvals, Self.approval($0)) })
                    + (!reduceMotion && shots.contains { $0.record != nil } ? [Self.motion] : [])
        where !before.settings.contains(where: { ($0.domain, $0.key) == (domain, key) }) {
            let result = try simctl.runner.run(["xcrun", "simctl", "spawn", device.udid, "defaults", "read", domain, key], in: nil, timeout: 60)
            before.settings.append(.init(domain: domain, key: key, value: result.status == 0 ? result.output.trimmingCharacters(in: .whitespacesAndNewlines) : nil))
        }
        if shots[0].home == nil { try before.save(capture.store, device.udid) }
        var restarted = false
        defer {
            for item in before.settings {
                if let value = item.value {
                    let typed = ["-g", Self.approvals].contains(item.domain) ? [value] : ["-bool", value == "1" ? "YES" : "NO"]
                    _ = try? cleanup.runner.check(["xcrun", "simctl", "spawn", device.udid, "defaults", "write", item.domain, item.key] + typed, fix: "")
                } else { _ = try? cleanup.call("spawn", device.udid, "defaults", "delete", item.domain, item.key) }
            }
            // Back to the real time. One that was shut down before is about to be again.
            if restarted, device.booted {
                try? cleanup.shutdown(device.udid)
                try? cleanup.boot(device.udid)
            }
            // After the restart: an app uninstalled right before one can come back.
            _ = try? cleanup.call("uninstall", device.udid, bundle)
            _ = try? cleanup.call("status_bar", device.udid, "clear")
            for (name, value) in before.looks where !value.isEmpty { _ = try? cleanup.call("ui", device.udid, name, value) }
            Changed.remove(capture.store, device.udid)
        }
        // `spoken` only once the simulator is ready in that language: nothing is taken from one that is half set up.
        var spoken: String?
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
                if job[0].home != nil { return try home(job[0], poser, held) }
                if job[0].record != nil { return try record(job[0], poser, held) }
                guard job[0].test != nil || job[0].isDriven else { return try launch(job[0], poser, held) }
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
                    (spoken, held.arranged, held.wallpaper, held.installed) = (nil, nil, nil, false)
                    held.forget()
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
        try restart(shot, poser)
    }

    private func restart(_ shot: Shot, _ poser: Poser) throws {
        try simctl.shutdown(device.udid)
        try start(widgets: shot.home?.items.contains { $0.widget != nil } == true)
        // Folded first: until then an open Duo has two live screens.
        if let pose = shot.pose { try poser.fold(pose) }
        let display = shot.pose.map { DuoScreen($0).display }
        var settling = Settling(nil, nil)
        (settling.after, settling.timeout) = (2, 60)
        _ = try settling.wait(for: "home screen", clock: capture.clock) { try simctl.screenshot(device.udid, display: display) }
        try prepare()
    }

    /// Boots it, with the config's date, and apart from the other simulators.
    /// - widgets: whether SpringBoard is to say where they are and what they show.
    private func start(widgets: Bool = false) throws {
        var libraries = [try SimulatorTool.attention(simctl.runner, cache: tools).path], environment: [String] = []
        if let moment = systemClock.flatMap({ Config.moment($0) }) {
            let shift = Int(moment.timeIntervalSinceNow.rounded())
            libraries.append(try SimulatorTool.clock(simctl.runner, cache: tools).path)
            environment.append("SIMCTL_CHILD_MONTRA_SYSTEM_CLOCK=\(shift < 0 ? "" : "+")\(shift)")
        }
        if widgets, let data = device.dataPath {
            environment.append("SIMCTL_CHILD_MONTRA_SPRINGBOARD=\(try SimulatorTool.widgets(simctl.runner, cache: tools).path)")
            environment.append("SIMCTL_CHILD_MONTRA_WIDGETS=\(HomeScreen.measures(data).path)")
        }
        try simctl.runner.check(["SIMCTL_CHILD_DYLD_INSERT_LIBRARIES=\(libraries.joined(separator: ":"))"] + environment
                                + ["xcrun", "simctl", "boot", device.udid], timeout: 300, fix: "Run it again.")
        try simctl.boot(device.udid)
    }

    /// The data folder of the installed app, which is new with each install; nil when it isn't installed.
    private func container() throws -> String? {
        let result = try cleanup.runner.run(["xcrun", "simctl", "get_app_container", device.udid, bundle, "data"], in: nil, timeout: 60)
        return result.status == 0 ? result.output : nil
    }

    private func claim() throws {
        try FileManager.default.createDirectory(at: ours.deletingLastPathComponent(), withIntermediateDirectories: true)
        try (try container() ?? "").write(to: ours, atomically: true, encoding: .utf8)
    }

    /// Remembers which install montra made.
    private var ours: URL { capture.store.root.appending(path: "installed/\(device.udid)-\(bundle)") }

    /// System settings a capture needs, put back afterwards. They take effect without a restart.
    private struct Switch { var domain, key: String; var value: Bool }
    private static let motion = (domain: "com.apple.Accessibility", key: "ReduceMotionEnabled")
    private var switches: [Switch] {
        (reduceMotion ? [Switch(domain: Self.motion.domain, key: Self.motion.key, value: true)] : [])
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
        for scheme in schemes { try simctl.call("spawn", device.udid, "defaults", "write", Self.approvals, Self.approval(scheme), bundle) }
        // Go home first: launched over another app, ours would show a link back to it in the status bar.
        try simctl.call("launch", device.udid, "com.apple.springboard")
        try simctl.call("status_bar", device.udid, "override", "--time", time, "--dataNetwork", "wifi", "--wifiMode", "active",
                        "--wifiBars", "3", "--cellularMode", "active", "--cellularBars", "4", "--operatorName", "",
                        "--batteryState", "discharging", "--batteryLevel", "100")
        try simctl.call("ui", device.udid, "content_size", "large")
    }

    /// A fresh install, unless the config does without: nothing one screen saves can show up in the next, or in the next run.
    private func install() throws {
        _ = try? simctl.call("uninstall", device.udid, bundle)
        try simctl.call("install", device.udid, capture.project.product.path, timeout: 180)
        try claim()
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

    private func open(_ shot: Shot) throws {
        let environment = try clockEnvironment().sorted { $0.key < $1.key }.map { "SIMCTL_CHILD_\($0)=\($1)" }
        try simctl.runner.check(environment + ["xcrun", "simctl", "launch", "--terminate-running-process", device.udid, bundle] + shot.arguments,
                                fix: "Check that the app launches on this simulator.")
    }

    /// Lets the app save its widgets' data, places them, and goes back to the Home Screen.
    private func home(_ shot: Shot, _ poser: Poser, _ held: Held) throws {
        guard let home = shot.home, let data = device.dataPath else { return }
        let display = shot.pose.map { DuoScreen($0).display }
        if held.arranged?.locale != shot.locale || held.arranged?.screen != shot.screen {
            let first = held.arranged?.screen != shot.screen
            held.arranged = nil
            if first { try install() }
            try open(shot)
            _ = try Settling(config.capture?.settle, nil).wait(for: shot.screen, clock: capture.clock) { try simctl.screenshot(device.udid, display: display) }
            _ = try? simctl.call("terminate", device.udid, bundle)
            if first {
                let layout = try HomeScreen.layout(home, app: bundle, widgets: HomeScreen.widgets(in: capture.project.product), others: HomeScreen.apps(data))
                // An iPad's dock would add the app just opened, and the App Library.
                for key in ["SBRecentsEnabled", "SBAppLibraryInDockEnabled"] where device.isPad {
                    try simctl.call("spawn", device.udid, "defaults", "write", "com.apple.springboard", key, "-bool", "false")
                }
                try simctl.shutdown(device.udid)
                try PropertyListSerialization.data(fromPropertyList: layout, format: .binary, options: 0).write(to: HomeScreen.file(data), options: .atomic)
                held.forget()
                try restart(shot, poser)
                held.pose = shot.pose
                try show(shot.appearance, held)
            } else { try simctl.call("launch", device.udid, "com.apple.springboard") }
            held.arranged = shot
        }
        if let image = try wallpaper(shot), image != held.wallpaper {
            // The only folder it takes one from.
            let media = URL(filePath: data, directoryHint: .isDirectory).appending(path: "Media"), copy = media.appending(path: "montra-\(UUID().uuidString).\(image.pathExtension)")
            try FileManager.default.createDirectory(at: media, withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: image, to: copy)
            defer { try? FileManager.default.removeItem(at: copy) }
            let tool = try SimulatorTool.wallpaper(simctl.runner, cache: tools)
            try simctl.runner.check(["xcrun", "simctl", "spawn", device.udid, tool.path, copy.path], timeout: 90,
                                    fix: "Use a PNG or JPEG. If it still fails, this iOS version may need an update of montra: leave home.wallpaper out.")
            held.wallpaper = image
        }
        let named = Set(home.items.compactMap(\.name)), turned = try turn(shot, poser, held)
        // Before the picture, also because it takes the shadows of the names off the widgets.
        let answers = try ready(shot, home, data, held)
        try photograph(shot, turned: turned, measure: named.isEmpty ? nil : { pixels in
            guard let found = HomeScreen.measured(try measureWidgets(shot, data), width: pixels.width, height: pixels.height) else { return (named.reduce(into: [:]) { $0[$1] = [] }, [:]) }
            let boxes = UITests.Request.pixels(found.parts, of: found.size, width: pixels.width, height: pixels.height)
            return (named.reduce(into: [:]) { $0[$1] = boxes[$1] ?? [] }, found.radii.mapValues { $0 * Double(pixels.width) / found.size[0] })
        }) { pixels in
            if answers, let found = HomeScreen.measured(try measureWidgets(shot, data), width: pixels.width, height: pixels.height),
               let error = unfinished(found, shot, home, { "\($1) while \($0 == 1 ? "its" : "their") picture was taken" }) { throw error }
            let shown = HomeScreen.shown(data), missing = home.items.compactMap(\.widget).filter { !shown.contains($0) }
            if !missing.isEmpty {
                throw MontraError(.runFailed, "the Home Screen left out \(missing.joined(separator: ", "))", field: "screens.\(shot.screen).home.items",
                                  fix: "Check each widget's kind, and that it comes in that size.")
            }
            // That is only what should be on the screen. iOS can go back to another page than the first, and in every
            // language but the first the app was just open. Right-to-left languages mirror the page.
            let key = [shot.device, shot.screen, shot.appearance.rawValue, held.wallpaper?.path ?? "", "\(Locale.Language(identifier: shot.locale).characterDirection)"]
            if let first = held.homes[key], first.locale != shot.locale {
                guard pixels.difference(from: first.pixels) < 0.08 else {
                    throw MontraError(.runFailed, "the Home Screen looks nothing like the one in \(first.locale)", field: "screens.\(shot.screen).home",
                                      fix: "Capture it again. If the widgets look that different on purpose, capture this language by itself with --locales.")
                }
            } else { held.homes[key] = (shot.locale, pixels) }
        }
    }

    /// Waits until each widget shows its content on its glass: until its data arrives it shows a placeholder, and until iOS knows it a plain
    /// background. Both hold still too. Before that, gives them their settings. Returns whether SpringBoard answers.
    private func ready(_ shot: Shot, _ home: Config.Home, _ data: String, _ held: Held) throws -> Bool {
        let widgets = home.items.enumerated().filter { $0.element.widget != nil }, wanted = widgets.filter { $0.element.settings != nil }
        let mustAnswer = !wanted.isEmpty || home.items.contains { $0.name != nil }
        guard !widgets.isEmpty, mustAnswer || !held.isSilent else { return false }
        let file = HomeScreen.wanted(data)
        try? FileManager.default.removeItem(at: file)
        let size = try Pixels(png: simctl.screenshot(device.udid, display: shot.pose.map { DuoScreen($0).display }))
        func look() throws -> HomeScreen.Measured? { HomeScreen.measured(try measureWidgets(shot, data), width: size.width, height: size.height) }
        /// Looks until it is right, or the time is over.
        func look(for seconds: TimeInterval, until isRight: (HomeScreen.Measured?) -> Bool) throws -> HomeScreen.Measured? {
            let deadline = capture.clock.now() + seconds
            var found = try look()
            while !isRight(found), capture.clock.now() < deadline {
                try stop.check()
                capture.clock.sleep(0.5)
                found = try look()
            }
            return found
        }
        func drawn() throws {
            let found = try look(for: shot.settling.timeout) { $0?.isFinished ?? true }
            if let found, let error = unfinished(found, shot, home, { "still \($1) after \(Int(shot.settling.timeout)) s" }) { throw error }
            if let unclear = found?.unclear, !unclear.isEmpty, !held.isUnclear {
                held.isUnclear = true
                results.warn("montra couldn't tell whether \(call(unclear, home)) on the Home Screen of \(device.name) had drawn: look whether \(unclear.count == 1 ? "it shows" : "they show") a placeholder or a plain background. This iOS version may need an update of montra")
            }
        }
        do { _ = try look() } catch where !mustAnswer {
            try stop.check()
            held.isSilent = true
            results.warn("montra couldn't tell whether the widgets on the Home Screen of \(device.name) had drawn: look whether they show a placeholder or a plain background. This iOS version may need an update of montra")
            return false
        }
        try drawn()
        guard !wanted.isEmpty else { return true }

        func write(_ list: [[String: Any]]) throws { try JSONSerialization.data(withJSONObject: list).write(to: file, options: .atomic) }
        let extensions = HomeScreen.widgets(in: capture.project.product), items = "screens.\(shot.screen).home.items"
        try write(wanted.map { ["widget": HomeScreen.identifier($0.element, $0.offset)] })
        let intents = try look(for: 20) { found in wanted.allSatisfy { found?.intents?[HomeScreen.identifier($0.element, $0.offset)] != nil } }?.intents ?? [:]
        try write(try wanted.map { index, item in
            let field = "\(items).\(index)", identifier = HomeScreen.identifier(item, index)
            guard let own = extensions.first(where: { item.extension == nil || $0.value == item.extension }) else {
                throw MontraError(.badConfig, "only this app's widgets can get settings", field: "\(field).settings", fix: "Remove them.")
            }
            guard let intent = intents[identifier] else {
                throw MontraError(.badConfig, "the widget \"\(item.label)\" has no settings that montra can reach", field: "\(field).settings",
                                  fix: "Remove them, or give the widget an AppIntentConfiguration. An IntentConfiguration can't be set.")
            }
            return try WidgetSettings([own.key, capture.project.product]).request(item.settings!, widget: identifier, intent: intent, bundle: own.value, region: shot.region, field: field)
        })
        let came = try look(for: 60) { found in wanted.allSatisfy { found?.settings?[HomeScreen.identifier($0.element, $0.offset)] != nil } }?.settings ?? [:]
        for (index, item) in wanted {
            let result = came[HomeScreen.identifier(item, index)] ?? "failed: no answer in 60 s", field = "\(items).\(index).settings"
            if result == "set" { continue }
            if result.hasPrefix("unknown: ") {
                let setting = result.trimmingPrefix("unknown: ")
                throw MontraError(.badConfig, "the widget \"\(item.label)\" doesn't know the record it was given", field: "\(field).\(setting)",
                                  fix: "Write the id that the widget's EntityQuery finds it by, and have the app save that record when it is launched with home.arguments.")
            }
            throw MontraError(.runFailed, "the settings of the widget \"\(item.label)\" weren't taken (\(result))", field: field,
                              fix: "Run it again. If it still fails, this iOS version may need an update of montra.")
        }
        try drawn()
        return true
    }

    /// Widgets by the names or kinds the config has for them.
    private func call(_ widgets: [String], _ home: Config.Home) -> String {
        let names = home.items.enumerated().filter { widgets.contains(HomeScreen.identifier($0.element, $0.offset)) }.map { "\"\($0.element.label)\"" }
        return "the widget\(names.count == 1 ? "" : "s") \(names.joined(separator: " and "))"
    }

    /// What is wrong with widgets that aren't as they should be in a picture, or nil.
    /// - say: the sentence, from how many they are and what they did.
    private func unfinished(_ found: HomeScreen.Measured, _ shot: Shot, _ home: Config.Home, _ say: (Int, String) -> String) -> MontraError? {
        let again = "Capture it again. If the Mac is busy, raise the screen's settle.timeout. If it always fails, "
        for (widgets, what, fix) in [
            (found.waiting ?? [], "showed a placeholder", "check that the widget's timeline ends, with what the app saves when it is launched with home.arguments."),
            (found.bare ?? [], "had a plain background instead of \(found.bare?.count == 1 ? "its" : "their") glass", "this iOS version may need an update of montra."),
        ] where !widgets.isEmpty {
            let index = home.items.enumerated().first { widgets.contains(HomeScreen.identifier($0.element, $0.offset)) }?.offset ?? 0
            return MontraError(.runFailed, "\(call(widgets, home)) \(say(widgets.count, what))", field: "screens.\(shot.screen).home.items.\(index)", fix: again + fix)
        }
        return nil
    }

    /// Asks SpringBoard about the widgets.
    private func measureWidgets(_ shot: Shot, _ data: String) throws -> [HomeScreen.Measured] {
        let file = HomeScreen.measures(data), deadline = capture.clock.now() + 30
        try? FileManager.default.removeItem(at: file)
        repeat {
            try simctl.call("spawn", device.udid, "notifyutil", "-p", "org.montra.widgets")
            for _ in 0..<20 {
                if let found = (try? Data(contentsOf: file)).flatMap({ try? JSONDecoder().decode([HomeScreen.Measured].self, from: $0) }) { return found }
                capture.clock.sleep(0.1)
            }
        } while capture.clock.now() < deadline
        throw MontraError(.runFailed, "the Home Screen didn't say where its widgets are", field: "screens.\(shot.screen).home.items",
                          fix: "Run it again. If it still fails, this iOS version may need an update of montra: leave out \"name\" and \"settings\".")
    }

    private func launch(_ shot: Shot, _ poser: Poser, _ held: Held) throws {
        // The app's clock runs on: after a minute it would show another time than the status bar.
        if let shown = held.shown, shown.shot.leads(to: shot), config.clock == nil || capture.clock.now() - shown.launched < 40,
           shown.shot.appearance == shot.appearance || !held.ignoresAppearance {
            held.shown = nil // Until this one has worked.
            do { return try goOn(to: shot, from: shown, held) } catch {
                try stop.check()
                if shown.shot.appearance != shot.appearance { held.ignoresAppearance = true }
                progress("again  \(shot.path), with a launch of its own: \((error as? MontraError)?.message ?? error.localizedDescription)")
            }
        }
        held.shown = nil
        if freshInstall || !held.installed {
            held.installed = false
            try install()
            held.installed = true
        }
        let launched = capture.clock.now()
        try open(shot)
        var turned = try turn(shot, poser, held)
        if let url = shot.url {
            // Sent to an app that is still starting, it can get lost.
            let display = shot.pose.map { DuoScreen($0).display }
            _ = try shot.settling.wait(for: shot.screen, clock: capture.clock) { try simctl.screenshot(device.udid, display: display) }
            try simctl.call("openurl", device.udid, url)
            turned = false
        }
        held.shown = (shot, try photograph(shot, turned: turned), launched)
    }

    /// Takes a shot from the app as it runs, in another appearance or on another screen.
    private func goOn(to shot: Shot, from shown: (shot: Shot, pixels: Pixels, launched: TimeInterval), _ held: Held) throws {
        var settling = shot.settling
        settling.after = 0
        if shot.url != shown.shot.url, let url = shot.url {
            try simctl.call("openurl", device.udid, url)
            settling.after = settling.opened.after
            // A change of appearance goes in steps, seconds apart.
            if shot.appearance == shown.shot.appearance { settling.stableFor = settling.opened.stableFor }
        }
        held.shown = (shot, try photograph(shot, turned: false, settling: settling, before: shown.pixels), shown.launched)
    }

    /// Runs the tests that reach `shots`, once, and takes each image when its test asks.
    private func test(_ shots: [Shot], _ poser: Poser, _ held: Held) throws {
        let bundle = shots[0].isDriven ? try UITests.runner(simctl.runner, cache: tools)
            : try UITests.find(shots.compactMap(\.test), near: capture.project.product)
        (held.shown, held.installed) = (nil, false)
        try install()
        if !shots[0].isDriven {
            // The app's own test turns the device itself, even one that then never asks for an image.
            held.turned = nil
            if shots[0].orientation != nil { held.turnBack = shots[0] }
        }
        // xcodebuild installs the app under test again, which makes it another install.
        defer { try? claim(); for host in bundle.hosts { _ = try? cleanup.call("uninstall", device.udid, host) } }
        var missing = shots, errors: [String: any Error] = [:], turned = false
        let output = try UITests.run(shots, bundle, on: device, project: capture.project, runner: simctl.runner, app: clockEnvironment()) { request in
            let screen = request.screen
            guard config.screens[screen] != nil else { return "no screen \"\(screen)\" in \(Project.configPath)" }
            let wanted = shots.filter { $0.screen == screen && (request.turn == nil || $0.turn == request.turn) }
            do {
                if request.install == true { if freshInstall { try install() }; return nil }
                if request.launched == true, let first = wanted.first { turned = try turn(first, poser, held); return nil }
                if let failed = request.failed {
                    throw MontraError(.runFailed, failed.message, field: "screens.\(screen)" + (failed.field.map { ".\($0)" } ?? ""), fix: failed.fix)
                }
                for shot in wanted {
                    try show(shot.appearance, held)
                    do {
                        let now = try turn(shot, poser, held)
                        try photograph(shot, turned: now || turned, launched: false, request: request)
                        turned = false
                        missing.removeAll { $0 == shot }
                    } catch { errors[shot.path] = error }
                }
                // The test goes on as it started. montra's own says itself how it goes on.
                try show(shots[0].appearance, held)
                if request.turn == nil { _ = try turn(shots[0], poser, held) }
            } catch {
                for shot in wanted where errors[shot.path] == nil { errors[shot.path] = error }
                return (error as? MontraError)?.message ?? error.localizedDescription
            }
            return wanted.lazy.compactMap { errors[$0.path] }.first.map { ($0 as? MontraError)?.message ?? $0.localizedDescription }
        }
        try stop.check()
        guard !missing.isEmpty else {
            if let failure = UITests.failure(in: output, of: nil) { results.warn("A test failed after its images were taken: \(failure)") }
            return
        }
        throw TestFailure(shots: missing.map { shot in (shot, errors[shot.path] ?? UITests.missing(shot, output)) })
    }

    /// Has montra's own test take the steps while `simctl` records, and keeps what is worth watching of it.
    private func record(_ shot: Shot, _ poser: Poser, _ held: Held) throws {
        let bundle = try UITests.runner(simctl.runner, cache: tools), library = try SimulatorTool.recorder(simctl.runner, cache: tools)
        let folder = capture.project.generated.appending(path: "recordings/\(UUID().uuidString)"), file = folder.appending(path: "screen.mov")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        // An app is to move here. Its stills aren't.
        let motion = Switch(domain: Self.motion.domain, key: Self.motion.key, value: false)
        try set(motion, to: false, simctl)
        defer { if reduceMotion { try? set(motion, to: true, cleanup) } }
        (held.shown, held.installed) = (nil, false)
        try install()
        defer { try? claim(); for host in bundle.hosts { _ = try? cleanup.call("uninstall", device.udid, host) } }
        var environment = try clockEnvironment()
        environment["MONTRA_LOAD"] = library.path
        environment["MONTRA_RECORDER"] = folder.path
        let display = shot.pose.map { DuoScreen($0).display }, field = "screens.\(shot.screen)"
        var running: (any RunningCommand)?, taken: UITests.Request?, problem: (any Error)?
        defer { try? running?.finish(timeout: 60) }
        let output = try UITests.run([shot], bundle, on: device, project: capture.project, runner: simctl.runner, app: environment) { request in
            do {
                if request.launched == true { _ = try turn(shot, poser, held) } else if let failed = request.failed {
                    // A tap that landed elsewhere is why the next element isn't there.
                    try Self.check(Notes(folder), request.recorded ?? [], shot)
                    throw MontraError(.runFailed, failed.message, field: field + (failed.field.map { ".\($0)" } ?? ""), fix: failed.fix)
                } else if request.record == true {
                    try clear(shot, display)
                    running = try simctl.record(device.udid, display: display, to: file)
                } else if request.recorded != nil {
                    taken = request
                    try running?.finish(timeout: 120)
                }
                return nil
            } catch {
                problem = problem ?? error
                return (error as? MontraError)?.message ?? error.localizedDescription
            }
        }
        try stop.check()
        if let problem { throw problem }
        guard let taken, let events = taken.recorded, let began = running?.readyAt, events.count == shot.record?.count else { throw UITests.missing(shot, output) }
        let notes = Notes(folder)
        if !notes.isThere { results.warn("\(shot.path) has no sound, and nothing checked whether its taps reached the app: montra's library didn't load there") }
        try Self.check(notes, events, shot)
        let recipe = try recipe(shot)
        let made = try Recorder.make(file, notes: notes, steps: events, asked: shot.record ?? [], began: began, screen: taken.size, recipe: recipe, in: folder)
        if let orientation = shot.orientation, (made.width > made.height) != (orientation == .landscape) {
            throw MontraError(.runFailed, "the recording is not \(orientation.rawValue)", field: field, fix: "Check that this screen of the app supports \(orientation.rawValue).")
        }
        let raw = capture.project.raw, sha = try capture.store.add(Data(contentsOf: made.video, options: .alwaysMapped)), sound = raw.appending(path: shot.sound)
        var recording = made.recording
        if let file = made.sound {
            let sha = try capture.store.add(Data(contentsOf: file))
            try capture.store.clone(sha, to: sound)
            try capture.store.remember(recipe + "-sound", sha256: sha, details: shot.sound)
            recording.sound = shot.sound
        } else { try? FileManager.default.removeItem(at: sound) }
        try capture.store.clone(sha, to: raw.appending(path: shot.path))
        let image = RawManifest.Image(
            screen: shot.screen, locale: shot.locale, device: shot.device, appearance: shot.appearance, path: shot.path, width: made.width, height: made.height,
            sha256: sha, pixels: sha, build: fingerprint, simulator: device.name, model: device.type, runtime: device.runtime, arguments: shot.arguments, capturedAt: Date(), recording: recording)
        try capture.store.remember(recipe, sha256: sha, details: image)
        results.add(image)
        progress("done   \(shot.path), \(String(format: "%.1f", recording.duration)) s, \(recording.sound == nil ? "the app made no sound" : "with sound")")
    }

    /// Waits until there is something on the screen, without the home indicator, which a launch or a turn brings up. Not until it
    /// holds still, which an app that is worth recording may never do.
    private func clear(_ shot: Shot, _ display: Int?) throws {
        var settling = shot.settling
        settling.delay = settling.delay ?? settling.after
        let deadline = capture.clock.now() + settling.timeout
        while try settling.wait(for: shot.screen, clock: capture.clock, shoot: { try simctl.screenshot(device.udid, display: display) }).pixels.isBlank {
            guard capture.clock.now() < deadline else {
                throw MontraError(.runFailed, "still a blank screen after \(Int(settling.timeout)) s", field: "screens.\(shot.screen)",
                                  fix: "Check that the app opens this screen; raise settle.timeout if the Mac is busy.")
            }
            settling.delay = 0.25
        }
    }

    /// Whether each recorded tap and drag reached what it was for: XCTest touches whatever is on top, and says nothing. Not what was
    /// chosen from a menu, which is on top of everything.
    private static func check(_ notes: Notes, _ events: [UITests.Event], _ shot: Shot) throws {
        for (index, (event, step)) in zip(events, shot.record ?? []).enumerated() {
            guard let id = step.tap ?? step.drag, event.at != nil, let touch = notes.touch(of: event) else { continue }
            let kind = step.tap == nil ? "drag" : "tap", message: String
            switch touch.verdict {
            case .covered: message = "something covers \"\(id)\", and got its \(kind)"
            case .nothing: message = "nothing takes a \(kind) where \"\(id)\" is, so something covers it or it isn't active"
            case .reached:
                guard let target = step.to, touch.isDropCovered else { continue }
                message = "something covers \"\(target)\", where \"\(id)\" is dropped"
            }
            throw MontraError(.runFailed, message, field: "screens.\(shot.screen).record.\(index)",
                              fix: "Close what is on top first, with a step or a launch argument, and give the identifier to what is \(kind == "tap" ? "tapped" : "dragged").")
        }
    }

    /// Takes the screen as it is once it holds still, and returns what it saw. `launched`: the launch screen may still be up.
    /// - before: what the app showed before, when it was already running.
    /// - measure: says where the parts are and their corner radii, in pixels, when no UI test does.
    @discardableResult
    private func photograph(_ shot: Shot, turned: Bool, launched: Bool = true, settling asked: Settling? = nil, before: Pixels? = nil,
                            request: UITests.Request? = nil, measure: ((Pixels) throws -> (parts: [String: [Double]], radii: [String: Double]))? = nil, check: (Pixels) throws -> Void = { _ in }) throws -> Pixels {
        let display = shot.pose.map { DuoScreen($0).display }
        // Folding, turning or a fresh start can keep the home indicator up longer than a launch does.
        var settling = asked ?? shot.settling
        if turned { settling.stableFor += 2 }
        if !launched { settling.after = 0 }
        var (png, pixels) = try settling.wait(for: shot.screen, clock: capture.clock, before: before) {
            try simctl.screenshot(device.udid, display: display)
        }
        let seen = pixels
        try check(pixels)
        if let expected = shot.pose.map({ DuoScreen($0) }),
           [pixels.width, pixels.height].sorted() != [expected.width, expected.height].sorted() {
            throw MontraError(.runFailed, "the image is \(pixels.width)x\(pixels.height), not \(expected.width)x\(expected.height)",
                              fix: "Capture it again; the Duo changed pose.")
        }
        if let orientation = shot.orientation, (pixels.width > pixels.height) != (orientation == .landscape) {
            throw MontraError(.runFailed, "the image is not \(orientation.rawValue)", field: "screens.\(shot.screen)",
                              fix: "Check that this screen of the app supports \(orientation.rawValue).")
        }
        let measured = try measure?(pixels)
        let answer = try measured == nil ? request?.measured() : nil
        let parts = try measured?.parts ?? answer?.parts(width: pixels.width, height: pixels.height)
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
            simulator: device.name, model: device.type, runtime: device.runtime, arguments: shot.arguments, capturedAt: Date(),
            retake: taken == pixels.fingerprint ? nil : taken, parts: parts, radii: measured?.radii, covered: answer?.covered)
        try capture.store.remember(recipe, sha256: sha, details: image)
        results.add(image, reused: false)
        progress("done   \(shot.path)")
        return seen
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
