import Accelerate
import CoreGraphics
import CoreVideo
import Foundation
import MontraCore

/// A recording in a frame, on a 3D device or with round corners, with nothing behind it: for a page, or another video tool.
extension Compose {
    /// It takes minutes, so the store keeps it, and its first frame.
    func clip(_ item: Exported, _ entry: RawManifest.Image, _ recording: RawManifest.Recording, _ field: String, _ frames: Frames, _ models: Models, _ tool: String,
              _ studio: () throws -> Studio, warn: (String) -> Void) throws -> [(path: String, data: Data)] {
        let export = item.export, size = [entry.width, entry.height], source = project.raw.appending(path: entry.path)
        let sound = export.sound == true ? recording.sound.map { project.raw.appending(path: $0) } : nil
        let dots = export.taps == true && !recording.taps.isEmpty ? TapDots(taps: recording.taps, scale: recording.scale) : nil
        var look = export
        // Where it goes doesn't change how it looks.
        (look.to, look.screens, look.devices, look.locales, look.appearances, look.poster) = (URL(filePath: export.to).pathExtension, [], nil, nil, nil, nil)
        var inputs = [tool, "clip", String(decoding: try JSON.encoder().encode(look), as: UTF8.self), entry.sha256, ProcessInfo.processInfo.operatingSystemVersionString,
                      try sound.map { Fingerprint.of(try Data(contentsOf: $0)) } ?? "", dots == nil ? "" : String(decoding: try JSON.encoder().encode(recording.taps), as: UTF8.self)]
        let device = export.model == nil ? nil : try models.get(export.layer, for: size, file: Project.configPath, field: field)
        if let device { inputs.append(device.model.fingerprint) }
        var walk: Walk?
        if let device, export.motion != nil {
            let front = models.front(export.model!, device.stand), height = front.height(export.width!), layer = try moving(item, height: height, seconds: recording.duration)
            // What the motions' files say, not only their names.
            inputs.append(String(decoding: try JSON.encoder().encode(layer), as: UTF8.self))
            if let warning = Self.seam(item, layer, recording.duration) { warn(warning) }
            walk = Walk(layer: layer, height: height, model: device.model, stand: device.stand, front: front, canvas: export.canvas)
        }
        if let wanted = export.frame { inputs.append(try frame(wanted, for: size, device: item.device, field: field, frames).fingerprint) }
        let recipe = Fingerprint.of(Data(inputs.joined(separator: "\n").utf8)), first = Fingerprint.of(Data((recipe + " poster").utf8))
        func made(_ clip: String, _ poster: String) throws -> [(path: String, data: Data)] {
            // A ProRes clip can be larger than what is free in memory.
            try [(item.to, Data(contentsOf: store.blob(clip), options: .alwaysMapped))] + (item.poster.map { [($0, try store.read(poster))] } ?? [])
        }
        if let clip = store.recall(recipe, as: String.self), let poster = store.recall(first, as: String.self) { return try made(clip.sha256, poster.sha256) }

        let isWebM = export.to.hasSuffix(".webm"), kind: Movie.Kind = export.codec == .hevc ? .hevcAlpha : .proRes
        if isWebM { try canWriteWebM(field) }
        let folder = FileManager.default.temporaryDirectory.appending(path: "montra-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        let movie = try Movie.Frames(source), rate = Double(Movie.rate), count = max(1, Int((recording.duration * rate).rounded()))
        try movie.go(to: 0)
        if walk != nil { try walk!.measure(count, rate, movie.image(), field) }
        var kept: CGRect?
        /// The picture of a moment; nil when it is the one before.
        var last: String?
        func picture(_ number: Int) throws -> CGImage? {
            let time = Double(number) / rate
            try movie.go(to: time)
            let dotted = dots?.shows(at: time) == true, shown = dotted ? "\(movie.number) \(time)" : "\(movie.number)"
            let key = try walk?.key(time, shown) ?? shown
            if key == last { return nil }
            last = key
            let screen = try movie.image(draw: dotted ? { dots?.draw(on: $0, at: time) } : nil)
            if walk != nil { return try walk!.picture(time, screen, shown, studio) }
            guard let device else { return try dress(screen, export, device: item.device, field: field, frames) }
            let shot = ModelShot(model: device.model, stand: device.stand, layer: export.layer, capture: screen)
            try shot.render(in: studio)
            // Only the screen changes, so what is cut off stays the same.
            guard let image = shot.image, let box = kept ?? Picture.drawn(image), let cut = image.cropping(to: box) else { throw Studio.failed }
            kept = box
            return cut
        }
        guard let start = try picture(0), let poster = Picture.png(start) else { throw MontraError(.runFailed, "\(entry.path) could not be drawn", fix: "Record it again.") }
        // Neither HEVC nor VP9 takes odd sizes here. The pixel more is see-through.
        let width = start.width + start.width % 2, height = start.height + start.height % 2
        let file = folder.appending(path: "clip.mov")
        var pixels: CVPixelBuffer?, edge: [Straight.Copy]?, told = Date.now
        try Movie.write(to: file, width: width, height: height, rate: Movie.rate, count: count, sound: isWebM ? nil : sound, kind: kind) { number, pool in
            if Date.now.timeIntervalSince(told) > 10 { told = .now; progress("draw   \(item.to), \(number) of \(count) frames") }
            let image = number == 0 ? start : try picture(number)
            if image == nil, let pixels { return pixels }
            guard let image, let made = Movie.empty(from: pool), Straight.draw(image, on: made) else { throw MontraError(.runFailed, "the frame could not be drawn", fix: "Free some memory, then run it again.") }
            // The outline of a device that moves is another one each time.
            if walk != nil { edge = nil }
            if kind == .proRes { Straight.make(made, &edge) }
            pixels = made
            return made
        }
        var done = file
        if isWebM {
            done = folder.appending(path: "clip.webm")
            progress("write  \(item.to) with ffmpeg")
            try commands.check(["ffmpeg", "-v", "error", "-nostdin", "-y", "-i", file.path] + (sound.map { ["-i", $0.path, "-map", "0:v", "-map", "1:a", "-c:a", "libopus", "-b:a", "192k"] } ?? [])
                + ["-c:v", "libvpx-vp9", "-pix_fmt", "yuva420p", "-crf", "24", "-b:v", "0", "-row-mt", "1", "-cpu-used", "3", "-g", "\(Movie.rate * 2)", done.path],
                               timeout: 7200, fix: "Correct what it says, or end \"to\" in .mov.")
        }
        let (clip, still) = (try store.add(try Data(contentsOf: done, options: .alwaysMapped)), try store.add(poster))
        try store.remember(recipe, sha256: clip, details: item.to)
        try store.remember(first, sha256: still, details: item.to)
        progress("done   \(item.to)")
        return try made(clip, still)
    }

    /// The device of an export with a motion, as a layer in the middle of its canvas. Without a canvas its place is from its own corner.
    /// - height: of the device facing the camera.
    /// - seconds: of the recording; nil before there is one.
    /// - report: gets each error. Without it, the first is thrown.
    func moving(_ item: Exported, height: Double, seconds: Double?, report: ((any Error) -> Void)? = nil) throws -> Layer {
        let export = item.export, field = "exports.\(item.name)", given = export.motion!
        /// Errors in the motions are those of a set with nothing but this device.
        func here(_ error: any Error) -> any Error {
            guard var error = error as? MontraError, let inside = error.field, inside.hasPrefix("slides.0.layers.0.motion") else { return error }
            (error.file, error.field) = (Project.configPath, field + inside.dropFirst("slides.0.layers.0".count))
            return error
        }
        var layer = export.layer
        layer.height = height
        if let canvas = export.canvas { (layer.x, layer.y) = (((Double(canvas[0]) - layer.width) / 2).rounded(), ((Double(canvas[1]) - height) / 2).rounded()) }
        do {
            struct Moves: Codable { var motion: LayerMotions }
            layer.motion = try Strict.decode(Moves.self, from: JSON.encoder().encode(["motion": given]), file: Project.configPath, prefix: field).motion
            // Before there is a recording, as long as they take.
            let needs = layer.motion!.list.map { motion -> Double in
                guard let found = try? motions.load(motion.name, at: ("", "")) else { return 0 }
                var motion = motion
                motion.put(.init(motion: found, canvas: [1, 1], begins: 0, shows: 0))
                return motion.needs
            }.max() ?? 0
            let slide = SlideSet.Slide(id: item.name, duration: max(seconds ?? needs, 0.1), background: try JSON.decoder().decode(Fill.self, from: Data("\"#000000\"".utf8)), layers: [layer])
            let set = SlideSet(canvas: export.canvas ?? [1, 1], device: item.device, rate: Movie.rate, slides: [slide])
            do { layer = try moved(set, item.name, report: report.map { report in { report(here($0)) } }).slides[0].layers[0] } catch { throw here(error) }
            if export.canvas == nil, let motion = layer.motion?.list.first(where: { $0.place!.motion.keys.x != nil || $0.place!.motion.keys.y != nil || $0.place!.motion.uses("x") || $0.place!.motion.uses("y") }) {
                throw MontraError(.badConfig, "\"\(motion.name)\" goes by places on a canvas, and this clip has none", file: Project.configPath, field: "\(field).canvas",
                                  fix: "Add \"canvas\", the clip's size in pixels, such as [1080, 1920], or use a motion that only turns, grows or fades.")
            }
        } catch { if let report { report(error) } else { throw error } }
        return layer
    }

    /// Pages play clips over and over.
    static func seam(_ item: Exported, _ layer: Layer, _ seconds: Double) -> String? {
        let ending = layer.motion?.list.first { motion in
            let rounds = motion.rounds(in: seconds)
            // Less than a frame can't be seen.
            return motion.isEndless && abs(rounds - rounds.rounded()) * motion.length > 1 / Double(Movie.rate)
        }
        return ending.map { String(format: "%@ would jump where it starts again: \"%@\" goes around %.2f times in its %.2f seconds. Give the motion another \"duration\" if the clip is to be repeated", item.to, $0.name, $0.rounds(in: seconds), seconds) }
    }

    /// Before minutes of drawing.
    private func canWriteWebM(_ field: String) throws {
        let found = try commands.run(["ffmpeg", "-hide_banner", "-encoders"], in: nil, timeout: 60)
        guard found.status == 0, found.output.contains("libvpx-vp9") else {
            throw MontraError(.missing, found.status == 127 ? "`ffmpeg` isn't installed, and a .webm needs it" : "this `ffmpeg` can't write VP9", file: Project.configPath, field: "\(field).to",
                              fix: "Run `brew install ffmpeg`, or end \"to\" in .mov.")
        }
    }
}

/// The way of a device through its clip.
private struct Walk {
    let layer: Layer, height: Double, model: Model, stand: Model.Stand, front: ModelShot.Front, canvas: [Int]?
    /// What the clip shows, in the canvas's pixels.
    private var box = CGRect.null
    private var shot: (key: String, shot: ModelShot)?

