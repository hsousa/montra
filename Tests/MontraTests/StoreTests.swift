import Foundation
import Testing
@testable import MontraCore

func scratch() -> URL { FileManager.default.temporaryDirectory.appending(path: "montra-tests-\(UUID().uuidString)") }

@Suite struct StoreTests {
    let store = Store(root: scratch())

    @Test func editingACloneLeavesTheStoreAlone() throws {
        let sha = try store.add(Data("one".utf8))
        #expect(try store.add(Data("one".utf8)) == sha)
        #expect(try store.status().files == 1)
        let copy = store.root.appending(path: "elsewhere/copy")
        try store.clone(sha, to: copy)
        let handle = try FileHandle(forWritingTo: copy)
        try handle.write(contentsOf: Data("two".utf8))
        try handle.close()
        #expect(try Data(contentsOf: store.blob(sha)) == Data("one".utf8))
        try store.clone(sha, to: copy) // replaces
        #expect(try Data(contentsOf: copy) == Data("one".utf8))
    }

    @Test func pruneKeepsWhatIsUsedSharedOrNotAWorkingFile() throws {
        let old = try store.add(Data("old".utf8)), shared = try store.add(Data("shared".utf8)), source = try store.add(Data("source".utf8))
        try store.remember("a", sha256: old, details: 1)
        try store.remember("b", sha256: shared, details: 1)
        try store.remember("c", sha256: shared, details: 1)
        for recipe in ["a", "b"] {
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -1000)],
                                                  ofItemAtPath: store.root.appending(path: "working/\(recipe).json").path)
        }
        let limit = Date(timeIntervalSinceNow: -500)
        let expected = Store.Prune(deleted: false, workingFiles: 2, files: 1, bytes: 3)
        #expect(try store.prune(unusedSince: limit, confirm: false) == expected)
        #expect(try store.status().files == 3)
        #expect(try store.prune(unusedSince: limit, confirm: true).deleted)
        #expect(store.recall("a", as: Int.self) == nil)
        #expect(store.recall("c", as: Int.self)?.sha256 == shared)
        #expect(FileManager.default.fileExists(atPath: store.blob(source).path))
    }

    @Test func lockIsExclusive() throws {
        let busy = MontraError(.runFailed, "busy", fix: "wait")
        _ = try store.withLock("x", busy: busy) {
            #expect(throws: busy) { _ = try store.withLock("x", busy: busy) { 0 } }
        }
        try store.withLock("x", busy: busy) { () }
    }

    @Test func runnerTimesOutAndReportsFailure() throws {
        let runner = ProcessRunner()
        #expect(try runner.run(["sh", "-c", "echo hi; echo no >&2; exit 3"], in: nil, timeout: 10).status == 3)
        #expect(throws: MontraError.self) { try runner.run(["sleep", "20"], in: nil, timeout: 0.2) }
    }
}
