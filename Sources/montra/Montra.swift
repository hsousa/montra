import ArgumentParser
import Foundation
import MontraCapture
import MontraCompose
import MontraCore
import MontraPublish
import MontraReview
import MontraSimulator
import MontraUpload

@main
struct Montra: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "montra",
        abstract: "Makes an app's store screenshots and videos, and keeps the texts of its App Store listing.",
        discussion: "The listing's texts (name, subtitle, keywords, description, promotional text, What's New) are in store/app-store: `montra text --help`. Exit codes: 0 success, 1 the run failed, 2 a check failed, 3 bad config, 4 something is missing, 64 wrong usage.",
        version: Tool.label(),
        subcommands: [InitCommand.self, RunCommand.self, CheckCommand.self, Doctor.self, CaptureCommand.self, ComposeCommand.self, VideoCommand.self, ExportCommand.self, ReviewCommand.self, PreviewCommand.self, UploadCommand.self, TextCommand.self, PublishCommand.self, FramesCommand.self, ModelsCommand.self, MotionsCommand.self, PoseCommand.self, StoreCommand.self, SchemaCommand.self, SkillCommand.self])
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

/// Keeps the store small after a run, once a day.
func tidy() {
    if let result = Store.standard().tidy() { progress("store  freed \(result.bytes / 1_000_000) MB of images that were replaced or no longer used") }
}

func list(_ value: String?) -> [String]? { value?.split(separator: ",").map(String.init) }

struct FolderOptions: ParsableArguments {
    @Option(help: "The app's repo.") var project = "."
    func load() throws -> Project { try .load(URL(filePath: project, directoryHint: .isDirectory).standardizedFileURL) }
}

struct ProjectOptions: ParsableArguments {
    @OptionGroup var folder: FolderOptions
    @Option(name: .customLong("simulator"), help: "Use another simulator for a device: <device>=<name or udid>. Repeatable; several for one device share its languages.")
    var simulators: [String] = []

    func load() throws -> Project { try folder.load() }

    /// What the command line says wins over the checkout's own file, and that over the config.
    func overrides(_ project: Project) throws -> [String: [String]] {
        project.simulators.merging(try given()) { $1 }
    }

    private func given() throws -> [String: [String]] {
        try simulators.reduce(into: [:]) { result, item in
            let parts = item.split(separator: "=", maxSplits: 1).map(String.init)
            guard parts.count == 2 else {
                throw MontraError(.badConfig, "can't read \"\(item)\"", field: "--simulator", fix: "Write <device>=<name or udid>.")
            }
            result[parts[0], default: []].append(parts[1])
        }
    }
}

struct Doctor: ParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Checks what a capture needs, and says how to fix it.")
    @OptionGroup var project: ProjectOptions
    @OptionGroup var output: Output
    @Flag(help: "Accept an app that is already on the simulator, for a capture that will be given --replace-app too.") var replaceApp = false

    func run() throws {
        try output.run {
            let loaded = try project.load()
            var capture = Capture(project: loaded, store: .standard())
            capture.replaceApp = replaceApp
            let findings = capture.doctor(simulators: try project.overrides(loaded))
                + loaded.outdatedSkills(SkillCommand.text, home: .homeDirectory, environment: ProcessInfo.processInfo.environment).map { Finding(level: .warning, message: $0.message, fix: $0.fix) }
                + (loaded.missingSkill(home: .homeDirectory).map { [Finding(level: .hint, message: $0.message, fix: $0.fix)] } ?? [])
            let text = findings.map { "\($0.level.rawValue): \($0.message)" + ($0.fix.map { "\n  Fix: \($0)" } ?? "") }
            return (["findings": findings], findings.contains { $0.level == .problem } ? .missing : .success, text.joined(separator: "\n"))
        }
    }
}

