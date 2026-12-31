import Foundation

extension Project {
    /// Where coding agents look for skills in a repo: Claude Code in the first, Codex and others in the second. One can be a link to the other.
    static let skillFolders = [".claude/skills", ".agents/skills"]

    /// Writes `text` for every agent, and says where. Copies and not a link, which some checkouts lose.
    public static func installSkill(_ text: String, in root: URL) throws -> [String] {
        try skillFolders.map { folder in
            try writeSkill(text, into: root.appending(path: folder))
            return "\(folder)/montra/SKILL.md"
        }
    }

    /// The file it wrote, in a folder of its own.
    @discardableResult public static func writeSkill(_ text: String, into folder: URL) throws -> URL {
        let file = folder.appending(path: "montra/SKILL.md")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: file, options: .atomic)
        return file
    }

    /// The copies of montra's skill, in the repo and in the home folder, that aren't `text`, the one this montra brings. They
    /// are copied in once, so nothing else says that an update of montra left them behind. Those at home matter even when the
    /// repo has its own: Claude Code takes them first.
    public func outdatedSkills(_ text: String, home: URL? = nil, environment: [String: String] = [:]) -> [(message: String, fix: String)] {
        var seen: Set<String> = []
        let usual = [(root, "", "--install"), (home, "~/", "--install --global")].flatMap { place, prefix, install -> [(message: String, fix: String)] in
            guard let place else { return [] }
            func file(_ folder: String) -> URL { place.appending(path: "\(folder)/montra/SKILL.md") }
            let everywhere = Self.skillFolders.allSatisfy { FileManager.default.fileExists(atPath: file($0).path) }
            return Self.skillFolders.compactMap { folder in
                guard let copy = try? Data(contentsOf: file(folder)), seen.insert(file(folder).resolvingSymlinksInPath().path).inserted, copy != Data(text.utf8) else { return nil }
                return ("\(prefix)\(folder)/montra/SKILL.md isn't the skill this montra brings",
                        "Run `montra skill \(everywhere ? install : "--into \(prefix)\(folder)")`, which replaces it. If someone else has a newer montra, update yours first.")
            }
        }
        // Where only some repos and Macs have one.
        return usual + (placesAbove.flatMap { place in Self.skillFolders.map { place.appending(path: $0) } } + [Self.ownFolder(environment)].compactMap { $0 }).compactMap { folder in
            let file = folder.appending(path: "montra/SKILL.md")
            guard let copy = try? Data(contentsOf: file), seen.insert(file.resolvingSymlinksInPath().path).inserted, copy != Data(text.utf8) else { return nil }
            return ("\(file.path) isn't the skill this montra brings", "Run `montra skill --into \(folder.path)`, which replaces it. If someone else has a newer montra, update yours first.")
        }
    }

    /// The folders above the project, to the top of its repo: agents look there too. None outside a repo.
    private var placesAbove: [URL] {
        func isTop(_ folder: URL) -> Bool { FileManager.default.fileExists(atPath: folder.appending(path: ".git").path) }
        var above: [URL] = [], place = root.standardizedFileURL
        while !isTop(place) {
            guard place.path != "/" else { return [] }
            place = place.deletingLastPathComponent()
            above.append(place)
        }
        return above
    }

    /// Claude Code can be told to keep its own things elsewhere, and then it doesn't look in `~/.claude`.
    private static func ownFolder(_ environment: [String: String]) -> URL? {
        environment["CLAUDE_CONFIG_DIR"].flatMap { $0.isEmpty ? nil : URL(filePath: $0).appending(path: "skills") }
    }

    /// What to tell someone whose coding agent doesn't know montra: no agent's folder has the skill, in the project, above it
    /// in its repo, or at home. One copy is enough: whoever chose one agent's folder isn't told to add the other.
    public func missingSkill(home: URL, environment: [String: String] = ProcessInfo.processInfo.environment) -> (message: String, fix: String)? {
        guard wantsHints(environment) else { return nil }
        let own = Self.ownFolder(environment)
        let folders = ([root] + placesAbove).flatMap { place in Self.skillFolders.map { place.appending(path: $0) } } + [own ?? home.appending(path: Self.skillFolders[0]), home.appending(path: Self.skillFolders[1])]
        guard !folders.contains(where: { FileManager.default.fileExists(atPath: $0.appending(path: "montra/SKILL.md").path) }) else { return nil }
        return ("montra's skill isn't in this repo or in \(own?.path ?? "your home folder"), so a coding agent here doesn't know what montra can do",
                "Run `montra skill --install` and commit what it writes, or `montra skill \(own.map { "--into \($0.path)" } ?? "--install --global")` for every repo on this Mac.")
    }
}

/// Whether anybody reads a hint. A build server has no one to install or write anything, and says the same each time.
public func wantsHints(_ environment: [String: String]) -> Bool {
    ["", "0", "false"].contains(environment["CI"]?.lowercased() ?? "")
}
