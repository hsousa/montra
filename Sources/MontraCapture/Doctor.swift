import Foundation
import MontraCore
import MontraSimulator

public struct Finding: Encodable, Sendable {
    public enum Level: String, Encodable, Sendable { case ok, warning, problem }
    public var level: Level
    public var message: String
    public var fix: String?
}

extension Capture {
    /// What would stop a capture, without booting or building anything.
    public func doctor(simulators: [String: [String]] = [:]) -> [Finding] {
        var findings: [Finding] = []
        func problem(_ error: any Error) {
            let error = error as? MontraError ?? MontraError(.runFailed, error.localizedDescription, fix: "Run it again.")
            findings.append(Finding(level: .problem, message: error.message, fix: error.fix))
        }
        do {
            let available = try simctl.devices()
            findings.append(Finding(level: .ok, message: "Xcode's simulator tools work"))
            for (id, device) in project.config.devices.sorted(by: { $0.key < $1.key }) {
                for wanted in simulators[id] ?? [device.simulator] {
                    if let match = Simctl.find(wanted, in: available) {
                        findings.append(Finding(level: .ok, message: "\(id): \(match.name), \(match.runtime)"))
                    } else {
                        findings.append(Finding(level: .problem, message: "\(id): no simulator called \"\(wanted)\"",
                                                fix: "Create it in Xcode, or pass --simulator \(id)=<udid>."))
                    }
                }
            }
        } catch { problem(error) }
        if project.config.devices.values.contains(where: { $0.pose != nil || $0.orientation != nil }) {
            do {
                _ = try Poser.helper(simctl.runner, cache: store.root.appending(path: "tools"))
                findings.append(Finding(level: .ok, message: "the fold and turn helper builds (experimental)"))
            } catch { problem(error) }
        }
        if FileManager.default.fileExists(atPath: project.product.path) {
            findings.append(Finding(level: .ok, message: "the app is built"))
        } else if project.config.app.build == nil {
            findings.append(Finding(level: .problem, message: "no app at \(project.product.path)", fix: "Build it, or add app.build."))
        } else {
            findings.append(Finding(level: .ok, message: "the app isn't built yet; capture will build it"))
        }
        do {
            let status = try store.status()
            findings.append(Finding(level: .ok, message: "store: \(status.bytes / 1_000_000) MB in \(status.path)"))
        } catch { problem(error) }
        return findings
    }
}