struct CheckCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "check", abstract: "Checks the config, the sets, the copy, the App Store listing's texts and the store's limits, without any capture.",
        discussion: "Takes a second, and lists everything that is wrong. Whether the copy fits is checked by compose.")
    @OptionGroup var folder: FolderOptions
    @OptionGroup var options: ComposeOptions
    @OptionGroup var output: Output

    /// - needsSlides: whether the listing's texts alone aren't enough.
    static func check(_ project: Project, _ options: ComposeOptions, needsSlides: Bool) throws -> CheckResult {
        var compose = Compose(project: project, store: .standard())
        if let found = try? Simctl().devices() {
            let screens = Simctl().screens()
            compose.sizes = project.config.devices.compactMapValues { Simctl.find($0.simulator, ios: project.config.ios, in: found).flatMap { screens[$0.type] } }
        }
        var result = try compose.check(sets: list(options.sets), locales: list(options.locales), needsSlides: needsSlides || !Upload.hasTexts(project))
        let limits = Upload.check(project)
        limits.problems.forEach { result.add($0) }
        result.warnings += limits.warnings
        result.warnings += project.outdatedSkills(SkillCommand.text, home: .homeDirectory, environment: ProcessInfo.processInfo.environment).map { "\($0.message). \($0.fix)" }
        result.hints += [project.missingSkill(home: .homeDirectory).map { "\($0.message). \($0.fix)" }, Upload.textsHint(project)].compactMap { $0 }
        if options.sets == nil { result.warnings += project.largeOutsideLFS() }
        if let command = project.config.check {
            let own = try ProcessRunner().run(command, in: project.root, timeout: 600)
            if own.status != 0 {
                let lines = (own.output + own.errors).split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
                for line in lines.isEmpty ? ["it failed with status \(own.status) and said nothing"] : lines {
                    result.add(MontraError(.checkFailed, line, field: "check", fix: "See \(command.joined(separator: " "))."))
                }
            }
        }
        return result
    }

    static func text(_ result: CheckResult) -> [String] {
        ["\(result.sets.count) sets, \(result.slides) slides, \(result.problems.count) problems"]
            + result.hints.map { "hint: \($0)" } + result.warnings.map { "warning: \($0)" } + result.problems.map { "problem: \($0)" }
    }

    func run() throws {
        try output.run {
            let result = try Self.check(try folder.load(), options, needsSlides: false)
            return (result, result.problems.isEmpty ? .success : .checkFailed, Self.text(result).joined(separator: "\n"))
        }
    }
}

struct RunCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "run", abstract: "Checks, captures, composes and builds the review page. Never uploads.",
        discussion: "Stops at the first stage that finds a problem. The filters narrow every stage they apply to.")
    @OptionGroup var project: ProjectOptions
    @OptionGroup var options: ComposeOptions
    @OptionGroup var capturing: CaptureOptions
    @OptionGroup var output: Output

    func run() throws {
        struct Result: Encodable { var check: CheckResult?; var capture: CaptureResult?; var compose: ComposeResult?; var export: ExportResult?; var review: ReviewResult? }
        try output.run {
            var result = Result(), lines: [String] = []
            let project = try self.project.load()
            let check = try CheckCommand.check(project, options, needsSlides: true)
            result.check = check
            lines += CheckCommand.text(check)
            guard check.problems.isEmpty else { return (result, .checkFailed, lines.joined(separator: "\n")) }
            let captured = try capturing.run(project, sets: options.sets, locales: options.locales, simulators: try self.project.overrides(project))
            result.capture = captured
            lines += CaptureCommand.text(captured)
            guard captured.problems.isEmpty else { return (result, .runFailed, lines.joined(separator: "\n")) }
            let composed = try Compose(project: project, store: .standard()).run(sets: list(options.sets), locales: list(options.locales))
            result.compose = composed
            lines += ComposeCommand.text(composed, project)
            // They belong to no set.
            if project.config.exports?.isEmpty == false, options.sets == nil {
                let exported = try Compose(project: project, store: .standard()).export(locales: list(options.locales))
                result.export = exported
                lines += ExportCommand.text(exported)
            }
            // Slides with problems are worth a look too.
            let review = try Review(project: project).run(sets: list(options.sets), locales: list(options.locales))
            result.review = review
            tidy()
            let status = ComposeCommand.status(composed)
            return (result, status == .success ? ExportCommand.status(result.export) : status, (lines + [review.page] + review.sheets).joined(separator: "\n"))
        }
    }
}

