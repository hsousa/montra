import AVFoundation
import CoreGraphics
import Foundation
import Testing
@testable import MontraCompose
@testable import MontraCore
@testable import MontraPublish
@testable import MontraReview

private func near(_ one: Double, _ other: Double, _ by: Double = 0.001) -> Bool { abs(one - other) < by }

/// A point of an image, from its top left: red, green, blue.
private func color(_ image: CGImage, _ x: Int, _ y: Int) -> [Int] {
    var pixel = [UInt8](repeating: 0, count: 4)
    let context = CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    context.draw(image, in: CGRect(x: -x, y: y - image.height + 1, width: image.width, height: image.height))
    return pixel.prefix(3).map(Int.init)
}
private func close(_ one: [Int], _ other: [Int], _ by: Int = 6) -> Bool { zip(one, other).allSatisfy { abs($0 - $1) <= by } }

/// Red for a second and a half, then blue for one, with a fade of half a second. A white square crosses the first.
private let clip = ##"""
{ "canvas": [200, 400], "device": "phone", "locales": ["en"],
  "slides": [
    { "id": "one", "duration": 1.5, "background": "#C03020", "layers": [
      { "type": "shape", "x": [[0, -60], [1, 100]], "y": 300, "width": 50, "height": 50, "fill": "#FFFFFF" },
      { "type": "text", "x": 10, "y": 20, "width": 180, "size": 20, "color": "#FFFFFF" } ] },
    { "id": "two", "duration": 1, "fade": 0.5, "background": "#2040C0", "layers": [ LAYER ] } ] }
