import AppKit
import MontraCore

public struct ComposeResult: Encodable, Sendable {
    public var composed = 0
    /// Unchanged since they were last made.
    public var reused = 0
    /// One `layout.json` per set and locale.
    public var layouts: [String] = []
    /// Type that was shrunk to fit, and crops that look wrong in one locale.
    public var warnings: [String] = []
    public var problems: [MontraError] = []
}

/// The compose stage: reads the sets, the strings, `screenshots/` art and `.montra/raw`; writes `.montra/out`.
public struct Compose: Sendable {
    public var project: Project
    public var store: Store
    public var frames: FrameLibrary
    public var models: ModelLibrary
    /// The screens each device can have, in pixels, for checking frames before there are captures.
    public var sizes: [String: [[Int]]] = [:]
    public init(project: Project, store: Store, frames: FrameLibrary = .standard(), models: ModelLibrary = .standard()) {
        (self.project, self.store, self.frames, self.models) = (project, store, frames.with(project), models.with(project))
    }

    /// Another build of montra may draw differently.
    static func tool() throws -> String {
        try Bundle.main.executableURL.map { Fingerprint.of(try Data(contentsOf: $0, options: .alwaysMapped)) } ?? ""
    }

    /// The set files in the repo, by name.
    public func sets() -> [String] {
        let files = (try? FileManager.default.contentsOfDirectory(atPath: project.screenshots.appending(path: "sets").path)) ?? []
        return files.filter { $0.hasSuffix(".json") && !$0.hasPrefix(".") }.map { String($0.dropLast(5)) }.sorted()
    }

    /// `nil` means every set and locale. Images are made even when a check fails: they show what is wrong.
    public func run(sets: [String]? = nil, locales: [String]? = nil) throws -> ComposeResult {
        try known(sets: sets, locales: locales)
        let known = project.config.locales.map(\.id), available = self.sets()
        let captures = Dictionary((RawManifest.load(from: project.raw)?.images ?? []).map { ($0.path, $0) }) { $1 }
        let tool = try Self.tool()
        let frames = Frames(self.frames), models = Models(self.models)
        // Setting it up takes a moment, and most runs draw no model.
        var opened: Studio?
        func studio() throws -> Studio {
            if let opened { return opened }
            opened = try Studio.open()
            return opened!
        }
        var result = ComposeResult()
        for name in available where sets?.contains(name) ?? true {
            for locale in known where locales?.contains(locale) ?? true {
                let set = try SlideSet.load(project.screenshots.appending(path: "sets/\(name).json"), locale: locale, locales: known)
                guard set.locales?.contains(locale) ?? true else {
                    // Made before the set left this language.
                    try? FileManager.default.removeItem(at: project.out.appending(path: "\(locale)/\(name)"))
                    continue
                }
                let copy = try Copy.load(project, locale: locale)
                let folder = project.out.appending(path: "\(locale)/\(name)")
                let before = Layout.load(folder)
                var layout = Layout(set: name, locale: locale, canvas: set.canvas, store: set.store, slides: [])
                for (index, slide) in set.slides.enumerated() {
                    let builder = SlideBuilder(compose: self, set: set, name: name, locale: locale, slide: slide,
                                               slidePath: "slides.\(index)", copy: copy, captures: captures, frames: frames, models: models)
                    let file = String(format: "%02d-%@.png", index + 1, slide.id)
                    let missing = try builder.missing()
                    guard missing.isEmpty else {
                        // The others are still drawn. An image from before would look finished.
                        try? FileManager.default.removeItem(at: folder.appending(path: file))
                        layout.slides.append(Layout.Slide(id: slide.id, file: file, layers: [], problems: missing, warnings: []))
                        result.problems += missing
                        continue
                    }
                    let made = try builder.build(file: file)
                    let recipe = Fingerprint.of(Data(([tool, locale] + made.inputs).joined(separator: "\n").utf8))
                    if let earlier = store.recall(recipe, as: String.self) {
                        try store.clone(earlier.sha256, to: folder.appending(path: made.report.file))
                        result.reused += 1
                    } else {
                        try made.shots.forEach { try $0.render(in: studio) }
                        let sha = try store.add(try Draw.png(canvas: set.canvas, background: slide.background, made.elements))
                        try store.remember(recipe, sha256: sha, details: "\(locale)/\(name)/\(slide.id)")
                        try store.clone(sha, to: folder.appending(path: made.report.file))
                        result.composed += 1
                        progress("done   \(locale)/\(name)/\(made.report.file)")
                    }
                    layout.slides.append(made.report)
                    result.problems += made.report.problems
                    result.warnings += made.report.warnings.map { "\(locale)/\(name)/\(slide.id): \($0)" }
                }
                try layout.save(folder)
                // A slide that was renamed, moved or removed.
                for old in before?.slides ?? [] where !layout.slides.contains(where: { $0.file == old.file }) {
                    try? FileManager.default.removeItem(at: folder.appending(path: old.file))
                }
                result.layouts.append(folder.appending(path: "layout.json").path)
            }
        }
        return result
    }
}

