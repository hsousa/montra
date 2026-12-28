import Foundation
import MontraCore

/// `<name>.json`: how a layer comes to its place, in a way that fits any layer and canvas. Keep `schema/motion.schema.json` in step.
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
    /// Times are shares of the duration. Every value is on top of the layer's own, and the last leaves that as it is.
    struct Keys: Codable {
        /// Shares of the canvas, to the right and down.
        var x, y: [Keyframe]?
        /// Degrees.
        var rotate, turn, tilt: [Keyframe]?
        /// Times the layer's own.
        var scale, opacity: [Keyframe]?
    }
    var schema: String?
    var about: String?
    /// Seconds.
    var duration: Double
    /// The way it goes as it is written. Without one, a layer can't ask for another.
    var direction: Direction?
    var `repeat`: Repeat?
    var keys: Keys

    enum CodingKeys: String, CodingKey { case schema = "$schema", about, duration, direction, `repeat`, keys }

    static func read(_ data: Data, file: String) throws -> Motion {
        let motion = try Strict.decode(Motion.self, from: data, file: file)
        func bad(_ message: String, _ field: String, _ fix: String) -> MontraError { MontraError(.badConfig, message, file: file, field: field, fix: fix) }
        guard motion.duration > 0 else { throw bad("must be more than zero", "duration", "Give its seconds.") }
        let keys = motion.keys, all = [("x", keys.x, 0.0), ("y", keys.y, 0), ("rotate", keys.rotate, 0), ("turn", keys.turn, 0), ("tilt", keys.tilt, 0), ("scale", keys.scale, 1), ("opacity", keys.opacity, 1)]
        guard all.contains(where: { $0.1 != nil }) else { throw bad("nothing moves", "keys", "Add keyframes for x, y, rotate, scale, opacity, turn or tilt.") }
        for (name, keys, rest) in all {
            guard let keys else { continue }
            guard let last = keys.last, keys[0].at >= 0, last.at <= 1, zip(keys, keys.dropFirst()).allSatisfy({ $0.at < $1.at }) else {
                throw bad("a motion's keyframes need times from 0 to 1, each later than the one before", "keys.\(name)", "Write shares of the duration, such as [[0, 0.8], [1, 0, \"easeOut\"]].")
            }
            guard last.value == rest else { throw bad("it doesn't end where the layer is placed", "keys.\(name)", "End with \(Int(rest)), which leaves the layer's own \(name) as it is.") }
            if name == "scale", keys.contains(where: { $0.value < 0 }) { throw bad("must be zero or more", "keys.scale", "Correct it.") }
            if name == "opacity", keys.contains(where: { !(0...1).contains($0.value) }) { throw bad("not between 0 and 1", "keys.opacity", "Correct it.") }
        }
        return motion
    }
}

/// A layer's `motion`: `"swoop"`, or `{ "name": "swoop", "duration": 0.8 }` to change its settings.
struct LayerMotion: Codable {
    var name: String
    var duration: Double?
    var direction: Motion.Direction?
    var `repeat`: Motion.Repeat?
    /// What its file says, once found, and the canvas. They decide how the slide looks, so they are written out with it.
    private(set) var found: Motion?
    private(set) var canvas: [Int]?

    private enum Given: String, CodingKey { case name, duration, direction, `repeat` }
    init(from decoder: any Decoder) throws {
        if let name = try? decoder.singleValueContainer().decode(String.self) { self.name = name; return }
        let container = try decoder.container(keyedBy: Given.self)
        name = try container.decode(String.self, forKey: .name)
        duration = try container.decodeIfPresent(Double.self, forKey: .duration)
        direction = try container.decodeIfPresent(Motion.Direction.self, forKey: .direction)
        self.repeat = try container.decodeIfPresent(Motion.Repeat.self, forKey: .repeat)
    }

    mutating func find(_ motion: Motion, canvas: [Int]) {
        (found, self.canvas) = (motion, canvas)
        // Neither changes how it looks.
        (found!.about, found!.schema) = (nil, nil)
    }

    /// Seconds until the layer is in its place for good; one round for a motion that never stops.
    var length: Double {
        let once = duration ?? found?.duration ?? 0
        if case .times(let count)? = self.repeat ?? found?.repeat { return once * Double(count) }
        return once
    }

    /// Where it is, as a share of one round. The end of the last is 1, where everything is in its place.
    private func share(_ seconds: Double) -> Double {
        let rounds = max(0, seconds) / (duration ?? found!.duration)
        switch self.repeat ?? found!.repeat ?? .times(1) {
        case .times(let count): return rounds >= Double(count) ? 1 : rounds - rounds.rounded(.down)
        case .always: return rounds - rounds.rounded(.down)
        }
    }

