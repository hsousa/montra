import AVFoundation
import CoreGraphics
import Foundation
import Testing
import VideoToolbox
@testable import MontraCapture
@testable import MontraCompose
@testable import MontraCore
@testable import MontraReview
@testable import MontraSimulator

/// Writes a movie like `simctl`'s: a frame only when something changes, each with a shade of its own.
/// - turned: how far a player is to turn it, clockwise; the top half of each frame is then black.
func movie(_ frames: [(at: Double, shade: UInt8)], to file: URL, width: Int = 64, height: Int = 96, turned: Double? = nil) throws {
    try? FileManager.default.removeItem(at: file)
    let writer = try AVAssetWriter(outputURL: file, fileType: .mov)
    let input = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height])
    let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height])
    if let turned { input.transform = CGAffineTransform(rotationAngle: turned * .pi / 180) }
    writer.add(input)
    #expect(writer.startWriting())
    writer.startSession(atSourceTime: .zero)
    for frame in frames {
        while !input.isReadyForMoreMediaData { Thread.sleep(forTimeInterval: 0.001) }
        var made: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, try #require(adaptor.pixelBufferPool), &made)
        let pixels = try #require(made)
        CVPixelBufferLockBaseAddress(pixels, [])
        for plane in 0..<2 {
            memset(CVPixelBufferGetBaseAddressOfPlane(pixels, plane), plane == 0 ? Int32(frame.shade) : 128, CVPixelBufferGetBytesPerRowOfPlane(pixels, plane) * CVPixelBufferGetHeightOfPlane(pixels, plane))
        }
        if turned != nil { memset(CVPixelBufferGetBaseAddressOfPlane(pixels, 0), 16, CVPixelBufferGetBytesPerRowOfPlane(pixels, 0) * height / 2) }
        CVPixelBufferUnlockBaseAddress(pixels, [])
        #expect(adaptor.append(pixels, withPresentationTime: CMTime(seconds: frame.at, preferredTimescale: 600)))
    }
    input.markAsFinished()
    let done = DispatchSemaphore(value: 0)
    writer.finishWriting { done.signal() }
    done.wait()
    #expect(writer.status == .completed)
}

/// The brightness of a point of a frame, 0 to 255.
private func brightness(_ image: CGImage, _ x: Int, _ y: Int) -> Int {
    var pixel = [UInt8](repeating: 0, count: 4)
    let context = CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    context.draw(image, in: CGRect(x: -x, y: y - image.height + 1, width: image.width, height: image.height))
    return Int(pixel[1])
}

private func near(_ one: Double, _ other: Double, _ by: Double = 0.001) -> Bool { abs(one - other) < by }

@Suite struct CutTests {
    /// Frames every sixtieth of a second.
    private func moving(_ range: ClosedRange<Double>) -> [Double] { Array(stride(from: range.lowerBound, through: range.upperBound, by: 1.0 / 60)) }

    @Test func shortensStillWaits() {
        // A tap lands at 3 though asked for at 2, moves the screen until 4, and the next one lands at 7.
        let cut = Cut(Take(changes: moving(3.1...4) + moving(7.1...8), touches: [3...3.07, 7...7.07], steps: [.init(from: 2, to: 4), .init(from: 6, to: 8)], end: 11))
        #expect(near(cut.kept[0].lowerBound, 2.5)) // half a second before the first
        #expect(cut.kept.count == 2)
        #expect(near(cut.kept[0].upperBound, 4.25, 0.02) && near(cut.kept[1].lowerBound, 6.75, 0.02))
        #expect(near(cut.kept[1].upperBound, 8.5, 0.02)) // half a second after the last thing that moved
        #expect(near(cut.place(7), 2, 0.03)) // 0.5 before, 1 of motion, 0.5 still
        #expect(near(cut.source(cut.place(7)), 7))
        #expect(near(cut.place(5.5), cut.place(4.3))) // cut out: at the cut
    }

