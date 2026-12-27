import Foundation
import MontraCore

/// What to capture: `nil` means everything.
public struct Selection: Sendable {
    public var locales, devices, screens: [String]?
    /// The captures the slides show, as paths in `raw/`.
    public var used: Set<String>?
    public init(locales: [String]? = nil, devices: [String]? = nil, screens: [String]? = nil, used: Set<String>? = nil) {
        (self.locales, self.devices, self.screens, self.used) = (locales, devices, screens, used)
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
    /// Opened in the running app.
    var url: String?
    var settling: Settling
    /// The UI test that reaches the screen, instead of launch arguments.
    var test: String?
    /// What montra's own UI test does once the app is open, and the elements it measures.
    var steps: [Config.Step]?
    var parts: [String: String]?
    /// The steps taken while the screen is recorded: a video then, not an image.
    var record: [Config.Step]?
    /// The project's own image of the screen, instead of a capture.
    var file: String?
    /// A Home Screen, on a simulator made for it.
    var home: Config.Home?

    /// Whether montra's own UI test takes the app there.
    var isDriven: Bool { steps != nil || parts != nil || record != nil }

    /// Which way up, in a word: "natural" leaves it to the app.
    var turn: String { orientation?.rawValue ?? "natural" }
    /// Held another way than the device is by itself. An unfolded Duo is landscape.
    var isTurned: Bool { orientation == (pose == .inner ? .portrait : .landscape) }

    /// Whether the app that was launched for this shot can show `next` without another launch.
    func leads(to next: Shot) -> Bool {
        next.device == device && next.locale == locale && next.arguments == arguments && (next.url != nil || next.screen == screen)
    }

    var path: String { "\(locale)/\(device)/\(appearance.rawValue)/\(screen).\(record == nil ? "png" : "mp4")" }
    /// Of a recording.
    var sound: String { "\(locale)/\(device)/\(appearance.rawValue)/\(screen).wav" }
}

/// The shots that share a simulator, in order. Lanes run at the same time.
struct Lane: Sendable {
    var simulator: String
    /// `simulator` is only the model for a new one.
    var makesOne = false
    var shots: [Shot]
}

enum Plan {
    /// The images asked for, a device at a time.
    static func shots(_ project: Project, _ selection: Selection) throws -> [Shot] {
        let config = project.config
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
        var shots: [Shot] = []
        for id in devices {
            let device = config.devices[id]!
            for locale in locales {
                let region = config.locales.first { $0.id == locale }?.region ?? locale.replacing("-", with: "_")
                for appearance in config.appearances ?? [.light] {
                    for name in screens where config.takes(name, locale: locale, device: id, appearance: appearance) {
                        let screen = config.screens[name]!
                        let language = ["-AppleLanguages", "(\(locale))", "-AppleLocale", region]
                        shots.append(Shot(
                            screen: name, locale: locale, region: region, device: id, appearance: appearance, pose: device.pose,
                            orientation: device.orientation,
                            arguments: language + (screen.home.map { $0.arguments ?? [] } ?? (config.capture?.arguments ?? []) + (screen.arguments ?? [])),
                            url: screen.url,
                            // Widgets show a grey stand-in first, which holds still too.
                            settling: Settling(screen.home == nil ? config.capture?.settle : Config.Settle(after: 6, stableFor: 4, timeout: 90), screen.settle), test: screen.test, steps: screen.steps, parts: screen.parts, record: screen.record,
                            file: project.file(name, locale: locale, device: id, appearance: appearance), home: screen.home))
                    }
                }
            }
        }
        guard !shots.isEmpty else {
            throw MontraError(.badConfig, "\(screens.joined(separator: ", ")) \(screens.count == 1 ? "isn't" : "aren't") recorded there", field: "screens",
                              fix: "Add the language and the device to the screen's own \"locales\" and \"devices\", or ask for others.")
        }
        guard let used = selection.used else { return shots }
        // A screen asked for by name is taken everywhere when no slide shows it yet.
        let shown = Set(shots.filter { used.contains($0.path) }.map(\.screen))
        let kept = shots.filter { used.contains($0.path) || selection.screens != nil && !shown.contains($0.screen) }
        guard !kept.isEmpty else {
            throw MontraError(.badConfig, "no slide shows any of these captures", field: "screenshots/sets", fix: "Add them to a slide, name them with --screens, or pass --all.")
        }
        return kept
    }

