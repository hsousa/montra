import Foundation

/// Git LFS leaves a small text file where a large one goes, until it is downloaded.
public enum LFS {
    private static let start = Data("version https://git-lfs.github.com/spec/v1".utf8)

    /// Throws when `file` is still that text. Reads the file alone, so it needs neither git nor LFS.
    public static func check(_ file: URL, as path: String, field: String?) throws {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return }
        defer { try? handle.close() }
        guard (try? handle.read(upToCount: start.count)) == start else { return }
        throw MontraError(.missing, "it is in Git LFS and hasn't been downloaded", file: path, field: field,
                          fix: "Run `git lfs pull` in the repo. Without Git LFS on this Mac, install it first, from https://git-lfs.com.")
    }
}

extension Project {
    /// A reminder for each file over 1 MB in `screenshots/assets/` that git keeps whole: LFS picks files by path, not by
    /// size. Files git ignores don't count. Says nothing without git or outside a repo.
    public func largeOutsideLFS(_ runner: any CommandRunner = ProcessRunner()) -> [String] {
        func git(_ words: [String]) -> [String] {
            guard let result = try? runner.run(["git"] + words, in: root, timeout: 30), result.status == 0 else { return [] }
            return result.output.split(separator: "\0").map(String.init)
        }
        var sizes: [String: Int] = [:]
        for path in git(["ls-files", "-z", "--cached", "--others", "--exclude-standard", "--", "screenshots/assets"]) {
            let size = (try? FileManager.default.attributesOfItem(atPath: root.appending(path: path).path))?[.size] as? Int
            if let size, size > 1_000_000 { sizes[path] = size }
        }
        guard !sizes.isEmpty else { return [] }
        // Path, "filter" and its value, for each file.
        let told = git(["check-attr", "-z", "filter", "--"] + sizes.keys.sorted())
        return stride(from: 0, to: told.count - 2, by: 3).filter { told[$0 + 2] != "lfs" }.map { index in
            let size = String(format: "%.1f", Double(sizes[told[index]] ?? 0) / 1_000_000)
            return "\(told[index]) is \(size) MB and isn't in Git LFS, so every clone gets every version of it. Move it to a folder LFS tracks; montra's guide shows how"
        }
    }
}
