import Foundation
import Testing
@testable import MontraCore

let sample = """
{ "app": { "bundleId": "com.example.app", "product": "build/Example.app" },
  "locales": [{ "id": "en" }, { "id": "pt-BR" }],
  "devices": { "phone": { "simulator": "Phone" },
               "duo-inner": { "simulator": "Duo", "pose": "inner" }, "duo-outer": { "simulator": "Duo", "pose": "outer" } },
  "capture": { "arguments": ["-demo"], "settle": { "after": 0, "stableFor": 0.25, "timeout": 5 } },
  "screens": { "home": {}, "result": { "arguments": ["-case", "1-4"] } } }
"""

@Suite struct ConfigTests {
    private func error(_ text: String) -> MontraError? {
        #expect(throws: MontraError.self) { try Project.parse(Data(text.utf8)) }
    }

    @Test func saysWhenTheCopiedSkillIsOld() throws {
        let files = FileManager.default, root = files.temporaryDirectory.appending(path: "montra-skill-\(UUID().uuidString)")
        defer { try? files.removeItem(at: root) }
        let project = Project(root: root, config: try Project.parse(Data(sample.utf8)))
        #expect(project.outdatedSkills("new").isEmpty) // no copy, no advice
        let copy = root.appending(path: ".agents/skills/montra/SKILL.md")
        try files.createDirectory(at: copy.deletingLastPathComponent(), withIntermediateDirectories: true)
        try files.createDirectory(at: root.appending(path: ".claude"), withIntermediateDirectories: true)
        try Data("old".utf8).write(to: copy)
        #expect(project.outdatedSkills("new").map(\.message) == [".agents/skills/montra/SKILL.md isn't the skill this montra brings"])
        // Who chose one folder isn't given another.
        #expect(project.outdatedSkills("new").first?.fix.contains("montra skill --into .agents/skills") == true)
        // The same folder under two names is one copy.
        try files.createSymbolicLink(atPath: root.appending(path: ".claude/skills").path, withDestinationPath: "../.agents/skills")
        #expect(project.outdatedSkills("new").count == 1)
        #expect(project.outdatedSkills("old").isEmpty)
    }

    @Test func installsTheSameSkillForEveryAgent() throws {
        let files = FileManager.default, root = scratch()
        defer { try? files.removeItem(at: root) }
        let project = Project(root: root, config: try Project.parse(Data(sample.utf8)))
        let paths = [".claude/skills/montra/SKILL.md", ".agents/skills/montra/SKILL.md"]
        func copies() -> [String?] { paths.map { try? String(contentsOf: root.appending(path: $0), encoding: .utf8) } }
        #expect(try Project.installSkill("old", in: root) == paths)
        #expect(copies() == ["old", "old"])
        // One was edited: both are named with the command that makes them the same again.
        try Data("edited".utf8).write(to: root.appending(path: paths[1]))
        let outdated = project.outdatedSkills("old")
        #expect(outdated.map(\.message) == ["\(paths[1]) isn't the skill this montra brings"])
        #expect(outdated.first?.fix.contains("montra skill --install") == true)
        _ = try Project.installSkill("new", in: root)
        #expect(copies() == ["new", "new"])
        #expect(project.outdatedSkills("new").isEmpty)
        // A repo that linked one to the other keeps its link.
        try files.removeItem(at: root.appending(path: ".claude/skills/montra"))
        try files.createSymbolicLink(atPath: root.appending(path: ".claude/skills/montra").path, withDestinationPath: "../../.agents/skills/montra")
        _ = try Project.installSkill("newer", in: root)
        #expect(copies() == ["newer", "newer"])
        #expect((try? files.destinationOfSymbolicLink(atPath: root.appending(path: ".claude/skills/montra").path)) != nil)
    }

    /// Claude Code takes the personal copy over the repo's, so an old one there hides a new one here.
    @Test func looksAtTheSkillsOfThisMacToo() throws {
        let files = FileManager.default, root = scratch(), home = scratch()
        defer { for folder in [root, home] { try? files.removeItem(at: folder) } }
        let project = Project(root: root, config: try Project.parse(Data(sample.utf8)))
        _ = try Project.installSkill("new", in: root)
        #expect(project.outdatedSkills("new", home: home).isEmpty) // none there, no advice
        _ = try Project.installSkill("old", in: home)
        let both = project.outdatedSkills("new", home: home)
        #expect(both.map(\.message) == ["~/.claude/skills/montra/SKILL.md isn't the skill this montra brings", "~/.agents/skills/montra/SKILL.md isn't the skill this montra brings"])
        #expect(both.allSatisfy { $0.fix.contains("`montra skill --install --global`") })
        try files.removeItem(at: home.appending(path: ".agents"))
        let one = project.outdatedSkills("new", home: home)
        #expect(one.count == 1 && one.first?.fix.contains("`montra skill --into ~/.claude/skills`") == true)
        // A project that is the home folder has one set of copies.
        #expect(Project(root: home, config: project.config).outdatedSkills("new", home: home).count == 1)
    }