    @Test func staysForAWait() {
        // Asked for 1.5 seconds; looking for the next element took another 2.
        let take = Take(changes: moving(1...1.5) + moving(5.1...5.5), touches: [1...1.07, 5...5.07],
                        steps: [.init(from: 0.9, to: 1.4), .init(from: 1.4, to: 2.9, wait: 1.5), .init(from: 4.9, to: 5.5), .init(from: 5.5, to: 7.5, wait: 2)], end: 10.5)
        let cut = Cut(take)
        #expect(near(cut.place(5) - cut.place(1.5), 1.5, 0.03))
        #expect(near(cut.duration - cut.place(5.5), 2, 0.03)) // the last wait is how it ends
    }

    @Test func cutsNothingThatMovesOrSounds() {
        let steps = [Take.Step(from: 1, to: 1.3), .init(from: 4, to: 4.3)]
        #expect(Cut(Take(changes: moving(0...7.3), touches: [1...1.07, 4...4.07], steps: steps, end: 7.3)).kept.count == 1)
        #expect(near(Cut(Take(changes: moving(0...7.3), touches: [1...1.07, 4...4.07], steps: steps, end: 7.3)).duration, 4.3)) // 0.5 to 4.8: it never settles
        #expect(Cut(Take(changes: [], touches: [1...1.07, 4...4.07], sounds: [1.1...3.9], steps: steps, end: 7.3)).kept.count == 1)
        #expect(Cut(Take(changes: [], touches: [1...1.07, 4...4.07], steps: steps, end: 7.3)).kept.count == 2)
    }

    /// The finger holds still over the target before it lets go.
    @Test func keepsTheHoldOfADrag() {
        let cut = Cut(Take(changes: moving(1.2...2) + moving(3...3.3), touches: [1...3], steps: [.init(from: 0.8, to: 3.4)], end: 6.4))
        #expect(cut.kept.count == 1 && near(cut.duration, 3.3, 0.02)) // 0.5 before it, and after what came of it
    }

    @Test func survivesAnything() {
        #expect(Cut(Take(changes: [], steps: [], end: 2)).duration == 2)
        #expect(near(Cut(Take(changes: [], steps: [.init(from: 0.2, to: 1.2, wait: 1)], end: 4.2)).duration, 1))
        #expect(Cut(Take(changes: [], steps: [.init(from: 9, to: 9)], end: 4)).duration >= 0)
    }
}

