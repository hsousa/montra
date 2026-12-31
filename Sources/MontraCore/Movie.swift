@preconcurrency import AVFoundation
import CryptoKit
import Foundation
import MontraObjC
import VideoToolbox

/// A video file. Reads what `simctl` records and writes H.264 at a constant frame rate, from another or from pictures, for the stages that need either.
public struct Movie {
    /// What montra records at. The stores take 30 at most, which is every other frame.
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

    static func track(_ type: AVMediaType, of asset: AVURLAsset) -> AVAssetTrack? {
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
        let failed = Self.unwritable(destination)
        let reader = try AVAssetReader(asset: asset), frames = Self.output(track)
        frames.alwaysCopiesSampleData = false
        reader.add(frames)
        guard reader.startReading() else { throw Self.unreadable(file) }
        // The same colours: nothing here converts them.
        let colours = [(AVVideoColorPrimariesKey, kCMFormatDescriptionExtension_ColorPrimaries), (AVVideoTransferFunctionKey, kCMFormatDescriptionExtension_TransferFunction),
                       (AVVideoYCbCrMatrixKey, kCMFormatDescriptionExtension_YCbCrMatrix)].compactMap { key, name in
            (CMFormatDescriptionGetExtension(format, extensionKey: name) as? String).map { (key, $0) }
        }
        guard var shown = Self.next(frames) else { throw Self.unreadable(file) }
        let turned = try turn == 0 ? nil : Self.turning(turn)
        var upright: CVPixelBuffer?
        var coming = Self.next(frames)
        try Self.write(to: destination, width: width, height: height, rate: Self.rate, count: moments.count, format: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
                       colours: colours.count == 3 ? Dictionary(uniqueKeysWithValues: colours) : nil, sound: sound, quality: quality) { number, pool in
            while let frame = coming, frame.at <= moments[number] + 0.0005 { (shown, coming, upright) = (frame, Self.next(frames), nil) }
            if let turned, upright == nil {
                upright = Self.empty(from: pool)
                guard let upright, VTPixelRotationSessionRotateImage(turned, shown.pixels, upright) == noErr else { throw failed }
            }
            guard draws(number) else { return upright ?? shown.pixels }
            guard let copy = Self.copy(upright ?? shown.pixels, from: pool) else { throw failed }
            draw(number, copy)
            return copy
        }
        guard reader.status != .failed else { throw reader.error ?? failed }
    }

    public enum Kind: Sendable {
        /// An MP4.
        case h264
        /// A see-through MOV. ProRes is drawn with straight alpha, as other tools read it, and HEVC with premultiplied, as Safari does.
        case proRes, hevcAlpha
    }

    /// Writes a video from pictures that are drawn for it, in sRGB. The numbers are written as they are and named as such, as `simctl` does, so that they look like the images.
    /// - draw: the frame of a number, as 32-bit BGRA. It may give the same one again when nothing changed.
    public static func write(to destination: URL, width: Int, height: Int, rate: Int, count: Int, sound: URL? = nil, quality: Double = 0.85, kind: Kind = .h264, draw: (Int, CVPixelBufferPool) throws -> CVPixelBuffer) throws {
        try write(to: destination, width: width, height: height, rate: rate, count: count, format: kCVPixelFormatType_32BGRA, colours: drawnColours, sound: sound, quality: quality, kind: kind, frame: draw)
    }
    private static let drawnColours = [AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2, AVVideoTransferFunctionKey: AVVideoTransferFunction_IEC_sRGB, AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2]