    @Test func saysWhenNoAgentFindsTheSkill() throws {
        let files = FileManager.default, repo = scratch(), home = scratch(), root = repo.appending(path: "apps/one")
        defer { for folder in [repo, home] { try? files.removeItem(at: folder) } }
        try files.createDirectory(at: root, withIntermediateDirectories: true)
        try files.createDirectory(at: repo.appending(path: ".git"), withIntermediateDirectories: true)
        let project = Project(root: root, config: try Project.parse(Data(sample.utf8)))
        let hint = try #require(project.missingSkill(home: home, environment: [:]))
        #expect(hint.fix.contains("`montra skill --install`") && hint.fix.contains("--global"))
        #expect(project.missingSkill(home: home, environment: ["CI": "true"]) == nil)
        #expect(project.missingSkill(home: home, environment: ["CI": "false"]) != nil)
        // One agent's folder is enough, in the project, above it in the repo, at home, or where Claude Code was told to look.
        let config = home.appending(path: "elsewhere")
        for (folder, environment) in [(root.appending(path: ".agents/skills"), [:]), (repo.appending(path: ".claude/skills"), [:]), (home.appending(path: ".claude/skills"), [:]),
                                      (config.appending(path: "skills"), ["CLAUDE_CONFIG_DIR": config.path])] {
            let file = try Project.writeSkill("any", into: folder)
            #expect(project.missingSkill(home: home, environment: environment) == nil, "\(folder.path)")
            try files.removeItem(at: file)
        }
        #expect(project.missingSkill(home: home, environment: [:]) != nil)
        // Then it doesn't look in ~/.claude, where --global writes.
        let usual = try Project.writeSkill("any", into: home.appending(path: ".claude/skills"))
        #expect(project.missingSkill(home: home, environment: ["CLAUDE_CONFIG_DIR": config.path])?.fix.contains("`montra skill --into \(config.path)/skills`") == true)
        try files.removeItem(at: usual)
        // It still says when those copies are old. The other agents' folder at home counts as ever.
        for (folder, environment) in [(config.appending(path: "skills"), ["CLAUDE_CONFIG_DIR": config.path]), (repo.appending(path: ".claude/skills"), [:])] {
            let file = try Project.writeSkill("old", into: folder)
            #expect(project.outdatedSkills("new", home: home, environment: environment).map(\.fix).first?.contains("`montra skill --into \(folder.path)`") == true)
            #expect(project.outdatedSkills("old", home: home, environment: environment).isEmpty)
            try files.removeItem(at: file)
        }
        let others = try Project.writeSkill("any", into: home.appending(path: ".agents/skills"))
        #expect(project.missingSkill(home: home, environment: ["CLAUDE_CONFIG_DIR": config.path]) == nil)
        try files.removeItem(at: others)
        // Above the repo is somebody else's.
        try files.createDirectory(at: root.appending(path: ".git"), withIntermediateDirectories: true)
        try Project.writeSkill("any", into: repo.appending(path: ".claude/skills"))
        #expect(project.missingSkill(home: home, environment: [:]) != nil)
    }

    @Test func warnsOfLargeFilesOutsideLFS() throws {
        // The project is a folder of the repo, as in one with several apps.
        let files = FileManager.default, repo = scratch(), root = repo.appending(path: "app")
        defer { try? files.removeItem(at: repo) }
        let project = Project(root: root, config: try Project.parse(Data(sample.utf8)))
        func write(_ path: String, _ size: Int) throws {
            let file = root.appending(path: path)
            try files.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(count: size).write(to: file)
        }
        func git(_ words: String...) throws { try ProcessRunner().check(["git"] + words, in: repo, fix: "") }
        for path in ["large/beach.jpg", "praia é.jpg", "ignored.jpg", "gone.jpg"] { try write("screenshots/assets/\(path)", 2_500_000) }
        try write("screenshots/assets/small.jpg", 1_000_000)
        try write("screenshots/other.jpg", 2_500_000)
        #expect(project.largeOutsideLFS() == []) // not a git repo

        try git("init", "-q")
        try Data("app/screenshots/assets/large/** filter=lfs diff=lfs merge=lfs -text\n".utf8).write(to: repo.appending(path: ".gitattributes"))
        try Data("ignored.jpg\n".utf8).write(to: repo.appending(path: ".gitignore"))
        // Listed by git, but no longer there. `-N` stores no content, so it doesn't need LFS.
        try git("add", "-N", "app/screenshots/assets/gone.jpg")
        try files.removeItem(at: root.appending(path: "screenshots/assets/gone.jpg"))
        let warnings = project.largeOutsideLFS()
        #expect(warnings.count == 1)
        #expect(warnings.first?.hasPrefix("screenshots/assets/praia é.jpg is 2.5 MB and isn't in Git LFS") == true)
        struct NoGit: CommandRunner {
            func run(_: [String], in _: URL?, timeout _: TimeInterval, stop _: Stop?) throws -> CommandResult { .init(status: 127) }
        }
        #expect(project.largeOutsideLFS(NoGit()) == [])
    }