    init(layer: Layer, height: Double, model: Model, stand: Model.Stand, front: ModelShot.Front, canvas: [Int]?) {
        (self.layer, self.height, self.model, self.stand, self.front, self.canvas) = (layer, height, model, stand, front, canvas)
    }

    private func shot(_ now: Layer, _ screen: CGImage) -> ModelShot { ModelShot(model: model, stand: stand, layer: now, capture: screen, front: front) }
    private static func look(_ now: Layer) -> String { "\(now.turn ?? 0) \(now.tilt ?? 0)" }
    /// Where the picture of it is on the canvas, with its shadow.
    private func place(_ now: Layer, _ frame: CGRect) -> CGRect {
        guard now.opacity ?? 1 > 0, now.scale ?? 1 > 0 else { return .null }
        return frame.applying(CGAffineTransform(translationX: -now.width / 2, y: -height / 2)
            .concatenating(CGAffineTransform(scaleX: now.scale ?? 1, y: now.scale ?? 1))
            .concatenating(CGAffineTransform(rotationAngle: (now.rotate ?? 0) * .pi / 180))
            .concatenating(CGAffineTransform(translationX: (now.x ?? 0) + now.width / 2, y: (now.y ?? 0) + height / 2)))
    }

    /// Without a canvas the clip has room for every frame, which is known without drawing any.
    mutating func measure(_ count: Int, _ rate: Double, _ screen: CGImage, _ field: String) throws {
        if let canvas { box = CGRect(x: 0, y: 0, width: canvas[0], height: canvas[1]); return }
        var frames: [String: CGRect] = [:]
        for number in 0..<count {
            guard let now = layer.at(Double(number) / rate) else { continue }
            let look = Self.look(now), frame = frames[look] ?? shot(now, screen).frame
            frames[look] = frame
            box = box.union(place(now, frame))
        }
        guard !box.isNull else { throw MontraError(.badConfig, "the device can never be seen", file: Project.configPath, field: "\(field).motion", fix: "Use another motion, or other settings.") }
        box = box.integral
        guard box.width <= Double(Config.Export.largest), box.height <= Double(Config.Export.largest) else {
            throw MontraError(.badConfig, "the clip would be \(Int(box.width))x\(Int(box.height)), and \(Config.Export.largest) is the most", file: Project.configPath, field: "\(field).width",
                              fix: "Make it narrower, use a motion that grows less, or give the clip a \"canvas\".")
        }
    }

