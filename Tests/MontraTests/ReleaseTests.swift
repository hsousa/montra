import Foundation
import Testing

/// `scripts/release.sh` in a small repo with an origin, and stand-ins for everything that builds, signs or reaches Apple or GitHub.
@Suite struct ReleaseTests {
    let home: URL, repo: URL
    let files = FileManager.default
    static let source = "Sources/MontraCore/Config.swift"

    init() throws {
        home = files.temporaryDirectory.resolvingSymlinksInPath().appending(path: "montra-release-\(UUID().uuidString)")
        repo = home.appending(path: "repo")
        for folder in ["repo/scripts", "repo/frames", "repo/models", "repo/Sources/MontraCore", "tools"] {
            try files.createDirectory(at: home.appending(path: folder), withIntermediateDirectories: true)
        }
        let script = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../scripts/release.sh").standardizedFileURL
        try files.copyItem(at: script, to: repo.appending(path: "scripts/release.sh"))
        try write("one", "repo/frames/one.png")
        try write("one", "repo/models/one.glb")
        try write("credits", "repo/README.md")
        try write(".build/\n.montra/\n", "repo/.gitignore")
        try version("0.12.0")
        try tool("repo/scripts/smoke.sh", #"[ -x "$1" ] && [ ! -e "$HOME/smoke-fails" ]"#)
        try tool("tools/swift", """
            if [ "$1" = test ]; then [ ! -e "$HOME/tests-fail" ]; exit; fi
            number="$(sed -n 's/.*"\\(.*\\)".*/\\1/p' \(Self.source))"
            mkdir -p .build/release && printf '#!/bin/bash\\necho %s\\n' "$number" > .build/release/montra && chmod +x .build/release/montra
            """)
        try tool("tools/security", #"cat "$HOME/identities""#)
        try write("  1) AAAA \"Apple Development: Someone (X)\"\n  2) BBBB \"Developer ID Application: Someone (X)\"\n", "identities")
        try tool("tools/xcrun", #"case "$2" in submit) cat "$HOME/answer" ;; log) echo "the log says why" ;; esac"#)
        try write(#"{"id":"1","status":"Accepted"}"#, "answer")
        // `gh release create` is what makes a release: the list has it from then on.
        try tool("tools/gh", """
            case "$1 $2" in
              "release list") [ ! -e "$HOME/offline" ] && cat "$HOME/releases" ;;
              "release create") [ -f "$4" ] && echo "$3 false" >> "$HOME/releases" && cp "$4" "$HOME/published.zip" ;;
            esac
            """)
        try write("", "releases")
        for name in ["codesign", "strip", "xcodegen"] { try tool("tools/\(name)", "") }
        try run("git init -q -b main && git config user.name t && git config user.email t@t && git config commit.gpgsign false")
        try run("git init -q --bare -b main ../origin.git && git remote add origin ../origin.git && git add -A && git commit -qm one && git push -q origin main")
    }

    func write(_ text: String, _ path: String) throws { try Data(text.utf8).write(to: home.appending(path: path)) }
    func version(_ number: String) throws { try write("    public static let version = \"\(number)\"\n", "repo/\(Self.source)") }
    /// A stand-in that notes how it was called.
    func tool(_ path: String, _ body: String) throws {
        try write("#!/bin/bash\necho \"$(basename \"$0\") $*\" >> \"$HOME/calls\"\n\(body)\n", path)
        try files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: home.appending(path: path).path)
    }
    func notes(_ breaks: String, _ version: String = "0.12.0") throws {
        try files.createDirectory(at: repo.appending(path: ".montra/dev/release"), withIntermediateDirectories: true)
        try write("## What breaks\n\n\(breaks)\n\n## What is new\n\n- All of it\n", "repo/.montra/dev/release/notes-\(version).md")
    }

    @discardableResult func run(_ command: String) throws -> (status: Int32, output: String) {
        let process = Process(), pipe = Pipe()
        process.executableURL = URL(filePath: "/bin/bash")
        process.arguments = ["-c", command]
        process.currentDirectoryURL = repo
        process.environment = ["PATH": home.appending(path: "tools").path + ":/usr/bin:/bin:/usr/sbin", "HOME": home.path]
        (process.standardOutput, process.standardError) = (pipe, pipe)
        try process.run()
        let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        return (process.terminationStatus, output)
    }
    var calls: String { (try? String(contentsOf: home.appending(path: "calls"), encoding: .utf8)) ?? "" }
    /// What origin's main has in the file with the version.
    func onMain() throws -> String { try run("git -C ../origin.git show main:\(Self.source)").output }

    @Test func showsThePlanAndPublishesNothing() throws {
        defer { try? files.removeItem(at: home) }
        // Without notes it drafts them, and that is what is in the way.
        let first = try run("scripts/release.sh")
        #expect(first.status == 1)
        #expect(first.output.contains("the notes aren't written: .montra/dev/release/notes-0.12.0.md"))
        #expect(try run("scripts/release.sh --confirm").status == 1)

        try notes("Nothing.")
        let plan = try run("scripts/release.sh")
        #expect(plan.status == 0, "\(plan.output)")
        #expect(plan.output.contains("raises the version to 0.13.0"))
        #expect(!calls.contains("swift") && !calls.contains("submit") && !calls.contains("create"))
        #expect(try onMain().contains("0.12.0"))
    }

    @Test func publishesAndRaisesTheVersion() throws {
        defer { try? files.removeItem(at: home) }
        try notes("Nothing.")
        let commit = try run("git rev-parse HEAD").output.trimmingCharacters(in: .whitespacesAndNewlines)
        // Something else lands in between.
        try run("git clone -q ../origin.git ../other && git -C ../other -c user.name=t -c user.email=t@t -c commit.gpgsign=false commit -q --allow-empty -m two")
        try tool("tools/strip", #"git -C "$HOME/other" push -q origin main"#)

        let result = try run("scripts/release.sh --confirm")
        #expect(result.status == 0, "\(result.output)")
        #expect(calls.contains("codesign --force --options runtime --timestamp --sign BBBB"))
        #expect(calls.contains("smoke.sh .montra/dev/release/montra-0.12.0-macos-arm64/bin/montra"))
        #expect(calls.contains("--target \(commit) "))
        #expect(try onMain().contains("\"0.13.0\""))
        #expect(try run("git -C ../origin.git log --format=%s main").output == "Raise the version to 0.13.0\ntwo\none\n")
        let archive = try run("unzip -Z1 ../published.zip").output.split(separator: "\n").filter { !$0.hasSuffix("/") }.sorted()
        #expect(archive == ["README.md", "bin/montra", "share/montra/frames/one.png", "share/montra/models/one.glb"].map { "montra-0.12.0-macos-arm64/\($0)" })
    }

    @Test(arguments: ["tests-fail", "smoke-fails", "answer"]) func aFailurePublishesNothing(_ what: String) throws {
        defer { try? files.removeItem(at: home) }
        try notes("Nothing.")
        try write(#"{"id":"1","status":"Invalid"}"#, what)
        let result = try run("scripts/release.sh --confirm")
        #expect(result.status != 0)
        #expect(!calls.contains("release create"))
        #expect(try onMain().contains("0.12.0"))
        if what == "answer" { #expect(result.output.contains("the log says why")) }
    }

    @Test func goesOnAfterPublishing() throws {
        defer { try? files.removeItem(at: home) }
        try write("0.12.0 false\n", "releases")
        let result = try run("scripts/release.sh --next 1.0.0 --confirm")
        #expect(result.status == 0, "\(result.output)")
        #expect(!calls.contains("swift") && !calls.contains("release create"))
        #expect(try onMain().contains("\"1.0.0\""))
    }

    @Test func aReleaseItCannotSeeIsNotMissing() throws {
        defer { try? files.removeItem(at: home) }
        try notes("Nothing.")
        try write("", "offline")
        let offline = try run("scripts/release.sh --confirm")
        #expect(offline.status == 1 && offline.output.contains("can't read the releases on GitHub"))
        try files.removeItem(at: home.appending(path: "offline"))
        try write("0.12.0 true\n", "releases")
        let draft = try run("scripts/release.sh --confirm")
        #expect(draft.status == 1 && draft.output.contains("GitHub has a draft of 0.12.0"))
    }

    @Test func onlyAMinorVersionBreaks() throws {
        defer { try? files.removeItem(at: home) }
        try notes("- `frame` is now `device`.")
        #expect(try run("scripts/release.sh").status == 0)
        try version("0.12.1")
        try run("git commit -qam patch && git push -q origin main")
        try notes("- `frame` is now `device`.", "0.12.1")
        let result = try run("scripts/release.sh")
        #expect(result.status == 1 && result.output.contains("0.12.1 may not break anything"))
        try notes("Nothing.", "0.12.1")
        #expect(try run("scripts/release.sh").status == 0)
        try notes("", "0.12.1")
        #expect(try run("scripts/release.sh").output.contains("nothing under"))
    }

    @Test func theNextVersionComesAfter() throws {
        defer { try? files.removeItem(at: home) }
        try notes("Nothing.")
        for wrong in ["0.12.0", "0.9.0", "0.13", "next"] { #expect(try run("scripts/release.sh --next \(wrong)").status == 1, "\(wrong)") }
        #expect(try run("scripts/release.sh --next 0.12.1").output.contains("raises the version to 0.12.1"))
    }

    @Test func saysAllThatIsMissing() throws {
        defer { try? files.removeItem(at: home) }
        try write("", "identities")
        try tool("tools/xcrun", "exit 69")
        try write("x", "repo/new")
        let output = try run("scripts/release.sh").output
        for problem in ["aren't committed", "no Developer ID Application certificate", "Apple's notary doesn't answer", "the notes aren't written"] {
            #expect(output.contains(problem), "\(problem)")
        }
    }
}