struct CaptureCommand: ParsableCommand {
    static let configuration = CommandConfiguration(commandName: "capture", abstract: "Captures the screens the slides show into .montra/raw.",
                                                    discussion: "Only in the languages, devices and appearances the slides use. A screen no slide shows yet is taken when named with --screens, or with --all.")
    @OptionGroup var project: ProjectOptions
    @OptionGroup var output: Output
    @Option(help: "Only these, separated by commas.") var locales: String?
    @OptionGroup var capturing: CaptureOptions

    static func text(_ result: CaptureResult) -> [String] {
        ["\(result.captured) captured\(result.kept > 0 ? " (\(result.kept) differed too little to see, so the earlier image was kept)" : ""), \(result.reused) reused, \(result.copied > 0 ? "\(result.copied) copied, " : "")\(result.problems.count) problems", result.manifest]
            + result.warnings.map { "warning: \($0)" } + result.problems.map { "problem: \($0)" }
            + (result.retry.map { ["The other images are kept. Once it is fixed, take only the rest with the same command and \($0)"] } ?? [])
    }

    func run() throws {
        try output.run {
            let loaded = try project.load()
            let result = try capturing.run(loaded, locales: locales, simulators: try project.overrides(loaded))
            tidy()
            return (result, result.problems.isEmpty ? .success : .runFailed, Self.text(result).joined(separator: "\n"))
        }
    }
}

struct CaptureOptions: ParsableArguments {
    @Option(help: "Only these, separated by commas.") var devices: String?
    @Option(help: "Only these, separated by commas.") var screens: String?
    @Flag(help: "Every screen on every device in every appearance, not only what the slides show.") var all = false
    @Flag(help: "Don't run app.build.") var skipBuild = false
    @Flag(help: "Reuse matching captures from the store, whatever build they come from.") var cached = false
    @Flag(help: "Record again what was recorded already; without it a recording is kept until its settings, its steps or the simulator's model change. Narrow it with --screens.") var retake = false
    @Flag(help: "Erase the app, and its data, if it was already on the simulator.") var replaceApp = false

    @Option(help: "Simulators running at the same time. Each takes several GB of memory.") var parallel = 2

    func validate() throws { if parallel < 1 { throw ValidationError("--parallel must be at least 1.") } }

    func run(_ project: Project, sets: String? = nil, locales: String?, simulators: [String: [String]]) throws -> CaptureResult {
        var capture = Capture(project: project, store: .standard())
        capture.replaceApp = replaceApp
        capture.parallel = parallel
        capture.stop.listenToSignals("putting the simulators back. Once more quits at once and leaves them as they are.")
        let used = all ? nil : try Compose(project: project, store: .standard()).captures(sets: list(sets), locales: list(locales))
        return try capture.run(Selection(locales: list(locales), devices: list(devices), screens: list(screens), used: used),
                               simulators: simulators, build: !skipBuild, cached: cached, retake: retake)
    }
}

struct ComposeOptions: ParsableArguments {
    @Option(help: "Only these, separated by commas.") var sets: String?
    @Option(help: "Only these, separated by commas.") var locales: String?
}

struct ComposeCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "compose", abstract: "Draws the slides into .montra/out, and checks them.",
        discussion: "Slides that fail a check are still drawn, and the exit code is 2. layout.json beside them says what was laid out where. Of a video, only a few frames: `montra video` draws all of it.")
    @OptionGroup var folder: FolderOptions
    @OptionGroup var options: ComposeOptions
    @OptionGroup var output: Output

    func run() throws {
        try output.run {
            let project = try folder.load()
            let result = try Compose(project: project, store: .standard()).run(sets: list(options.sets), locales: list(options.locales))
            tidy()
            return (result, Self.status(result), Self.text(result, project).joined(separator: "\n"))
        }
    }

    static func status(_ result: ComposeResult) -> ExitStatus {
        result.problems.isEmpty ? .success : result.problems.contains { $0.status == .missing } ? .missing : .checkFailed
    }

    static func text(_ result: ComposeResult, _ project: Project) -> [String] {
        var lines = ["\(result.composed) drawn, \(result.reused) unchanged, \(result.problems.count) problems", project.out.path]
        for video in result.videos { lines.append("video: \(project.out.path)/\(video)/\(video.split(separator: "/").last!).mp4") }
        if !result.undrawn.isEmpty { lines.append("not drawn yet: the video of \(result.undrawn.joined(separator: ", ")). Look at its frames, then run `montra video`.") }
        lines += result.warnings.map { "warning: \($0)" } + result.problems.map { "problem: \($0)" }
        return lines
    }
}