    @Test func reads() throws {
        let config = try Project.parse(Data(sample.utf8))
        #expect(config.devices["duo-inner"]?.pose == .inner)
        #expect(config.screens["result"]?.arguments == ["-case", "1-4"])
    }

    @Test(arguments: [
        ("\"bundleId\": \"com.example.app\", ", "", "app.bundleId"),
        ("\"pose\": \"inner\"", "\"poze\": \"inner\"", "devices.duo-inner.poze"),
        ("\"pose\": \"inner\"", "\"pose\": \"flat\"", "devices.duo-inner.pose"),
        ("{ \"id\": \"pt-BR\" }", "{ \"id\": 4 }", "locales.1.id"),
        ("{ \"id\": \"pt-BR\" }", "{ \"id\": \"en\" }", "locales"),
        ("\"product\"", "\"appStoreId\": \"my app\", \"product\"", "app.appStoreId"),
        ("\"capture\"", "\"clock\": \"2026-02-31T12:41\", \"capture\"", "clock"),
        ("{ \"app\"", "{ \"montra\": \"latest\", \"app\"", "montra"),
        ("\"capture\"", "\"clock\": \"noon\", \"capture\"", "clock"),
        ("\"home\"", "\"../home\"", "screens"),
        ("\"1-4\"] }", "\"1-4\"], \"test\": \"UI/Shots/testX\" }", "screens.result"),
        ("\"arguments\": [\"-case\", \"1-4\"]", "\"test\": \"testX\"", "screens.result.test"),
        ("\"home\": {}", "\"home\": { \"steps\": [{ \"tap\": \"a\" }, { \"tap\": \"a\", \"type\": \"b\" }] }", "screens.home.steps.1"),
        ("\"home\": {}", "\"home\": { \"steps\": [{ \"waitFor\": \"a\", \"optional\": true }] }", "screens.home.steps.0.optional"),
        ("\"home\": {}", "\"home\": { \"parts\": { \"card\": \"\" } }", "screens.home.parts.card"),
        ("\"home\": {}", "\"home\": { \"parts\": { \"card\": \"a\" }, \"test\": \"UI/Shots/testX\" }", "screens.home"),
        ("\"home\": {}", "\"home\": { \"file\": \"/tmp/home.png\" }", "screens.home.file"),
        ("\"home\": {}", "\"home\": { \"url\": \"https://example.com\" }", "screens.home.url"),
        ("\"home\": {}", "\"home\": { \"url\": \"settings\" }", "screens.home.url"),
        ("\"home\": {}", "\"home\": { \"url\": \"app://a\", \"steps\": [{ \"tap\": \"a\" }] }", "screens.home"),
        ("\"arguments\": [\"-case\", \"1-4\"]", "\"arguments\": [], \"file\": \"home.png\"", "screens.result"),
        ("\"home\": {}", "\"home\": { \"home\": { \"items\": [] } }", "screens.home.home.items"),
        ("\"home\": {}", "\"home\": { \"home\": { \"items\": [{ \"widget\": \"Next\" }] } }", "screens.home.home.items.0.size"),
        ("\"home\": {}", "\"home\": { \"home\": { \"items\": [{ \"app\": \"app\" }, { \"size\": \"small\" }] } }", "screens.home.home.items.1"),
        ("\"home\": {}", "\"home\": { \"home\": { \"items\": [{ \"app\": \"app\" }], \"wallpaper\": \"/tmp/a.png\" } }", "screens.home.home.wallpaper"),
        ("\"home\": {}", "\"home\": { \"arguments\": [], \"home\": { \"items\": [{ \"app\": \"app\" }] } }", "screens.home"),
        ("\"capture\"", "\"exports\": { \"web\": { \"to\": \"../a.png\", \"screens\": [\"home\"] } }, \"capture\"", "exports.web.to"),
        ("\"capture\"", "\"exports\": { \"web\": { \"to\": \"a.png\", \"screens\": [\"hme\"] } }, \"capture\"", "exports.web.screens"),
        ("\"capture\"", "\"exports\": { \"web\": { \"to\": \"{locale}.png\", \"screens\": [\"home\"] } }, \"capture\"", "exports.web.to"),
        ("\"capture\"", "\"exports\": { \"web\": { \"to\": \"{locale}/{device}.png\", \"screens\": [\"home\"], \"frame\": \"own\", \"part\": \"card\" } }, \"capture\"", "exports.web"),
        ("\"capture\"", "\"exports\": { \"web\": { \"to\": \"{locale}/{device}.png\", \"screens\": [\"home\"], \"model\": \"iphone-duo\" } }, \"capture\"", "exports.web.width"),
        ("\"capture\"", "\"exports\": { \"web\": { \"to\": \"{locale}/{device}.png\", \"screens\": [\"home\"], \"model\": \"iphone-duo\", \"width\": 9, \"radius\": 2 } }, \"capture\"", "exports.web"),
        ("\"capture\"", "\"exports\": { \"web\": { \"to\": \"{locale}/{device}.png\", \"screens\": [\"home\"], \"turn\": 9 } }, \"capture\"", "exports.web"),
        ("\"home\": {}", "\"home\": { \"home\": { \"items\": [{ \"app\": \"app\", \"name\": \"a\" }] } }", "screens.home.home.items.0.name"),
        ("\"home\": {}", "\"home\": { \"home\": { \"items\": [{ \"app\": \"app\", \"settings\": { \"a\": 1 } }] } }", "screens.home.home.items.0.settings"),
        ("\"home\": {}", "\"home\": { \"home\": { \"items\": [{ \"widget\": \"Next\", \"size\": \"small\", \"settings\": {} }] } }", "screens.home.home.items.0.settings"),
        ("\"home\": {}", "\"home\": { \"home\": { \"items\": [{ \"widget\": \"Next\", \"size\": \"small\", \"name\": \"\" }] } }", "screens.home.home.items.0.name"),
        ("\"home\": {}", "\"home\": { \"home\": { \"items\": [{ \"widget\": \"Next\", \"size\": \"small\", \"name\": \"a\" }, { \"widget\": \"Next\", \"size\": \"small\", \"name\": \"a\" }] } }", "screens.home.home.items.1.name"),
        ("\"capture\"", "\"exports\": { \"web\": { \"to\": \"{locale}/{device}.png\", \"screens\": [\"home\"], \"part\": \"card\", \"corners\": \"continuous\" } }, \"capture\"", "exports.web.corners"),
        ("\"capture\"", "\"exports\": { \"web\": { \"to\": \"{locale}/{device}.png\", \"screens\": [\"home\"], \"part\": \"card\", \"radius\": \"mine\" } }, \"capture\"", "exports.web.radius"),
        ("\"capture\"", "\"exports\": { \"web\": { \"to\": \"{locale}/{device}.png\", \"screens\": [\"home\"], \"radius\": \"own\" } }, \"capture\"", "exports.web.radius"),
        ("\"capture\"", "\"exports\": { \"web\": { \"to\": \"{locale}/{device}.png\", \"screens\": [\"home\"], \"margin\": 4 } }, \"capture\"", "exports.web.margin"),
        ("\"capture\"", "\"exports\": { \"web\": { \"to\": \"{locale}/{device}.png\", \"screens\": [\"home\"], \"part\": \"card\", \"margin\": { \"left\": -4 } } }, \"capture\"", "exports.web.margin.left"),
        ("\"capture\"", "\"exports\": { \"web\": { \"to\": \"{locale}/{device}.png\", \"screens\": [\"home\"], \"part\": \"card\", \"margin\": { \"leading\": 4 } } }, \"capture\"", "exports.web.margin.leading"),
        ("\"capture\"", "\"exports\": { \"web\": { \"to\": \"{locale}/{device}.png\", \"screens\": [\"home\"], \"part\": \"card\", \"margin\": 4, \"radius\": \"own\" } }, \"capture\"", "exports.web.radius"),
        ("\"capture\"", "\"pages\": [{ \"name\": \"\", \"header\": \"a\" }], \"capture\"", "pages.0.name"),
        ("\"capture\"", "\"pages\": [{ \"name\": \"A\", \"header\": \"a\" }, { \"name\": \"A\", \"header\": \"a\" }], \"capture\"", "pages.1.name"),
        ("\"capture\"", "\"pages\": [{ \"name\": \"A\" }], \"capture\"", "pages.0"),
        ("\"capture\"", "\"pages\": [{ \"name\": \"A\", \"slides\": [] }], \"capture\"", "pages.0.slides"),
        ("\"capture\"", "\"pages\": [{ \"name\": \"A\", \"slides\": [\"a\", \"a\"] }], \"capture\"", "pages.0.slides"),
        ("\"capture\"", "\"pages\": [{ \"name\": \"A\", \"search\": \"a/b/c\" }], \"capture\"", "pages.0.search"),
        ("\"capture\"", "\"check\": [], \"capture\"", "check"),
        ("\"capture\"", "\"ios\": \"iOS 27\", \"capture\"", "ios"),
        ("\"timeout\": 5", "\"timeout\": -5", "capture.settle"),
        ("\"home\": {}", "\"home\": { \"steps\": [{ \"wait\": 1 }] }", "screens.home.steps.0.wait"),
        ("\"home\": {}", "\"home\": { \"record\": [], \"devices\": [\"phone\"] }", "screens.home.record"),
        ("\"home\": {}", "\"home\": { \"record\": [{ \"tap\": \"a\" }, { \"wait\": 0 }], \"devices\": [\"phone\"] }", "screens.home.record.1.wait"),
        ("\"home\": {}", "\"home\": { \"record\": [{ \"tap\": \"a\", \"on\": \"b\" }], \"devices\": [\"phone\"] }", "screens.home.record.0.on"),
        ("\"home\": {}", "\"home\": { \"record\": [{ \"swipe\": \"sideways\" }], \"devices\": [\"phone\"] }", "screens.home.record.0.swipe"),
        ("\"home\": {}", "\"home\": { \"record\": [{ \"drag\": \"a\" }], \"devices\": [\"phone\"] }", "screens.home.record.0.to"),
        ("\"home\": {}", "\"home\": { \"record\": [{ \"drag\": \"a\", \"to\": \"a\" }], \"devices\": [\"phone\"] }", "screens.home.record.0.to"),
        ("\"home\": {}", "\"home\": { \"record\": [{ \"tap\": \"a\", \"to\": \"b\" }], \"devices\": [\"phone\"] }", "screens.home.record.0.to"),
        ("\"home\": {}", "\"home\": { \"record\": [{ \"drag\": \"\", \"to\": \"b\" }], \"devices\": [\"phone\"] }", "screens.home.record.0"),
        ("\"home\": {}", "\"home\": { \"record\": [{ \"drag\": \"a\", \"to\": \"b\", \"duration\": 0 }], \"devices\": [\"phone\"] }", "screens.home.record.0.duration"),
        ("\"home\": {}", "\"home\": { \"record\": [{ \"tap\": \"a\", \"duration\": 1 }], \"devices\": [\"phone\"] }", "screens.home.record.0.duration"),
        ("\"home\": {}", "\"home\": { \"record\": [{ \"drag\": \"a\", \"to\": \"b\", \"press\": 0 }], \"devices\": [\"phone\"] }", "screens.home.record.0.press"),
        ("\"home\": {}", "\"home\": { \"record\": [{ \"drag\": \"a\", \"to\": \"b\", \"press\": 6 }], \"devices\": [\"phone\"] }", "screens.home.record.0.press"),
        ("\"home\": {}", "\"home\": { \"record\": [{ \"swipe\": \"up\", \"press\": 1 }], \"devices\": [\"phone\"] }", "screens.home.record.0.press"),
        ("\"home\": {}", "\"home\": { \"steps\": [{ \"tap\": \"a\", \"press\": 6 }] }", "screens.home.steps.0.press"),
        ("\"home\": {}", "\"home\": { \"steps\": [{ \"tap\": \"a\" }, { \"choose\": 0 }] }", "screens.home.steps.1.choose"),
        ("\"home\": {}", "\"home\": { \"steps\": [{ \"choose\": \"care.water\" }] }", "screens.home.steps.0.choose"),
        ("\"home\": {}", "\"home\": { \"steps\": [{ \"choose\": 1, \"optional\": true }] }", "screens.home.steps.0.optional"),
        ("\"home\": {}", "\"home\": { \"steps\": [{ \"choose\": 1, \"press\": 1 }] }", "screens.home.steps.0.press"),
        ("\"home\": {}", "\"home\": { \"record\": [{ \"tap\": \"a\", \"choose\": 1 }], \"devices\": [\"phone\"] }", "screens.home.record.0"),
        ("\"home\": {}", "\"home\": { \"steps\": [{ \"drag\": \"a\", \"to\": \"b\" }] }", "screens.home.steps.0.drag"),
        ("\"home\": {}", "\"home\": { \"record\": [{ \"wait\": 1 }] }", "screens.home.devices"),
        ("\"home\": {}", "\"home\": { \"record\": [{ \"wait\": 1 }], \"devices\": [\"fone\"] }", "screens.home.devices"),
        ("\"home\": {}", "\"home\": { \"record\": [{ \"wait\": 1 }], \"devices\": [\"phone\"], \"locales\": [\"de\"] }", "screens.home.locales"),
        ("\"home\": {}", "\"home\": { \"record\": [{ \"wait\": 1 }], \"devices\": [\"phone\"], \"appearances\": [\"dark\"] }", "screens.home.appearances"),
        ("\"home\": {}", "\"home\": { \"record\": [{ \"wait\": 1 }], \"devices\": [\"phone\"], \"url\": \"app://a\" }", "screens.home"),
        ("\"home\": {}", "\"home\": { \"locales\": [\"en\"] }", "screens.home"),
        ("\"capture\"", "\"exports\": { \"web\": { \"to\": \"{locale}/{device}.mp4\", \"screens\": [\"home\"] } }, \"capture\"", "exports.web.to"),
        ("\"capture\"", "\"exports\": { \"web\": { \"to\": \"{locale}/{device}.png\", \"screens\": [\"home\"], \"taps\": true } }, \"capture\"", "exports.web"),
    ])
    func namesTheField(change: String, to replacement: String, field: String) {
        let text = sample.replacing(change, with: replacement)
        #expect(text != sample)
        let error = error(text)
        #expect(error?.status == .badConfig)
        #expect(error?.field == field)
        #expect(error?.file == "screenshots/montra.json")
        #expect(error?.fix.isEmpty == false)
    }

