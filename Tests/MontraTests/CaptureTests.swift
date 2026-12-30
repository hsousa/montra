import AVFoundation
import CoreGraphics
import Foundation
import ImageIO
import Testing
@testable import MontraCapture
@testable import MontraCompose
@testable import MontraCore
@testable import MontraReview
@testable import MontraSimulator

private final class Drawn: @unchecked Sendable {
    let lock = NSLock()
    var images: [[Int]: Data] = [:]
}
private let drawn = Drawn()

/// A PNG in two colours, or one when `blank`; `shade` tells images apart. Kept, because the Duo's size takes a while to encode.
func png(_ shade: Int, _ width: Int = 4, _ height: Int = 8, blank: Bool = false) -> Data {
    let key = [shade, width, height, blank ? 1 : 0]
    if let image = drawn.lock.withLock({ drawn.images[key] }) { return image }
    let image = draw(shade, width, height, blank: blank)
    drawn.lock.withLock { drawn.images[key] = image }
    return image
}

private func draw(_ shade: Int, _ width: Int, _ height: Int, blank: Bool) -> Data {
    let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    context.setFillColor(CGColor(srgbRed: Double(shade % 256) / 255, green: Double(shade / 256 % 256) / 255, blue: 0, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    if !blank {
        context.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height / 2))
    }
    let data = NSMutableData()
    let destination = CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil)!
    CGImageDestinationAddImage(destination, context.makeImage()!, nil)
    CGImageDestinationFinalize(destination)
    return data as Data
}

/// Time that only passes when slept.
final class FakeTime: @unchecked Sendable {
    private let lock = NSLock()
    private var time = 0.0
    var clock: Clock { Clock(now: { self.lock.withLock { self.time } }, sleep: { s in self.lock.withLock { self.time += s } }) }
}

/// Stands in for simctl: each launch shows a screen decided by its arguments.
final class FakeSimctl: CommandRunner, @unchecked Sendable {
    private let lock = NSLock()
    private var log: [[String]] = []
    private var shown: [String: Int] = [:]
    private var shades: [String: Int] = [:]
    /// Never the same for two screens, which a hash now and then is: Swift's differ in every run. A multiple of 8, for `jitter`. Call it with the lock.
    private func shade(_ screen: String) -> Int {
        if let shade = shades[screen] { return shade }
        let shade = (shades.count + 1) * 7919 % 7500 * 8
        shades[screen] = shade
        return shade
    }
    private var pose: [String: String] = [:]
    private var sideways: Set<String> = []
    var dataPath = "/none"
    var jitter = 0
    var portraitOnly = false
    var preinstalled = false
    var phone = "Phone", model = "iPad-Pro"
    var stuck = false
    var failLaunches = 0
    /// Whether the running app does nothing with a URL, or with dark mode.
    var ignoresURLs = false
    var ignoresDark = false
    var failStatusBars = 0
    /// Requested by the launch with this number.
    var stopAt: (launch: Int, stop: Stop)?
    private var launches = 0
    /// Asked at each launch, and what it said.
    var atLaunch: (() -> Int)?
    var listed: [Int] = []
    /// The screens each UI test captures.
    var tests: [String: [String]] = [:]
    /// What a test says of its parts, by screen: the end of its request.
    var parts: [String: String] = [:]
    var darkParts: String?
    /// Why montra's own runner can't get to a screen.
    var lost: [String: String] = [:]
    /// The jobs it was given.
    var jobs: [String] = []
    /// Which way up the device was when montra's own runner began a screen's steps, or an app's own test one of its screens.
    var stepped: [String] = []
    /// Runs of a test that fail before it captures anything.
    var failTests = 0
    /// What a tap reached while recording, and whether the app played something.
    var verdict = "reached", playsSound = true
    /// Whether the second is a drag, and what its end says of the target.
    var drags = false, beginning = "reached", dropped = "-"
    private var dark: Set<String> = []
    /// Simulators made and not deleted yet, by udid.
    var made: [String: String] = [:]
    /// Whether SpringBoard leaves widgets out.
    var dropsWidgets = false
    /// What montra's library in SpringBoard says of them.
    var widgets: String?
    /// The same for the next times it is asked, in order. Before `widgets`.
    var widgetsAtFirst: [String] = []
    /// What montra last asked it to set.
    var asked: [[String: Any]] = []
    var calls: [[String]] { lock.withLock { log } }

    private struct Recording: RunningCommand {
        var file: URL, readyAt = 1000.0
        func finish(timeout: TimeInterval) throws {
            guard !FileManager.default.fileExists(atPath: file.path) else { return }
            try movie([(0, 40), (2.2, 90), (6.2, 200)], to: file)
        }
    }
    func begin(_ command: [String], ready: String, timeout: TimeInterval) throws -> any RunningCommand {
        lock.withLock { log.append(command) }
        return Recording(file: URL(filePath: command.last!))
    }

    /// What montra's runner and library do when a screen is recorded: a tap 2 seconds in, one at 6.
    private func record(_ job: String, _ turn: String, _ ask: (String) throws -> Bool) throws {
        struct Job: Decodable { var environment: [String: String] }
        let notes = URL(filePath: try JSONDecoder().decode(Job.self, from: Data(job.utf8)).environment["MONTRA_RECORDER"]!)
        guard try ask("\(turn), \"record\": true") else { return }
        try Data("""
        began 0x1 1002.1 10 20 32 48 \(verdict)
        ended 0x1 1002.2 10 20 32 48 -
        began 0x1 1006.1 10 20 32 48 \(beginning)
        \(drags ? "moved 0x1 1006.15 12 24 32 48 -\nmoved 0x1 1006.3 16 40 32 48 -\nended 0x1 1008.3 16 40 32 48 \(dropped)" : "ended 0x1 1006.2 10 20 32 48 -")

        """.utf8).write(to: notes.appending(path: "touches"))
        if playsSound {
            try [Float](repeating: 0.5, count: 4800).withUnsafeBytes { Data($0) }.write(to: notes.appending(path: "sound0.pcm"))
            try Data("1002.2 4800 48000 1\n".utf8).write(to: notes.appending(path: "sound0.times"))
        }
        let events = #"[{ "from": 1002, "to": 1002.3, "at": [10, 20] }, { "from": 1006, "to": \#(drags ? 1008.4 : 1006.3), "at": [10, 20] }]"#
        _ = try ask("\(turn), \"size\": [32, 48], \"recorded\": \(events)")
    }

    func run(_ command: [String], in folder: URL?, timeout: TimeInterval, stop: Stop?) throws -> CommandResult {
        if command.contains("xcodebuild") { return try runTests(command) }
        return try lock.withLock {
            log.append(command)
            let command = Array(command.drop { $0.contains("=") }) // variables for the command
            guard command.starts(with: ["xcrun", "simctl"]) else {
                if command.contains("--show-sdk-path") { return CommandResult(output: "/sdk\n") }
                if let index = command.firstIndex(of: "-o") {
                    try Data().write(to: URL(filePath: command[index + 1]))
                    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: command[index + 1])
                }
                return CommandResult()
            }
            let words = Array(command.dropFirst(2))
            switch words[0] {
            case "list":
                let made = made.map { #", { "udid": "\#($0)", "name": "\#($1)", "state": "Shutdown", "dataPath": "\#(dataPath)", "deviceTypeIdentifier": "com.apple.CoreSimulator.SimDeviceType.iPad-Pro" }"# }.joined()
                return CommandResult(output: """
                { "devices": { "com.apple.CoreSimulator.SimRuntime.iOS-27-1": [
                    { "udid": "P", "name": "\(phone)", "state": "Shutdown", "dataPath": "\(dataPath)",
                      "deviceTypeIdentifier": "com.apple.CoreSimulator.SimDeviceType.\(model)" }, { "udid": "D", "name": "Duo", "state": "Booted" }\(made)] } }
                """)
            case "create":
                made["N\(made.count)"] = words[1]
                return CommandResult(output: "N\(made.count - 1)\n")
            case "delete": made[words[1]] = nil
            case "boot" where dropsWidgets: try? FileManager.default.removeItem(at: HomeScreen.file(dataPath))
            case "status_bar" where words[2] == "override" && failStatusBars > 0:
                failStatusBars -= 1
                return CommandResult(status: 1, errors: "no")
            case "get_app_container": return CommandResult(status: preinstalled ? 0 : 2)
            case "spawn" where words[2] == "notifyutil":
                let wanted = URL(filePath: HomeScreen.measures(dataPath).path + ".settings")
                asked = (try? JSONSerialization.jsonObject(with: Data(contentsOf: wanted)) as? [[String: Any]]) ?? []
                if let widgets = widgetsAtFirst.isEmpty ? widgets : widgetsAtFirst.removeFirst() { try Data(widgets.utf8).write(to: HomeScreen.measures(dataPath)) }
            case "spawn" where words[3] == "hinge": pose[words[1]] = words[4] == "0" ? "outer" : "inner"
            case "spawn" where words[3].hasPrefix("turn"):
                if words[4] == "portrait" { sideways.remove(words[1]) } else if !portraitOnly { sideways.insert(words[1]) }
            case "spawn" where words[3] == "read": return CommandResult(status: 1)
            case "launch" where words.last != "com.apple.springboard":
                launches += 1
                if let atLaunch { listed.append(atLaunch()) }
                if let stopAt, launches == stopAt.launch { stopAt.stop.request() }
                if failLaunches > 0 { failLaunches -= 1; return CommandResult(status: 1, errors: "no") }
                shown[words[2]] = stuck ? 1 : shade(words.dropFirst(4).joined())
            case "openurl" where !ignoresURLs: shown[words[1]] = shade(words[2])
            case "ui" where words.count == 4 && words[2] == "appearance" && !ignoresDark:
                if words[3] == "dark" { dark.insert(words[1]) } else { dark.remove(words[1]) }
            case "io":
                // As the real one does once a Duo has been unfolded.
                if words[1] == "D", !command.contains(where: { $0.hasPrefix("--display=") }) { return CommandResult(status: 22, errors: "Cannot choose between 2 displays.") }
                let size = pose[words[1]].map { $0 == "outer" ? (1398, 2034) : (2853, 2007) } ?? (4, 8)
                let turned = sideways.contains(words[1])
                try png((shown[words[1]] ?? 0) / 8 * 8 + jitter + (dark.contains(words[1]) ? 70_000 : 0), turned ? size.1 : size.0, turned ? size.0 : size.1).write(to: URL(filePath: words.last!))
            default: break
            }
            return CommandResult()
        }
    }