struct VideoCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "video", abstract: "Draws the videos: the sets whose slides have a duration.",
        discussion: "Writes .montra/out/<locale>/<set>/<set>.mp4. Takes minutes for each language, so look at the frames `montra compose` draws first. One that fails a check isn't drawn, and one that is up to date isn't drawn again.")
    @OptionGroup var folder: FolderOptions
    @OptionGroup var options: ComposeOptions
    @OptionGroup var output: Output

    func run() throws {
        try output.run {
            let project = try folder.load()
            let result = try Compose(project: project, store: .standard()).run(sets: list(options.sets), locales: list(options.locales), videos: true)
            tidy()
            return (result, ComposeCommand.status(result), ComposeCommand.text(result, project).joined(separator: "\n"))
        }
    }
}

struct ExportCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "export", abstract: "Writes captures as plain files, where the config's exports say.",
        discussion: "For a website or another tool. `montra run` does it too. Files with those names are replaced; others are left alone.")
    @Argument(help: "Only these exports.") var names: [String] = []
    @Option(help: "Only these, separated by commas.") var locales: String?
    @OptionGroup var folder: FolderOptions
    @OptionGroup var output: Output

    static func status(_ result: ExportResult?) -> ExitStatus { result?.problems.first?.status ?? .success }
    static func text(_ result: ExportResult) -> [String] {
        ["\(result.written.count) exported, \(result.unchanged) unchanged, \(result.problems.count) problems"] + result.warnings.map { "warning: \($0)" } + result.problems.map { "problem: \($0)" }
    }

    func run() throws {
        try output.run {
            let result = try Compose(project: try folder.load(), store: .standard()).export(names.isEmpty ? nil : names, locales: list(locales))
            return (result, Self.status(result), (Self.text(result) + result.written).joined(separator: "\n"))
        }
    }
}

struct ReviewCommand: ParsableCommand {
    static let configuration = CommandConfiguration(commandName: "review", abstract: "Puts every slide on one page, and on a small contact sheet per set.")
    @OptionGroup var folder: FolderOptions
    @OptionGroup var options: ComposeOptions
    @OptionGroup var output: Output

