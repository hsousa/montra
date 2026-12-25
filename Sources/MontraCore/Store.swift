import CryptoKit
import Foundation

public enum Fingerprint {
    public static func of(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// Every file in a folder, by relative path and content.
    public static func of(folder: URL) throws -> String {
        let root = folder.resolvingSymlinksInPath()
        guard let paths = FileManager.default.enumerator(atPath: root.path)?.allObjects as? [String] else {
            throw MontraError(.missing, "can't read the folder", file: folder.path, fix: "Check that it exists.")
        }
        var hash = SHA256()
        for path in paths.sorted() {
            let file = root.appending(path: path)
            guard try file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else { continue }
            hash.update(data: Data((path + "\0" + of(try Data(contentsOf: file, options: .alwaysMapped)) + "\n").utf8))
        }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

/// The per-Mac store: files by content, outside every repo. Working files are found again through `index`, by the
/// recipe that made them.
///
///     blobs/ab/abcdef…            the bytes
///     kept/<sha>                  an empty file: these bytes are part of finished work, and never pruned. Bytes that
///                                 nothing names are, so whatever can't be made again has to be here.
///     working/<recipe>.json       a working file: its blob and details; its modification date is its last use
public struct Store: Sendable {
    public var root: URL
    private var working: URL { root.appending(path: "working") }
    private var blobs: URL { root.appending(path: "blobs") }
    private var kept: URL { root.appending(path: "kept") }

    public init(root: URL) { self.root = root }

    public static func standard(_ environment: [String: String] = ProcessInfo.processInfo.environment) -> Store {
        if let path = environment["MONTRA_STORE"], !path.isEmpty { return Store(root: URL(filePath: path)) }
        return Store(root: .applicationSupportDirectory.appending(path: "montra/store"))
    }

    func blob(_ sha: String) -> URL { blobs.appending(path: "\(sha.prefix(2))/\(sha)") }

    /// Adds bytes; the same bytes are kept once.
    public func add(_ data: Data) throws -> String {
        let sha = Fingerprint.of(data)
        let file = blob(sha)
        if !FileManager.default.fileExists(atPath: file.path) {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: file, options: .atomic)
        } else {
            // New again to `prune`, which leaves new files alone until something can name them.
            try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: file.path)
        }
        return sha
    }

    public func has(_ sha: String) -> Bool { FileManager.default.fileExists(atPath: blob(sha).path) }

    /// Keeps these bytes for good.
    public func protect(_ files: [String]) throws {
        try FileManager.default.createDirectory(at: kept, withIntermediateDirectories: true)
        for sha in files { try Data().write(to: kept.appending(path: sha)) }
    }

    public func read(_ sha: String) throws -> Data { try Data(contentsOf: blob(sha)) }

    /// Puts a clone at `destination`: instant and free on APFS, and safe to edit.
    public func clone(_ sha: String, to destination: URL) throws {
        let files = FileManager.default
        try files.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        let temporary = destination.deletingLastPathComponent().appending(path: ".\(UUID().uuidString)")
        try files.copyItem(at: blob(sha), to: temporary) // clones when it can
        guard rename(temporary.path, destination.path) == 0 else {
            try? files.removeItem(at: temporary)
            throw MontraError(.runFailed, "can't write the file", file: destination.path, fix: "Check the folder's permissions.")
        }
    }

    public struct Working<Details: Codable>: Codable {
        public var sha256: String
        public var details: Details
    }

    public func remember<Details: Codable>(_ recipe: String, sha256: String, details: Details) throws {
        try FileManager.default.createDirectory(at: working, withIntermediateDirectories: true)
        try JSON.encoder().encode(Working(sha256: sha256, details: details))
            .write(to: working.appending(path: recipe + ".json"), options: .atomic)
    }

    /// What this recipe made last, or nil when it isn't here any more. Counts as a use.
    public func recall<Details: Codable>(_ recipe: String, as type: Details.Type) -> Working<Details>? {
        let file = working.appending(path: recipe + ".json")
        guard let data = try? Data(contentsOf: file),
              let entry = try? JSON.decoder().decode(Working<Details>.self, from: data),
              FileManager.default.fileExists(atPath: blob(entry.sha256).path) else { return nil }
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: file.path)
        return entry
    }

    public struct Status: Codable, Equatable, Sendable {
        public var path: String
        public var files: Int
        public var bytes: Int
        public var workingFiles: Int
        /// Files of published sets.
        public var keptFiles: Int
        /// What pruning would free now.
        public var unusedBytes: Int
    }

    public func status() throws -> Status {
        let sizes = try list(blobs).map { try $0.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0 }
        return Status(path: root.path, files: sizes.count, bytes: sizes.reduce(0, +), workingFiles: try list(working).count, keptFiles: try list(kept).count,
                      unusedBytes: try prune(settings, confirm: false).bytes)
    }

