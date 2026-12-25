import Foundation
import MontraCore
import MontraSimulator

/// Runs an app's own UI tests, and answers them when they ask for an image. The other side is MontraTesting.
enum UITests {
    /// A build made with `build-for-testing`.
    struct Bundle {
        var file: URL
        /// The apps the tests run in.
        var hosts: [String]
    }

    /// The newest `.xctestrun` next to the built app with every target the tests name.
    static func find(_ tests: [String], near product: URL) throws -> Bundle {
        // Products/Debug-iphonesimulator/My.app and Products/My_iphonesimulator27.1-arm64.xctestrun
        let folder = product.deletingLastPathComponent().deletingLastPathComponent()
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

    /// What a test asks for. `size` is of the screen, and like `parts` in points.
    struct Request: Decodable {
        var screen: String
        var size: [Double] = []
        var parts: [String: [Double]] = [:]
        var again: Bool?
        /// The file it came in, without its extension.
        var place: URL?
        private enum CodingKeys: String, CodingKey { case screen, size, parts, again }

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
            throw MontraError(.runFailed, "the test didn't say where its parts are", field: "screens.\(screen).test", fix: "Run it again. If it keeps failing, see .montra/tests.")
        }

        init(_ data: Data) {
            // An older MontraTesting sends only the name.
            self = (try? JSONDecoder().decode(Request.self, from: data)) ?? Request(screen: String(decoding: data, as: UTF8.self))
        }
        private init(screen: String) { self.screen = screen }

        /// The parts in an image's pixels; nil when the test saw the screen the other way up.
        func parts(width: Int, height: Int) throws -> [String: [Double]]? {
            guard !parts.isEmpty, size.count == 2, size.allSatisfy({ $0 > 0 }), (size[0] > size[1]) == (width > height) else { return nil }
            let across = Double(width) / size[0], down = Double(height) / size[1]
            return try parts.mapValues { box in
                guard box.count == 4 else { return box }
                let left = (box[0] * across).rounded(), top = (box[1] * down).rounded()
                let right = ((box[0] + box[2]) * across).rounded(), bottom = ((box[1] + box[3]) * down).rounded()
                guard left >= 0, top >= 0, right <= Double(width), bottom <= Double(height), right > left, bottom > top else {
                    let name = parts.first { $0.value == box }!.key
                    throw MontraError(.runFailed, "the part \"\(name)\" isn't entirely on the screen", field: "screens.\(screen).test", fix: "Scroll to it before capture, or capture it under another screen's name.")
                }
                return [left, top, right - left, bottom - top]
            }
        }
    }

    private struct Job: Encodable { var arguments: [String]; var environment: [String: String] }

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
        try JSON.encoder().encode(Job(arguments: shots[0].arguments, environment: environment)).write(to: exchange.appending(path: "job.json"))

        var tests: [String] = []
        for test in shots.compactMap(\.test) where !tests.contains(test) { tests.append(test) }
        progress("tests  \(name): \(tests.count)")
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
