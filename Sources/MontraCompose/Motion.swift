import Foundation
import MontraCore

/// `<name>.json`: how a layer comes to its place, or moves around it, in a way that fits any layer and canvas. Keep `schema/motion.schema.json` in step.
struct Motion: Codable {
    enum Direction: String, Codable { case up, down, left, right }
    enum Repeat: Codable {
        case times(Int), always
        init(from decoder: any Decoder) throws {
            let container = try decoder.singleValueContainer()
            if (try? container.decode(Bool.self)) == true { self = .always; return }
            guard let count = try? container.decode(Int.self), count > 0 else {
                throw DecodingError.dataCorruptedError(in: container, debugDescription: "not a number of times: write 1 or more, or true for as long as the layer shows")
            }
            self = .times(count)
        }
        func encode(to encoder: any Encoder) throws {
            var container = encoder.singleValueContainer()
            switch self {
            case .times(let count): try container.encode(count)
            case .always: try container.encode(true)
            }
        }
    }
    /// How one number of a layer moves.
    enum Track: Codable {
        /// Times are shares of the duration. The last leaves the layer's own number as it is.
        case keyframes([Keyframe])
        case formula(Formula)
        init(from decoder: any Decoder) throws {
            let isText = (try? decoder.singleValueContainer().decode(String.self)) != nil
            self = isText ? .formula(try Formula(from: decoder)) : .keyframes(try [Keyframe](from: decoder))
        }
        func encode(to encoder: any Encoder) throws {
            switch self {
            case .keyframes(let keys): try keys.encode(to: encoder)
            case .formula(let formula): try formula.encode(to: encoder)
            }
        }
        var formula: Formula? { if case .formula(let formula) = self { formula } else { nil } }
        func value(_ names: [String: Double]) -> Double {
            switch self {
            case .keyframes(let keys): keys.value(at: names["t"]!)
            case .formula(let formula): formula.value(names)
            }
        }
    }
    /// Every value is on top of the layer's own.
    struct Keys: Codable {
        /// Shares of the canvas, to the right and down.
        var x, y: Track?
        /// Degrees.
        var rotate, turn, tilt: Track?
        /// Times the layer's own.
        var scale, opacity: Track?
        var all: [(name: String, track: Track?, rest: Double)] {
            [("x", x, 0), ("y", y, 0), ("rotate", rotate, 0), ("turn", turn, 0), ("tilt", tilt, 0), ("scale", scale, 1), ("opacity", opacity, 1)]
        }
    }
    /// What a number of its own is unless a set changes it: `1`, or `{ "default": 1, "about": "Times around." }`.
    struct Setting: Codable {
        var value: Double
        var about: String?
        private var isPlain = true
        private enum CodingKeys: String, CodingKey { case value = "default", about }
        init(from decoder: any Decoder) throws {
            if let number = try? decoder.singleValueContainer().decode(Double.self) { value = number; return }
            guard let container = try? decoder.container(keyedBy: CodingKeys.self) else {
                throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "not a number: write 1, or { \"default\": 1, \"about\": \"What it does.\" }"))
            }
            (value, about, isPlain) = (try container.decode(Double.self, forKey: .value), try container.decodeIfPresent(String.self, forKey: .about), false)
        }
        func encode(to encoder: any Encoder) throws {
            if isPlain { var container = encoder.singleValueContainer(); try container.encode(value); return }
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(value, forKey: .value)
            try container.encodeIfPresent(about, forKey: .about)
        }
        /// Without what is said about it.
        var plain: Setting { var setting = self; (setting.about, setting.isPlain) = (nil, true); return setting }
    }
    var schema: String?
    var about: String?
    /// Seconds.
    var duration: Double
    /// The way it goes as it is written. Without one, a layer can't ask for another.
    var direction: Direction?
    var `repeat`: Repeat?
    /// Numbers its formulas use, that a slide or a layer can change.
    var settings: [String: Setting]?
    /// Steps on the way, by name.
    var `let`: [String: Formula]?
    var keys: Keys
    /// Those of `let`, each after the ones it needs.
    private(set) var steps: [String] = []

    enum CodingKeys: String, CodingKey { case schema = "$schema", about, duration, direction, `repeat`, settings, `let`, keys }

    /// What a formula knows besides the file's own names.
    static let given = ["t", "seconds", "duration", "x", "y", "i", "n"]
    /// Came later, so a file may have it as a name of its own, which wins.
    static let givenLater = ["now"]

    static func read(_ data: Data, file: String) throws -> Motion {
        var motion = try Strict.decode(Motion.self, from: data, file: file)
        func bad(_ message: String, _ field: String, _ fix: String) -> MontraError { MontraError(.badConfig, message, file: file, field: field, fix: fix) }
        guard motion.duration > 0 else { throw bad("must be more than zero", "duration", "Give its seconds.") }
        let all = motion.keys.all, settings = motion.settings ?? [:], steps = motion.let ?? [:]
        guard all.contains(where: { $0.track != nil }) else { throw bad("nothing moves", "keys", "Add x, y, rotate, scale, opacity, turn or tilt.") }
        for (name, field) in settings.keys.sorted().map({ ($0, "settings.\($0)") }) + steps.keys.sorted().map({ ($0, "let.\($0)") }) {
            guard name.wholeMatch(of: /[A-Za-z][A-Za-z0-9]*/) != nil else { throw bad("not a name a formula can use", field, "Use letters and digits, beginning with a letter.") }
            guard !given.contains(name), Formula.constants[name] == nil, !Formula.functions.contains(name) else { throw bad("\"\(name)\" means something already", field, "Give it another name.") }
        }
        if let twice = steps.keys.sorted().first(where: { settings[$0] != nil }) { throw bad("a setting has that name", "let.\(twice)", "Give one of them another name.") }
        for (field, formula) in steps.sorted(by: { $0.key < $1.key }).map({ ("let.\($0)", $1) }) + all.compactMap({ key in key.track?.formula.map { ("keys.\(key.name)", $0) } }) {
            if let unknown = formula.names.sorted().first(where: { !(given + givenLater).contains($0) && settings[$0] == nil && steps[$0] == nil }) {
                throw bad("no \"\(unknown)\" to work with", field, "Use one of: \((given + givenLater + settings.keys.sorted() + steps.keys.sorted()).joined(separator: ", ")). Or add it to \"settings\" or \"let\".")
            }
        }
        while motion.steps.count < steps.count {
            let left = steps.filter { !motion.steps.contains($0.key) }
            let ready = left.filter { $0.value.names.allSatisfy { left[$0] == nil } }.keys.sorted()
            guard !ready.isEmpty else { throw bad("these need each other: \(left.keys.sorted().joined(separator: ", "))", "let", "Break the circle.") }
            motion.steps += ready
        }
        if motion.direction != nil, motion.uses("x") || motion.uses("y") { throw bad("a path that depends on the layer's place can't be turned", "direction", "Remove it. Layers can choose between ways with a setting.") }
        for (name, track, rest) in all {
            guard case .keyframes(let keys)? = track else { continue }
            guard let last = keys.last, keys[0].at >= 0, last.at <= 1, zip(keys, keys.dropFirst()).allSatisfy({ $0.at < $1.at }) else {
                throw bad("a motion's keyframes need times from 0 to 1, each later than the one before", "keys.\(name)", "Write shares of the duration, such as [[0, 0.8], [1, 0, \"easeOut\"]].")
            }
            guard last.value == rest else { throw bad("it doesn't end where the layer is placed", "keys.\(name)", "End with \(Int(rest)), which leaves the layer's own \(name) as it is. A formula may end anywhere.") }
            if name == "scale", keys.contains(where: { $0.value < 0 }) { throw bad("must be zero or more", "keys.scale", "Correct it.") }
            if name == "opacity", keys.contains(where: { !(0...1).contains($0.value) }) { throw bad("not between 0 and 1", "keys.opacity", "Correct it.") }
        }
        return motion
    }

    var hasFormulas: Bool { keys.all.contains { $0.track?.formula != nil } }
    /// Whether what it draws depends on that name.
    func uses(_ name: String) -> Bool {
        (keys.all.compactMap { $0.track?.formula } + (`let` ?? [:]).values).contains { $0.names.contains(name) }
    }
}

