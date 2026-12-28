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
    /// A slightly smaller size that would take a line less.
    var shorterAt: Double?
    /// It was shrunk to save a line, as `tighten` allows.
    var tightened = false
    var ascent = 0.0, descent = 0.0
    var lineHeight = 0.0
    /// Of its widest line.
    var width: Double { widths.max() ?? 0 }
    var height: Double { lineHeight * Double(lines.count) }

    init(_ copy: String, _ layer: Layer, locale: String) {
        let text = Self.parts(copy).map { ($0.strong, layer.uppercase == true ? $0.text.uppercased(with: Locale(identifier: locale)) : $0.text) }
        var layout: (string: NSAttributedString, lines: [NSRange])?
        func broken(at size: Double) -> [NSRange]? { Breaker(Self.string(text, layer, size, locale), locale).lines(in: layer.width) }
        let shares = [0.99, 0.98, 0.97, 0.96, 0.95]
        // Shrinks in steps, to the floor.
        for percent in stride(from: 100.0, through: (layer.minScale ?? 0.7) * 100, by: -2) {
            scale = percent / 100
            size = layer.size! * scale
            lineHeight = size * (layer.lineHeight ?? 1.1)
            if percent == 100, let floor = layer.tighten, floor < 1, let lines = broken(at: size), lines.count > 1,
               let share = stride(from: 0.99, through: floor - 0.001, by: -0.01).first(where: { share in broken(at: size * share).map { $0.count < lines.count } ?? false }) {
                tightened = true
                scale = share
                size = layer.size! * scale
                lineHeight = size * (layer.lineHeight ?? 1.1)
            }
            let string = Self.string(text, layer, size, locale)
            let breaker = Breaker(string, locale)
            if let lines = breaker.lines(in: layer.width), lines.count <= layer.maxLines ?? 3,
               Double(lines.count) * lineHeight <= layer.height ?? .infinity {
                layout = (string, breaker.balanced(lines, in: layer.width))
                if lines.count > 1, layer.tighten == nil {
                    shorterAt = shares.first { share in
                        broken(at: size * share).map { $0.count < lines.count } ?? false
                    }.map { (size * $0).rounded(.down) }
                }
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
        for part in parts {
            let start = whole.length
            whole.append(string(part.text, part.strong ? strong(layer) : layer, size, locale))
            if part.strong { whole.addAttribute(Breaker.marked, value: true, range: NSRange(location: start, length: whole.length - start)) }
        }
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
            // A Japanese ending or particle stays with the word before it: 何か|を, 見つけ|よう, さん|にも.
            if locale.hasPrefix("ja"), range.location > 0, ends.last?.forced == false,
               range.length == 1 || Self.particles.contains(text.substring(with: NSRange(location: range.location, length: range.length)).trimmingCharacters(in: .punctuationCharacters)) || (Self.isHiragana(text.character(at: range.location)) && !Self.isHiragana(text.character(at: range.location - 1))
                   && !CharacterSet.punctuationCharacters.contains(UnicodeScalar(text.character(at: range.location - 1)) ?? " ")) { ends.removeLast() }
            var end = range.location + range.length
            let forced = text.substring(with: NSRange(location: end - 1, length: 1)) == "\n"
            // A space goes at the end of a line, never at the start of the next; Korean is cut before it.
            while !forced, end < text.length, text.character(at: end) == 0x20 { end += 1 }
            if ends.last?.index == end { continue }
            ends.append((end, forced))
        }
    }

    private static let particles: Set = ["にも", "には", "では", "でも", "とは", "とも", "から", "まで", "より", "への", "との", "での", "だけ", "など", "ので", "のに", "です", "ます", "ました", "ません"]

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

    /// The same number of lines, broken where it reads best: lines of similar width, and breaks after punctuation and
    /// around marked text rather than inside a phrase.
    func balanced(_ lines: [NSRange], in limit: Double) -> [NSRange] {
        guard lines.count > 1 else { return lines }
        let stops = [0] + ends.map(\.index), forced = [true] + ends.map(\.forced), last = stops.count - 1
        let costs = stops.map(cost)
        var widths: [Int: Double] = [:]
        func width(_ from: Int, _ to: Int) -> Double {
            let key = from * stops.count + to
            if let known = widths[key] { return known }
            let made = self.width(stops[from], stops[to])
            widths[key] = made
            return made
        }
        var best: (cost: Double, breaks: [Int])?
        // For each widest line allowed, the cheapest breaks. Narrower than half the limit can't win by much.
        for step in 0...30 {
            let widest = limit * (1 - Double(step) / 40)
            // cheapest[n][i]: the first i pieces in n lines.
            var cheapest = [[(cost: Double, from: Int)?]](repeating: Array(repeating: nil, count: last + 1), count: lines.count + 1)
            cheapest[0][0] = (0, 0)
            for count in 1...lines.count {
                for end in 1...last {
                    for start in stride(from: end - 1, through: 0, by: -1) {
                        if start < end - 1, forced[start + 1] { break } // a line can't run past a forced break
                        if width(start, end) > widest { break }
                        guard let before = cheapest[count - 1][start] else { continue }
                        // A word alone on a line looks forgotten.
                        let cost = before.cost + (end == last || forced[end] ? 0 : costs[end]) + (width(start, end) < widest * 0.4 ? 0.2 : 0)
                        if cost < cheapest[count][end]?.cost ?? .infinity { cheapest[count][end] = (cost, start) }
                    }
                }
            }
            guard let found = cheapest[lines.count][last] else { break }
            var breaks = [last]
            for count in stride(from: lines.count, to: 0, by: -1) { breaks.append(cheapest[count][breaks.last!]!.from) }
            breaks.reverse()
            let total = found.cost + zip(breaks, breaks.dropFirst()).map { width($0, $1) }.max()! / limit
            if total < (best?.cost ?? .infinity) - 0.0001 { best = (total, breaks) }
        }
        guard let breaks = best?.breaks else { return lines }
        return zip(breaks, breaks.dropFirst()).map { NSRange(location: stops[$0], length: stops[$1] - stops[$0]) }
    }

    /// How badly a line ends at `index`, as a share of the width: worth that much of a wider line to avoid.
    private func cost(_ index: Int) -> Double {
        guard index > 0, index < string.length else { return 0 }
        var before = NSRange(), after = NSRange()
        // The space after marked text isn't part of it.
        let text = (string.string as NSString).substring(to: index).trimmingCharacters(in: .whitespacesAndNewlines)
        let marked = string.attribute(Self.marked, at: max(0, (text as NSString).length - 1), effectiveRange: &before) != nil
        let stillMarked = string.attribute(Self.marked, at: index, effectiveRange: &after) != nil
        if marked != stillMarked { return 0 }
        let phrase: Double = switch text.last {
        case ".", "!", "?", "…", "。", "！", "？": 0
        case ",", ";", ":", "–", "—", "、", "，", "؛", "،": 0.05
        default: 0.15
        }
        return phrase + (marked ? 0.2 : 0)
    }

    static let marked = NSAttributedString.Key("montra.marked")
}

private extension CFStringTokenizerTokenType {
    var isEmpty: Bool { rawValue == 0 }
}
