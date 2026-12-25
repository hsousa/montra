import AppKit
import MontraCore

/// Draws an SF Symbol as wide as its layer.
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
        let height = layer.width * symbol.size.height / symbol.size.width
        guard let image = Picture.make(Int(layer.width.rounded(.up)), Int(height.rounded(.up)), { context in
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
            symbol.draw(in: NSRect(x: 0, y: 0, width: layer.width, height: height))
            NSGraphicsContext.restoreGraphicsState()
        }) else { throw MontraError(.runFailed, "the symbol could not be drawn", fix: "Free some memory, then run it again.") }
        return image
    }
}