    /// Plays the app's side of a UI test run: asks for each image and waits for the answer.
    private func runTests(_ command: [String]) throws -> CommandResult {
        if command.contains("-version") { lock.withLock { log.append(command) }; return CommandResult(output: "Xcode 27.3\n") }
        if command.contains("build-for-testing") {
            lock.withLock { log.append(command) }
            let products = URL(filePath: command[command.firstIndex(of: "-derivedDataPath")! + 1]).appending(path: "Build/Products")
            try FileManager.default.createDirectory(at: products, withIntermediateDirectories: true)
            try Data().write(to: products.appending(path: "MontraRunner.xctestrun"))
            return CommandResult()
        }
        let fails = lock.withLock { log.append(command); defer { failTests = max(0, failTests - 1) }; return failTests > 0 }
        let folder = URL(filePath: String(command[0].trimmingPrefix("TEST_RUNNER_MONTRA_CAPTURE=")))
        let udid = String(command.first { $0.contains(",id=") }!.split(separator: "=").last!)
        var output = ""
        for test in command.filter({ $0.hasPrefix("-only-testing:") }).map({ String($0.dropFirst(14)) }) {
            let parts = test.split(separator: "/")
            if fails { output += "/T.swift:3: error: -[\(parts[0]).\(parts[1]) \(parts[2])] : no such button\n"; continue }
            let job = try String(contentsOf: folder.appending(path: "job.json"), encoding: .utf8)
            struct Job: Decodable { struct Screen: Decodable { var name, turn: String; var record: [Config.Step]? }; var screens: [Screen]; var turned: Bool? }
            let read = try JSONDecoder().decode(Job.self, from: Data(job.utf8)), driven = read.screens
            if !driven.isEmpty { lock.withLock { jobs.append(job) } }
            /// What only montra's own runner asks.
            func ask(_ screen: String, _ rest: String) throws -> Bool {
                let place = folder.appending(path: UUID().uuidString), answer = place.appendingPathExtension("answer")
                try Data("{ \"screen\": \"\(screen)\", \(rest) }".utf8).write(to: place.appendingPathExtension("request"), options: .atomic)
                while !FileManager.default.fileExists(atPath: answer.path) { Thread.sleep(forTimeInterval: 0.005) }
                return try Data(contentsOf: answer).isEmpty
            }
            for (index, item) in (tests[test]?.map { Job.Screen(name: $0, turn: "") } ?? driven).enumerated() {
                let screen = item.name, turn = "\"turn\": \"\(item.turn)\"", name = screen + item.turn
                if !driven.isEmpty {
                    if index > 0 { guard try ask(screen, "\(turn), \"install\": true") else { continue } }
                    guard try ask(screen, "\(turn), \"launched\": true") else { continue }
                } else if let turned = read.turned {
                    // As `prepareForCapture()` does.
                    lock.withLock { if !turned { sideways.remove(udid) } else if !portraitOnly { sideways.insert(udid) } }
                }
                lock.withLock { stepped.append("\(screen) \(sideways.contains(udid) ? "sideways" : "upright")") }
                if let why = lost[screen] { _ = try ask(screen, "\(turn), \"failed\": { \"field\": \"steps.0\", \"message\": \"\(why)\", \"fix\": \"Look.\" }"); continue }
                if item.record != nil {
                    // Something to see before it records.
                    lock.withLock { shown[udid] = shade(job + screen) }
                    try record(job, turn) { try ask(screen, $0) }
                    continue
                }
                lock.withLock { shown[udid] = shade(job + screen) }
                let rest = [driven.isEmpty ? nil : turn, self.parts[screen]].compactMap { $0 }.map { ", " + $0 }.joined()
                try Data((rest.isEmpty ? screen : "{ \"screen\": \"\(screen)\"\(rest) }").utf8).write(to: folder.appending(path: "\(name).request"), options: .atomic)
                let answer = folder.appending(path: "\(name).answer")
                while !FileManager.default.fileExists(atPath: answer.path) {
                    // As MontraTesting does: a part that is a point lower in dark.
                    let question = folder.appending(path: "\(name).measure")
                    if FileManager.default.fileExists(atPath: question.path) {
                        try? FileManager.default.removeItem(at: question)
                        let isDark = lock.withLock { dark.contains(udid) }
                        try Data("{ \"screen\": \"\(screen)\", \((isDark ? darkParts : nil) ?? self.parts[screen]!) }".utf8).write(to: folder.appending(path: "\(name).parts"), options: .atomic)
                    }
                    Thread.sleep(forTimeInterval: 0.005)
                }
                let problem = try String(contentsOf: answer, encoding: .utf8)
                if !problem.isEmpty { output += "/T.swift:9: error: -[\(parts[0]).\(parts[1]) \(parts[2])] : montra: \(problem)\n" }
            }
        }
        return CommandResult(status: output.isEmpty ? 0 : 65, output: output)
    }
}

@Suite(.ownThreads) struct CaptureTests {
    let root = scratch()
    let fake = FakeSimctl()

    private func capture(_ config: String = sample) throws -> Capture {
        let project = Project(root: root, config: try Project.parse(Data(config.utf8)))
        try FileManager.default.createDirectory(at: project.product, withIntermediateDirectories: true)
        try Data("app".utf8).write(to: project.product.appending(path: "App"))
        var capture = Capture(project: project, store: Store(root: root.appending(path: "store")), simctl: Simctl(runner: fake))
        capture.clock = FakeTime().clock
        capture.posePause = 0.001
        return capture
    }

