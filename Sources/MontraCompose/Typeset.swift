import AppKit
import CoreText
import MontraCore

/// Text laid out by Core Text, so what the report measures is what gets drawn.
struct Typeset {
    var lines: [CTLine] = []
    var texts: [String] = []
    var widths: [Double] = []
    var size = 0.0
    var scale = 1.0
    var fits = true
    var ascent = 0.0, descent = 0.0
    var lineHeight = 0.0
    var height: Double { lineHeight * Double(lines.count) }

    init(_ copy: String, _ layer: Layer, locale: String) {
        let text = Self.parts(copy).map { ($0.strong, layer.uppercase == true ? $0.text.uppercased(with: Locale(identifier: locale)) : $0.text) }
        var layout: (string: NSAttributedString, lines: [NSRange])?
        // Shrinks in steps, to the floor.
        for percent in stride(from: 100.0, through: (layer.minScale ?? 0.7) * 100, by: -2) {
            scale = percent / 100
            size = layer.size! * scale
            lineHeight = size * (layer.lineHeight ?? 1.1)
            let string = Self.string(text, layer, size, locale)
            let breaker = Breaker(string, locale)
            if let lines = breaker.lines(in: layer.width), lines.count <= layer.maxLines ?? 3,
               Double(lines.count) * lineHeight <= layer.height ?? .infinity {
                layout = (string, breaker.balanced(lines, in: layer.width))
                break
            }
        }
        if layout == nil {
            fits = false
            let string = Self.string(text, layer, size, locale)
            layout = (string, Breaker(string, locale).lines(in: .infinity) ?? [])
        }
        let (string, ranges) = layout!
        for range in ranges {
            let line = NSMutableAttributedString(attributedString: string.attributedSubstring(from: range))
            while let last = line.string.unicodeScalars.last, CharacterSet.whitespacesAndNewlines.contains(last) {
                line.deleteCharacters(in: NSRange(location: line.length - 1, length: 1))
            }
            let made = CTLineCreateWithAttributedString(line)
            // Tracking is also added after the last letter, where it would push the line off centre.
            let trailing = line.length > 0 ? (layer.tracking ?? 0) * size : 0
            lines.append(made)
            texts.append(line.string)
            widths.append(CTLineGetTypographicBounds(made, nil, nil, nil) - trailing)
        }
        let font = Self.font(layer, size)
        (ascent, descent) = (font.ascender, -font.descender)
    }

    /// Splits copy at its `**` marks: `**A lead.** The rest.` A mark without a partner is text.
    static func parts(_ copy: String) -> [(strong: Bool, text: String)] {
        let pieces = copy.components(separatedBy: "**")
        guard pieces.count > 1 else { return [(false, copy)] }
        var parts = pieces.enumerated().map { (strong: $0.offset % 2 == 1, text: $0.element) }
        if pieces.count % 2 == 0 { parts[parts.count - 1] = (false, "**" + pieces.last!) }
        return parts.filter { !$0.text.isEmpty }
    }

    /// The layer as its marked parts see it.
    private static func strong(_ layer: Layer) -> Layer {
        var strong = layer
        // Marked text has to stand out, also when nobody said how.
        strong.weight = layer.strong?.weight ?? (layer.strong == nil ? .bold : layer.weight)
        strong.color = layer.strong?.color ?? layer.color
        strong.design = layer.strong?.design ?? layer.design
        return strong
    }

    static func font(_ layer: Layer, _ size: Double) -> NSFont {
        let weight: NSFont.Weight = switch layer.weight ?? .bold {
        case .regular: .regular
        case .medium: .medium
        case .semibold: .semibold
        case .bold: .bold
        case .heavy: .heavy
        case .black: .black
        }
        let design: NSFontDescriptor.SystemDesign = switch layer.design ?? .standard {
        case .standard: .default
        case .serif: .serif
        case .rounded: .rounded
        case .monospaced: .monospaced
        }
        let font = NSFont.systemFont(ofSize: size, weight: weight)
        return font.fontDescriptor.withDesign(design).flatMap { NSFont(descriptor: $0, size: size) } ?? font
    }