    @Test func choosesFromAMenu() {
        let steps = "[{ \"tap\": \"plant\", \"press\": 1 }, { \"choose\": 2 }]"
        for screen in ["\"steps\": \(steps)", "\"record\": \(steps), \"devices\": [\"phone\"]"] {
            #expect(throws: Never.self) { try Project.parse(Data(sample.replacing("\"home\": {}", with: "\"home\": { \(screen) }").utf8)) }
        }
    }

    @Test func asksForANewerMontra() {
        // Before it trips over a field this one doesn't know.
        let error = error("{ \"montra\": \"100.2\", \"brandNew\": 1 }")
        #expect(error?.status == .missing)
        #expect(error?.field == "montra")
        // Either way it was installed.
        #expect(error?.fix.contains("brew upgrade montra") == true && error?.fix.contains("scripts/install.sh") == true)
        #expect((try? Project.parse(Data(sample.replacing("{ \"app\"", with: "{ \"montra\": \"0.1\", \"app\"").utf8))) != nil)
    }

    @Test func onlyDarkFilesCanHaveASuffix() throws {
        #expect(Project.fill("a{-dark}.png", locale: "en", device: "x", appearance: .light) == "a.png")
        #expect(Project.fill("a{-dark}.png", locale: "en", device: "x", appearance: .dark) == "a-dark.png")
        let export = #""appearances": ["light", "dark"], "exports": { "web": { "to": "{locale}/{device}{-dark}.png", "screens": ["home"] } }, "screens""#
        #expect(try Project.parse(Data(sample.replacing("\"screens\"", with: export).utf8)).exports?.count == 1)
    }

