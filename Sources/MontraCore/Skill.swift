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
    public func outdatedSkills(_ text: String, home: URL? = nil) -> [(message: String, fix: String)] {
        var seen: Set<String> = []
        return [(root, "", "--install"), (home, "~/", "--install --global")].flatMap { place, prefix, install -> [(message: String, fix: String)] in
            guard let place else { return [] }
            func file(_ folder: String) -> URL { place.appending(path: "\(folder)/montra/SKILL.md") }
            let everywhere = Self.skillFolders.allSatisfy { FileManager.default.fileExists(atPath: file($0).path) }
            return Self.skillFolders.compactMap { folder in
                guard let copy = try? Data(contentsOf: file(folder)), seen.insert(file(folder).resolvingSymlinksInPath().path).inserted, copy != Data(text.utf8) else { return nil }
                return ("\(prefix)\(folder)/montra/SKILL.md isn't the skill this montra brings",
                        "Run `montra skill \(everywhere ? install : "--into \(prefix)\(folder)")`, which replaces it. If someone else has a newer montra, update yours first.")
            }
        }
    }
}
