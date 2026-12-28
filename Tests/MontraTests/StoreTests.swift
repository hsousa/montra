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

    /// Makes a file of the store look older.
    private func age(_ file: URL, days: Double) throws {
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -days * 86400)], ofItemAtPath: file.path)
    }
    private func working(_ recipe: String) -> URL { store.root.appending(path: "working/\(recipe).json") }
    private func add(_ text: String, _ recipe: String, days: Double) throws -> String {
        let sha = try store.add(Data(text.utf8))
        try store.remember(recipe, sha256: sha, details: 1)
        try age(working(recipe), days: days)
        try age(store.blob(sha), days: days)
        return sha
    }

    @Test func pruneKeepsWhatIsUsedOrShared() throws {
        let old = try add("old", "a", days: 40), shared = try add("shared", "b", days: 40)
        try store.remember("c", sha256: shared, details: 1)
        let expected = Store.Prune(deleted: false, workingFiles: 2, files: 1, bytes: 3)
        #expect(try store.prune(Store.Settings(), confirm: false) == expected)
        #expect(try store.status().files == 2)
        #expect(try store.status().unusedBytes == 3)
        #expect(try store.prune(Store.Settings(), confirm: true).deleted)
        #expect(store.recall("a", as: Int.self) == nil)
        #expect(store.recall("c", as: Int.self)?.sha256 == shared)
        #expect([old, shared].map(store.has) == [false, true])
    }

    @Test func pruneFindsReplacedImages() throws {
        let first = try add("first", "a", days: 3), second = try store.add(Data("second".utf8))
        try store.remember("a", sha256: second, details: 1)
        // One that a run has just added and not named yet.
        let new = try store.add(Data("new".utf8))
        _ = try store.prune(Store.Settings(), confirm: true)
        #expect([first, second, new].map(store.has) == [false, true, true])
        // Added again, an old one is new again.
        try age(store.blob(new), days: 3)
        _ = try store.add(Data("new".utf8))
        #expect(try store.prune(Store.Settings(), confirm: true).files == 0)
    }

    @Test func aFullStoreLosesTheLeastRecentlyUsed() throws {
        let files = try [("aaaa", 5.0), ("bbbb", 9.0), ("cccc", 2.0), ("dddd", 0.5)].map { try add($0.0, $0.0, days: $0.1) }
        #expect(try store.prune(unusedSince: .distantPast, limit: 9, confirm: true).files == 2)
        #expect(files.map(store.has) == [false, false, true, true])
        // Not what is less than a day old, even when it alone is too much.
        #expect(try store.prune(unusedSince: .distantPast, limit: 1, confirm: true).files == 1)
        #expect(files.map(store.has) == [false, false, false, true])
    }

    @Test func tidiesOnceADay() throws {
        #expect(store.tidy() == nil) // nothing there yet
        _ = try add("old", "a", days: 40)
        #expect(store.tidy() == nil)
        let tomorrow = Date(timeIntervalSinceNow: 90_000)
        var settings = Store.Settings()
        settings.automatic = false
        try store.save(settings)
        #expect(store.tidy(now: tomorrow) == nil)
        settings.automatic = true
        try store.save(settings)
        #expect(store.tidy(now: tomorrow)?.files == 1)
        #expect(try store.status().files == 0)
    }

    @Test func lockIsExclusive() throws {
        let busy = MontraError(.runFailed, "busy", fix: "wait")
        _ = try store.withLock("x", busy: busy) {
            #expect(throws: busy) { _ = try store.withLock("x", busy: busy) { 0 } }
        }
        try store.withLock("x", busy: busy) { () }
    }

    /// A process being started has a copy of every open file until its `exec`, and a copy holds the lock too.
    @Test func lockIsLetGoForItsCopies() throws {
        let busy = MontraError(.runFailed, "busy", fix: "wait")
        let file = store.root.appending(path: "locks/x")
        let copy = try store.withLock("x", busy: busy) {
            var wanted = stat(), found = stat()
            try #require(stat(file.path, &wanted) == 0)
            let descriptor = (0..<getdtablesize()).first {
                fstat($0, &found) == 0 && found.st_ino == wanted.st_ino && found.st_dev == wanted.st_dev
            }
            return dup(try #require(descriptor))
        }
        defer { close(copy) }
        try #require(copy >= 0)
        #expect(throws: Never.self) { try store.withLock("x", busy: busy) {} }
    }

    @Test func runnerTimesOutAndReportsFailure() throws {
        let runner = ProcessRunner()
        #expect(try runner.run(["sh", "-c", "echo hi; echo no >&2; exit 3"], in: nil, timeout: 10).status == 3)
        #expect(throws: MontraError.self) { try runner.run(["sleep", "20"], in: nil, timeout: 0.2) }
    }
}
