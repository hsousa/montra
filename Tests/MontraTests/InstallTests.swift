import Foundation
import MontraCore
import Testing

/// `scripts/install.sh` in a small repo, with a stand-in for `swift` that "builds" a script.
@Suite struct InstallTests {
    let home: URL, repo: URL
    let files = FileManager.default

    init() throws {
        home = files.temporaryDirectory.resolvingSymlinksInPath().appending(path: "montra-install-\(UUID().uuidString)")
        repo = home.appending(path: "repo")
        for folder in ["repo/scripts", "repo/frames", "repo/models", "tools"] {
            try files.createDirectory(at: home.appending(path: folder), withIntermediateDirectories: true)
        }
        let script = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../scripts/install.sh").standardizedFileURL
        try files.copyItem(at: script, to: repo.appending(path: "scripts/install.sh"))
        try write("one", "repo/frames/one.png")
        try write("one", "repo/models/one.glb")
        try write(".build/\n", "repo/.gitignore")
        try write("#!/bin/bash\nmkdir -p .build/release && printf '#!/bin/bash\\necho \"$0\"\\n' > .build/release/montra && chmod +x .build/release/montra\n", "tools/swift")
        try files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: home.appending(path: "tools/swift").path)
        try run("git init -q && git add -A && git -c user.name=t -c user.email=t@t -c commit.gpgsign=false commit -qm one")
    }

    func write(_ text: String, _ path: String) throws { try Data(text.utf8).write(to: home.appending(path: path)) }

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

    func install(_ arguments: String = "") throws {
        let result = try run("scripts/install.sh \(arguments)")
        #expect(result.status == 0, "\(result.output)")
    }
    var command: URL { home.appending(path: ".local/bin/montra") }
    var builds: [String] { ((try? files.contentsOfDirectory(atPath: home.appending(path: ".local/share/montra/builds").path)) ?? []).sorted() }
    /// The folder of the build the command is a link to.
    var current: URL { command.resolvingSymlinksInPath().deletingLastPathComponent().deletingLastPathComponent() }

    @Test func eachBuildKeepsItsFiles() throws {
        defer { try? files.removeItem(at: home) }
        // As an older script left it.
        try files.createDirectory(at: home.appending(path: ".local/share/montra/frames"), withIntermediateDirectories: true)
        try files.createDirectory(at: home.appending(path: ".local/bin"), withIntermediateDirectories: true)
        try write("old", ".local/bin/montra")
        try install()
        let first = current
        #expect(!files.fileExists(atPath: home.appending(path: ".local/share/montra/frames").path))
        #expect(files.fileExists(atPath: first.appending(path: "share/montra/frames/one.png").path))
        #expect(files.fileExists(atPath: first.appending(path: "share/montra/models/one.glb").path))
        let commit = try run("git rev-parse --short HEAD").output
        #expect(try String(contentsOf: first.appending(path: "share/montra/build"), encoding: .utf8) == commit)

        try write("two", "repo/frames/two.png")
        Thread.sleep(forTimeInterval: 1.1)
        try install()
        #expect(current != first)
        #expect(files.fileExists(atPath: current.appending(path: "share/montra/frames/two.png").path))
        #expect(!files.fileExists(atPath: first.appending(path: "share/montra/frames/two.png").path))
        #expect(try String(contentsOf: current.appending(path: "share/montra/build"), encoding: .utf8).hasSuffix(" with changes\n"))

        try install("--back")
        #expect(current == first)
        #expect(try run("scripts/install.sh --back").status == 1)
        #expect(current == first)
    }

    @Test func aFailedBuildChangesNothing() throws {
        defer { try? files.removeItem(at: home) }
        try install()
        let first = current, before = builds
        try write("#!/bin/bash\nexit 1\n", "tools/swift")
        #expect(try run("scripts/install.sh").status != 0)
        #expect(current == first)
        #expect(builds == before)
    }

    @Test func keepsTheLastFive() throws {
        defer { try? files.removeItem(at: home) }
        for day in 1...7 {
            try files.createDirectory(at: home.appending(path: ".local/share/montra/builds/2026010\(day)-000000-abc-1/bin"), withIntermediateDirectories: true)
        }
        try install()
        #expect(builds.count == 5)
        #expect(builds.first == "20260104-000000-abc-1")
        #expect(builds.last == current.lastPathComponent)
    }

    @Test func saysWhatItWasBuiltFrom() throws {
        defer { try? files.removeItem(at: home) }
        try files.createDirectory(at: home.appending(path: "x/share/montra"), withIntermediateDirectories: true)
        let installed = home.appending(path: "x/bin/montra")
        #expect(Tool.label(installed) == Tool.version)
        try write("97d47ce\n", "x/share/montra/build")
        #expect(Tool.label(installed) == "\(Tool.version)-dev (97d47ce)")
        #expect(Tool.label(repo.appending(path: ".build/release/montra")) == "\(Tool.version)-dev (built in \(repo.path))")
    }
}
