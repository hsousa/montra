import ArgumentParser
import Foundation
import MontraCapture
import MontraCompose
import MontraCore
import MontraReview
import MontraSimulator
import MontraUpload

@main
struct Montra: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "montra",
        abstract: "Turns an app into store screenshots.",
        discussion: "Exit codes: 0 success, 1 the run failed, 2 a check failed, 3 bad config, 4 something is missing, 64 wrong usage.",
        subcommands: [Doctor.self, CaptureCommand.self, ComposeCommand.self, ReviewCommand.self, PreviewCommand.self, UploadCommand.self, FramesCommand.self, PoseCommand.self, StoreCommand.self])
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

func list(_ value: String?) -> [String]? { value?.split(separator: ",").map(String.init) }

struct FolderOptions: ParsableArguments {
    @Option(help: "The app's repo.") var project = "."
    func load() throws -> Project { try .load(URL(filePath: project, directoryHint: .isDirectory).standardizedFileURL) }
}

struct ProjectOptions: ParsableArguments {
    @OptionGroup var folder: FolderOptions
    @Option(name: .customLong("simulator"), help: "Use another simulator for a device: <device>=<name or udid>. Repeatable.")
    var simulators: [String] = []

    func load() throws -> Project { try folder.load() }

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
            var capture = Capture(project: try project.load(), store: .standard())
            capture.replaceApp = replaceApp
            capture.parallel = parallel
            capture.stop.listenToSignals("putting the simulators back. Once more quits at once and leaves them as they are.")
            let result = try capture.run(
                Selection(locales: list(locales), devices: list(devices), screens: list(screens)),
                simulators: try project.overrides(), build: !skipBuild, cached: cached)
            var lines = ["\(result.captured) captured, \(result.reused) reused, \(result.problems.count) problems", result.manifest]
            lines += result.warnings.map { "warning: \($0)" } + result.problems.map { "problem: \($0)" }
            return (result, result.problems.isEmpty ? .success : .runFailed, lines.joined(separator: "\n"))
        }
    }
}

struct ComposeOptions: ParsableArguments {
    @Option(help: "Only these, separated by commas.") var sets: String?
    @Option(help: "Only these, separated by commas.") var locales: String?
}

struct ComposeCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "compose", abstract: "Draws the slides into .montra/out, and checks them.",
        discussion: "Slides that fail a check are still drawn, and the exit code is 2. layout.json beside them says what was laid out where.")
    @OptionGroup var folder: FolderOptions
    @OptionGroup var options: ComposeOptions
    @OptionGroup var output: Output

    func run() throws {
        try output.run {
            let project = try folder.load()
            let result = try Compose(project: project, store: .standard()).run(sets: list(options.sets), locales: list(options.locales))
            var lines = ["\(result.composed) drawn, \(result.reused) unchanged, \(result.problems.count) problems", project.out.path]
            lines += result.warnings.map { "warning: \($0)" } + result.problems.map { "problem: \($0)" }
            return (result, result.problems.isEmpty ? .success : .checkFailed, lines.joined(separator: "\n"))
        }
    }
}

struct ReviewCommand: ParsableCommand {
    static let configuration = CommandConfiguration(commandName: "review", abstract: "Puts every slide on one page, and on a small contact sheet per set.")
    @OptionGroup var folder: FolderOptions
    @OptionGroup var output: Output

    func run() throws {
        try output.run {
            let result = try Review(project: try folder.load()).run()
            return (result, .success, ([result.page] + result.sheets).joined(separator: "\n"))
        }
    }
}

