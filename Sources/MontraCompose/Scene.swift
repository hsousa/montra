import CoreGraphics
import Foundation
import MontraCore

/// `screenshots/sets/<set>.json`: the slides for one store slot. Keep `schema/set.schema.json` in step.
struct SlideSet: Codable {
    var schema: String?
    /// Another set this one is the same as, except for what it says itself. Copy it lacks comes from that set too.
    var extends: String?
    /// Pixels: the store's exact size.
    var canvas: [Int]
    /// Which device's captures the slides use, unless a layer names another.
    var device: String
    var appearance: Config.Appearance?
    var store: Layout.Destination?
    /// The app locales it is made in. All of them when absent.
    var locales: [String]?
    var rules: Rules?
    /// Of a video: frames a second, 30 when absent.
    var rate: Int?
    var music: Music?
    var slides: [Slide]
    /// The capture layers whose crop is for this locale alone, by path.
    var localCrops: Set<String> = []

    struct Slide: Codable {
        var id: String
        /// Seconds. A set whose slides have it is a video.
        var duration: Double?
        /// Seconds this slide takes to appear over the one before, which goes on meanwhile. A cut when absent.
        var fade: Double?
        /// The moments to draw as images, in seconds. Three when absent.
        var stills: [Double]?
        /// For every motion on it that has a setting of that name, unless the layer says otherwise.
        var settings: [String: Constant]?
        /// A timeline for the motions that ask for it: how many seconds into them the layers are, at seconds of the slide.
        var play: [Keyframe]?
        var background: Fill
        var layers: [Layer]
    }
    /// Of a video. It starts with the video and ends when either does.
    struct Music: Codable {
        /// A file in `screenshots/`.
        var src: String
        var volume: Double?
        /// Seconds into the file.
        var from: Double?
        var fadeIn: Double?
        /// 1 second when absent.
        var fadeOut: Double?
    }

    enum CodingKeys: String, CodingKey { case schema = "$schema", extends, canvas, device, appearance, store, locales, rules, rate, music, slides }
}

/// One thing on a slide. Positions and sizes are in pixels of the parent, from its top left corner.
struct Layer: Codable {
    enum Kind: String, Codable { case text, capture, device, model, image, symbol, shape, group }
    enum Align: String, Codable { case left, center, right }
    enum Design: String, Codable { case standard, serif, rounded, monospaced }
    enum Anchor: String, Codable { case top, middle, bottom }
    enum Weight: String, Codable { case regular, medium, semibold, bold, heavy, black }
    /// The look of the parts of a text between `**` marks. What it leaves out stays as in the rest of the text.
    struct Strong: Codable { var weight: Weight?; var color: Paint?; var design: Design? }
    struct Stroke: Codable {
        /// Which side of the layer's edge it is on. `center` has half on each.
        enum Position: String, Codable { case outside, center, inside }
        var width: Double; var color: Paint
        /// Outside when absent.
        var position: Position?
    }
    struct Shadow: Codable { var x: Double?; var y: Double?; var blur: Double?; var color: Paint }

    var type: Kind
    @Moving var x: Double? = nil
    @Moving var y: Double? = nil
    @Moving var width: Double
    /// A capture, image or text finds its own.
    @Moving var height: Double? = nil
    /// Degrees, clockwise, around the centre.
    @Moving var rotate: Double? = nil
    /// Times its size, around the centre.
    @Moving var scale: Double? = nil
    @Moving var opacity: Double? = nil
    @Moving var radius: Double? = nil
    /// The shape of the corners `radius` rounds. `circular` when absent.
    var corners: Config.Corners?
    /// Drawn along the layer's edge.
    var stroke: Stroke?
    var shadow: Shadow?
    var fill: Fill?
    /// It must be entirely on the slide.
    var whole: Bool?
    /// The set's `rules` don't apply to it.
    var exempt: Bool?

    // in a video, in seconds of its slide
    /// When it shows. All the time when absent.
    var start: Double?
    var end: Double?
    /// How long it takes to appear at `start`, and to go at `end`.
    var fade: Double?
    /// How it comes to its place, moves around it or leaves: a name from `montra motions list`, alone or with settings.
    var motion: LayerMotions?

