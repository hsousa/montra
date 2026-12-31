import Foundation

public enum Tool {
    /// The next release's: raised right after one, so that an app can ask for what isn't released yet.
    public static let version = "0.15.0"

    /// This montra's own file, through links. The command line reads it at the start, for its version: an install while it runs moves the link.
    public static let executable = Bundle.main.executableURL?.resolvingSymlinksInPath()

    /// The version for people. One that isn't a release says what it was built from.
    public static func label(_ executable: URL? = executable) -> String {
        guard let folder = executable?.deletingLastPathComponent() else { return version }
        // Written by scripts/install.sh, and left out of a release.
        if let build = try? String(contentsOf: folder.deletingLastPathComponent().appending(path: "share/montra/build"), encoding: .utf8) {
            return "\(version)-dev (\(build.trimmingCharacters(in: .whitespacesAndNewlines)))"
        }
        if let repo = folder.path.range(of: "/.build/") { return "\(version)-dev (built in \(folder.path[..<repo.lowerBound]))" }
        return version
    }
}

/// `screenshots/montra.json`. Keep `schema/montra.schema.json` in step (a test compares the keys).
public struct Config: Codable, Sendable {
    public struct App: Codable, Sendable {
        public var bundleId: String
        /// The app's own build command, run in the project folder.
        public var build: [String]?
        /// The built .app, relative to the project folder.
        public var product: String
        /// The app's Apple ID in App Store Connect. Only uploading needs it.
        public var appStoreId: String?
    }
    public struct Locale: Codable, Sendable {
        public var id: String
        /// The region format passed as `-AppleLocale`; the id with `_` when absent.
        public var region: String?
        public var store: [String]?
    }
    public enum Pose: String, Codable, Sendable, CaseIterable { case outer, inner }
    public enum Orientation: String, Codable, Sendable, CaseIterable { case portrait, landscape }
    /// A capture target, not a model: the Duo's two screens are two devices on one simulator.
    public struct Device: Codable, Sendable {
        public var simulator: String
        public var pose: Pose?
        /// Which way up the image is. Without it the device is held naturally and the app decides.
        public var orientation: Orientation?
        public var frame: String?
    }
    public enum Appearance: String, Codable, Sendable, CaseIterable { case light, dark }
    /// `circular` is a quarter of a circle; `continuous` is what iOS draws, which begins to bend earlier.
    public enum Corners: String, Codable, Sendable, CaseIterable { case circular, continuous }
    public struct StatusBar: Codable, Sendable {
        public var time: String?
    }
    public struct Settle: Codable, Sendable {
        /// Never trust the screen before this many seconds: a launch screen is still too.
        public var after: Double?
        /// Settled once identical for this long.
        public var stableFor: Double?
        public var timeout: Double?
        /// For a screen that never stops moving: just wait this long.
        public var delay: Double?
        public init(after: Double? = nil, stableFor: Double? = nil, timeout: Double? = nil, delay: Double? = nil) {
            (self.after, self.stableFor, self.timeout, self.delay) = (after, stableFor, timeout, delay)
        }
    }
    public struct Capture: Codable, Sendable {
        public var arguments: [String]?
        /// Turns on the system's Reduce Motion, so that idle animations hold still. On unless false.
        public var reduceMotion: Bool?
        /// Installs the app anew for each launch, so that nothing it saved shows up in the next screen. On unless false.
        public var freshInstall: Bool?
        public var settle: Settle?
        /// What the app may use without asking, by simctl's names, such as `calendar`: a system prompt would cover the screen.
        public var permissions: [String]?
    }
    /// A Home Screen with the app's widgets, on a simulator montra makes for it.
    public struct Home: Codable, Sendable, Equatable {
        /// An app by its bundle id, or `app` for this one; or a widget.
        public struct Item: Codable, Sendable, Equatable {
            public enum Size: String, Codable, Sendable, CaseIterable { case small, medium, large, extraLarge }
            public var app: String?
            /// The widget's `kind` in the app's code.
            public var widget: String?
            public var size: Size?
            /// The bundle id of the extension it is in. Only needed when the app has several, or for another app's widget.
            public var `extension`: String?
            /// Of a widget: the `part` that a slide or an export shows it by, without the rest of the Home Screen.
            public var name: String?
            /// Of a widget with an App Intent for its settings: their values, by the parameters' names in the app's code.
            public var settings: [String: Setting]?

            /// What to call it in a message.
            public var label: String { name ?? widget ?? app ?? "" }
        }
        public enum Setting: Codable, Sendable, Equatable {
            /// Text, the case of an enum, or the identifier of one of the app's own records.
            case text(String)
            case number(Double)
            case flag(Bool)

