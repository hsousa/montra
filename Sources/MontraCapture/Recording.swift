import AVFAudio
import Foundation
import MontraCore

/// What montra's library in the app noted while it was recorded: see `recorder.m.txt`, which says what is in the files.
/// Times are in seconds since the Mac started.
struct Notes {
    struct Touch: Equatable {
        enum Verdict: String { case reached, nothing, covered }
        var from, to: Double
        /// In points, on a screen of this size.
        var x, y, width, height: Double
        var verdict: Verdict
        /// Where it was from each moment on: `[time, x, y]`, from its start.
        var path: [[Double]]
        /// Whether something lay over what a drag was let go on.
        var isDropCovered = false
    }
    /// Sound that follows on without a hole.
    struct Run { var from, rate: Double; var channels: Int; var samples: [Float] }
    /// Whether the library ran at all.
    var isThere = false
    var touches: [Touch] = []
    var sounds: [Run] = []

    /// The touch a step made. It can land a while after it was asked for.
    func touch(of step: UITests.Event) -> Touch? { touches.first { step.from - 0.1...step.to + 0.5 ~= $0.from } }

    init(_ folder: URL) {
        var down: [String: Touch] = [:], lifted: Set<String> = []
        let text = try? String(contentsOf: folder.appending(path: "touches"), encoding: .utf8)
        isThere = text != nil
        for line in (text ?? "").split(separator: "\n") {
            let words = line.split(separator: " "), numbers = words.dropFirst(2).prefix(5).compactMap { Double($0) }
            guard words.count == 8, numbers.count == 5 else { continue }
            let finger = String(words[1])
            let place = Array(numbers.prefix(3)), isElsewhere = down[finger].map { $0.path.last!.dropFirst() != place.dropFirst() } ?? false
            if words[0] == "began" {
                // The same name can come back for another touch.
                if let last = down[finger] { touches.append(last) }
                lifted.remove(finger)
                down[finger] = Touch(from: numbers[0], to: numbers[0], x: numbers[1], y: numbers[2], width: numbers[3], height: numbers[4], verdict: .init(rawValue: String(words[7])) ?? .reached, path: [place])
            } else if words[0] == "moved" || words[0] == "lifted" {
                if isElsewhere { down[finger]?.path.append(place) }
                // The system's own drag: nothing says when it ends, but it is told of until then.
                if words[0] == "lifted" { lifted.insert(finger) }
                if lifted.contains(finger) {
                    down[finger]?.to = numbers[0]
                    down[finger]?.isDropCovered = words[7] == "covered"
                }
            } else if var touch = down.removeValue(forKey: finger) {
                touch.to = max(touch.path.last![0], numbers[0])
                if isElsewhere { touch.path.append(place) }
                touch.isDropCovered = words[7] == "covered"
                touches.append(touch)
            }
        }
        touches = (touches + down.values).sorted { $0.from < $1.from }

        for number in 0... {
            let name = folder.appending(path: "sound\(number)")
            guard let times = try? String(contentsOf: name.appendingPathExtension("times"), encoding: .utf8),
                  let bytes = try? Data(contentsOf: name.appendingPathExtension("pcm")) else { break }
            var read = 0, engine: [Run] = []
            for line in times.split(separator: "\n") {
                let numbers = line.split(separator: " ").compactMap { Double($0) }
                guard numbers.count == 4, numbers[2] > 0, numbers[3] >= 1 else { continue }
                let count = Int(numbers[1]) * Int(numbers[3])
                guard (read + count) * 4 <= bytes.count else { break }
                var samples = [Float](repeating: 0, count: count)
                _ = samples.withUnsafeMutableBytes { bytes.copyBytes(to: $0, from: read * 4..<(read + count) * 4) }
                read += count
                // The time of each piece wavers a little. A hole is where the app stopped its engine.
                if let last = engine.last, last.rate == numbers[2], last.channels == Int(numbers[3]),
                   abs(last.from + Double(last.samples.count / last.channels) / last.rate - numbers[0]) < 0.02 {
                    engine[engine.count - 1].samples += samples
                } else { engine.append(Run(from: numbers[0], rate: numbers[2], channels: Int(numbers[3]), samples: samples)) }
            }
            sounds += engine
        }
    }
}

