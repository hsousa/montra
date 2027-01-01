import AppKit
import MontraCore

public struct ComposeResult: Encodable, Sendable {
    public var composed = 0
    /// Unchanged since they were last made.
    public var reused = 0
    /// One `layout.json` per set and locale.
    public var layouts: [String] = []
    /// The videos that are there and up to date, and the ones still to be drawn, as `<locale>/<set>`.
    public var videos: [String] = []
    public var undrawn: [String] = []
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
    public var motions: MotionLibrary
    /// The screens each device can have, in pixels, for checking frames before there are captures.
    public var sizes: [String: [[Int]]] = [:]
    /// Runs `ffmpeg`, for a .webm.
    public var commands: any CommandRunner = ProcessRunner()
    public init(project: Project, store: Store, frames: FrameLibrary = .standard(), models: ModelLibrary = .standard(), motions: MotionLibrary = .standard()) {
        (self.project, self.store, self.frames, self.models, self.motions) = (project, store, frames.with(project), models.with(project), motions.with(project))
    }

    /// Another build of montra may draw differently.
    static func tool() throws -> String {
        try Tool.executable.map { Fingerprint.of(try Data(contentsOf: $0, options: .alwaysMapped)) } ?? ""
    }

    /// The set files in the repo, by name.
    public func sets() -> [String] {
        let files = (try? FileManager.default.contentsOfDirectory(atPath: project.screenshots.appending(path: "sets").path)) ?? []
        return files.filter { $0.hasSuffix(".json") && !$0.hasPrefix(".") }.map { String($0.dropLast(5)) }.sorted()
    }

    /// `nil` means every set and locale. Images are made even when a check fails: they show what is wrong.
    /// - videos: draws the videos too, which takes minutes, and only the sets that are one. Without it, a few of their frames.
    public func run(sets: [String]? = nil, locales: [String]? = nil, videos: Bool = false) throws -> ComposeResult {
        try known(sets: sets, locales: locales)
        var found = false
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
                var set = try SlideSet.load(project.screenshots.appending(path: "sets/\(name).json"), locale: locale, locales: known)
                guard set.locales?.contains(locale) ?? true else {
                    // Made before the set left this language.
                    try? FileManager.default.removeItem(at: project.out.appending(path: "\(locale)/\(name)"))
                    continue
                }
                guard set.isVideo || !videos else { continue }
                set = try moved(set, name)
                found = true
                let copy = try Copy.load(project, locale: locale)
                let folder = project.out.appending(path: "\(locale)/\(name)")
                let before = Layout.load(folder)
                var layout = Layout(set: name, locale: locale, canvas: set.canvas, store: set.store, slides: [])
                let builders = set.slides.enumerated().map { index, slide in
                    SlideBuilder(compose: self, set: set, name: name, locale: locale, slide: slide,
                                 slidePath: "slides.\(index)", copy: copy, captures: captures, frames: frames, models: models)
                }
                if set.isVideo { try video(builders, into: &layout, before: before, tool: tool, draws: videos, studio: studio, &result) }
                for (index, slide) in set.slides.enumerated() where !set.isVideo {
                    let builder = builders[index]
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
                    try draw(made, slide, canvas: set.canvas, to: folder, "\(locale)/\(name)", tool: tool, locale: locale, studio: studio, &result)
                    layout.slides.append(made.report)
                    result.problems += made.report.problems
                    result.warnings += made.report.warnings.map { "\(locale)/\(name)/\(slide.id): \($0)" }
                }
                try layout.save(folder)
                if let old = before?.video, old.file != layout.video?.file { try? FileManager.default.removeItem(at: folder.appending(path: old.file)) }
                // A slide that was renamed, moved or removed.
                for old in before?.slides ?? [] where !layout.slides.contains(where: { $0.file == old.file }) {
                    try? FileManager.default.removeItem(at: folder.appending(path: old.file))
                }
                result.layouts.append(folder.appending(path: "layout.json").path)
            }
        }
        if videos, !found {
            throw MontraError(.missing, "no set here is a video", file: "screenshots/sets", field: sets == nil ? nil : "--sets", fix: "Give every slide of a set a \"duration\"; `montra schema set` describes it.")
        }
        return result
    }

    /// Writes one image, or finds it in the store.
    func draw(_ made: SlideBuilder.Made, _ slide: SlideSet.Slide, canvas: [Int], to folder: URL, _ name: String, tool: String, locale: String, studio: () throws -> Studio, _ result: inout ComposeResult) throws {
        let recipe = Fingerprint.of(Data(([tool, locale] + made.inputs + made.moments).joined(separator: "\n").utf8))
        if let earlier = store.recall(recipe, as: String.self) {
            try store.clone(earlier.sha256, to: folder.appending(path: made.report.file))
            result.reused += 1
        } else {
            try made.shots.forEach { try $0.render(in: studio) }
            let sha = try store.add(try Draw.png(canvas: canvas, background: slide.background, made.elements))
            try store.remember(recipe, sha256: sha, details: "\(name)/\(slide.id)")
            try store.clone(sha, to: folder.appending(path: made.report.file))
            result.composed += 1
            progress("done   \(name)/\(made.report.file)")
        }
    }
}