    static func lanes(_ config: Config, _ shots: [Shot], simulators: [String: [String]]) throws -> [Lane] {
        if let unknown = simulators.keys.sorted().first(where: { config.devices[$0] == nil }) {
            throw MontraError(.badConfig, "no \"\(unknown)\" in the config", field: "--simulator", fix: "Use one of: \(config.devices.keys.sorted().joined(separator: ", ")).")
        }
        let locales = config.locales.map(\.id).filter { locale in shots.contains { $0.locale == locale } }
        var lanes: [Lane] = []
        for (id, device) in config.devices.sorted(by: { $0.key < $1.key }) {
            // Several simulators share the languages. Devices on the same one (the Duo's two screens) take turns.
            let all = simulators[id] ?? [device.simulator]
            let home = shots.filter { $0.device == id && $0.home != nil }
            if !home.isEmpty {
                if let lane = lanes.firstIndex(where: { $0.simulator == all[0] && $0.makesOne }) { lanes[lane].shots += home }
                else { lanes.append(Lane(simulator: all[0], makesOne: true, shots: home)) }
            }
            for (index, simulator) in all.enumerated() {
                let mine = shots.filter { $0.device == id && $0.home == nil && locales.firstIndex(of: $0.locale)! % all.count == index }
                guard !mine.isEmpty else { continue }
                if let lane = lanes.firstIndex(where: { $0.simulator == simulator && !$0.makesOne }) { lanes[lane].shots += mine }
                else { lanes.append(Lane(simulator: simulator, shots: mine)) }
            }
        }
        return lanes
    }

    /// What to do in one go: a launched shot by itself, and together all the shots one run of UI tests can take, which is
    /// every appearance of a language and a fold, and with montra's own test every orientation: that takes a screen's steps
    /// again for each, while the app's own scrolls once, for the way up it finds. A simulator restarts for each language, so
    /// those go together. Launched shots that can share a launch follow each other.
    static func jobs(_ shots: [Shot]) -> [[Shot]] {
        var order: [String] = [], jobs: [[Shot]] = []
        for shot in shots where !order.contains(shot.locale) { order.append(shot.locale) }
        for shot in order.flatMap({ locale in shots.filter { $0.locale == locale } }) {
            // A recording has the app to itself: with its own settings, and taken again alone.
            if shot.record != nil { jobs.append([shot]); continue }
            if shot.test != nil || shot.isDriven, let index = jobs.firstIndex(where: { $0[0].record == nil && ($0[0].test != nil) == (shot.test != nil) && $0[0].isDriven == shot.isDriven && $0[0].locale == shot.locale && $0[0].pose == shot.pose && (shot.test == nil || $0[0].isTurned == shot.isTurned) }) {
                jobs[index].append(shot)
            } else if shot.test == nil, !shot.isDriven, shot.home == nil,
                      let index = jobs.lastIndex(where: { $0[0].test == nil && !$0[0].isDriven && $0[0].home == nil && $0[0].leads(to: shot) }) {
                jobs.insert([shot], at: index + 1)
            } else { jobs.append([shot]) }
        }
        return jobs
    }

