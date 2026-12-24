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
        return Publish(project: project, store: Store(root: root.appending(path: "store")))
    }

    @Test func outlivesTheWorkingFiles() throws {
        let publish = try publish(), store = publish.store
        // The slide is a working file too, as compose leaves it.
        try store.remember("recipe", sha256: try store.add(Data("en one".utf8)), details: "")
        #expect(try publish.keep("1.0").files.map(\.path) == ["en/main/01-a.png", "pt-BR/main/01-a.png"])
        #expect(try publish.keep("1.0").files.count == 2) // again, no change
        try FileManager.default.removeItem(at: publish.project.generated)
        #expect(try store.prune(unusedSince: .distantFuture, confirm: true).files == 0)

        let folder = root.appending(path: "kit")
        _ = try publish.export("1.0", to: folder)
        #expect(try String(contentsOf: folder.appending(path: "en/main/01-a.png"), encoding: .utf8) == "en one")
        #expect(throws: MontraError.self) { try publish.export("1.0", to: folder) } // not empty now
        #expect(throws: MontraError.self) { try publish.export("2.0", to: root.appending(path: "other")) }
    }

    @Test func replacesOnlyWhenAsked() throws {
        _ = try publish().keep("kit")
        let changed = try publish("two")
        #expect(throws: MontraError.self) { try changed.keep("kit") }
        #expect(try changed.keep("kit", locales: ["en"], replace: true).files.count == 1)
        #expect(try changed.list().map(\.files.count) == [1])
    }

    @Test func refusesSlidesThatArentFinished() throws {
        let broken = try publish(problems: [MontraError(.checkFailed, "no", fix: "")])
        #expect(throws: MontraError.self) { try broken.keep("kit") }
        let stale = try publish()
        try Data("{ }".utf8).write(to: stale.project.screenshots.appending(path: "sets/main.json"))
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: 100)], ofItemAtPath: stale.project.screenshots.appending(path: "sets/main.json").path)
        #expect(throws: MontraError.self) { try stale.keep("kit") }
        #expect(throws: MontraError.self) { try publish().keep("../kit") }
        #expect(try stale.list().isEmpty)
    }

    @Test func schemaMatches() throws {
        let file = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../schema/published.schema.json")
        let schema = String(decoding: try Data(contentsOf: file), as: UTF8.self)
        let entry = PublishedSets.Entry(name: "", date: Date(), appVersion: "", files: [.init(path: "", sha256: "", bytes: 0)])
        for label in [Mirror(reflecting: entry), Mirror(reflecting: entry.files[0])].flatMap(\.children).compactMap(\.label) { #expect(schema.contains("\"\(label)\": {")) }
    }
}