    // text
    /// The key in `strings/<locale>.json`, under the set and slide.
    var copy: String?
    var size: Double?
    var color: Paint?
    var weight: Weight?
    var design: Design?
    var align: Align?
    /// Which part of the text `y` places. From the bottom, it grows upwards. The same for a `row` or a `stack` without a
    /// height; in the height of a `stack` that has one, where its layers go.
    var anchor: Anchor?
    var strong: Strong?
    /// Times the size.
    var lineHeight: Double?
    var tracking: Double?
    var maxLines: Int?
    /// How far the type may shrink to fit, as a share of `size`.
    var minScale: Double?
    /// How far it may shrink only to save a line, as a share of `size`; 1 is not at all. Without it, a warning says when that would help.
    var tighten: Double?
    var uppercase: Bool?
    /// This text is meant to sit on top of the picture under it.
    var overlap: Bool?

    // capture; device: a whole capture in a frame, whose width is the frame's; model: one on a 3D device, whose width is
    // the device's as it is seen, without its shadow
    var screen: String?
    var device: String?
    /// A name from `montra frames list`, or `simple`. The device's own when absent.
    var frame: String?
    var appearance: Config.Appearance?
    /// `[x, y, width, height]` in the capture's own pixels. The whole capture when absent.
    var crop: [Double]?
    /// Instead of `crop`: an element the screen's UI test named, wherever it is in this language.
    var part: String?

    // of a recording
    /// Seconds into it, where it starts when the layer does.
    var from: Double?
    /// 0 to 1. Silent when absent.
    @Moving var volume: Double? = nil
    /// A dot where the app is tapped.
    var taps: Bool?

    /// A name from `montra models list`. `fill` gives it any colour.
    var model: String?
    /// One of the model's. Its usual one when absent.
    var finish: String?
    /// Degrees the camera goes around the device, to the viewer's right.
    @Moving var turn: Double? = nil
    /// Degrees the camera is above it.
    @Moving var tilt: Double? = nil
    /// How strong the soft shadow on the ground is, from 0 to 1; 0.9 when absent. The camera has to be above the device.
    @Moving var ground: Double? = nil

    // image: a file in `screenshots/`; `{locale}` in it becomes the locale's id
    var src: String?

    /// An SF Symbol, in `color` and `weight`. Its height follows from the width.
    var symbol: String?

    // group
    var layers: [Layer]?
    /// Whether what is inside is cut to its size. When absent it is, except in a `stack` or a group without a height.
    var clip: Bool?
    /// Its layers side by side, this many pixels apart and in the middle of its height; `align` says where in its width.
    var row: Double?
    /// Its layers one below the other, this many pixels apart, each from where the one above ends; `align` says where in its width.
    var stack: Double?
    /// In a `stack`: the pixels between this layer and the one above, instead of the stack's.
    var gap: Double?
}

extension Layer {
    /// Its numbers that can change, by name.
    var moving: [(name: String, keys: [Keyframe]?, values: [Double])] {
        [("x", $x, _x.values), ("y", $y, _y.values), ("width", $width, _width.values), ("height", $height, _height.values), ("rotate", $rotate, _rotate.values), ("scale", $scale, _scale.values),
         ("opacity", $opacity, _opacity.values), ("radius", $radius, _radius.values), ("turn", $turn, _turn.values), ("tilt", $tilt, _tilt.values), ("ground", $ground, _ground.values), ("volume", $volume, _volume.values)]
    }

    /// Every value one of those is given.
    func values(_ name: String) -> [Double] { moving.first { $0.name == name }?.values ?? [] }

    /// How much of it shows at a moment of its slide, going by `start`, `end` and `fade`; nil when it isn't there.
    func presence(at time: Double) -> Double? {
        let slack = 1e-6
        guard time >= (start ?? 0) - slack, time < (end ?? .infinity) - slack else { return nil }
        guard let fade, fade > 0 else { return 1 }
        return max(0, min(1, start.map { (time - $0) / fade } ?? 1, end.map { ($0 - time) / fade } ?? 1))
    }

    /// The still layer it is at a moment of its slide; nil when it isn't there. The layers inside stay as they are.
    func at(_ time: Double) -> Layer? {
        guard let presence = presence(at: time) else { return nil }
        var layer = settled(at: time)
        if let motion { layer = motion.move(layer, at: time) }
        layer.motion = nil
        if presence < 1 { layer.opacity = (layer.opacity ?? 1) * presence }
        (layer.start, layer.end, layer.fade, layer.from, layer.taps) = (nil, nil, nil, nil, nil)
        layer._volume = Moving(wrappedValue: nil)
        return layer
    }

