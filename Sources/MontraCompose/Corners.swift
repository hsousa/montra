import CoreGraphics
import MontraCore
import SwiftUI

extension Config.Corners {
    /// A rectangle with these corners. The radius is at most half of its shorter side.
    func outline(_ rect: CGRect, _ radius: Double) -> CGPath {
        let radius = max(0, min(radius, rect.width / 2, rect.height / 2))
        return switch self {
        case .circular: CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
        case .continuous: SwiftUI.Path(roundedRect: rect, cornerRadius: radius, style: .continuous).cgPath
        }
    }
}

/// An element cut out of a capture along the edge iOS drew it with. The pixels of that edge have some of what is behind the element
/// in them, which would show as a fringe on another background.
enum Cutout {
    /// iOS draws continuous corners a fraction of a pixel further in than the path of the same radius. Measured on iOS 27.3, on a white
    /// widget of 84 pixels' radius: this radius comes closest, and leaves a third of the pixels that have the wallpaper in them.
    static let tighter = 1.006

    /// Colours with their transparency apart, so that none is lost in a soft edge. nil when it can't be drawn.
    static func make(_ image: CGImage, _ outline: CGPath) -> CGImage? {
        let (width, height) = (image.width, image.height), whole = CGRect(x: 0, y: 0, width: width, height: height), space = CGColorSpace(name: CGColorSpace.sRGB)!
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let shape = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return nil }
        context.draw(image, in: whole)
        shape.setFillColor(gray: 1, alpha: 1)
        shape.addPath(outline)
        shape.fillPath()
        let colors = context.data!.assumingMemoryBound(to: SIMD4<UInt8>.self), cover = shape.data!.assumingMemoryBound(to: UInt8.self)
        // One that is see-through itself, which only the project's own file can be, has no edge to clean.
        if (0..<width * height).contains(where: { colors[$0].w < 255 }) {
            context.clear(whole)
            context.addPath(outline)
            context.clip()
            context.draw(image, in: whole)
            return context.makeImage()
        }

        func near(_ place: Int, _ reach: Int, where wanted: (Int) -> Bool) -> Int? {
            let (x, y) = (place % width, place / width)
            var best: Int?, least = Int.max
            for row in max(0, y - reach)...min(height - 1, y + reach) {
                for column in max(0, x - reach)...min(width - 1, x + reach) {
                    let away = (row - y) * (row - y) + (column - x) * (column - x)
                    if away < least, wanted(row * width + column) { (best, least) = (row * width + column, away) }
                }
            }
            return best
        }
        let soft = (0..<width * height).filter { cover[$0] < 255 && cover[$0] > 0 }
        // iOS begins to fade a fraction of a pixel further in than Core Graphics. So a pixel next to the soft ones can be mixed too; one
        // that isn't between the colours on its two sides is the element's own, such as a thin line around it.
        var beside = Set<Int>()
        for place in soft {
            let (x, y) = (place % width, place / width)
            for row in max(0, y - 1)...min(height - 1, y + 1) { for column in max(0, x - 1)...min(width - 1, x + 1) where cover[row * width + column] == 255 { beside.insert(row * width + column) } }
            // Where the curve ends in a straight side, iOS goes on fading for some pixels more.
            if y == 0 || y == height - 1 { for column in max(0, x - 4)...min(width - 1, x + 4) where cover[y * width + column] == 255 { beside.insert(y * width + column) } }
            if x == 0 || x == width - 1 { for row in max(0, y - 4)...min(height - 1, y + 4) where cover[row * width + x] == 255 { beside.insert(row * width + x) } }
        }
        var cleaned: [Int: SIMD4<UInt8>] = [:]
        for place in beside {
            guard let inner = near(place, 3, where: { cover[$0] == 255 && !beside.contains($0) }), let outer = near(place, 6, where: { cover[$0] == 0 }) ?? near(place, 40, where: { cover[$0] == 0 }) else { continue }
            let own = SIMD4<Float>(colors[place]), inside = SIMD4<Float>(colors[inner]), way = SIMD4<Float>(colors[outer]) - inside, length = (way * way).sum()
            guard length > 0 else { continue }
            // By hue first: that tells how much of a coloured background is in it, also where the element has a lighter rim.
            func hue(_ color: SIMD4<Float>) -> SIMD4<Float> { SIMD4(lowHalf: color.lowHalf, highHalf: SIMD2(color.z, 0)) - SIMD4(SIMD3(repeating: (color.x + color.y + color.z) / 3), 0) }
            let shift = hue(own - inside), pull = hue(way), strength = (pull * pull).sum()
            if strength > 900 {
                let share = (shift * pull).sum() / strength, rest = shift - pull * share
                guard share > 0.01, share < 0.5, (rest * rest).sum() < 100 else { continue }
                let clean = (own - SIMD4<Float>(colors[outer]) * share) / (1 - share)
                cleaned[place] = SIMD4<UInt8>(clamping: SIMD4<Int32>(clean.clamped(lowerBound: .zero, upperBound: SIMD4(repeating: 255)).rounded(.toNearestOrEven)))
                continue
            }
            let share = ((own - inside) * way).sum() / length, rest = own - inside - way * share
            if share > 0, share < 0.35, (rest * rest).sum() < 100 { cleaned[place] = colors[inner] }
        }
        for (place, color) in cleaned { colors[place] = color }
        let taken = soft.map { place in near(place, 6) { cover[$0] == 255 }.map { colors[$0] } ?? colors[place] }
        for (place, color) in zip(soft, taken) { colors[place] = color }
        for place in 0..<width * height { if cover[place] == 0 { colors[place] = .zero } else { colors[place].w = cover[place] } }

        let bytes = Data(bytes: context.data!, count: width * height * 4)
        guard let provider = CGDataProvider(data: bytes as CFData) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4, space: space,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue), provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }
}