/// One motion of a layer: `"swoop"`, or `{ "name": "swoop", "duration": 0.8 }` to change its settings.
struct LayerMotion: Codable {
    var name: String
    var duration: Double?
    var direction: Motion.Direction?
    var `repeat`: Motion.Repeat?
    /// Seconds after the layer shows.
    var delay: Double?
    /// Backwards, and done when the layer goes.
    var leave: Bool?
    /// How far it is into its motion, there and back as often as wanted. It takes the place of the time since the layer shows.
    var play: Play?
    /// On a group: the layers inside move instead, each by itself, this many seconds after the one before.
    var each: Double?
    /// The motion's own ones.
    var settings: [String: Constant]?

    /// Keyframes of the motion's seconds, at seconds of the slide.
    enum Play: Codable {
        /// The slide's own.
        case shared
        case keyframes([Keyframe])
        init(from decoder: any Decoder) throws {
            if let flag = try? decoder.singleValueContainer().decode(Bool.self) {
                guard flag else { throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "not a timeline: write true for the slide's \"play\", keyframes such as [[3, 1.2], [4, 0]], or leave it out")) }
                self = .shared
            } else { self = .keyframes(try [Keyframe](from: decoder)) }
        }
        func encode(to encoder: any Encoder) throws {
            switch self {
            case .shared: var container = encoder.singleValueContainer(); try container.encode(true)
            case .keyframes(let keys): try keys.encode(to: encoder)
            }
        }
    }

    /// Where it plays. This decides how the slide looks, so it is written out with it.
    struct Place: Codable {
        /// What the file says.
        var motion: Motion
        var canvas: [Int]
        /// In seconds of the slide: from when it is there, and for how long.
        var begins, shows: Double
        /// Which one of how many, from 0.
        var number = 0, count = 1
    }
    private(set) var place: Place?

    private enum Given: String, CodingKey { case name, duration, direction, `repeat`, delay, leave, play, each, settings }
    init(from decoder: any Decoder) throws {
        if let name = try? decoder.singleValueContainer().decode(String.self) { self.name = name; return }
        let container = try decoder.container(keyedBy: Given.self)
        name = try container.decode(String.self, forKey: .name)
        duration = try container.decodeIfPresent(Double.self, forKey: .duration)
        direction = try container.decodeIfPresent(Motion.Direction.self, forKey: .direction)
        self.repeat = try container.decodeIfPresent(Motion.Repeat.self, forKey: .repeat)
        delay = try container.decodeIfPresent(Double.self, forKey: .delay)
        leave = try container.decodeIfPresent(Bool.self, forKey: .leave)
        play = try container.decodeIfPresent(Play.self, forKey: .play)
        each = try container.decodeIfPresent(Double.self, forKey: .each)
        settings = try container.decodeIfPresent([String: Constant].self, forKey: .settings)
    }

    mutating func put(_ place: Place) {
        self.place = place
        // None of these changes how it looks.
        (self.place!.motion.about, self.place!.motion.schema) = (nil, nil)
        self.place!.motion.settings = place.motion.settings?.mapValues(\.plain)
    }

    private var round: Double { duration ?? place?.motion.duration ?? 0 }
    private var rounds: Motion.Repeat { self.repeat ?? place?.motion.repeat ?? .times(1) }
    /// Rounds it gets through in that many seconds, once it has begun.
    func rounds(in seconds: Double) -> Double { (seconds - wait) / round }
    var isEndless: Bool { if case .always = rounds { true } else { false } }
    /// Seconds from its first move to its last; one round for a motion that never stops.
    var length: Double { if case .times(let count) = rounds { round * Double(count) } else { round } }
    /// Seconds it waits for its turn: after the others when it comes, before them when it leaves.
    private var wait: Double {
        guard let place else { return 0 }
        return (delay ?? 0) + (each ?? 0) * Double(leave == true ? place.count - 1 - place.number : place.number)
    }
    /// Seconds the layer has to show for it.
    var needs: Double { wait + length }
    /// How many seconds into its motion it gets while the layer shows; nil without `play`.
    var reach: Double? {
        guard let place, case .keyframes(let keys)? = play else { return nil }
        let (start, end) = (place.begins, place.begins + place.shows)
        // Between two keys it never goes past either.
        return ([start, end].map(keys.value) + keys.filter { start < $0.at && $0.at < end }.map(\.value)).max()
    }

    /// Where it is, as a share of one round. The end of the last is 1, where everything is in its place.
    private func share(_ time: Double) -> Double {
        guard let place else { return 1 }
        let after = if case .keyframes(let keys)? = play { keys.value(at: time) } else { time - place.begins }
        let played = (leave == true ? min(length, place.shows - wait - after) : after - wait) / round
        // So that three times a third is one.
        let done = max(0, played), whole = done.rounded(), exact = abs(done - whole) < 1e-9 ? whole : done
        if case .times(let count) = rounds, exact >= Double(count) { return 1 }
        return exact - exact.rounded(.down)
    }

    /// What it does to a layer at a moment.
    struct Change { var x = 0.0, y = 0.0, rotate = 0.0, turn = 0.0, tilt = 0.0, scale = 1.0, opacity = 1.0 }

    /// - layer: without what other motions do to it.
    func change(_ layer: Layer, at time: Double) -> Change {
        guard let place else { return Change() }
        let motion = place.motion, keys = motion.keys, share = share(time), written = motion.direction, wanted = direction ?? written
        var names = ["t": share, "seconds": share * round, "duration": round, "i": Double(place.number), "n": Double(place.count), "now": time]
        if motion.hasFormulas {
            names["x"] = ((layer.x ?? 0) + layer.width / 2) / Double(place.canvas[0])
            names["y"] = layer.height.map { ((layer.y ?? 0) + $0 / 2) / Double(place.canvas[1]) }
            for (name, setting) in motion.settings ?? [:] { names[name] = settings?[name]?.value ?? setting.value }
            for step in motion.steps { names[step] = motion.let![step]!.value(names) }
        }
        var made = Change()
        (made.x, made.y) = (keys.x?.value(names) ?? 0, keys.y?.value(names) ?? 0)
        if wanted != written {
            // As written for right or up, whose mirror images left and down are.
            if written == .left { made.x = -made.x }
            if written == .down { made.y = -made.y }
            let (wasFlat, isFlat) = (written == .left || written == .right, wanted == .left || wanted == .right)
            if wasFlat != isFlat { (made.x, made.y) = isFlat ? (-made.y, made.x) : (made.y, -made.x) }
            if wanted == .left { made.x = -made.x }
            if wanted == .down { made.y = -made.y }
        }
        let side: Double = (written == .left) == (wanted == .left) ? 1 : -1
        (made.x, made.y) = (made.x * Double(place.canvas[0]), made.y * Double(place.canvas[1]))
        (made.rotate, made.turn, made.tilt) = (side * (keys.rotate?.value(names) ?? 0), side * (keys.turn?.value(names) ?? 0), keys.tilt?.value(names) ?? 0)
        (made.scale, made.opacity) = (keys.scale?.value(names) ?? 1, keys.opacity?.value(names) ?? 1)
        return made
    }
}