    /// With the numbers its keyframes give at a moment, also when it isn't there. Without what its motions do.
    func settled(at time: Double?) -> Layer {
        guard let time else { return self }
        var layer = self
        layer._x.settle(at: time); layer._y.settle(at: time); layer._width.settle(at: time); layer._height.settle(at: time)
        layer._rotate.settle(at: time); layer._scale.settle(at: time); layer._opacity.settle(at: time); layer._radius.settle(at: time)
        layer._turn.settle(at: time); layer._tilt.settle(at: time); layer._ground.settle(at: time)
        return layer
    }

    /// Whether its recording has a volume above zero.
    var isHeard: Bool { _volume.values.contains { $0 > 0 } }

    /// How loud its recording is at a moment, as a share.
    func loudness(at time: Double) -> Double {
        var volume = _volume
        volume.settle(at: time)
        return (volume.wrappedValue ?? 0) * (presence(at: time) ?? 0)
    }
}

extension SlideSet {
    static let usualRate = 30
    var isVideo: Bool { slides.contains { $0.duration != nil } }
    var framesPerSecond: Int { rate ?? Self.usualRate }
    var isPreview: Bool { isVideo && store?.deviceType != nil }
    /// A header or search video, which people see without sound and without a way to turn it on.
    var isMuted: Bool { isVideo && store?.placement != nil }
    /// Sound where nobody hears it, and the devices drawn in an app preview, where Apple wants only what is in the app. Those
    /// aren't refused: no rule against them was found.
    var videoWarnings: [String] {
        func isHeard(_ layers: [Layer]) -> Bool { layers.contains { $0.isHeard || isHeard($0.layers ?? []) } }
        if isMuted, music != nil || slides.contains(where: { isHeard($0.layers) }) {
            return ["header and search videos play muted, so the video is written without its sound. Remove \"music\" and \"volume\""]
        }
        guard isPreview else { return [] }
        func devices(_ layers: [Layer], _ path: String) -> [String] {
            layers.enumerated().flatMap { index, layer in
                (layer.type == .device || layer.type == .model ? ["\(path).\(index)"] : []) + devices(layer.layers ?? [], "\(path).\(index).layers")
            }
        }
        return slides.enumerated().flatMap { devices($1.layers, "slides.\($0).layers") }
            .map { "\($0) draws a device around the app. Apple asks for only content within the app in a preview, so review may refuse it; a \"capture\" layer shows the screen alone" }
    }
    /// When each slide starts in the video, and how long that is. A fade overlaps two slides.
    var timing: (starts: [Double], duration: Double) {
        var starts: [Double] = [], end = 0.0
        for slide in slides {
            starts.append(end - (slide.fade ?? 0))
            end += (slide.duration ?? 0) - (slide.fade ?? 0)
        }
        return (starts, end)
    }
}

extension SlideSet.Slide {
    /// What to draw before the whole video is: near the start, the middle and the end, unless the slide says.
    func moments(rate: Int) -> [Double] {
        guard let duration else { return [] }
        let last = duration - 1 / Double(rate)
        return (stills ?? [0.15, 0.5, 0.85].map { ($0 * duration * 100).rounded() / 100 }).map { max(0, min($0, last)) }
    }
}

/// `#RRGGBB` or `#RRGGBBAA`.
struct Paint: Codable {
    var red, green, blue, alpha: Double
    var cgColor: CGColor { CGColor(srgbRed: red, green: green, blue: blue, alpha: alpha) }

    init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        let text = try container.decode(String.self)
        guard text.wholeMatch(of: /#([0-9A-Fa-f]{6}|[0-9A-Fa-f]{8})/) != nil, let value = UInt32(text.dropFirst(), radix: 16) else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "\"\(text)\" is not a colour like #RRGGBB or #RRGGBBAA")
        }
        let bits = text.count == 9 ? value : value << 8 | 0xFF
        func part(_ shift: UInt32) -> Double { Double(bits >> shift & 0xFF) / 255 }
        (red, green, blue, alpha) = (part(24), part(16), part(8), part(0))
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode("#" + [red, green, blue, alpha].map { String(format: "%02X", Int(($0 * 255).rounded())) }.joined())
    }
}

/// A colour, or a gradient of them.
enum Fill: Codable {
    case color(Paint), gradient(Gradient)