    @Test func capturesEverythingThenReusesIt() throws {
        let capture = try capture()
        let first = try capture.run()
        #expect(first.problems == [])
        #expect(first.captured == 12) // 3 devices, 2 locales, 2 screens
        let manifest = try #require(RawManifest.load(from: capture.project.raw))
        #expect(manifest.images.count == 12)
        let image = try #require(manifest.images.first { $0.path == "pt-BR/duo-inner/light/result.png" })
        #expect(image.width == 2853)
        #expect(image.arguments == ["-AppleLanguages", "(pt-BR)", "-AppleLocale", "pt_BR", "-demo", "-case", "1-4"])
        // The iPad's window mode is off during the run, then as before.
        let windows = fake.calls.filter { $0.contains("SBMedusaMultitaskingEnabled") }
        #expect(windows.allSatisfy { $0.contains("P") })
        #expect(windows.map { $0[5] } == ["read", "write", "write", "delete"]) // once per language
        // Both restart for each language. Then the one montra booted is shut down, the other starts as it was, and the app is gone from both.
        #expect(fake.calls.count { $0.contains("shutdown") && $0.contains("P") } == 3)
        #expect(fake.calls.last { $0.contains("D") && ($0.contains("shutdown") || $0.contains("bootstatus")) }?.contains("bootstatus") == true)
        for udid in ["P", "D"] { #expect(fake.calls.last { $0.contains("uninstall") && $0.contains(udid) } != nil) }

        // Another checkout gets them back without a simulator.
        try FileManager.default.removeItem(at: capture.project.generated)
        try Data("newer app".utf8).write(to: capture.project.product.appending(path: "App"))
        let launches = fake.calls.count { $0.contains("launch") }
        let second = try capture.run(cached: true)
        #expect((second.captured, second.reused) == (0, 12))
        #expect(second.warnings.count == 1)
        #expect(fake.calls.count { $0.contains("launch") } == launches)
        #expect(FileManager.default.fileExists(atPath: capture.project.raw.appending(path: image.path).path))

        // Not even with the app built, or with a simulator of that name. What the store lacks does need them.
        try FileManager.default.removeItem(at: capture.project.product)
        fake.phone = "Another"
        #expect(try capture.run(cached: true).reused == 12)
        #expect(throws: MontraError.self) { try capture.run() }
        try FileManager.default.removeItem(at: capture.store.root.appending(path: "working"))
        #expect(throws: MontraError.self) { try capture.run(cached: true) }
    }

    @Test func turns() throws {
        let config = sample
            .replacing("\"phone\": {", with: "\"wide\": { \"simulator\": \"Phone\", \"orientation\": \"landscape\" }, \"phone\": {")
            .replacing("\"pose\": \"inner\"", with: "\"pose\": \"inner\", \"orientation\": \"portrait\"")
        let capture = try capture(config)
        #expect(try capture.run(Selection(locales: ["en"])).problems == [])
        let sizes = Dictionary(uniqueKeysWithValues: try #require(RawManifest.load(from: capture.project.raw)).images
            .filter { $0.screen == "home" }.map { ($0.device, [$0.width, $0.height]) })
        #expect(sizes == ["phone": [4, 8], "wide": [8, 4], "duo-outer": [1398, 2034], "duo-inner": [2007, 2853]])
        // Left as it was found.
        for udid in ["P", "D"] { #expect(fake.calls.last { $0.contains(udid) && $0.contains { $0.hasPrefix("turn") } }?.last == "portrait") }
    }

    private func count(_ word: String) -> Int { fake.calls.count { $0.contains(word) && $0.contains { $0.hasPrefix("com.example.app") || $0.hasPrefix("app://") || $0 == "install" } } }

    @Test func takesBothAppearancesInOneLaunch() throws {
        let config = sample.replacing("\"capture\"", with: "\"appearances\": [\"light\", \"dark\"], \"capture\"")
        let result = try capture(config).run(Selection(locales: ["en"], devices: ["phone"]))
        #expect((result.problems, result.captured) == ([], 4))
        #expect((count("launch"), count("install")) == (2, 2))
    }

    @Test func launchesAgainWhenTheAppIgnoresDarkMode() throws {
        fake.ignoresDark = true
        let config = sample.replacing("\"capture\"", with: "\"appearances\": [\"light\", \"dark\"], \"capture\"")
        let result = try capture(config).run(Selection(locales: ["en"], devices: ["phone"]))
        #expect(result.captured == 4)
        #expect(result.problems.count == 2) // Each pair is identical, as before.
        #expect(count("launch") == 4)
        #expect(fake.calls.count { $0.contains("shutdown") && $0.contains("P") } == 2) // It isn't set up again for that.
    }

    @Test func keepsTheInstall() throws {
        let config = sample.replacing("\"arguments\": [\"-demo\"]", with: "\"arguments\": [\"-demo\"], \"freshInstall\": false")
        #expect(try capture(config).run(Selection(devices: ["phone"])).problems == [])
        #expect((count("launch"), count("install")) == (4, 1)) // one for both languages
        // One that failed gets a new one.
        fake.failLaunches = 1
        #expect(try capture(config).run(Selection(locales: ["en"], devices: ["phone"])).problems == [])
        #expect(count("install") == 3)
    }

    private let recorded = sample.replacing("\"home\": {}", with: """
        "home": {}, "tour": { "arguments": ["-tour"], "devices": ["phone"], "record": [{ "tap": "a" }, { "tap": "b" }] }
        """)

    @Test func recordsAScreen() throws {
        let capture = try capture(recorded), raw = capture.project.raw
        let result = try capture.run(Selection(locales: ["en"], devices: ["phone"]))
        #expect((result.problems, result.captured) == ([], 3))
        let image = try #require(RawManifest.load(from: raw)?.images.first { $0.screen == "tour" }), recording = try #require(image.recording)
        #expect((image.path, image.width, image.height) == ("en/phone/light/tour.mp4", 64, 96))
        // 0.5 before the first tap, half a second between them once cut, and half a second at the end.
        #expect(recording.taps.count == 2 && abs(recording.taps[0].from - 0.5) < 0.02 && recording.taps[0].x == 20 && recording.scale == 2)
        #expect(abs(recording.duration - 1.75) < 0.2)
        #expect(recording.sound == "en/phone/light/tour.wav")
        #expect(FileManager.default.fileExists(atPath: raw.appending(path: "en/phone/light/tour.wav").path))
        #expect(try abs(Double(Movie(raw.appending(path: image.path)).times.count) / 60 - recording.duration) < 0.001)
        // The app moves while it is recorded, not in its stills, and the simulator is left as it was.
        #expect(fake.calls.filter { $0.contains("ReduceMotionEnabled") }.map { $0.last! } == ["ReduceMotionEnabled", "YES", "NO", "YES", "ReduceMotionEnabled"])
        #expect(fake.jobs[0].contains("recorder-") && fake.jobs[0].contains("MONTRA_RECORDER"))
        // Nothing of a run is left behind.
        #expect((try? FileManager.default.contentsOfDirectory(atPath: capture.project.generated.appending(path: "recordings").path)) ?? [] == [])
        // Other languages have none.
        #expect(try Plan.shots(capture.project, Selection()).filter { $0.record != nil }.map(\.path) == [image.path])
        #expect(throws: MontraError.self) { try capture.run(Selection(locales: ["pt-BR"], screens: ["tour"])) }
    }

    @Test func keepsARecordingUntilANewOneIsAskedFor() throws {
        let capture = try capture(recorded), only = Selection(screens: ["tour"])
        func recordings() -> Int { fake.calls.count { $0.contains("recordVideo") } }
        _ = try capture.run(only)
        #expect(try capture.run(only).reused == 1)
        #expect(recordings() == 1)
        // A cleaned store and a cleaned checkout each have the other.
        try FileManager.default.removeItem(at: capture.store.root.appending(path: "working"))
        #expect(try capture.run(only).reused == 1)
        #expect(try capture.run(only, retake: true).captured == 1)
        try FileManager.default.removeItem(at: capture.project.generated)
        #expect(try capture.run(only).reused == 1)
        #expect(FileManager.default.fileExists(atPath: capture.project.raw.appending(path: "en/phone/light/tour.wav").path))
        #expect(recordings() == 2)

        // Another build is worth a word, other steps a new take.
        try Data("newer app".utf8).write(to: capture.project.product.appending(path: "App"))
        #expect(try capture.run(only).warnings.first?.contains("--retake") == true)
        var other = capture
        other.project.config.screens["tour"]?.record?[1].tap = "c"
        #expect(try other.run(only).captured == 1)
        #expect(recordings() == 3)

        // One that left the config goes, with its sound.
        other.project.config.screens["tour"] = nil
        _ = try other.run(Selection(locales: ["en"], devices: ["phone"]))
        #expect(try FileManager.default.contentsOfDirectory(atPath: capture.project.raw.appending(path: "en/phone/light").path).sorted() == ["home.png", "result.png"])
    }

    @Test func takesAgainWhatAnotherModelTook() throws {
        let capture = try capture(recorded)
        for only in [Selection(screens: ["tour"]), Selection(locales: ["en"], devices: ["phone"], screens: ["home"])] {
            func model() -> String? { RawManifest.load(from: capture.project.raw)?.images.first { $0.screen == only.screens?.first }?.model }
            fake.model = "iPhone-Small"
            #expect(try capture.run(only, cached: true).captured == 1)
            #expect(try capture.run(only, cached: true).reused == 1)
            // Another model, even by the same name.
            fake.model = "iPhone-Large"
            #expect(try capture.run(only, cached: true).captured == 1)
            #expect(model() == "com.apple.CoreSimulator.SimDeviceType.iPhone-Large")
            #expect(try capture.run(only, cached: true).reused == 1)
            // The same model, by another name.
            fake.phone = "Mine"
            #expect(try capture.run(only, simulators: ["phone": ["Mine"]], cached: true).reused == 1)
            fake.phone = "Phone"
        }
    }

    @Test func aCheckoutKeepsItsRecordingWhenAnotherModelReplacedTheStores() throws {
        let capture = try capture(recorded), only = Selection(screens: ["tour"]), aside = root.appending(path: "aside")
        fake.model = "iPhone-Small"
        _ = try capture.run(only)
        let mine = RawManifest.load(from: capture.project.raw)?.images
        try FileManager.default.moveItem(at: capture.project.generated, to: aside)
        fake.model = "iPhone-Large"
        #expect(try capture.run(only).captured == 1)
        try FileManager.default.removeItem(at: capture.project.generated)
        try FileManager.default.moveItem(at: aside, to: capture.project.generated)
        fake.model = "iPhone-Small"
        #expect(try capture.run(only).reused == 1)
        #expect(RawManifest.load(from: capture.project.raw)?.images == mine)
    }

    @Test func reusesWithoutTheSimulatorAndSaysWhenItCantCompare() throws {
        let capture = try capture(recorded), only = Selection(screens: ["tour"])
        _ = try capture.run(only)
        // The one in the config isn't on this Mac.
        fake.phone = "Another"
        var result = try capture.run(only)
        #expect((result.reused, result.warnings) == (1, []))
        // Taken on one that was passed, whose model may not be the config's.
        #expect(try capture.run(only, simulators: ["phone": ["Another"]], retake: true).captured == 1)
        result = try capture.run(only)
        #expect(result.reused == 1)
        #expect(result.warnings.count == 1 && result.warnings[0].contains("\"Phone\"") && result.warnings[0].contains("Another") && result.warnings[0].contains("en/phone/light/tour.mp4"))
    }

    @Test func takesAgainWhatAnOlderVersionTook() throws {
        let capture = try capture(recorded), only = Selection(screens: ["tour"])
        _ = try capture.run(only)
        // Neither the manifest nor the store said the model.
        for file in [capture.project.raw.appending(path: "manifest.json")] + (try FileManager.default.contentsOfDirectory(at: capture.store.root.appending(path: "working"), includingPropertiesForKeys: nil)) {
            try String(contentsOf: file, encoding: .utf8).replacing(#/"model" ?: ?"[^"]*",?/#, with: "").write(to: file, atomically: true, encoding: .utf8)
        }
        #expect(RawManifest.load(from: capture.project.raw)?.images.count == 1)
        #expect(try capture.run(only).captured == 1)
        #expect(try capture.run(only).reused == 1)
    }

    @Test func saysWhenATapIsTakenByWhatIsOnTop() throws {
        fake.verdict = "covered"
        let result = try capture(recorded).run(Selection(screens: ["tour"]))
        #expect(result.problems.map(\.field) == ["screens.tour.record.0"])
        #expect(result.problems.first?.message.contains("covers \"a\"") == true)
        #expect(result.captured == 0)
    }

    @Test func aSilentRecordingHasNoSoundFile() throws {
        let capture = try capture(recorded), only = Selection(screens: ["tour"]), sound = capture.project.raw.appending(path: "en/phone/light/tour.wav")
        _ = try capture.run(only)
        fake.playsSound = false
        _ = try capture.run(only, retake: true)
        #expect(RawManifest.load(from: capture.project.raw)?.images.first?.recording?.sound == nil)
        #expect(!FileManager.default.fileExists(atPath: sound.path))
    }

    @Test func recordsADrag() throws {
        let config = recorded.replacing("{ \"tap\": \"b\" }", with: "{ \"drag\": \"b\", \"to\": \"c\" }")
        fake.drags = true
        let capture = try capture(config), only = Selection(screens: ["tour"])
        #expect(try capture.run(only).problems == [])
        let recording = try #require(RawManifest.load(from: capture.project.raw)?.images.first?.recording)
        #expect(recording.taps.count == 2 && recording.taps[0].path == nil)
        let drag = recording.taps[1], path = try #require(drag.path)
        #expect(path.map { Array($0.dropFirst()) } == [[20, 40], [24, 48], [32, 80]])
        #expect(path[0][0] == drag.from && abs(path[2][0] - drag.from - 0.2 - Recorder.drawn) < 0.005)
        #expect(abs(drag.to - drag.from - 2.2) < 0.01) // held still for two seconds, which aren't cut

        // Something lies over where it is let go, then over where it begins.
        fake.dropped = "covered"
        #expect(try capture.run(only, retake: true).problems.first?.message.hasSuffix("something covers \"c\", where \"b\" is dropped") == true)
        (fake.dropped, fake.beginning) = ("-", "nothing")
        let problem = try #require(try capture.run(only, retake: true).problems.first)
        #expect(problem.message.contains("nothing takes a drag where \"b\" is") && problem.field == "screens.tour.record.1")
    }

    @Test func choosesFromAMenuWhileRecording() throws {
        let config = recorded.replacing("{ \"tap\": \"a\" }, { \"tap\": \"b\" }", with: "{ \"tap\": \"a\", \"press\": 1 }, { \"choose\": 2 }")
        // A menu lies over the page, whatever the library makes of that.
        fake.beginning = "covered"
        let capture = try capture(config)
        #expect(try capture.run(Selection(screens: ["tour"])).problems == [])
        let taps = try #require(RawManifest.load(from: capture.project.raw)?.images.first?.recording?.taps)
        #expect(taps.count == 2 && taps.last?.x == 20 && taps.last?.path == nil)
        let job = try #require(try fake.jobs.last.map { try JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] } ?? [:])
        let steps = (job["screens"] as? [[String: Any]])?.first?["record"] as? [[String: Any]]
        #expect(steps?.first?["press"] as? Double == 1 && steps?.last?["choose"] as? Int == 2)
    }

    @Test func pressesBeforeADrag() throws {
        let config = recorded.replacing("{ \"tap\": \"b\" }", with: "{ \"drag\": \"b\", \"to\": \"c\", \"press\": 0.5 }")
        fake.drags = true
        #expect(throws: Never.self) { try capture(config).run(Selection(screens: ["tour"])) }
        let job = try #require(try fake.jobs.last.map { try JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] } ?? [:])
        let steps = (job["screens"] as? [[String: Any]])?.first?["record"] as? [[String: Any]]
        #expect(steps?.compactMap { $0["press"] as? Double } == [0.5])
    }

    @Test func exportsARecording() throws {
        let config = recorded.replacing("\"capture\"", with: """
            "exports": { "web": { "to": "web/{screen}.mp4", "poster": "web/{screen}.png", "screens": ["tour"], "taps": true, "sound": true },
                         "bare": { "to": "bare.mp4", "screens": ["tour"] } }, "capture"
            """)
        let capture = try capture(config), compose = Compose(project: capture.project, store: capture.store)
        #expect(try compose.captures() == ["en/phone/light/tour.mp4"]) // enough for `capture` to take it
        _ = try capture.run(Selection(used: compose.captures()))
        let first = try compose.export()
        #expect((first.problems, first.warnings) == ([], []))
        #expect(first.written == ["bare.mp4", "web/tour.mp4", "web/tour.png"])
        let bare = try Data(contentsOf: root.appending(path: "bare.mp4"))
        #expect(try bare == Data(contentsOf: capture.project.raw.appending(path: "en/phone/light/tour.mp4")))
        func hasSound(_ path: String) -> Bool { (try? Track.isThere(root.appending(path: path))) ?? false }
        #expect(!hasSound("bare.mp4") && hasSound("web/tour.mp4"))
        #expect(try compose.export().unchanged == 3)

        // Nothing to hear is said, not refused.
        fake.playsSound = false
        _ = try capture.run(Selection(screens: ["tour"]), retake: true)
        let silent = try compose.export(["web"])
        #expect(silent.problems == [] && silent.warnings.count == 1)

        let review = try Review(project: capture.project).run()
        #expect(review.sheets.map { URL(filePath: $0).lastPathComponent } == ["recording-en-phone-light-tour.png"])
        #expect(try String(contentsOfFile: review.page, encoding: .utf8).contains("../raw/en/phone/light/tour.mp4"))
    }

    private let urls = sample.replacing("\"home\": {}", with: "\"home\": { \"url\": \"app://home\" }, \"plain\": {}, \"trips\": { \"url\": \"app://trips\" }")

    @Test func opensScreensInOneLaunch() throws {
        let result = try capture(urls).run(Selection(locales: ["en"], devices: ["phone"]))
        #expect((result.problems, result.captured) == ([], 4))
        #expect((count("launch"), count("openurl")) == (3, 2)) // home and trips together
        // iOS would ask first. Put back as it was.
        let approvals = fake.calls.filter { $0.contains("com.apple.CoreSimulator.CoreSimulatorBridge-->app") }
        #expect(approvals.map { $0[5] } == ["read", "write", "delete"])
    }

    @Test func anOpenedScreenDoesntWaitForALaunch() {
        let common = Config.Settle(after: 5, stableFor: nil)
        #expect(Settling(common, nil).after == 5)
        #expect(Settling(common, nil).opened == (0, 1))
        #expect(Settling(common, .init(after: 3)).opened == (3, 1))
        #expect(Settling(.init(stableFor: 4), nil).opened == (0, 4))
    }

    @Test func givesAScreenItsOwnLaunchWhenItsURLDoesNothing() throws {
        fake.ignoresURLs = true
        let result = try capture(urls).run(Selection(locales: ["en"], devices: ["phone"], screens: ["home", "trips"]))
        #expect(count("launch") == 2)
        #expect(result.problems.count == 1) // the two are identical
    }

    @Test func saysWhenTheAppWontTurn() throws {
        fake.portraitOnly = true
        let config = sample.replacing("\"simulator\": \"Phone\"", with: "\"simulator\": \"Phone\", \"orientation\": \"landscape\"")
        let result = try capture(config).run(Selection(locales: ["en"], devices: ["phone"], screens: ["home"]))
        #expect(result.problems.count == 1)
        #expect(result.problems.first?.message.contains("landscape") == true)
    }

    @Test func aPartialRunKeepsTheRest() throws {
        let capture = try capture()
        _ = try capture.run(Selection(devices: ["phone"]))
        _ = try capture.run(Selection(locales: ["en"], devices: ["phone"], screens: ["home"]))
        #expect(RawManifest.load(from: capture.project.raw)?.images.count == 4)
        #expect(throws: MontraError.self) { try capture.run(Selection(locales: ["fr"])) }
    }

    @Test func stopsAndPutsTheSimulatorBack() throws {
        let capture = try capture(sample.replacing("\"simulator\": \"Phone\"", with: "\"simulator\": \"Phone\", \"orientation\": \"landscape\""))
        fake.stopAt = (2, capture.stop)
        // Written as it goes: the first image is listed when the second is on its way.
        fake.atLaunch = { [raw = capture.project.raw] in RawManifest.load(from: raw)?.images.count ?? 0 }
        let result = try capture.run(Selection(devices: ["phone"]))
        #expect(result.captured == 1)
        #expect(fake.listed == [0, 1])
        #expect(result.problems.map(\.message) == ["stopped with 1 of 4 images"])
        #expect(RawManifest.load(from: capture.project.raw)?.images.count == 1)
        // Everything after the second launch is clean-up.
        let launches = fake.calls.indices.filter { fake.calls[$0].contains("launch") && fake.calls[$0].contains("-demo") }
        #expect(launches.count == 2)
        let after = fake.calls[(launches.last! + 1)...].filter { $0.starts(with: ["xcrun", "simctl"]) }
        #expect(after.map { $0[2] } == ["spawn", "spawn", "spawn", "spawn", "spawn", "spawn", "uninstall", "status_bar", "shutdown"])
        #expect(after.first?.last == "portrait")
        #expect(after.filter { $0.contains("delete") }.count == 5)
    }

    @Test func dropsWhatLeftTheConfig() throws {
        let before = try capture()
        _ = try before.run(Selection(devices: ["phone"]))
        let smaller = try capture(sample.replacing("\"home\"", with: "\"start\""))
        _ = try smaller.run(Selection(locales: ["en"], devices: ["phone"], screens: ["start"]))
        let raw = smaller.project.raw
        #expect(RawManifest.load(from: raw)?.images.map(\.path)
            == ["en/phone/light/result.png", "en/phone/light/start.png", "pt-BR/phone/light/result.png"])
        #expect(!FileManager.default.fileExists(atPath: raw.appending(path: "en/phone/light/home.png").path))
    }

    @Test func stopsARunningCommand() throws {
        let stop = Stop()
        DispatchQueue(label: "stop").asyncAfter(deadline: .now() + 0.3) { stop.request() }
        let start = Date()
        // The shell's child has to go too, or a build would carry on.
        #expect(throws: Stop.error) {
            try ProcessRunner().stopping(at: stop).run(["sh", "-c", "sleep 47.11; true"], in: nil, timeout: 60)
        }
        #expect(Date().timeIntervalSince(start) < 5)
        var left = "?"
        for _ in 0..<20 where left != "" {
            Thread.sleep(forTimeInterval: 0.1)
            left = try ProcessRunner().run(["pgrep", "-f", "sleep 47.11"], in: nil, timeout: 5).output
        }
        #expect(left == "")
    }

    @Test func neverErasesSomebodysApp() throws {
        fake.preinstalled = true
        var capture = try capture()
        #expect(try capture.run(Selection(devices: ["phone"])).problems.count == 1)
        #expect(!fake.calls.contains { $0.contains("uninstall") || $0.contains("install") })
        #expect(fake.calls.contains { $0.contains("shutdown") })
        capture.replaceApp = true
        #expect(try capture.run(Selection(devices: ["phone"])).problems == [])
    }

    @Test func saysWhenTheEarlierImageWasKept() throws {
        let one = Selection(locales: ["en"], devices: ["phone"], screens: ["home"])
        let capture = try capture()
        func image() throws -> RawManifest.Image { try #require(RawManifest.load(from: capture.project.raw)?.images.first) }
        #expect(try capture.run(one).kept == 0)
        let first = try image()
        #expect(try capture.run(one).kept == 0) // exactly the same
        #expect(try image().retake == nil)
        fake.jitter = 1
        #expect(try capture.run(one).kept == 1)
        let second = try image()
        #expect(second.pixels == first.pixels)
        #expect(second.retake != nil && second.retake != first.pixels)
        #expect(try capture.run(one, cached: true).reused == 1)
        #expect(try image().retake == nil)
    }

    @Test func reportsAStuckApp() throws {
        fake.stuck = true
        #expect(try capture().run(Selection(locales: ["en"], devices: ["phone"])).problems.count == 1)
    }

    @Test func retriesOnce() throws {
        let one = Selection(locales: ["en"], devices: ["phone"], screens: ["home"])
        fake.failLaunches = 1
        #expect(try capture().run(one).problems == [])
        fake.failLaunches = 2
        let failed = try capture().run(one)
        #expect(failed.problems.count == 1)
        #expect(failed.captured == 0)
    }

    @Test func takesNothingFromAHalfPreparedSimulator() throws {
        fake.failStatusBars = 2 // the first shot and its retry
        let result = try capture().run(Selection(locales: ["en"], devices: ["duo-outer"]))
        #expect(result.problems.count == 1)
        #expect(result.captured == 1) // the second shot set it up again
        #expect(fake.calls.count { $0.contains("override") } == 3)
    }

    @Test func settles() throws {
        var frames = [1, 2, 3, 3, 3, 3, 3, 3, 3]
        let settling = Settling(.init(after: 0, stableFor: 1, timeout: 5, delay: nil), nil)
        let shot = try settling.wait(for: "x", clock: FakeTime().clock) { png(frames.removeFirst()) }
        #expect(shot.png == png(3))
        #expect(frames.count == 2) // 3 first seen, then 1 s of 0.25 s checks
        var count = 0
        #expect(throws: MontraError.self) { try settling.wait(for: "x", clock: FakeTime().clock) { count += 1; return png(count) } }
        let delayed = Settling(nil, .init(after: nil, stableFor: nil, timeout: nil, delay: 3))
        #expect(try delayed.wait(for: "x", clock: FakeTime().clock) { png(9) }.png == png(9))
    }

    @Test func ignoresTheLaunchScreen() throws {
        var frames = Array(repeating: png(1, blank: true), count: 12) + Array(repeating: png(2), count: 10)
        let settling = Settling(.init(after: 0, stableFor: 1, timeout: 9, delay: nil), nil)
        #expect(try settling.wait(for: "x", clock: FakeTime().clock) { frames.removeFirst() }.png == png(2))
        #expect(throws: MontraError.self) { try settling.wait(for: "x", clock: FakeTime().clock) { png(1, blank: true) } }
    }

    /// A light screen with black shapes on it, measured from the top left.
    private func screenshot(_ width: Int, _ height: Int, pill: CGRect? = nil, box: Bool = false, dot: CGPoint? = nil, dark: Bool = false) -> Data {
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: 1, y: -1)
        context.setFillColor(CGColor(gray: dark ? 0 : 0.9, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: height / 2, width: width, height: height / 4)) // or it would be blank
        context.setFillColor(CGColor(gray: 0, alpha: 1))
        if let pill {
            let radius = box ? 0 : min(pill.width, pill.height) / 2
            context.addPath(CGPath(roundedRect: pill, cornerWidth: radius, cornerHeight: radius, transform: nil))
            context.fillPath()
        }
        if let dot { context.fill(CGRect(origin: dot, size: CGSize(width: 3, height: 3))) }
        let data = NSMutableData()
        let destination = CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, context.makeImage()!, nil)
        CGImageDestinationFinalize(destination)
        return data as Data
    }