/// A layer's `motion`: one, or a list of them, which add up.
struct LayerMotions: Codable {
    var list: [LayerMotion]
    private var isList = true
    init(_ list: [LayerMotion]) { self.list = list }
    init(from decoder: any Decoder) throws {
        isList = (try? decoder.unkeyedContainer()) != nil
        list = isList ? try [LayerMotion](from: decoder) : [try LayerMotion(from: decoder)]
    }
    func encode(to encoder: any Encoder) throws {
        // As it was given, or a misspelt field in it wouldn't be noticed.
        if isList { try list.encode(to: encoder) } else { try list[0].encode(to: encoder) }
    }
    /// Where each is in the set, after `motion`.
    func field(_ index: Int) -> String { isList ? ".\(index)" : "" }

    /// The still layer it is at a moment of its slide.
    func move(_ layer: Layer, at time: Double) -> Layer {
        var moved = layer
        for change in list.map({ $0.change(layer, at: time) }) {
            if change.x != 0 { moved.x = (moved.x ?? 0) + change.x }
            if change.y != 0 { moved.y = (moved.y ?? 0) + change.y }
            if change.rotate != 0 { moved.rotate = (moved.rotate ?? 0) + change.rotate }
            if change.turn != 0 { moved.turn = (moved.turn ?? 0) + change.turn }
            if change.tilt != 0 { moved.tilt = (moved.tilt ?? 0) + change.tilt }
            // `check` allows a formula a hair more than it should give.
            if change.scale != 1 { moved.scale = (moved.scale ?? 1) * max(0, change.scale) }
            if change.opacity != 1 { moved.opacity = (moved.opacity ?? 1) * min(1, max(0, change.opacity)) }
        }
        return moved
    }
}

