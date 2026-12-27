import Accelerate
import CoreGraphics
import CoreVideo
import Foundation
import MontraCore

/// A recording in a frame, on a 3D device or with round corners, with nothing behind it: for a page, or another video tool.
extension Compose {
    /// It takes minutes, so the store keeps it, and its first frame.
    func clip(_ item: Exported, _ entry: RawManifest.Image, _ recording: RawManifest.Recording, _ field: String, _ frames: Frames, _ models: Models, _ tool: String,
              _ studio: () throws -> Studio) throws -> [(path: String, data: Data)] {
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
        var kept: CGRect?
        /// The picture of a moment; nil when it is the one before.
        var last: String?
        func picture(_ number: Int) throws -> CGImage? {
            let time = Double(number) / rate
            try movie.go(to: time)
            let dotted = dots?.shows(at: time) == true, key = dotted ? "\(movie.number) \(time)" : "\(movie.number)"
            if key == last { return nil }
            last = key
            let screen = try movie.image(draw: dotted ? { dots?.draw(on: $0, at: time) } : nil)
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

    /// Before minutes of drawing.
    private func canWriteWebM(_ field: String) throws {
        let found = try commands.run(["ffmpeg", "-hide_banner", "-encoders"], in: nil, timeout: 60)
        guard found.status == 0, found.output.contains("libvpx-vp9") else {
            throw MontraError(.missing, found.status == 127 ? "`ffmpeg` isn't installed, and a .webm needs it" : "this `ffmpeg` can't write VP9", file: Project.configPath, field: "\(field).to",
                              fix: "Run `brew install ffmpeg`, or end \"to\" in .mov.")
        }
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

    /// - edge: worked out for the first frame, and right for the others: the outline of a clip doesn't move.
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