    /// The same, as an MP4, and says what was written: a hash of the frames, the sound and what the encoder is told. The file can't say it: it has the time in it, a number the encoder counts up,
    /// and picture and sound in pieces whose order depends on how busy the Mac was.
    public static func writeHashed(to destination: URL, width: Int, height: Int, rate: Int, count: Int, sound: URL?, quality: Double, draw: (Int, CVPixelBufferPool) throws -> CVPixelBuffer) throws -> String {
        var hash = SHA256(), last: (pixels: CVPixelBuffer, hash: SHA256.Digest)?
        // JSON takes the codec only as text.
        let told = [settings(width: width, height: height, rate: rate, quality: quality, kind: .h264, colours: drawnColours).merging([AVVideoCodecKey: AVVideoCodecType.h264.rawValue]) { $1 }, sound == nil ? [:] : soundSettings]
        hash.update(data: try JSONSerialization.data(withJSONObject: told, options: .sortedKeys))
        if let sound { SHA256.hash(data: try Data(contentsOf: sound, options: .alwaysMapped)).withUnsafeBytes { hash.update(bufferPointer: $0) } }
        try write(to: destination, width: width, height: height, rate: rate, count: count, sound: sound, quality: quality) { number, pool in
            let pixels = try draw(number, pool)
            let frame = last.flatMap { $0.pixels === pixels ? $0.hash : nil } ?? digest(pixels)
            frame.withUnsafeBytes { hash.update(bufferPointer: $0) }
            last = (pixels, frame)
            return pixels
        }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// Of a BGRA picture, without what fills up its rows.
    private static func digest(_ pixels: CVPixelBuffer) -> SHA256.Digest {
        CVPixelBufferLockBaseAddress(pixels, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixels, .readOnly) }
        var hash = SHA256()
        guard let base = CVPixelBufferGetBaseAddress(pixels) else { return hash.finalize() }
        let row = CVPixelBufferGetBytesPerRow(pixels), used = CVPixelBufferGetWidth(pixels) * 4
        for line in 0..<CVPixelBufferGetHeight(pixels) { hash.update(bufferPointer: UnsafeRawBufferPointer(start: base + line * row, count: used)) }
        return hash.finalize()
    }

    /// What the encoder is told.
    private static func settings(width: Int, height: Int, rate: Int, quality: Double, kind: Kind, colours: [String: String]?) -> [String: Any] {
        let codec: AVVideoCodecType = switch kind { case .h264: .h264; case .proRes: .proRes4444; case .hevcAlpha: .hevcWithAlpha }
        var settings: [String: Any] = [AVVideoCodecKey: codec, AVVideoWidthKey: width, AVVideoHeightKey: height]
        // ProRes takes none.
        if kind != .proRes {
            var how: [String: Any] = [AVVideoQualityKey: quality, AVVideoAllowFrameReorderingKey: false, AVVideoExpectedSourceFrameRateKey: rate, AVVideoMaxKeyFrameIntervalKey: rate * 2]
            if kind == .h264 { how[AVVideoProfileLevelKey] = AVVideoProfileLevelH264HighAutoLevel } else { how[kVTCompressionPropertyKey_TargetQualityForAlpha as String] = 0.95 }
            settings[AVVideoCompressionPropertiesKey] = how
        }
        if let colours { settings[AVVideoColorPropertiesKey] = colours }
        return settings
    }
    private static var soundSettings: [String: Any] { [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 2, AVEncoderBitRateKey: 256_000] }

    private static func unwritable(_ file: URL) -> MontraError {
        MontraError(.runFailed, "the video can't be written", file: file.path, fix: "Check that there is space on the disk, and run it again.")
    }

    /// An input for the writer. When all of the Mac's hardware encoders for H.264 are in use, or it has none, macOS gives the software one, which takes a bit rate but no quality.
    /// Asking with `canApply` first isn't enough: another program can take the last one in between.
    /// - patience: how many seconds to wait for a hardware encoder, for a quality the software one doesn't reach.
    /// - make: asks macOS for one. A test has its own, since all programs on the Mac share the encoders.
    static func input(_ settings: [String: Any], failed: MontraError, patience: Double = 300,
                      make: ([String: Any], inout NSString?) -> AVAssetWriterInput? = { MontraVideoInput($0, &$1) }) throws -> AVAssetWriterInput {
        var reason: NSString?
        if let input = make(settings, &reason) { return input }
        let refused = MontraError(failed.status, failed.message + (reason.map { ": \($0)" } ?? ""), file: failed.file, fix: "Quit other programs that are making video, and run it again.")
        guard settings[AVVideoCodecKey] as? AVVideoCodecType == .h264, var how = settings[AVVideoCompressionPropertiesKey] as? [String: Any], let quality = how.removeValue(forKey: AVVideoQualityKey) as? Double,
              let width = settings[AVVideoWidthKey] as? Int, let height = settings[AVVideoHeightKey] as? Int, let rate = how[AVVideoExpectedSourceFrameRateKey] as? Int else { throw refused }
        // About as good as 0.85: a fifth of a bit for each pixel, 12 Mbit/s for 1080 by 1920 at 30.
        how[AVVideoAverageBitRateKey] = max(1_000_000, width * height * rate / 5)
        // Without it, something else was wrong.
        guard let software = make(settings.merging([AVVideoCompressionPropertiesKey: how]) { $1 }, &reason) else { throw refused }
        if quality <= 0.85 { return software }
        // At any bit rate it leaves steps in a soft gradient.
        progress("wait   for a hardware video encoder: other programs use them all")
        let end = Date.now + patience
        while Date.now < end {
            Thread.sleep(forTimeInterval: min(1, patience))
            if let input = make(settings, &reason) { return input }
        }
        throw MontraError(failed.status, failed.message + ": no hardware video encoder is free, and the software one leaves steps in gradients", file: failed.file,
                          fix: "Quit other programs that are making video, and run it again. It needs a Mac with a hardware encoder, which a virtual one may not have.")
    }