    func run() throws {
        try output.run {
            let result = try Review(project: try folder.load()).run(sets: list(options.sets), locales: list(options.locales))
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
        commandName: "upload", abstract: "Shows how the store differs from the slides and texts here. Changes it only with --confirm.",
        discussion: "Goes through `asc`, which holds the credentials. Never submits for review. Each slot ends up with exactly the composed slides in .montra/out: other images in it are deleted. App previews, and videos for the header and search places, are placed once the store has processed them; montra waits up to half an hour, and running it again carries on. The Custom Product Pages in the config's \"pages\" get their images too, after the version. The texts are in store/app-store; one that no file has is left alone. A store language that the config names, and the app or its version lacks, is added when something is sent to it; none is ever removed.")
    @OptionGroup var folder: FolderOptions
    @OptionGroup var output: Output
    @Option(help: "The app version to change, such as 1.2. It must exist in the store.") var version: String
    @Option(help: "Only these app locales, separated by commas.") var locales: String?
    @Option(help: "Only images (with what goes in the header and search places, videos too), previews, pages (Custom Product Pages), text, or fields of the text such as whatsNew,promotionalText. Separated by commas.") var only: String?
    @Flag(help: "Really upload, and delete what the plan says.") var confirm = false

    func run() throws {
        try output.run {
            let stop = Stop()
            stop.listenToSignals("what was already sent stays in the store. Run it again to carry on.")
            let upload = Upload(project: try folder.load(), version: version, commands: ProcessRunner().stopping(at: stop)) { seconds in
                for _ in 0..<Int(seconds) { try stop.check(); Thread.sleep(forTimeInterval: 1) }
            }
            let result = try upload.run(locales: list(locales), only: try list(only).map { try .init($0) } ?? .init(), confirm: confirm)
            var lines = ["App \(result.app), version \(result.version) (\(result.state))"]
            lines += result.languages.map { Upload.line($0, version: result.version) }
            lines += result.slots.map { "\($0.locale) \($0.place): \(Upload.summary($0))" }
            lines += result.pages.filter(\.makesVersion).map { "Page \"\($0.name)\" is \($0.state), so it gets a new version. The store shows the approved one until you submit the new one and it is approved" }
            if let total = Upload.total(result.slots) { lines.append(total) }
            lines += result.texts.flatMap(Upload.lines)
            if !result.texts.isEmpty || result.textsHeld > 0 { lines.append("Texts: \(result.texts.count) to send, \(result.textsHeld) already there") }
            lines += result.warnings.map { "warning: \($0)" } + result.problems.map { "problem: \($0)" }
            if result.sent { lines.append(result.problems.isEmpty ? "Uploaded, and the store has the same. Not submitted for review." + (result.slots.isEmpty ? "" : "\nRun it again without --confirm in a few minutes: a stray image can show up late.") : "The upload didn't finish.") }
            else if !result.problems.isEmpty { lines.append("Nothing was sent.") }
            else if result.changes { lines.append("Nothing was sent. Add --confirm to do this.") }
            else { lines.append("The store already has all of this.") }
            return (result, result.problems.isEmpty ? .success : .checkFailed, lines.joined(separator: "\n"))
        }
    }
}

struct TextCommand: ParsableCommand {
    static let configuration = CommandConfiguration(commandName: "text", abstract: "The App Store listing's texts, in store/app-store: name, subtitle, keywords, description, What's New.",
                                                    discussion: "One JSON for each language, <language>.json, written by hand or by an agent. `montra check` checks them and `montra upload` sends them. `montra schema text` lists the fields.", subcommands: [Import.self])

    struct Import: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Writes store/app-store from fastlane's metadata folder.",
                                                        discussion: "Only reads that folder. Languages that share a text get it from one file. Refuses when there are texts already.")
        @Argument(help: "The folder with one folder per store language, such as fastlane/metadata.", completion: .directory) var source: String
        @OptionGroup var folder: FolderOptions
        @OptionGroup var output: Output
        func run() throws {
            try output.run {
                let result = try TextImport(from: URL(filePath: source, directoryHint: .isDirectory), into: try folder.load(), schema: "\(SchemaCommand.address)/text.schema.json")
                return (result, .success, (result.files + result.warnings.map { "warning: \($0)" } + ["Next: montra check."]).joined(separator: "\n"))
            }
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

struct PublishCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "publish", abstract: "Writes the finished slides as plain files, to a folder.",
        discussion: "For a press kit or an archive: <locale>/<set>/<slide>.png, or <set>.mp4 for a video. Refuses slides that failed a check or are older than what they are made from.")
    @Argument(help: "A new or empty folder.", completion: .directory) var destination: String
    @OptionGroup var folder: FolderOptions
    @OptionGroup var options: ComposeOptions
    @OptionGroup var output: Output

    func run() throws {
        try output.run {
            let target = URL(filePath: destination, directoryHint: .isDirectory).standardizedFileURL
            let result = try Publish(project: try folder.load()).write(to: target, sets: list(options.sets), locales: list(options.locales))
            return (result, .success, "\(result.files.count) files in \(result.folder)")
        }
    }
}

