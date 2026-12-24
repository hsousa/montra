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

    private struct Job: Encodable { var arguments: [String]; var environment: [String: String] }

    /// Runs the tests of `shots` once and returns what xcodebuild wrote. `answer` gets the name a test asks for, and
    /// returns what went wrong, if anything.
    static func run(_ shots: [Shot], _ bundle: Bundle, on device: SimulatorDevice, project: Project, runner: any CommandRunner,
                    app environment: [String: String], answer: (String) -> String?) throws -> String {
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
                let screen = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
                try? FileManager.default.removeItem(at: file)
                let problem = answer(screen) ?? ""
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