            public init(from decoder: any Decoder) throws {
                let value = try decoder.singleValueContainer()
                if let flag = try? value.decode(Bool.self) { self = .flag(flag) } else if let number = try? value.decode(Double.self) { self = .number(number) } else { self = .text(try value.decode(String.self)) }
            }
            public func encode(to encoder: any Encoder) throws {
                var value = encoder.singleValueContainer()
                switch self {
                case .text(let text): try value.encode(text)
                case .number(let number): try value.encode(number)
                case .flag(let flag): try value.encode(flag)
                }
            }
        }
        /// In order, from the top left. What the Home Screen shows after these is up to iOS.
        public var items: [Item]
        /// Bundle ids.
        public var dock: [String]?
        /// An image in the project. `{locale}`, `{device}` and `{appearance}` are filled in. iOS's own when absent.
        public var wallpaper: String?
        /// Launches the app once with these, to save the data its widgets show.
        public var arguments: [String]?
    }
    /// One thing montra's own UI test does in the app. Elements are named by their accessibility identifier.
    public struct Step: Codable, Sendable, Equatable {
        public var tap: String?
        /// The item of the open menu at this place, from the top and from 1. iOS drops the identifiers of many.
        public var choose: Int?
        /// Types into the field that has the keyboard.
        public var type: String?
        public var scrollTo: String?
        public var waitFor: String?
        /// Of a tap: skipped when the element doesn't show up.
        public var optional: Bool?
        /// Only while recording: seconds the finished recording stays here.
        public var wait: Double?
        public enum Direction: String, Codable, Sendable, CaseIterable { case up, down, left, right }
        /// Only while recording: the way the finger moves, at its natural speed.
        public var swipe: Direction?
        /// What a swipe is on. The largest thing that scrolls when absent.
        public var on: String?
        /// Only while recording: an element, and the one it is dragged to, from middle to middle.
        public var drag, to: String?
        /// Of a drag: seconds on the way. By its length when absent.
        public var duration: Double?
        /// Of a tap: seconds the finger stays. Of a drag: seconds it rests before it moves. Short when absent.
        public var press: Double?

        /// What it does, by its field.
        var actions: [String] {
            [("tap", tap), ("choose", choose.map { "\($0)" }), ("type", type), ("scrollTo", scrollTo), ("waitFor", waitFor), ("wait", wait.map { "\($0)" }), ("swipe", swipe?.rawValue), ("drag", drag)]
                .filter { $0.1 != nil }.map(\.0)
        }
    }
    public struct Screen: Codable, Sendable {
        public var arguments: [String]?
        /// Opened once the app runs, in the app's own scheme. Screens with one and the same arguments share a launch.
        public var url: String?
        /// How to get there once the app is open.
        public var steps: [Step]?
        /// The steps taken while the screen is recorded: it is a video then, not an image.
        public var record: [Step]?
        /// What a recording is taken in, since it costs more than an image: the first language and appearance when absent, and the only device.
        public var locales, devices: [String]?
        public var appearances: [Appearance]?
        /// Elements that slides and exports show by themselves: a name for each, and its accessibility identifier.
        public var parts: [String: String]?
        /// The app's own UI test that reaches it, as `Target/Class/testName`, and calls `capture` with the screen's name.
        public var test: String?
        /// A PNG that something else captured, in the project folder. `{locale}`, `{device}` and `{appearance}` are filled in.
        public var file: String?
        public var home: Home?
        public var settle: Settle?
    }

    /// Captures written as plain files, for a website or another tool.
    public struct Export: Codable, Sendable {
        /// Relative to the project folder, with `{locale}`, `{device}`, `{appearance}` and `{screen}`.
        public var to: String
        public var screens: [String]
        /// All of the config's when absent.
        public var devices: [String]?
        public var appearances: [Appearance]?
        public var locales: [String]?
        /// A name from `montra frames list`, `simple`, or `own` for the device's. No frame when absent.
        public var frame: String?
        /// Only this part of the screen: a name from its `parts`, or from its UI test.
        public var part: String?
        /// Pixels of the capture to keep around the part.
        public var margin: Margin?
        /// Rounds the corners, in the capture's pixels.
        public var radius: Radius?
        /// The corners' shape. `circular` when absent, except for a widget's own.
        public var corners: Corners?
        /// On this 3D device, with a transparent background and cut to what is drawn. The rest means what it does for a
        /// `model` layer.
        public var model: String?
        public var finish: String?
        public var turn: Double?
        public var tilt: Double?
        public var ground: Double?
        /// Of the device alone, in pixels, without its shadow.
        public var width: Double?
        /// Of recordings: a dot where the app is tapped, and the app's sound in the file.
        public var taps, sound: Bool?
        /// Of recordings: a PNG of the first frame, named like `to`.
        public var poster: String?
        /// Of a see-through `.mov`: ProRes 4444 when absent.
        public var codec: Codec?

        /// Of see-through clips on a 3D device: how it moves.
        public var motion: Motions?
        /// What a motion's `x` and `y` are shares of, and then the size of the clip, in pixels. The device ends in the middle.
        public var canvas: [Int]?

        /// Pixels of a clip that moves, each way.
        public static let largest = 8192
        public enum Codec: String, Codable, Sendable { case prores, hevc }