/// Loads what one slide needs and checks it. One of a video does so for any moment, and keeps what it loaded.
final class SlideBuilder {
    /// A slide, or a moment of one, ready to be drawn.
    struct Made {
        var elements: [Element]; var report: Layout.Slide
        /// Everything that decides how it looks.
        var inputs: [String]
        var shots: [ModelShot]
        /// Where each recording is, in seconds, and which picture of it that is. The second stays the same while nothing moves in it, but depends on where the reading began.
        var moments, looks: [String]
        /// How much of each layer shows, by path; those that all show aren't in it.
        var shares: [String: Double]
    }
    let compose: Compose, set: SlideSet, name: String, locale: String, slide: SlideSet.Slide, slidePath: String, copy: Copy
    let captures: [String: RawManifest.Image]
    let frames: Frames, models: Models
    private var shots: [ModelShot] = []
    private var shares: [String: Double] = [:]
    private var moments: [String] = [], looks: [String] = []
    /// The moment of a video that is being built; nil for a slide.
    private var time: Double?
    /// Only places and sizes are wanted: a recording isn't read, and no device drawn.
    private var measures = false
    /// What was loaded, by layer and use, with what it added to `inputs`.
    private var kept: [String: (key: String, value: Any, inputs: [String])] = [:]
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
                    let device = try compose.target(layer, set, locale: locale, file: setFile, field: field), file = "\(locale)/\(compose.place(layer, set))"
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

    /// - time: the moment, in seconds of the slide, for one of a video.
    /// - measuring: leaves the elements without their pictures.
    func build(file: String = "", at time: Double? = nil, measuring: Bool = false) throws -> Made {
        (self.time, measures) = (time, measuring)
        (inputs, layers, problems, warnings, shots, shares, moments, looks) = ([], [], [], [], [], [:], [], [])
        inputs = [time == nil ? String(decoding: try JSON.encoder().encode(slide), as: UTF8.self) : String(decoding: try JSON.encoder().encode(slide.background), as: UTF8.self), "\(set.canvas)"]
        let elements = try elements(slide.layers, "layers", .identity, 1)
        if time == nil { checkLayout(layers) }
        return Made(elements: elements, report: Layout.Slide(id: slide.id, file: file, layers: layers, problems: problems, warnings: warnings), inputs: inputs, shots: shots, moments: moments, looks: looks, shares: shares)
    }

    /// Loads something once for as long as `key` stays the same.
    private func keep<Value>(_ name: String, _ key: String = "", _ make: () throws -> Value) rethrows -> Value {
        if let old = kept[name], old.key == key, let value = old.value as? Value {
            inputs += old.inputs
            return value
        }
        let before = inputs.count, value = try make()
        kept[name] = (key, value, Array(inputs[before...]))
        return value
    }

    /// Where a group with a `row` or a `stack` puts its layers, before their own `x` and `y`.
    private struct Line {
        var lefts: [Double]
        /// Nil in a row, where each goes in the middle of the height.
        var tops: [Double]?
        /// Of the group.
        var height: Double
        /// How much more than the group has they take, along the line.
        var over: Double
    }