/// Motions by name, looked for like frames: the app's `screenshots/motions`, then the ones added on this Mac, then montra's own.
public struct MotionLibrary: Sendable {
    public struct Entry: Encodable, Sendable {
        public var name: String
        public var about: String?
        public var duration: Double
        public var direction: String?
        /// What a slide or a layer can change, and what it is without.
        public var settings: [String: Double]?
        /// What the file says about those.
        public var settingsAbout: [String: String]?
        public var file: String
    }
    /// The added ones.
    public var root: URL
    /// montra's own; nil while it has none.
    public var bundled: URL?
    /// The app's.
    public var project: URL?
    public init(root: URL, bundled: URL? = nil) { (self.root, self.bundled) = (root, bundled) }
    private var folders: [URL] { [project, root, bundled].compactMap { $0 } }

    public func with(_ project: Project) -> MotionLibrary {
        var library = self
        library.project = project.screenshots.appending(path: "motions")
        return library
    }

    public static func standard() -> MotionLibrary {
        let added = ProcessInfo.processInfo.environment["MONTRA_MOTIONS"].map { URL(filePath: $0, directoryHint: .isDirectory) }
        return MotionLibrary(root: added ?? URL.applicationSupportDirectory.appending(path: "montra/motions"),
                             bundled: Tool.executable.flatMap { FrameLibrary.bundled(with: $0, "motions") })
    }