struct PreviewCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "preview", abstract: "Draws the slides again whenever a file changes, on a page that reloads itself.",
        discussion: "Watches screenshots/ and the captures until stopped with Ctrl-C. Click a piece of a capture on the page to change its crop.")
    @OptionGroup var folder: FolderOptions
    @OptionGroup var options: ComposeOptions

    func run() throws {
        let start = try folder.load()
        let server = try Server(root: start.generated) { change in
            try CropEditor(project: try folder.load()).save(change.crop, set: change.set, slide: change.slide, layer: change.layer, locale: change.locale)
            progress("crop   \(change.set) slides.\(change.slide).\(change.layer) \(change.crop)")
        }
        // Once there is a page to show.
        var shown = false
        var seen: [String: Date]?
        while true {
            let now = Self.dates(start)
            if now != seen {
                seen = now
                do {
                    let project = try folder.load()
                    let result = try Compose(project: project, store: .standard()).run(sets: list(options.sets), locales: list(options.locales))
                    _ = try Review(project: project).run(live: true)
                    if !shown { shown = true; progress("open   \(server.address)") }
                    for warning in result.warnings { progress("warning: \(warning)") }
                    for problem in result.problems { progress("problem: \(problem)") }
                    progress("ready  \(result.composed) drawn, \(result.problems.count) problems")
                } catch { progress("error: \(error)") } // Usually a file saved half-way through an edit.
            }
            Thread.sleep(forTimeInterval: 0.3)
        }
    }

    private static func dates(_ project: Project) -> [String: Date] {
        let files = FileManager.default.enumerator(at: project.screenshots, includingPropertiesForKeys: [.contentModificationDateKey], options: .skipsHiddenFiles)
        let all = (files?.allObjects as? [URL] ?? []) + [project.raw.appending(path: "manifest.json")]
        return Dictionary(all.compactMap { file in
            (try? FileManager.default.attributesOfItem(atPath: file.path)[.modificationDate] as? Date).map { (file.path, $0) }
        }) { $1 }
    }
}

struct UploadCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "upload", abstract: "Shows how the store differs from .montra/out. Changes it only with --confirm.",
        discussion: "Goes through `asc`, which holds the credentials. Never submits for review. Each slot ends up with exactly the composed slides: other images in it are deleted.")
    @OptionGroup var folder: FolderOptions
    @OptionGroup var output: Output
    @Option(help: "The app version to change, such as 1.2. It must exist in the store.") var version: String
    @Option(help: "Only these app locales, separated by commas.") var locales: String?
    @Flag(help: "Really upload, and delete what the plan says.") var confirm = false

    func run() throws {
        try output.run {
            let stop = Stop()
            stop.listenToSignals("what was already sent stays in the store. Run it again to carry on.")
            let upload = Upload(project: try folder.load(), version: version, commands: ProcessRunner().stopping(at: stop))
            let result = try upload.run(locales: list(locales), confirm: confirm)
            var lines = ["App \(result.app), version \(result.version) (\(result.state))"]
            lines += result.slots.map { "\($0.locale) \($0.deviceType): \(Upload.summary($0))" }
            lines += result.warnings.map { "warning: \($0)" } + result.problems.map { "problem: \($0)" }
            if result.sent { lines.append(result.problems.isEmpty ? "Uploaded, and the store lists the same images. Not submitted for review." : "The upload didn't finish.") }
            else if !result.problems.isEmpty { lines.append("Nothing was sent.") }
            else if result.slots.contains(where: \.changes) { lines.append("Nothing was sent. Add --confirm to do this.") }
            else { lines.append("The store already has these images.") }
            return (result, result.problems.isEmpty ? .success : .checkFailed, lines.joined(separator: "\n"))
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

struct FramesCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "frames", abstract: "This Mac's device frames.",
        discussion: "Apple's frames are at https://developer.apple.com/design/resources/. Their licence doesn't allow sharing them, so everyone downloads their own. The frame called \"simple\" is always there.",
        subcommands: [Add.self, List.self], defaultSubcommand: List.self)

    static func text(_ entries: [FrameLibrary.Entry]) -> [String] { entries.map { "\($0.name)  \($0.screen[0])x\($0.screen[1])" } }

    struct Add: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Adds PNG frames, or every frame in a folder.")
        @Argument(help: "PNG files or folders.", completion: .file()) var paths: [String]
        @OptionGroup var output: Output
        func run() throws {
            struct Result: Encodable { var added: [FrameLibrary.Entry]; var skipped: [String] }
            try output.run {
                let (added, skipped) = try FrameLibrary.standard().add(paths.map { URL(filePath: $0) })
                let lines = FramesCommand.text(added) + skipped.map { "skipped: \($0) has no opening for a screen" }
                return (Result(added: added, skipped: skipped), added.isEmpty ? .missing : .success, lines.isEmpty ? "No PNGs there." : lines.joined(separator: "\n"))
            }
        }
    }

    struct List: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Shows the frames, and the size of the captures each is for.")
        @OptionGroup var output: Output
        func run() throws {
            try output.run {
                let entries = FrameLibrary.standard().list()
                return (["frames": entries], .success, (["simple  any size"] + FramesCommand.text(entries)).joined(separator: "\n"))
            }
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