@Suite(.ownThreads) struct RecordingTests {
    private func made() throws -> URL {
        let folder = scratch()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    @Test func readsTheNotes() throws {
        let folder = try made()
        try Data("""
        began 0x1 10.5 20 30 100 200 reached
        ended 0x1 10.6 20 30 100 200 -
        began 0x1 12 5 6 100 200 covered
        half a line
        began 0x2 20 5 6 100 200 reached
        moved 0x2 20.2 5 7 100 200 -
        moved 0x2 20.3 5 9 100 200 -
        ended 0x2 20.8 5 9 100 200 covered
        """.utf8).write(to: folder.appending(path: "touches"))
        // Two pieces that follow on, a hole, and one whose samples never arrived.
        try [Float](repeating: 0.5, count: 600).withUnsafeBytes { Data($0) }.write(to: folder.appending(path: "sound0.pcm"))
        try Data("5.0 100 1000 2\n5.101 100 1000 2\n7.0 100 1000 2\n8.0 100 1000 2\n".utf8).write(to: folder.appending(path: "sound0.times"))
        let notes = Notes(folder)
        #expect(notes.touches.map(\.verdict) == [.reached, .covered, .reached])
        #expect(notes.touches[2].path == [[20, 5, 6], [20.2, 5, 7], [20.3, 5, 9]])
        #expect(notes.touches.map(\.isDropCovered) == [false, false, true])
        #expect(notes.touches[2].to == 20.8)
        #expect(notes.touches[0].to == 10.6)
        #expect(notes.touch(of: .init(from: 11.8, to: 11.9))?.x == 5)
        #expect(notes.sounds.map(\.from) == [5, 7])
        #expect(notes.sounds.map(\.samples.count) == [400, 200])
    }

    /// The system takes the finger from the app when it lifts what is dragged, and only tells it where it is.
    @Test func followsADragOfTheSystems() throws {
        let folder = try made()
        try Data("""
        began 0x1 10 5 6 100 200 reached
        moved 0x1 10.6 5 9 100 200 -
        lifted 0x1 10.7 5 12 100 200 covered
        moved 0x1 10.8 5 40 100 200 covered
        moved 0x1 11.2 5 90 100 200 -
        moved 0x1 11.7 5 90 100 200 -
        began 0x2 15 5 6 100 200 reached
        lifted 0x2 15.4 5 12 100 200 -
        moved 0x2 15.9 5 90 100 200 covered
        began 0x3 20 5 6 100 200 reached
        lifted 0x3 20.4 5 12 100 200 covered

        """.utf8).write(to: folder.appending(path: "touches"))
        let touches = Notes(folder).touches
        #expect(touches.map(\.from) == [10, 15, 20])
        #expect(touches.map(\.to) == [11.7, 15.9, 20.4]) // held where it is let go
        #expect(touches.first?.path == [[10, 5, 6], [10.6, 5, 9], [10.7, 5, 12], [10.8, 5, 40], [11.2, 5, 90]])
        #expect(touches.map(\.isDropCovered) == [false, true, true]) // by the last there is
    }

    @Test func putsSoundWhereItWas() throws {
        // At another rate, and beginning before the picture.
        let run = Notes.Run(from: 9.5, rate: 24_000, channels: 1, samples: [Float](repeating: 0, count: 24_000) + [Float](repeating: 0.5, count: 12_000))
        let track = try Track([run], start: 10, duration: 2)
        #expect(track.left.count == 96_000)
        #expect(abs(track.left[36_000] - 0.5) < 0.01 && track.right[36_000] == track.left[36_000]) // at 10.75
        #expect(track.left[20_000] == 0)
        let heard = try #require(track.heard.first)
        #expect(near(heard.lowerBound, 0.5, 0.03) && near(heard.upperBound, 1, 0.03))
        #expect(try Track([], start: 0, duration: 1).heard == [])
    }

    @Test func writesAtAConstantRate() throws {
        let folder = try made(), source = folder.appending(path: "a.mov"), made = folder.appending(path: "b.mp4")
        try movie([(0, 40), (1, 120), (2.5, 220)], to: source)
        let first = try Movie(source)
        #expect(first.times.count == 3 && near(first.times[2], 2.5, 0.01))
        // From 0.5 to 1.5, and from 2.4 on.
        let cut = Cut(kept: [0.5...1.5, 2.4...3])
        try first.write(to: made, moments: (0..<96).map { cut.source(Double($0) / 60) })
        let movie = try Movie(made)
        #expect((movie.width, movie.height, movie.times.count) == (64, 96, 96))
        #expect(zip(movie.times, movie.times.dropFirst()).allSatisfy { near($1 - $0, 1.0 / 60) })
        let shades = try [0.1, 0.9, 1.05, 1.4].map { brightness(try movie.image(at: $0), 30, 40) }
        #expect(shades[0] < 60 && 90...150 ~= shades[1] && 90...150 ~= shades[2] && shades[3] > 200)
    }

    /// `simctl` goes on writing frames of a screen that holds still, each a little different to its encoder.
    @Test func cutsWhatChangesTooFaintlyToSee() throws {
        /// How long a recording of 6 seconds gets, with a step at 1 and one at 5.
        func length(_ shade: (Int) -> UInt8) throws -> Double {
            let folder = try made(), source = folder.appending(path: "a.mov")
            try movie((0...180).map { (Double($0) / 30, shade($0)) }, to: source)
            return try Recorder.make(source, notes: Notes(folder), steps: [.init(from: 1, to: 1.1), .init(from: 5, to: 5.1)], asked: [Config.Step(waitFor: "a"), Config.Step(waitFor: "b")],
                                     began: Recorder.lead, screen: [], recipe: "", in: folder).recording.duration
        }
        #expect(try length { $0.isMultiple(of: 2) ? 120 : 123 } < 2)
        #expect(try length { $0.isMultiple(of: 2) ? 120 : 140 } > 4)
        // Each frame is as faint, but they add up.
        #expect(try length { UInt8(40 + $0) } > 4)
    }

    /// Takes all the hardware encoders. macOS lends out 32 at a time, to all programs together, and then gives the software one, which takes no quality.
    private func hold() throws -> [VTCompressionSession] {
        var held: [VTCompressionSession] = []
        for _ in 0..<40 {
            var session: VTCompressionSession?
            VTCompressionSessionCreate(allocator: nil, width: 640, height: 480, codecType: kCMVideoCodecType_H264, encoderSpecification: nil, imageBufferAttributes: nil,
                                       compressedDataAllocator: nil, outputCallback: nil, refcon: nil, compressionSessionOut: &session)
            guard let session else { break }
            held.append(session)
            VTCompressionSessionPrepareToEncodeFrames(session)
        }
        var takes: CFDictionary?
        VTSessionCopySupportedPropertyDictionary(try #require(held.last), supportedPropertyDictionaryOut: &takes)
        #expect((takes as? [String: Any])?[kVTCompressionPropertyKey_Quality as String] == nil, "a hardware encoder is still free")
        return held
    }

    @Test func writesWhenNoHardwareEncoderIsFree() throws {
        let folder = try made(), source = folder.appending(path: "a.mov"), made = folder.appending(path: "b.mp4")
        try movie([(0, 40), (0.5, 220)], to: source)
        let held = try hold()
        defer { held.forEach(VTCompressionSessionInvalidate) }
        try Movie(source).write(to: made, moments: (0..<60).map { Double($0) / 60 })
        let movie = try Movie(made)
        #expect((movie.width, movie.height, movie.times.count) == (64, 96, 60))
        #expect(try brightness(movie.image(at: 0.2), 30, 40) < 60 && brightness(movie.image(at: 0.8), 30, 40) > 200)
    }

    /// The software encoder leaves steps in gradients, so the best quality waits for another.
    @Test func waitsForAHardwareEncoderForTheBestQuality() throws {
        let settings: [String: Any] = [AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 64, AVVideoHeightKey: 96,
                                       AVVideoCompressionPropertiesKey: [AVVideoQualityKey: 1.0, AVVideoExpectedSourceFrameRateKey: 30] as [String: Any]]
        let failed = MontraError(.runFailed, "it can't be written", file: "a.mp4", fix: "")
        // Stands in for the Mac's encoders, which other programs and tests use too: the hardware one is free from the given time it is asked for.
        func input(free: Int, patience: Double) throws -> (isBest: Bool, asked: Int) {
            let best = AVAssetWriterInput(mediaType: .video, outputSettings: nil), software = AVAssetWriterInput(mediaType: .video, outputSettings: nil)
            var asked = 0
            let input = try Movie.input(settings, failed: failed, patience: patience) { settings, _ in
                guard let quality = (settings[AVVideoCompressionPropertiesKey] as? [String: Any])?[AVVideoQualityKey] as? Double else { return software }
                asked += 1
                return quality == 1 && asked >= free ? best : nil
            }
            return (input === best, asked)
        }
        let error = #expect(throws: MontraError.self) { try input(free: .max, patience: 0.1) }
        #expect(error?.message.contains("no hardware video encoder is free") == true)
        let waited = try input(free: 3, patience: 60)
        #expect(waited.isBest && waited.asked == 3)
    }

    @Test func saysWhatTheEncoderDoesNotTake() throws {
        let settings: [String: Any] = [AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 64, AVVideoHeightKey: 96, AVVideoCompressionPropertiesKey: ["Nonsense": 1]]
        let error = try #require(throws: MontraError.self) { try Movie.input(settings, failed: MontraError(.runFailed, "it can't be written", file: "a.mp4", fix: "")) }
        #expect(error.message.hasPrefix("it can't be written: ") && error.message.contains("Nonsense") && error.file == "a.mp4")
    }

    /// `simctl` writes a screen in landscape on its side, and says how to turn it.
    @Test func turnsAScreenInLandscape() throws {
        let folder = try made(), source = folder.appending(path: "a.mov"), made = folder.appending(path: "b.mp4")
        for (turned, dark) in [(90.0, (80, 30)), (-90, (15, 30))] {
            try movie([(0, 235), (0.5, 235)], to: source, turned: turned)
            let first = try Movie(source)
            #expect((first.width, first.height) == (96, 64))
            try first.write(to: made, moments: (0..<30).map { Double($0) / 60 }, draws: { $0 == 29 })
            let movie = try Movie(made)
            #expect((movie.width, movie.height, movie.times.count) == (96, 64, 30))
            for image in [try first.image(at: 0), try movie.image(at: 0.1), try movie.image(at: 29.0 / 60)] {
                #expect((image.width, image.height) == (96, 64))
                #expect(brightness(image, dark.0, dark.1) < 30 && brightness(image, 95 - dark.0, dark.1) > 225)
            }
        }
    }

    @Test func drawsTheDotsOnlyWhereAndWhenTapped() throws {
        let folder = try made(), source = folder.appending(path: "a.mov"), made = folder.appending(path: "b.mp4")
        try movie([(0, 235), (2, 235)], to: source, width: 200, height: 300)
        let dots = TapDots(taps: [.init(from: 1, to: 1.07, x: 60, y: 90)], scale: 1)
        #expect(!dots.shows(at: 0.5) && dots.shows(at: 1.1) && !dots.shows(at: 1.6))
        try Movie(source).write(to: made, moments: (0..<120).map { Double($0) / 60 }, draws: { dots.shows(at: Double($0) / 60) }) { dots.draw(on: $1, at: Double($0) / 60) }
        let movie = try Movie(made)
        #expect(brightness(try movie.image(at: 1.1), 60, 90) < 210)
        #expect(brightness(try movie.image(at: 1.1), 60, 210) > 240) // not upside down
        #expect(brightness(try movie.image(at: 0.5), 60, 90) > 240)
        #expect(brightness(try movie.image(at: 1.7), 60, 90) > 240)
    }
    @Test func drawsADragsDotWhereTheFingerIs() throws {
        let folder = try made(), source = folder.appending(path: "a.mov"), made = folder.appending(path: "b.mp4")
        try movie([(0, 235), (2, 235)], to: source, width: 200, height: 300)
        let dots = TapDots(taps: [.init(from: 0.5, to: 1.5, x: 40, y: 60, path: [[0.5, 40, 60], [0.8, 90, 150], [1, 150, 240]])], scale: 1)
        #expect(dots.shows(at: 1.4) && !dots.shows(at: 1.8))
        try Movie(source).write(to: made, moments: (0..<120).map { Double($0) / 60 }, draws: { dots.shows(at: Double($0) / 60) }) { dots.draw(on: $1, at: Double($0) / 60) }
        let movie = try Movie(made), places = [(40, 60), (90, 150), (150, 240)]
        // Before it moves, on its way, and held where it is let go.
        for (time, at) in [(0.7, 0), (0.9, 1), (1.4, 2), (1.6, 2)] {
            let image = try movie.image(at: time)
            #expect(places.map { brightness(image, $0.0, $0.1) < 225 } == (0..<3).map { $0 == at }, "at \(time)")
        }
    }

    /// Recordings are kept in the store for long.
    @Test func readsARecordingWithoutPaths() throws {
        let old = #"{ "duration": 2, "taps": [{ "from": 1, "to": 1.1, "x": 5, "y": 6 }], "scale": 3, "recipe": "a" }"#
        #expect(try JSON.decoder().decode(RawManifest.Recording.self, from: Data(old.utf8)).taps == [.init(from: 1, to: 1.1, x: 5, y: 6)])
    }
}
