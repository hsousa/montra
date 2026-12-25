import CoreGraphics
import CoreText
import Foundation
import ImageIO
import MontraCore

/// A layer with everything it needs: pictures loaded, text laid out.
struct Element {
    enum Content { case text(Typeset, Layer.Align), picture(CGImage), model(ModelShot), shape, group([Element]) }
    var layer: Layer
    var height: Double
    var content: Content
}

/// Draws on the CPU. SwiftUI's ImageRenderer uses the GPU, and on an overloaded Mac it returned a black image
/// without an error.
enum Draw {
    /// A PNG without alpha, which App Store Connect rejects.
    static func png(canvas: [Int], background: Fill, _ elements: [Element]) throws -> Data {
        let (width, height) = (canvas[0], canvas[1])
        let failed = MontraError(.runFailed, "the slide could not be drawn", fix: "Check the canvas size and free some memory, then run it again.")
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { throw failed }
        context.interpolationQuality = .high
        context.setShouldSmoothFonts(false)
        // Down is positive, as in the scene.
        context.translateBy(x: 0, y: Double(height))
        context.scaleBy(x: 1, y: -1)
        paint(background, CGRect(x: 0, y: 0, width: width, height: height), context)
        for element in elements { draw(element, context) }

        let data = NSMutableData()
        guard let image = context.makeImage(),
              let destination = CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil) else { throw failed }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { throw failed }
        return data as Data
    }

    private static func draw(_ element: Element, _ context: CGContext) {
        let layer = element.layer
        let bounds = CGRect(x: 0, y: 0, width: layer.width, height: element.height)
        context.saveGState()
        defer { context.restoreGState() }
        context.translateBy(x: (layer.x ?? 0) + bounds.midX, y: (layer.y ?? 0) + bounds.midY)
        context.rotate(by: (layer.rotate ?? 0) * .pi / 180)
        context.translateBy(x: -bounds.midX, y: -bounds.midY)

        // The shadow and the opacity are of the layer as a whole.
        let whole = layer.shadow != nil || (layer.opacity ?? 1) < 1
        if whole {
            context.setAlpha(layer.opacity ?? 1)
            if let shadow = layer.shadow {
                // Core Graphics wants the offset in the image's own directions; ours turns with the layer.
                let offset = CGSize(width: shadow.x ?? 0, height: shadow.y ?? 0).applying(context.ctm)
                context.setShadow(offset: offset, blur: shadow.blur ?? 0, color: shadow.color.cgColor)
            }
            context.beginTransparencyLayer(auxiliaryInfo: nil)
        }
        let shape = outline(bounds, layer.radius ?? 0)
        if let stroke = layer.stroke {
            // Reaches one pixel under the content: two soft edges side by side would let the background through.
            let middle = (stroke.width - 1) / 2
            context.addPath(outline(bounds.insetBy(dx: -middle, dy: -middle), layer.radius.map { $0 + middle } ?? 0))
            context.setStrokeColor(stroke.color.cgColor)
            context.setLineWidth(stroke.width + 1)
            context.strokePath()
        }
        if let fill = layer.fill {
            context.saveGState()
            context.addPath(shape)
            context.clip()
            paint(fill, bounds, context)
            context.restoreGState()
        }
        switch element.content {
        case .shape: break
        case .text(let text, let align): draw(text, align, layer.width, context) // Letters may reach outside, so never cut.
        case .picture(let image):
            context.saveGState()
            context.addPath(shape)
            context.clip()
            context.translateBy(x: 0, y: bounds.height)
            context.scaleBy(x: 1, y: -1)
            context.draw(image, in: bounds)
            context.restoreGState()
        case .model(let shot):
            guard let image = shot.image else { break }
            context.saveGState()
            context.translateBy(x: 0, y: shot.frame.maxY)
            context.scaleBy(x: 1, y: -1)
            context.draw(image, in: CGRect(origin: CGPoint(x: shot.frame.minX, y: 0), size: shot.frame.size))
            context.restoreGState()
        case .group(let elements):
            context.saveGState()
            context.addPath(shape)
            context.clip()
            for element in elements { draw(element, context) }
            context.restoreGState()
        }
        if whole { context.endTransparencyLayer() }
    }

    /// Fills `rect`, and whatever the caller clipped it to.
    private static func paint(_ fill: Fill, _ rect: CGRect, _ context: CGContext) {
        switch fill {
        case .color(let paint):
            context.setFillColor(paint.cgColor)
            context.fill(rect)
        case .gradient(let gradient):
            let colors = gradient.stops.map(\.color.cgColor) as CFArray
            guard let blend = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB)!, colors: colors, locations: gradient.stops.map { CGFloat($0.at) }) else { return }
            let beyond: CGGradientDrawingOptions = [.drawsBeforeStartLocation, .drawsAfterEndLocation]
            context.saveGState()
            defer { context.restoreGState() }
            context.clip(to: rect)
            switch gradient.gradient {
            case .linear:
                // Long enough to reach the corners, as in CSS.
                let angle = (gradient.angle ?? 0) * .pi / 180, way = CGVector(dx: -sin(angle), dy: cos(angle))
                let half = (abs(rect.width * way.dx) + abs(rect.height * way.dy)) / 2
                context.drawLinearGradient(blend, start: CGPoint(x: rect.midX - way.dx * half, y: rect.midY - way.dy * half),
                                           end: CGPoint(x: rect.midX + way.dx * half, y: rect.midY + way.dy * half), options: beyond)
            case .radial:
                let center = gradient.center ?? [0.5, 0.5]
                let radii = gradient.radii ?? [rect.width / 2 * 2.0.squareRoot(), rect.height / 2 * 2.0.squareRoot()]
                context.translateBy(x: rect.minX + center[0] * rect.width, y: rect.minY + center[1] * rect.height)
                context.scaleBy(x: 1, y: radii[1] / radii[0])
                context.drawRadialGradient(blend, startCenter: .zero, startRadius: 0, endCenter: .zero, endRadius: radii[0], options: beyond)
            }
        }
    }

    private static func outline(_ rect: CGRect, _ radius: Double) -> CGPath {
        let radius = min(radius, rect.width / 2, rect.height / 2)
        return CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
    }

    private static func draw(_ text: Typeset, _ align: Layer.Align, _ width: Double, _ context: CGContext) {
        context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        for (index, line) in text.lines.enumerated() {
            let top = Double(index) * text.lineHeight
            context.textPosition = CGPoint(x: text.inset(index, align, in: width),
                                           y: top + (text.lineHeight - text.ascent - text.descent) / 2 + text.ascent)
            CTLineDraw(line, context)
        }
    }
}

extension Typeset {
    func inset(_ line: Int, _ align: Layer.Align, in width: Double) -> Double {
        switch align {
        case .left: 0
        case .center: (width - widths[line]) / 2
        case .right: width - widths[line]
        }
    }
}