    init(from decoder: any Decoder) throws {
        let isText = (try? decoder.singleValueContainer().decode(String.self)) != nil
        self = isText ? .color(try Paint(from: decoder)) : .gradient(try Gradient(from: decoder))
    }
    func encode(to encoder: any Encoder) throws {
        switch self {
        case .color(let paint): try paint.encode(to: encoder)
        case .gradient(let gradient): try gradient.encode(to: encoder)
        }
    }
}

struct Gradient: Codable {
    enum Kind: String, Codable { case linear, radial }
    /// `at` runs from 0 to 1.
    struct Stop: Codable { var at: Double; var color: Paint }
    var gradient: Kind
    var stops: [Stop]
    /// Linear: degrees clockwise from straight down.
    var angle: Double?
    /// Radial: shares of the layer's width and height, and may be outside it. Its middle when absent.
    var center: [Double]?
    /// Radial: how far it reaches across and down, in pixels. To the corners when absent.
    var radii: [Double]?
}

extension SlideSet {
    /// Reads a set as one locale sees it. Styles and the locale's own changes are merged into each layer first, so
    /// nothing after this knows about either.
    static func load(_ file: URL, locale: String, locales: [String], unknown: ((MontraError) -> Void)? = nil) throws -> SlideSet {
        let name = "screenshots/sets/\(file.lastPathComponent)"
        func bad(_ message: String, _ field: String?, _ fix: String) -> MontraError {
            MontraError(.badConfig, message, file: name, field: field, fix: fix)
        }
        guard let data = try? Data(contentsOf: file) else {
            throw MontraError(.missing, "no such set", file: name, fix: "Create it, or correct --sets.")
        }
        var root: [String: Any]
        func read(_ data: Data) throws -> [String: Any] {
            guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                throw bad("not a JSON object", nil, "Start from the schema, schema/set.schema.json.")
            }
            return object
        }
        do {
            root = try read(data)
            if let base = root["extends"] as? String {
                guard let data = try? Data(contentsOf: file.deletingLastPathComponent().appending(path: "\(base).json")) else {
                    throw bad("no set \"\(base)\"", "extends", "Name another set in screenshots/sets.")
                }
                var under = try read(data)
                guard under["extends"] == nil else { throw bad("\"\(base)\" extends another set itself", "extends", "Extend that one.") }
                // Two sets can't fill one place in the store.
                under["store"] = nil
                root = merge(under, root)
            }
        } catch let error as NSError where !(error is MontraError) {
            throw bad(error.userInfo[NSDebugDescriptionErrorKey] as? String ?? "not valid JSON", nil, "Correct the JSON.")
        }
        let styles = root.removeValue(forKey: "styles") as? [String: [String: Any]] ?? [:]

        var localCrops: Set<String> = []
        /// - stack: the group around them, when it has a `stack`.
        func resolve(_ layers: Any?, _ path: String, in stack: [String: Any]? = nil) throws -> Any? {
            guard let layers = layers as? [[String: Any]] else { return layers }
            return try layers.enumerated().map { index, layer in
                let path = "\(path).\(index)"
                var merged = layer
                if let style = merged.removeValue(forKey: "style") {
                    guard let name = style as? String, let base = styles[name] else {
                        throw bad("no style \"\(style)\"", "\(path).style", "Add it to \"styles\", or use one of: \(styles.keys.sorted().joined(separator: ", ")).")
                    }
                    merged = merge(base, merged)
                }
                if let changes = merged.removeValue(forKey: "locales") {
                    guard let changes = changes as? [String: [String: Any]] else {
                        throw bad("wrong type", "\(path).locales", "Write { \"<locale>\": { fields to change } }.")
                    }
                    if let unknown = changes.keys.sorted().first(where: { !locales.contains($0) }) {
                        throw bad("no locale \"\(unknown)\"", "\(path).locales", "Use one of: \(locales.joined(separator: ", ")).")
                    }
                    if let change = changes[locale] {
                        merged = merge(merged, change)
                        if change["crop"] != nil { localCrops.insert(path) }
                    }
                }
                if let stack {
                    if merged["width"] == nil { merged["width"] = stack["width"] }
                    if merged["align"] == nil, merged["type"] as? String == Layer.Kind.text.rawValue { merged["align"] = stack["align"] }
                }
                if let inner = try resolve(merged["layers"], path + ".layers", in: merged["stack"] == nil ? nil : merged) { merged["layers"] = inner }
                return merged
            }
        }
        if let slides = root["slides"] as? [[String: Any]] {
            root["slides"] = try slides.enumerated().map { index, slide in
                var slide = slide
                if let layers = try resolve(slide["layers"], "slides.\(index).layers") { slide["layers"] = layers }
                return slide
            }
        }
        var set = try Strict.decode(SlideSet.self, from: JSONSerialization.data(withJSONObject: root), file: name, unknown: unknown)
        set.localCrops = localCrops