"""##

@Suite struct MovingTests {
    private func layer(_ fields: String) throws -> Layer { try Strict.decode(Layer.self, from: Data(#"{ "type": "shape", "width": 10, \#(fields) }"#.utf8), file: "x") }

    @Test func goesFromKeyToKey() throws {
        let layer = try layer(#""x": [[1, 10], [2, 20], [4, 0, "easeOut"]], "rotate": 5"#)
        #expect([0, 1, 1.5, 2, 9].map { layer.at($0)?.x } == [10, 10, 15, 20, 0])
        // Seven eighths of the way when half the time is gone.
        #expect(try near(#require(layer.at(3)?.x), 2.5))
        #expect(layer.at(3)?.rotate == 5 && layer.at(3)?.$x == nil)
        #expect(near(Easing.easeIn(0.5), 0.125) && near(Easing.easeInOut(0.5), 0.5) && [Easing.linear, .easeIn, .easeOut, .easeInOut].allSatisfy { $0(0) == 0 && $0(1) == 1 })
    }

    @Test func showsBetweenStartAndEnd() throws {
        let layer = try layer(#""start": 1, "end": 3, "fade": 0.5, "opacity": 0.8"#)
        #expect(layer.at(0.9) == nil && layer.at(3) == nil)
        #expect(try near(#require(layer.at(1.25)?.opacity), 0.4) && layer.at(2)?.opacity == 0.8 && near(#require(layer.at(2.75)?.opacity), 0.4))
        #expect(try self.layer(#""end": 3, "fade": 0.5"#).at(0)?.opacity == nil)
    }

    @Test(arguments: [(#""x": [[1, 10], [1, 20]]"#, "keyframes need times"), (#""x": [[1]]"#, "not a keyframe"), (#""x": [[0, 1], [1, 2, "bounce"]]"#, "no easing"), (#""x": "a""#, "expected Double")])
    func saysWhatIsWrongWithKeys(_ fields: String, _ message: String) throws {
        let error = #expect(throws: MontraError.self) { try layer(fields) }
        #expect(error?.message.contains(message) == true)
        #expect(error?.field?.hasPrefix("x") == true)
    }
}

/// One at a time: reading and writing videos waits for threads that many tests at once would all hold.
@Suite(.serialized, .ownThreads) struct VideoTests {
    let root = scratch()
    private static let tour = Result {
        let file = scratch().appendingPathExtension("mp4")
        try movie((0..<120).map { Double($0) / 60 }.map { ($0, $0 < 0.499 ? 40 : $0 < 1.499 ? 126 : 220) }, to: file, width: 100, height: 200)
        return file
    }

    private func write(_ text: String, _ file: URL) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: file)
    }

    private let config = sample.replacing("\"home\": {}", with: #""home": {}, "tour": { "devices": ["phone"], "record": [{ "wait": 1 }] }"#)

    /// A project whose recording is dark for half a second, grey for one, then light for half, with a tone throughout.
    private func compose(_ layer: String = "", _ set: String = clip, copy: String = "Hello") throws -> Compose {
        let project = Project(root: root, config: try Project.parse(Data(config.utf8)))
        try write(set.replacing("LAYER", with: layer), project.screenshots.appending(path: "sets/clip.json"))
        for locale in ["en", "pt-BR"] { try write(#"{ "clip": { "one": "\#(copy)", "two": "\#(copy)" } }"#, project.screenshots.appending(path: "strings/\(locale).json")) }
        let path = "en/phone/light/tour.mp4", file = project.raw.appending(path: path)
        if !FileManager.default.fileExists(atPath: file.path) {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: Self.tour.get(), to: file)
            try tone(2).write(to: project.raw.appending(path: "en/phone/light/tour.wav"))
            try RawManifest(images: [.init(screen: "tour", locale: "en", device: "phone", appearance: .light, path: path, width: 100, height: 200, sha256: "m", pixels: "m", build: "", simulator: "",
                                           runtime: "", arguments: [], capturedAt: .now, recording: .init(duration: 2, taps: [.init(from: 1, to: 1.05, x: 50, y: 50)], scale: 1, sound: "en/phone/light/tour.wav", recipe: ""))]).save(to: project.raw)
        }
        return Compose(project: project, store: Store(root: root.appending(path: "store")))
    }

    private func tone(_ seconds: Double, _ level: Float = 0.5) -> Sound {
        var sound = Sound(seconds: seconds)
        for index in sound.left.indices { sound.left[index] = level * sin(Float(index) * 0.06); sound.right[index] = sound.left[index] }
        return sound
    }
    private func loud(_ sound: Sound, _ from: Double, _ to: Double) -> Float { sound.left[Int(from * Sound.rate)..<min(sound.left.count, Int(to * Sound.rate))].map(abs).max() ?? 0 }

    private var out: URL { root.appending(path: ".montra/out/en/clip") }
    private var file: URL { out.appending(path: "clip.mp4") }
    private var isDrawn: Bool { FileManager.default.fileExists(atPath: file.path) }
    private let square = ##"{ "type": "capture", "screen": "tour", "x": 50, "y": 100, "width": 100 }"##

    @Test func drawsAFewFramesThenTheWhole() throws {
        let compose = try compose(square)
        let first = try compose.run()
        #expect((first.composed, first.problems, first.undrawn, first.videos) == (6, [], ["en/clip"], []))
        #expect(!isDrawn)
        let layout = try #require(Layout.load(out))
        #expect(layout.slides.map(\.id) == ["one", "one", "one", "two", "two", "two"])
        #expect(layout.slides[1].moment == .init(slide: 0, seconds: 0.75) && layout.slides[1].file == "01-one-0.75s.png")
        #expect(layout.video?.duration == 2)
        // Not in the other language, and there is no video of slides.
        #expect(!FileManager.default.fileExists(atPath: root.appending(path: ".montra/out/pt-BR/clip").path))

        let second = try compose.run(videos: true)
        #expect((second.composed, second.reused, second.videos, second.undrawn) == (0, 6, ["en/clip"], []))
        let movie = try Movie(file)
        #expect((movie.width, movie.height, movie.times.count) == (200, 400, 60))
        #expect(near(movie.times[1], 1.0 / 30))
        // The square comes from outside. The colours are those of the images.
        #expect(close(color(try movie.image(at: 0), 25, 325), [0xC0, 0x30, 0x20]))
        #expect(close(color(try movie.image(at: 0.5), 40, 325), [255, 255, 255]))
        #expect(close(color(try movie.image(at: 0.5), 100, 325), [0xC0, 0x30, 0x20]))
        // Half-way through the fade, and after it.
        #expect(close(color(try movie.image(at: 1.25), 20, 380), [0x70, 0x38, 0x70], 8))
        #expect(close(color(try movie.image(at: 1.8), 20, 380), [0x20, 0x40, 0xC0]))

        #expect(try compose.run().videos == ["en/clip"])
        // One that is out of date goes. The store still has the one from before.
        #expect(try self.compose(square, copy: "Other").run().undrawn == ["en/clip"])
        #expect(!isDrawn)
        #expect(try self.compose(square).run().videos == ["en/clip"])
        #expect(isDrawn)
    }

    /// Answers for `ffmpeg`, and writes what it is asked for.
    private final class FakeFFmpeg: CommandRunner, @unchecked Sendable {
        var status: Int32 = 0, encoders = "libvpx-vp9", calls: [[String]] = []
        func run(_ command: [String], in folder: URL?, timeout: TimeInterval, stop: Stop?) throws -> CommandResult {
            calls.append(command)
            if command.contains("-i"), let to = command.last { try Data("webm".utf8).write(to: URL(filePath: to)) }
            return CommandResult(status: status, output: encoders)
        }
    }
    private func exporting(_ export: String) throws -> Compose {
        var compose = try compose()
        compose.project.config = try Project.parse(Data(config.replacing("\"capture\"", with: #""exports": { "clip": { "screens": ["tour"], \#(export) } }, "capture""#).utf8))
        return compose
    }
    /// The first frame's points: red, green, blue and alpha, as they are in the file.
    private func points(_ file: URL, _ at: [(Int, Int)]) throws -> [[Int]] {
        let asset = AVURLAsset(url: file), reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: try #require(Movie.track(.video, of: asset)), outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
        reader.add(output)
        #expect(reader.startReading())
        let pixels = try #require(output.copyNextSampleBuffer().flatMap(CMSampleBufferGetImageBuffer))
        CVPixelBufferLockBaseAddress(pixels, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixels, .readOnly) }
        let base = try #require(CVPixelBufferGetBaseAddress(pixels)).assumingMemoryBound(to: UInt8.self), row = CVPixelBufferGetBytesPerRow(pixels)
        return at.map { x, y in [2, 1, 0, 3].map { Int(base[y * row + x * 4 + $0]) } }
    }

    @Test(arguments: ["", #", "codec": "hevc""#]) func aClipIsSeeThrough(codec: String) throws {
        let compose = try exporting(#""to": "web/clip.mov", "poster": "web/clip.png", "radius": 30, "taps": true, "sound": true"# + codec), file = root.appending(path: "web/clip.mov")
        let first = try compose.export()
        #expect((first.problems, first.warnings, first.written) == ([], [], ["web/clip.mov", "web/clip.png"]))
        let movie = try Movie(file)
        #expect((movie.width, movie.height, movie.times.count) == (100, 200, 120))
        #expect(Movie.track(.audio, of: AVURLAsset(url: file)) != nil)
        let found = try points(file, [(1, 1), (50, 100)])
        #expect(found[0][3] <= 3 && found[1][3] >= 252)
        // The dot at 1 second, and the picture after it.
        #expect(!close(color(try movie.image(at: 1.02), 50, 50), color(try movie.image(at: 0.8), 50, 50)))
        #expect(!close(color(try movie.image(at: 1.8), 50, 150), color(try movie.image(at: 0.8), 50, 150)))
        let poster = try #require(Picture.load(Data(contentsOf: root.appending(path: "web/clip.png"))))
        #expect(poster.width == 100 && Picture.drawn(poster) == CGRect(x: 0, y: 0, width: 100, height: 200))
        #expect(close(color(poster, 50, 100), Array(found[1].prefix(3))))

        // From the store the second time.
        let made = try Data(contentsOf: file)
        #expect(try compose.export().unchanged == 2)
        try FileManager.default.removeItem(at: file)
        #expect(try compose.export().written == ["web/clip.mov"])
        #expect(try Data(contentsOf: file) == made)
    }

    @Test func aClipHasItsFrame() throws {
        let compose = try exporting(#""to": "clip.mov", "poster": "clip.png", "frame": "simple""#)
        #expect(try compose.export().problems == [])
        let movie = try Movie(root.appending(path: "clip.mov")), poster = try #require(Picture.load(Data(contentsOf: root.appending(path: "clip.png"))))
        #expect(poster.width > 100 && movie.width == poster.width + poster.width % 2 && movie.height == poster.height + poster.height % 2)
        #expect(Movie.track(.audio, of: AVURLAsset(url: root.appending(path: "clip.mov"))) == nil)
    }

    @Test func aClipStandsOnA3DDevice() throws {
        var compose = try exporting(#""to": "clip.mov", "poster": "clip.png", "model": "iphone-17-pro", "width": 100, "turn": 20"#)
        // Only on the device it is recorded on.
        compose.models = ModelLibrary(root: root)
        #expect(try compose.check(locales: ["en"]).problems.filter { $0.field?.hasPrefix("exports") == true }.count == 1)
        compose.models = ModelLibrary(root: root, bundled: ReferenceTests.repo.appending(path: "models"))
        try movie([(0, 40), (0.5, 126), (0.984, 220)], to: compose.project.raw.appending(path: "en/phone/light/tour.mp4"), width: 120, height: 260)
        var manifest = try #require(RawManifest.load(from: compose.project.raw))
        (manifest.images[0].width, manifest.images[0].height, manifest.images[0].recording!.duration) = (120, 260, 1)
        try manifest.save(to: compose.project.raw)
        #expect(try compose.export().problems == [])
        let movie = try Movie(root.appending(path: "clip.mov")), poster = try #require(Picture.load(Data(contentsOf: root.appending(path: "clip.png"))))
        #expect((98...104).contains(movie.width) && movie.width == poster.width + poster.width % 2 && movie.times.count == 60)
        let found = try points(root.appending(path: "clip.mov"), [(1, 1), (movie.width / 2, movie.height / 2)])
        #expect(found[0][3] < 30 && found[1][3] >= 252)
        #expect(!close(color(try movie.image(at: 0.2), 50, 100), color(try movie.image(at: 0.8), 50, 100)))
    }

    /// A recording has its room before it starts and while it is only measured, on a device and alone.
    @Test func aRecordingHasItsPlaceInAStack() throws {
        let tour = { (kind: String) in #"{ "type": "\#(kind)", "screen": "tour", "width": 50, "start": 0.5 }"# }
        let compose = try compose(##"{ "type": "group", "y": 10, "width": 180, "stack": 8, "align": "center", "layers": [\##(tour("capture")), \##(tour("device")), { "type": "capture", "screen": "tour", "crop": [0, 0, 100, 100], "width": 50 }] }"##)
        let result = try compose.run(sets: ["clip"], locales: ["en"])
        #expect(result.problems == [], "\(result.problems)")
        let slides = try #require(Layout.load(compose.project.out.appending(path: "en/clip"))).slides.filter { $0.id == "two" }
        let last = slides.compactMap { $0.layers.last?.box }, whole = try #require(slides.last).layers
        try #require(slides.count == 3 && slides[0].layers.count == 1 && whole.count == 3 && Set(last.map(\.y)).count == 1)
        #expect(whole[0].box == .init(x: 65, y: 10, width: 50, height: 100) && whole[1].box.y == 118 && abs(whole[2].box.y - 118 - whole[1].box.height - 8) <= 1)
    }

    /// The export of a clip on a 3D device, with motions that apps could have, and a recording of a second.
    private func moving(_ export: String) throws -> Compose {
        var compose = try exporting(#""to": "clip.mov", "poster": "clip.png", "model": "iphone-17-pro", "width": 100, "# + export)
        compose.models = ModelLibrary(root: root, bundled: ReferenceTests.repo.appending(path: "models"))
        compose.motions = MotionLibrary(root: root.appending(path: "added")).with(compose.project)
        for (name, text) in ["spin": #"{ "duration": 0.5, "keys": { "turn": [[0, -90], [1, 0]] } }"#,
                             "rise": #"{ "duration": 0.5, "direction": "up", "keys": { "y": [[0, 1], [1, 0]] } }"#,
                             "grow": #"{ "duration": 0.5, "keys": { "scale": [[0, 2], [1, 1]] } }"#,
                             "sway": #"{ "duration": 0.5, "keys": { "turn": "x * sin(t * tau)" } }"#] {
            try write(text, compose.project.screenshots.appending(path: "motions/\(name).json"))
        }
        try movie([(0, 126), (0.984, 126)], to: compose.project.raw.appending(path: "en/phone/light/tour.mp4"), width: 120, height: 260)
        var manifest = try #require(RawManifest.load(from: compose.project.raw))
        (manifest.images[0].width, manifest.images[0].height, manifest.images[0].recording!.duration) = (120, 260, 1)
        try manifest.save(to: compose.project.raw)
        return compose
    }
    /// What is drawn in a frame of the clip.
    private func drawn(_ time: Double) throws -> CGRect? {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: root.appending(path: "clip.mov")))
        (generator.requestedTimeToleranceBefore, generator.requestedTimeToleranceAfter) = (.zero, .zero)
        let image = try generator.copyCGImage(at: CMTime(seconds: time + 0.004, preferredTimescale: 600), actualTime: nil)
        return Picture.drawn(image)
    }

    @Test func aDeviceTurnsInItsClip() throws {
        #expect(try moving(#""motion": "spin""#).export().problems.map(\.description) == [])
        let movie = try Movie(root.appending(path: "clip.mov")), side = try #require(try drawn(0)), front = try #require(try drawn(0.8))
        // As wide as asked when it faces the camera, much thinner from the side, and nothing cut off.
        #expect((98...104).contains(front.width) && side.width < 40 && movie.times.count == 60)
        #expect((100...112).contains(movie.width) && front.minX >= 0 && front.maxX <= CGFloat(movie.width))
        #expect(abs(side.midX - front.midX) < 4)
    }

    @Test func aDeviceTravelsAcrossItsCanvas() throws {
        #expect(try moving(#""motion": "rise", "canvas": [300, 400]"#).export().problems.map(\.description) == [])
        let movie = try Movie(root.appending(path: "clip.mov")), poster = try #require(Picture.load(Data(contentsOf: root.appending(path: "clip.png"))))
        #expect((movie.width, movie.height) == (300, 400) && (poster.width, poster.height) == (300, 400))
        // Outside at first, half of the way up a quarter of a second later, and in the middle at the end.
        let half = try #require(try drawn(0.25)), last = try #require(try drawn(0.8))
        #expect(Picture.drawn(poster) == nil)
        #expect(half.minY > 200 && abs(last.midX - 150) < 3 && abs(last.midY - 200) < 3)
    }

    @Test func aClipHasRoomForAllItsFrames() throws {
        #expect(try moving(#""motion": "grow""#).export().problems.map(\.description) == [])
        let first = try #require(try drawn(0)), last = try #require(try drawn(0.8)), movie = try Movie(root.appending(path: "clip.mov"))
        #expect((198...208).contains(first.width) && (98...104).contains(last.width) && (200...214).contains(movie.width))
    }

    @Test(arguments: [(#""motion": "none""#, "motion", "no motion"), (#""motion": "rise""#, "canvas", "canvas"), (#""motion": "sway""#, "canvas", "canvas"),
                      (#""motion": ["spin", { "name": "spin", "duration": 3 }]"#, "motion.1", "1"), (#""motion": { "name": "spin", "settings": { "a": 1 } }"#, "motion.settings.a", "setting"),
                      (#""motion": { "name": "spin", "settings": { "a": "nope(" } }"#, "motion.settings.a", ""), (#""motion": { "name": "spin", "direction": "left" }"#, "motion.direction", "direction")])
    func saysWhatIsWrongWithAClipsMotion(_ export: String, _ field: String, _ message: String) throws {
        let compose = try moving(export)
        for problems in try [compose.check(locales: ["en"]).problems, compose.export().problems] {
            let found = problems.filter { $0.field?.hasPrefix("exports") == true }
            #expect(found.map(\.field) == ["exports.clip.\(field)"] && found.first?.file == Project.configPath)
            #expect(message.isEmpty || found.first?.message.contains(message) == true)
        }
    }

    @Test func aMotionIsCheckedBeforeThereIsARecording() throws {
        let compose = try moving(#""motion": ["sway", "none"]"#)
        try FileManager.default.removeItem(at: compose.project.raw)
        #expect(try Set(compose.check(locales: ["en"]).problems.compactMap(\.field).filter { $0.hasPrefix("exports") }) == ["exports.clip.canvas", "exports.clip.motion.1"])
    }

    @Test func saysWhenAClipJumpsAsItRepeats() throws {
        #expect(try moving(#""motion": { "name": "spin", "repeat": true }"#).check(locales: ["en"]).warnings.filter { $0.contains("jump") } == [])
        #expect(try moving(#""motion": { "name": "spin", "repeat": true, "duration": 0.3 }"#).check(locales: ["en"]).warnings.filter { $0.contains("jump") }.count == 1)
    }

    /// What the motion does decides, not its name.
    @Test func aChangedMotionDrawsAgain() throws {
        let compose = try moving(#""motion": "spin""#)
        _ = try compose.export()
        #expect(try compose.export().unchanged == 2)
        try write(#"{ "duration": 0.5, "keys": { "turn": [[0, 45], [1, 0]] } }"#, compose.project.screenshots.appending(path: "motions/spin.json"))
        #expect(try compose.export().written == ["clip.mov", "clip.png"])
    }

    @Test func aWebMIsMadeByFFmpeg() throws {
        let fake = FakeFFmpeg()
        var compose = try exporting(#""to": "clip.webm", "radius": 30, "sound": true"#)
        compose.commands = fake
        // Said before minutes of drawing.
        fake.status = 127
        #expect(try compose.export().problems.map(\.field) == ["exports.clip.to"])
        (fake.status, fake.encoders) = (0, "libx264")
        #expect(try compose.export().problems.first?.message.contains("VP9") == true)
        #expect(fake.calls.count == 2)
        fake.encoders = "libvpx-vp9"
        #expect(try compose.export().written == ["clip.webm"])
        #expect(fake.calls.last?.contains("yuva420p") == true && fake.calls.last?.contains("libopus") == true)
        #expect(try Data(contentsOf: root.appending(path: "clip.webm")) == Data("webm".utf8))
        // One in the store needs no ffmpeg.
        fake.status = 127
        #expect(try compose.export().unchanged == 1)
    }

    @Test func coloursStayWhereAClipIsHalfSeeThrough() throws {
        let image = try #require(Picture.make(20, 20) { $0.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 0.5)); $0.fill(CGRect(x: 10, y: 0, width: 10, height: 20)) })
        var made: CVPixelBuffer?, edge: [Straight.Copy]?
        CVPixelBufferCreate(nil, 20, 20, kCVPixelFormatType_32BGRA, nil, &made)
        let pixels = try #require(made)
        #expect(Straight.draw(image, on: pixels))
        Straight.make(pixels, &edge)
        CVPixelBufferLockBaseAddress(pixels, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixels, .readOnly) }
        let base = try #require(CVPixelBufferGetBaseAddress(pixels)).assumingMemoryBound(to: UInt8.self), row = CVPixelBufferGetBytesPerRow(pixels)
        func point(_ x: Int) -> [Int] { [2, 1, 0, 3].map { Int(base[5 * row + x * 4 + $0]) } }
        // Beside it the same red, unseen; further away nothing.
        #expect(point(15) == [255, 0, 0, 128] && point(9) == [255, 0, 0, 0] && point(2) == [255, 0, 0, 0] && point(1) == [0, 0, 0, 0])
    }

    @Test func aFrameLooksLikeItsImage() throws {
        let compose = try compose(square + ##", { "type": "shape", "x": 10, "y": 10, "width": 60, "height": 60, "fill": "#00B040" }"##)
        _ = try compose.run(videos: true)
        let movie = try Movie(file)
        for slide in try #require(Layout.load(out)).slides.suffix(3) {
            let still = try #require(Picture.load(Data(contentsOf: out.appending(path: slide.file)))), time = 1 + (slide.moment!.seconds * 30).rounded(.down) / 30
            guard time > 1.5 else { continue }
            let frame = try movie.image(at: time + 0.01)
            for (x, y) in [(40, 40), (100, 200), (20, 380)] { #expect(close(color(still, x, y), color(frame, x, y))) }
        }
    }

    /// Encoded too coarsely, a soft gradient turns into flat blocks whose edges can be seen.
    @Test func aGradientStaysSmooth() throws {
        let set = ##"""
        { "canvas": [640, 640], "device": "phone", "locales": ["en"], "slides": [ { "id": "one", "duration": 0.2, "stills": [0], "background": "#0F3D2A", "layers": [
          { "type": "shape", "width": 640, "height": 640, "fill": { "gradient": "radial", "radii": [450, 450], "stops": [{ "at": 0, "color": "#3F8F5B80" }, { "at": 1, "color": "#3F8F5B00" }] } } ] } ] }
        """##
        #expect(try compose(square, set).run(videos: true).problems == [])
        let still = try #require(Picture.load(Data(contentsOf: out.appending(path: "01-one-0.00s.png")))), frame = try Movie(file).image(at: 0)
        // How far off the average green of every 8 by 8 pixels is. What is off by the same everywhere can't be seen, but a jump from one to the next can.
        let cells = 80, (drawn, written) = (greens(still, cells), greens(frame, cells)), off = zip(written, drawn).map { $0 - $1 }
        var jumps: [Double] = []
        for y in 0..<cells { for x in 0..<cells - 1 { jumps.append(abs(off[y * cells + x + 1] - off[y * cells + x])) } }
        let jump = jumps.reduce(0, +) / Double(jumps.count)
        // 0.20 at quality 0.99, 0.19 at 1, and 0.40 at 0.85.
        #expect(jump < 0.28, "\(jump)")
    }

    /// At quality 1 Apple's encoder writes the profile High 4:4:4 Predictive, level 5.2, which the store refuses as a preview (MOV_RESAVE_LOWER_LEVEL).
    @Test(arguments: [("[886, 1920]", 30), ("[1200, 1600]", 30)]) func thePreviewIsOneTheStoreTakes(canvas: String, rate: Int) throws {
        let set = #"""
        { "canvas": \#(canvas), "device": "phone", "locales": ["en"], "slides": [ { "id": "one", "duration": 0.2, "stills": [0], "background": "#0F3D2A", "layers": [] } ] }
        """#
        #expect(try compose("", set).run(videos: true).problems == [])
        let track = try #require(Movie.track(.video, of: AVURLAsset(url: file))), format = try #require(track.formatDescriptions.first as! CMFormatDescription?)
        let atoms = CMFormatDescriptionGetExtension(format, extensionKey: kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms) as? [String: Any]
        let about = [UInt8](try #require(atoms?["avcC"] as? Data))
        // The profile, 100 for High, and ten times the level.
        #expect(about[1] == 100 && about[3] <= 40, "profile \(about[1]), level \(about[3])")
    }

    /// The average green of each of `cells` by `cells` parts of an image.
    private func greens(_ image: CGImage, _ cells: Int) -> [Double] {
        let (width, height) = (image.width, image.height), size = width / cells
        var pixels = [UInt8](repeating: 0, count: width * height * 4), sums = [Double](repeating: 0, count: cells * cells)
        let context = CGContext(data: &pixels, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        for y in 0..<cells * size { for x in 0..<cells * size { sums[y / size * cells + x / size] += Double(pixels[(y * width + x) * 4 + 1]) } }
        return sums.map { $0 / Double(size * size) }
    }

    @Test func playsTheRecordingFromWhereItIsTold() throws {
        // Two seconds of recording from 0.4 on, starting 0.3 into the slide.
        let set = clip.replacing("\"duration\": 1, \"fade\": 0.5", with: "\"duration\": 2.4, \"stills\": [0.2, 0.35, 0.9, 1.0, 2.3]")
        let compose = try compose(square.dropLast(2) + ##", "from": 0.4, "start": 0.3, "taps": true }"##, set)
        let result = try compose.run()
        #expect(result.problems == [])
        #expect(result.warnings.count == 1 && result.warnings.first?.contains("0.5 s before the layer does") == true)
        let images = try #require(Layout.load(out)).slides.suffix(5).map { try #require(Picture.load(Data(contentsOf: out.appending(path: $0.file)))) }
        #expect(close(color(images[0], 100, 250), [0x20, 0x40, 0xC0])) // not there yet
        let shades = images.map { color($0, 100, 250)[1] }
        #expect(shades[1] < 60 && 100...160 ~= shades[2] && shades[4] > 210) // the last frame stays
        // The tap was at 1, which is 0.9 here.
        #expect(abs(color(images[3], 100, 150)[1] - shades[3]) > 8 && color(images[4], 100, 150) == color(images[4], 100, 250))
    }

    @Test func mixesTheSound() throws {
        let music = root.appending(path: "screenshots/assets/tune.wav")
        try FileManager.default.createDirectory(at: music.deletingLastPathComponent(), withIntermediateDirectories: true)
        try tone(1, 0.8).write(to: music)
        let set = clip.replacing("\"locales\"", with: ##""music": { "src": "assets/tune.wav", "volume": 0.5, "fadeIn": 0.2, "fadeOut": 0.2 }, "locales""##)
        let result = try compose(square.dropLast(2) + ##", "volume": 1 }"##, set).run(videos: true)
        #expect(result.warnings.count == 1 && result.warnings.first?.contains("the music ends 1.0 s before") == true)
        let sound = try Sound(file)
        #expect(near(sound.duration, 2, 0.05))
        #expect(near(Double(loud(sound, 0.4, 0.6)), 0.4, 0.04)) // the music alone
        #expect(loud(sound, 0, 0.03) < 0.1 && loud(sound, 1.02, 1.05) < 0.12) // it faded, and the recording comes in with its slide
        #expect(near(Double(loud(sound, 1.6, 1.9)), 0.5, 0.05))

        // Nobody asked for a sound.
        _ = try compose(square).run(videos: true)
        #expect(throws: MontraError.self) { try Sound(file) }
        // The store refuses a preview without a track, so it gets a silent one.
        let silent = try compose(square, clip.replacing("\"locales\"", with: preview)).run(videos: true)
        #expect(silent.videos == ["en/clip"] && silent.warnings == [])
        let track = try Sound(file)
        #expect(near(track.duration, 2, 0.05) && loud(track, 0, 2) == 0)
    }
    private let preview = ##""store": { "provider": "app-store", "deviceType": "IPHONE_69", "poster": 1 }, "locales""##

    private let header = ##""store": { "provider": "app-store", "placement": "header", "poster": 0 }, "locales""##

    /// People see these without sound.
    @Test func leavesTheSoundOutOfAHeaderVideo() throws {
        let compose = try compose(square.dropLast(2) + ##", "volume": 1 }"##, clip.replacing("\"locales\"", with: header))
        #expect(try compose.check().problems == [])
        let result = try compose.run(videos: true)
        #expect(result.videos == ["en/clip"] && isDrawn)
        #expect(throws: MontraError.self) { try Sound(file) }
        for warnings in [try compose.check().warnings, result.warnings] { #expect(warnings.count == 1 && warnings.first?.contains("play muted") == true, "\(warnings)") }
        #expect(try self.compose(square, clip.replacing("\"locales\"", with: header)).check().warnings == [])
        let layout = try #require(Layout.load(out))
        #expect(layout.store?.placement == .header && layout.store?.poster == 0)
    }

    /// A scene that is the same in every language is drawn once, and is one file for the store.
    @Test func drawsTheSameVideoOnce() throws {
        let other = root.appending(path: ".montra/out/pt-BR/clip/clip.mp4")
        let text = ##",\##n      { "type": "text", "x": 10, "y": 20, "width": 180, "size": 20, "color": "#FFFFFF" }"##
        let plain = clip.replacing(text, with: "").replacing("[\"en\"]", with: "[\"en\", \"pt-BR\"]")
        #expect(plain.count < clip.count)
        #expect(try compose("", plain).run(videos: true).videos == ["en/clip", "pt-BR/clip"])
        // The files of two that are drawn differ at least in when they were made.
        #expect(try Data(contentsOf: file) == Data(contentsOf: other))
        #expect(try Layout.load(out)?.video?.recipe == Layout.load(other.deletingLastPathComponent())?.video?.recipe)
        // The same words can look different in another language.
        _ = try compose("", clip.replacing("[\"en\"]", with: "[\"en\", \"pt-BR\"]")).run(videos: true)
        #expect(try Layout.load(out)?.video?.recipe != Layout.load(other.deletingLastPathComponent())?.video?.recipe)
    }

    /// Another build of montra draws it again, and the file is another one. The store has to know it by what is in it.
    @Test func knowsAVideoByWhatWasDrawn() throws {
        func drawn(_ set: String = clip, copy: String = "Hello") throws -> String? {
            for folder in ["store", ".montra/out"] { try? FileManager.default.removeItem(at: root.appending(path: folder)) }
            #expect(try compose(square, set, copy: copy).run(videos: true).videos == ["en/clip"])
            return try #require(Layout.load(out)?.video).drawn
        }
        let silent = clip.replacing("\"locales\"", with: preview), first = try #require(try drawn(silent))
        #expect(first.wholeMatch(of: /[0-9a-f]{64}/) != nil)
        #expect(try drawn(silent) == first)
        // Kept when the file is, and when it comes from the store.
        #expect(try compose(square, silent).run().videos == ["en/clip"] && Layout.load(out)?.video?.drawn == first)
        try FileManager.default.removeItem(at: out)
        #expect(try compose(square, silent).run().videos == ["en/clip"] && Layout.load(out)?.video?.drawn == first)
        // Other words, no sound track, and other speeds are other videos.
        let others = try [drawn(silent, copy: "Hallo"), drawn(), drawn(silent.replacing("\"locales\"", with: "\"rate\": 60, \"locales\""))]
        #expect(Set(others + [first]).count == 4)
        // One that isn't drawn has none.
        #expect(try compose(square, silent, copy: "Other").run().undrawn == ["en/clip"] && Layout.load(out)?.video?.drawn == nil)
    }

    /// A frame is drawn on memory that held another one.
    @Test func aFrameKeepsNothingOfTheOneBefore() throws {
        let frames = try [UInt8(0), 0xAA].map { old in
            var made: CVPixelBuffer?
            CVPixelBufferCreate(nil, 64, 32, kCVPixelFormatType_32BGRA, nil, &made)
            let pixels = try #require(made)
            CVPixelBufferLockBaseAddress(pixels, [])
            memset(CVPixelBufferGetBaseAddress(pixels)!, Int32(old), CVPixelBufferGetDataSize(pixels))
            CVPixelBufferUnlockBaseAddress(pixels, [])
            let fill = try JSONDecoder().decode(Fill.self, from: Data("\"#C03020\"".utf8))
            try Draw.frame(on: pixels, canvas: [64, 32], [(fill, [], 1), (fill, [], 0.5)])
            CVPixelBufferLockBaseAddress(pixels, .readOnly)
            defer { CVPixelBufferUnlockBaseAddress(pixels, .readOnly) }
            let base = CVPixelBufferGetBaseAddress(pixels)!, row = CVPixelBufferGetBytesPerRow(pixels)
            return (0..<32).map { Data(bytes: base + $0 * row, count: 64 * 4) }
        }
        #expect(frames[0] == frames[1])
    }

    @Test func warnsAboutADeviceInAPreview() throws {
        let device = ##"{ "type": "group", "width": 200, "height": 400, "layers": [{ "type": "device", "screen": "tour", "frame": "simple", "x": 50, "y": 100, "width": 100 }] }"##
        #expect(try !compose(device).check().warnings.contains { $0.contains("draws a device") })
        let compose = try compose(device, clip.replacing("\"locales\"", with: preview))
        #expect(try compose.check().problems == [])
        for warnings in [try compose.check().warnings, try compose.run().warnings] {
            #expect(warnings.count { $0.contains("slides.1.layers.0.layers.0 draws a device around the app") } == 1, "\(warnings)")
        }
    }

    @Test func turnsDownWhatWouldBeCutOff() {
        var mix = Sound(seconds: 1)
        for _ in 0..<2 { mix.add(tone(1, 0.8), at: 0, from: 0, seconds: 1) { _ in 1 } }
        mix.fit()
        #expect(near(Double(loud(mix, 0, 1)), 0.98))
        mix.add(tone(1), at: 0.9, from: 0.5, seconds: 5) { _ in 1 } // no further than both reach
        #expect(mix.left.count == 48_000)
    }

    @Test func checksWhatHasSettled() throws {
        func problems(_ layer: String, copy: String = "Hello") throws -> [String] { try compose(layer, copy: copy).run().problems.map(\.message) }
        let text = ##"{ "type": "text", "x": 10, "width": 180, "size": 20, "color": "#FFFFFF", "y": "##
        #expect(try problems(text + "[[0, -40], [0.3, 40]] }") == [])
        #expect(try problems(text + "[[0, 40], [0.3, -10]] }").first?.contains("leaves the canvas") == true)
        #expect(try problems(text + "[[0, -80], [0.6, -80], [0.8, 40]] }") == []) // waiting outside
        #expect(try problems(text + "-80 }").first?.contains("never shows") == true)
        // Over a picture while it passes, and for good.
        let under = ##"{ "type": "capture", "screen": "tour", "x": 50, "width": 100, "y": "##
        #expect(try problems(under + "[[0, 0], [0.4, 400]] }, " + text + "40 }").isEmpty)
        #expect(try problems(under + "[[0, 400], [0.4, 0]] }, " + text + "40 }").contains { $0.contains("overlaps") })
        #expect(try problems(square.dropLast(2) + ##", "from": 2.5 }"##).first?.contains("only 2.0 s long") == true)
        // A problem keeps the video from being drawn.
        let result = try compose(text + "-80 }").run(videos: true)
        #expect(result.undrawn == ["en/clip"] && !isDrawn)
        #expect(try #require(Layout.load(out)).slides.contains { !$0.problems.isEmpty })
    }

    @Test func warnsAboutCopyTooQuickToRead() throws {
        let warnings = try compose(copy: "Fifteen letters, and then fifteen, and fifteen more of them.").run().warnings
        #expect(warnings.contains { $0.contains("can be read for 1.5 s, and takes about 4.0 s") }, "\(warnings)")
        #expect(warnings.count { $0.contains("can be read") } == 1)
        #expect(SlideBuilder.reading("Hi") == 1 && near(SlideBuilder.reading("水やりを忘れない水やりを"), 2))
    }

    @Test(arguments: [("\"duration\": 1.5, ", "", "slides.0.duration"), ("\"fade\": 0.5", "\"fade\": 1.2", "slides.1.duration"), ("\"duration\": 1.5", "\"duration\": 1.5, \"fade\": 1", "slides.0.fade"),
                      ("[200, 400]", "[201, 400]", "canvas"), ("\"locales\": [\"en\"],", "", "locales"), ("\"locales\"", "\"rate\": 24, \"locales\"", "rate"),
                      ("\"locales\"", "\"store\": { \"provider\": \"app-store\", \"placement\": \"header\", \"poster\": 2 }, \"locales\"", "store.poster"),
                      ("\"locales\"", "\"store\": { \"provider\": \"app-store\", \"deviceType\": \"X\", \"poster\": 2 }, \"locales\"", "store.poster"), ("\"fade\": 0.5", "\"stills\": [3]", "slides.1.stills"),
                      ("\"width\": 180", "\"width\": [[0, 100], [1, 180]]", "slides.0.layers.1.width"), ("\"size\": 20", "\"size\": 20, \"start\": 2", "slides.0.layers.1.start"),
                      ("\"size\": 20", "\"size\": 20, \"fade\": 0.2", "slides.0.layers.1.fade"), ("\"size\": 20", "\"size\": 20, \"start\": 1, \"fade\": 0.9", "slides.0.layers.1.fade"),
                      ("\"height\": 50", "\"height\": [[0, 50], [1, 0]]", "slides.0.layers.0.height"), ("\"locales\"", "\"music\": { \"src\": \"none.m4a\" }, \"locales\"", "screenshots/sets/clip.json: music.src"),
                      ("LAYER", ##"{ "type": "capture", "screen": "home", "width": 100, "volume": 1 }"##, "slides.1.layers.0.volume"), ("LAYER", ##"{ "type": "capture", "screen": "tour", "width": 100, "part": "a" }"##, "slides.1.layers.0.part"),
                      ("[\"en\"]", "[\"en\", \"pt-BR\"]", "slides.1.layers.0.screen")])
    func saysWhatIsWrong(_ old: String, _ new: String, _ field: String) throws {
        let problems = try compose(square, clip.replacing(old, with: new)).check().problems
        #expect(problems.map(\.field) == [field])
    }

    @Test func slidesStayImages() throws {
        let still = clip.replacing("\"duration\": 1.5, ", with: "").replacing("\"duration\": 1, \"fade\": 0.5, ", with: "").replacing("[[0, -60], [1, 100]]", with: "50")
        #expect(try compose(square, still).check().problems.first?.message.contains("these slides are images") == true)
        #expect(try compose("", still.replacing("\"size\": 20", with: "\"size\": 20, \"start\": 1")).check().problems.map(\.field) == ["slides.0.layers.1.start"])
        #expect(try compose("", still.replacing("\"y\": 300", with: "\"y\": [[0, 1]]")).check().problems.map(\.field) == ["slides.0.layers.0.y"])
        let error = try #expect(throws: MontraError.self) { try compose("", still).run(videos: true) }
        #expect(error?.message == "no set here is a video")
    }

    @Test func asksForItsRecordings() throws {
        let compose = try compose(square)
        #expect(try compose.captures() == ["en/phone/light/tour.mp4"])
        try FileManager.default.removeItem(at: compose.project.raw)
        let result = try compose.run()
        #expect(result.problems.map(\.status) == [.missing] && result.undrawn == ["en/clip"])
        #expect(result.problems.first?.fix.contains("--screens tour") == true)
    }

    @Test func reviewsAndPublishes() throws {
        let compose = try compose(square), kit = root.appending(path: "kit")
        _ = try compose.run()
        #expect(throws: MontraError.self) { try Publish(project: compose.project).write(to: kit) }
        #expect(try String(contentsOfFile: Review(project: compose.project).run().page, encoding: .utf8).contains("not drawn yet"))
        _ = try compose.run(videos: true)
        #expect(try Publish(project: compose.project).write(to: kit).files == ["en/clip/clip.mp4"])
        let page = try String(contentsOfFile: Review(project: compose.project).run().page, encoding: .utf8)
        #expect(page.contains("../out/en/clip/clip.mp4") && page.contains("one, at 0.8 s"))
    }

    /// `width` is that of the device facing the camera, however it is turned, and it turns in place.
    @Test func aDeviceKeepsItsSizeAsItTurns() throws {
        let library = ModelLibrary(root: root, bundled: ReferenceTests.repo.appending(path: "models")), models = Models(library)
        var layer = Layer(type: .model, width: 300)
        layer.model = "iphone-17-pro"
        let capture = try #require(Picture.load(png(0x30, 1206, 2622)))
        let (model, stand) = try models.get(layer, for: [1206, 2622], file: "", field: ""), front = models.front("iphone-17-pro", stand)
        func shot(_ turn: Double, _ tilt: Double = 0, moving: Bool = true) -> ModelShot {
            (layer.turn, layer.tilt) = (turn, tilt)
            return ModelShot(model: model, stand: stand, layer: layer, capture: capture, front: moving ? front : nil)
        }
        let turns = [0.0, 30, 60, 90].map { shot($0) }
        #expect(turns.allSatisfy { $0.height == turns[0].height && $0.width == 300 })
        #expect(turns.allSatisfy { abs($0.frame.midX - 150) < 6 && abs($0.frame.height - turns[0].frame.height) < 30 })
        #expect(turns[3].frame.width < 80) // on its side, with the camera's bump
        // A still one is as wide as it is told, which makes it higher.
        #expect(shot(60, moving: false).height > turns[0].height * 1.4)
        #expect(shot(0, moving: false).height == turns[0].height)
        // The shadow comes in with the tilt.
        #expect(shot(0, -1).ground == 0 && near(shot(0, 1).ground, 0.225) && shot(0, 4).ground == 0.9 && shot(0, 1, moving: false).ground == 0.9)
    }
}