    private static func names(in folder: URL) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).filter { $0.hasSuffix(".json") && !$0.hasPrefix(".") }.map { String($0.dropLast(5)) }
    }

    public func names() -> [String] { Set(folders.flatMap(Self.names)).sorted() }

    /// By its exact name, also on a disk that takes capitals for small letters: the next Mac's may not.
    private func find(_ name: String) -> URL? {
        folders.first { Self.names(in: $0).contains(name) }?.appending(path: name + ".json")
    }

    private static func entry(_ name: String, _ motion: Motion, _ file: URL) -> Entry {
        Entry(name: name, about: motion.about, duration: motion.duration, direction: motion.direction?.rawValue, settings: motion.settings?.mapValues(\.value),
              settingsAbout: motion.settings.map { $0.compactMapValues(\.about) }.flatMap { $0.isEmpty ? nil : $0 }, file: file.path)
    }

    public func list() throws -> [Entry] {
        try names().compactMap { name in try find(name).map { Self.entry(name, try Motion.read(Data(contentsOf: $0), file: $0.path), $0) } }
    }

    func load(_ name: String, at place: (file: String, field: String)) throws -> Motion {
        guard let file = find(name) else {
            let places = folders.map { $0 == project ? "screenshots/motions" : ($0.path as NSString).abbreviatingWithTildeInPath }, names = names()
            throw MontraError(.missing, "no motion \"\(name)\" in \(places.joined(separator: " or "))", file: place.file, field: place.field,
                              fix: (names.isEmpty ? "" : "Use one of: \(names.joined(separator: ", ")). Or put") + (names.isEmpty ? "Put" : "") + " \(name).json in one of those; `montra schema motion` describes it.")
        }
        return try Motion.read(try Data(contentsOf: file), file: file.path)
    }

    /// Copies motions in: files, or every one in a folder. They keep their names, which sets go by. A file that isn't
    /// a motion is an error when it is named, and skipped in a folder.
    public func add(_ paths: [URL]) throws -> (added: [Entry], skipped: [String]) {
        var found: [(entry: Entry, data: Data)] = [], skipped: [String] = []
        for path in paths {
            var isFolder: ObjCBool = false
            guard FileManager.default.fileExists(atPath: path.path, isDirectory: &isFolder) else {
                throw MontraError(.missing, "no such file", file: path.path, fix: "Give a motion's .json, or a folder of them.")
            }
            let files = isFolder.boolValue
                ? (FileManager.default.enumerator(at: path, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)?.allObjects as? [URL] ?? [])
                    .filter { $0.pathExtension == "json" }.sorted { $0.path < $1.path }
                : [path]
            for file in files {
                let name = file.deletingPathExtension().lastPathComponent
                do {
                    guard file.pathExtension == "json" else { throw MontraError(.badConfig, "not a .json file", file: file.path, fix: "Give a motion's .json, or a folder of them.") }
                    let data = try Data(contentsOf: file)
                    found.append((Self.entry(name, try Motion.read(data, file: file.path), root.appending(path: name + ".json")), data))
                } catch let error as MontraError where isFolder.boolValue {
                    skipped.append("\(file.lastPathComponent): \([error.field, error.message].compactMap { $0 }.joined(separator: ": "))")
                }
            }
        }
        if !found.isEmpty { try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true) }
        for (entry, data) in found { try data.write(to: URL(filePath: entry.file), options: .atomic) }
        return (found.map(\.entry), skipped)
    }
}

