import Foundation
import MontraCore
import MontraSimulator

/// Runs UI tests, the app's or montra's own, and answers them when they ask for an image. The other side is MontraTesting,
/// and for montra's own test `Resources/runner.swift.txt`.
enum UITests {
    /// A build made with `build-for-testing`.
    struct Bundle {
        var file: URL
        /// The apps the tests run in.
        var hosts: [String]
    }

    /// montra's own UI test, which can drive any app. Built once per source and Xcode, in seconds.
    static func runner(_ runner: any CommandRunner, cache: URL) throws -> Bundle {
        // Two simulators can need it at the same moment.
        try building.withLock {
            let files = ["MontraRunner.xcodeproj/project.pbxproj": Data(PackageResources.runner_pbxproj_txt),
                         "Sources/Runner.swift": Data(PackageResources.runner_swift_txt), "Sources/Testing.swift": Data(PackageResources.testing_swift_txt)]
            let xcode = try runner.check(["xcodebuild", "-version"], timeout: 600, fix: "Install Xcode and open it once.")
            let key = Fingerprint.of(files.sorted { $0.key < $1.key }.reduce(into: Data(xcode.utf8)) { $0 += $1.value }).prefix(16)
            let made = cache.appending(path: "runner-\(key)")
            func bundle() -> Bundle? {
                ((try? FileManager.default.contentsOfDirectory(at: made, includingPropertiesForKeys: nil)) ?? []).first { $0.pathExtension == "xctestrun" }
                    .map { Bundle(file: $0, hosts: ["org.montra.runner.xctrunner"]) }
            }
            if let bundle = bundle() { return bundle }
            progress("build  montra's UI test runner, once for this Xcode")
            let folder = cache.appending(path: UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: folder) }
            for (path, data) in files {
                let file = folder.appending(path: path)
                try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                try data.write(to: file)
            }
            try runner.check(["xcodebuild", "build-for-testing", "-quiet", "-project", folder.appending(path: "MontraRunner.xcodeproj").path, "-scheme", "MontraRunner",
                              "-destination", "generic/platform=iOS Simulator", "-derivedDataPath", folder.appending(path: "dd").path,
                              "ARCHS=arm64", "COMPILER_INDEX_STORE_ENABLE=NO"], timeout: 7200, fix: "Install Xcode with the iOS platform. If it is, this Xcode may need an update of montra.")
            // Another run of montra may have been first.
            _ = rename(folder.appending(path: "dd/Build/Products").path, made.path)
            guard let bundle = bundle() else { throw MontraError(.runFailed, "the UI test runner wasn't built", file: made.path, fix: "Delete that folder and run it again.") }
            return bundle
        }
    }
    private static let building = NSLock()

    /// The newest `.xctestrun` next to the built app with every target the tests name.
    static func find(_ tests: [String], near product: URL) throws -> Bundle {
        // Products/Debug-iphonesimulator/My.app and Products/My_iphonesimulator27.1-arm64.xctestrun
        let folder = product.deletingLastPathComponent().deletingLastPathComponent().resolvingSymlinksInPath()
        let files = ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? [])
            .filter { $0.pathExtension == "xctestrun" }
        func date(_ url: URL) -> Date { (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast }
        let wanted = Set(tests.map { String($0.prefix { $0 != "/" }) })
        for file in files.sorted(by: { date($0) > date($1) }) {
            guard let plist = try? PropertyListSerialization.propertyList(from: Data(contentsOf: file), format: nil) else { continue }
            let targets = hosts(in: plist, named: nil)
            if wanted.isSubset(of: targets.keys) { return Bundle(file: file, hosts: wanted.sorted().compactMap { targets[$0] ?? nil }) }
        }
        throw MontraError(.missing, "no built tests for \(wanted.sorted().joined(separator: ", "))", file: folder.path, field: "app.build",
                          fix: "Have app.build run `xcodebuild build-for-testing` with a scheme that includes them.")
    }

    /// Test targets and the bundle id of the app each runs in. The file's layout depends on whether it has test plans.
    private static func hosts(in plist: Any, named key: String?) -> [String: String?] {
        if let list = plist as? [Any] { return list.reduce(into: [:]) { $0.merge(hosts(in: $1, named: nil)) { $1 } } }
        guard let item = plist as? [String: Any] else { return [:] }
        if item["TestBundlePath"] != nil, let name = item["BlueprintName"] as? String ?? key {
            return [name: item["TestHostBundleIdentifier"] as? String]
        }
        return item.reduce(into: [:]) { $0.merge(hosts(in: $1.value, named: $1.key)) { $1 } }
    }

    /// How long a recording goes on after its last step, to see what comes of it.
    static let after = 3.0
    /// One step of a recording: seconds since the Mac started, and the middle of what was tapped, in points.
    struct Event: Decodable, Equatable { var from, to: Double; var at: [Double]? }

    /// What a test asks for. `size` is of the screen, and like `parts` in points.
    struct Request: Decodable {
        var screen: String
        var size: [Double] = []
        var parts: [String: [Double]] = [:]
        /// The parts that a bar covers in some places, and which bar. None from an older MontraTesting.
        var covered: [String: String]?
        var again: Bool?
        /// The file it came in, without its extension.
        var place: URL?
        struct Failure: Decodable { var field: String?; var message, fix: String }
        /// From montra's own test: which way up it is about (`Shot.turn`), and to install the app anew, to turn the device
        /// now that the app is open, or that it couldn't get to the screen.
        var turn: String?
        var install, launched: Bool?
        /// To record from now on, and what it did until now.
        var record: Bool?
        var recorded: [Event]?
        var failed: Failure?
        private enum CodingKeys: String, CodingKey { case screen, size, parts, covered, again, turn, install, launched, record, recorded, failed }

        init(from decoder: any Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            screen = try values.decode(String.self, forKey: .screen)
            size = try values.decodeIfPresent([Double].self, forKey: .size) ?? []
            parts = try values.decodeIfPresent([String: [Double]].self, forKey: .parts) ?? [:]
            covered = try values.decodeIfPresent([String: String].self, forKey: .covered)
            again = try values.decodeIfPresent(Bool.self, forKey: .again)
            turn = try values.decodeIfPresent(String.self, forKey: .turn)
            install = try values.decodeIfPresent(Bool.self, forKey: .install)
            launched = try values.decodeIfPresent(Bool.self, forKey: .launched)
            record = try values.decodeIfPresent(Bool.self, forKey: .record)
            recorded = try values.decodeIfPresent([Event].self, forKey: .recorded)
            failed = try values.decodeIfPresent(Failure.self, forKey: .failed)
        }

        /// The parts as they are now: another appearance or orientation can move them.
        func measured() throws -> Request {
            guard again == true, !parts.isEmpty, let place else { return self }
            let answer = place.appendingPathExtension("parts")
            try Data().write(to: place.appendingPathExtension("measure"))
            for _ in 0..<1200 {
                if let data = try? Data(contentsOf: answer) {
                    try? FileManager.default.removeItem(at: answer)
                    return Request(data)
                }
                Thread.sleep(forTimeInterval: 0.05)
            }
            throw MontraError(.runFailed, "the test didn't say where its parts are", field: "screens.\(screen)", fix: "Run it again. If it keeps failing, see .montra/tests.")
        }

        init(_ data: Data) {
            // An older MontraTesting sends only the name.
            self = (try? JSONDecoder().decode(Request.self, from: data)) ?? Request(screen: String(decoding: data, as: UTF8.self))
        }
        private init(screen: String) { self.screen = screen }

        /// The parts in an image's pixels, empty for one that isn't entirely on the screen: whether that matters depends
        /// on what uses it. nil when an older MontraTesting measured them before the screen turned.
        func parts(width: Int, height: Int) throws -> [String: [Double]]? {
            guard !parts.isEmpty, size.count == 2, size.allSatisfy({ $0 > 0 }) else { return nil }
            guard (size[0] > size[1]) == (width > height) else {
                guard again == true else { return nil }
                throw MontraError(.runFailed, "the test saw the screen the other way up, so its parts can't be placed", field: "screens.\(screen)",
                                  fix: "If it is the app's own test, build it with this montra's MontraTesting. Otherwise run it again.")
            }
            return Self.pixels(parts, of: size, width: width, height: height)
        }

        /// Boxes in points of a screen, in an image's pixels; empty for one that isn't entirely on it.
        static func pixels(_ parts: [String: [Double]], of size: [Double], width: Int, height: Int) -> [String: [Double]] {
            let across = Double(width) / size[0], down = Double(height) / size[1]
            return parts.mapValues { box in
                guard box.count == 4 else { return box }
                let left = (box[0] * across).rounded(), top = (box[1] * down).rounded()
                let right = ((box[0] + box[2]) * across).rounded(), bottom = ((box[1] + box[3]) * down).rounded()
                guard left >= 0, top >= 0, right <= Double(width), bottom <= Double(height), right > left, bottom > top else {
                    return []
                }
                return [left, top, right - left, bottom - top]
            }
        }
    }

    private struct Job: Encodable {
        struct Screen: Encodable { var name, turn: String; var arguments: [String]; var steps: [Config.Step]; var parts: [String: String]; var record: [Config.Step]?; var after: Double? }
        var arguments: [String]
        var environment: [String: String]
        /// For the app's own test, which turns the device before it opens the app.
        var turned: Bool
        // For montra's own test.
        var app: String
        var screens: [Screen] = []
    }

    /// Runs the tests of `shots` once and returns what xcodebuild wrote. `answer` gets the name a test asks for, and
    /// returns what went wrong, if anything.
    static func run(_ shots: [Shot], _ bundle: Bundle, on device: SimulatorDevice, project: Project, runner: any CommandRunner,
                    app environment: [String: String], answer: (Request) -> String?) throws -> String {
        let name = [shots[0].locale, shots[0].device].joined(separator: "-")
        // Not the system's temporary folder: what is left after a crash stays where people look.
        let folder = project.generated.appending(path: "tests/\(UUID().uuidString)")
        let exchange = folder.appending(path: "exchange")
        try FileManager.default.createDirectory(at: exchange, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        var job = Job(arguments: shots[0].arguments, environment: environment, turned: shots[0].isTurned, app: project.config.app.bundleId)
        for shot in shots where shot.isDriven && !job.screens.contains(where: { $0.name == shot.screen && $0.turn == shot.turn }) {
            job.screens.append(.init(name: shot.screen, turn: shot.turn, arguments: shot.arguments, steps: shot.steps ?? [], parts: shot.parts ?? [:],
                                     record: shot.record, after: shot.record == nil ? nil : after))
        }
        try JSON.encoder().encode(job).write(to: exchange.appending(path: "job.json"))

        var tests: [String] = []
        for test in shots.compactMap(\.test) where !tests.contains(test) { tests.append(test) }
        if job.screens.isEmpty { progress("tests  \(name): \(tests.count)") } else {
            tests = ["MontraRunner/Runner/testScreens"]
            let names = job.screens.map(\.name)
            progress("\(shots[0].record == nil ? "steps " : "record") \(name): \(names.enumerated().filter { names.firstIndex(of: $1) == $0 }.map(\.element).joined(separator: ", "))")
        }
        let command = ["TEST_RUNNER_MONTRA_CAPTURE=\(exchange.path)", "xcodebuild", "test-without-building", "-xctestrun", bundle.file.path,
                       "-destination", "platform=iOS Simulator,id=\(device.udid)", "-derivedDataPath", folder.appending(path: "dd").path,
                       "-parallel-testing-enabled", "NO", "-collect-test-diagnostics", "never"] + tests.map { "-only-testing:\($0)" }
        let finished = Finished()
        Thread.detachNewThread { finished.set(Result { try runner.run(command, in: project.root, timeout: 7200) }) }
        while !finished.wait(0.05) {
            for file in (try? FileManager.default.contentsOfDirectory(at: exchange, includingPropertiesForKeys: nil)) ?? [] where file.pathExtension == "request" {
                var request = Request((try? Data(contentsOf: file)) ?? Data())
                request.place = file.deletingPathExtension()
                try? FileManager.default.removeItem(at: file)
                let problem = answer(request) ?? ""
                try Data(problem.utf8).write(to: file.deletingPathExtension().appendingPathExtension("answer"), options: .atomic)
            }
        }
        let result = try finished.result!.get()
        let output = result.output + result.errors
        let log = project.generated.appending(path: "tests/\(name).log")
        try? Data(output.utf8).write(to: log)
        return output
    }

    /// The first failure in xcodebuild's output, of one test or of any.
    static func failure(in output: String, of test: String?) -> String? {
        let method = test.map { " " + ($0.split(separator: "/").last ?? "") + "]" }
        return output.split(separator: "\n").first { $0.contains(": error: ") && (method == nil || $0.contains(method!)) }
            .map { String($0[($0.range(of: ": error: ")!.upperBound)...]) }
    }

    /// Why a screen wasn't captured, when the capture itself didn't fail.
    static func missing(_ shot: Shot, _ output: String) -> MontraError {
        if shot.isDriven {
            let failure = failure(in: output, of: nil).map { ": \($0)" } ?? ""
            return MontraError(.runFailed, "the UI test runner stopped before it\(failure)", field: "screens.\(shot.screen)", fix: "Run it again. The whole output is in .montra/tests.")
        }
        let test = shot.test ?? ""
        if let failure = failure(in: output, of: test) {
            return MontraError(.runFailed, "its test failed: \(failure)", field: "screens.\(shot.screen).test",
                               fix: "Run \(test) in Xcode. The whole output is in .montra/tests.")
        }
        return MontraError(.runFailed, "\(test) never asked for it", field: "screens.\(shot.screen).test",
                           fix: "Check the test's name, and that it calls capture(\"\(shot.screen)\"). The whole output is in .montra/tests.")
    }
}

/// The end of a command that runs on another thread.
private final class Finished: @unchecked Sendable {
    private let done = DispatchSemaphore(value: 0)
    private(set) var result: Result<CommandResult, any Error>?
    func set(_ value: Result<CommandResult, any Error>) { result = value; done.signal() }
    func wait(_ seconds: TimeInterval) -> Bool { done.wait(timeout: .now() + seconds) == .success }
}
