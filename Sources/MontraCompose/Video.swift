import CoreVideo
import Foundation
import MontraCore

/// A set whose slides have a `duration`: a few of their frames as images, and the video itself when it is asked for.
extension Compose {
    func video(_ builders: [SlideBuilder], into layout: inout Layout, before: Layout?, tool: String, draws: Bool, studio: () throws -> Studio, _ result: inout ComposeResult) throws {
        guard let set = builders.first?.set else { return }
        let (locale, name) = (layout.locale, layout.set), folder = project.out.appending(path: "\(locale)/\(name)"), place = "\(locale)/\(name)"
        let file = folder.appending(path: "\(name).mp4"), rate = set.framesPerSecond
        var inputs: [String] = [], isWhole = true
        for (index, builder) in builders.enumerated() {
            let slide = builder.slide, moments = slide.moments(rate: rate)
            func image(_ time: Double) -> String { String(format: "%02d-%@-%.2fs.png", index + 1, slide.id, time) }
            let missing = try builder.missing()
            guard missing.isEmpty else {
                // An image from before would look finished.
                for time in moments { try? FileManager.default.removeItem(at: folder.appending(path: image(time))) }
                layout.slides.append(.init(id: slide.id, file: image(moments[0]), layers: [], problems: missing, warnings: [], moment: .init(slide: index, seconds: moments[0])))
                result.problems += missing
                isWhole = false
                continue
            }
            let measured = try builder.measure()
            inputs += [String(decoding: try JSON.encoder().encode(slide), as: UTF8.self)] + measured.inputs
            result.problems += measured.problems.map(\.problem)
            result.warnings += measured.warnings.map { "\(place)/\(slide.id): \($0)" }
            if !measured.problems.isEmpty { isWhole = false }
            let first = layout.slides.count
            for time in moments {
                var made = try builder.build(file: image(time), at: time)
                (made.report.problems, made.report.warnings) = ([], [])
                made.report.moment = .init(slide: index, seconds: time)
                try draw(made, slide, canvas: set.canvas, to: folder, place, tool: tool, locale: locale, studio: studio, &result)
                layout.slides.append(made.report)
            }
            // Each problem goes with the image closest to when it shows.
            for (at, problem) in measured.problems {
                let nearest = moments.indices.min { abs(moments[$0] - at) < abs(moments[$1] - at) }!
                layout.slides[first + nearest].problems.append(problem)
            }
            layout.slides[first].warnings = measured.warnings
        }

        result.warnings += set.videoWarnings.map { "\(place): \($0)" }
        // It gets a silent track where nothing is heard.
        if set.isPreview { inputs.append("preview") }
        let timing = set.timing
        var music: Sound?
        if let given = set.music, !set.isMuted {
            let source = try self.music(given, name), sound = try Sound(source)
            inputs += [String(decoding: try JSON.encoder().encode(given), as: UTF8.self), Fingerprint.of(try Data(contentsOf: source))]
            music = sound
            let left = sound.duration - (given.from ?? 0)
            if left <= 0 {
                let problem = MontraError(.checkFailed, "\(place): the music is only \(SlideBuilder.seconds(sound.duration)) long", file: "screenshots/sets/\(name).json", field: "music.from", fix: "Start earlier.")
                result.problems.append(problem)
                layout.slides[0].problems.append(problem)
                isWhole = false
            } else if left + 0.05 < timing.duration {
                result.warnings.append("\(place): the music ends \(SlideBuilder.seconds(timing.duration - left)) before the video does")
            }
        }
        // Without the language, which is among the inputs where it matters: a scene that is the same in all is drawn once, and is one file.
        let recipe = Fingerprint.of(Data(([tool, "video", "\(set.canvas) \(rate)"] + inputs).joined(separator: "\n").utf8))
        layout.video = .init(file: file.lastPathComponent, duration: timing.duration, rate: rate, recipe: recipe)
        let isThere = FileManager.default.fileExists(atPath: file.path)
        if isWhole, isThere, let before = before?.video, before.recipe == recipe {
            layout.video?.drawn = before.drawn
            result.videos.append(place)
            return
        }
        if isWhole, let earlier = store.recall(recipe, as: Filmed.self) {
            try store.clone(earlier.sha256, to: file)
            layout.video?.drawn = earlier.details.drawn
            result.videos.append(place)
            return
        }
        // One from before would look up to date.
        if isThere { try FileManager.default.removeItem(at: file) }
        guard draws, isWhole else { result.undrawn.append(place); return }

        let temporary = FileManager.default.temporaryDirectory.appending(path: "montra-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temporary) }
        let count = max(1, Int((timing.duration * Double(rate)).rounded()))
        let sound = set.isMuted ? nil : try mix(builders, set, music, starts: timing.starts, duration: Double(count) / Double(rate), locale: locale)
        try sound?.write(to: temporary.appending(path: "sound.wav"))
        let made = temporary.appending(path: "video.mp4")
        let drawn = try film(builders, set, starts: timing.starts, count: count, to: made, sound: sound == nil ? nil : temporary.appending(path: "sound.wav"), place, studio)
        let sha = try store.add(try Data(contentsOf: made, options: .alwaysMapped))
        try store.remember(recipe, sha256: sha, details: Filmed(place: place, drawn: drawn))
        try store.clone(sha, to: file)
        layout.video?.drawn = drawn
        result.videos.append(place)
        progress("done   \(place)/\(file.lastPathComponent), \(SlideBuilder.seconds(timing.duration))")
    }

    /// What the store keeps with a video.
    private struct Filmed: Codable { var place, drawn: String }

    /// Gives a hash of what was drawn.
    private func film(_ builders: [SlideBuilder], _ set: SlideSet, starts: [Double], count: Int, to file: URL, sound: URL?, _ place: String, _ studio: () throws -> Studio) throws -> String {
        let rate = Double(set.framesPerSecond)
        var last: (look: [String], pixels: CVPixelBuffer)?, told = Date.now
        // Lower, and a soft gradient gets steps at the edges of the blocks the encoder works in. At 1 it writes a profile that the store refuses.
        return try Movie.writeHashed(to: file, width: set.canvas[0], height: set.canvas[1], rate: set.framesPerSecond, count: count, sound: sound, quality: 0.99) { number, pool in
            if Date.now.timeIntervalSince(told) > 10 { told = .now; progress("draw   \(place), \(number) of \(count) frames") }
            let slides = Self.showing(set, starts, at: Double(number) / rate)
            let made = try slides.map { try builders[$0.index].build(at: $0.time) }
            // Where nothing changed, the frame before is right.
            let look = zip(slides, made).flatMap { ["\($0.index) \($0.share)"] + $1.inputs + $1.looks }
            if let last, last.look == look { return last.pixels }
            for shot in made.flatMap(\.shots) { try shot.render(in: studio) }
            guard let pixels = Movie.empty(from: pool) else { throw MontraError(.runFailed, "the frame could not be drawn", fix: "Free some memory, then run it again.") }
            try Draw.frame(on: pixels, canvas: set.canvas, zip(slides, made).map { (builders[$0.index].slide.background, $1.elements, $0.share) })
            last = (look, pixels)
            return pixels
        }
    }

    /// The slides to be seen at a moment of the video, bottom to top: where each is, and how much of it shows.
    static func showing(_ set: SlideSet, _ starts: [Double], at time: Double) -> [(index: Int, time: Double, share: Double)] {
        let slack = 1e-6
        let found: [(index: Int, time: Double, share: Double)] = set.slides.indices.compactMap { index in
            let own = time - starts[index]
            guard own >= -slack, own < set.slides[index].duration! - slack else { return nil }
            return (index, max(0, own), set.slides[index].fade.map { min(1, max(0, own / $0)) } ?? 1)
        }
        // The last frame can fall on the end.
        return found.isEmpty ? [(set.slides.count - 1, set.slides.last!.duration! - 1 / Double(set.framesPerSecond), 1)] : found
    }

    /// The recordings that have a volume, and the music. Without any, silence for a preview and nil for others.
    private func mix(_ builders: [SlideBuilder], _ set: SlideSet, _ music: Sound?, starts: [Double], duration: Double, locale: String) throws -> Sound? {
        var mix = Sound(seconds: duration), isHeard = false
        for (index, builder) in builders.enumerated() {
            let slide = builder.slide, long = slide.duration!, next = index + 1 < builders.count ? builders[index + 1].slide.fade ?? 0 : 0
            for (_, layer) in builder.recordings(slide.layers, "layers") where layer.isHeard {
                guard let path = builder.captures["\(locale)/\(place(layer, set))"]?.recording?.sound else { continue }
                let start = layer.start ?? 0, end = layer.end ?? long
                isHeard = true
                mix.add(try Sound(project.raw.appending(path: path)), at: starts[index] + start, from: layer.from ?? 0, seconds: end - start) { after in
                    let time = start + after
                    // Slides that fade into each other are heard as much as they are seen.
                    let coming = slide.fade.map { min(1, time / $0) } ?? 1, going = next > 0 ? min(1, max(0, (long - time) / next)) : 1
                    return layer.loudness(at: time) * coming * going
                }
            }
        }
        if let music, let given = set.music {
            isHeard = true
            let from = given.from ?? 0, seconds = min(duration, music.duration - from), volume = given.volume ?? 1
            let (fadeIn, fadeOut) = (given.fadeIn ?? 0, given.fadeOut ?? 1)
            mix.add(music, at: 0, from: from, seconds: seconds) { time in
                volume * (fadeIn > 0 ? min(1, time / fadeIn) : 1) * (fadeOut > 0 ? min(1, max(0, (seconds - time) / fadeOut)) : 1)
            }
        }
        // The store refuses a preview without a track.
        guard isHeard || set.isPreview else { return nil }
        mix.fit()
        return mix
    }
}