/// The app's sound for as long as the video, from its first frame.
struct Track {
    static let rate = 48_000.0
    var left, right: [Float]

    /// - start: when the first frame was, on the notes' clock.
    init(_ runs: [Notes.Run], start: Double, duration: Double) throws {
        left = [Float](repeating: 0, count: max(0, Int((duration * Self.rate).rounded())))
        right = left
        for run in runs {
            let sides = try Self.convert(run), offset = Int(((run.from - start) * Self.rate).rounded())
            for index in max(0, -offset)..<max(max(0, -offset), min(sides.left.count, left.count - offset)) {
                left[offset + index] += sides.left[index]
                right[offset + index] += sides.right[index]
            }
        }
    }

    private static func convert(_ run: Notes.Run) throws -> (left: [Float], right: [Float]) {
        let frames = run.samples.count / run.channels
        func side(_ channel: Int) -> [Float] { (0..<frames).map { run.samples[$0 * run.channels + min(channel, run.channels - 1)] } }
        guard run.rate != rate, frames > 0 else { return (side(0), side(1)) }
        guard let from = AVAudioFormat(standardFormatWithSampleRate: run.rate, channels: 2), let to = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 2),
              let converter = AVAudioConverter(from: from, to: to), let input = AVAudioPCMBuffer(pcmFormat: from, frameCapacity: AVAudioFrameCount(frames)),
              let output = AVAudioPCMBuffer(pcmFormat: to, frameCapacity: AVAudioFrameCount(Double(frames) * rate / run.rate) + 1024) else { return ([], []) }
        input.frameLength = AVAudioFrameCount(frames)
        for channel in 0..<2 { side(channel).withUnsafeBufferPointer { input.floatChannelData![channel].update(from: $0.baseAddress!, count: frames) } }
        nonisolated(unsafe) var isGiven = false
        var problem: NSError?
        converter.convert(to: output, error: &problem) { _, status in
            status.pointee = isGiven ? .endOfStream : .haveData
            defer { isGiven = true }
            return isGiven ? nil : input
        }
        if let problem { throw problem }
        func made(_ channel: Int) -> [Float] { Array(UnsafeBufferPointer(start: output.floatChannelData![channel], count: Int(output.frameLength))) }
        return (made(0), made(1))
    }

    /// When it can be heard: anything above -60 dB, looked at in pieces of 20 ms.
    var heard: [ClosedRange<Double>] {
        let piece = Int(Self.rate / 50)
        var found: [ClosedRange<Double>] = []
        for start in stride(from: 0, to: left.count, by: piece) {
            guard (start..<min(start + piece, left.count)).contains(where: { max(abs(left[$0]), abs(right[$0])) > 0.001 }) else { continue }
            let from = Double(start) / Self.rate, to = Double(min(start + piece, left.count)) / Self.rate
            if let last = found.last, from - last.upperBound < 0.001 { found[found.count - 1] = last.lowerBound...to } else { found.append(from...to) }
        }
        return found
    }

    /// Writes the parts `cut` keeps, `frames` frames of video long, as a 16-bit WAV.
    func write(_ cut: Cut, frames: Int, to file: URL) throws {
        let count = frames * Int(Self.rate) / Movie.rate, fade = 240 // 5 ms: a sound that is cut off at an end would click.
        var data = Data(capacity: 44 + count * 4)
        func add<T: FixedWidthInteger>(_ value: T) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
        data.append(contentsOf: "RIFF".utf8); add(UInt32(36 + count * 4)); data.append(contentsOf: "WAVEfmt ".utf8)
        add(UInt32(16)); add(UInt16(1)); add(UInt16(2)); add(UInt32(Self.rate)); add(UInt32(Self.rate) * 4); add(UInt16(4)); add(UInt16(16))
        data.append(contentsOf: "data".utf8); add(UInt32(count * 4))
        for index in 0..<count {
            let from = Int((cut.source(Double(index) / Self.rate) * Self.rate).rounded())
            let level = min(1, Float(min(index, count - 1 - index)) / Float(fade))
            for side in [left, right] { add(Int16((max(-1, min(1, from < side.count ? side[from] * level : 0)) * 32767).rounded())) }
        }
        try data.write(to: file)
    }
}

