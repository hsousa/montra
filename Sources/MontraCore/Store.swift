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
///     kept/<sha>                  an empty file: these bytes are part of finished work, and never pruned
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
    }

    public func status() throws -> Status {
        let sizes = try list(blobs).map { try $0.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0 }
        return Status(path: root.path, files: sizes.count, bytes: sizes.reduce(0, +), workingFiles: try list(working).count, keptFiles: try list(kept).count)
    }

    public struct Prune: Codable, Equatable, Sendable {
        public var deleted: Bool
        public var workingFiles: Int
        public var files: Int
        public var bytes: Int
    }

    /// Forgets working files not used since `date`, and deletes the bytes only they needed. Only bytes a forgotten
    /// entry names are ever deleted, so anything else in the store is safe.
    public func prune(unusedSince date: Date, confirm: Bool) throws -> Prune {
        struct Entry: Decodable { var sha256: String }
        var stale: [URL] = [], candidates: Set<String> = [], needed = Set(try list(kept).map(\.lastPathComponent))
        for file in try list(working) {
            let used = try file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate ?? .now
            let sha = try JSON.decoder().decode(Entry.self, from: Data(contentsOf: file)).sha256
            if used < date { stale.append(file); candidates.insert(sha) } else { needed.insert(sha) }
        }
        let unneeded = candidates.subtracting(needed).map(blob).filter { FileManager.default.fileExists(atPath: $0.path) }
        let bytes = try unneeded.map { try $0.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0 }.reduce(0, +)
        if confirm { for file in stale + unneeded { try FileManager.default.removeItem(at: file) } }
        return Prune(deleted: confirm, workingFiles: stale.count, files: unneeded.count, bytes: bytes)
    }

    private func list(_ folder: URL) throws -> [URL] {
        guard let all = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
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