    /// Nil for a group whose layers have places of their own.
    /// - group: as it is now. Its layers as they are written: one that isn't there now keeps its place.
    private func line(_ group: Layer, _ path: String) throws -> Line? {
        guard let gap = group.row ?? group.stack else { return nil }
        let layers = group.layers!
        func heights() throws -> [Double] { try layers.enumerated().map { try height($1, "\(path).layers.\($0)") } }
        /// What is left of a width, before something in it.
        func before(_ left: Double) -> Double { switch group.align ?? .left { case .left: 0; case .center: left / 2; case .right: left } }
        if group.row != nil {
            let widths = try layers.enumerated().map { index, layer in
                layer.type == .text ? try typeset(layer, "\(path).layers.\(index)").text.width : layer.settled(at: time).width
            }
            let left = group.width - widths.reduce(0, +) - gap * Double(max(0, widths.count - 1))
            var next = before(left)
            return Line(lefts: widths.map { width in defer { next += width + gap }; return next }, height: try group.height ?? heights().max() ?? 0, over: -left)
        }
        var tops: [Double] = [], end = 0.0
        for (layer, height) in zip(layers, try heights()) {
            tops.append(tops.isEmpty ? 0 : end + (layer.gap ?? gap))
            end = tops.last! + height
        }
        let left = (group.height ?? end) - end
        var above = switch group.anchor ?? .top { case .top: 0.0; case .middle: left / 2; case .bottom: left }
        if time == nil { above.round(.down) }
        return Line(lefts: layers.map { before(group.width - $0.settled(at: time).width) }, tops: tops.map { $0 + above }, height: group.height ?? end, over: -left)
    }

    /// The room a layer takes in a stack: how high it is drawn, not turned or scaled, also when it isn't there now.
    private func height(_ whole: Layer, _ path: String) throws -> Double {
        // Only its size is wanted, not a frame of its recording.
        let before = measures
        measures = true
        defer { measures = before }
        let layer = whole.settled(at: time)
        let height = switch layer.type {
        case .text: try typeset(layer, path).text.height
        case .shape: layer.height!
        case .group: try layer.height ?? line(layer, path)!.height
        case .image: try image(layer, path).height
        case .symbol: try symbol(layer, path).size.height
        case .capture: Self.height(layer, try capture(whole, layer, path))
        case .device: Self.height(layer, try frame(layer, capture(whole, layer, path), path).frame)
        case .model: try model(layer, capture(whole, layer, path), path).height
        }
        // Whole pixels, so that a picture under a text stays sharp. One that grows in a video would move the others in steps.
        return time == nil || layer.type == .text ? (height - 0.001).rounded(.up) : height
    }

    private func typeset(_ layer: Layer, _ path: String) throws -> (words: String, text: Typeset) {
        let words = try copy.text(set: name, extends: set.extends, slide: slide.id, key: layer.copy)
        return (words, keep(path) { Typeset(words, layer, locale: locale) })
    }