        guard set.canvas.count == 2, set.canvas.allSatisfy({ (1...10_000).contains($0) }) else {
            throw bad("not a size", "canvas", "Write [width, height] in pixels.")
        }
        if let store = set.store {
            guard (store.deviceType == nil) != (store.placement == nil) else {
                throw bad("not one place in the store", "store", "Give \"deviceType\" for screenshots, or \"placement\" for the header or search image or video.")
            }
            guard store.poster == nil || set.isVideo else { throw bad("only for a video", "store.poster", "Remove it, or give every slide a \"duration\".") }
            guard store.placement == nil || store.order == nil else { throw bad("only for screenshots and previews", "store.order", "Remove it: a header or search image or video is alone in its place.") }
        }
        if let unknown = set.locales?.first(where: { !locales.contains($0) }) {
            throw bad("no locale \"\(unknown)\"", "locales", "Use some of: \(locales.joined(separator: ", ")).")
        }
        for (values, field) in [(set.rules?.edge?.values, "edge"), (set.rules?.bleed?.values, "bleed"), (set.rules?.copyGap.map { ["": $0] }, "copyGap")] {
            if values?.contains(where: { $0.value < 0 }) == true { throw bad("must be zero or more", "rules.\(field)", "Correct it.") }
        }
        guard !set.slides.isEmpty else { throw bad("no slides", "slides", "Add at least one.") }
        guard Set(set.slides.map(\.id)).count == set.slides.count else { throw bad("the same slide id twice", "slides", "Give each its own.") }
        if set.isVideo { try checkVideo(set, bad) } else {
            for (value, field) in [(set.rate != nil, "rate"), (set.music != nil, "music")] where value { throw bad("only for a video", field, "Remove it, or give every slide a \"duration\".") }
            for (index, slide) in set.slides.enumerated() {
                for (value, field) in [(slide.fade != nil, "fade"), (slide.stills != nil, "stills"), (slide.settings != nil, "settings"), (slide.play != nil, "play")] where value { throw bad("only for a video", "slides.\(index).\(field)", "Remove it, or give every slide a \"duration\".") }
            }
        }
        for (index, slide) in set.slides.enumerated() {
            guard slide.id.wholeMatch(of: /[A-Za-z0-9][A-Za-z0-9._-]*/) != nil else {
                throw bad("\"\(slide.id)\" can't be a file name", "slides.\(index).id", "Use letters, digits, '.', '-' and '_'.")
            }
            try check(slide.background, "slides.\(index).background", bad)
            try check(slide.layers, "slides.\(index).layers", during: slide.duration, bad)
        }
        return set
    }

    private static func checkVideo(_ set: SlideSet, _ bad: (String, String?, String) -> MontraError) throws {
        guard set.canvas.allSatisfy({ $0 % 2 == 0 }) else { throw bad("a video needs an even width and height", "canvas", "Add a pixel where it is odd.") }
        guard set.locales?.isEmpty == false else { throw bad("a video lists its languages, because each takes minutes to draw", "locales", "Name them, such as [\"en\"].") }
        guard [30, 60].contains(set.framesPerSecond) else { throw bad("not 30 or 60", "rate", "Use one of them. Without it, 30.") }
        if let music = set.music {
            if let volume = music.volume, !(0...1).contains(volume) { throw bad("not between 0 and 1", "music.volume", "Correct it.") }
            for (value, field) in [(music.from, "from"), (music.fadeIn, "fadeIn"), (music.fadeOut, "fadeOut")] where (value ?? 0) < 0 { throw bad("must be zero or more", "music.\(field)", "Correct it.") }
        }
        for (index, slide) in set.slides.enumerated() {
            let path = "slides.\(index)"
            guard let duration = slide.duration else { throw bad("every slide of a video needs it", "\(path).duration", "Add its seconds.") }
            guard duration >= 0.1, duration <= 600 else { throw bad("not between 0.1 and 600 seconds", "\(path).duration", "Correct it.") }
            if let fade = slide.fade {
                guard index > 0 else { throw bad("nothing comes before the first slide", "\(path).fade", "Remove it. To bring its layers in, give them \"start\" and \"fade\".") }
                guard fade > 0 else { throw bad("must be more than zero", "\(path).fade", "Correct it, or remove it for a cut.") }
            }
            // Never three slides at once.
            let fades = (slide.fade ?? 0) + (index + 1 < set.slides.count ? set.slides[index + 1].fade ?? 0 : 0)
            guard fades <= duration else { throw bad("shorter than its fades, which take \(fades.formatted()) s", "\(path).duration", "Make it longer, or the fades shorter.") }
            if let play = slide.play { try check(play, "\(path).play", during: duration, bad) }
            if let stills = slide.stills {
                guard !stills.isEmpty, stills.allSatisfy({ (0...duration).contains($0) }), zip(stills, stills.dropFirst()).allSatisfy({ $0 < $1 }) else {
                    throw bad("not moments of the slide", "\(path).stills", "List seconds from 0 to \(duration.formatted()), each later than the one before.")
                }
            }
        }
        if let store = set.store {
            if let poster = store.poster, !(0..<max(set.timing.duration, 0.01)).contains(poster) { throw bad("not a moment of the video, which lasts \(SlideBuilder.seconds(set.timing.duration))", "store.poster", "Correct it. Without it, 5 seconds.") }
        }
    }

    /// A motion's timeline.
    private static func check(_ play: [Keyframe], _ path: String, during duration: Double, _ bad: (String, String?, String) -> MontraError) throws {
        guard play.count > 1, play.allSatisfy({ (0...duration).contains($0.at) && $0.value >= 0 }), zip(play, play.dropFirst()).allSatisfy({ $0.at < $1.at }) else {
            throw bad("not a timeline", path, "Write [second of the slide, seconds into the motion] two times or more, such as [[3, 1.2], [4, 0]]: from 0 to \(duration.formatted()), each later than the one before, and nothing below zero.")
        }
    }

    private static func check(_ fill: Fill, _ path: String, _ bad: (String, String?, String) -> MontraError) throws {
        guard case .gradient(let gradient) = fill else { return }
        let places = gradient.stops.map(\.at)
        guard places.count > 1, places == places.sorted(), places.allSatisfy({ (0...1).contains($0) }) else {
            throw bad("not a gradient", "\(path).stops", "Give two or more stops, with \"at\" rising from 0 to 1.")
        }
        if let center = gradient.center, center.count != 2 { throw bad("not a point", "\(path).center", "Write [across, down], such as [0.5, 0].") }
        if let radii = gradient.radii, radii.count != 2 || radii.contains(where: { $0 <= 0 }) { throw bad("not two sizes", "\(path).radii", "Write [across, down] in pixels.") }
    }

    /// Fields a layer needs, by type.
    /// - duration: of the slide, in a video.
    /// - stacked: they are the layers of a `stack`.
    private static func check(_ layers: [Layer], _ path: String, during duration: Double?, stacked: Bool = false, _ bad: (String, String?, String) -> MontraError) throws {
        for (index, layer) in layers.enumerated() {
            let path = "\(path).\(index)"
            func need(_ present: Bool, _ field: String) throws {
                if !present { throw bad("a \(layer.type.rawValue) layer needs it", "\(path).\(field)", "Add \"\(field)\".") }
            }
            func positive(_ value: Double?, _ field: String) throws {
                if let value, value <= 0 { throw bad("must be more than zero", "\(path).\(field)", "Correct it.") }
            }
            switch layer.type {
            case .text: try need(layer.size != nil, "size"); try need(layer.color != nil, "color")
            case .capture:
                try need(layer.screen != nil, "screen")
                if layer.crop != nil, layer.part != nil { throw bad("a crop and a part", "\(path).crop", "Keep one of them.") }
            case .device:
                try need(layer.screen != nil, "screen")
                if case .gradient? = layer.fill { throw bad("the frame's edge is one colour", "\(path).fill", "Give a colour.") }
                for (set, field) in [(layer.height != nil, "height"), (layer.crop != nil, "crop"), (layer.part != nil, "part"), (layer.stroke != nil, "stroke")] where set {
                    throw bad("a device layer can't have it", "\(path).\(field)", "Remove it, or use a capture layer.")
                }
            case .model:
                try need(layer.screen != nil, "screen")
                try need(layer.model != nil, "model")
                if case .gradient? = layer.fill { throw bad("the device is one colour", "\(path).fill", "Give a colour.") }
                for (set, field) in [(layer.height != nil, "height"), (layer.crop != nil, "crop"), (layer.part != nil, "part"), (layer.stroke != nil, "stroke"), (layer.radius != nil, "radius")] where set {
                    throw bad("a model layer can't have it", "\(path).\(field)", "Remove it, or use a capture or device layer.")
                }
                if layer.values("tilt").contains(where: { !(-80...80).contains($0) }) { throw bad("not between -80 and 80", "\(path).tilt", "Correct it.") }
                if layer.values("ground").contains(where: { !(0...1).contains($0) }) { throw bad("not between 0 and 1", "\(path).ground", "Correct it.") }
            case .image: try need(layer.src != nil, "src")
            case .symbol: try need(layer.symbol != nil, "symbol"); try need(layer.color != nil, "color")
            case .shape:
                try need(layer.height != nil, "height")
                guard layer.fill != nil || layer.stroke != nil else { throw bad("a shape layer needs it", "\(path).fill", "Add \"fill\" or \"stroke\", or both.") }
            case .group: try need(layer.height != nil || layer.row != nil || layer.stack != nil, "height"); try need(layer.layers != nil, "layers")
            }
            if layer.type != .group {
                for (set, field) in [(layer.clip != nil, "clip"), (layer.row != nil, "row"), (layer.stack != nil, "stack")] where set { throw bad("only for a group", "\(path).\(field)", "Remove it, or put the layer in a group.") }
            }
            for (value, field) in [(layer.row, "row"), (layer.stack, "stack"), (layer.gap, "gap")] { if let value, value < 0 { throw bad("must be zero or more", "\(path).\(field)", "Correct it.") } }
            if layer.row != nil, layer.stack != nil { throw bad("a row and a stack", "\(path).stack", "Keep one of them, or put a group with one in a group with the other.") }
            if layer.gap != nil, !stacked { throw bad("only for a layer of a group with a \"stack\"", "\(path).gap", "Remove it, or give the group a \"stack\".") }
            if layer.corners != nil {
                // A frame's corners are drawn as the device's are.
                if layer.type == .device || layer.type == .model { throw bad("a \(layer.type.rawValue) layer can't have it", "\(path).corners", "Remove it.") }
                try need(!layer.values("radius").isEmpty, "radius")
            }
            for (value, field) in [(layer.size, "size"), (layer.lineHeight, "lineHeight")] { try positive(value, field) }
            for (name, keys, values) in layer.moving {
                if ["width", "height"].contains(name) { try values.forEach { try positive($0, name) } }
                if name == "scale", values.contains(where: { $0 < 0 }) { throw bad("must be zero or more", "\(path).scale", "Correct it.") }
                guard keys != nil else { continue }
                if duration == nil { throw bad("keyframes are only for a video", "\(path).\(name)", "Write one number, or give every slide a \"duration\".") }
                if layer.type == .text, ["width", "height"].contains(name) { throw bad("a text can't change its \(name): its lines would break anew on the way", "\(path).\(name)", "Use \"scale\".") }
                if layer.type == .device, name == "radius" { throw bad("a frame can't change its corners", "\(path).radius", "Write one number.") }
            }
            if let duration {
                for (value, field) in [(layer.start, "start"), (layer.end, "end")] {
                    if let value, !(0...duration).contains(value) { throw bad("not within the slide's \(duration.formatted()) seconds", "\(path).\(field)", "Correct it.") }
                }
                let (start, end) = (layer.start ?? 0, layer.end ?? duration)
                guard start < end else { throw bad("it goes before it comes", "\(path).\(layer.end == nil ? "start" : "end")", "Make \"end\" later than \"start\".") }
                if let fade = layer.fade {
                    guard fade > 0 else { throw bad("must be more than zero", "\(path).fade", "Correct it, or remove it.") }
                    let count = [layer.start, layer.end].count { $0 != nil }
                    guard count > 0 else { throw bad("a fade at neither end", "\(path).fade", "Add \"start\" to fade it in, \"end\" to fade it out, or both.") }
                    guard fade * Double(count) <= end - start else { throw bad("longer than the layer shows", "\(path).fade", "Make it shorter.") }
                }
                for (index, motion) in (layer.motion?.list ?? []).enumerated() {
                    let field = "\(path).motion\(layer.motion!.field(index))"
                    if let seconds = motion.duration, seconds <= 0 { throw bad("must be more than zero", "\(field).duration", "Correct it, or remove it for the motion's own.") }
                    for (value, name) in [(motion.delay, "delay"), (motion.each, "each")] { if let value, value < 0 { throw bad("must be zero or more", "\(field).\(name)", "Correct it.") } }
                    if motion.leave == true, motion.delay != nil { throw bad("a motion that leaves is done when the layer goes", "\(field).delay", "Remove it, or give the layer an \"end\".") }
                    if case .keyframes(let play)? = motion.play { try check(play, "\(field).play", during: duration, bad) }
                    if motion.play != nil, motion.leave == true { throw bad("\"play\" says when it leaves", "\(field).play", "Keep \"play\" or \"leave\".") }
                }
                if let from = layer.from, from < 0 { throw bad("must be zero or more", "\(path).from", "Correct it.") }
                if layer.values("volume").contains(where: { !(0...1).contains($0) }) { throw bad("not between 0 and 1", "\(path).volume", "Correct it.") }
            } else {
                for (value, field) in [(layer.start != nil, "start"), (layer.end != nil, "end"), (layer.fade != nil, "fade"), (layer.motion != nil, "motion"), (layer.from != nil, "from"), (layer.volume != nil, "volume"), (layer.taps != nil, "taps")] where value {
                    throw bad("only for a video", "\(path).\(field)", "Remove it, or give every slide a \"duration\".")
                }
            }
            if let fill = layer.fill { try check(fill, "\(path).fill", bad) }
            if let scale = layer.minScale, !(0.1...1).contains(scale) { throw bad("not between 0.1 and 1", "\(path).minScale", "Correct it.") }
            if let share = layer.tighten, !(0.8...1).contains(share) { throw bad("not between 0.8 and 1", "\(path).tighten", "Correct it, such as 0.95.") }
            if let lines = layer.maxLines, lines < 1 { throw bad("must be 1 or more", "\(path).maxLines", "Correct it.") }
            if let crop = layer.crop, crop.count != 4 || crop[2] < 1 || crop[3] < 1 {
                throw bad("not a rectangle", "\(path).crop", "Write [x, y, width, height] in the capture's pixels.")
            }
            try check(layer.layers ?? [], path + ".layers", during: duration, stacked: layer.stack != nil, bad)
        }
    }

    /// `over` wins; objects inside are merged too.
    private static func merge(_ base: [String: Any], _ over: [String: Any]) -> [String: Any] {
        base.merging(over) { old, new in
            if let old = old as? [String: Any], let new = new as? [String: Any] { return merge(old, new) }
            return new
        }
    }
}

