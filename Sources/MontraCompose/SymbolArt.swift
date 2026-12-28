import AppKit
import MontraCore

/// An SF Symbol as wide as its layer, or as large as fits in the middle of it when the layer has a height.
struct SymbolArt {
    private let symbol: NSImage
    /// Of the layer, and where the symbol goes in it.
    let size: CGSize
    private let place: CGRect

    init(_ layer: Layer, _ file: String, _ field: String) throws {
        let name = layer.symbol!, weight: NSFont.Weight = switch layer.weight ?? .regular {
        case .regular: .regular
        case .medium: .medium
        case .semibold: .semibold
        case .bold: .bold
        case .heavy: .heavy
        case .black: .black
        }
        let color = NSColor(cgColor: layer.color!.cgColor) ?? .black
        let look = NSImage.SymbolConfiguration(pointSize: 100, weight: weight).applying(.init(paletteColors: [color]))
        guard let symbol = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(look) else {
            throw MontraError(.badConfig, "no symbol \"\(name)\" on this Mac", file: file, field: "\(field).symbol", fix: "Copy its name from the SF Symbols app.")
        }
        let shape = symbol.size.height / symbol.size.width, height = layer.height ?? layer.width * shape
        let wide = min(layer.width, height / shape), high = wide * shape
        // Whole pixels, which is where slides made before have it.
        (self.symbol, size) = (symbol, CGSize(width: layer.width, height: layer.height ?? height.rounded(.up)))
        place = CGRect(x: (layer.width - wide) / 2, y: (height - high) / 2, width: wide, height: high)
    }

    /// As shapes and not a picture, so that it is sharp however the context is scaled and turned. From the bottom left corner.
    func draw(_ context: CGContext) {
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        symbol.draw(in: place)
        NSGraphicsContext.restoreGraphicsState()
    }
}

extension NSImageRep {
    /// An SVG's draws shapes, where the NSImage around it makes a small picture first and enlarges that.
    func draw(in rect: CGRect, on context: CGContext) {
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        draw(in: rect)
        NSGraphicsContext.restoreGraphicsState()
    }
}