    private static func output(_ track: AVAssetTrack) -> AVAssetReaderTrackOutput {
        AVAssetReaderTrackOutput(track: track, outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
                                                                kCVPixelBufferIOSurfacePropertiesKey as String: [String: Int]()])
    }

    private static func next(_ frames: AVAssetReaderTrackOutput) -> (at: Double, pixels: CVPixelBuffer)? {
        while let sample = frames.copyNextSampleBuffer() {
            if let pixels = CMSampleBufferGetImageBuffer(sample) { return (sample.presentationTimeStamp.seconds, pixels) }
        }
        return nil
    }

    private static func write(to destination: URL, width: Int, height: Int, rate: Int, count: Int, format: OSType, colours: [String: String]?, sound: URL?, quality: Double, kind: Kind = .h264,
                              frame: (Int, CVPixelBufferPool) throws -> CVPixelBuffer) throws {
        let failed = unwritable(destination)
        try? FileManager.default.removeItem(at: destination)
        let writer = try AVAssetWriter(outputURL: destination, fileType: kind == .h264 ? .mp4 : .mov)
        // So that a website can start it before it has all of it.
        writer.shouldOptimizeForNetworkUse = true
        let video = try input(settings(width: width, height: height, rate: rate, quality: quality, kind: kind, colours: colours), failed: failed)
        video.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: video, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: format, kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height,
            kCVPixelBufferCGBitmapContextCompatibilityKey as String: true, kCVPixelBufferIOSurfacePropertiesKey as String: [String: Int]()])
        writer.add(video)

        var heard: (reader: AVAssetReader, output: AVAssetReaderTrackOutput, input: AVAssetWriterInput)?
        if let sound {
            let asset = AVURLAsset(url: sound)
            guard let track = track(.audio, of: asset) else { throw unreadable(sound) }
            let reader = try AVAssetReader(asset: asset), output = AVAssetReaderTrackOutput(track: track, outputSettings: [AVFormatIDKey: kAudioFormatLinearPCM])
            reader.add(output)
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: soundSettings)
            input.expectsMediaDataInRealTime = false
            writer.add(input)
            guard reader.startReading() else { throw unreadable(sound) }
            heard = (reader, output, input)
        }
        guard writer.startWriting(), let pool = adaptor.pixelBufferPool else { throw writer.error ?? failed }
        writer.startSession(atSourceTime: .zero)

        var number = 0, soundEnded = heard == nil
        // The writer wants both by turns, and stops taking one until it has the other.
        while number < count || !soundEnded {
            guard writer.status == .writing else { throw writer.error ?? failed }
            var waits = true
            if number < count, video.isReadyForMoreMediaData {
                waits = false
                try autoreleasepool {
                    guard adaptor.append(try frame(number, pool), withPresentationTime: CMTime(value: CMTimeValue(number), timescale: CMTimeScale(rate))) else { throw writer.error ?? failed }
                }
                number += 1
                if number == count { video.markAsFinished() }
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
        writer.endSession(atSourceTime: CMTime(value: CMTimeValue(count), timescale: CMTimeScale(rate)))
        let done = DispatchSemaphore(value: 0)
        writer.finishWriting { done.signal() }
        done.wait()
        guard writer.status == .completed else { throw writer.error ?? failed }
    }

    /// Goes through a movie's pictures, for drawing them into another. Forward is quick; going back starts anew.
    public final class Frames {
        private let movie: Movie
        private var reader: AVAssetReader?, output: AVAssetReaderTrackOutput?
        private var shown: (at: Double, pixels: CVPixelBuffer)?, coming: (at: Double, pixels: CVPixelBuffer)?
        private var made: (number: Int, image: CGImage)?
        /// Another one for every picture that differs from the one before.
        public private(set) var number = 0

        public init(_ file: URL) throws {
            movie = try Movie(file)
            // montra's own are upright.
            guard movie.turn == 0 else { throw Movie.unreadable(file) }
        }

        /// Goes to the picture shown at a moment.
        public func go(to seconds: Double) throws {
            if shown.map({ seconds < $0.at - 0.0005 }) ?? true {
                let reader = try AVAssetReader(asset: movie.asset), output = Movie.output(movie.track)
                output.alwaysCopiesSampleData = false
                reader.timeRange = CMTimeRange(start: CMTime(seconds: max(0, seconds - 0.1), preferredTimescale: 60_000), end: .positiveInfinity)
                reader.add(output)
                guard reader.startReading(), let first = Movie.next(output) else { throw Movie.unreadable(movie.file) }
                (self.reader, self.output, shown, coming) = (reader, output, first, Movie.next(output))
                number += 1
            }
            var latest: CVPixelBuffer?
            while let frame = coming, frame.at <= seconds + 0.0005 { (shown!.at, latest, coming) = (frame.at, frame.pixels, output.flatMap(Movie.next)) }
            guard let latest else { return }
            if !Movie.same(latest, shown!.pixels) { number += 1 }
            shown!.pixels = latest
        }

        /// The picture it is at.
        /// - draw: changes a copy of it first.
        public func image(draw: ((CVPixelBuffer) -> Void)? = nil) throws -> CGImage {
            if draw == nil, let made, made.number == number { return made.image }
            guard var pixels = shown?.pixels else { throw Movie.unreadable(movie.file) }
            if let draw {
                var copy: CVPixelBuffer?
                CVPixelBufferCreate(nil, CVPixelBufferGetWidth(pixels), CVPixelBufferGetHeight(pixels), kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
                                    [kCVPixelBufferIOSurfacePropertiesKey: [String: Int]()] as CFDictionary, &copy)
                guard let copy, Movie.copy(pixels, to: copy) else { throw Movie.unreadable(movie.file) }
                draw(copy)
                pixels = copy
            }
            var image: CGImage?
            VTCreateCGImageFromCVPixelBuffer(pixels, options: nil, imageOut: &image)
            guard let image else { throw Movie.unreadable(movie.file) }
            if draw == nil { made = (number, image) }
            return image
        }
    }

    private static func same(_ one: CVPixelBuffer, _ other: CVPixelBuffer) -> Bool {
        CVPixelBufferLockBaseAddress(one, .readOnly)
        CVPixelBufferLockBaseAddress(other, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(one, .readOnly); CVPixelBufferUnlockBaseAddress(other, .readOnly) }
        return (0..<CVPixelBufferGetPlaneCount(one)).allSatisfy { plane in
            guard let a = CVPixelBufferGetBaseAddressOfPlane(one, plane), let b = CVPixelBufferGetBaseAddressOfPlane(other, plane) else { return false }
            let (row, next) = (CVPixelBufferGetBytesPerRowOfPlane(one, plane), CVPixelBufferGetBytesPerRowOfPlane(other, plane))
            // Two numbers for each colour, one for each brightness.
            let width = CVPixelBufferGetWidthOfPlane(one, plane) * (plane == 0 ? 1 : 2)
            return (0..<CVPixelBufferGetHeightOfPlane(one, plane)).allSatisfy { memcmp(a + $0 * row, b + $0 * next, width) == 0 }
        }
    }

    /// When the picture changed enough to see, in seconds. `simctl` also writes frames of a screen that holds still, and its encoder draws the edges in each a little differently.
    /// Each is compared with the last one that counted, so that what changes slowly adds up.
    public func changes() throws -> [Double] {
        let reader = try AVAssetReader(asset: asset), frames = Self.output(track)
        frames.alwaysCopiesSampleData = false
        reader.add(frames)
        guard reader.startReading() else { throw Self.unreadable(file) }
        var found: [Double] = [], last: CVPixelBuffer?
        while let frame = autoreleasepool(invoking: { Self.next(frames) }) {
            if let last, !Self.differ(last, frame.pixels) { continue }
            found.append(frame.at)
            last = frame.pixels
        }
        guard reader.status == .completed else { throw Self.unreadable(file) }
        return found
    }

    /// Whether any block of 16 by 16 pixels differs by more than 6 levels of 255 on average, in brightness or in one of the two colours. Measured on iOS 27.3: about 5 at most on a screen that holds still.
    private static func differ(_ one: CVPixelBuffer, _ other: CVPixelBuffer) -> Bool {
        CVPixelBufferLockBaseAddress(one, .readOnly)
        CVPixelBufferLockBaseAddress(other, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(one, .readOnly); CVPixelBufferUnlockBaseAddress(other, .readOnly) }
        return (0..<CVPixelBufferGetPlaneCount(one)).contains { plane in
            guard let a = CVPixelBufferGetBaseAddressOfPlane(one, plane), let b = CVPixelBufferGetBaseAddressOfPlane(other, plane) else { return true }
            let (row, next) = (CVPixelBufferGetBytesPerRowOfPlane(one, plane), CVPixelBufferGetBytesPerRowOfPlane(other, plane))
            // The colours are at half the size, and take turns: a block is 16 bytes wide in both, and 8 lines high in theirs.
            let isColour = plane == 1, lines = isColour ? 8 : 16, limit: Int32 = 6 * (isColour ? 64 : 256)
            let width = CVPixelBufferGetWidthOfPlane(one, plane) * (isColour ? 2 : 1), height = CVPixelBufferGetHeightOfPlane(one, plane)
            for top in stride(from: 0, to: height, by: lines) {
                for left in stride(from: 0, to: width, by: 16) {
                    var sums = SIMD16<UInt16>()
                    for line in top..<min(top + lines, height) {
                        let from = a + line * row + left, to = b + line * next + left
                        if left + 16 <= width {
                            let x = from.loadUnaligned(as: SIMD16<UInt8>.self), y = to.loadUnaligned(as: SIMD16<UInt8>.self)
                            sums &+= SIMD16<UInt16>(truncatingIfNeeded: pointwiseMax(x, y) &- pointwiseMin(x, y))
                        } else {
                            for index in 0..<width - left {
                                sums[index] += UInt16(abs(Int(from.load(fromByteOffset: index, as: UInt8.self)) - Int(to.load(fromByteOffset: index, as: UInt8.self))))
                            }
                        }
                    }
                    let even = Int32(sums.evenHalf.wrappedSum()), odd = Int32(sums.oddHalf.wrappedSum())
                    if isColour ? max(even, odd) > limit : even + odd > limit { return true }
                }
            }
            return false
        }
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

    public static func empty(from pool: CVPixelBufferPool) -> CVPixelBuffer? {
        var made: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, pool, &made)
        return made
    }

    /// One a decoder still needs, or that is shown again, isn't drawn on.
    private static func copy(_ source: CVPixelBuffer, from pool: CVPixelBufferPool) -> CVPixelBuffer? {
        guard let made = empty(from: pool), copy(source, to: made) else { return nil }
        return made
    }

    private static func copy(_ source: CVPixelBuffer, to made: CVPixelBuffer) -> Bool {
        CVPixelBufferLockBaseAddress(source, .readOnly)
        CVPixelBufferLockBaseAddress(made, [])
        defer { CVPixelBufferUnlockBaseAddress(source, .readOnly); CVPixelBufferUnlockBaseAddress(made, []) }
        for plane in 0..<CVPixelBufferGetPlaneCount(source) {
            guard let from = CVPixelBufferGetBaseAddressOfPlane(source, plane), let to = CVPixelBufferGetBaseAddressOfPlane(made, plane) else { return false }
            let (row, other) = (CVPixelBufferGetBytesPerRowOfPlane(source, plane), CVPixelBufferGetBytesPerRowOfPlane(made, plane))
            for line in 0..<min(CVPixelBufferGetHeightOfPlane(source, plane), CVPixelBufferGetHeightOfPlane(made, plane)) {
                memcpy(to + line * other, from + line * row, min(row, other))
            }
        }
        CVBufferPropagateAttachments(source, made)
        return true
    }
}