extension Compose {
    /// The set with the motions its layers name. Apart from reading the set, so that `check` finds every one that is wrong.
    /// - report: gets each error, and the layer stays still. Without it, the first is thrown.
    func moved(_ set: SlideSet, _ name: String, report: ((any Error) -> Void)? = nil) throws -> SlideSet {
        guard set.isVideo else { return set }
        let file = "screenshots/sets/\(name).json"
        let rate = Double(set.framesPerSecond)
        func bad(_ message: String, _ field: String, _ fix: String) -> MontraError { MontraError(.badConfig, message, file: file, field: field, fix: fix) }
        /// Of the slide that is looked at: what all its motions share, the settings those have, and whether one couldn't be read.
        var shared: [String: Constant] = [:], known: Set<String> = [], isUnsure = false
        /// Its timeline, and whether a motion follows it.
        var timeline: [Keyframe]?, isFollowed = false
        /// A motion of a layer that shows from `start` to `end`.
        func find(_ given: LayerMotion, for layer: Layer, _ field: String, _ start: Double, _ end: Double, _ number: Int = 0, of count: Int = 1, inLine: Bool) throws -> LayerMotion {
            var motion = given
            let found: Motion
            do { found = try motions.load(motion.name, at: (file, field)) } catch { isUnsure = true; throw error }
            let own = found.settings ?? [:]
            known.formUnion(own.keys)
            if motion.direction != nil, found.direction == nil { throw bad("\"\(motion.name)\" has no direction to change", "\(field).direction", "Remove it, or say in the motion which \"direction\" it is written for.") }
            if let unknown = motion.settings?.keys.sorted().first(where: { own[$0] == nil }) {
                throw bad("\"\(motion.name)\" has no setting \"\(unknown)\"", "\(field).settings.\(unknown)", own.isEmpty ? "Remove it: this motion has none." : "Use one of: \(own.keys.sorted().joined(separator: ", ")).")
            }
            let slides = shared.filter { own[$0.key] != nil }
            if !slides.isEmpty { motion.settings = slides.merging(motion.settings ?? [:]) { $1 } }
            if inLine, found.uses("x") || found.uses("y") { throw bad("\"\(motion.name)\" goes by the layer's centre, and in a row or a stack that depends on the others", field, "Give the motion to the group with the \"row\" or \"stack\", or place the layers with \"x\" and \"y\" instead.") }
            if found.uses("y"), layer.height == nil { throw bad("\"\(motion.name)\" goes by the layer's centre, and montra doesn't know its height yet", field, "Put the layer in a group with a \"height\", and give the motion to that.") }
            motion.put(.init(motion: found, canvas: set.canvas, begins: start, shows: end - start, number: number, count: count))
            if motion.leave == true, motion.isEndless { throw bad("a motion that never stops can't leave", "\(field).leave", "Give \"repeat\" a number, or remove \"leave\".") }
            if case .shared? = motion.play {
                guard let timeline else { throw bad("the slide has no \"play\" to follow", "\(field).play", "Add it to the slide, such as \"play\": [[3, 1.2], [4, 0]], or write the keyframes here.") }
                motion.play = .keyframes(timeline)
            }
            if motion.play != nil, motion.isEndless { throw bad("a motion that never stops can't go back", "\(field).play", "Give \"repeat\" a number, or remove \"play\".") }
            if let reach = motion.reach {
                guard motion.needs <= reach + 1e-6 else {
                    func exact(_ seconds: Double) -> String { String(format: "%g s", seconds) }
                    throw bad("\"\(motion.name)\" takes \(exact(motion.needs)) with its delay, and \"play\" only gets to \(exact(reach)) while the layer shows", "\(field).play", "Let \"play\" get to \(exact(motion.needs)), or give the motion a shorter \"duration\" or \"delay\".")
                }
            } else if motion.needs > end - start + 1e-6 {
                throw bad("\"\(motion.name)\" takes \(SlideBuilder.seconds(motion.needs)), and the layer shows for \(SlideBuilder.seconds(max(0, end - start)))", field, "Give the motion a shorter \"duration\" or fewer repeats, or the layer more time.")
            }
            guard found.hasFormulas else { return motion }
            for time in frames(start, end) {
                guard let still = layer.at(time) else { continue }
                let made = motion.change(still, at: time)
                for (name, value, limits, says) in [("x", made.x, nil, ""), ("y", made.y, nil, ""), ("rotate", made.rotate, nil, ""), ("turn", made.turn, nil, ""), ("tilt", made.tilt, nil, ""),
                                                    ("scale", made.scale, 0...Double.infinity, "zero or more"), ("opacity", made.opacity, 0...1, "from 0 to 1")] as [(String, Double, ClosedRange<Double>?, String)] {
                    func wrong(_ message: String) -> MontraError { bad("at \(String(format: "%.2f", time)) s, \(name) of \"\(motion.name)\" \(message)", field, "Correct the formula in \(motion.name).json, or the settings given here.") }
                    guard value.isFinite else { throw wrong("isn't a number") }
                    if let limits, value < limits.lowerBound - 1e-6 || value > limits.upperBound + 1e-6 { throw wrong("is \(String(format: "%g", value)), and has to be \(says)") }
                }
            }
            return motion
        }
        func frames(_ start: Double, _ end: Double) -> [Double] { (0..<max(0, Int(((end - start) * rate).rounded(.up)))).map { start + Double($0) / rate } }

        /// - start, end: when what is around the layers shows.
        /// - received: the motions that the group gives each of them, and where it says so.
        /// - inLine: the group places them, in a `row` or a `stack`.
        func look(_ layers: [Layer], _ path: String, _ start: Double, _ end: Double, _ received: [(motion: LayerMotion, field: String)] = [], inLine: Bool = false) throws -> [Layer] {
            try layers.enumerated().map { index, layer in
                var layer = layer, passed: [(LayerMotion, String)] = [], found: [LayerMotion] = []
                let path = "\(path).\(index)", start = max(start, layer.start ?? 0), end = min(end, layer.end ?? end), given = layer.motion
                layer.motion = nil
                func trying(_ work: () throws -> Void) throws { do { try work() } catch { if let report { report(error) } else { throw error } } }
                for (motion, field) in received { try trying { found.append(try find(motion, for: layer, field, start, end, index, of: layers.count, inLine: inLine)) } }
                for (number, motion) in (given?.list ?? []).enumerated() {
                    let field = "\(path).motion\(given!.field(number))"
                    if case .shared? = motion.play { isFollowed = true }
                    try trying {
                        if motion.each != nil {
                            guard layer.type == .group else { throw bad("only for a group", "\(field).each", "Remove it, or put the layers in a group.") }
                            passed.append((motion, field))
                        } else { found.append(try find(motion, for: layer, field, start, end, inLine: inLine)) }
                    }
                }
                if !found.isEmpty {
                    layer.motion = LayerMotions(found)
                    try trying {
                        guard layer.type == .model, found.contains(where: { $0.place!.motion.keys.tilt != nil }) else { return }
                        let steepest = frames(start, end).compactMap { layer.at($0)?.tilt }.max { abs($0) < abs($1) } ?? 0
                        guard abs(steepest) <= 80 else { throw bad("together with the layer's own, it tilts the device by \(Int(steepest.rounded()))°, and 80 is the most", "\(path).motion", "Change the layer's \"tilt\", or use another motion.") }
                    }
                }
                layer.layers = try layer.layers.map { try look($0, "\(path).layers", start, end, passed, inLine: layer.row != nil || layer.stack != nil) }
                return layer
            }
        }
        var set = set
        for index in set.slides.indices {
            (shared, known, isUnsure) = (set.slides[index].settings ?? [:], [], false)
            (timeline, isFollowed) = (set.slides[index].play, false)
            set.slides[index].layers = try look(set.slides[index].layers, "slides.\(index).layers", 0, set.slides[index].duration ?? 0)
            // The layers have both now, and only what they do with them decides how the slide looks.
            (set.slides[index].settings, set.slides[index].play) = (nil, nil)
            var unused = shared.keys.sorted().filter { !known.contains($0) && !isUnsure }.map { name in
                bad("no motion on this slide has a setting \"\(name)\"", "slides.\(index).settings.\(name)", known.isEmpty ? "Remove it: none of them has any." : "Use one of: \(known.sorted().joined(separator: ", ")). Or remove it.")
            }
            if timeline != nil, !isFollowed { unused.append(bad("no motion follows it", "slides.\(index).play", "Give the motions that should \"play\": true, or remove it.")) }
            for error in unused { if let report { report(error) } else { throw error } }
        }
        return set
    }
}
