import ArgumentParser
import Foundation
import MontraCapture
import MontraCore
import MontraSimulator

@main
struct Montra: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "montra",
        abstract: "Turns an app into store screenshots.",
        discussion: "Exit codes: 0 success, 1 the run failed, 2 a check failed, 3 bad config, 4 something is missing, 64 wrong usage.",
        subcommands: [Doctor.self, CaptureCommand.self, PoseCommand.self, StoreCommand.self])
}

struct Output: ParsableArguments {
    @Flag(help: "Print one JSON object on stdout.") var json = false

    /// Runs a command: prints its result, or its error, and exits with the matching code.
    func run<Result: Encodable>(_ body: () throws -> (Result, status: ExitStatus, text: String)) throws {
        var status = ExitStatus.success
        do {
            let (result, code, text) = try body()
            status = code
            print(json ? String(decoding: try JSON.encoder().encode(result), as: UTF8.self) : text)
        } catch {
            let error = error as? MontraError ?? MontraError(.runFailed, error.localizedDescription, fix: "Run it again.")
            status = error.status
            if json { print(String(decoding: try JSON.encoder().encode(["error": error]), as: UTF8.self)) }
            else { progress("error: \(error)") }
        }
        if status != .success { throw ExitCode(status.rawValue) }
    }
}

struct ProjectOptions: ParsableArguments {
    @Option(help: "The app's repo.") var project = "."
    @Option(name: .customLong("simulator"), help: "Use another simulator for a device: <device>=<name or udid>. Repeatable.")
    var simulators: [String] = []

    func load() throws -> Project { try .load(URL(filePath: project, directoryHint: .isDirectory).standardizedFileURL) }

    func overrides() throws -> [String: String] {
        try simulators.reduce(into: [:]) { result, item in
            let parts = item.split(separator: "=", maxSplits: 1).map(String.init)
            guard parts.count == 2 else {
                throw MontraError(.badConfig, "can't read \"\(item)\"", field: "--simulator", fix: "Write <device>=<name or udid>.")
            }
            result[parts[0]] = parts[1]
        }
    }
}

struct Doctor: ParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Checks what a capture needs, and says how to fix it.")
    @OptionGroup var project: ProjectOptions
    @OptionGroup var output: Output

    func run() throws {
        try output.run {
            let findings = Capture(project: try project.load(), store: .standard()).doctor(simulators: try project.overrides())
            let text = findings.map { "\($0.level.rawValue): \($0.message)" + ($0.fix.map { "\n  Fix: \($0)" } ?? "") }
            return (["findings": findings], findings.contains { $0.level == .problem } ? .missing : .success, text.joined(separator: "\n"))
        }
    }
}

struct CaptureCommand: ParsableCommand {
    static let configuration = CommandConfiguration(commandName: "capture", abstract: "Captures screens into .montra/raw.")
    @OptionGroup var project: ProjectOptions
    @OptionGroup var output: Output
    @Option(help: "Only these, separated by commas.") var locales: String?
    @Option(help: "Only these, separated by commas.") var devices: String?
    @Option(help: "Only these, separated by commas.") var screens: String?
    @Flag(help: "Don't run app.build.") var skipBuild = false
    @Flag(help: "Reuse matching captures from the store, whatever build they come from.") var cached = false
    @Flag(help: "Erase the app, and its data, if it was already on the simulator.") var replaceApp = false

    @Option(help: "Simulators running at the same time.") var parallel = 2

    func validate() throws { if parallel < 1 { throw ValidationError("--parallel must be at least 1.") } }

    func run() throws {
        try output.run {
            func list(_ value: String?) -> [String]? { value?.split(separator: ",").map(String.init) }
            var capture = Capture(project: try project.load(), store: .standard())
            capture.replaceApp = replaceApp
            capture.parallel = parallel
            capture.stop.listenToSignals()
            let result = try capture.run(
                Selection(locales: list(locales), devices: list(devices), screens: list(screens)),
                simulators: try project.overrides(), build: !skipBuild, cached: cached)
            var lines = ["\(result.captured) captured, \(result.reused) reused, \(result.problems.count) problems", result.manifest]
            lines += result.warnings.map { "warning: \($0)" } + result.problems.map { "problem: \($0)" }
            return (result, result.problems.isEmpty ? .success : .runFailed, lines.joined(separator: "\n"))
        }
    }
}

extension Config.Pose: ExpressibleByArgument {}
extension Config.Orientation: ExpressibleByArgument {}

struct PoseCommand: ParsableCommand {
    static let configuration = CommandConfiguration(commandName: "pose", abstract: "Folds an iPhone Duo simulator, or turns any simulator (experimental).",
                                                    discussion: "The simulator must be booted. A Duo needs its pose to be turned.")
    @Argument(help: "The simulator's udid.") var udid: String
    @Argument(help: "iPhone Duo only: which screen to use.") var pose: Config.Pose?
    @Option(help: "Turn the device. The app in front must support it.") var orientation: Config.Orientation?
    @OptionGroup var output: Output

    func validate() throws {
        if pose == nil && orientation == nil { throw ValidationError("Give a pose, an --orientation, or both.") }
    }

    func run() throws {
        try output.run {
            let poser = Capture.poser(udid, simctl: Simctl(), store: .standard())
            if let pose { try poser.fold(pose) }
            if let orientation { try poser.turn(orientation, pose: pose) }
            let done = [pose?.rawValue, orientation?.rawValue].compactMap { $0 }
            return (["udid": udid, "pose": pose?.rawValue, "orientation": orientation?.rawValue].compactMapValues { $0 }, .success,
                    "\(udid) is \(done.joined(separator: ", "))")
        }
    }
}

struct StoreCommand: ParsableCommand {
    static let configuration = CommandConfiguration(commandName: "store", abstract: "This Mac's store of captures and renders.",
                                                    subcommands: [Status.self, Prune.self])
    struct Status: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Shows what the store holds.")
        @OptionGroup var output: Output
        func run() throws {
            try output.run {
                let status = try Store.standard().status()
                return (status, .success, "\(status.path)\n\(status.files) files, \(status.bytes / 1_000_000) MB")
            }
        }
    }
    struct Prune: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Removes working files nobody used for a while. Only shows them without --confirm.")
        @Option(help: "Days without use.") var days = 30
        @Flag(help: "Really delete.") var confirm = false
        @OptionGroup var output: Output
        func validate() throws { if days < 0 { throw ValidationError("--days can't be negative.") } }
        func run() throws {
            try output.run {
                let result = try Store.standard().prune(unusedSince: Date(timeIntervalSinceNow: -Double(days) * 86400), confirm: confirm)
                return (result, .success, "\(confirm ? "Removed" : "Would remove") \(result.files) files, \(result.bytes / 1_000_000) MB"
                    + (confirm ? "" : ". Add --confirm to delete them."))
            }
        }
    }
}
