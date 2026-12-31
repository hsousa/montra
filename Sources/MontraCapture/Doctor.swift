import Foundation
import MontraCore
import MontraSimulator

public struct Finding: Encodable, Sendable {
    public enum Level: String, Encodable, Sendable { case ok, hint, warning, problem }
    public var level: Level
    public var message: String
    public var fix: String?

    public init(level: Level, message: String, fix: String? = nil) { (self.level, self.message, self.fix) = (level, message, fix) }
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
            var found: [SimulatorDevice] = []
            for (id, device) in project.config.devices.sorted(by: { $0.key < $1.key }) {
                for wanted in simulators[id] ?? [device.simulator] {
                    if let match = Simctl.find(wanted, ios: project.config.ios, in: available) {
                        if !found.contains(match) {
                            found.append(match)
                            if Changed.load(store, match.udid) != nil,
                               (try? store.withLock(match.udid, busy: MontraError(.runFailed, "", fix: "")) {}) != nil {
                                findings.append(Finding(level: .warning, message: "\(id): a run that was killed left \(match.name) with its own date, language and settings",
                                                        fix: "Capture on it again: the run puts back what it was before."))
                            }
                            // The same test as capture's, which refuses to erase it.
                            let ours = store.root.appending(path: "installed/\(match.udid)-\(project.config.app.bundleId)")
                            if let container = Simctl.container(of: project.config.app.bundleId, on: match),
                               (try? String(contentsOf: ours, encoding: .utf8))?.contains(container.lastPathComponent) != true {
                                if replaceApp { findings.append(Finding(level: .warning, message: "\(id): the app is already installed on \(match.name), and capture --replace-app will erase its data")) }
                                else { findings.append(Finding(level: .problem, message: "\(id): the app is already installed on \(match.name), and capturing would erase its data",
                                                        fix: "Pass --simulator \(id)=<udid> with a simulator kept for captures, or run capture with --replace-app to erase it.")) }
                            }
                        }
                        findings.append(Finding(level: .ok, message: "\(id): \(match.name), \(match.runtime)"))
                    } else {
                        findings.append(Finding(level: .problem, message: "\(id): no simulator called \"\(wanted)\"\(project.config.ios.map { " with iOS \($0)" } ?? "")",
                                                fix: "Create it in Xcode, or pass --simulator \(id)=<udid>."))
                    }
                }
            }
            if let mix = Self.mix(found) { findings.append(Finding(level: .warning, message: mix)) }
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
