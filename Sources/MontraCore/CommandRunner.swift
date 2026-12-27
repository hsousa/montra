import Foundation

public struct CommandResult: Sendable {
    public var status: Int32
    public var output: String
    public var errors: String
    public init(status: Int32 = 0, output: String = "", errors: String = "") {
        (self.status, self.output, self.errors) = (status, output, errors)
    }
}

/// Runs external tools. Tests pass a fake.
public protocol CommandRunner: Sendable {
    /// Ends the command early once `stop` is requested.
    func run(_ command: [String], in folder: URL?, timeout: TimeInterval, stop: Stop?) throws -> CommandResult
    /// Starts a command that runs until it is told to finish, and returns once it has written `ready` to its errors.
    func begin(_ command: [String], ready: String, timeout: TimeInterval) throws -> any RunningCommand
}

/// A command that was started with `begin`.
public protocol RunningCommand: Sendable {
    /// When it said it was ready, in seconds since the Mac started (`CLOCK_UPTIME_RAW`).
    var readyAt: TimeInterval { get }
    /// Ends it as Ctrl-C does, and waits until it has. Harmless when it has ended.
    func finish(timeout: TimeInterval) throws
}

/// Refuses to run anything once `stop` is requested, and ends what is running.
private struct StoppableRunner: CommandRunner {
    var base: any CommandRunner
    var stop: Stop
    func run(_ command: [String], in folder: URL?, timeout: TimeInterval, stop _: Stop?) throws -> CommandResult {
        try stop.check()
        let result = try base.run(command, in: folder, timeout: timeout, stop: stop)
        try stop.check()
        return result
    }
    func begin(_ command: [String], ready: String, timeout: TimeInterval) throws -> any RunningCommand {
        try stop.check()
        return try base.begin(command, ready: ready, timeout: timeout)
    }
}

extension CommandRunner {
    public func begin(_ command: [String], ready: String, timeout: TimeInterval) throws -> any RunningCommand {
        throw MontraError(.runFailed, "can't start `\(command.joined(separator: " "))`", fix: "Run it again.")
    }

    public func stopping(at stop: Stop) -> any CommandRunner { StoppableRunner(base: self, stop: stop) }

    public func run(_ command: [String], in folder: URL?, timeout: TimeInterval) throws -> CommandResult {
        try run(command, in: folder, timeout: timeout, stop: nil)
    }

    /// Runs a command that has to succeed.
    @discardableResult
    public func check(_ command: [String], in folder: URL? = nil, timeout: TimeInterval = 60, fix: String) throws -> String {
        let result = try run(command, in: folder, timeout: timeout)
        guard result.status == 0 else {
            let detail = (result.errors.isEmpty ? result.output : result.errors)
                .trimmingCharacters(in: .whitespacesAndNewlines).suffix(1500)
            throw MontraError(.runFailed, "`\(command.joined(separator: " "))` failed (\(result.status)): \(detail)", fix: fix)
        }
        return result.output
    }
}

public struct ProcessRunner: CommandRunner {
    public init() {}

    public func run(_ command: [String], in folder: URL?, timeout: TimeInterval, stop: Stop?) throws -> CommandResult {
        // Output goes to files, not pipes: a full pipe would block a chatty build.
        let scratch = try FileManager.default.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                                  appropriateFor: FileManager.default.temporaryDirectory, create: true)
        defer { try? FileManager.default.removeItem(at: scratch) }
        let files = ["out", "err"].map { scratch.appending(path: $0) }
        for file in files { try Data().write(to: file) }
        let handles = try files.map { try FileHandle(forWritingTo: $0) }
        defer { for handle in handles { try? handle.close() } }

        let process = Process()
        process.executableURL = URL(filePath: "/usr/bin/env")
        process.arguments = command
        process.currentDirectoryURL = folder
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = handles[0]
        process.standardError = handles[1]
        let done = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in done.signal() }
        try process.run()
        let deadline = DispatchTime.now() + timeout
        while done.wait(timeout: min(deadline, .now() + 0.2)) == .timedOut {
            let stopped = stop?.requested ?? false
            guard stopped || .now() >= deadline else { continue }
            // A build script's own children too, when it leads a process group.
            let id = process.processIdentifier
            let target = getpgid(id) == id ? -id : id
            kill(target, SIGTERM)
            if done.wait(timeout: .now() + 5) == .timedOut { kill(target, SIGKILL); done.wait() }
            if stopped { throw Stop.error }
            throw MontraError(.runFailed, "`\(command.joined(separator: " "))` did not finish in \(Int(timeout)) s",
                              fix: "Run it again. If it was a simulator command, check first that the simulator responds.")
        }
        func text(_ url: URL) throws -> String { String(decoding: try Data(contentsOf: url), as: UTF8.self) }
        return CommandResult(status: process.terminationStatus, output: try text(files[0]), errors: try text(files[1]))
    }
}

extension ProcessRunner {
    public func begin(_ command: [String], ready: String, timeout: TimeInterval) throws -> any RunningCommand {
        let running = RunningProcess(command, ready: ready)
        try running.start(timeout: timeout)
        return running
    }
}

private final class RunningProcess: RunningCommand, @unchecked Sendable {
    private let command: [String], ready: String
    private let process = Process(), errors = Pipe()
    private let isReady = DispatchSemaphore(value: 0), ended = DispatchSemaphore(value: 0)
    private let lock = NSLock()
    private var written = "", at: TimeInterval?
    var readyAt: TimeInterval { lock.withLock { at ?? 0 } }

    init(_ command: [String], ready: String) { (self.command, self.ready) = (command, ready) }

    func start(timeout: TimeInterval) throws {
        process.executableURL = URL(filePath: "/usr/bin/env")
        process.arguments = command
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = errors
        process.terminationHandler = { [ended, isReady] _ in ended.signal(); isReady.signal() }
        errors.fileHandleForReading.readabilityHandler = { [self] file in
            let now = TimeInterval(clock_gettime_nsec_np(CLOCK_UPTIME_RAW)) / 1e9, data = file.availableData
            guard !data.isEmpty else { return file.readabilityHandler = nil }
            lock.withLock {
                written += String(decoding: data, as: UTF8.self)
                if at == nil, written.contains(ready) { at = now; isReady.signal() }
            }
        }
        try process.run()
        let inTime = isReady.wait(timeout: .now() + timeout) == .success
        guard lock.withLock({ at }) != nil else {
            let running = process.isRunning, detail = lock.withLock { written }.trimmingCharacters(in: .whitespacesAndNewlines).suffix(1500)
            if running { process.terminate(); _ = ended.wait(timeout: .now() + 5) }
            throw MontraError(.runFailed, "`\(command.joined(separator: " "))` \(inTime ? "failed" : "did not start in \(Int(timeout)) s"): \(detail)",
                              fix: "Run it again. If it was a simulator command, check first that the simulator responds.")
        }
    }

    func finish(timeout: TimeInterval) throws {
        guard process.isRunning else { return }
        process.interrupt()
        guard ended.wait(timeout: .now() + timeout) == .timedOut else { return }
        kill(process.processIdentifier, SIGKILL)
        throw MontraError(.runFailed, "`\(command.joined(separator: " "))` did not finish in \(Int(timeout)) s", fix: "Run it again.")
    }
}
