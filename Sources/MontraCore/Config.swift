import Foundation

/// `screenshots/montra.json`. Keep `schema/montra.schema.json` in step (a test compares the keys).
public struct Config: Codable, Sendable {
    public struct App: Codable, Sendable {
        public var bundleId: String
        /// The app's own build command, run in the project folder.
        public var build: [String]?
        /// The built .app, relative to the project folder.
        public var product: String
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
    }
    public enum Driver: String, Codable, Sendable { case launch }
    public struct Capture: Codable, Sendable {
        public var driver: Driver?
        public var arguments: [String]?
        /// Turns on the system's Reduce Motion, so that idle animations hold still. On unless false.
        public var reduceMotion: Bool?
        public var settle: Settle?
    }
    public struct Screen: Codable, Sendable {
        public var arguments: [String]?
        public var settle: Settle?
    }

    public var schema: String?
    public var app: App
    public var locales: [Locale]
    public var devices: [String: Device]
    public var appearances: [Appearance]?
    public var statusBar: StatusBar?
    public var capture: Capture?
    public var screens: [String: Screen]

    enum CodingKeys: String, CodingKey {
        case schema = "$schema"
        case app, locales, devices, appearances, statusBar, capture, screens
    }
}

/// An app's repo, as montra sees it.
public struct Project: Sendable {
    public var root: URL
    public var config: Config
    public static let configPath = "screenshots/montra.json"

    public var generated: URL { root.appending(path: ".montra") }
    public var raw: URL { generated.appending(path: "raw") }
    public var product: URL { root.appending(path: config.app.product) }

    public init(root: URL, config: Config) { (self.root, self.config) = (root, config) }

    public static func load(_ root: URL) throws -> Project {
        let file = root.appending(path: configPath)
        guard let data = try? Data(contentsOf: file) else {
            throw MontraError(.missing, "no montra config here", file: file.path,
                              fix: "Run montra in the app's repo or pass --project, and create \(configPath).")
        }
        return Project(root: root, config: try parse(data))
    }

    public static func parse(_ data: Data) throws -> Config {
        func bad(_ message: String, _ field: String?, _ fix: String) -> MontraError {
            MontraError(.badConfig, message, file: configPath, field: field, fix: fix)
        }
        func path(_ keys: [any CodingKey]) -> String {
            keys.map { $0.intValue.map(String.init) ?? $0.stringValue }.joined(separator: ".")
        }
        let config: Config
        do {
            config = try JSON.decoder().decode(Config.self, from: data)
        } catch let DecodingError.keyNotFound(key, context) {
            throw bad("missing field", path(context.codingPath + [key]), "Add \"\(key.stringValue)\".")
        } catch let DecodingError.typeMismatch(type, context) {
            throw bad("wrong type, expected \(type)", path(context.codingPath), "Change the value to match the schema.")
        } catch let DecodingError.valueNotFound(type, context) {
            throw bad("null, expected \(type)", path(context.codingPath), "Give it a value.")
        } catch let DecodingError.dataCorrupted(context) {
            let detail = (context.underlyingError as NSError?)?.userInfo[NSDebugDescriptionErrorKey] as? String
            throw bad(detail ?? context.debugDescription, context.codingPath.isEmpty ? nil : path(context.codingPath),
                      "Correct the value; schema/montra.schema.json lists what is allowed.")
        }

        // A misspelt field would otherwise be ignored: every key must survive a round trip.
        let given = try JSONSerialization.jsonObject(with: data)
        let known = try JSONSerialization.jsonObject(with: JSON.encoder().encode(config))
        if let field = unknownKey(given, known, []) {
            throw bad("unknown field", field, "Remove it or correct its spelling.")
        }

        func require(_ ok: Bool, _ message: String, _ field: String, _ fix: String) throws {
            if !ok { throw bad(message, field, fix) }
        }
        try require(!config.locales.isEmpty, "no locales", "locales", "List at least one locale.")
        try require(!config.devices.isEmpty, "no devices", "devices", "Add at least one device.")
        try require(!config.screens.isEmpty, "no screens", "screens", "Add at least one screen.")
        try require(config.appearances?.isEmpty != true, "no appearances", "appearances", "Use [\"light\"], or remove it.")
        try require(config.app.build?.isEmpty != true, "empty command", "app.build", "Give the command and its arguments, or remove it.")
        let ids = config.locales.map(\.id)
        try require(Set(ids).count == ids.count, "the same locale twice", "locales", "Keep one entry per id.")
        // These become folder and file names.
        for (field, names) in [("locales", ids), ("devices", Array(config.devices.keys)), ("screens", Array(config.screens.keys))] {
            for name in names {
                try require(name.wholeMatch(of: /[A-Za-z0-9][A-Za-z0-9._-]*/) != nil, "\"\(name)\" can't be a file name",
                            field, "Use letters, digits, '.', '-' and '_'.")
            }
        }
        let settles = [("capture.settle", config.capture?.settle)] + config.screens.map { ("screens.\($0).settle", $1.settle) }
        for (field, settle) in settles {
            let values = [settle?.after, settle?.stableFor, settle?.timeout, settle?.delay].compactMap { $0 }
            try require(values.allSatisfy { $0 >= 0 }, "negative time", field, "Use seconds, zero or more.")
        }
        return config
    }

    private static func unknownKey(_ given: Any, _ known: Any, _ path: [String]) -> String? {
        if let given = given as? [String: Any], let known = known as? [String: Any] {
            for (key, value) in given.sorted(by: { $0.key < $1.key }) where !(value is NSNull) {
                guard let match = known[key] else { return (path + [key]).joined(separator: ".") }
                if let found = unknownKey(value, match, path + [key]) { return found }
            }
        } else if let given = given as? [Any], let known = known as? [Any] {
            for (index, pair) in zip(given, known).enumerated() {
                if let found = unknownKey(pair.0, pair.1, path + [String(index)]) { return found }
            }
        }
        return nil
    }
}