        /// One motion, as a layer of a set names it: `"swoop"`, or `{ "name": "swoop", "duration": 0.8 }`.
        public struct Motion: Codable, Sendable {
            public enum Direction: String, Codable, Sendable { case up, down, left, right }
            /// A number of times, or `true`; the same as in a motion's file.
            public enum Repeat: Codable, Sendable {
                case times(Int), always
                public init(from decoder: any Decoder) throws {
                    let container = try decoder.singleValueContainer()
                    if (try? container.decode(Bool.self)) == true { self = .always; return }
                    guard let count = try? container.decode(Int.self), count > 0 else {
                        throw DecodingError.dataCorruptedError(in: container, debugDescription: "not a number of times: write 1 or more, or true for as long as the clip lasts")
                    }
                    self = .times(count)
                }
                public func encode(to encoder: any Encoder) throws {
                    var container = encoder.singleValueContainer()
                    switch self {
                    case .times(let count): try container.encode(count)
                    case .always: try container.encode(true)
                    }
                }
            }
            /// A number, or a formula of numbers.
            public enum Setting: Codable, Sendable {
                case number(Double), formula(String)
                public init(from decoder: any Decoder) throws {
                    let container = try decoder.singleValueContainer()
                    if let text = try? container.decode(String.self) { self = .formula(text) } else { self = .number(try container.decode(Double.self)) }
                }
                public func encode(to encoder: any Encoder) throws {
                    var container = encoder.singleValueContainer()
                    switch self {
                    case .number(let number): try container.encode(number)
                    case .formula(let text): try container.encode(text)
                    }
                }
            }
            public var name: String
            public var duration, delay: Double?
            public var direction: Direction?
            public var `repeat`: Repeat?
            public var settings: [String: Setting]?
        }
        /// One, or a list of them, which add up. By itself, a name can stand for one.
        public struct Motions: Codable, Sendable {
            private struct Item: Codable, Sendable {
                var motion: Motion, isName: Bool
                init(from decoder: any Decoder) throws {
                    if let name = try? decoder.singleValueContainer().decode(String.self) { (motion, isName) = (Motion(name: name), true) }
                    else { (motion, isName) = (try Motion(from: decoder), false) }
                }
                func encode(to encoder: any Encoder) throws {
                    if isName { var container = encoder.singleValueContainer(); try container.encode(motion.name) } else { try motion.encode(to: encoder) }
                }
            }
            private var items: [Item], isList: Bool
            public var list: [Motion] { items.map(\.motion) }
            public init(from decoder: any Decoder) throws {
                isList = (try? decoder.unkeyedContainer()) != nil
                items = isList ? try [Item](from: decoder) : [try Item(from: decoder)]
            }
            /// As it was given, or a misspelt field in it wouldn't be noticed.
            public func encode(to encoder: any Encoder) throws { if isList { try items.encode(to: encoder) } else { try items[0].encode(to: encoder) } }
            /// Where each is in the config, after `motion`.
            func field(_ index: Int) -> String { isList ? ".\(index)" : "" }
        }
        /// A number of pixels, or `own`: what iOS gives the widget, which is another number on each device.
        public enum Radius: Codable, Sendable, Equatable {
            case pixels(Double), own
            public init(from decoder: any Decoder) throws {
                let container = try decoder.singleValueContainer()
                if let text = try? container.decode(String.self) {
                    guard text == "own" else { throw DecodingError.dataCorruptedError(in: container, debugDescription: "\"\(text)\" is neither a number nor \"own\"") }
                    self = .own
                } else { self = .pixels(try container.decode(Double.self)) }
            }
            public func encode(to encoder: any Encoder) throws {
                var container = encoder.singleValueContainer()
                switch self {
                case .pixels(let value): try container.encode(value)
                case .own: try container.encode("own")
                }
            }
        }
        /// One number for all sides, or some of them.
        public struct Margin: Codable, Sendable, Equatable {
            public var top, left, bottom, right: Int?
            public init(top: Int? = nil, left: Int? = nil, bottom: Int? = nil, right: Int? = nil) { (self.top, self.left, self.bottom, self.right) = (top, left, bottom, right) }
            private enum CodingKeys: String, CodingKey { case top, left, bottom, right }
            public init(from decoder: any Decoder) throws {
                if let all = try? decoder.singleValueContainer().decode(Int.self) { self.init(top: all, left: all, bottom: all, right: all); return }
                let sides = try decoder.container(keyedBy: CodingKeys.self)
                func side(_ key: CodingKeys) throws -> Int? { try sides.decodeIfPresent(Int.self, forKey: key) }
                self.init(top: try side(.top), left: try side(.left), bottom: try side(.bottom), right: try side(.right))
            }
            /// By name, in the order they are written.
            public var sides: [(name: String, pixels: Int)] { [("top", top), ("left", left), ("bottom", bottom), ("right", right)].map { ($0, $1 ?? 0) } }
        }
        /// What `to` may end in for a recording; the last two can be see-through.
        static let videos = [".mp4", ".mov", ".webm"]
        /// A recording in a frame, on a 3D device or with round corners, with nothing behind it.
        public var isClip: Bool { to.hasSuffix(".mov") || to.hasSuffix(".webm") }
    }

