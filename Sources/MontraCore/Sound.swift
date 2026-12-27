@preconcurrency import AVFoundation
import Foundation

/// Sound in memory, for mixing: two sides, 48,000 numbers a second each.
public struct Sound: Sendable {
    public static let rate = 48_000.0
    public var left, right: [Float]
    public var duration: Double { Double(left.count) / Self.rate }

    /// Silence.
    public init(seconds: Double) {
        left = [Float](repeating: 0, count: max(0, Int((seconds * Self.rate).rounded())))
        right = left
    }

    /// Any file macOS can play.
    public init(_ file: URL) throws {
        let unreadable = MontraError(.badConfig, "not a sound macOS can read", file: file.path, fix: "Use M4A, MP3 or WAV.")
        let asset = AVURLAsset(url: file, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        guard let track = Movie.track(.audio, of: asset), let reader = try? AVAssetReader(asset: asset) else { throw unreadable }
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: Self.rate, AVNumberOfChannelsKey: 2, AVLinearPCMBitDepthKey: 32,
                                                                             AVLinearPCMIsFloatKey: true, AVLinearPCMIsNonInterleaved: false, AVLinearPCMIsBigEndianKey: false])
        reader.add(output)
        guard reader.startReading() else { throw unreadable }
        (left, right) = ([], [])
        while let sample = output.copyNextSampleBuffer() {
            guard let block = CMSampleBufferGetDataBuffer(sample) else { continue }
            let length = CMBlockBufferGetDataLength(block)
            var values = [Float](repeating: 0, count: length / 4)
            guard values.withUnsafeMutableBytes({ CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: $0.count, destination: $0.baseAddress!) }) == noErr else { throw unreadable }
            for index in stride(from: 0, to: values.count - 1, by: 2) { left.append(values[index]); right.append(values[index + 1]) }
        }
        guard reader.status == .completed, !left.isEmpty else { throw unreadable }
    }

    /// Mixes in another one.
    /// - at: where it begins here; from: where in it; seconds: how much of it.
    /// - level: how loud it is, some seconds after it begins.
    public mutating func add(_ other: Sound, at start: Double, from: Double, seconds: Double, level: (Double) -> Double) {
        let first = Int((start * Self.rate).rounded()), skip = Int((from * Self.rate).rounded())
        let count = min(Int((seconds * Self.rate).rounded()), other.left.count - skip, left.count - first)
        guard count > 0, first >= 0, skip >= 0 else { return }
        // The level is asked for once a millisecond. A sound that is cut off at an end would click, so 5 ms at each are softened.
        let step = 48, soft = 240
        var before = Float(level(0))
        for piece in stride(from: 0, to: count, by: step) {
            let after = Float(level(Double(piece + step) / Self.rate))
            for index in piece..<min(piece + step, count) {
                let gain = (before + (after - before) * Float(index - piece) / Float(step)) * min(1, Float(min(index, count - 1 - index)) / Float(soft))
                left[first + index] += other.left[skip + index] * gain
                right[first + index] += other.right[skip + index] * gain
            }
            before = after
        }
    }

    /// Turns all of it down when its loudest moment would be cut off.
    public mutating func fit() {
        let peak = max(left.lazy.map(abs).max() ?? 0, right.lazy.map(abs).max() ?? 0)
        guard peak > 0.98 else { return }
        for index in left.indices { left[index] *= 0.98 / peak; right[index] *= 0.98 / peak }
    }

    /// A 16-bit WAV.
    public func write(to file: URL) throws {
        var data = Data(capacity: 44 + left.count * 4)
        func add<T: FixedWidthInteger>(_ value: T) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
        data.append(contentsOf: "RIFF".utf8); add(UInt32(36 + left.count * 4)); data.append(contentsOf: "WAVEfmt ".utf8)
        add(UInt32(16)); add(UInt16(1)); add(UInt16(2)); add(UInt32(Self.rate)); add(UInt32(Self.rate) * 4); add(UInt16(4)); add(UInt16(16))
        data.append(contentsOf: "data".utf8); add(UInt32(left.count * 4))
        for index in left.indices { for side in [left[index], right[index]] { add(Int16((max(-1, min(1, side)) * 32767).rounded())) } }
        try data.write(to: file)
    }
}