    /// Places and sizes as measured on simulators.
    @Test func findsTheDynamicIsland() throws {
        func found(_ data: Data) throws -> Bool { try Pixels(png: data).hasIsland }
        let island = CGRect(x: 415, y: 42, width: 376, height: 110)
        #expect(try found(screenshot(1206, 2622, pill: island)))
        #expect(try found(screenshot(1320, 2868, pill: CGRect(x: 472, y: 42, width: 376, height: 110))))
        #expect(try found(screenshot(2622, 1206, pill: CGRect(x: 42, y: 415, width: 110, height: 376)))) // turned
        #expect(try found(screenshot(2622, 1206, pill: CGRect(x: 2470, y: 415, width: 110, height: 376))))
        #expect(try found(screenshot(1398, 2034, pill: CGRect(x: 1199, y: 88, width: 111, height: 111)))) // the Duo's outer screen
        #expect(try found(screenshot(2034, 1398, pill: CGRect(x: 88, y: 88, width: 111, height: 111))))

        #expect(try !found(screenshot(1206, 2622)))
        #expect(try !found(screenshot(1206, 2622, dark: true)))
        #expect(try !found(screenshot(1206, 2622, dot: .zero)))
        #expect(try !found(screenshot(1206, 2622, pill: island, dot: .zero))) // hidden, so the pill is the app's
        #expect(try !found(screenshot(2622, 1206, pill: CGRect(x: 42, y: 415, width: 110, height: 376), dot: CGPoint(x: 0, y: 1203))))
        #expect(try !found(screenshot(1206, 2622, pill: island, box: true)))
        #expect(try !found(screenshot(1206, 2622, pill: island.offsetBy(dx: 60, dy: 0))))
        #expect(try !found(screenshot(1206, 2622, pill: island.insetBy(dx: -200, dy: 0))))
        #expect(try !found(screenshot(2064, 2752, pill: CGRect(x: 844, y: 42, width: 376, height: 110)))) // an iPad has none
    }

    @Test func takesAnotherPictureWhileTheIslandShows() throws {
        let clean = screenshot(1206, 2622, dot: .zero), island = screenshot(1206, 2622, pill: CGRect(x: 415, y: 42, width: 376, height: 110))
        // Coming and going, it doesn't count as movement.
        var count = 0
        let settling = Settling(.init(after: 0, stableFor: 1, timeout: 5, delay: nil), nil)
        #expect(try settling.wait(for: "x", clock: FakeTime().clock) { count += 1; return count % 2 == 1 ? island : clean }.png == clean)
        var frames = [island, island, clean]
        let delayed = Settling(nil, .init(after: nil, stableFor: nil, timeout: 2, delay: 3))
        #expect(try delayed.wait(for: "x", clock: FakeTime().clock) { frames.removeFirst() }.png == clean)
        for settling in [settling, delayed] {
            let error = #expect(throws: MontraError.self) { try settling.wait(for: "x", clock: FakeTime().clock) { island } }
            #expect(error?.message.contains("Dynamic Island") == true)
        }
    }

    /// Places and sizes as measured on simulators.
    @Test func findsTheHomeIndicator() throws {
        func found(_ data: Data) throws -> Bool { try Pixels(png: data).hasIndicator }
        func bar(_ width: Int, _ height: Int, _ length: Int, thick: Int = 15, below: Int = 24) -> CGRect {
            CGRect(x: (width - length) / 2, y: height - below - thick, width: length, height: thick)
        }
        for (width, height, length) in [(1320, 2868, 471), (2868, 1320, 738), (1398, 2034, 501), (2034, 1398, 522), (2007, 2853, 717), (2853, 2007, 735)] {
            #expect(try found(screenshot(width, height, pill: bar(width, height, length))))
            #expect(try !found(screenshot(width, height)))
        }
        #expect(try found(screenshot(2064, 2752, pill: bar(2064, 2752, 630, thick: 11, below: 15)))) // iPad
        #expect(try found(screenshot(2752, 2064, pill: bar(2752, 2064, 690, thick: 11, below: 15))))

        let phone = bar(1320, 2868, 471)
        #expect(try !found(screenshot(1320, 2868, pill: phone, box: true)))
        #expect(try !found(screenshot(1320, 2868, pill: phone.offsetBy(dx: 30, dy: 0))))
        #expect(try !found(screenshot(1320, 2868, pill: phone.offsetBy(dx: 0, dy: -30))))
        #expect(try !found(screenshot(1320, 2868, pill: phone.insetBy(dx: -200, dy: 0))))
        #expect(try !found(screenshot(1320, 2868, pill: phone.insetBy(dx: 0, dy: -20))))
    }

    @Test func waitsForTheHomeIndicatorToHide() throws {
        let clean = screenshot(1398, 2034), bar = screenshot(1398, 2034, pill: CGRect(x: 449, y: 1995, width: 501, height: 15))
        var frames = [bar, bar, clean]
        let delayed = Settling(nil, .init(after: nil, stableFor: nil, timeout: 2, delay: 3))
        #expect(try delayed.wait(for: "x", clock: FakeTime().clock) { frames.removeFirst() }.png == clean)
        // Still, so without looking for it, it would pass for a finished screen.
        for settling in [delayed, Settling(.init(after: 0, stableFor: 1, timeout: 5, delay: nil), nil)] {
            let error = #expect(throws: MontraError.self) { try settling.wait(for: "x", clock: FakeTime().clock) { bar } }
            #expect(error?.message.contains("home indicator") == true)
        }
    }