    /// A Custom Product Page of the App Store: what montra keeps on it. What is absent is left alone there.
    public struct Page: Codable, Sendable {
        /// As in App Store Connect, which has each name once.
        public var name: String
        /// Ids of slides that the version shows, in this page's order. Every device size that has them gets them.
        public var slides: [String]?
        /// A set of one slide or a video, or `set/slide`.
        public var header, search: String?
        /// Of `header` or `search`: the set, and the slide when it is named.
        public static func source(_ text: String) -> (set: String, slide: String?) {
            let parts = text.split(separator: "/", maxSplits: 1).map(String.init)
            return (parts.first ?? "", parts.count > 1 ? parts[1] : nil)
        }
    }

    /// What a recording is taken in; nil for a screen that is an image.
    public struct Takes: Sendable, Equatable {
        public var locales, devices: [String]
        public var appearances: [Appearance]
    }
    public func takes(_ screen: String) -> Takes? {
        guard let screen = screens[screen], screen.record != nil else { return nil }
        return Takes(locales: screen.locales ?? locales.prefix(1).map(\.id), devices: screen.devices ?? (devices.count == 1 ? Array(devices.keys) : []),
                     appearances: screen.appearances ?? [appearances?.first ?? .light])
    }
    /// Whether a screen is taken in this language, on this device, in this appearance.
    public func takes(_ screen: String, locale: String, device: String, appearance: Appearance) -> Bool {
        takes(screen).map { $0.locales.contains(locale) && $0.devices.contains(device) && $0.appearances.contains(appearance) } ?? true
    }

    public var schema: String?
    /// The oldest version of montra that can read this config.
    public var montra: String?
    public var app: App
    public var locales: [Locale]
    public var devices: [String: Device]
    /// The iOS version of the simulators found by name, such as `27.3` or `27`. The newest when absent.
    public var ios: String?
    public var appearances: [Appearance]?
    public var statusBar: StatusBar?
    /// The time the app believes it is: `2026-10-30T12:41`, or `12:41` for today. The real time when absent.
    public var clock: String?
    public var capture: Capture?
    public var screens: [String: Screen]
    public var exports: [String: Export]?
    public var pages: [Page]?
    /// Words that no language's keywords in the store may have, such as other apps' names.
    public var avoidKeywords: [String]?
    /// The app's own check, run in the project folder: what it prints when it fails are problems.
    public var check: [String]?

    enum CodingKeys: String, CodingKey {
        case schema = "$schema"
        case montra, app, locales, devices, ios, appearances, statusBar, clock, capture, screens, exports, pages, avoidKeywords, check
    }

    /// The moment `text` means, in this Mac's time zone, which the simulators share.
    public static func moment(_ text: String, now: Date = Date(), calendar: Calendar = .current) -> Date? {
        guard let match = text.wholeMatch(of: /(?:(\d{4})-(\d\d)-(\d\d)T)?(\d\d?):(\d\d)/) else { return nil }
        var parts = calendar.dateComponents([.year, .month, .day], from: now)
        if let year = match.1, let month = match.2, let day = match.3 { (parts.year, parts.month, parts.day) = (Int(year), Int(month), Int(day)) }
        (parts.hour, parts.minute) = (Int(match.4), Int(match.5))
        // Refuses the 31st of February, and an hour that a clock change skips.
        guard let date = calendar.date(from: parts), calendar.dateComponents([.month, .day, .hour, .minute], from: date)
            == DateComponents(month: parts.month, day: parts.day, hour: parts.hour, minute: parts.minute) else { return nil }
        return date
    }
}

/// An app's repo, as montra sees it.
public struct Project: Sendable {
    public var root: URL
    public var config: Config
    public static let configPath = "screenshots/montra.json"

    public var generated: URL { root.appending(path: ".montra") }
    public var raw: URL { generated.appending(path: "raw") }
    public var out: URL { generated.appending(path: "out") }
    public var review: URL { generated.appending(path: "review") }
    /// The folder the repo keeps its slides, strings and art in.
    public var screenshots: URL { root.appending(path: "screenshots") }
    /// The image a screen comes from when montra doesn't capture it, relative to `root`.
    public func file(_ screen: String, locale: String, device: String, appearance: Config.Appearance) -> String? {
        config.screens[screen]?.file.map { Self.fill($0, locale: locale, device: device, appearance: appearance) }
    }

    public static func fill(_ path: String, locale: String, device: String, appearance: Config.Appearance) -> String {
        path.replacing("{locale}", with: locale).replacing("{device}", with: device).replacing("{appearance}", with: appearance.rawValue)
            .replacing("{-dark}", with: appearance == .dark ? "-dark" : "")
    }
    public var product: URL { root.appending(path: config.app.product) }

    /// Simulators to use on this checkout instead of the config's, by device: `screenshots/montra.local.json`, which git ignores.
    public var simulators: [String: [String]] = [:]
    public static let localPath = "screenshots/montra.local.json"
    private struct Local: Codable { var simulators: [String: [String]] }

    public init(root: URL, config: Config) { (self.root, self.config) = (root, config) }

    /// When something the slides are made from last changed.
    public func lastEdit() -> Date? {
        let files = FileManager.default.enumerator(at: screenshots, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)?.allObjects as? [URL] ?? []
        // Not folders: opening one in Finder is enough to change its date.
        return (files.filter { !$0.hasDirectoryPath && $0.lastPathComponent != "montra.local.json" } + [raw.appending(path: "manifest.json")]).compactMap(Self.modified).max()
    }