    private static func string(_ parts: [(strong: Bool, text: String)], _ layer: Layer, _ size: Double, _ locale: String) -> NSAttributedString {
        let whole = NSMutableAttributedString()
        for part in parts { whole.append(string(part.text, part.strong ? strong(layer) : layer, size, locale)) }
        return whole
    }

    private static func string(_ text: String, _ layer: Layer, _ size: Double, _ locale: String) -> NSAttributedString {
        NSAttributedString(string: text, attributes: [
            .font: font(layer, size),
            .foregroundColor: layer.color!.cgColor,
            .kern: (layer.tracking ?? 0) * size,
            // Chooses the right Han glyphs.
            .init(kCTLanguageAttributeName as String): locale,
        ])
    }
}

/// Breaks lines only where the language allows it. Core Text alone splits Japanese inside words, and any word that
/// is too long for the line.
private struct Breaker {
    private var string: NSAttributedString
    private var typesetter: CTTypesetter
    /// Where a line may end, and whether it must.
    private var ends: [(index: Int, forced: Bool)] = []

    init(_ string: NSAttributedString, _ locale: String) {
        self.string = string
        typesetter = CTTypesetterCreateWithAttributedString(string)
        let text = string.string as NSString
        let tokenizer = CFStringTokenizerCreate(nil, text, CFRangeMake(0, text.length), kCFStringTokenizerUnitLineBreak,
                                                CFLocaleCreate(nil, CFLocaleIdentifier(locale as CFString)))
        while !CFStringTokenizerAdvanceToNextToken(tokenizer).isEmpty {
            let range = CFStringTokenizerGetCurrentTokenRange(tokenizer)
            // A Japanese ending or particle stays with the word before it: 何か|を, 見つけ|よう.
            if locale.hasPrefix("ja"), range.location > 0, ends.last?.forced == false,
               range.length == 1 || (Self.isHiragana(text.character(at: range.location)) && !Self.isHiragana(text.character(at: range.location - 1))
                   && !CharacterSet.punctuationCharacters.contains(UnicodeScalar(text.character(at: range.location - 1)) ?? " ")) { ends.removeLast() }
            let end = range.location + range.length
            ends.append((end, text.substring(with: NSRange(location: end - 1, length: 1)) == "\n"))
        }
    }

    private static func isHiragana(_ character: unichar) -> Bool { (0x3041...0x309F).contains(character) }

    private func width(_ from: Int, _ to: Int) -> Double {
        let line = CTTypesetterCreateLine(typesetter, CFRangeMake(from, to - from))
        return CTLineGetTypographicBounds(line, nil, nil, nil) - CTLineGetTrailingWhitespaceWidth(line)
    }

    /// Nil when a word is wider than the line.
    func lines(in limit: Double) -> [NSRange]? {
        var lines: [NSRange] = [], start = 0, last = 0
        for (end, forced) in ends {
            if width(start, end) > limit {
                if last > start { lines.append(NSRange(location: start, length: last - start)); start = last }
                if width(start, end) > limit { return nil }
            }
            last = end
            if forced { lines.append(NSRange(location: start, length: end - start)); start = end }
        }
        if start < string.length { lines.append(NSRange(location: start, length: string.length - start)) }
        return lines
    }

    /// The narrowest width that keeps the number of lines, so none is left much shorter than the rest.
    func balanced(_ lines: [NSRange], in limit: Double) -> [NSRange] {
        var (low, high, best) = (0.0, limit, lines)
        while high - low > 1 {
            let middle = (low + high) / 2
            if let tried = self.lines(in: middle), tried.count == lines.count { (high, best) = (middle, tried) } else { low = middle }
        }
        return best
    }
}

private extension CFStringTokenizerTokenType {
    var isEmpty: Bool { rawValue == 0 }
}
