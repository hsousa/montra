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
    /// The Dynamic Island is in the picture, as a black pill. `simctl` has SpringBoard hide it for each screenshot, and
    /// doesn't wait: a slow SpringBoard, or another screenshot that ends just then, leaves it in.
    var hasIsland: Bool
    /// The home indicator is in the picture. It hides about 1.5 s after a launch, but can stay for good (see `attention.c`).
    var hasIndicator: Bool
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
        hasIsland = Self.island(width, height) { x, y in
            let pixel = pixels[y * row + x]
            return pixel & 0xFF < 4 && pixel >> 8 & 0xFF < 4 && pixel >> 16 & 0xFF < 4
        }
        hasIndicator = Self.indicator(width, height) { x, y in pixels[y * row + x] }
    }

    /// Looks for the island where the device has it. Measured on iOS 27.3, in pixels: 376 by 110, 42 from the top, or from a
    /// side once turned; on the Duo's outer screen a circle of 111 by the top right corner. The inner screen has none.
    /// On black it isn't found, and isn't seen either.
    private static func island(_ width: Int, _ height: Int, black: (Int, Int) -> Bool) -> Bool {
        let short = min(width, height), long = max(width, height), upright = height > width
        let isDuo = (short, long) == (1398, 2034)
        guard isDuo || short > 1000 && long > short * 2 else { return false } // iPads, and iPhones with a Home button
        // Hidden, it is a black point in a corner of the screen: then a pill is the app's own.
        let hidden = [(0, 0), (width - 1, 0), (0, height - 1), (width - 1, height - 1)].contains { x, y in
            func inward(_ steps: Int) -> (Int, Int) { (x == 0 ? steps : x - steps, y == 0 ? steps : y - steps) }
            let end = inward(2), past = inward(4)
            return black(x, y) && black(end.0, end.1) && !black(past.0, past.1)
        }
        if hidden { return false }
        /// - depth: from the edge the island is at. - along: on that edge.
        func pill(centre: Int, length: ClosedRange<Int>, black: (_ depth: Int, _ along: Int) -> Bool) -> Bool {
            guard let top = (1..<180).first(where: { black($0, centre) }), top > 1,
                  let bottom = (top..<top + 140).first(where: { !black($0, centre) }), 90...130 ~= bottom - top else { return false }
            let middle = (top + bottom) / 2
            guard let before = (1...length.upperBound).first(where: { !black(middle, centre - $0) }),
                  let after = (1...length.upperBound).first(where: { !black(middle, centre + $0) }),
                  abs(before - after) <= 4, length ~= before + after - 1 else { return false }
            // Round ends, not a box.
            return [top + 2, bottom - 3].allSatisfy { !black($0, centre - before + 3) && !black($0, centre + after - 3) }
        }
        let length = isDuo ? 90...130 : 250...420
        // From the left of the edge as the device is held upright.
        let centre = isDuo ? 1254 : short / 2
        if upright { return pill(centre: centre, length: length) { black($1, $0) } }
        return pill(centre: short - 1 - centre, length: length) { black($0, $1) } || pill(centre: centre, length: length) { black(width - 1 - $0, $1) }
    }

    /// Looks for the bar at the foot of the screen, in the middle. Measured on iOS 27.3, in pixels: 15 high and 24 from the edge,
    /// 11 and 15 on an iPad, and 25 to 36% of the width. It is darker than what it covers, or lighter on black, by 28 levels or
    /// more, and its shade can change along it.
    private static func indicator(_ width: Int, _ height: Int, pixel: (Int, Int) -> UInt32) -> Bool {
        guard min(width, height) > 600 else { return false }
        func differ(_ a: UInt32, _ b: UInt32) -> Bool {
            [0, 8, 16].contains { abs(Int(a >> $0 & 0xFF) - Int(b >> $0 & 0xFF)) > 8 }
        }
        return [(15, 24), (11, 15)].contains { thick, below in
            let top = height - below - thick, middle = top + thick / 2, centre = width / 2
            func isBar(_ x: Int) -> Bool {
                let bar = pixel(x, middle)
                return differ(bar, pixel(x, top - 2)) && differ(bar, pixel(x, top + thick + 1))
            }
            let reach = 1...width / 5
            guard isBar(centre), let before = reach.first(where: { !isBar(centre - $0) }), let after = reach.first(where: { !isBar(centre + $0) }),
                  abs(before - after) <= 3, width * 23 / 100...width * 38 / 100 ~= before + after - 1 else { return false }
            // Round ends, not a box.
            return [centre - before + 1, centre + after - 1].allSatisfy { !differ(pixel($0, top), pixel($0, top - 2)) }
        }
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