    @Test func ignoresTheLaunchScreenBesideAStatusColumn() throws {
        /// The Duo's outer screen, with the clock at 84% to 96% of the width, and the home indicator.
        func screen(app: Bool) throws -> Pixels {
            try drawing(1398, 2034) { context in
                context.fill([CGRect(x: 1172, y: 1561, width: 165, height: 473), CGRect(x: 449, y: 24, width: 502, height: 14)])
                if app { context.fill(CGRect(x: 300, y: 900, width: 400, height: 60)) }
            }
        }
        #expect(try screen(app: false).isBlank)
        #expect(try !screen(app: true).isBlank)
    }

    @Test func pointsOutALanguageWhoseWidgetsDiffer() throws {
        let home = Config.Home(items: [])
        func shot(_ locale: String) -> Shot { Shot(screen: "home", locale: locale, region: locale, device: "phone", appearance: .light, arguments: [], settling: Settling(nil, nil), home: home) }
        func image(_ locale: String) -> RawManifest.Image {
            .init(screen: "home", locale: locale, device: "phone", appearance: .light, path: shot(locale).path, width: 240, height: 480, sha256: locale, pixels: locale, build: "b", simulator: "s", runtime: "r", arguments: [], capturedAt: Date())
        }
        let unlocked = try drawing(240, 480) { $0.fill(CGRect(x: 20, y: 300, width: 200, height: 10)) }.fromAfar()
        let locked = try drawing(240, 480) { $0.fill(CGRect(x: 80, y: 300, width: 80, height: 80)) }.fromAfar()
        func odd(_ looks: [String: Pixels.Glance]) -> [String] {
            Plan.oddHomes(looks.keys.sorted().map(image), looks.keys.sorted().map(shot)) { looks[$0.locale] }
        }
        #expect(odd(["en": unlocked, "de": unlocked, "ja": unlocked]).isEmpty)
        #expect(odd(["en": unlocked]).isEmpty)
        // Whichever language is wrong, also the first.
        for wrong in ["en", "ja"] {
            var looks = ["en": unlocked, "de": unlocked, "ja": unlocked, "fr": unlocked]
            looks[wrong] = locked
            let warnings = odd(looks)
            #expect(warnings.count == 1)
            #expect(warnings.first?.contains("look at \(wrong)/phone/light/home.png:") == true)
        }
        #expect(odd(["en": unlocked, "ja": locked]).first?.contains("en/phone/light/home.png, ja/phone/light/home.png") == true)
        #expect(odd(["en": unlocked, "ar": locked]).isEmpty) // mirrored
    }