/// Loads what one slide needs and checks it.
private final class SlideBuilder {
    let compose: Compose, set: SlideSet, name: String, locale: String, slide: SlideSet.Slide, slidePath: String, copy: Copy
    let captures: [String: RawManifest.Image]
    let frames: Frames, models: Models
    private var shots: [ModelShot] = []
    private var project: Project { compose.project }
    /// Everything that decides how the slide looks.
    private var inputs: [String] = []
    private var layers: [Layout.Layer] = []
    private var problems: [MontraError] = []
    private var warnings: [String] = []
    private var overlapping: Set<String> = []
    private var whole: Set<String> = []
    private var exempt: Set<String> = []

    init(compose: Compose, set: SlideSet, name: String, locale: String, slide: SlideSet.Slide, slidePath: String, copy: Copy,
         captures: [String: RawManifest.Image], frames: Frames, models: Models) {
        self.compose = compose; self.set = set; self.name = name; self.locale = locale; self.slide = slide
        self.slidePath = slidePath; self.copy = copy; self.captures = captures; self.frames = frames; self.models = models
    }

    private var setFile: String { "screenshots/sets/\(name).json" }

    private func problem(_ message: String, _ path: String, _ fix: String) {
        problems.append(MontraError(.checkFailed, "\(locale)/\(name)/\(slide.id): \(message)", file: setFile, field: "\(slidePath).\(path)", fix: fix))
    }

    /// What has to be captured first, all of it.
    func missing() throws -> [MontraError] {
        var found: [MontraError] = []
        func look(_ layers: [Layer], _ path: String) throws {
            for (index, layer) in layers.enumerated() {
                let field = "\(path).\(index)"
                if layer.showsScreen {
                    let device = try compose.target(layer, set, file: setFile, field: field), file = "\(locale)/\(compose.place(layer, set))"
                    if captures[file] == nil || !FileManager.default.fileExists(atPath: project.raw.appending(path: file).path) {
                        found.append(MontraError(.missing, "\(locale)/\(name)/\(slide.id) isn't drawn: not captured yet: \(file)", file: setFile, field: field,
                                                 fix: "Run `montra capture --locales \(locale) --devices \(device) --screens \(layer.screen!)`."))
                    }
                }
                try look(layer.layers ?? [], field + ".layers")
            }
        }
        try look(slide.layers, "\(slidePath).layers")
        return found
    }

    func build(file: String) throws -> (elements: [Element], report: Layout.Slide, inputs: [String], shots: [ModelShot]) {
        inputs = [String(decoding: try JSON.encoder().encode(slide), as: UTF8.self), "\(set.canvas)"]
        let elements = try elements(slide.layers, "layers", .identity)
        checkLayout()
        return (elements, Layout.Slide(id: slide.id, file: file, layers: layers, problems: problems, warnings: warnings), inputs, shots)
    }