    /// `sample` with a recording and an export of it.
    private func recorded(_ screen: String, _ export: String) -> String {
        sample.replacing("\"home\": {}", with: "\"home\": { \"record\": [{ \"wait\": 1 }], \(screen) }")
            .replacing("\"capture\"", with: "\"exports\": { \"web\": { \"screens\": [\"home\"], \(export) } }, \"capture\"")
    }

    @Test func aRecordingListsWhatItIsTakenIn() throws {
        let config = try Project.parse(Data(recorded(#""devices": ["phone"]"#, #""to": "home.mp4", "poster": "home.png""#).utf8))
        #expect(config.takes("home") == .init(locales: ["en"], devices: ["phone"], appearances: [.light]))
        #expect(config.takes("result") == nil)
        #expect(!config.takes("home", locale: "pt-BR", device: "phone", appearance: .light))
        #expect(config.takes("result", locale: "pt-BR", device: "phone", appearance: .light))
    }

    @Test(arguments: [#""to": "home.mov", "frame": "own""#, #""to": "home.mov", "radius": 9, "codec": "hevc""#, #""to": "home.webm", "model": "iphone-duo", "width": 9, "sound": true"#,
                      #""to": "home.mov", "model": "iphone-duo", "width": 9, "motion": "spin""#,
                      #""to": "home.mov", "model": "iphone-duo", "width": 9, "canvas": [20, 40], "motion": ["spin", { "name": "swoop", "repeat": true, "settings": { "a": 1, "b": "tau / 3" } }]"#])
    func aRecordingCanBeSeeThrough(export: String) throws {
        #expect(try Project.parse(Data(recorded(#""devices": ["phone"]"#, export).utf8)).exports?["web"]?.isClip == true)
    }

    @Test(arguments: [
        (#""devices": ["phone"]"#, #""to": "home.png""#, "exports.web.to"), // a video isn't a PNG
        (#""devices": ["phone"]"#, #""to": "home.mp4", "locales": ["pt-BR"]"#, "exports.web.locales"),
        (#""devices": ["phone"], "locales": ["en", "pt-BR"]"#, #""to": "home.mp4""#, "exports.web.to"),
        (#""devices": ["phone"], "locales": ["en", "pt-BR"]"#, #""to": "{locale}.mp4", "poster": "home.png""#, "exports.web.poster"),
        (#""devices": ["phone"]"#, #""to": "home.mp4", "poster": "../home.png""#, "exports.web.poster"),
        (#""devices": ["phone"]"#, #""to": "home.mp4", "frame": "own""#, "exports.web"), // an MP4 can't be see-through
        (#""devices": ["phone"]"#, #""to": "home.mov""#, "exports.web"), // nothing to see through
        (#""devices": ["phone"]"#, #""to": "home.mov", "frame": "own", "part": "card""#, "exports.web.part"),
        (#""devices": ["phone"]"#, #""to": "home.webm", "frame": "own", "codec": "hevc""#, "exports.web.codec"),
        (#""devices": ["phone"]"#, #""to": "home.mov", "model": "iphone-duo""#, "exports.web.width"),
        (#""devices": ["phone"]"#, #""to": "home.mov", "frame": "own", "motion": "spin""#, "exports.web.motion"), // only a 3D device moves
        (#""devices": ["phone"]"#, #""to": "home.mov", "model": "iphone-duo", "width": 9, "canvas": [20, 40]"#, "exports.web.canvas"),
        (#""devices": ["phone"]"#, #""to": "home.mov", "model": "iphone-duo", "width": 9, "motion": "spin", "canvas": [20, 41]"#, "exports.web.canvas"),
        (#""devices": ["phone"]"#, #""to": "home.mov", "model": "iphone-duo", "width": 9, "motion": "spin", "canvas": [20]"#, "exports.web.canvas"),
        (#""devices": ["phone"]"#, #""to": "home.mov", "model": "iphone-duo", "width": 9, "motion": []"#, "exports.web.motion"),
        (#""devices": ["phone"]"#, #""to": "home.mov", "model": "iphone-duo", "width": 9, "motion": { "name": "spin", "leave": true }"#, "exports.web.motion.leave"),
        (#""devices": ["phone"]"#, #""to": "home.mov", "model": "iphone-duo", "width": 9, "motion": { "name": "spin", "duration": 0 }"#, "exports.web.motion.duration"),
        (#""devices": ["phone"]"#, #""to": "home.mov", "model": "iphone-duo", "width": 9, "motion": ["spin", { "name": "spin", "delay": -1 }]"#, "exports.web.motion.1.delay"),
    ])
    func namesTheFieldOfARecordingsExport(screen: String, export: String, field: String) {
        #expect(error(recorded(screen, export))?.field == field)
    }

    @Test func aCheckoutHasItsOwnSimulators() throws {
        let root = scratch(), folder = root.appending(path: "screenshots")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(sample.utf8).write(to: folder.appending(path: "montra.json"))
        #expect(try Project.load(root).simulators == [:])
        let local = root.appending(path: Project.localPath)
        try Data(#"{ "simulators": { "phone": ["A", "B"] } }"#.utf8).write(to: local)
        #expect(try Project.load(root).simulators == ["phone": ["A", "B"]])
        try Data(#"{ "simulators": { "fone": ["A"] } }"#.utf8).write(to: local)
        #expect(throws: MontraError.self) { try Project.load(root) }
    }

    @Test func brokenJSON() { #expect(error("{")?.status == .badConfig) }

    @Test func needsWordsToAvoid() {
        for (list, field) in [("[]", "avoidKeywords"), ("[\"otherapp\", \" - \"]", "avoidKeywords.1")] {
            #expect(error(sample.replacing("\"capture\"", with: "\"avoidKeywords\": \(list), \"capture\""))?.field == field)
        }
        #expect(throws: Never.self) { try Project.parse(Data(sample.replacing("\"capture\"", with: "\"avoidKeywords\": [\"otherapp\"], \"capture\"").utf8)) }
    }

    /// The published schema and the Swift types list the same fields.
    @Test func schemaMatches() throws {
        let file = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../schema/montra.schema.json")
        let schema = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        func properties(_ value: Any?, _ path: [String]) -> Set<String> {
            var node = value as? [String: Any]
            for key in path { node = node?[key] as? [String: Any] }
            return Set((node?["properties"] as? [String: Any] ?? [:]).keys)
        }
        let settle = Config.Settle(after: 1, stableFor: 1, timeout: 1, delay: 1)
        let full = Config(schema: "", montra: "", app: .init(bundleId: "", build: [], product: "", appStoreId: "1"), locales: [.init(id: "", region: "", store: [])],
                          devices: ["x": .init(simulator: "", pose: .inner, orientation: .portrait, frame: "")], ios: "", appearances: [], statusBar: .init(time: ""), clock: "",
                          capture: .init(arguments: [], reduceMotion: true, freshInstall: true, settle: settle, permissions: []), screens: ["x": .init(arguments: [], url: "", steps: [.init(tap: "", choose: 1, type: "", scrollTo: "", waitFor: "", optional: true, press: 1)], record: [.init(tap: "", choose: 1, type: "", scrollTo: "", waitFor: "", optional: true, wait: 1, swipe: .up, on: "", drag: "", to: "", duration: 1, press: 1)], locales: [], devices: [], appearances: [], parts: ["x": ""], test: "", file: "",
                                                             home: .init(items: [.init(app: "", widget: "", size: .small, extension: "", name: "", settings: ["": .text("")])], dock: [], wallpaper: "", arguments: []), settle: settle)],
                          exports: ["x": .init(to: "", screens: [], devices: [], appearances: [], locales: [], frame: "", part: "", margin: .init(top: 1), radius: .pixels(1), corners: .continuous,
                                               model: "", finish: "", turn: 1, tilt: 1, ground: 1, width: 1, taps: true, sound: true, poster: "", codec: .hevc,
                                               motion: try JSON.decoder().decode(Config.Export.Motions.self, from: Data(#"{ "name": "", "duration": 1, "direction": "up", "repeat": 1, "delay": 1, "settings": {} }"#.utf8)), canvas: [2, 2])], pages: [.init(name: "", slides: [], header: "", search: "")], avoidKeywords: [], check: [])
        let object = try #require(try JSONSerialization.jsonObject(with: JSON.encoder().encode(full)) as? [String: Any])
        func keys(_ value: Any?) -> Set<String> { Set((value as? [String: Any] ?? [:]).keys) }
        func inner(_ key: String) -> Any? { (object[key] as? [String: Any])?["x"] }
        #expect(properties(schema, []) == keys(object))
        #expect(properties(schema, ["properties", "app"]) == keys(object["app"]))
        #expect(properties(schema, ["properties", "locales", "items"]) == keys((object["locales"] as? [Any])?.first))
        #expect(properties(schema, ["properties", "devices", "additionalProperties"]) == keys(inner("devices")))
        #expect(properties(schema, ["properties", "statusBar"]) == keys(object["statusBar"]))
        #expect(properties(schema, ["properties", "capture"]) == keys(object["capture"]))
        #expect(properties(schema, ["properties", "screens", "additionalProperties"]) == keys(inner("screens")))
        #expect(properties(schema, ["properties", "pages", "items"]) == keys((object["pages"] as? [Any])?.first))
        #expect(properties(schema, ["$defs", "export"]) == keys(inner("exports")))
        let motion = (((schema["$defs"] as? [String: Any])?["motion"] as? [String: Any])?["anyOf"] as? [Any])?.last
        #expect(properties(motion, []) == keys((inner("exports") as? [String: Any])?["motion"]))
        let home = (inner("screens") as? [String: Any])?["home"] as? [String: Any]
        #expect(properties(schema, ["$defs", "home"]) == keys(home))
        #expect(properties(schema, ["$defs", "home", "properties", "items", "items"]) == keys((home?["items"] as? [Any])?.first))
        #expect(properties(schema, ["$defs", "step"]) == keys(((inner("screens") as? [String: Any])?["steps"] as? [Any])?.first))
        #expect(properties(schema, ["$defs", "recordedStep"]) == keys(((inner("screens") as? [String: Any])?["record"] as? [Any])?.first))
        #expect(properties(schema, ["$defs", "settle"]) == keys((object["capture"] as? [String: Any])?["settle"]))
    }
}