/// Turns what was recorded into what is kept.
enum Recorder {
    /// How long the video has been running when `simctl` says that it records: 5 and 6 ms in two takes on iOS 27.3, on a busy Mac.
    static let lead = 0.005

    /// How long the app takes to draw what it dragged somewhere, so that the dot stays on it: 1 to 2 frames in the example app.
    static let drawn = 1 / Double(Movie.rate)

    struct Made { var recording: RawManifest.Recording; var width, height: Int; var video: URL; var sound: URL? }

    /// - began: when `simctl` said that it records.
    static func make(_ movie: URL, notes: Notes, steps: [UITests.Event], asked: [Config.Step], began: Double, screen: [Double], recipe: String, in folder: URL) throws -> Made {
        let movie = try Movie(movie), changes = try movie.changes(), start = began - lead
        // The video ends with the last change, though the recording went on.
        let end = max(movie.times.last ?? 0, (steps.last?.to ?? start) - start + UITests.after)
        let track = try Track(notes.sounds, start: start, duration: end), heard = track.heard
        // In parts of the screen. `path` is of a drag.
        var touches: [(touch: ClosedRange<Double>, x: Double, y: Double, path: [[Double]]?)] = [], size = screen
        // A drag nobody noted: it can't be drawn, but its hold isn't cut.
        var unseen: [ClosedRange<Double>] = []
        for (step, asked) in zip(steps, asked) where asked.tap != nil || asked.choose != nil || asked.drag != nil {
            if let touch = notes.touch(of: step) {
                touches.append((touch.from - start...touch.to - start, touch.x / touch.width, touch.y / touch.height,
                                asked.drag == nil ? nil : touch.path.enumerated().map { [$1[0] - start + ($0 == 0 ? 0 : drawn), $1[1] / touch.width, $1[2] / touch.height] }))
                size = [touch.width, touch.height]
            } else if asked.drag != nil {
                if step.at != nil { unseen.append(step.from - start...max(step.from, step.to) - start) }
            } else if let at = step.at, screen.count == 2, screen.allSatisfy({ $0 > 0 }) {
                // Something of the system's took it, such as a share sheet. It landed just before the screen first changed.
                let change = changes.first { $0 > step.from - start + 0.05 } ?? step.to - start
                let landed = max(step.from, min(step.to, change + start - 0.05)) - start
                touches.append((landed...landed + 0.07, at[0] / screen[0], at[1] / screen[1], nil))
            }
        }
        let cut = Cut(Take(changes: changes, touches: notes.touches.map { $0.from - start...$0.to - start } + touches.map(\.touch) + unseen, sounds: heard,
                           steps: zip(steps, asked).map { .init(from: $0.from - start, to: $0.to - start, wait: $1.wait) }, end: end))
        let frames = max(1, Int((cut.duration * Double(Movie.rate)).rounded()))
        let video = folder.appending(path: "cut.mp4")
        try movie.write(to: video, moments: (0..<frames).map { cut.source(Double($0) / Double(Movie.rate)) })
        // What is heard before the first step isn't in it.
        let audible = heard.contains { cut.place($0.upperBound) > cut.place($0.lowerBound) }
        let sound = audible ? folder.appending(path: "cut.wav") : nil
        if let sound { try track.write(cut, frames: frames, to: sound) }
        let scale = size.count == 2 && size[0] > 0 ? Double(movie.width) / size[0] : 1
        let (width, height) = (Double(movie.width), Double(movie.height))
        return Made(recording: .init(duration: Double(frames) / Double(Movie.rate), taps: touches.map {
            .init(from: cut.place($0.touch.lowerBound), to: cut.place($0.touch.upperBound), x: $0.x * width, y: $0.y * height,
                  path: $0.path?.map { [cut.place($0[0]), $0[1] * width, $0[2] * height] })
        }, scale: scale, sound: nil, recipe: recipe), width: movie.width, height: movie.height, video: video, sound: sound)
    }
}