struct FramesCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "frames", abstract: "The device frames.",
        discussion: "montra brings a set, and \"simple\", which it draws for any size. An app keeps its own in screenshots/frames, as PNGs. Frames you add are for this Mac only. Of the same name the app's is used, then the added one.",
        subcommands: [Add.self, List.self, Export.self], defaultSubcommand: List.self)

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
        static let configuration = CommandConfiguration(abstract: "Shows the frames, and the size of the captures each is for.",
                                                       discussion: "In an app's repo, also those in its screenshots/frames.")
        @OptionGroup var folder: FolderOptions
        @OptionGroup var output: Output
        func run() throws {
            try output.run {
                let library = FrameLibrary.standard(), entries = ((try? folder.load()).map(library.with) ?? library).list()
                return (["frames": entries], .success, (["simple  any size"] + FramesCommand.text(entries)).joined(separator: "\n"))
            }
        }
    }
}

extension FramesCommand {
    struct Export: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Writes empty frames to a folder, for example for a website that puts its own screen behind one.",
                                                       discussion: "The PNGs are unchanged, with their empty margin. It prints each one's size and where its screen goes; --json too.")
        @Argument(help: "Names from `montra frames list`.") var names: [String]
        @Option(help: "The folder to write <name>.png to. Files of the same name are replaced.", completion: .directory) var to: String
        @OptionGroup var folder: FolderOptions
        @OptionGroup var output: Output
        func run() throws {
            try output.run {
                let library = FrameLibrary.standard()
                let entries = try ((try? folder.load()).map(library.with) ?? library).export(names, to: URL(filePath: to, directoryHint: .isDirectory))
                let lines = entries.map { "\($0.name)  \($0.size[0])x\($0.size[1]), screen \($0.window[2])x\($0.window[3]) at \($0.window[0]),\($0.window[1])" }
                return (["frames": entries], .success, lines.joined(separator: "\n"))
            }
        }
    }
}

struct ModelsCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "models", abstract: "The 3D device models.",
        discussion: "montra brings some. An app keeps its own in screenshots/models. Models you add are for this Mac only.",
        subcommands: [Add.self, List.self], defaultSubcommand: List.self)

    static func text(_ entry: ModelLibrary.Entry) -> String {
        let source = entry.isHere ? "" : "\n  not on this Mac: get it as .glb\(entry.source.map { " from \($0)" } ?? ""), then montra models add <file> --as \(entry.name)"
        return "\(entry.name)  \(entry.finishes.joined(separator: ", "))" + source + (entry.credit.map { "\n  credit to show: \($0)" } ?? "")
    }

    struct Add: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Adds a GLB model.")
        @Argument(help: "A .glb file, with its description beside it as .json unless montra has one.", completion: .file()) var file: String
        @Option(name: .customLong("as"), help: "Its name. The file's when absent.") var name: String?
        @OptionGroup var output: Output
        func run() throws {
            try output.run {
                let entry = try ModelLibrary.standard().add(URL(filePath: file), as: name)
                return (["models": [entry]], .success, ModelsCommand.text(entry))
            }
        }
    }

    struct List: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Shows the models, their finishes, and the credit to show with their pictures.")
        @OptionGroup var folder: FolderOptions
        @OptionGroup var output: Output
        func run() throws {
            try output.run {
                let library = ModelLibrary.standard(), entries = try ((try? folder.load()).map(library.with) ?? library).list()
                return (["models": entries], .success, entries.map(ModelsCommand.text).joined(separator: "\n"))
            }
        }
    }
}

