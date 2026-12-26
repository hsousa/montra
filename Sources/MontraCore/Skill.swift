import Foundation

extension Project {
    /// Where coding agents look for skills in a repo. One is often a link to the other.
    static let skillFolders = [".claude/skills", ".agents/skills"]

    /// The repo's copies of montra's skill that aren't `text`, the one this montra brings. They are copied in once, so
    /// nothing else says that an update of montra left them behind.
    public func outdatedSkills(_ text: String) -> [(message: String, fix: String)] {
        var seen: Set<String> = []
        return Self.skillFolders.compactMap { folder in
            let path = "\(folder)/montra/SKILL.md", file = root.appending(path: path)
            guard let copy = try? Data(contentsOf: file), seen.insert(file.resolvingSymlinksInPath().path).inserted, copy != Data(text.utf8) else { return nil }
            return ("\(path) isn't the skill this montra brings", "Run `montra skill --into \(folder)`, which replaces it. If someone else has a newer montra, update yours first.")
        }
    }
}