    /// The same for frames that look the same.
    func key(_ time: Double, _ shown: String) throws -> String {
        guard var now = layer.at(time) else { return "" }
        now.motion = nil
        return shown + String(decoding: try JSON.encoder().encode(now), as: UTF8.self)
    }

    mutating func picture(_ time: Double, _ screen: CGImage, _ shown: String, _ studio: () throws -> Studio) throws -> CGImage {
        let now = layer.at(time)!, key = shown + " " + Self.look(now)
        // Only its place changed.
        let shot = self.shot?.key == key ? self.shot!.shot : shot(now, screen)
        self.shot = (key, shot)
        // Drawing it takes long, and before it comes in there is nothing to see.
        if place(now, shot.frame).intersects(box) { try shot.render(in: studio) }
        guard let image = Draw.clear(box, Element(layer: now, height: height, content: .model(shot))) else { throw MontraError(.runFailed, "the frame could not be drawn", fix: "Free some memory, then run it again.") }
        return image
    }
}

/// Alpha as ProRes and VP9 have it: colours that don't get darker where they are see-through. Core Graphics draws the other kind.
enum Straight {
    /// From one pixel to another, by number.
    struct Copy { var from, to: Int32 }

    /// At the top left, on nothing.
    static func draw(_ image: CGImage, on pixels: CVPixelBuffer) -> Bool {
        CVPixelBufferLockBaseAddress(pixels, [])
        defer { CVPixelBufferUnlockBaseAddress(pixels, []) }
        let (width, height) = (CVPixelBufferGetWidth(pixels), CVPixelBufferGetHeight(pixels))
        guard let context = CGContext(data: CVPixelBufferGetBaseAddress(pixels), width: width, height: height, bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(pixels),
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return false }
        context.clear(CGRect(x: 0, y: 0, width: width, height: height))
        context.draw(image, in: CGRect(x: 0, y: height - image.height, width: image.width, height: image.height))
        return true
    }

