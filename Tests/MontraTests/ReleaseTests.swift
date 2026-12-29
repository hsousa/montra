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
        for folder in ["repo/scripts", "repo/frames", "repo/models", "repo/Sources/MontraCore", "repo/release-notes/next", "tools"] {
            try files.createDirectory(at: home.appending(path: folder), withIntermediateDirectories: true)
        }
        for script in ["release.sh", "release-notes.sh"] {
            let file = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../scripts/\(script)").standardizedFileURL
            try files.copyItem(at: file, to: repo.appending(path: "scripts/\(script)"))
        }
        try write("NEW: All of it.\n", "repo/release-notes/next/87.txt")
        try write("one", "repo/frames/one.png")
        try write("one", "repo/models/one.glb")
        try write("credits", "repo/README.md")
        try write("terms", "repo/LICENSE")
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
              "release create") [ -f "$4" ] && echo "$3 false" >> "$HOME/releases" && cp "$4" "$HOME/published.zip" && cp "${10}" "$HOME/published.md" && git -C "$HOME/origin.git" tag "$3" "$6" ;;
              "release download") cp "$HOME/published.zip" "$7/$5" ;;
              "repo view") grep -q "^$3 " "$HOME/repos" && sed -n "s|^$3 ||p" "$HOME/repos" ;;
              "repo clone") git clone -q "$HOME/tap.git" "$4" 2>/dev/null && git -C "$4" config user.name t && git -C "$4" config user.email t@t && git -C "$4" config commit.gpgsign false ;;
            esac
            """)
        try write("", "releases")
        try write("hsousa/montra PUBLIC\nhsousa/homebrew-tap PUBLIC\n", "repos")
        for name in ["codesign", "strip", "xcodegen"] { try tool("tools/\(name)", "") }
        try run("git init -q -b main && git config user.name t && git config user.email t@t && git config commit.gpgsign false")
        try run("git init -q --bare -b main ../origin.git && git remote add origin ../origin.git && git add -A && git commit -qm one && git push -q origin main")
        try run("git init -q --bare -b main ../tap.git")
    }

    func write(_ text: String, _ path: String) throws { try Data(text.utf8).write(to: home.appending(path: path)) }
    func version(_ number: String) throws { try write("    public static let version = \"\(number)\"\n", "repo/\(Self.source)") }
    /// A stand-in that notes how it was called.
    func tool(_ path: String, _ body: String) throws {
        try write("#!/bin/bash\necho \"$(basename \"$0\") $*\" >> \"$HOME/calls\"\n\(body)\n", path)
        try files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: home.appending(path: path).path)
    }
    /// Lands a change on main.
    func land(_ path: String, _ text: String, _ message: String = "a change") throws {
        try write(text, "repo/\(path)")
        let result = try run("git add -A && git commit -qm '\(message)' && git push -q origin HEAD:main")
        #expect(result.status == 0, "\(result.output)")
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
    /// What people get from Homebrew.
    func formula() throws -> String { try run("git -C ../tap.git show main:Formula/montra.rb").output }
    /// What origin's main has in the file with the version.
    func onMain() throws -> String { try run("git -C ../origin.git show main:\(Self.source)").output }

    @Test func showsThePlanAndPublishesNothing() throws {
        defer { try? files.removeItem(at: home) }
        let plan = try run("scripts/release.sh")
        #expect(plan.status == 0, "\(plan.output)")
        #expect(plan.output.contains("raises the version to 0.13.0"))
        #expect(plan.output.contains("- All of it. (#87)"))
        #expect(!calls.contains("swift") && !calls.contains("submit") && !calls.contains("create"))
        #expect(try onMain().contains("0.12.0"))
    }

    @Test func publishesAndRaisesTheVersion() throws {
        defer { try? files.removeItem(at: home) }
        let commit = try run("git rev-parse HEAD").output.trimmingCharacters(in: .whitespacesAndNewlines)
        // Something else lands in between.
        try run("git clone -q ../origin.git ../other && git -C ../other -c user.name=t -c user.email=t@t -c commit.gpgsign=false commit -q --allow-empty -m two")
        try run("cd ../other && echo 'NEW: Later.' > release-notes/next/88.txt && echo 'FIXED: Also later.' >> release-notes/next/87.txt && git add -A && git -c user.name=t -c user.email=t@t -c commit.gpgsign=false commit -q --amend -m two")
        try tool("tools/strip", #"git -C "$HOME/other" push -q origin main"#)

        let result = try run("scripts/release.sh --confirm")
        #expect(result.status == 0, "\(result.output)")
        #expect(calls.contains("codesign --force --options runtime --timestamp --sign BBBB"))
        #expect(calls.contains("smoke.sh .montra/dev/release/montra-0.12.0-macos-arm64/bin/montra"))
        #expect(calls.contains("--target \(commit) "))
        #expect(try onMain().contains("\"0.13.0\""))
        #expect(try run("git -C ../origin.git log --format=%s main").output == "Raise the version to 0.13.0\ntwo\none\n")
        let page = "## New\n\n- All of it. (#87)\n\n"
        #expect(try String(contentsOf: home.appending(path: "published.md"), encoding: .utf8) == page)
        #expect(try run("git -C ../origin.git show main:release-notes/0.12.0.md").output == page)
        // What landed meanwhile isn't in this release.
        #expect(try run("git -C ../origin.git show main:release-notes/next/87.txt main:release-notes/next/88.txt").output == "FIXED: Also later.\nNEW: Later.\n")
        let archive = try run("unzip -Z1 ../published.zip").output.split(separator: "\n").filter { !$0.hasSuffix("/") }.sorted()
        #expect(archive == ["LICENSE", "README.md", "bin/montra", "share/montra/frames/one.png", "share/montra/models/one.glb"].map { "montra-0.12.0-macos-arm64/\($0)" })
    }

    @Test func homebrewInstallsTheArchive() throws {
        defer { try? files.removeItem(at: home) }
        let result = try run("scripts/release.sh --confirm")
        #expect(result.status == 0, "\(result.output)")
        let sum = try run("shasum -a 256 ../published.zip").output.prefix(64)
        #expect(try formula().contains("url \"https://github.com/hsousa/montra/releases/download/0.12.0/montra-0.12.0-macos-arm64.zip\""))
        #expect(try formula().contains("sha256 \"\(sum)\""))
        #expect(try run("git -C ../tap.git log --format=%s main").output == "montra 0.12.0\n")
    }

    @Test func goesOnWhenTheTapCannotBePushed() throws {
        defer { try? files.removeItem(at: home) }
        try write("#!/bin/bash\nexit 1\n", "tap.git/hooks/pre-receive")
        try files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: home.appending(path: "tap.git/hooks/pre-receive").path)
        let stopped = try run("scripts/release.sh --confirm")
        #expect(stopped.status == 1 && stopped.output.contains("run this again"), "\(stopped.output)")
        // Raised, the next run would be about the next release and leave Homebrew behind.
        #expect(try onMain().contains("0.12.0"))
        try files.removeItem(at: home.appending(path: "tap.git/hooks/pre-receive"))
        for _ in 1...2 {
            let again = try run("scripts/release.sh --confirm")
            #expect(again.status == 0, "\(again.output)")
            #expect(try formula().contains("/0.12.0/"))
            #expect(try onMain().contains("0.13.0"))
            // As if only the version were left to raise: the tap already has the formula.
            try land(Self.source, "    public static let version = \"0.12.0\"\n")
        }
        #expect(try run("git -C ../tap.git log --format=%s main").output == "montra 0.12.0\n")
    }

    @Test func homebrewNeedsPublicRepos() throws {
        defer { try? files.removeItem(at: home) }
        try write("hsousa/montra PRIVATE\n", "repos")
        let result = try run("scripts/release.sh --confirm")
        #expect(result.status == 1)
        #expect(result.output.contains("hsousa/montra isn't public"), "\(result.output)")
        #expect(result.output.contains("can't see hsousa/homebrew-tap"), "\(result.output)")
        #expect(!calls.contains("swift") && !calls.contains("release create"))
    }

    /// The models may only be passed on with their credits, which the README has.
    @Test(arguments: ["LICENSE", "README.md"]) func refusesToShipWithoutItsTerms(_ file: String) throws {
        defer { try? files.removeItem(at: home) }
        try run("git rm -q \(file) && git commit -qm gone && git push -q origin main")
        let result = try run("scripts/release.sh --confirm")
        #expect(result.status != 0 && result.output.contains("there is no \(file)"), "\(result.output)")
        #expect(!calls.contains("swift") && !calls.contains("release create"))
    }

    @Test(arguments: ["tests-fail", "smoke-fails", "answer"]) func aFailurePublishesNothing(_ what: String) throws {
        defer { try? files.removeItem(at: home) }
        try write(#"{"id":"1","status":"Invalid"}"#, what)
        let result = try run("scripts/release.sh --confirm")
        #expect(result.status != 0)
        #expect(!calls.contains("release create"))
        #expect(try onMain().contains("0.12.0"))
        if what == "answer" { #expect(result.output.contains("the log says why")) }
    }

    /// Macs hear of it some seconds after the notary says yes.
    @Test func waitsUntilMacsHearOfTheNotarization() throws {
        defer { try? files.removeItem(at: home) }
        try tool("tools/sleep", "")
        try tool("tools/codesign", #"case "$*" in *--check-notarization*) [ "$(grep -c -e --check-notarization "$HOME/calls")" -ge 3 ] ;; esac"#)
        let result = try run("scripts/release.sh --confirm")
        #expect(result.status == 0, "\(result.output)")
        #expect(calls.contains("release create"))
    }

    @Test func stopsWhenMacsNeverHearOfIt() throws {
        defer { try? files.removeItem(at: home) }
        try tool("tools/sleep", "")
        try tool("tools/codesign", #"case "$*" in *--check-notarization*) exit 3 ;; esac"#)
        let result = try run("scripts/release.sh --confirm")
        #expect(result.status == 1 && result.output.contains("Macs still don't see it"), "\(result.output)")
        #expect(!calls.contains("release create"))
    }

    /// The login keychain stays open while the screen is locked.
    @Test func readsTheNotaryLoginFromTheLoginKeychain() throws {
        defer { try? files.removeItem(at: home) }
        #expect(try run("scripts/release.sh --confirm").status == 0)
        let asked = calls.split(separator: "\n").filter { $0.hasPrefix("xcrun notarytool") }
        #expect(asked.count == 2)
        #expect(asked.allSatisfy { $0.contains("--keychain-profile montra --keychain \(home.path)/Library/Keychains/login.keychain-db") }, "\(asked)")
    }

    @Test func goesOnAfterPublishing() throws {
        defer { try? files.removeItem(at: home) }
        try write("0.12.0 false\n", "releases")
        try write("the archive", "published.zip")
        try run("git push -q origin HEAD:refs/tags/0.12.0")
        let result = try run("scripts/release.sh --next 1.0.0 --confirm")
        #expect(result.status == 0, "\(result.output)")
        #expect(!calls.contains("swift") && !calls.contains("release create"))
        #expect(try onMain().contains("\"1.0.0\""))
        #expect(try run("git -C ../origin.git ls-tree -r --name-only main release-notes").output == "release-notes/0.12.0.md\n")
    }

    @Test func aReleaseItCannotSeeIsNotMissing() throws {
        defer { try? files.removeItem(at: home) }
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
        try land("release-notes/next/90.txt", "BREAKS: `frame` is now `device`.\n")
        let minor = try run("scripts/release.sh")
        #expect(minor.status == 0 && minor.output.contains("## What breaks"), "\(minor.output)")
        try land(Self.source, "    public static let version = \"0.12.1\"\n")
        let patch = try run("scripts/release.sh")
        #expect(patch.status == 1 && patch.output.contains("0.12.1 may not break anything"))
        try land("release-notes/next/90.txt", "FIXED: `frame` works.\n")
        #expect(try run("scripts/release.sh").status == 0)
        try land("release-notes/next/90.txt", "`frame` works.\n")
        #expect(try run("scripts/release.sh").output.contains("a note in release-notes/next can't be read"))
        try run("git rm -q release-notes/next/*")
        try land("other", "x")
        #expect(try run("scripts/release.sh").output.contains("nothing to release"))
    }

    @Test func aChangeNeedsANote() throws {
        defer { try? files.removeItem(at: home) }
        func check() throws -> Int32 { try run("scripts/release-notes.sh check").status }
        func commit(_ path: String, _ text: String, _ message: String = "a change") throws {
            try write(text, "repo/\(path)")
            #expect(try run("git add -A && git commit -qm '\(message)'").status == 0)
        }
        #expect(try check() == 0)
        try commit("README.md", "other credits")
        #expect(try check() == 0)
        try commit("models/one.glb", "two")
        #expect(try run("scripts/release-notes.sh check").output.contains("such as models/one.glb"))
        // A fix of what isn't released yet changes that note.
        try commit("release-notes/next/87.txt", "NEW: All of it, and more.\n")
        #expect(try check() == 0)
        try run("git push -q origin HEAD:main")

        try commit("models/one.glb", "three", "a change\n\nNo-Release-Note: nobody sees it")
        #expect(try check() == 0)
        try run("git push -q origin HEAD:main")
        // Git sees no trailers in a paragraph with "Fixes #N", which has no colon.
        try commit("models/one.glb", "four", "a change\n\nNo-Release-Note: nobody sees it\nFixes #94")
        #expect(try check() == 0)
        try run("git push -q origin HEAD:main")
        // One without a reason, or only spoken of, isn't one.
        try commit("models/one.glb", "five", "a change\n\nThis has no No-Release-Note: line.\n\nNo-Release-Note: \nFixes #94")
        #expect(try check() == 1)
        try commit("release-notes/next/88.txt", "Text without a kind.\n")
        #expect(try run("scripts/release-notes.sh check").output.contains("88.txt: not a line like"))
    }

    @Test func theNextVersionComesAfter() throws {
        defer { try? files.removeItem(at: home) }
        for wrong in ["0.12.0", "0.9.0", "0.13", "next"] { #expect(try run("scripts/release.sh --next \(wrong)").status == 1, "\(wrong)") }
        #expect(try run("scripts/release.sh --next 0.12.1").output.contains("raises the version to 0.12.1"))
    }

    @Test func saysAllThatIsMissing() throws {
        defer { try? files.removeItem(at: home) }
        try write("", "identities")
        try tool("tools/xcrun", "exit 69")
        try run("git rm -q release-notes/next/87.txt && git commit -qm none")
        try write("x", "repo/new")
        let output = try run("scripts/release.sh").output
        for problem in ["aren't committed", "no Developer ID Application certificate", "Apple's notary doesn't answer", "nothing to release"] {
            #expect(output.contains(problem), "\(problem)")
        }
    }
}
