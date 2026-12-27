import Foundation
import MontraCore

public struct SimulatorDevice: Sendable, Equatable {
    public var udid: String
    public var name: String
    public var runtime: String
    public var booted: Bool
    public var isPad = false
    /// Where its files are, also while it is shut down.
    public var dataPath: String?
    /// Apple's identifiers, to make another like it.
    public var type = "", runtimeId = ""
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
            struct Device: Decodable { var udid, name, state: String; var deviceTypeIdentifier, dataPath: String? }
            var devices: [String: [Device]]
        }
        let output = try runner.check(["xcrun", "simctl", "list", "devices", "available", "-j"],
                                      fix: "Install Xcode and open it once.")
        return try JSON.decoder().decode(List.self, from: Data(output.utf8)).devices.flatMap { runtime, devices in
            // com.apple.CoreSimulator.SimRuntime.iOS-27-1 → iOS 27.1
            let parts = runtime.split(separator: ".").last.map { $0.split(separator: "-") } ?? []
            let name = (parts.first.map(String.init) ?? runtime) + " " + parts.dropFirst().joined(separator: ".")
            return devices.map { SimulatorDevice(udid: $0.udid, name: $0.name, runtime: name, booted: $0.state == "Booted",
                                                   isPad: $0.deviceTypeIdentifier?.contains(".iPad") ?? false, dataPath: $0.dataPath,
                                                   type: $0.deviceTypeIdentifier ?? "", runtimeId: runtime) }
        }
    }

    /// The simulator with this udid, or with this name and iOS version; the newest wins.
    public static func find(_ simulator: String, ios: String? = nil, in devices: [SimulatorDevice]) -> SimulatorDevice? {
        devices.filter { device in
            device.udid == simulator || device.name == simulator && (ios.map { "\(device.runtime).".hasPrefix("iOS \($0).") } ?? true)
        }.max { a, b in
            switch a.runtime.compare(b.runtime, options: .numeric) {
            case .orderedAscending: true
            case .orderedDescending: false
            case .orderedSame: a.udid < b.udid
            }
        }
    }

    /// Any simulator with this iOS version, or the newest one.
    public static func newest(ios: String?, in devices: [SimulatorDevice]) -> SimulatorDevice? {
        devices.filter { "\($0.runtime).".hasPrefix(ios.map { "iOS \($0)." } ?? "iOS ") }
            .max { $0.runtime.compare($1.runtime, options: .numeric) == .orderedAscending }
    }

    /// The data folder of an installed app, found on disk, so that a simulator that is shut down can be asked too.
    public static func container(of bundle: String, on device: SimulatorDevice) -> URL? {
        guard let data = device.dataPath else { return nil }
        let folder = URL(filePath: data, directoryHint: .isDirectory).appending(path: "Containers/Data/Application")
        let all = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return all.first { container in
            let plist = NSDictionary(contentsOf: container.appending(path: ".com.apple.mobile_container_manager.metadata.plist"))
            return plist?["MCMMetadataIdentifier"] as? String == bundle
        }
    }

    /// The screens a model has, by its identifier, in pixels. UNDOCUMENTED, so an empty answer only means unknown.
    public func screens() -> [String: [[Int]]] {
        struct List: Decodable { struct Model: Decodable { var identifier, bundlePath: String }; var devicetypes: [Model] }
        guard let text = try? call("list", "devicetypes", "-j"), let list = try? JSONDecoder().decode(List.self, from: Data(text.utf8)) else { return [:] }
        return list.devicetypes.reduce(into: [:]) { found, model in
            let file = URL(filePath: model.bundlePath).appending(path: "Contents/Resources/capabilities.plist")
            func displays(_ value: Any?) -> [[String: Any]] {
                guard let value = value as? [String: Any] else { return [] }
                return value["displays"] as? [[String: Any]] ?? value.values.flatMap(displays)
            }
            found[model.identifier] = displays(NSDictionary(contentsOf: file)).filter { $0["displayType"] as? String == "integrated" }
                .compactMap { screen in
                    let size = ["width", "height"].compactMap { screen[$0] as? Int }
                    return size.count == 2 ? size : nil
                }
        }
    }

    /// A new simulator like `model`, for something that changes too much of one to put back.
    public func create(_ name: String, like model: SimulatorDevice) throws -> SimulatorDevice {
        let udid = try call("create", name, model.type, model.runtimeId, timeout: 180).trimmingCharacters(in: .whitespacesAndNewlines)
        guard let made = try devices().first(where: { $0.udid == udid }) else {
            throw MontraError(.runFailed, "simctl made no simulator like \(model.name)", fix: Self.retry)
        }
        return made
    }
    public func delete(_ udid: String) throws { try call("delete", udid, timeout: 180) }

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

    /// Records the screen into a movie until it is told to finish. The Dynamic Island is in it, unlike in a screenshot.
    public func record(_ udid: String, display: Int?, to file: URL) throws -> any RunningCommand {
        try runner.begin(["xcrun", "simctl", "io", udid, "recordVideo", "--codec=h264", "--mask=ignored", "--force"]
                         + (display.map { ["--display=\($0)"] } ?? []) + [file.path], ready: "Recording started", timeout: 60)
    }
}
