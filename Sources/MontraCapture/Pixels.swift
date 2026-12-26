import CoreGraphics
import Foundation
import ImageIO
import MontraCore

/// A decoded screenshot, compared by its pixels: PNG files can differ while the image doesn't.
struct Pixels: Equatable {
    var width: Int
    var height: Int
    var fingerprint: String
    /// One flat colour away from the status bar and the edges: a launch screen, not the app.
    /// The Duo's outer screen has its status bar in a column on the right, from 84% of the width on.
    var isBlank: Bool
    private var bytes: Data

    init(png: Data) throws {
        guard let source = CGImageSourceCreateWithData(png as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
              let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
                                      bytesPerRow: image.width * 4, space: image.colorSpace?.model == .rgb ? image.colorSpace! : CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw MontraError(.runFailed, "the screenshot is not a readable image", fix: "Restart the simulator, then run it again.")
        }
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        (width, height) = (image.width, image.height)
        let count = width * height
        bytes = Data(bytes: context.data!, count: count * 4)
        fingerprint = Fingerprint.of(bytes)
        let pixels = UnsafeBufferPointer(start: context.data!.bindMemory(to: UInt32.self, capacity: count), count: count)
        let row = width, columns = width / 5..<max(width * 4 / 5, 1), first = pixels[height / 2 * width + width / 2]
        isBlank = (height / 8..<max(height * 7 / 8, 1)).allSatisfy { y in columns.allSatisfy { pixels[y * row + $0] == first } }
    }

    static func == (a: Pixels, b: Pixels) -> Bool { a.fingerprint == b.fingerprint && a.width == b.width && a.height == b.height }

    /// Whether the two can't be told apart: the simulator's rendering varies between runs by a level
    /// or two of 255, and by up to 16 along a few edges. In the status bar, which montra sets itself, an iPad's Wi-Fi
    /// symbol can also sit a fraction of a pixel to the side.
    func looksLike(_ other: Pixels) -> Bool {
        if self == other { return true }
        guard (width, height) == (other.width, other.height) else { return false }
        return bytes.withUnsafeBytes { a in
            other.bytes.withUnsafeBytes { b in
                var allowed = width * height / 10_000, moved = width / 2
                let statusBar = height / 42 * (a.count / height)
                for index in 0..<a.count {
                    let difference = abs(Int(a[index]) - Int(b[index]))
                    if difference <= 2 { continue }
                    if index < statusBar, difference > 16 {
                        moved -= 1
                        if moved < 0 { return false }
                        continue
                    }
                    allowed -= 1
                    if difference > 16 || allowed < 0 { return false }
                }
                return true
            }
        }
    }

    /// The share of the image that looks different from afar, 0 to 1: other words hardly count, another page does.
    func difference(from other: Pixels) -> Double {
        self == other ? 0 : fromAfar().difference(from: other.fromAfar())
    }

    /// An image seen from afar, small enough to keep one for every language.
    struct Glance {
        var width: Int
        var height: Int
        /// The average colour of each cell of a 24 by 48 grid; empty for an image smaller than that.
        var cells: [[Int]]

        func difference(from other: Glance) -> Double {
            guard (width, height) == (other.width, other.height), !cells.isEmpty else { return 1 }
            return Double(cells.indices.count { index in (0..<3).contains { abs(cells[index][$0] - other.cells[index][$0]) > 40 } }) / Double(cells.count)
        }
    }

    func fromAfar() -> Glance {
        guard width >= 24, height >= 48 else { return Glance(width: width, height: height, cells: []) }
        let cells = bytes.withUnsafeBytes { bytes in
            (0..<48).flatMap { row in
                (0..<24).map { column in
                    var sum = [0, 0, 0], count = 0
                    // Every fourth pixel is plenty.
                    for y in stride(from: height * row / 48, to: height * (row + 1) / 48, by: 4) {
                        for x in stride(from: width * column / 24, to: width * (column + 1) / 24, by: 4) {
                            for part in 0..<3 { sum[part] += Int(bytes[(y * width + x) * 4 + part]) }
                            count += 1
                        }
                    }
                    return sum.map { $0 / max(count, 1) }
                }
            }
        }
        return Glance(width: width, height: height, cells: cells)
    }

    /// Size alone, without decoding.
    static func size(_ png: Data) throws -> (width: Int, height: Int) {
        guard let source = CGImageSourceCreateWithData(png as CFData, nil),
              let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = info[kCGImagePropertyPixelWidth] as? Int, let height = info[kCGImagePropertyPixelHeight] as? Int else {
            throw MontraError(.runFailed, "the screenshot is not a readable image", fix: "Restart the simulator, then run it again.")
        }
        return (width, height)
    }
}