    public static func modified(_ file: URL) -> Date? {
        try? FileManager.default.attributesOfItem(atPath: file.path)[.modificationDate] as? Date
    }

    public static func load(_ root: URL) throws -> Project {
        let file = root.appending(path: configPath)
        guard let data = try? Data(contentsOf: file) else {
            throw MontraError(.missing, "no montra config here", file: file.path,
                              fix: "Run montra in the app's repo or pass --project, and create \(configPath).")
        }
        var project = Project(root: root, config: try parse(data))
        if let local = try? Data(contentsOf: root.appending(path: localPath)) {
            project.simulators = try Strict.decode(Local.self, from: local, file: localPath).simulators
            if let unknown = project.simulators.keys.sorted().first(where: { project.config.devices[$0] == nil }) {
                throw MontraError(.badConfig, "no device \"\(unknown)\" in montra.json", file: localPath, field: "simulators.\(unknown)",
                                  fix: "Use one of: \(project.config.devices.keys.sorted().joined(separator: ", ")).")
            }
        }
        return project
    }

    public static func parse(_ data: Data) throws -> Config {
        // Before anything else: an older montra would call a newer field a mistake.
        if let wanted = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["montra"] as? String,
           wanted.first?.isNumber == true, Tool.version.compare(wanted, options: .numeric) == .orderedAscending {
            throw MontraError(.missing, "this project needs montra \(wanted), and this is \(Tool.version)", file: configPath, field: "montra", fix: "Update montra: brew upgrade montra if it came from Homebrew, otherwise pull its repo and run scripts/install.sh.")
        }
        let config = try Strict.decode(Config.self, from: data, file: configPath)
        func require(_ ok: Bool, _ message: String, _ field: String, _ fix: String) throws {
            if !ok { throw MontraError(.badConfig, message, file: configPath, field: field, fix: fix) }
        }
        try require(config.montra.map { $0.wholeMatch(of: /\d+(\.\d+){0,2}/) != nil } ?? true, "not a version", "montra", "Write one like \(Tool.version).")
        try require(config.ios.map { $0.wholeMatch(of: /\d+(\.\d+)*/) != nil } ?? true, "not a version", "ios", "Write one like \"27.3\", or \"27\" for the newest of those.")
        try require(!config.locales.isEmpty, "no locales", "locales", "List at least one locale.")
        try require(!config.devices.isEmpty, "no devices", "devices", "Add at least one device.")
        try require(!config.screens.isEmpty, "no screens", "screens", "Add at least one screen.")
        try require(config.appearances?.isEmpty != true, "no appearances", "appearances", "Use [\"light\"], or remove it.")
        try require(config.app.build?.isEmpty != true, "empty command", "app.build", "Give the command and its arguments, or remove it.")
        try require(config.check?.isEmpty != true, "empty command", "check", "Give the command and its arguments, or remove it.")
        try require(config.app.appStoreId.map { $0.wholeMatch(of: /[0-9]+/) != nil } ?? true, "not an Apple ID", "app.appStoreId",
                    "Use the number under App Information in App Store Connect, in quotes.")
        try require(config.clock.map { Config.moment($0) != nil } ?? true, "not a time", "clock", "Write \"2026-10-30T12:41\", or \"12:41\" for today.")
        let ids = config.locales.map(\.id)
        try require(Set(ids).count == ids.count, "the same locale twice", "locales", "Keep one entry per id.")
        // These become folder and file names.
        for (field, names) in [("locales", ids), ("devices", Array(config.devices.keys)), ("screens", Array(config.screens.keys))] {
            for name in names {
                try require(name.wholeMatch(of: /[A-Za-z0-9][A-Za-z0-9._-]*/) != nil, "\"\(name)\" can't be a file name",
                            field, "Use letters, digits, '.', '-' and '_'.")
            }
        }
        func check(_ step: Config.Step, _ field: String, recorded: Bool) throws {
            let known = ["tap", "choose", "type", "scrollTo", "waitFor"], actions = step.actions
            if !recorded, let only = actions.first(where: { !known.contains($0) }) {
                try require(false, "only while recording", "\(field).\(only)", "Use it in \"record\". Before that, waitFor waits for an element and scrollTo moves the page.")
            }
            try require(actions.count == 1 && ![step.tap, step.type, step.scrollTo, step.waitFor, step.on, step.drag, step.to].contains(""), "not one action", field,
                        recorded ? "Give one of tap, choose, type, scrollTo, waitFor, wait, swipe and drag." : "Give one of tap, choose, type, scrollTo and waitFor.")
            try require(step.optional == nil || step.tap != nil, "only a tap can be optional", "\(field).optional", "Remove it.")
            try require((step.drag == nil) == (step.to == nil), step.to == nil ? "nothing to drag it to" : "only a drag goes to something", "\(field).to",
                        step.to == nil ? "Add the element it is dropped on." : "Remove it, or name what to \"drag\".")
            try require(step.drag == nil || step.drag != step.to, "dragged to itself", "\(field).to", "Name another element.")
            try require(step.duration == nil || step.drag != nil, "only a drag has a duration", "\(field).duration", "Remove it, or add a wait.")
            try require(step.duration.map { $0 >= 0.2 && $0 <= 10 } ?? true, "not between 0.2 and 10 seconds", "\(field).duration", "Correct it.")
            try require(step.choose.map { $0 >= 1 } ?? true, "not a place in a menu", "\(field).choose", "Count the items from the top. The first is 1.")
            try require(step.press == nil || step.tap != nil || step.drag != nil, "only a tap or a drag has a press", "\(field).press", "Remove it.")
            try require(step.press.map { $0 >= 0.1 && $0 <= 5 } ?? true, "not between 0.1 and 5 seconds", "\(field).press", "Correct it. 0.5 is enough to drag what needs a long press, and 1 to open a context menu.")
            try require(step.on == nil || step.swipe != nil, "only a swipe is on something", "\(field).on", "Remove it.")
            try require(step.wait.map { $0 > 0 && $0 <= 60 } ?? true, "not between 0 and 60 seconds", "\(field).wait", "Correct it.")
        }
        for (name, screen) in config.screens {
            if let record = screen.record {
                let field = "screens.\(name)"
                try require(screen.url == nil && screen.test == nil && screen.file == nil && screen.home == nil && screen.parts == nil, "a recording, and url, test, file, home or parts", field,
                            "Keep \"record\" for a screen that opens with launch arguments and steps.")
                try require(!record.isEmpty, "no steps", "\(field).record", "List at least one, such as { \"wait\": 3 }, or remove it.")
                for (index, step) in record.enumerated() { try check(step, "\(field).record.\(index)", recorded: true) }
                for (list, wanted, all) in [("locales", screen.locales, ids), ("devices", screen.devices, Array(config.devices.keys))] {
                    try require(wanted?.isEmpty != true, "none", "\(field).\(list)", "Name at least one, or remove it.")
                    if let unknown = wanted?.first(where: { !all.contains($0) }) {
                        try require(false, "no \"\(unknown)\"", "\(field).\(list)", "Use some of: \(all.sorted().joined(separator: ", ")).")
                    }
                }
                try require(screen.appearances?.isEmpty != true, "none", "\(field).appearances", "Name at least one, or remove it.")
                let looks = config.appearances ?? [.light]
                try require(screen.appearances?.allSatisfy(looks.contains) ?? true, "not one of the config's", "\(field).appearances", "Add it to \"appearances\", or use some of: \(looks.map(\.rawValue).joined(separator: ", ")).")
                try require(screen.devices != nil || config.devices.count == 1, "no devices to record on", "\(field).devices", "Name some of: \(config.devices.keys.sorted().joined(separator: ", ")).")
            } else {
                try require(screen.locales == nil && screen.devices == nil && screen.appearances == nil, "only a recording has its own languages, devices and appearances", "screens.\(name)",
                            "Add \"record\", or remove them: an image is taken wherever a slide shows it.")
            }
            if screen.steps != nil || screen.parts != nil {
                try require(screen.test == nil && screen.file == nil && screen.home == nil, "steps or parts, and another way to get there", "screens.\(name)",
                            "Keep \"steps\" and \"parts\" for a screen that opens with launch arguments. A UI test of the app names its parts itself.")
                try require(screen.steps?.isEmpty != true, "no steps", "screens.\(name).steps", "List at least one, or remove it.")
                try require(screen.parts?.isEmpty != true, "no parts", "screens.\(name).parts", "Name at least one, or remove it.")
                for (part, identifier) in screen.parts ?? [:] {
                    try require(!identifier.isEmpty, "no identifier", "screens.\(name).parts.\(part)", "Write the element's accessibilityIdentifier.")
                }
                for (index, step) in (screen.steps ?? []).enumerated() {
                    try check(step, "screens.\(name).steps.\(index)", recorded: false)
                }
            }
            if let url = screen.url {
                try require(screen.steps == nil && screen.parts == nil && screen.test == nil && screen.file == nil && screen.home == nil, "a URL, and another way to get there", "screens.\(name)",
                            "Keep \"url\" for a screen that needs only launch arguments besides.")
                let scheme = URL(string: url)?.scheme?.lowercased()
                try require(scheme != nil && scheme != "http" && scheme != "https", "not a URL in the app's own scheme", "screens.\(name).url", "Write one like \"myapp://settings\".")
            }
            if let file = screen.file {
                try require(!file.isEmpty && !file.hasPrefix("/"), "not a path in the project", "screens.\(name).file", "Write it relative to the project folder.")
                try require(screen.arguments == nil && screen.test == nil && screen.settle == nil, "a file and a way to capture it", "screens.\(name)",
                            "Keep only \"file\", or remove it so that montra captures the screen.")
            }
            if let home = screen.home {
                let field = "screens.\(name).home"
                try require(screen.arguments == nil && screen.test == nil && screen.file == nil, "a Home Screen and another way to get there", "screens.\(name)",
                            "Keep only \"home\". Launch arguments for the app go in home.arguments.")
                try require(!home.items.isEmpty, "nothing on it", "\(field).items", "List widgets and apps.")
                for (index, item) in home.items.enumerated() {
                    try require((item.app == nil) != (item.widget == nil), "not one app or widget", "\(field).items.\(index)", "Give \"app\", or \"widget\" and \"size\".")
                    try require((item.widget == nil) == (item.size == nil), "a widget needs a size, and only a widget has one", "\(field).items.\(index).size", "Use small, medium, large or extraLarge.")
                    if let settings = item.settings {
                        let place = "\(field).items.\(index).settings"
                        try require(item.widget != nil, "only a widget has settings", place, "Remove them.")
                        try require(!settings.isEmpty, "no settings", place, "Write one, or remove it.")
                    }
                    if let name = item.name {
                        let place = "\(field).items.\(index).name"
                        try require(item.widget != nil, "only a widget can be shown by itself", place, "Remove it.")
                        try require(!name.isEmpty, "no name", place, "Write one, or remove it.")
                        try require(home.items.firstIndex { $0.name == name } == index, "two widgets have the name \"\(name)\"", place, "Give each its own.")
                    }
                }
                try require(home.wallpaper.map { !$0.isEmpty && !$0.hasPrefix("/") } ?? true, "not a path in the project", "\(field).wallpaper", "Write it relative to the project folder.")
            }
            guard let test = screen.test else { continue }
            try require(test.wholeMatch(of: /[^\/\s]+\/[^\/\s]+\/[^\/\s()]+/) != nil, "not a test", "screens.\(name).test", "Write Target/Class/testName.")
            try require(screen.arguments == nil, "a test and launch arguments", "screens.\(name)", "Keep one: a test sets its own launch arguments.")
        }
        for (name, export) in config.exports ?? [:] {
            let field = "exports.\(name)"
            // It overwrites files, so it stays in the project.
            let ending = Config.Export.videos.first(where: export.to.hasSuffix), isVideo = ending != nil
            for (path, place, kind, ends) in [(export.to, "to", isVideo ? "video" : "PNG", ending ?? ".png"), (export.poster ?? "a.png", "poster", "PNG", ".png")] {
                try require(!path.isEmpty && !path.hasPrefix("/") && !path.split(separator: "/").contains("..") && path.hasSuffix(ends),
                            "not a \(kind) in the project", "\(field).\(place)", "Write a path relative to the project folder that ends in \(ends)\(place == "to" ? ", or in .mp4, .mov or .webm for recordings" : "").")
            }
            try require(!export.screens.isEmpty, "no screens", "\(field).screens", "Name at least one.")
            for (wanted, all, list) in [(export.screens, Array(config.screens.keys), "screens"), (export.devices, Array(config.devices.keys), "devices"), (export.locales, ids, "locales")] {
                if let unknown = wanted?.first(where: { !all.contains($0) }) {
                    try require(false, "no \"\(unknown)\"", "\(field).\(list)", "Use some of: \(all.sorted().joined(separator: ", ")).")
                }
            }
            if let other = export.screens.first(where: { (config.screens[$0]?.record != nil) != isVideo }) {
                try require(false, isVideo ? "\"\(other)\" is an image" : "\"\(other)\" is a recording", "\(field).to",
                            isVideo ? "End it in .png, or name only screens with \"record\"." : "End it in .mp4, or in .mov or .webm for a see-through clip, and give the images an export of their own.")
            }
            let takes = export.screens.compactMap { config.takes($0) }
            for (screen, take) in zip(export.screens, takes) {
                for (list, unknown) in [("locales", export.locales?.first { !take.locales.contains($0) }), ("devices", export.devices?.first { !take.devices.contains($0) }),
                                        ("appearances", export.appearances?.first { !take.appearances.contains($0) }?.rawValue)] {
                    if let unknown { try require(false, "\(screen) isn't recorded in \"\(unknown)\"", "\(field).\(list)", "Add it to screens.\(screen).\(list), or remove it here.") }
                }
            }
            func count<T: Hashable>(_ all: [T], _ list: KeyPath<Config.Takes, [T]>) -> Int { isVideo ? Set(takes.flatMap { $0[keyPath: list] }).count : all.count }
            for (list, count) in [("locale", export.locales?.count ?? count(ids, \.locales)), ("device", export.devices?.count ?? count(Array(config.devices.keys), \.devices)),
                                  ("appearance", export.appearances?.count ?? count(config.appearances ?? [.light], \.appearances)), ("screen", export.screens.count)] where count > 1 {
                for (path, place) in [(export.to, "to"), (export.poster, "poster")] {
                    guard let path else { continue }
                    try require(path.contains("{\(list)}") || list == "appearance" && path.contains("{-dark}"), "several \(list)s would have the same name", "\(field).\(place)", "Add {\(list)} to it.")
                }
            }
            let isDressed = export.frame != nil || export.radius != nil || export.model != nil
            if isVideo {
                try require(export.part == nil, "a part of a recording", "\(field).part", "Remove it: a recording has no parts.")
                try require(export.isClip || !isDressed, "an MP4 can't be see-through, so it has no frame, corners or 3D device", field,
                            "End \"to\" in .mov or .webm, or remove \"frame\", \"radius\" and \"model\".")
                try require(!export.isClip || isDressed, "nothing around the recording to see through", field, "Add \"frame\", \"radius\" or \"model\", or end \"to\" in .mp4.")
            } else {
                try require(export.taps == nil && export.sound == nil && export.poster == nil, "only for recordings", field, "Remove \"taps\", \"sound\" and \"poster\".")
            }
            try require(export.motion == nil || export.isClip && export.model != nil, "only for a see-through clip on a 3D device", "\(field).motion", "Add \"model\" and end \"to\" in .mov or .webm, or remove it.")
            if let motions = export.motion {
                try require(!motions.list.isEmpty, "no motions", "\(field).motion", "Name at least one, or remove it.")
                for (index, motion) in motions.list.enumerated() {
                    let place = "\(field).motion\(motions.field(index))"
                    try require(motion.duration ?? 1 > 0, "must be more than zero", "\(place).duration", "Correct it, or remove it for the motion's own.")
                    try require(motion.delay ?? 0 >= 0, "must be zero or more", "\(place).delay", "Correct it.")
                }
            }
            if let canvas = export.canvas {
                try require(export.motion != nil, "only for a clip with a motion", "\(field).canvas", "Add \"motion\", or remove it: the clip is cut to what is drawn.")
                try require(canvas.count == 2 && canvas.allSatisfy { (2...Config.Export.largest).contains($0) && $0 % 2 == 0 }, "not a width and a height", "\(field).canvas",
                            "Write two even numbers up to \(Config.Export.largest), such as [1080, 1920].")
            }
            try require(export.codec == nil || ending == ".mov", "only for a .mov", "\(field).codec", "Remove it: only a .mov has a choice.")
            try require(export.frame == nil || export.part == nil && export.radius == nil, "a frame around a part, or with its own corners", field, "Keep \"frame\", or \"part\" and \"radius\".")
            try require(export.corners == nil || export.radius != nil, "no corners to shape", "\(field).corners", "Add \"radius\", or remove it.")
            try require(export.radius != .own || export.part != nil, "only a part has corners of its own", "\(field).radius", "Write a number, or add \"part\".")
            if let margin = export.margin {
                try require(export.part != nil, "a margin around nothing", "\(field).margin", "Add \"part\", or remove it.")
                for (side, pixels) in margin.sides { try require(pixels >= 0, "must be zero or more", "\(field).margin.\(side)", "Correct it.") }
                try require(export.radius != .own, "the element's own corners are inside its margin", "\(field).radius", "Write a number for the larger box, or remove \"margin\".")
            }
            if export.model != nil {
                try require(export.frame == nil && export.part == nil && export.radius == nil, "a 3D device, and a frame, part or corners", field, "Keep \"model\" or the others.")
                try require((1...4000).contains(export.width ?? 0), "no width between 1 and 4000", "\(field).width", "Say how wide the device is, in pixels.")
                try require((-80...80).contains(export.tilt ?? 0), "not between -80 and 80", "\(field).tilt", "Correct it.")
                try require((0...1).contains(export.ground ?? 0), "not between 0 and 1", "\(field).ground", "Correct it.")
            } else {
                try require(export.finish == nil && export.turn == nil && export.tilt == nil && export.ground == nil && export.width == nil, "only for a 3D device", field,
                            "Add \"model\", or remove \"finish\", \"turn\", \"tilt\", \"ground\" and \"width\".")
            }
        }
        for (index, page) in (config.pages ?? []).enumerated() {
            let field = "pages.\(index)"
            try require(!page.name.isEmpty, "no name", "\(field).name", "Write the page's name in App Store Connect.")
            try require(config.pages?.firstIndex { $0.name == page.name } == index, "two pages have the name \"\(page.name)\"", "\(field).name", "Keep one: the store has each name once.")
            try require(page.slides != nil || page.header != nil || page.search != nil, "nothing to show", field, "Add \"slides\", \"header\" or \"search\".")
            if let slides = page.slides {
                try require((1...10).contains(slides.count), "\(slides.count) slides", "\(field).slides", "Name 1 to 10, or remove it to leave the page's own alone.")
                try require(Set(slides).count == slides.count, "the same slide twice", "\(field).slides", "Keep each once.")
            }
            for (place, source) in [("header", page.header), ("search", page.search)] {
                try require(source.map { $0.wholeMatch(of: /[^\/]+(\/[^\/]+)?/) != nil } ?? true, "not a set", "\(field).\(place)", "Write a set's name, or \"set/slide\".")
            }
        }
        if let avoid = config.avoidKeywords {
            try require(!avoid.isEmpty, "no words", "avoidKeywords", "Write at least one, or remove it.")
            for (index, word) in avoid.enumerated() { try require(word.contains { $0.isLetter || $0.isNumber }, "not a word", "avoidKeywords.\(index)", "Write one, or remove it.") }
        }
        let settles = [("capture.settle", config.capture?.settle)] + config.screens.map { ("screens.\($0).settle", $1.settle) }
        for (field, settle) in settles {
            let values = [settle?.after, settle?.stableFor, settle?.timeout, settle?.delay].compactMap { $0 }
            try require(values.allSatisfy { $0 >= 0 }, "negative time", field, "Use seconds, zero or more.")
        }
        return config
    }
}