    /// Mistakes that leave a plausible file behind: the app stuck on one screen, or dark mode not applied.
    /// - shots: what was to be captured. Screens that differ only by steps such as a scroll can be the same on a large device.
    static func problems(_ images: [RawManifest.Image], _ shots: [Shot]) -> (problems: [MontraError], warnings: [String]) {
        let images = images.filter { $0.source == nil && $0.recording == nil }
        var problems: [MontraError] = [], warnings: [String] = []
        let ways = Dictionary(shots.map { ($0.path, $0) }) { first, _ in first }
        /// The same way there, but for steps that may have nothing to do and for parts, which are only measured.
        func alike(_ shots: [Shot]) -> Bool {
            func firm(_ shot: Shot) -> [Config.Step] { (shot.steps ?? []).filter { $0.scrollTo == nil && $0.waitFor == nil && $0.optional != true } }
            return shots.allSatisfy {
                $0.test == nil && $0.home == nil && $0.appearance == shots[0].appearance && $0.arguments == shots[0].arguments && $0.url == shots[0].url && firm($0) == firm(shots[0])
            } && shots.contains(where: \.isDriven)
        }
        for (_, group) in Dictionary(grouping: images, by: { [$0.locale, $0.device, $0.pixels] }).sorted(by: { $0.key.lexicographicallyPrecedes($1.key) }) where group.count > 1 {
            let paths = group.map(\.path).sorted().joined(separator: ", ")
            let shots = group.compactMap { ways[$0.path] }
            if shots.count == group.count, alike(shots) {
                // With the same steps they differ only by their parts, so nothing is wrong.
                if !shots.contains(where: { $0.parts != nil }) || shots.contains(where: { ($0.steps ?? []) != (shots[0].steps ?? []) }) {
                    warnings.append("these images are identical, since their steps change nothing there: \(paths)")
                }
                continue
            }
            problems.append(MontraError(.runFailed, "these images are identical: \(paths)",
                                        fix: "Check that each screen's arguments open it, that the app supports dark mode, and raise settle.after if the launch screen was caught."))
        }
        for (device, group) in Dictionary(grouping: images, by: \.device).sorted(by: { $0.key < $1.key })
        where Set(group.map { [$0.width, $0.height] }).count > 1 {
            problems.append(MontraError(.runFailed, "the images of \(device) have different sizes", field: "devices.\(device)",
                                        fix: "Capture that device again; something rotated or folded it."))
        }
        return (problems, warnings)
    }

    /// Languages whose Home Screen looks unlike most others': widgets drawn before the app had saved their data still look
    /// finished. Measured: under 2% between languages that are right, 4.7% and more with widgets in another state.
    /// - images: of every language there is, not only this run's, so that one captured by itself is compared too.
    static func oddHomes(_ images: [RawManifest.Image], _ shots: [Shot], look: (RawManifest.Image) -> Pixels.Glance?) -> [String] {
        let homes = Dictionary(shots.filter { $0.home != nil }.map { ($0.path, $0) }) { first, _ in first }
        // Right-to-left languages mirror the page, and a wallpaper can be a language's own.
        let groups = Dictionary(grouping: images.filter { homes[$0.path] != nil }) { image in
            let wallpaper = homes[image.path]?.home?.wallpaper ?? ""
            return [image.screen, image.device, image.appearance.rawValue, "\(Locale.Language(identifier: image.locale).characterDirection)",
                    wallpaper.contains("{locale}") ? image.locale : ""]
        }
        return groups.sorted { $0.key.lexicographicallyPrecedes($1.key) }.compactMap { _, group in
            guard group.count > 1 else { return nil }
            let looks = group.sorted { $0.path < $1.path }.compactMap { image in look(image).map { (image.path, $0) } }
            let odd = looks.indices.filter { index in
                looks.indices.count { $0 != index && looks[index].1.difference(from: looks[$0].1) > 0.03 } * 2 > looks.count - 1
            }.map { looks[$0].0 }
            guard !odd.isEmpty else { return nil }
            return "the Home Screen looks different in some languages, so look at \(odd.joined(separator: ", ")): the widgets may have been drawn "
                + "before the app saved their data. If so, raise capture.settle.after and capture those again."
        }
    }
}
