import AppKit
import CoreText
import CoreVideo
import Foundation
import ImageIO
import MontraCore

/// A layer with everything it needs: pictures loaded, text laid out.
struct Element {
    enum Content { case text(Typeset, Layer.Align), picture(CGImage), symbol(SymbolArt), svg(NSImageRep), model(ModelShot), shape, group([Element]) }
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
        draw([(background, elements, 1)], canvas, context)

        let data = NSMutableData()
        guard let image = context.makeImage(),
              let destination = CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil) else { throw failed }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { throw failed }
        return data as Data
    }

    /// A frame of a video: 32-bit BGRA.
    /// - slides: bottom to top, each with how much of it shows.
    static func frame(on pixels: CVPixelBuffer, canvas: [Int], _ slides: [(background: Fill, elements: [Element], share: Double)]) throws {
        CVPixelBufferLockBaseAddress(pixels, [])
        defer { CVPixelBufferUnlockBaseAddress(pixels, []) }
        guard let context = CGContext(data: CVPixelBufferGetBaseAddress(pixels), width: canvas[0], height: canvas[1], bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(pixels),
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else {
            throw MontraError(.runFailed, "the frame could not be drawn", fix: "Free some memory, then run it again.")
        }
        draw(slides, canvas, context)
    }

    /// A part of a canvas, with nothing behind the element.
    static func clear(_ box: CGRect, _ element: Element) -> CGImage? {
        Picture.make(Int(box.width), Int(box.height)) { context in
            context.interpolationQuality = .high
            context.translateBy(x: 0, y: box.height)
            context.scaleBy(x: 1, y: -1)
            context.translateBy(x: -box.minX, y: -box.minY)
            draw(element, context)
        }
    }

    private static func draw(_ slides: [(background: Fill, elements: [Element], share: Double)], _ canvas: [Int], _ context: CGContext) {
        context.interpolationQuality = .high
        context.setShouldSmoothFonts(false)
        // Down is positive, as in the scene.
        context.translateBy(x: 0, y: Double(canvas[1]))
        context.scaleBy(x: 1, y: -1)
        for slide in slides {
            context.saveGState()
            if slide.share < 1 {
                context.setAlpha(slide.share)
                context.beginTransparencyLayer(auxiliaryInfo: nil)
            }
            paint(slide.background, CGRect(x: 0, y: 0, width: canvas[0], height: canvas[1]), context)
            for element in slide.elements { draw(element, context) }
            if slide.share < 1 { context.endTransparencyLayer() }
            context.restoreGState()
        }
    }

    private static func draw(_ element: Element, _ context: CGContext) {
        let layer = element.layer
        let bounds = CGRect(x: 0, y: 0, width: layer.width, height: element.height)
        context.saveGState()
        defer { context.restoreGState() }
        context.translateBy(x: (layer.x ?? 0) + bounds.midX, y: (layer.y ?? 0) + bounds.midY)
        context.rotate(by: (layer.rotate ?? 0) * .pi / 180)
        if let scale = layer.scale { context.scaleBy(x: scale, y: scale) }
        context.translateBy(x: -bounds.midX, y: -bounds.midY)

        // The shadow and the opacity are of the layer as a whole.
        let whole = layer.shadow != nil || (layer.opacity ?? 1) < 1
        if whole {
            context.setAlpha(layer.opacity ?? 1)
            if let shadow = layer.shadow {
                // Core Graphics wants the offset in the image's own directions; ours turns with the layer.
                let offset = CGSize(width: shadow.x ?? 0, height: shadow.y ?? 0).applying(context.ctm)
                // It doesn't scale the blur.
                let ctm = context.ctm, scale = abs(ctm.a * ctm.d - ctm.b * ctm.c).squareRoot()
                context.setShadow(offset: offset, blur: (shadow.blur ?? 0) * scale, color: shadow.color.cgColor)
            }
            context.beginTransparencyLayer(auxiliaryInfo: nil)
        }
        let corners = layer.corners ?? .circular, shape = corners.outline(bounds, layer.radius ?? 0)
        let position = layer.stroke?.position ?? .outside
        if let stroke = layer.stroke, position == .outside {
            // Reaches one pixel under the content: two soft edges side by side would let the background through.
            var under = 1.0
            if case .shape = element.content, layer.fill == nil { under = 0 } // where it would show
            let middle = (stroke.width - under) / 2
            context.addPath(corners.outline(bounds.insetBy(dx: -middle, dy: -middle), layer.radius.map { $0 + middle } ?? 0))
            context.setStrokeColor(stroke.color.cgColor)
            context.setLineWidth(stroke.width + under)
            context.strokePath()
        }
        // A solid stroke inside hides the last pixel of the content, which would show through its soft edge.
        let hides = position == .inside && layer.stroke!.width >= 2 && layer.stroke!.color.alpha == 1 && min(bounds.width, bounds.height) > 2
        let cut = hides ? corners.outline(bounds.insetBy(dx: 1, dy: 1), (layer.radius ?? 0) - 1) : shape
        if let fill = layer.fill {
            context.saveGState()
            context.addPath(cut)
            context.clip()
            paint(fill, bounds, context)
            context.restoreGState()
        }
        switch element.content {
        case .shape: break
        case .text(let text, let align): draw(text, align, layer.width, context) // Letters may reach outside, so never cut.
        case .picture(let image):
            context.saveGState()
            context.addPath(cut)
            context.clip()
            context.translateBy(x: 0, y: bounds.height)
            context.scaleBy(x: 1, y: -1)
            context.draw(image, in: bounds)
            context.restoreGState()
        case .symbol(let symbol):
            context.saveGState()
            context.addPath(cut)
            context.clip()
            context.translateBy(x: 0, y: bounds.height)
            context.scaleBy(x: 1, y: -1)
            symbol.draw(context)
            context.restoreGState()
        case .svg(let art):
            context.saveGState()
            context.addPath(cut)
            context.clip()
            context.translateBy(x: 0, y: bounds.height)
            context.scaleBy(x: 1, y: -1)
            art.draw(in: bounds, on: context)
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
            if layer.clip ?? true {
                context.addPath(cut)
                context.clip()
            }
            for element in elements { draw(element, context) }
            context.restoreGState()
        }
        // On top of the content.
        if let stroke = layer.stroke, position != .outside {
            context.saveGState()
            if position == .inside {
                // Half of twice the width, so that its edge is the layer's own however wide it is.
                context.addPath(shape)
                context.clip()
            }
            context.addPath(shape)
            context.setStrokeColor(stroke.color.cgColor)
            context.setLineWidth(position == .inside ? stroke.width * 2 : stroke.width)
            context.strokePath()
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
