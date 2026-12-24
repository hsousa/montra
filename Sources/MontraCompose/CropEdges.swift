import CoreGraphics

/// Whether a crop's edges look the same on two captures of one screen.
enum CropEdges {
    /// The edges where more than 2% of the pixels clearly differ.
    static func differing(_ image: CGImage, _ reference: CGImage, _ crop: CGRect) -> [String] {
        let edges = [
            ("top", CGRect(x: crop.minX, y: crop.minY, width: crop.width, height: 1)),
            ("bottom", CGRect(x: crop.minX, y: crop.maxY - 1, width: crop.width, height: 1)),
            ("left edge", CGRect(x: crop.minX, y: crop.minY, width: 1, height: crop.height)),
            ("right edge", CGRect(x: crop.maxX - 1, y: crop.minY, width: 1, height: crop.height)),
        ]
        return edges.compactMap { name, edge in
            guard let one = pixels(image, edge), let two = pixels(reference, edge) else { return nil }
            let different = stride(from: 0, to: one.count, by: 4).count { pixel in
                (0..<3).contains { abs(Int(one[pixel + $0]) - Int(two[pixel + $0])) > 24 }
            }
            return Double(different) > Double(one.count / 4) * 0.02 ? name : nil
        }
    }

    private static func pixels(_ image: CGImage, _ rect: CGRect) -> [UInt8]? {
        guard let part = image.cropping(to: rect) else { return nil }
        var bytes = [UInt8](repeating: 0, count: part.width * part.height * 4)
        let drawn = bytes.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(data: buffer.baseAddress, width: part.width, height: part.height, bitsPerComponent: 8, bytesPerRow: part.width * 4,
                                          space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }
            context.draw(part, in: CGRect(x: 0, y: 0, width: part.width, height: part.height))
            return true
        }
        return drawn ? bytes : nil
    }
}
