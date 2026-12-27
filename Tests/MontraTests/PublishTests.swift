import Foundation
import Testing
@testable import MontraCore
@testable import MontraPublish

@Suite struct PublishTests {
    let root = scratch()

    private func publish(_ slide: String = "one", problems: [MontraError] = []) throws -> Publish {
        let project = Project(root: root, config: try Project.parse(Data(sample.utf8)))
        let set = project.screenshots.appending(path: "sets/main.json")
        try FileManager.default.createDirectory(at: set.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: set)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -100)], ofItemAtPath: set.path)
        for locale in ["en", "pt-BR"] {
            let folder = project.out.appending(path: "\(locale)/main")
            try Layout(set: "main", locale: locale, canvas: [4, 8], store: nil, slides: [.init(id: "a", file: "01-a.png", layers: [], problems: problems, warnings: [])]).save(folder)
            try Data("\(locale) \(slide)".utf8).write(to: folder.appending(path: "01-a.png"))
        }
        return Publish(project: project)
    }

    private var kit: URL { root.appending(path: "kit") }
    private func exists(_ file: URL) -> Bool { FileManager.default.fileExists(atPath: file.path) }

    @Test func writesPlainFiles() throws {
        let publish = try publish()
        #expect(try publish.write(to: kit).files == ["en/main/01-a.png", "pt-BR/main/01-a.png"])
        #expect(try String(contentsOf: kit.appending(path: "pt-BR/main/01-a.png"), encoding: .utf8) == "pt-BR one")
        #expect(!exists(kit.appending(path: "en/main/layout.json")))
        #expect(throws: MontraError.self) { try publish.write(to: kit) } // not empty now
        #expect(throws: MontraError.self) { try publish.write(to: kit.appending(path: "en/main/01-a.png")) } // a file
    }

    @Test func writesOnlyWhatIsAskedFor() throws {
        let publish = try publish()
        try FileManager.default.createDirectory(at: kit, withIntermediateDirectories: true) // empty is fine
        #expect(try publish.write(to: kit, sets: ["main"], locales: ["en"]).files == ["en/main/01-a.png"])
        #expect(!exists(kit.appending(path: "pt-BR")))
        #expect(throws: MontraError.self) { try publish.write(to: root.appending(path: "other"), sets: ["man"]) }
    }

    @Test func refusesSlidesThatArentFinished() throws {
        let broken = try publish(problems: [MontraError(.checkFailed, "no", fix: "")])
        #expect(throws: MontraError.self) { try broken.write(to: kit) }
        let incomplete = try publish()
        try FileManager.default.removeItem(at: incomplete.project.out.appending(path: "pt-BR/main/01-a.png"))
        #expect(throws: MontraError.self) { try incomplete.write(to: kit) }
        let stale = try publish()
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: 100)], ofItemAtPath: stale.project.screenshots.appending(path: "sets/main.json").path)
        #expect(throws: MontraError.self) { try stale.write(to: kit) }
        #expect(!exists(kit)) // nothing was written on the way
    }

    @Test func leavesNoHalfWrittenSet() throws {
        let publish = try publish()
        // An image that can't be read, after one that can.
        let image = publish.project.out.appending(path: "pt-BR/main/01-a.png")
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: image.path)
        #expect(throws: MontraError.self) { try publish.write(to: kit) }
        #expect(!exists(kit.appending(path: "en")))
    }
}
