import Foundation
import MontraCore

public struct SimulatorDevice: Sendable, Equatable {
    public var udid: String
    public var name: String
    public var runtime: String
    public var booted: Bool
    public var isPad = false
}

/// The parts of `simctl` montra needs.
public struct Simctl: Sendable {
    public var runner: any CommandRunner
    public init(runner: any CommandRunner = ProcessRunner()) { self.runner = runner }

    static let retry = "Restart the simulator (`xcrun simctl shutdown <udid>`), then run it again."

    @discardableResult
    public func call(_ arguments: String..., timeout: TimeInterval = 60) throws -> String {
        try runner.check(["xcrun", "simctl"] + arguments, timeout: timeout, fix: Self.retry)
    }

    public func devices() throws -> [SimulatorDevice] {
        struct List: Decodable {
            struct Device: Decodable { var udid, name, state: String; var deviceTypeIdentifier: String? }
            var devices: [String: [Device]]
        }
        let output = try runner.check(["xcrun", "simctl", "list", "devices", "available", "-j"],
                                      fix: "Install Xcode and open it once.")
        return try JSON.decoder().decode(List.self, from: Data(output.utf8)).devices.flatMap { runtime, devices in
            // com.apple.CoreSimulator.SimRuntime.iOS-27-1 → iOS 27.1
            let parts = runtime.split(separator: ".").last.map { $0.split(separator: "-") } ?? []
            let name = (parts.first.map(String.init) ?? runtime) + " " + parts.dropFirst().joined(separator: ".")
            return devices.map { SimulatorDevice(udid: $0.udid, name: $0.name, runtime: name, booted: $0.state == "Booted",
                                                   isPad: $0.deviceTypeIdentifier?.contains(".iPad") ?? false) }
        }
    }

    /// The simulator with this name or udid; the newest runtime wins.
    public static func find(_ simulator: String, in devices: [SimulatorDevice]) -> SimulatorDevice? {
        devices.filter { $0.udid == simulator || $0.name == simulator }.max { a, b in
            switch a.runtime.compare(b.runtime, options: .numeric) {
            case .orderedAscending: true
            case .orderedDescending: false
            case .orderedSame: a.udid < b.udid
            }
        }
    }

    public func boot(_ udid: String) throws { try call("bootstatus", udid, "-b", timeout: 600) }
    public func shutdown(_ udid: String) throws { try call("shutdown", udid, timeout: 120) }

    public func screenshot(_ udid: String, display: Int?) throws -> Data {
        let file = FileManager.default.temporaryDirectory.appending(path: "montra-\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: file) }
        var command = ["xcrun", "simctl", "io", udid, "screenshot", "--type=png", "--mask=ignored"]
        if let display { command.append("--display=\(display)") }
        try runner.check(command + [file.path], fix: Self.retry)
        return try Data(contentsOf: file)
    }
}