    /// White shapes on one flat colour.
    private func drawing(_ width: Int, _ height: Int, _ draw: (CGContext) -> Void) throws -> Pixels {
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        context.setFillColor(CGColor(srgbRed: 0.2, green: 0.4, blue: 0.3, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
        draw(context)
        let data = NSMutableData()
        let destination = CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, context.makeImage()!, nil)
        CGImageDestinationFinalize(destination)
        return try Pixels(png: data as Data)
    }

    @Test func keepsTheEarlierFileWhenNothingVisibleChanged() throws {
        let one = try Pixels(png: png(0x0505))
        #expect(one.looksLike(try Pixels(png: png(0x0706))))
        #expect(!one.looksLike(try Pixels(png: png(0x0508))))
        #expect(!one.looksLike(try Pixels(png: png(0x0505, 8, 4))))
        // A slight change is ignored on a few pixels only, a strong one never.
        func dotted(_ dots: Int, _ shade: Double, y: Int = 0) throws -> Pixels {
            let context = CGContext(data: nil, width: 300, height: 300, bitsPerComponent: 8, bytesPerRow: 0,
                                    space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
            context.setFillColor(CGColor(srgbRed: shade / 255, green: 0, blue: 0, alpha: 1))
            context.fill(CGRect(x: 0, y: y, width: dots, height: 1))
            let data = NSMutableData()
            let destination = CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil)!
            CGImageDestinationAddImage(destination, context.makeImage()!, nil)
            CGImageDestinationFinalize(destination)
            return try Pixels(png: data as Data)
        }
        let plain = try dotted(0, 0)
        #expect(plain.looksLike(try dotted(9, 10)))
        #expect(!plain.looksLike(try dotted(10, 10)))
        #expect(!plain.looksLike(try dotted(1, 40)))
        // In the status bar, at the top, a symbol may have moved a little.
        #expect(plain.looksLike(try dotted(100, 200, y: 298)))
        #expect(!plain.looksLike(try dotted(200, 200, y: 298)))
    }

    @Test func readsAMoment() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 3600)!
        let now = Date(timeIntervalSince1970: 1_798_000_000) // 2026-12-23
        #expect(Config.moment("2026-10-30T12:41", now: now, calendar: calendar)?.ISO8601Format() == "2026-10-30T11:41:00Z")
        #expect(Config.moment("9:41", now: now, calendar: calendar)?.ISO8601Format() == "2026-12-23T08:41:00Z")
        #expect(Config.moment("25:00", now: now, calendar: calendar) == nil)
    }

    @Test func givesTheAppItsClockAndPermissions() throws {
        let capture = try capture(sample.replacing("\"capture\": {", with: "\"clock\": \"2026-10-30T12:41\", \"capture\": { \"permissions\": [\"calendar\"],"))
        #expect(try capture.run(Selection(locales: ["en"], devices: ["duo-outer"], screens: ["home"])).problems == [])
        let moment = try #require(Config.moment("2026-10-30T12:41"))
        let launch = try #require(fake.calls.first { $0.contains("-demo") })
        #expect(launch.contains("SIMCTL_CHILD_MONTRA_CLOCK=\(Int(moment.timeIntervalSince1970))"))
        #expect(fake.calls.contains(["xcrun", "simctl", "privacy", "D", "grant", "calendar", "com.example.app"]))
        #expect(fake.calls.contains { $0.contains("status_bar") && $0.contains("12:41") })
        // The status bar follows the region, and an iPhone's day isn't shown.
        #expect(fake.calls.contains { $0.contains("AppleLocale") && $0.last == "en" })
    }

    @Test func speaksEachLanguage() throws {
        #expect(try capture().run(Selection(devices: ["phone"])).problems == [])
        #expect(fake.calls.filter { $0.contains("-array") }.map(\.last) == ["en", "pt-BR"])
        #expect(fake.calls.filter { $0.contains("boot") }.allSatisfy { $0.contains { $0.hasPrefix("SIMCTL_CHILD_DYLD_INSERT_LIBRARIES=") && $0.contains("/attention-") } })
        let boots = fake.calls.filter { $0.contains("boot") }
        #expect(boots.count == 2)
        #expect(boots.allSatisfy { $0.contains { $0.hasPrefix("SIMCTL_CHILD_MONTRA_SYSTEM_CLOCK=-") } }) // back to 2007
        // The app still sees the real date.
        #expect(fake.calls.filter { $0.contains("-demo") }.allSatisfy { $0.contains("SIMCTL_CHILD_MONTRA_CLOCK=+0") })
        // Our language is gone, and so is our clock with the last shutdown.
        #expect(fake.calls.count { $0.contains("-g") && $0.contains("delete") } == 2)
        #expect(fake.calls.last { $0.starts(with: ["xcrun", "simctl"]) }?.contains("shutdown") == true)
        #expect(fake.calls.contains { $0.contains("status_bar") && $0.contains("9:41") })
    }

    /// `sample` with a screen that takes a UI test, on a tablet held both ways, light and dark.
    private func tested() throws -> Capture {
        let capture = try capture(sample
            .replacing("\"phone\": {", with: "\"wide\": { \"simulator\": \"Phone\", \"orientation\": \"landscape\" }, \"tall\": { \"simulator\": \"Phone\", \"orientation\": \"portrait\" }, \"phone\": {")
            .replacing("\"screens\": {", with: "\"appearances\": [\"light\", \"dark\"], \"screens\": { \"sheet\": { \"test\": \"UI/Shots/testSheet\" }, \"list\": { \"test\": \"UI/Shots/testSheet\" },"))
        let plist: [String: Any] = ["TestConfigurations": [["TestTargets": [
            ["BlueprintName": "UI", "TestBundlePath": "x", "TestHostBundleIdentifier": "com.example.ui.xctrunner"]]]]]
        let products = capture.project.product.deletingLastPathComponent().deletingLastPathComponent()
        try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0).write(to: products.appending(path: "App.xctestrun"))
        fake.tests = ["UI/Shots/testSheet": ["sheet", "list"]]
        return capture
    }

    @Test func oneTestRunTakesEveryAppearance() throws {
        let capture = try tested()
        let result = try capture.run(Selection(locales: ["en"], devices: ["wide", "tall"], screens: ["sheet", "list"]))
        #expect(result.problems == [])
        #expect(result.captured == 8)
        // One run for each way up, which the device has before the test scrolls.
        #expect(fake.calls.count { $0.contains("xcodebuild") } == 2)
        #expect(fake.stepped == ["sheet upright", "list upright", "sheet sideways", "list sideways"])
        let sizes = try #require(RawManifest.load(from: capture.project.raw)).images.map { [$0.device, "\($0.width)x\($0.height)"] }
        #expect(Set(sizes) == [["wide", "8x4"], ["tall", "4x8"]])
        #expect(fake.calls.contains(["xcrun", "simctl", "uninstall", "P", "com.example.ui.xctrunner"]))
        // Nothing is left of the exchange but the log.
        #expect(try FileManager.default.contentsOfDirectory(atPath: capture.project.generated.appending(path: "tests").path).sorted() == ["en-tall.log", "en-wide.log"])
    }

    /// The test turns the device itself, so montra can't go by how it last turned it.
    @Test func aTestThatNeverCapturesLeavesTheDeviceUpright() throws {
        let capture = try tested()
        fake.tests = ["UI/Shots/testSheet": []]
        #expect(try capture.run(Selection(locales: ["en"], devices: ["wide"], screens: ["sheet"])).problems.count == 2)
        #expect(fake.calls.last { $0.contains { $0.hasPrefix("turn") } }?.last == "portrait")
    }

    @Test func aFailedTestIsRunOnceMore() throws {
        let one = Selection(locales: ["en"], devices: ["duo-outer"], screens: ["sheet"])
        let capture = try tested()
        fake.failTests = 1
        #expect(try capture.run(one).problems == [])
        fake.failTests = 2
        let failed = try capture.run(one)
        #expect(failed.problems.map(\.message) == ["light", "dark"].map { "en/duo-outer/\($0)/sheet.png: its test failed: -[UI.Shots testSheet] : no such button" })
        // A test that forgets one of its screens; the other is kept, and only the missing one is asked for again.
        fake.tests = ["UI/Shots/testSheet": ["list"]]
        let partial = try capture.run(Selection(locales: ["en"], devices: ["duo-outer"], screens: ["sheet", "list"]))
        #expect(partial.captured == 2)
        #expect(partial.problems.count == 2)
        #expect(partial.problems.allSatisfy { $0.message.contains("never asked for it") })
    }

    /// Two screens montra's own UI test reaches, next to one that is only launched.
    private func driven() throws -> Capture {
        try capture(sample.replacing("\"home\": {}", with: """
        "home": {}, "card": { "arguments": ["-open", "a"], "parts": { "card": "a.card" } },
        "sheet": { "steps": [{ "tap": "more", "optional": true }, { "scrollTo": "end" }] }
        """).replacing("\"screens\": {", with: "\"appearances\": [\"light\", \"dark\"], \"screens\": {"))
    }

    @Test func itsOwnTestTakesTheSteps() throws {
        let capture = try driven()
        fake.parts["card"] = #""size": [2, 4], "again": true, "parts": { "card": [0.5, 1, 1, 2] }"#
        let result = try capture.run(Selection(devices: ["phone"], screens: ["home", "card", "sheet"]))
        #expect((result.problems, result.captured) == ([], 12))
        // Built once, and one test run for each language.
        #expect(fake.calls.count { $0.contains("build-for-testing") } == 1)
        #expect(fake.calls.count { $0.contains("test-without-building") } == 2)
        #expect(fake.calls.contains { $0.contains("-only-testing:MontraRunner/Runner/testScreens") })
        let job = try #require(try JSONSerialization.jsonObject(with: Data(fake.jobs[0].utf8)) as? [String: Any])
        let screens = try #require(job["screens"] as? [[String: Any]])
        #expect(job["app"] as? String == "com.example.app")
        #expect(screens.map { $0["name"] as? String } == ["card", "sheet"])
        #expect(screens[0]["arguments"] as? [String] == ["-AppleLanguages", "(en)", "-AppleLocale", "en", "-demo", "-open", "a"])
        #expect(screens[0]["parts"] as? [String: String] == ["card": "a.card"])
        #expect((screens[1]["steps"] as? [[String: Any]])?.map(\.count) == [2, 1])
        // A new install for each screen: light and dark share a launch.
        #expect(fake.calls.count { $0.contains("install") } == 6)
        #expect(fake.calls.contains(["xcrun", "simctl", "uninstall", "P", "org.montra.runner.xctrunner"]))
        let images = try #require(RawManifest.load(from: capture.project.raw)).images
        #expect(images.filter { $0.screen == "card" }.allSatisfy { $0.parts == ["card": [1, 2, 2, 4]] })
        // Other steps are another image.
        #expect(try capture.run(Selection(devices: ["phone"], screens: ["sheet"]), cached: true).reused == 4)
        var changed = capture
        changed.project.config.screens["sheet"]?.steps?.removeFirst()
        #expect(try changed.run(Selection(devices: ["phone"], screens: ["sheet"]), cached: true).reused == 0)
        #expect(fake.calls.count { $0.contains("build-for-testing") } == 1)
    }

    @Test func theDeviceTurnsBeforeTheSteps() throws {
        var capture = try driven()
        let phone = try #require(capture.project.config.devices["phone"])
        for (name, orientation) in [("wide", Config.Orientation.landscape), ("tall", .portrait)] {
            capture.project.config.devices[name] = phone
            capture.project.config.devices[name]?.orientation = orientation
        }
        // The steps are taken once for each way up, and one image of each appearance after them.
        let both = try capture.run(Selection(locales: ["en"], devices: ["wide", "tall"], screens: ["card", "sheet"]))
        #expect((both.problems, both.captured) == ([], 8))
        #expect(fake.stepped == ["card upright", "sheet upright", "card sideways", "sheet sideways"])
        let sizes = try #require(RawManifest.load(from: capture.project.raw)).images.map { [$0.device, "\($0.width)x\($0.height)"] }
        #expect(Set(sizes) == [["wide", "8x4"], ["tall", "4x8"]])
        fake.stepped = []
        #expect(try capture.run(Selection(locales: ["en"], devices: ["wide"], screens: ["sheet"])).problems == [])
        #expect(fake.stepped == ["sheet sideways"])
        // An app that stays upright fails only where it should turn.
        fake.portraitOnly = true
        let upright = try capture.run(Selection(locales: ["en"], devices: ["wide", "tall"], screens: ["sheet"]))
        #expect(upright.captured == 2)
        #expect(upright.problems.map(\.message) == ["light", "dark"].map { "en/wide/\($0)/sheet.png: the screen did not turn to landscape" })
    }

    @Test func aScrollMayChangeNothing() throws {
        func image(_ screen: String, _ appearance: Config.Appearance = .light) -> RawManifest.Image {
            RawManifest.Image(screen: screen, locale: "en", device: "pad", appearance: appearance, path: shot(screen, [], nil, appearance).path, width: 1, height: 1,
                              sha256: "", pixels: "same", build: "", simulator: "", runtime: "", arguments: [], capturedAt: Date())
        }
        func shot(_ screen: String, _ arguments: [String] = ["-a"], _ steps: [Config.Step]? = nil, _ appearance: Config.Appearance = .light) -> Shot {
            Shot(screen: screen, locale: "en", region: "en", device: "pad", appearance: appearance, pose: nil, orientation: nil, arguments: arguments,
                 settling: Settling(nil, nil), test: nil, steps: steps, parts: nil, file: nil, home: nil)
        }
        var scroll = Config.Step(), tap = Config.Step()
        (scroll.scrollTo, tap.tap) = ("card", "more")
        let two = [image("top"), image("card")]
        let fine = Plan.problems(two, [shot("top"), shot("card", ["-a"], [scroll])])
        #expect((fine.problems.count, fine.warnings.count) == (0, 1))
        #expect(Plan.problems(two, [shot("top"), shot("card", ["-a"], [tap])]).problems.count == 1)
        #expect(Plan.problems(two, [shot("top"), shot("card", ["-b"], [scroll])]).problems.count == 1)
        #expect(Plan.problems([image("card"), image("card", .dark)], [shot("card", ["-a"], [scroll]), shot("card", ["-a"], [scroll], .dark)]).problems.count == 1)
    }

    @Test func partsTakeTheAppNowhereElse() throws {
        func shot(_ screen: String, _ steps: [Config.Step]? = nil, parts: [String: String]? = nil, _ arguments: [String] = ["-a"], url: String? = nil,
                  _ appearance: Config.Appearance = .light) -> Shot {
            Shot(screen: screen, locale: "en", region: "en", device: "pad", appearance: appearance, pose: nil, orientation: nil, arguments: arguments, url: url,
                 settling: Settling(nil, nil), test: nil, steps: steps, parts: parts, file: nil, home: nil)
        }
        /// How many problems and warnings these shots give when their images are all the same.
        func found(_ shots: Shot...) -> [Int] {
            let found = Plan.problems(shots.map {
                RawManifest.Image(screen: $0.screen, locale: "en", device: "pad", appearance: $0.appearance, path: $0.path, width: 1, height: 1,
                                  sha256: "", pixels: "same", build: "", simulator: "", runtime: "", arguments: [], capturedAt: Date())
            }, shots)
            return [found.problems.count, found.warnings.count]
        }
        var scroll = Config.Step(), tap = Config.Step()
        (scroll.scrollTo, tap.tap) = ("card", "more")
        let parts = ["card": "today.card"]
        #expect(found(shot("today"), shot("list", parts: parts)) == [0, 0])
        #expect(found(shot("today", [tap]), shot("list", [tap], parts: parts)) == [0, 0])
        #expect(found(shot("today"), shot("list", [scroll], parts: parts)) == [0, 1])
        // Something else was to be different.
        #expect(found(shot("today"), shot("list", [tap], parts: parts)) == [1, 0])
        #expect(found(shot("today"), shot("list", parts: parts, ["-b"])) == [1, 0])
        #expect(found(shot("today", url: "app://settings"), shot("list", parts: parts)) == [1, 0])
        #expect(found(shot("today", url: "app://settings"), shot("list", [scroll])) == [1, 0])
        #expect(found(shot("list", parts: parts), shot("list", parts: parts, ["-a"], .dark)) == [1, 0])
        #expect(found(shot("today"), shot("again")) == [1, 0])
    }

    @Test func saysWhichStepFailed() throws {
        fake.lost["card"] = "nothing there"
        let result = try driven().run(Selection(locales: ["en"], devices: ["phone"], screens: ["card", "sheet"]))
        #expect(result.captured == 2)
        #expect(result.problems.map(\.message) == ["light", "dark"].map { "en/phone/\($0)/card.png: nothing there" })
        #expect(result.problems.allSatisfy { $0.field == "screens.card.steps.0" })
        #expect(result.retry == "--screens card --devices phone")
        // Tried again by itself.
        #expect(fake.calls.count { $0.contains("test-without-building") } == 2)
        #expect(fake.jobs.last?.contains("sheet") == false)
    }

    @Test func keepsWhereTheTestSawItsParts() throws {
        let capture = try tested(), one = Selection(locales: ["en"], devices: ["tall"], screens: ["sheet", "list"])
        // The image is 4x8, so 2 pixels to a point.
        fake.parts["sheet"] = #""size": [2, 4], "parts": { "card": [0.5, 1, 1, 2.6] }"#
        #expect(try capture.run(one).problems == [])
        let images = try #require(RawManifest.load(from: capture.project.raw)).images
        #expect(images.filter { $0.screen == "sheet" }.map(\.parts) == [["card": [1, 2, 2, 5]], ["card": [1, 2, 2, 5]]])
        #expect(images.filter { $0.screen == "list" }.allSatisfy { $0.parts == nil }) // an older MontraTesting sends only the name
        // Measured again for each look.
        fake.parts["sheet"] = #""size": [2, 4], "again": true, "parts": { "card": [0.5, 1, 1, 2] }"#
        fake.darkParts = #""size": [2, 4], "again": true, "parts": { "card": [0.5, 2, 1, 2] }"#
        #expect(try capture.run(one).problems == [])
        let again = try #require(RawManifest.load(from: capture.project.raw)).images.filter { $0.screen == "sheet" }
        #expect(again.map { [$0.appearance.rawValue, "\($0.parts?["card"] ?? [])"] }.sorted { $0[0] < $1[0] } == [["dark", "[1.0, 4.0, 2.0, 4.0]"], ["light", "[1.0, 2.0, 2.0, 4.0]"]])
        fake.parts["sheet"] = #""size": [2, 4], "parts": { "card": [0.5, 3, 1, 2] }"#
        // Only a layer or export that uses it makes that a problem.
        #expect(try capture.run(one).problems == [])
        let cut = try #require(RawManifest.load(from: capture.project.raw)?.images.first { $0.screen == "sheet" })
        #expect(cut.parts == ["card": []])
        #expect(MontraError.noPart("card", in: cut, of: capture.project.config, file: "", field: "").message.contains("isn't entirely on the screen"))
    }

    @Test func saysWhenTheTestsWereNotBuilt() throws {
        let capture = try tested()
        try FileManager.default.removeItem(at: capture.project.product.deletingLastPathComponent().deletingLastPathComponent().appending(path: "App.xctestrun"))
        let result = try capture.run(Selection(locales: ["en"], devices: ["duo-outer"], screens: ["sheet"]))
        #expect(result.problems.first?.field == "app.build")
    }

    /// `sample` with a Home Screen, for an app with one widget extension.
    private func widgets(_ home: String = #""items": [{ "widget": "Next", "size": "small" }, { "app": "app" }], "arguments": ["-seed"], "wallpaper": "wall-{locale}.png""#) throws -> Capture {
        let capture = try capture(sample.replacing("\"home\": {}", with: "\"home\": { \"home\": { \(home) } }"))
        let plugin = capture.project.product.appending(path: "PlugIns/Widgets.appex")
        try FileManager.default.createDirectory(at: plugin, withIntermediateDirectories: true)
        let info: [String: Any] = ["CFBundleIdentifier": "com.example.app.widgets", "NSExtension": ["NSExtensionPointIdentifier": "com.apple.widgetkit-extension"]]
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0).write(to: plugin.appending(path: "Info.plist"))
        for locale in ["en", "pt-BR"] { try png(9).write(to: root.appending(path: "wall-\(locale).png")) }
        let data = root.appending(path: "data"), state = HomeScreen.file(data.path)
        try FileManager.default.createDirectory(at: state.deletingLastPathComponent(), withIntermediateDirectories: true)
        let before: [String: Any] = ["iconLists": [["com.apple.Maps", ["listType": "folder", "iconLists": [["com.apple.Files"]]]]], "buttonBar": ["com.apple.mobilesafari"]]
        try PropertyListSerialization.data(fromPropertyList: before, format: .binary, options: 0).write(to: state)
        fake.dataPath = data.path
        return capture
    }

    @Test func arrangesAHomeScreenOnANewSimulator() throws {
        let capture = try widgets()
        fake.made = ["OLD": "montra home 999999 Phone", "MINE": "montra home \(getpid()) Phone"]
        let result = try capture.run(Selection(devices: ["phone"], screens: ["home"]))
        #expect((result.problems, result.captured) == ([], 2))
        // Deleted afterwards, with what a killed run left; one of a run that is still going stays.
        #expect(Array(fake.made.keys) == ["MINE"])
        #expect(fake.calls.contains(["xcrun", "simctl", "create", "montra home \(getpid()) Phone", "com.apple.CoreSimulator.SimDeviceType.iPad-Pro", "com.apple.CoreSimulator.SimRuntime.iOS-27-1"]))
        // Its own simulator isn't touched, and the app gets only the Home Screen's arguments.
        #expect(!fake.calls.contains { $0.contains("P") })
        let launches = fake.calls.filter { $0.contains("launch") && $0.contains("com.example.app") }
        #expect(launches.count == 2)
        #expect(launches.allSatisfy { $0.last == "-seed" && !$0.contains("-demo") && !$0.contains("-UITesting") })
        // Once to start, once per language, once with the layout; always with the clock.
        let boots = fake.calls.filter { $0.contains("boot") }
        #expect(boots.count == 4)
        #expect(boots.allSatisfy { $0.contains { $0.hasPrefix("SIMCTL_CHILD_MONTRA_SYSTEM_CLOCK=") } })

        let state = try #require(NSDictionary(contentsOf: HomeScreen.file(fake.dataPath)))
        let pages = try #require(state["iconLists"] as? [[Any]])
        let widget = try #require(pages[0][0] as? [String: Any])
        #expect(["widgetIdentifier", "gridSize", "bundleIdentifier", "containerBundleIdentifier"].map { widget[$0] as? String } == ["Next", "small", "com.example.app.widgets", "com.example.app"])
        #expect(pages[0][1] as? String == "com.example.app")
        // Not on this page, where iOS would put them, nor on a second one, which an iPad shows as dots.
        #expect(pages.count == 1)
        #expect(state["ignored"] as? [String] == ["com.apple.Files", "com.apple.Maps"])
        #expect(state["buttonBar"] as? [String] == ["com.apple.mobilesafari", "com.apple.MobileSMS"])
        #expect(Set(HomeScreen.apps(fake.dataPath)) == ["com.example.app", "com.apple.Files", "com.apple.Maps", "com.apple.mobilesafari", "com.apple.MobileSMS"]) // for the next layout
        // The wallpaper's copy is gone.
        #expect(try FileManager.default.contentsOfDirectory(atPath: fake.dataPath + "/Media") == [])
        // Another wallpaper is another image.
        #expect(try capture.run(Selection(devices: ["phone"], screens: ["home"]), cached: true).reused == 2)
        try png(10).write(to: root.appending(path: "wall-en.png"))
        #expect(try capture.run(Selection(devices: ["phone"], screens: ["home"]), cached: true).reused == 1)
    }

    @Test func findsTheNamedWidgetsOfAHomeScreen() throws {
        let named = #""items": [{ "widget": "Next", "size": "small", "name": "one" }, { "widget": "Next", "size": "small", "name": "two" }, { "widget": "Next", "size": "small", "name": "off" }, { "widget": "Next", "size": "small", "name": "gone" }, { "widget": "Next", "size": "small" }]"#
        let capture = try widgets(named), one = Selection(locales: ["en"], devices: ["phone"], screens: ["home"])
        // The image is 4 by 8. The first screen has another shape, as the Duo's other one.
        fake.widgets = """
        [{ "size": [4, 3], "parts": { "one": [0, 0, 1, 1] }, "radii": { "one": 9 } },
         { "size": [2, 4], "parts": { "one": [0.5, 1, 1, 1], "two": [0.5, 2, 1, 1], "off": [2.5, 1, 1, 1] }, "radii": { "one": 0.25, "two": 0.25, "off": 0.25 } }]
        """
        #expect(try capture.run(one).problems == [])
        let images = try #require(RawManifest.load(from: capture.project.raw)).images
        #expect(images.count == 1)
        #expect(images.allSatisfy { $0.parts == ["one": [1, 2, 2, 2], "two": [1, 4, 2, 2], "off": [], "gone": []] })
        #expect(images.allSatisfy { $0.radii?["one"] == 0.5 })
        // Told apart by their names, in the layout and by the library, which only this Home Screen loads.
        let page = try #require((NSDictionary(contentsOf: HomeScreen.file(fake.dataPath))?["iconLists"] as? [[Any]])?.first as? [[String: Any]])
        #expect(page.prefix(4).map { $0["displayIdentifier"] as? String } == ["montra-one", "montra-two", "montra-off", "montra-gone"])
        #expect(fake.calls.contains { $0.contains("boot") && $0.contains { $0.hasPrefix("SIMCTL_CHILD_MONTRA_SPRINGBOARD=") } })
        // From the store too.
        #expect(try capture.run(one, cached: true).reused == 1)
        #expect(try #require(RawManifest.load(from: capture.project.raw)).images.allSatisfy { $0.parts?["one"] == [1, 2, 2, 2] && $0.radii?["one"] == 0.5 })

        fake.widgets = nil
        try FileManager.default.removeItem(at: HomeScreen.measures(fake.dataPath))
        #expect(try capture.run(one).problems.map(\.field) == ["screens.home.home.items"])
        // Without names it only can't tell whether they had drawn, and says so.
        let result = try widgets().run(one)
        #expect(result.problems == [])
        #expect(result.warnings.count { $0.contains("couldn't tell whether") } == 1)
        // Nor is there anything to ask without widgets.
        let calls = fake.calls.count
        #expect(try widgets(#""items": [{ "app": "app" }]"#).run(one).problems == [])
        #expect(!fake.calls.dropFirst(calls).contains { $0.contains("notifyutil") || $0.contains { $0.hasPrefix("SIMCTL_CHILD_MONTRA_SPRINGBOARD=") } })
    }

    @Test func waitsForWidgetsThatStillShowAPlaceholder() throws {
        let capture = try widgets(#""items": [{ "widget": "Next", "size": "small", "name": "one" }, { "widget": "Week", "size": "medium" }]"#)
        let one = Selection(locales: ["en"], devices: ["phone"], screens: ["home"])
        func says(_ waiting: String, _ more: String = "") -> String {
            #"[{ "size": [2, 4], "parts": { "one": [0.5, 1, 1, 1] }, "radii": { "one": 0.25 }, "waiting": [\#(waiting)]\#(more) }]"#
        }
        fake.widgets = says("")
        fake.widgetsAtFirst = [says(#""montra-one", "montra:1""#), says(#""montra:1""#)]
        let good = try capture.run(one)
        #expect((good.problems, good.warnings) == ([], []))
        #expect(fake.widgetsAtFirst.isEmpty)

        // The picture isn't taken, and each is named: by its kind when it has no name.
        fake.widgets = says(#""montra-one", "montra:1""#)
        let bad = try capture.run(one)
        #expect(bad.captured == 0)
        #expect(bad.problems.first?.message.hasSuffix(#"the widgets "one" and "Week" still showed a placeholder after 90 s"#) == true)
        #expect(bad.problems.map(\.field) == ["screens.home.home.items.0"])

        // One that goes back to it while the picture is taken: once is tried again.
        let goesBack = [says(""), says(""), says(#""montra:1""#)]
        (fake.widgets, fake.widgetsAtFirst) = (says(""), goesBack)
        #expect(try capture.run(one).problems == [])
        fake.widgetsAtFirst = goesBack + goesBack
        #expect(try capture.run(one).problems.first?.message.hasSuffix(#"the widget "Week" showed a placeholder while its picture was taken"#) == true)

        fake.widgets = says("", #", "unclear": ["montra:1"]"#)
        #expect(try capture.run(one).warnings.count { $0.contains(#"couldn't tell whether the widget "Week""#) } == 1)
    }

    @Test func waitsForWidgetsWithoutTheirGlass() throws {
        let capture = try widgets(#""items": [{ "widget": "Next", "size": "small", "name": "one" }, { "widget": "Week", "size": "medium" }]"#)
        let one = Selection(locales: ["en"], devices: ["phone"], screens: ["home"])
        func says(_ bare: String) -> String {
            #"[{ "size": [2, 4], "parts": { "one": [0.5, 1, 1, 1] }, "radii": { "one": 0.25 }, "waiting": [], "bare": [\#(bare)] }]"#
        }
        fake.widgets = says("")
        fake.widgetsAtFirst = [says(#""montra-one", "montra:1""#), says(#""montra:1""#)]
        #expect(try capture.run(one).problems == [])
        #expect(fake.widgetsAtFirst.isEmpty)

        fake.widgets = says(#""montra:1""#)
        let bad = try capture.run(one)
        #expect(bad.captured == 0)
        #expect(bad.problems.first?.message.hasSuffix(#"the widget "Week" still had a plain background instead of its glass after 90 s"#) == true)
        #expect(bad.problems.map(\.field) == ["screens.home.home.items.1"])

        let losesIt = [says(""), says(""), says(#""montra-one""#)]
        (fake.widgets, fake.widgetsAtFirst) = (says(""), losesIt + losesIt)
        #expect(try capture.run(one).problems.first?.message.hasSuffix(#"the widget "one" had a plain background instead of its glass while its picture was taken"#) == true)
    }

    /// As Xcode writes it, with only the fields that are read.
    private func writeSettings(_ product: URL) throws {
        func primitive(_ type: Int) -> String { #"{ "primitive": { "wrapper": { "typeIdentifier": \#(type) } } }"# }
        let folder = product.appending(path: "PlugIns/Widgets.appex/Metadata.appintents")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("""
        { "actions": { "Pick": { "parameters": [
            { "name": "plant", "valueType": { "entity": { "wrapper": { "typeName": "PlantEntity" } } } },
            { "name": "look", "valueType": { "linkEnumeration": { "wrapper": { "identifier": "Look" } } } },
            { "name": "count", "valueType": \(primitive(2)) }, { "name": "water", "valueType": \(primitive(1)) },
            { "name": "note", "valueType": \(primitive(0)) }, { "name": "share", "valueType": \(primitive(7)) },
            { "name": "many", "valueType": { "array": { "wrapper": {} } } }] } },
          "entities": { "PlantEntity": { "mangledTypeName": "7Widgets11PlantEntityV" } },
          "enums": [{ "identifier": "Look", "cases": [{ "identifier": "plain" }, { "identifier": "bold" }] }] }
        """.utf8).write(to: folder.appending(path: "extract.actionsdata"))
    }

    @Test func givesWidgetsTheirSettings() throws {
        let one = Selection(locales: ["en"], devices: ["phone"], screens: ["home"])
        func says(_ more: String) -> String { #"[{ "size": [2, 4], "parts": {}, "radii": {}, "waiting": [], "intents": { "montra-a": "Pick", "montra:1": "Pick" }\#(more) }]"# }
        func run(_ settings: String, _ came: String = #", "settings": { "montra-a": "set", "montra:1": "set" }"#, exists: Bool = true, in locales: Selection? = nil) throws -> CaptureResult {
            let capture = try widgets(#""items": [{ "widget": "Next", "size": "small", "name": "a", "settings": \#(settings) }, { "widget": "Next", "size": "small", "settings": { "count": 2 } }, { "widget": "Next", "size": "small" }]"#)
            if exists { try writeSettings(capture.project.product) } else { try FileManager.default.removeItem(at: capture.project.product.appending(path: "PlugIns/Widgets.appex/Metadata.appintents")) }
            fake.widgets = says(came)
            return try capture.run(locales ?? one)
        }
        #expect(try run(#"{ "plant": "cactus", "look": "bold", "count": 3, "water": true, "note": "Hi", "share": 0.5 }"#).problems == [])
        #expect(fake.asked.map { $0["widget"] as? String } == ["montra-a", "montra:1"])
        let first = try #require(fake.asked.first), values = try #require(first["values"] as? NSDictionary)
        #expect(values == ["plant": ["identifier": "cactus"], "look": "bold", "count": 3, "water": true, "note": "Hi", "share": "0.5"])
        #expect(first["find"] as? [[String: String]] == [["setting": "plant", "id": "cactus", "type": "PlantEntity", "mangled": "7Widgets11PlantEntityV", "bundle": "com.example.app.widgets"]])

        // iOS reads a decimal as the region writes it, and takes the default for one it can't read.
        #expect(try run(#"{ "share": 0.5 }"#, in: Selection(locales: ["pt-BR"], devices: ["phone"], screens: ["home"])).problems == [])
        #expect((fake.asked.first?["values"] as? [String: Any])?["share"] as? String == "0,5")

        // What is wrong is an error and not the default: before it is given, or because the widget says so.
        for (settings, field) in [(#"{ "colour": "red" }"#, "colour"), (#"{ "look": "wild" }"#, "look"), (#"{ "count": 1.5 }"#, "count"), (#"{ "count": true }"#, "count"),
                                  (#"{ "water": 1 }"#, "water"), (#"{ "note": 3 }"#, "note"), (#"{ "plant": 7 }"#, "plant"), (#"{ "many": "x" }"#, "many")] {
            let result = try run(settings)
            #expect((result.captured, result.problems.map(\.field)) == (0, ["screens.home.home.items.0.settings.\(field)"]))
        }
        let unknown = try run(#"{ "plant": "gone" }"#, #", "settings": { "montra-a": "unknown: plant", "montra:1": "set" }"#)
        #expect(unknown.problems.map(\.field) == ["screens.home.home.items.0.settings.plant"])
        #expect(try run(#"{ "plant": "cactus" }"#, #", "settings": { "montra-a": "failed: no", "montra:1": "set" }"#).problems.map(\.field) == ["screens.home.home.items.0.settings"])
        // It never answers.
        #expect(try run(#"{ "plant": "cactus" }"#, "").problems.map(\.field) == ["screens.home.home.items.0.settings"])
        // An app whose build doesn't have them.
        #expect(try run(#"{ "note": "Hi" }"#, exists: false).problems.map(\.field) == ["screens.home.home.items.0.settings"])
    }

    @Test func remembersWhichPartsABarCovers() throws {
        let capture = try capture(sample.replacing(#""home": {},"#, with: #""home": {}, "card": { "arguments": ["-open", "a"], "parts": { "card": "a.card", "top": "a.top" } },"#))
        fake.parts["card"] = #""size": [2, 4], "again": true, "covered": { "card": "the tab bar" }, "parts": { "card": [0.5, 1, 1, 2], "top": [0, 0, 1, 1] }"#
        #expect(try capture.run(Selection(locales: ["en"], devices: ["phone"], screens: ["card"])).problems == [])
        let image = try #require(RawManifest.load(from: capture.project.raw)?.images.first { $0.screen == "card" })
        #expect(image.covered == ["card": "the tab bar"])
        #expect(image.warning(ofPart: "card")?.contains("under the tab bar") == true)
        #expect(image.warning(ofPart: "top") == nil)
    }

    @Test func seesAnotherPageOfTheHomeScreen() throws {
        func page(widget: Double, words: Double = 0) throws -> Pixels {
            let context = CGContext(data: nil, width: 240, height: 480, bitsPerComponent: 8, bytesPerRow: 0,
                                    space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
            context.setFillColor(CGColor(srgbRed: 0.2, green: 0.4, blue: 0.3, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: 240, height: 480))
            context.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
            context.fill(CGRect(x: 20, y: 300, width: 200, height: widget))
            context.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1))
            for line in 0..<4 { context.fill(CGRect(x: 30, y: 310 + Double(line) * 25, width: words, height: 3)) }
            let data = NSMutableData()
            let destination = CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil)!
            CGImageDestinationAddImage(destination, context.makeImage()!, nil)
            CGImageDestinationFinalize(destination)
            return try Pixels(png: data as Data)
        }
        let first = try page(widget: 110, words: 80)
        #expect(first.difference(from: try page(widget: 110, words: 150)) < 0.08) // longer words, below what montra allows
        #expect(first.difference(from: try page(widget: 0)) > 0.15) // no widget
        #expect(first.difference(from: first) == 0)
    }

    @Test func saysWhatIsWrongWithAHomeScreen() throws {
        let one = Selection(locales: ["en"], devices: ["phone"], screens: ["home"])
        let capture = try widgets()
        try FileManager.default.removeItem(at: root.appending(path: "wall-en.png"))
        #expect(try capture.run(one).problems.map(\.field) == ["screens.home.home.wallpaper"])
        try Data("version https://git-lfs.github.com/spec/v1\n".utf8).write(to: root.appending(path: "wall-en.png"))
        #expect(try capture.run(one).problems.first?.fix.contains("git lfs pull") == true)
        fake.dropsWidgets = true
        #expect(try widgets().run(one).problems.map(\.message) == ["en/phone/light/home.png: the Home Screen left out Next"])
        let bare = try widgets()
        try FileManager.default.removeItem(at: bare.project.product.appending(path: "PlugIns"))
        #expect(try bare.run(one).problems.first?.message.contains("no widget extension") == true)
        #expect(fake.made == [:])
    }

    @Test func severalSimulatorsShareTheLanguages() throws {
        let config = try Project.parse(Data(sample.utf8))
        let project = Project(root: root, config: config)
        let lanes = try Plan.lanes(config, Plan.shots(project, Selection()), simulators: ["duo-outer": ["A", "B"], "duo-inner": ["A", "B"], "phone": ["P", "Q", "R"]])
        let split = Dictionary(uniqueKeysWithValues: lanes.map { ($0.simulator, Set($0.shots.map { "\($0.locale) \($0.device)" })) })
        #expect(split == ["A": ["en duo-inner", "en duo-outer"], "B": ["pt-BR duo-inner", "pt-BR duo-outer"], "P": ["en phone"], "Q": ["pt-BR phone"]])
    }

    @Test func takesOnlyWhatTheSlidesShow() throws {
        let project = Project(root: root, config: try Project.parse(Data(sample.replacing("\"screens\"", with: "\"appearances\": [\"light\", \"dark\"], \"screens\"").utf8)))
        let used: Set = ["en/phone/dark/home.png", "pt-BR/phone/dark/home.png", "en/duo-outer/light/home.png"]
        func paths(_ selection: Selection) throws -> Set<String> { Set(try Plan.shots(project, selection).map(\.path)) }
        #expect(try paths(.init(used: used)) == used)
        #expect(try paths(.init(locales: ["en"], devices: ["phone"], used: used)) == ["en/phone/dark/home.png"])
        #expect(try paths(.init(screens: ["home"], used: used)) == used)
        // Not on any slide yet.
        #expect(try paths(.init(locales: ["en"], devices: ["phone"], screens: ["result"], used: used)) == ["en/phone/light/result.png", "en/phone/dark/result.png"])
        #expect(throws: MontraError.self) { try paths(.init(devices: ["duo-inner"], used: used)) }
    }

    @Test func copiesWhatSomethingElseCaptured() throws {
        let capture = try capture(sample.replacing("\"home\": {}", with: "\"home\": { \"file\": \"own/{locale}-{device}-{appearance}.png\" }"))
        let folder = root.appending(path: "own")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try png(7).write(to: folder.appending(path: "en-phone-light.png"))
        try Data("GIF89a".utf8).write(to: folder.appending(path: "en-duo-outer-light.png"))
        let used: Set = ["en/phone/light/home.png"]
        let result = try capture.run(Selection(used: used))
        #expect((result.captured, result.copied, result.problems, result.warnings) == (0, 1, [], []))
        #expect(fake.calls.isEmpty) // no build, no simulator
        let image = try #require(RawManifest.load(from: capture.project.raw)?.images.first)
        #expect([image.path, image.source] == ["en/phone/light/home.png", "own/en-phone-light.png"])
        #expect(try Data(contentsOf: capture.project.raw.appending(path: image.path)) == png(7))
        // Missing for a slide, and only missing.
        #expect(try capture.run(Selection(used: used.union(["pt-BR/phone/light/home.png"]))).problems.map(\.file) == ["own/pt-BR-phone-light.png"])
        let all = try capture.run(Selection(locales: ["pt-BR"], devices: ["phone"]))
        #expect((all.captured, all.copied, all.problems.count, all.warnings.count) == (1, 0, 0, 1))
        #expect(try capture.run(Selection(locales: ["en"], devices: ["duo-outer"], screens: ["home"])).problems.map(\.message) == ["not a PNG"])
        try Data("version https://git-lfs.github.com/spec/v1\n".utf8).write(to: folder.appending(path: "en-duo-outer-light.png"))
        #expect(try capture.run(Selection(locales: ["en"], devices: ["duo-outer"], screens: ["home"])).problems.first?.fix.contains("git lfs pull") == true)
    }

    @Test func newestRuntimeWins() {
        let devices = ["iOS 27.1", "iOS 27.10", "iOS 27.3"].map { SimulatorDevice(udid: $0, name: "Phone", runtime: $0, booted: false) }
        #expect(Simctl.find("Phone", in: devices)?.runtime == "iOS 27.10")
        #expect(Simctl.find("iOS 27.1", in: devices)?.udid == "iOS 27.1")
        #expect(Simctl.find("Phone", ios: "27.1", in: devices)?.runtime == "iOS 27.1") // and not 27.10
        #expect(Simctl.find("Phone", ios: "27", in: devices)?.runtime == "iOS 27.10")
        #expect(Simctl.find("Phone", ios: "26", in: devices) == nil)
        #expect(Capture.mix(devices)?.contains("iOS 27.10") == true)
        #expect(Capture.mix([devices[0], devices[0]]) == nil)
    }

    @Test func putsBackWhatAKilledRunLeft() throws {
        let capture = try capture(), one = Selection(locales: ["en"], devices: ["duo-outer"], screens: ["home"])
        func warned() -> Bool { capture.doctor().contains { $0.level == .warning && $0.message.contains("killed") } }
        #expect(!warned())
        // It found the Duo shut down, dark and in Portuguese, and was killed with it running.
        try Changed(booted: false, settings: [.init(domain: "-g", key: "AppleLocale", value: "pt_PT")], looks: ["appearance": "dark"]).save(capture.store, "D")
        #expect(warned())
        #expect(try capture.run(one).problems == [])
        #expect(!warned())
        #expect(fake.calls.last { $0.contains("AppleLocale") }?.last == "pt_PT")
        #expect(fake.calls.last { $0.contains("AppleLanguages") }?.contains("delete") == true) // not in the record: read now
        #expect(fake.calls.last { $0.contains("appearance") }?.last == "dark")
        #expect(fake.calls.last { $0.starts(with: ["xcrun", "simctl"]) && !$0.contains("list") } == ["xcrun", "simctl", "shutdown", "D"])
        // The next one finds nothing to put back but what it reads itself.
        #expect(Changed.load(capture.store, "D") == nil)
    }

    @Test func doctorKnowsWhatCaptureWillRefuse() throws {
        let capture = try capture()
        func refusals() -> [String] { capture.doctor().filter { $0.level == .problem }.map(\.message) }
        #expect(refusals() == [])
        let data = root.appending(path: "device"), container = data.appending(path: "Containers/Data/Application/ABC")
        try FileManager.default.createDirectory(at: container, withIntermediateDirectories: true)
        #expect((["MCMMetadataIdentifier": "com.example.app"] as NSDictionary).write(to: container.appending(path: ".com.apple.mobile_container_manager.metadata.plist"), atomically: true))
        fake.dataPath = data.path
        #expect(refusals().count == 1)
        #expect(refusals().first?.contains("already installed on Phone") == true)
        var replacing = capture
        replacing.replaceApp = true
        #expect(!replacing.doctor().contains { $0.level == .problem })
        // One montra left behind is fine.
        let ours = capture.store.root.appending(path: "installed/P-com.example.app")
        try FileManager.default.createDirectory(at: ours.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data((container.path + "\n").utf8).write(to: ours)
        #expect(refusals() == [])
    }
}

extension Track {
    /// Whether a video has sound in it.
    static func isThere(_ file: URL) throws -> Bool {
        nonisolated(unsafe) var found = false
        let done = DispatchSemaphore(value: 0)
        AVURLAsset(url: file).loadTracks(withMediaType: .audio) { tracks, _ in found = tracks?.isEmpty == false; done.signal() }
        done.wait()
        return found
    }
}