    private func elements(_ list: [Layer], _ path: String, _ parent: CGAffineTransform) throws -> [Element] {
        try list.enumerated().map { index, layer in
            let path = "\(path).\(index)"
            func place(_ height: Double, _ layer: Layer) -> CGAffineTransform {
                let (x, y) = (layer.x ?? 0, layer.y ?? 0)
                return CGAffineTransform(translationX: -layer.width / 2, y: -height / 2)
                    .concatenating(CGAffineTransform(rotationAngle: (layer.rotate ?? 0) * .pi / 180))
                    .concatenating(CGAffineTransform(translationX: x + layer.width / 2, y: y + height / 2))
                    .concatenating(parent)
            }
            func report(_ shows: String, _ rect: CGRect, _ height: Double, _ text: Layout.Text? = nil, _ crop: Layout.Crop? = nil, moved: Layer? = nil) {
                let box = rect.applying(place(height, moved ?? layer))
                layers.append(Layout.Layer(path: path, type: layer.type.rawValue, shows: shows,
                                           box: .init(x: box.minX.rounded(), y: box.minY.rounded(), width: box.width.rounded(), height: box.height.rounded()),
                                           text: text, crop: crop))
            }
            if layer.whole == true { whole.insert(path) }
            if layer.exempt == true { exempt.insert(path) }
            switch layer.type {
            case .shape:
                return Element(layer: layer, height: layer.height!, content: .shape)
            case .group:
                let inner = try elements(layer.layers!, path + ".layers", place(layer.height!, layer))
                return Element(layer: layer, height: layer.height!, content: .group(inner))
            case .capture:
                let (image, shows, crop) = try capture(layer, path)
                let height = layer.height ?? layer.width * Double(image.height) / Double(image.width)
                report(shows, CGRect(x: 0, y: 0, width: layer.width, height: height), height, nil, crop)
                return Element(layer: layer, height: height, content: .picture(image))
            case .device:
                let (image, shows, _) = try capture(layer, path)
                let device = layer.device ?? set.device, own = project.config.devices[device]?.frame
                let place = layer.frame == nil && own != nil ? (Project.configPath, "devices.\(device).frame") : (setFile, "\(slidePath).\(path).frame")
                var edge: Paint?
                if case .color(let paint)? = layer.fill { edge = paint }
                let found = try frames.get(layer.frame ?? own ?? "simple", for: image, edge: edge, radius: layer.radius, at: place)
                inputs.append(found.fingerprint)
                guard let framed = found.frame.around(image) else { throw MontraError(.runFailed, "the frame could not be drawn", fix: "Free some memory, then run it again.") }
                let height = layer.width * Double(framed.height) / Double(framed.width)
                report(shows, CGRect(x: 0, y: 0, width: layer.width, height: height), height)
                // Those two went into the frame.
                var plain = layer
                (plain.fill, plain.radius) = (nil, nil)
                return Element(layer: plain, height: height, content: .picture(framed))
            case .model:
                let (image, shows, _) = try capture(layer, path)
                let (model, stand) = try models.get(layer, for: [image.width, image.height], file: setFile, field: "\(slidePath).\(path)")
                // Apple changes how RealityKit draws now and then.
                inputs += [model.fingerprint, ProcessInfo.processInfo.operatingSystemVersionString]
                let shot = ModelShot(model: model, stand: stand, layer: layer, capture: image)
                shots.append(shot)
                report(shows, CGRect(x: 0, y: 0, width: layer.width, height: shot.height), shot.height)
                // The colour went into the device.
                var plain = layer
                plain.fill = nil
                return Element(layer: plain, height: shot.height, content: .model(shot))
            case .image:
                let (image, height) = try art(layer, path)
                report(layer.source(locale), CGRect(x: 0, y: 0, width: layer.width, height: height), height)
                return Element(layer: layer, height: height, content: .picture(image))
            case .symbol:
                let image = try SymbolArt.image(layer, setFile, "\(slidePath).\(path)")
                // Apple redraws them now and then.
                inputs.append(ProcessInfo.processInfo.operatingSystemVersionString)
                let height = layer.height ?? layer.width * Double(image.height) / Double(image.width)
                report(layer.symbol!, CGRect(x: 0, y: 0, width: layer.width, height: height), height)
                return Element(layer: layer, height: height, content: .picture(image))
            case .text:
                let words = try copy.text(set: name, extends: set.extends, slide: slide.id, key: layer.copy)
                inputs.append(words)
                let text = Typeset(words, layer, locale: locale), align = layer.align ?? .left
                let width = text.widths.max() ?? 0
                // From here on, `y` is the top.
                var layer = layer
                switch layer.anchor ?? .top {
                case .top: break
                case .middle: layer.y = (layer.y ?? 0) - text.height / 2
                case .bottom: layer.y = (layer.y ?? 0) - text.height
                }
                let left = text.widths.indices.map { text.inset($0, align, in: layer.width) }.min() ?? 0
                report(Typeset.parts(words).map(\.text).joined(), CGRect(x: left, y: 0, width: width, height: text.height), text.height,
                       .init(lines: text.texts, size: text.size, scale: text.scale), moved: layer)
                if layer.overlap == true { overlapping.insert(path) }
                if text.fits, text.scale < 1, !text.tightened { warnings.append("the type of \(path) was shrunk to \(Int((text.scale * 100).rounded()))%") }
                if let size = text.shorterAt { warnings.append("the text of \(path) takes \(text.lines.count) lines, and only \(text.lines.count - 1) at size \(Int(size))") }
                if !text.fits {
                    problem("the text doesn't fit, even at \(Int((text.scale * 100).rounded()))%", path,
                            "Shorten it in strings/\(locale).json, or change size, width, maxLines or minScale.")
                }
                return Element(layer: layer, height: text.height, content: .text(text, align))
            }
        }
    }

