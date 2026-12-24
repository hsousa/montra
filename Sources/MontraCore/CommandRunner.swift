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
}

extension CommandRunner {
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