struct MotionsCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "motions", abstract: "The motions a video's layers can name.",
        discussion: "An app keeps its own in screenshots/motions. Ones you add are for this Mac only. Of the same name the app's is used, then the added one. montra itself brings none. `montra schema motion` describes the file.",
        subcommands: [Add.self, List.self], defaultSubcommand: List.self)

    static func text(_ entry: MotionLibrary.Entry) -> String {
        let settings = (entry.settings ?? [:]).sorted { $0.key < $1.key }.map { (name: $0.key, text: "\($0.key) \(String(format: "%g", $0.value))") }
        // One to a line once there is something to say about any.
        let list = entry.settingsAbout.map { about in settings.map { "\n    \($0.text)\(about[$0.name].map { ". \($0)" } ?? "")" }.joined() }
        return "\(entry.name)  \(String(format: "%g", entry.duration)) s\(entry.direction.map { ", \($0)" } ?? "")\(entry.about.map { ". \($0)" } ?? "")"
            + (settings.isEmpty ? "" : "\n  settings:" + (list ?? " " + settings.map(\.text).joined(separator: ", "))) + "\n  \(entry.file)"
    }

    struct Add: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Adds motions, or every one in a folder, for all the apps on this Mac.")
        @Argument(help: "JSON files or folders.", completion: .file()) var paths: [String]
        @OptionGroup var output: Output
        func run() throws {
            struct Result: Encodable { var added: [MotionLibrary.Entry]; var skipped: [String] }
            try output.run {
                let (added, skipped) = try MotionLibrary.standard().add(paths.map { URL(filePath: $0) })
                let lines = added.map(MotionsCommand.text) + skipped.map { "skipped: \($0)" }
                return (Result(added: added, skipped: skipped), added.isEmpty ? .missing : .success, lines.isEmpty ? "No motions there." : lines.joined(separator: "\n"))
            }
        }
    }

    struct List: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Shows the motions, and the file of each.", discussion: "In an app's repo, also those in its screenshots/motions.")
        @OptionGroup var folder: FolderOptions
        @OptionGroup var output: Output
        func run() throws {
            try output.run {
                let library = MotionLibrary.standard(), entries = try ((try? folder.load()).map(library.with) ?? library).list()
                return (["motions": entries], .success, entries.isEmpty ? "No motions here." : entries.map(MotionsCommand.text).joined(separator: "\n"))
            }
        }
    }
}

struct StoreCommand: ParsableCommand {
    static let configuration = CommandConfiguration(commandName: "store", abstract: "This Mac's store of captures and renders.",
                                                    subcommands: [Status.self, Prune.self, Settings.self])
    struct Status: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Shows what the store holds.")
        @OptionGroup var output: Output
        func run() throws {
            try output.run {
                let status = try Store.standard().status()
                return (status, .success, "\(status.path)\n\(status.files) files, \(status.bytes / 1_000_000) MB. \(status.unusedBytes / 1_000_000) MB can be pruned")
            }
        }
    }
    struct Settings: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Shows or changes how this Mac's store is kept small.")
        @Option(help: "Prune what wasn't used for this many days.") var days: Int?
        @Option(help: "Above this size, prune the least recently used too.") var gigabytes: Double?
        @Flag(inversion: .prefixedNo, help: "Prune by itself after a run, once a day.") var automatic: Bool?
        @OptionGroup var output: Output
        func validate() throws {
            if let days, days < 1 { throw ValidationError("--days must be at least 1.") }
            if let gigabytes, gigabytes <= 0 || gigabytes > 1_000_000 { throw ValidationError("--gigabytes must be more than 0.") }
        }
        func run() throws {
            try output.run {
                let store = Store.standard()
                var settings = store.settings
                (settings.days, settings.gigabytes, settings.automatic) = (days ?? settings.days, gigabytes ?? settings.gigabytes, automatic ?? settings.automatic)
                if settings != store.settings { try store.save(settings) }
                return (settings, .success, "Prunes \(settings.automatic ? "by itself, once a day" : "only with `montra store prune --confirm`"): what wasn't used for \(settings.days) days, "
                    + "and the least recently used above \(settings.gigabytes.formatted()) GB")
            }
        }
    }
    struct Prune: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Removes images that were replaced or not used for a while. Only counts them without --confirm.",
                                                       discussion: "montra does this by itself once a day, after a run. .montra folders don't need the store.")
        @Option(help: "Days without use. Default: the setting.") var days: Int?
        @Flag(help: "Really delete.") var confirm = false
        @OptionGroup var output: Output
        func validate() throws { if let days, days < 0 { throw ValidationError("--days can't be negative.") } }
        func run() throws {
            try output.run {
                let store = Store.standard()
                var settings = store.settings
                settings.days = days ?? settings.days
                let result = try store.prune(settings, confirm: confirm)
                return (result, .success, "\(confirm ? "Removed" : "Would remove") \(result.files) files, \(result.bytes / 1_000_000) MB"
                    + (confirm ? "" : ". Add --confirm to delete them."))
            }
        }
    }
}