    private func capture(_ layer: Layer, _ path: String) throws -> (CGImage, String, Layout.Crop?) {
        let field = "\(slidePath).\(path)", screen = layer.screen!
        let place = compose.place(layer, set), file = "\(locale)/\(place)"
        guard let entry = captures[file], let image = Self.load(project.raw.appending(path: file)) else {
            throw MontraError(.runFailed, "the capture can't be read: \(file)", file: setFile, field: field, fix: "Capture it again.")
        }
        inputs.append(entry.pixels)
        let whole = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        let local = set.localCrops.contains(field)
        let report = Layout.Crop(rect: layer.crop ?? [0, 0, whole.width, whole.height], of: [image.width, image.height], local: local)
        if let part = layer.part {
            guard let box = entry.parts?[part], box.count == 4, let cropped = image.cropping(to: CGRect(x: box[0], y: box[1], width: box[2], height: box[3])) else {
                throw MontraError.noPart(part, in: entry, file: setFile, field: "\(field).part")
            }
            inputs.append("\(box)")
            return (cropped, "\(file) (\(part))", nil)
        }
        guard let crop = layer.crop else { return (image, file, report) }
        let wanted = CGRect(x: crop[0], y: crop[1], width: crop[2], height: crop[3])
        let part = wanted.intersection(whole)
        if !whole.contains(wanted) {
            problem("the crop goes outside the \(image.width)x\(image.height) capture", "\(path).crop", "Move or shrink it.")
        }
        guard !part.isEmpty, let cropped = image.cropping(to: part) else { return (image, file, report) }
        // A crop is measured on the main language's capture. Where another language pushed the content across its edge,
        // the edge looks different there. A locale's own crop was chosen by looking at it.
        if let main = project.config.locales.first?.id, main != locale, !local,
           captures["\(main)/\(place)"] != nil, let reference = Self.load(project.raw.appending(path: "\(main)/\(place)")),
           (reference.width, reference.height) == (image.width, image.height) {
            let moved = CropEdges.differing(image, reference, part)
            if !moved.isEmpty {
                warnings.append("the \(moved.joined(separator: " and ")) of the crop at \(path) cuts through something it doesn't in \(main) (\(screen)); if it's wrong, give the layer its own crop for \(locale)")
            }
        }
        return (cropped, file, report)
    }