    /// The still layer it is some seconds after it began to show.
    func move(_ layer: Layer, after seconds: Double) -> Layer {
        guard let found, let canvas else { return layer }
        let keys = found.keys, share = share(seconds), written = found.direction, wanted = direction ?? written
        var layer = layer
        var (x, y) = (keys.x?.value(at: share) ?? 0, keys.y?.value(at: share) ?? 0)
        if wanted != written {
            // As written for right or up, whose mirror images left and down are.
            if written == .left { x = -x }
            if written == .down { y = -y }
            let (wasFlat, isFlat) = (written == .left || written == .right, wanted == .left || wanted == .right)
            if wasFlat != isFlat { (x, y) = isFlat ? (-y, x) : (y, -x) }
            if wanted == .left { x = -x }
            if wanted == .down { y = -y }
        }
        let side: Double = (written == .left) == (wanted == .left) ? 1 : -1
        if keys.x != nil || keys.y != nil {
            layer.x = (layer.x ?? 0) + x * Double(canvas[0])
            layer.y = (layer.y ?? 0) + y * Double(canvas[1])
        }
        if let keys = keys.rotate { layer.rotate = (layer.rotate ?? 0) + side * keys.value(at: share) }
        if let keys = keys.turn { layer.turn = (layer.turn ?? 0) + side * keys.value(at: share) }
        if let keys = keys.tilt { layer.tilt = (layer.tilt ?? 0) + keys.value(at: share) }
        if let keys = keys.scale { layer.scale = (layer.scale ?? 1) * keys.value(at: share) }
        if let keys = keys.opacity { layer.opacity = (layer.opacity ?? 1) * keys.value(at: share) }
        return layer
    }
}

/// Motions by name, looked for like frames: the app's `screenshots/motions`, then the ones added on this Mac, then montra's own.
public struct MotionLibrary: Sendable {
    public struct Entry: Encodable, Sendable {
        public var name: String
        public var about: String?
        public var duration: Double
        public var direction: String?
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
                             bundled: Bundle.main.executableURL.flatMap { FrameLibrary.bundled(with: $0, "motions") })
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
        Entry(name: name, about: motion.about, duration: motion.duration, direction: motion.direction?.rawValue, file: file.path)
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
        func find(_ layer: Layer, _ path: String, _ duration: Double) throws -> LayerMotion? {
            guard var motion = layer.motion else { return nil }
            func bad(_ message: String, _ field: String, _ fix: String) -> MontraError { MontraError(.badConfig, message, file: file, field: "\(path).motion\(field)", fix: fix) }
            let found = try motions.load(motion.name, at: (file, "\(path).motion"))
            if motion.direction != nil, found.direction == nil { throw bad("\"\(motion.name)\" has no direction to change", ".direction", "Remove it, or say in the motion which \"direction\" it is written for.") }
            motion.find(found, canvas: set.canvas)
            let shows = (layer.end ?? duration) - (layer.start ?? 0)
            guard motion.length <= shows + 1e-6 else {
                throw bad("\"\(motion.name)\" takes \(SlideBuilder.seconds(motion.length)), and the layer shows for \(SlideBuilder.seconds(shows))", "", "Give the motion a shorter \"duration\" or fewer repeats, or let the layer show longer.")
            }
            if layer.type == .model, found.keys.tilt != nil {
                var tilted = layer
                tilted.motion = motion
                let rate = Double(set.framesPerSecond), start = layer.start ?? 0
                let steepest = (0..<Int((shows * rate).rounded(.up))).compactMap { tilted.at(start + Double($0) / rate)?.tilt }.max { abs($0) < abs($1) } ?? 0
                guard abs(steepest) <= 80 else { throw bad("together with the layer's own, it tilts the device by \(Int(steepest.rounded()))°, and 80 is the most", "", "Change the layer's \"tilt\", or use another motion.") }
            }
            return motion
        }
        func look(_ layers: [Layer], _ path: String, _ duration: Double) throws -> [Layer] {
            try layers.enumerated().map { index, layer in
                var layer = layer
                do { layer.motion = try find(layer, "\(path).\(index)", duration) } catch {
                    guard let report else { throw error }
                    report(error)
                    layer.motion = nil
                }
                layer.layers = try layer.layers.map { try look($0, "\(path).\(index).layers", duration) }
                return layer
            }
        }
        var set = set
        for index in set.slides.indices { set.slides[index].layers = try look(set.slides[index].layers, "slides.\(index).layers", set.slides[index].duration ?? 0) }
        return set
    }
}
