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
    var slides: [Slide]
    /// The capture layers whose crop is for this locale alone, by path.
    var localCrops: Set<String> = []

    struct Slide: Codable {
        var id: String
        var background: Fill
        var layers: [Layer]
    }

    enum CodingKeys: String, CodingKey { case schema = "$schema", extends, canvas, device, appearance, store, locales, rules, slides }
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
    struct Stroke: Codable { var width: Double; var color: Paint }
    struct Shadow: Codable { var x: Double?; var y: Double?; var blur: Double?; var color: Paint }

    var type: Kind
    var x: Double?
    var y: Double?
    var width: Double
    /// A capture, image or text finds its own.
    var height: Double?
    /// Degrees, clockwise, around the centre.
    var rotate: Double?
    var opacity: Double?
    var radius: Double?
    /// Drawn around the layer, outside its size.
    var stroke: Stroke?
    var shadow: Shadow?
    var fill: Fill?
    /// It must be entirely on the slide.
    var whole: Bool?
    /// The set's `rules` don't apply to it.
    var exempt: Bool?

    // text
    /// The key in `strings/<locale>.json`, under the set and slide.
    var copy: String?
    var size: Double?
    var color: Paint?
    var weight: Weight?
    var design: Design?
    var align: Align?
    /// Which part of the text `y` places. From the bottom, it grows upwards.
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

    /// A name from `montra models list`. `fill` gives it any colour.
    var model: String?
    /// One of the model's. Its usual one when absent.
    var finish: String?
    /// Degrees the camera goes around the device, to the viewer's right.
    var turn: Double?
    /// Degrees the camera is above it.
    var tilt: Double?
    /// How strong the soft shadow on the ground is, from 0 to 1; 0.9 when absent. The camera has to be above the device.
    var ground: Double?

    // image: a file in `screenshots/`; `{locale}` in it becomes the locale's id
    var src: String?

    /// An SF Symbol, in `color` and `weight`. Its height follows from the width.
    var symbol: String?

    // group
    var layers: [Layer]?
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
        func resolve(_ layers: Any?, _ path: String) throws -> Any? {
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
                if let inner = try resolve(merged["layers"], path + ".layers") { merged["layers"] = inner }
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
                throw bad("not one place in the store", "store", "Give \"deviceType\" for screenshots, or \"placement\" for the header or search image.")
            }
            guard store.placement == nil || store.order == nil else { throw bad("only for screenshots", "store.order", "Remove it: a header or search image is alone in its place.") }
        }
        if let unknown = set.locales?.first(where: { !locales.contains($0) }) {
            throw bad("no locale \"\(unknown)\"", "locales", "Use some of: \(locales.joined(separator: ", ")).")
        }
        for (values, field) in [(set.rules?.edge?.values, "edge"), (set.rules?.bleed?.values, "bleed"), (set.rules?.copyGap.map { ["": $0] }, "copyGap")] {
            if values?.contains(where: { $0.value < 0 }) == true { throw bad("must be zero or more", "rules.\(field)", "Correct it.") }
        }
        guard !set.slides.isEmpty else { throw bad("no slides", "slides", "Add at least one.") }
        guard Set(set.slides.map(\.id)).count == set.slides.count else { throw bad("the same slide id twice", "slides", "Give each its own.") }
        for (index, slide) in set.slides.enumerated() {
            guard slide.id.wholeMatch(of: /[A-Za-z0-9][A-Za-z0-9._-]*/) != nil else {
                throw bad("\"\(slide.id)\" can't be a file name", "slides.\(index).id", "Use letters, digits, '.', '-' and '_'.")
            }
            try check(slide.background, "slides.\(index).background", bad)
            try check(slide.layers, "slides.\(index).layers", bad)
        }
        return set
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
    private static func check(_ layers: [Layer], _ path: String, _ bad: (String, String?, String) -> MontraError) throws {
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
                if !(-80...80).contains(layer.tilt ?? 0) { throw bad("not between -80 and 80", "\(path).tilt", "Correct it.") }
                if !(0...1).contains(layer.ground ?? 0) { throw bad("not between 0 and 1", "\(path).ground", "Correct it.") }
            case .image: try need(layer.src != nil, "src")
            case .symbol: try need(layer.symbol != nil, "symbol"); try need(layer.color != nil, "color")
            case .shape: try need(layer.height != nil, "height"); try need(layer.fill != nil, "fill")
            case .group: try need(layer.height != nil, "height"); try need(layer.layers != nil, "layers")
            }
            for (value, field) in [(layer.width, "width"), (layer.height, "height"), (layer.size, "size"), (layer.lineHeight, "lineHeight")] {
                try positive(value, field)
            }
            if let fill = layer.fill { try check(fill, "\(path).fill", bad) }
            if let scale = layer.minScale, !(0.1...1).contains(scale) { throw bad("not between 0.1 and 1", "\(path).minScale", "Correct it.") }
            if let share = layer.tighten, !(0.8...1).contains(share) { throw bad("not between 0.8 and 1", "\(path).tighten", "Correct it, such as 0.95.") }
            if let lines = layer.maxLines, lines < 1 { throw bad("must be 1 or more", "\(path).maxLines", "Correct it.") }
            if let crop = layer.crop, crop.count != 4 || crop[2] < 1 || crop[3] < 1 {
                throw bad("not a rectangle", "\(path).crop", "Write [x, y, width, height] in the capture's pixels.")
            }
            try check(layer.layers ?? [], path + ".layers", bad)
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
            throw MontraError(.missing, "no copy for this locale", file: name, fix: "Add the file, or leave the locale out with --locales.")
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