/// `screenshots/strings/<locale>.json`: `{ "<set>": { "<slide>": "text" } }`, or `{ "<key>": "text" }` for a slide
/// with several texts.
struct Copy {
    private var file: String
    private var sets: [String: [String: Any]]

    static func load(_ project: Project, locale: String) throws -> Copy {
        let name = "screenshots/strings/\(locale).json"
        guard let data = try? Data(contentsOf: project.root.appending(path: name)) else {
            throw MontraError(.missing, "no copy for this locale", file: name, fix: "Add the file. If \(locale) has no slides, \(MontraError.leaveOut(locale)).")
        }
        guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: [String: Any]] else {
            throw MontraError(.badConfig, "not the expected JSON", file: name, fix: "Write { \"<set>\": { \"<slide>\": \"text\" } }.")
        }
        return Copy(file: name, sets: object)
    }

    /// Stands in for a file that was already reported.
    static var unreadable: Copy { Copy(file: "", sets: [:]) }

    /// Never falls back to another language, only to the set this one extends.
    func text(set: String, extends base: String?, slide: String, key: String?) throws -> String {
        if file.isEmpty { return "" }
        let entry = sets[set]?[slide] ?? base.flatMap { sets[$0]?[slide] }
        let text = key.map { (entry as? [String: Any])?[$0] as? String } ?? (entry as? String)
        guard let text, !text.isEmpty else {
            throw MontraError(.badConfig, "missing copy", file: file, field: [set, slide, key].compactMap { $0 }.joined(separator: "."),
                              fix: "Add the text.")
        }
        return text
    }
}