    public struct Prune: Codable, Equatable, Sendable {
        public var deleted: Bool
        public var workingFiles: Int
        public var files: Int
        public var bytes: Int
    }

    /// How a Mac keeps its store small: `settings.json` in the store.
    public struct Settings: Codable, Equatable, Sendable {
        /// Working files unused for this many days go.
        public var days = 30
        /// Above this many gigabytes the least recently used go too.
        public var gigabytes = 10.0
        /// Whether montra prunes by itself after a run, once a day.
        public var automatic = true
        public init() {}
    }
    private var settingsFile: URL { root.appending(path: "settings.json") }
    public var settings: Settings { (try? Data(contentsOf: settingsFile)).flatMap { try? JSON.decoder().decode(Settings.self, from: $0) } ?? Settings() }
    public func save(_ settings: Settings) throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try JSON.encoder().encode(settings).write(to: settingsFile, options: .atomic)
    }

    public func prune(_ settings: Settings, now: Date = Date(), confirm: Bool) throws -> Prune {
        try prune(unusedSince: now.addingTimeInterval(-Double(settings.days) * 86400), limit: Int(settings.gigabytes * 1e9), now: now, confirm: confirm)
    }

    /// Prunes after a run, at most once a day. Nil when it had nothing to do.
    public func tidy(now: Date = Date()) -> Prune? {
        let settings = settings, stamp = root.appending(path: "pruned")
        guard settings.automatic, now.timeIntervalSince(Project.modified(stamp) ?? .distantPast) > 86400 else { return nil }
        // Another run may be at it. Housekeeping never fails a run.
        let result = try? withLock("prune", busy: MontraError(.runFailed, "", fix: "")) {
            try Data().write(to: stamp)
            return try prune(settings, now: now, confirm: true)
        }
        return result.flatMap { $0.files > 0 ? $0 : nil }
    }

    /// Forgets working files not used since `date`, then the least recently used while the store is over `limit` bytes, and
    /// deletes the bytes that neither a remaining one nor a kept set needs. That includes images that were replaced. What is
    /// less than a day old stays, whatever the limit: a run in progress may need it, or not have named it yet.
    public func prune(unusedSince date: Date, limit: Int = .max, now: Date = Date(), confirm: Bool) throws -> Prune {
        struct Named: Decodable { var sha256: String }
        let recent = max(date, now.addingTimeInterval(-86400)), keep = Set(try list(kept).map(\.lastPathComponent))
        func changed(_ file: URL) throws -> Date { try file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate ?? .now }
        var entries: [(file: URL, used: Date, sha: String)] = []
        for file in try list(working) {
            entries.append((file, try changed(file), try JSON.decoder().decode(Named.self, from: Data(contentsOf: file)).sha256))
        }
        entries.sort { $0.used < $1.used }
        var sizes: [String: (file: URL, bytes: Int, added: Date)] = [:]
        for file in try list(blobs) where file.lastPathComponent.count == 64 {
            sizes[file.lastPathComponent] = (file, try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0, try changed(file))
        }
        var users = entries.reduce(into: [:]) { $0[$1.sha, default: 0] += 1 }
        var stale: [URL] = [], unneeded = sizes.filter { !keep.contains($0.key) && users[$0.key] == nil && $0.value.added < recent }
        var total = sizes.values.reduce(0) { $0 + $1.bytes } - unneeded.values.reduce(0) { $0 + $1.bytes }
        for entry in entries where entry.used < date || total > limit && entry.used < recent {
            stale.append(entry.file)
            users[entry.sha]! -= 1
            if users[entry.sha] == 0, !keep.contains(entry.sha), let blob = sizes[entry.sha] {
                unneeded[entry.sha] = blob
                total -= blob.bytes
            }
        }
        // The names first: stopped halfway, no name is left without its bytes.
        if confirm { for file in stale + unneeded.values.map(\.file) { try FileManager.default.removeItem(at: file) } }
        return Prune(deleted: confirm, workingFiles: stale.count, files: unneeded.count, bytes: unneeded.values.reduce(0) { $0 + $1.bytes })
    }

    private func list(_ folder: URL) throws -> [URL] {
        guard let all = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey],
                                                       options: .skipsHiddenFiles) else { return [] }
        return try all.compactMap { $0 as? URL }.filter { try $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true }
    }

    /// Holds a named lock across processes while `body` runs.
    public func withLock<T>(_ name: String, busy: MontraError, _ body: () throws -> T) throws -> T {
        let folder = root.appending(path: "locks")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let descriptor = open(folder.appending(path: name).path, O_CREAT | O_RDWR | O_CLOEXEC, 0o644)
        guard descriptor >= 0 else {
            throw MontraError(.runFailed, "can't create a lock", file: folder.path, fix: "Check the folder's permissions.")
        }
        defer { close(descriptor) }
        guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else { throw busy }
        return try body()
    }
}