    private func elements(_ list: [Layer], _ path: String, _ parent: CGAffineTransform, _ share: Double, _ line: Line? = nil) throws -> [Element] {
        try list.enumerated().compactMap { index, whole in
            let path = "\(path).\(index)"
            var layer = whole, share = share
            if let time {
                guard let now = whole.at(time) else { return nil }
                layer = now
                share *= now.opacity ?? 1
                if share < 1 { shares[path] = share }
                var alone = now
                alone.layers = nil
                inputs.append(path + String(decoding: try JSON.encoder().encode(alone), as: UTF8.self))
            }
            if let line {
                layer.x = line.lefts[index] + (layer.x ?? 0)
                if let tops = line.tops { layer.y = tops[index] + (layer.y ?? 0) }
            }
            /// In a row, once its height is known.
            func center(_ height: Double) { if let line, line.tops == nil { layer.y = (line.height - height) / 2 + (layer.y ?? 0) } }
            /// For one that finds its own height: from here on, `y` is the top.
            func raise(_ height: Double) {
                switch line == nil ? layer.anchor ?? .top : .top {
                case .top: break
                case .middle: layer.y = (layer.y ?? 0) - height / 2
                case .bottom: layer.y = (layer.y ?? 0) - height
                }
            }
            func place(_ height: Double, _ layer: Layer) -> CGAffineTransform {
                let (x, y) = (layer.x ?? 0, layer.y ?? 0)
                return CGAffineTransform(translationX: -layer.width / 2, y: -height / 2)
                    .concatenating(CGAffineTransform(scaleX: layer.scale ?? 1, y: layer.scale ?? 1))
                    .concatenating(CGAffineTransform(rotationAngle: (layer.rotate ?? 0) * .pi / 180))
                    .concatenating(CGAffineTransform(translationX: x + layer.width / 2, y: y + height / 2))
                    .concatenating(parent)
            }
            func report(_ shows: String, _ rect: CGRect, _ height: Double, _ text: Layout.Text? = nil, _ crop: Layout.Crop? = nil) {
                let box = rect.applying(place(height, layer))
                layers.append(Layout.Layer(path: path, type: layer.type.rawValue, shows: shows,
                                           box: .init(x: box.minX.rounded(), y: box.minY.rounded(), width: box.width.rounded(), height: box.height.rounded()),
                                           text: text, crop: crop))
            }
            if layer.whole == true { self.whole.insert(path) }
            if layer.exempt == true { exempt.insert(path) }
            switch layer.type {
            case .shape:
                center(layer.height!)
                return Element(layer: layer, height: layer.height!, content: .shape)
            case .group:
                let inside = try self.line(layer, path), height = layer.height ?? inside!.height
                center(height)
                if layer.height == nil { raise(height) }
                if let inside {
                    // One that isn't there says nothing itself, and can still move the others.
                    if time != nil { inputs.append("\(path) \(inside)") }
                    let over = Int(inside.over.rounded(.up))
                    if inside.over > 0.5 {
                        if layer.row != nil { problem("the row is \(over) px wider than its group", path, "Give its texts a smaller \"width\", so that they shrink or break, or make the group wider.") }
                        else { problem("the stack is \(over) px higher than its group", path, "Shorten its texts, give them fewer \"maxLines\" so that they shrink, make the gaps or the art smaller, or the group higher. Without a \"height\", it is as high as what is in it.") }
                    }
                }
                // Cut to just what is inside, a letter or a shadow that reaches outside would lose a part.
                if layer.stack != nil || layer.height == nil { layer.clip = layer.clip ?? false }
                let inner = try elements(layer.layers!, path + ".layers", place(height, layer), share, inside)
                return Element(layer: layer, height: height, content: .group(inner))
            case .capture:
                let shown = try capture(whole, layer, path)
                let height = Self.height(layer, shown)
                center(height)
                report(shown.name, CGRect(x: 0, y: 0, width: layer.width, height: height), height, nil, shown.crop)
                return Element(layer: layer, height: height, content: shown.image.map { .picture($0) } ?? .shape)
            case .device:
                let shown = try capture(whole, layer, path)
                let found = try frame(layer, shown, path)
                inputs.append(found.fingerprint)
                let framed = try shown.image.map { image in
                    try keep(path + " framed", shown.key) {
                        guard let framed = found.frame.around(image) else { throw MontraError(.runFailed, "the frame could not be drawn", fix: "Free some memory, then run it again.") }
                        return framed
                    }
                }
                let height = Self.height(layer, found.frame)
                center(height)
                report(shown.name, CGRect(x: 0, y: 0, width: layer.width, height: height), height)
                // Those two went into the frame.
                var plain = layer
                (plain.fill, plain.radius) = (nil, nil)
                return Element(layer: plain, height: height, content: framed.map { .picture($0) } ?? .shape)
            case .model:
                let shown = try capture(whole, layer, path)
                let found = try model(layer, shown, path)
                // Apple changes how RealityKit draws now and then.
                inputs += [found.fingerprint, ProcessInfo.processInfo.operatingSystemVersionString]
                center(found.height)
                // The colour went into the device.
                var plain = layer
                plain.fill = nil
                report(shown.name, CGRect(x: 0, y: 0, width: layer.width, height: found.height), found.height)
                guard let shot = found.shot else { return Element(layer: plain, height: found.height, content: .shape) }
                shots.append(shot)
                return Element(layer: plain, height: found.height, content: .model(shot))
            case .image:
                let (content, height) = try image(layer, path)
                center(height)
                report(layer.source(locale), CGRect(x: 0, y: 0, width: layer.width, height: height), height)
                return Element(layer: layer, height: height, content: content)
            case .symbol:
                let symbol = try symbol(layer, path)
                center(symbol.size.height)
                // Apple redraws them now and then.
                inputs.append(ProcessInfo.processInfo.operatingSystemVersionString)
                report(layer.symbol!, CGRect(origin: .zero, size: symbol.size), symbol.size.height)
                return Element(layer: layer, height: symbol.size.height, content: .symbol(symbol))
            case .text:
                let (words, text) = try typeset(layer, path), align = layer.align ?? .left, width = text.width
                // The same words can break and look different in another language.
                inputs += [words, "language \(locale)"]
                // In a row it is as wide as its words.
                if let line, line.tops == nil { layer.width = width }
                center(text.height)
                raise(text.height)
                let left = text.widths.indices.map { text.inset($0, align, in: layer.width) }.min() ?? 0
                report(Typeset.parts(words).map(\.text).joined(), CGRect(x: left, y: 0, width: width, height: text.height), text.height,
                       .init(lines: text.texts, size: text.size, scale: text.scale))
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

    /// One without a height is drawn at its width.
    private func image(_ layer: Layer, _ path: String) throws -> (content: Element.Content, height: Double) {
        try keep(path, "\(layer.width) \(layer.height ?? 0)") { try art(layer, path) }
    }

    private func symbol(_ layer: Layer, _ path: String) throws -> SymbolArt {
        try keep(path, "\(layer.width) \(layer.height ?? 0)") { try SymbolArt(layer, setFile, "\(slidePath).\(path)") }
    }

    private static func height(_ layer: Layer, _ shown: Shown) -> Double { layer.height ?? layer.width * Double(shown.size[1]) / Double(shown.size[0]) }
    private static func height(_ layer: Layer, _ frame: Frame) -> Double { layer.width * Double(frame.image.height) / Double(frame.image.width) }

    /// The frame of a device layer.
    private func frame(_ layer: Layer, _ shown: Shown, _ path: String) throws -> (frame: Frame, fingerprint: String) {
        let device = layer.device ?? set.device, own = project.config.devices[device]?.frame
        let place = layer.frame == nil && own != nil ? (Project.configPath, "devices.\(device).frame") : (setFile, "\(slidePath).\(path).frame")
        var edge: Paint?
        if case .color(let paint)? = layer.fill { edge = paint }
        return try frames.get(layer.frame ?? own ?? "simple", for: shown.size, edge: edge, radius: layer.radius, at: place)
    }

    /// The 3D device of a model layer. Nil as a picture while measuring a recording.
    private func model(_ layer: Layer, _ shown: Shown, _ path: String) throws -> (shot: ModelShot?, height: Double, fingerprint: String) {
        let (model, stand) = try models.get(layer, for: shown.size, file: setFile, field: "\(slidePath).\(path)")
        let front = time == nil ? nil : models.front(layer.model!, stand)
        guard let image = shown.image else { return (nil, front!.height(layer.width), model.fingerprint) }
        // Drawn again only when the device or its screen changes, not when it moves across the slide.
        let look = [layer.width, layer.turn ?? 0, layer.tilt ?? 0, layer.ground ?? -1]
        let shot = keep(path + " stood", "\(shown.key) \(look)") { ModelShot(model: model, stand: stand, layer: layer, capture: image, front: front) }
        return (shot, shot.height, model.fingerprint)
    }

    /// What a layer shows of a capture.
    private struct Shown {
        /// Of the part that shows, in the capture's pixels.
        var size: [Int]
        var name: String
        var crop: Layout.Crop?
        /// Nil while measuring a recording.
        var image: CGImage?
        /// Another one for every picture.
        var key = ""
    }

    /// - whole: the layer as it is written, with where its recording starts.
    private func capture(_ whole: Layer, _ layer: Layer, _ path: String) throws -> Shown {
        let place = compose.place(layer, set), file = "\(locale)/\(place)"
        guard let entry = captures[file], let recording = entry.recording else { return try keep(path) { try still(layer, path) } }
        // Its sound and its taps are its language's own.
        inputs += [entry.pixels, "language \(locale)"]
        let all = CGRect(x: 0, y: 0, width: entry.width, height: entry.height)
        var part = all
        if let crop = layer.crop {
            let wanted = CGRect(x: crop[0], y: crop[1], width: crop[2], height: crop[3])
            if !all.contains(wanted) { problem("the crop goes outside the \(entry.width)x\(entry.height) recording", "\(path).crop", "Move or shrink it.") }
            part = wanted.intersection(all).integral
            if part.isEmpty { part = all }
        }
        var shown = Shown(size: [Int(part.width), Int(part.height)], name: file)
        guard !measures, let time else { return shown }
        let movie = try keep(path + " movie") { try Movie.Frames(project.raw.appending(path: file)) }
        let moment = Self.moment(whole, in: recording, at: time)
        try movie.go(to: moment)
        let dots = whole.taps == true ? TapDots(taps: recording.taps, scale: recording.scale) : nil, dotted = dots?.shows(at: moment) == true
        let image = try movie.image(draw: dotted ? { dots?.draw(on: $0, at: moment) } : nil)
        shown.image = part == all ? image : image.cropping(to: part) ?? image
        shown.key = dotted ? "\(movie.number) \(moment)" : "\(movie.number)"
        moments.append("\(path) \(moment)")
        looks.append("\(path) \(shown.key)")
        return shown
    }

    /// Where a layer's recording is at a moment of the slide. Its last frame stays.
    static func moment(_ layer: Layer, in recording: RawManifest.Recording, at time: Double) -> Double {
        max(0, min((layer.from ?? 0) + time - (layer.start ?? 0), recording.duration - 1 / Double(Movie.rate)))
    }

    private func still(_ layer: Layer, _ path: String) throws -> Shown {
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
                throw MontraError.noPart(part, in: entry, of: project.config, file: setFile, field: "\(field).part")
            }
            inputs.append("\(box)")
            if let warning = entry.warning(ofPart: part) { warnings.append("\(path): \(warning)") }
            return Shown(size: [cropped.width, cropped.height], name: "\(file) (\(part))", image: cropped)
        }
        let all = Shown(size: [image.width, image.height], name: file, crop: report, image: image)
        guard let crop = layer.crop else { return all }
        let wanted = CGRect(x: crop[0], y: crop[1], width: crop[2], height: crop[3])
        let part = wanted.intersection(whole)
        if !whole.contains(wanted) {
            problem("the crop goes outside the \(image.width)x\(image.height) capture", "\(path).crop", "Move or shrink it.")
        }
        guard !part.isEmpty, let cropped = image.cropping(to: part) else { return all }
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
        return Shown(size: [cropped.width, cropped.height], name: file, crop: report, image: cropped)
    }

    private func art(_ layer: Layer, _ path: String) throws -> (Element.Content, Double) {
        let src = layer.source(locale), file = project.screenshots.appending(path: src)
        guard var data = try? Data(contentsOf: file) else {
            throw MontraError.noImage(layer, locale, "\(slidePath).\(path)")
        }
        try LFS.check(file, as: "screenshots/\(src)", field: "\(slidePath).\(path).src")
        inputs.append(Fingerprint.of(data))
        guard file.pathExtension.lowercased() == "svg" else {
            guard let image = Self.load(file) else { throw unreadable(layer, path) }
            return (.picture(image), layer.height ?? layer.width * Double(image.height) / Double(image.width))
        }
        // macOS draws nothing for a CSS variable, so use the fallback written beside it.
        data = Data(String(decoding: data, as: UTF8.self).replacing(/var\(--[\w-]+,\s*([^()]+)\)/) { $0.1 }.utf8)
        guard let picture = NSImage(data: data)?.representations.first, picture.size.width > 0 else { throw unreadable(layer, path) }
        // Not made into a picture here, so that it is sharp however it is scaled and turned.
        return (.svg(picture), layer.height ?? layer.width * picture.size.height / picture.size.width)
    }

    private func unreadable(_ layer: Layer, _ path: String) -> MontraError {
        MontraError(.badConfig, "not an image macOS can read", file: "screenshots/\(layer.source(locale))", field: "\(slidePath).\(path).src", fix: "Use PNG, JPEG, HEIC or SVG.")
    }

    private static func load(_ file: URL) -> CGImage? {
        CGImageSourceCreateWithURL(file as CFURL, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }
    }

    /// What is wrong with a slide of a video, and what decides how it looks. Looks at it every tenth of a second, without drawing.
    struct Measured { var problems: [(at: Double, problem: MontraError)] = []; var warnings: [String] = []; var inputs: [String] = [] }

    func measure() throws -> Measured {
        let duration = slide.duration!, last = duration - 1 / Double(set.framesPerSecond), step = 0.1
        let canvas = Layout.Box(x: 0, y: 0, width: Double(set.canvas[0]), height: Double(set.canvas[1]))
        var measured = Measured(), known: Set<String> = [], told: Set<String> = []
        func add(_ found: [MontraError], at time: Double) {
            // The same thing a moment later, some pixels further.
            for problem in found where told.insert("\(problem.field ?? "") \(problem.message.replacing(/[0-9]+/, with: ""))").inserted { measured.problems.append((time, problem)) }
        }
        let times = Array(stride(from: 0, to: last, by: step)) + [last]
        let made = try times.map { time in
            let made = try build(at: time, measuring: true)
            for input in made.inputs where known.insert(input).inserted { measured.inputs.append(input) }
            for warning in made.report.warnings where told.insert(warning).inserted { measured.warnings.append(warning) }
            add(made.report.problems, at: time)
            return made
        }
        var seen: [String: Double] = [:], read: [String: Double] = [:], layers: [String: Layout.Layer] = [:]
        for (index, now) in made.enumerated() {
            let near = Dictionary(uniqueKeysWithValues: made[index + 1 < made.count ? index + 1 : max(0, index - 1)].report.layers.map { ($0.path, $0.box) })
            let settled = now.report.layers.filter { layer in
                layers[layer.path] = layer
                guard now.shares[layer.path] ?? 1 >= 0.5, canvas.overlaps(layer.box) else { return false }
                let time = index + 1 < times.count ? times[index + 1] - times[index] : 1 / Double(set.framesPerSecond)
                seen[layer.path, default: 0] += time
                if canvas.contains(layer.box) { read[layer.path, default: 0] += time }
                // One on its way may cross others and the edges. It is there once it hardly moves.
                guard let next = near[layer.path] else { return true }
                let moved = [next.x - layer.box.x, next.y - layer.box.y, next.x + next.width - layer.box.x - layer.box.width, next.y + next.height - layer.box.y - layer.box.height].map(abs).max()!
                return moved <= 0.01 * max(canvas.width, canvas.height)
            }
            (problems, time) = ([], times[index])
            checkLayout(settled)
            add(problems, at: times[index])
        }
        problems = []
        for (path, layer) in layers.sorted(by: { $0.key < $1.key }) {
            if seen[path] == nil {
                problem("this layer never shows (\(layer.shows))", path, "Move it in, let it show longer, or remove it.")
            } else if let text = layer.text {
                let words = text.lines.joined(separator: " "), needed = Self.reading(words), shown = read[path] ?? 0
                if shown == 0 { problem("the text is never entirely on the slide", path, "Move it in.") }
                else if shown + 0.05 < needed { measured.warnings.append("the text of \(path) can be read for \(Self.seconds(shown)), and takes about \(Self.seconds(needed))") }
            }
        }
        for (path, layer) in recordings(slide.layers, "layers") {
            guard let recording = captures["\(locale)/\(compose.place(layer, set))"]?.recording else { continue }
            let long = Self.seconds(recording.duration)
            if (layer.from ?? 0) >= recording.duration {
                problem("the recording is only \(long) long", "\(path).from", "Start earlier.")
            } else if case let missing = (layer.from ?? 0) + (layer.end ?? duration) - (layer.start ?? 0) - recording.duration, missing > 0.05 {
                measured.warnings.append("the recording in \(path) ends \(Self.seconds(missing)) before the layer does, and its last frame stays; it is \(long) long")
            }
            if layer.isHeard, recording.sound == nil {
                measured.warnings.append("\(layer.screen!) in \(path) is silent: it was recorded without sound. Only what the app plays with AVAudioEngine is recorded, not AVAudioPlayer or system sounds")
            }
        }
        add(problems, at: 0)
        return measured
    }

    static func seconds(_ time: Double) -> String { String(format: "%.1f s", time) }

    /// About how long a text takes to read: 15 letters a second, or 6 characters of Japanese, Chinese or Korean, and never less than a second.
    static func reading(_ text: String) -> Double {
        let dense = text.unicodeScalars.count { (0x2E80...0x9FFF).contains($0.value) || (0xAC00...0xD7AF).contains($0.value) || (0xF900...0xFAFF).contains($0.value) || (0x20000...0x3FFFF).contains($0.value) }
        return max(1, Double(dense) / 6 + Double(text.count - min(dense, text.count)) / 15)
    }

    /// The layers that show a recording, also those in groups.
    func recordings(_ layers: [Layer], _ path: String) -> [(path: String, layer: Layer)] {
        layers.enumerated().flatMap { index, layer in
            let path = "\(path).\(index)"
            return (layer.showsScreen && project.config.screens[layer.screen!]?.record != nil ? [(path, layer)] : []) + recordings(layer.layers ?? [], path + ".layers")
        }
    }

    /// Reads the report, not the design, so it works on any slide.
    /// - layers: a video leaves out the ones that are on their way.
    private func checkLayout(_ layers: [Layout.Layer]) {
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
