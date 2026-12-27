@preconcurrency import AVFoundation
import Foundation
import VideoToolbox

/// A video file. Reads what `simctl` records and writes H.264 at a constant frame rate, for the stages that need either.
public struct Movie {
    /// What montra writes. The stores take 30 at most, which is every other frame.
    public static let rate = 60
    public var file: URL
    /// The way up it is shown.
    public var width, height: Int
    /// When each frame is shown, in seconds. `simctl` writes one only when the screen changes.
    public var times: [Double]
    private let asset: AVURLAsset
    private let track: AVAssetTrack
    private let format: CMFormatDescription
    /// How far its frames are to be turned to be shown, clockwise. `simctl` writes a screen in landscape on its side.
    private let turn: Int

    public init(_ file: URL) throws {
        self.file = file
        asset = AVURLAsset(url: file, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        guard let track = Self.track(.video, of: asset) else { throw Self.unreadable(file) }
        self.track = track
        // As they are in the file, without decoding any.
        let reader = try AVAssetReader(asset: asset), output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
        reader.add(output)
        guard reader.startReading() else { throw Self.unreadable(file) }
        var times: [Double] = [], format: CMFormatDescription?
        while let sample = output.copyNextSampleBuffer() {
            guard CMSampleBufferGetNumSamples(sample) > 0 else { continue }
            times.append(sample.presentationTimeStamp.seconds)
            format = format ?? sample.formatDescription
        }
        guard let format, reader.status == .completed else { throw Self.unreadable(file) }
        (self.format, self.times) = (format, times.sorted())
        let size = CMVideoFormatDescriptionGetDimensions(format)
        // By name: the property itself is deprecated for one that only async code can read.
        let shown = (track.value(forKey: "preferredTransform") as? NSValue).map { value in
            var transform = CGAffineTransform.identity
            value.getValue(&transform, size: MemoryLayout<CGAffineTransform>.size)
            return transform
        } ?? .identity
        turn = (Int((atan2(shown.b, shown.a) * 180 / .pi / 90).rounded()) * 90 + 360) % 360
        (width, height) = turn % 180 == 0 ? (Int(size.width), Int(size.height)) : (Int(size.height), Int(size.width))
    }

    private static func unreadable(_ file: URL) -> MontraError {
        MontraError(.runFailed, "the video can't be read", file: file.path, fix: "Record it again.")
    }

    private static func track(_ type: AVMediaType, of asset: AVURLAsset) -> AVAssetTrack? {
        wait { asset.loadTracks(withMediaType: type, completionHandler: $0) }?.first
    }

    private final class Box<Value>: @unchecked Sendable { var value: Value? }
    /// The stages run on threads of their own, so they can wait.
    private static func wait<Value>(_ start: (@escaping @Sendable (Value?, (any Error)?) -> Void) -> Void) -> Value? {
        let box = Box<Value>(), done = DispatchSemaphore(value: 0)
        start { value, _ in nonisolated(unsafe) let value = value; box.value = value; done.signal() }
        done.wait()
        return box.value
    }

    /// The frame shown at a moment.
    public func image(at seconds: Double) throws -> CGImage {
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        (generator.requestedTimeToleranceBefore, generator.requestedTimeToleranceAfter) = (.zero, .zero)
        let image: CGImage? = Self.wait { done in
            generator.generateCGImageAsynchronously(for: CMTime(seconds: seconds, preferredTimescale: 60_000)) { image, _, error in done(image, error) }
        }
        guard let image else { throw Self.unreadable(file) }
        return image
    }

    /// Writes an MP4 at `rate` frames a second.
    /// - moments: which moment of this one each frame shows, never going back.
    /// - sound: a file as long as the result.
    /// - draw: changes a frame, given its number, before it is written; says whether it did.
    public func write(to destination: URL, moments: [Double], sound: URL? = nil, quality: Double = 0.85, draws: (Int) -> Bool = { _ in false },
                      draw: (Int, CVPixelBuffer) -> Void = { _, _ in }) throws {
        let failed = MontraError(.runFailed, "the video can't be written", file: destination.path, fix: "Check that there is space on the disk, and run it again.")
        let reader = try AVAssetReader(asset: asset)
        let frames = AVAssetReaderTrackOutput(track: track, outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
                                                                             kCVPixelBufferIOSurfacePropertiesKey as String: [String: Int]()])
        frames.alwaysCopiesSampleData = false
        reader.add(frames)

        try? FileManager.default.removeItem(at: destination)
        let writer = try AVAssetWriter(outputURL: destination, fileType: .mp4)
        // So that a website can start it before it has all of it.
        writer.shouldOptimizeForNetworkUse = true
        var settings: [String: Any] = [AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height,
                                       AVVideoCompressionPropertiesKey: [AVVideoQualityKey: quality, AVVideoAllowFrameReorderingKey: false, AVVideoExpectedSourceFrameRateKey: Self.rate,
                                                                         AVVideoMaxKeyFrameIntervalKey: Self.rate * 2, AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel] as [String: Any]]
        // The same colours: nothing here converts them.
        let colours = [(AVVideoColorPrimariesKey, kCMFormatDescriptionExtension_ColorPrimaries), (AVVideoTransferFunctionKey, kCMFormatDescriptionExtension_TransferFunction),
                       (AVVideoYCbCrMatrixKey, kCMFormatDescriptionExtension_YCbCrMatrix)].compactMap { key, name in
            (CMFormatDescriptionGetExtension(format, extensionKey: name) as? String).map { (key, $0) }
        }
        if colours.count == 3 { settings[AVVideoColorPropertiesKey] = Dictionary(uniqueKeysWithValues: colours) }
        let video = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        video.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: video, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
            kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height, kCVPixelBufferIOSurfacePropertiesKey as String: [String: Int]()])
        writer.add(video)

        var heard: (reader: AVAssetReader, output: AVAssetReaderTrackOutput, input: AVAssetWriterInput)?
        if let sound {
            let asset = AVURLAsset(url: sound)
            guard let track = Self.track(.audio, of: asset) else { throw Self.unreadable(sound) }
            let reader = try AVAssetReader(asset: asset), output = AVAssetReaderTrackOutput(track: track, outputSettings: [AVFormatIDKey: kAudioFormatLinearPCM])
            reader.add(output)
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 2, AVEncoderBitRateKey: 192_000])
            input.expectsMediaDataInRealTime = false
            writer.add(input)
            guard reader.startReading() else { throw Self.unreadable(sound) }
            heard = (reader, output, input)
        }
        guard reader.startReading() else { throw Self.unreadable(file) }
        guard writer.startWriting() else { throw writer.error ?? failed }
        writer.startSession(atSourceTime: .zero)

        func next() -> (at: Double, pixels: CVPixelBuffer)? {
            while let sample = frames.copyNextSampleBuffer() {
                if let pixels = CMSampleBufferGetImageBuffer(sample) { return (sample.presentationTimeStamp.seconds, pixels) }
            }
            return nil
        }
        guard var shown = next() else { throw Self.unreadable(file) }
        let turned = try turn == 0 ? nil : Self.turning(turn)
        var upright: CVPixelBuffer?
        var coming = next(), number = 0, soundEnded = heard == nil
        // The writer wants both by turns, and stops taking one until it has the other.
        while number < moments.count || !soundEnded {
            guard writer.status == .writing else { throw writer.error ?? failed }
            var waits = true
            if number < moments.count, video.isReadyForMoreMediaData {
                waits = false
                try autoreleasepool {
                    while let frame = coming, frame.at <= moments[number] + 0.0005 { (shown, coming, upright) = (frame, next(), nil) }
                    if let turned, upright == nil {
                        upright = adaptor.pixelBufferPool.flatMap(Self.empty)
                        guard let upright, VTPixelRotationSessionRotateImage(turned, shown.pixels, upright) == noErr else { throw failed }
                    }
                    var pixels = upright ?? shown.pixels
                    if draws(number) {
                        guard let copy = adaptor.pixelBufferPool.flatMap({ Self.copy(pixels, from: $0) }) else { throw failed }
                        draw(number, copy)
                        pixels = copy
                    }
                    guard adaptor.append(pixels, withPresentationTime: CMTime(value: CMTimeValue(number), timescale: CMTimeScale(Self.rate))) else { throw writer.error ?? failed }
                }
                number += 1
                if number == moments.count { video.markAsFinished() }
            }
            if !soundEnded, let heard, heard.input.isReadyForMoreMediaData {
                waits = false
                if let sample = heard.output.copyNextSampleBuffer() {
                    guard heard.input.append(sample) else { throw writer.error ?? failed }
                } else {
                    soundEnded = true
                    heard.input.markAsFinished()
                }
            }
            if waits { Thread.sleep(forTimeInterval: 0.002) }
        }
        guard reader.status != .failed else { throw reader.error ?? failed }
        writer.endSession(atSourceTime: CMTime(value: CMTimeValue(moments.count), timescale: CMTimeScale(Self.rate)))
        let done = DispatchSemaphore(value: 0)
        writer.finishWriting { done.signal() }
        done.wait()
        guard writer.status == .completed else { throw writer.error ?? failed }
    }

    private static func turning(_ turn: Int) throws -> VTPixelRotationSession {
        var made: VTPixelRotationSession?
        VTPixelRotationSessionCreate(nil, &made)
        let way = [90: kVTRotation_CW90, 180: kVTRotation_180, 270: kVTRotation_CCW90][turn] ?? kVTRotation_0
        guard let made, VTSessionSetProperty(made, key: kVTPixelRotationPropertyKey_Rotation, value: way) == noErr else {
            throw MontraError(.runFailed, "the video can't be turned", fix: "Run it again.")
        }
        return made
    }

    private static func empty(from pool: CVPixelBufferPool) -> CVPixelBuffer? {
        var made: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, pool, &made)
        return made
    }

    /// One a decoder still needs, or that is shown again, isn't drawn on.
    private static func copy(_ source: CVPixelBuffer, from pool: CVPixelBufferPool) -> CVPixelBuffer? {
        guard let made = empty(from: pool) else { return nil }
        CVPixelBufferLockBaseAddress(source, .readOnly)
        CVPixelBufferLockBaseAddress(made, [])
        defer { CVPixelBufferUnlockBaseAddress(source, .readOnly); CVPixelBufferUnlockBaseAddress(made, []) }
        for plane in 0..<CVPixelBufferGetPlaneCount(source) {
            guard let from = CVPixelBufferGetBaseAddressOfPlane(source, plane), let to = CVPixelBufferGetBaseAddressOfPlane(made, plane) else { return nil }
            let (row, other) = (CVPixelBufferGetBytesPerRowOfPlane(source, plane), CVPixelBufferGetBytesPerRowOfPlane(made, plane))
            for line in 0..<min(CVPixelBufferGetHeightOfPlane(source, plane), CVPixelBufferGetHeightOfPlane(made, plane)) {
                memcpy(to + line * other, from + line * row, min(row, other))
            }
        }
        CVBufferPropagateAttachments(source, made)
        return made
    }
}
