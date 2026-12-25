import AppKit
import MontraCore

/// Draws an SF Symbol as wide as its layer, or as large as fits in the middle of it when the layer has a height.
enum SymbolArt {
    static func image(_ layer: Layer, _ file: String, _ field: String) throws -> CGImage {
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
        guard let image = Picture.make(Int(layer.width.rounded(.up)), Int(height.rounded(.up)), { context in
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
            symbol.draw(in: NSRect(x: (layer.width - wide) / 2, y: (height - high) / 2, width: wide, height: high))
            NSGraphicsContext.restoreGraphicsState()
        }) else { throw MontraError(.runFailed, "the symbol could not be drawn", fix: "Free some memory, then run it again.") }
        return image
    }
}
