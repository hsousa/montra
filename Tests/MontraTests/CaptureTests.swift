import CoreGraphics
import Foundation
import ImageIO
import Testing
@testable import MontraCapture
@testable import MontraCore
@testable import MontraSimulator

/// A PNG in two colours, or one when `blank`; `shade` tells images apart.
func png(_ shade: Int, _ width: Int = 4, _ height: Int = 8, blank: Bool = false) -> Data {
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
    private var pose: [String: String] = [:]
    private var sideways: Set<String> = []
    var portraitOnly = false
    var preinstalled = false
    var stuck = false
    var failLaunches = 0
    /// Requested by the launch with this number.
    var stopAt: (launch: Int, stop: Stop)?
    private var launches = 0
    var calls: [[String]] { lock.withLock { log } }

    func run(_ command: [String], in folder: URL?, timeout: TimeInterval, stop: Stop?) throws -> CommandResult {
        try lock.withLock {
            log.append(command)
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
                return CommandResult(output: """
                { "devices": { "com.apple.CoreSimulator.SimRuntime.iOS-27-1": [
                    { "udid": "P", "name": "Phone", "state": "Shutdown",
                      "deviceTypeIdentifier": "com.apple.CoreSimulator.SimDeviceType.iPad-Pro" }, { "udid": "D", "name": "Duo", "state": "Booted" }] } }
                """)
            case "get_app_container": return CommandResult(status: preinstalled ? 0 : 2)
            case "spawn" where words[3] == "hinge": pose[words[1]] = words[4] == "0" ? "outer" : "inner"
            case "spawn" where words[3].hasPrefix("turn"):
                if words[4] == "portrait" { sideways.remove(words[1]) } else if !portraitOnly { sideways.insert(words[1]) }
            case "spawn" where words[3] == "read": return CommandResult(status: 1)
            case "launch" where words.last != "com.apple.springboard":
                launches += 1
                if let stopAt, launches == stopAt.launch { stopAt.stop.request() }
                if failLaunches > 0 { failLaunches -= 1; return CommandResult(status: 1, errors: "no") }
                shown[words[2]] = stuck ? 1 : abs(words.dropFirst(4).joined().hashValue % 60000)
            case "io":
                let size = pose[words[1]].map { $0 == "outer" ? (1398, 2034) : (2853, 2007) } ?? (4, 8)
                let turned = sideways.contains(words[1])
                try png(shown[words[1]] ?? 0, turned ? size.1 : size.0, turned ? size.0 : size.1).write(to: URL(filePath: words.last!))
            default: break
            }
            return CommandResult()
        }
    }
}

@Suite struct CaptureTests {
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
        #expect(windows.map { $0[5] } == ["read", "write", "delete"])
        // Only the simulator montra booted is shut down, and the app is gone from both.
        #expect(fake.calls.filter { $0.contains("shutdown") }.map(\.last) == ["P"])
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
        let result = try capture.run(Selection(devices: ["phone"]))
        #expect(result.captured == 1)
        #expect(result.problems.map(\.message) == ["stopped with 1 of 4 images"])
        #expect(RawManifest.load(from: capture.project.raw)?.images.count == 1)
        // Everything after the second launch is clean-up.
        let launches = fake.calls.indices.filter { fake.calls[$0].contains("launch") && fake.calls[$0].contains("-demo") }
        #expect(launches.count == 2)
        let after = fake.calls[(launches.last! + 1)...].filter { $0.starts(with: ["xcrun", "simctl"]) }
        #expect(after.map { $0[2] } == ["spawn", "uninstall", "status_bar", "spawn", "spawn", "spawn", "shutdown"])
        #expect(after.first?.last == "portrait")
        #expect(after.filter { $0.contains("delete") }.count == 3)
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
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.3) { stop.request() }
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

    @Test func keepsTheEarlierFileWhenNothingVisibleChanged() throws {
        let one = try Pixels(png: png(0x0505))
        #expect(one.looksLike(try Pixels(png: png(0x0706))))
        #expect(!one.looksLike(try Pixels(png: png(0x0508))))
        #expect(!one.looksLike(try Pixels(png: png(0x0505, 8, 4))))
        // A slight change is ignored on a few pixels only, a strong one never.
        func dotted(_ dots: Int, _ shade: Double) throws -> Pixels {
            let context = CGContext(data: nil, width: 300, height: 300, bitsPerComponent: 8, bytesPerRow: 0,
                                    space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
            context.setFillColor(CGColor(srgbRed: shade / 255, green: 0, blue: 0, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: dots, height: 1))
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
    }

    @Test func statusBarTime() {
        #expect(StatusBar.time("9:41", zone: TimeZone(secondsFromGMT: 3600)!) == "2007-01-09T08:41:00.000Z")
        #expect(StatusBar.time("noon") == "noon")
    }

    @Test func newestRuntimeWins() {
        let devices = ["iOS 27.1", "iOS 27.10", "iOS 27.3"].map { SimulatorDevice(udid: $0, name: "Phone", runtime: $0, booted: false) }
        #expect(Simctl.find("Phone", in: devices)?.runtime == "iOS 27.10")
        #expect(Simctl.find("iOS 27.1", in: devices)?.udid == "iOS 27.1")
    }
}
