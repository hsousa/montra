import ArgumentParser
import Foundation
import MontraCore
import MontraSimulator

struct InitCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "init", abstract: "Writes a first config, one slide and its copy into an app's repo.",
        discussion: "Example: montra init --product build/Products/Debug-iphonesimulator/App.app --build scripts/build.sh")
    @OptionGroup var folder: FolderOptions
    @Option(help: "Where the app's build leaves the .app for the simulator, inside the repo.") var product: String
    @Option(help: "The command that builds it, run in the repo.") var build: String?
    @Option(help: "Read from the built app when absent.") var bundleId: String?
    @OptionGroup var output: Output

    func run() throws {
        try output.run {
            let root = URL(filePath: folder.project, directoryHint: .isDirectory).standardizedFileURL
            let config = root.appending(path: Project.configPath), files = FileManager.default
            guard files.fileExists(atPath: root.path) else { throw MontraError(.missing, "no such folder", file: root.path, fix: "Correct --project.") }
            guard !files.fileExists(atPath: config.path) else {
                throw MontraError(.badConfig, "there is a config already", file: Project.configPath, fix: "Edit it; `montra schema config` lists every field.")
            }
            let info = NSDictionary(contentsOf: root.appending(path: product).appending(path: "Info.plist"))
            guard let bundle = bundleId ?? info?["CFBundleIdentifier"] as? String else {
                throw MontraError(.missing, "the app isn't built, so its bundle id can't be read", file: product, fix: "Build it first, or pass --bundle-id.")
            }
            // The size the store asks for first.
            let simulators = ((try? Simctl().devices()) ?? []).filter { $0.name.wholeMatch(of: /iPhone \d+ Pro Max/) != nil }
            let simulator = simulators.map(\.name).max { $0.compare($1, options: .numeric) == .orderedAscending } ?? "iPhone 17 Pro Max"
            func quoted(_ text: String) -> String { String(decoding: try! JSONSerialization.data(withJSONObject: text, options: [.fragmentsAllowed, .withoutEscapingSlashes]), as: UTF8.self) }
            let command = build.map { $0.split(separator: " ").map { quoted(String($0)) }.joined(separator: ", ") }
            let made = [
                (Project.configPath, """
                {
                  "$schema": "\(SchemaCommand.address)/montra.schema.json",
                  "montra": "\(Tool.version)",
                  "app": {
                    "bundleId": \(quoted(bundle)),\(command.map { "\n    \"build\": [\($0)]," } ?? "")
                    "product": \(quoted(product))
                  },
                  "locales": [{ "id": "en", "region": "en_US", "store": ["en-US"] }],
                  "devices": { "iphone": { "simulator": \(quoted(simulator)) } },
                  "screens": { "home": {} }
                }

                """),
                ("screenshots/sets/iphone.json", """
                {
                  "$schema": "\(SchemaCommand.address)/set.schema.json",
                  "canvas": [1320, 2868],
                  "device": "iphone",
                  "store": { "provider": "app-store", "deviceType": "IPHONE_69" },
                  "styles": {
                    "headline": { "type": "text", "x": 100, "y": 200, "width": 1120, "size": 130, "weight": "bold", "color": "#FFFFFF", "align": "center", "maxLines": 3 },
                    "phone": { "type": "device", "x": 160, "y": 720, "width": 1000 }
                  },
                  "slides": [
                    { "id": "home", "background": "#2B4C7E", "layers": [{ "style": "headline" }, { "style": "phone", "screen": "home" }] }
                  ]
                }

                """),
                ("screenshots/strings/en.json", "{\n  \"iphone\": {\n    \"home\": \"What your app does, in a line\"\n  }\n}\n"),
            ]
            for (path, text) in made {
                let file = root.appending(path: path)
                guard !files.fileExists(atPath: file.path) else { continue }
                try files.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data(text.utf8).write(to: file)
            }
            let ignore = root.appending(path: ".gitignore"), ignored = (try? String(contentsOf: ignore, encoding: .utf8)) ?? ""
            let lines = ignored.split(separator: "\n").map { $0.trimmingPrefix("/") }
            let missing = [".montra/", Project.localPath].filter { path in !lines.contains { $0 == path || $0 + "/" == path } }
            if !missing.isEmpty {
                let start = ignored + (ignored.isEmpty || ignored.hasSuffix("\n") ? "" : "\n")
                try Data((start + missing.map { $0 + "\n" }.joined()).utf8).write(to: ignore, options: .atomic)
            }
            _ = try Project.load(root)
            return (["files": made.map(\.0)], .success, (made.map(\.0) + ["Next: montra doctor, then montra run."]).joined(separator: "\n"))
        }
    }
}

struct SchemaCommand: ParsableCommand {
    static let address = "https://raw.githubusercontent.com/hsousa/montra/main/schema"
    enum Name: String, ExpressibleByArgument, CaseIterable { case config, set, motion, text }
    static let configuration = CommandConfiguration(commandName: "schema", abstract: "Prints a file format: every field, and what it does.")
    @Argument(help: "config (montra.json), set (sets/<set>.json), motion (motions/<name>.json) or text (store/app-store/<language>.json).") var name: Name

    func run() {
        let bytes = switch name {
        case .config: PackageResources.montra_schema_json
        case .set: PackageResources.set_schema_json
        case .motion: PackageResources.motion_schema_json
        case .text: PackageResources.text_schema_json
        }
        print(String(decoding: bytes, as: UTF8.self))
    }
}

struct SkillCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "skill", abstract: "Prints the guide for coding agents, or installs it.",
        discussion: "Example: montra skill --install. `montra check` says when there is no copy, and when an update of montra left one behind.")
    @Flag(help: "Write it to .claude/skills and .agents/skills in the app's repo, where Claude Code, Codex and others look.") var install = false
    @Flag(help: "With --install: write it to those folders in your home folder, for every repo on this Mac.") var global = false
    @Option(help: "Write it to this folder of skills only.", completion: .directory) var into: String?
    @OptionGroup var folder: FolderOptions
    @OptionGroup var output: Output

    func validate() throws {
        if install, into != nil { throw ValidationError("Use --install or --into, not both.") }
        if global, !install { throw ValidationError("--global goes with --install.") }
    }

    static var text: String { String(decoding: PackageResources.skill_md, as: UTF8.self) }

    func run() throws {
        let text = Self.text
        if install {
            return try output.run {
                let root = global ? URL.homeDirectory : URL(filePath: folder.project, directoryHint: .isDirectory).standardizedFileURL
                guard FileManager.default.fileExists(atPath: root.path) else { throw MontraError(.missing, "no such folder", file: root.path, fix: "Correct --project.") }
                let files = try Project.installSkill(text, in: root).map { global ? root.appending(path: $0).path : $0 }
                return (["files": files], .success, files.joined(separator: "\n"))
            }
        }
        try output.run {
            guard let into else { return (["skill": text], .success, text) }
            let file = try Project.writeSkill(text, into: URL(filePath: into, directoryHint: .isDirectory))
            return (["file": file.path], .success, file.path)
        }
    }
}