    /// - edge: worked out when it is nil, and right for as long as the outline doesn't move.
    static func make(_ pixels: CVPixelBuffer, _ edge: inout [Copy]?) {
        CVPixelBufferLockBaseAddress(pixels, [])
        defer { CVPixelBufferUnlockBaseAddress(pixels, []) }
        let (width, height, row) = (CVPixelBufferGetWidth(pixels), CVPixelBufferGetHeight(pixels), CVPixelBufferGetBytesPerRow(pixels)), base = CVPixelBufferGetBaseAddress(pixels)!
        // It wants alpha last, whatever the order of the others.
        var buffer = vImage_Buffer(data: base, height: vImagePixelCount(height), width: vImagePixelCount(width), rowBytes: row)
        vImageUnpremultiplyData_RGBA8888(&buffer, &buffer, vImage_Flags(kvImageNoFlags))
        let values = base.assumingMemoryBound(to: UInt32.self), across = row / 4
        if edge == nil { edge = around(width, height) { values[$1 * across + $0] >> 24 > 0 }.map { Copy(from: Int32(Int($0.from) / width * across + Int($0.from) % width), to: Int32(Int($0.to) / width * across + Int($0.to) % width)) } }
        for copy in edge! { values[Int(copy.to)] = values[Int(copy.from)] & 0x00FF_FFFF }
        CVBufferSetAttachment(pixels, kCVImageBufferAlphaChannelModeKey, kCVImageBufferAlphaChannelMode_StraightAlpha, .shouldPropagate)
    }

    /// The see-through pixels up to 8 from what is drawn, and where each gets its colour. Videos mix the colours of neighbours,
    /// so black ones there would show as a dark line.
    static func around(_ width: Int, _ height: Int, isDrawn: (Int, Int) -> Bool) -> [Copy] {
        var source = [Int32](repeating: -1, count: width * height), ring: [Int32] = [], found: [Copy] = []
        for y in 0..<height { for x in 0..<width where isDrawn(x, y) { source[y * width + x] = Int32(y * width + x) } }
        func spread(_ index: Int32) {
            let (x, y) = (Int(index) % width, Int(index) / width)
            for (dx, dy) in [(-1, 0), (1, 0), (0, -1), (0, 1)] where (0..<width).contains(x + dx) && (0..<height).contains(y + dy) {
                let next = (y + dy) * width + x + dx
                guard source[next] < 0 else { continue }
                source[next] = source[Int(index)]
                ring.append(Int32(next))
                found.append(Copy(from: source[next], to: Int32(next)))
            }
        }
        // Only those with an empty neighbour have something to do.
        let drawn = source
        for index in drawn where index >= 0 { spread(index) }
        for _ in 1..<8 {
            let before = ring
            ring = []
            before.forEach(spread)
        }
        return found
    }
}
