import Foundation
import MontraCore

/// What to capture: `nil` means everything.
public struct Selection: Sendable {
    public var locales, devices, screens: [String]?
    public init(locales: [String]? = nil, devices: [String]? = nil, screens: [String]? = nil) {
        (self.locales, self.devices, self.screens) = (locales, devices, screens)
    }
}

/// One image to take.
struct Shot: Equatable, Sendable {
    var screen: String
    var locale: String
    var region: String
    var device: String
    var appearance: Config.Appearance
    var pose: Config.Pose?
    var orientation: Config.Orientation?
    var arguments: [String]
    var settling: Settling
    /// The UI test that reaches the screen, instead of launch arguments.
    var test: String?

    var path: String { "\(locale)/\(device)/\(appearance.rawValue)/\(screen).png" }
}

/// The shots that share a simulator, in order. Lanes run at the same time.
struct Lane: Sendable {
    var simulator: String
    var shots: [Shot]
}

enum Plan {
    static func lanes(_ config: Config, _ selection: Selection, simulators: [String: [String]]) throws -> [Lane] {
        func pick(_ wanted: [String]?, _ all: [String], _ option: String) throws -> [String] {
            guard let wanted else { return all }
            if let unknown = wanted.first(where: { !all.contains($0) }) {
                throw MontraError(.badConfig, "no \"\(unknown)\" in the config", field: "--\(option)",
                                  fix: "Use one of: \(all.joined(separator: ", ")).")
            }
            return all.filter(wanted.contains)
        }
        let locales = try pick(selection.locales, config.locales.map(\.id), "locales")
        let devices = try pick(selection.devices, config.devices.keys.sorted(), "devices")
        let screens = try pick(selection.screens, config.screens.keys.sorted(), "screens")
        _ = try pick(Array(simulators.keys), config.devices.keys.sorted(), "simulator")

        var lanes: [Lane] = []
        for id in devices {
            let device = config.devices[id]!
            var shots: [Shot] = []
            for locale in locales {
                let region = config.locales.first { $0.id == locale }?.region ?? locale.replacing("-", with: "_")
                for appearance in config.appearances ?? [.light] {
                    for name in screens {
                        let screen = config.screens[name]!
                        shots.append(Shot(
                            screen: name, locale: locale, region: region, device: id, appearance: appearance, pose: device.pose,
                            orientation: device.orientation,
                            arguments: ["-AppleLanguages", "(\(locale))", "-AppleLocale", region]
                                + (config.capture?.arguments ?? []) + (screen.arguments ?? []),
                            settling: Settling(config.capture?.settle, screen.settle), test: screen.test))
                    }
                }
            }
            // Several simulators share the languages. Devices on the same one (the Duo's two screens) take turns.
            let all = simulators[id] ?? [device.simulator]
            for (index, simulator) in all.enumerated() {
                let mine = shots.filter { locales.firstIndex(of: $0.locale)! % all.count == index }
                guard !mine.isEmpty else { continue }
                if let lane = lanes.firstIndex(where: { $0.simulator == simulator }) { lanes[lane].shots += mine }
                else { lanes.append(Lane(simulator: simulator, shots: mine)) }
            }
        }
        return lanes
    }

    /// What to do in one go: a launched shot by itself, and together all the shots one run of UI tests can take, which is
    /// every appearance and orientation of a language and a fold. A simulator restarts for each language, so those go together.
    static func jobs(_ shots: [Shot]) -> [[Shot]] {
        var order: [String] = [], jobs: [[Shot]] = []
        for shot in shots where !order.contains(shot.locale) { order.append(shot.locale) }
        for shot in order.flatMap({ locale in shots.filter { $0.locale == locale } }) {
            if shot.test != nil, let index = jobs.firstIndex(where: { $0[0].test != nil && $0[0].locale == shot.locale && $0[0].pose == shot.pose }) {
                jobs[index].append(shot)
            } else { jobs.append([shot]) }
        }
        return jobs
    }

    /// Mistakes that leave a plausible file behind: the app stuck on one screen, or dark mode not applied.
    static func problems(_ images: [RawManifest.Image]) -> [MontraError] {
        var problems: [MontraError] = []
        for (_, group) in Dictionary(grouping: images, by: { [$0.locale, $0.device, $0.pixels] }).sorted(by: { $0.key.lexicographicallyPrecedes($1.key) }) where group.count > 1 {
            let paths = group.map(\.path).sorted().joined(separator: ", ")
            problems.append(MontraError(.runFailed, "these images are identical: \(paths)",
                                        fix: "Check that each screen's arguments open it, that the app supports dark mode, and raise settle.after if the launch screen was caught."))
        }
        for (device, group) in Dictionary(grouping: images, by: \.device).sorted(by: { $0.key < $1.key })
        where Set(group.map { [$0.width, $0.height] }).count > 1 {
            problems.append(MontraError(.runFailed, "the images of \(device) have different sizes", field: "devices.\(device)",
                                        fix: "Capture that device again; something rotated or folded it."))
        }
        return problems
    }
}