    private func art(_ layer: Layer, _ path: String) throws -> (CGImage, Double) {
        let src = layer.source(locale), file = project.screenshots.appending(path: src)
        guard var data = try? Data(contentsOf: file) else {
            throw MontraError.noImage(src, "\(slidePath).\(path)")
        }
        try LFS.check(file, as: "screenshots/\(src)", field: "\(slidePath).\(path).src")
        inputs.append(Fingerprint.of(data))
        guard file.pathExtension.lowercased() == "svg" else {
            guard let image = Self.load(file) else { throw unreadable(layer, path) }
            return (image, layer.height ?? layer.width * Double(image.height) / Double(image.width))
        }
        // macOS draws nothing for a CSS variable, so use the fallback written beside it.
        data = Data(String(decoding: data, as: UTF8.self).replacing(/var\(--[\w-]+,\s*([^()]+)\)/) { $0.1 }.utf8)
        guard let picture = NSImage(data: data), picture.size.width > 0 else { throw unreadable(layer, path) }
        let height = layer.height ?? layer.width * picture.size.height / picture.size.width
        let (wide, high) = (Int(layer.width.rounded(.up)), Int(height.rounded(.up)))
        guard let context = CGContext(data: nil, width: wide, height: high, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { throw unreadable(layer, path) }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        picture.draw(in: NSRect(x: 0, y: 0, width: wide, height: high))
        NSGraphicsContext.restoreGraphicsState()
        return (context.makeImage()!, height)
    }

    private func unreadable(_ layer: Layer, _ path: String) -> MontraError {
        MontraError(.badConfig, "not an image macOS can read", file: "screenshots/\(layer.source(locale))", field: "\(slidePath).\(path).src", fix: "Use PNG, JPEG, HEIC or SVG.")
    }

    private static func load(_ file: URL) -> CGImage? {
        CGImageSourceCreateWithURL(file as CFURL, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }
    }

    /// Reads the report, not the design, so it works on any slide.
    private func checkLayout() {
        let canvas = Layout.Box(x: 0, y: 0, width: Double(set.canvas[0]), height: Double(set.canvas[1]))
        for (index, layer) in layers.enumerated() {
            if layer.text != nil {
                if !canvas.contains(layer.box) { problem("the text leaves the canvas", layer.path, "Move it, or make it smaller.") }
                guard !overlapping.contains(layer.path) else { continue }
                for other in layers where other.path != layer.path && layer.box.overlaps(other.box) {
                    // Two texts are reported once.
                    if other.text != nil, layers.firstIndex(where: { $0.path == other.path })! < index { continue }
                    problem("the text overlaps \(other.path) (\(other.shows))", layer.path,
                            "Move one of them, or set \"overlap\": true if it's meant to.")
                }
            } else if !canvas.overlaps(layer.box) {
                problem("this layer is outside the canvas (\(layer.shows))", layer.path, "Move it in, or remove it.")
            } else if whole.contains(layer.path), !canvas.contains(layer.box) {
                let out = [-layer.box.x, -layer.box.y, layer.box.x + layer.box.width - canvas.width, layer.box.y + layer.box.height - canvas.height].max()!
                problem("\(layer.shows) is cut by the edge, \(Int(out.rounded(.up))) px outside", layer.path, "Move it in, or remove \"whole\".")
            }
        }
        for (path, message, fix) in set.rules?.broken(layers, canvas: set.canvas, overlapping: overlapping, exempt: exempt) ?? [] { problem(message, path, fix) }
    }
}
