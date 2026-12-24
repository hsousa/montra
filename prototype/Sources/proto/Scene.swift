import AppKit
import SwiftUI

/// A number, or keyframes `[[time, value], …]` eased between.
struct Track: Decodable {
  var keys: [[Double]]
  init(_ v: Double) { keys = [[0, v]] }
  init(from d: Decoder) throws {
    let c = try d.singleValueContainer()
    if let v = try? c.decode(Double.self) { keys = [[0, v]] } else { keys = try c.decode([[Double]].self) }
  }
  func at(_ t: Double) -> Double {
    guard let i = keys.lastIndex(where: { $0[0] <= t }) else { return keys[0][1] }
    guard i + 1 < keys.count else { return keys[i][1] }
    let a = keys[i], b = keys[i + 1], u = (t - a[0]) / (b[0] - a[0])
    return a[1] + (b[1] - a[1]) * u * u * (3 - 2 * u)
  }
}

struct Scene: Decodable {
  struct Shadow: Decodable { var y: Double; var blur: Double; var color: String }
  struct Run: Decodable { var text: String; var weight: Double; var color: String }
  struct Layer: Decodable {
    var type: String
    var x: Track?, y: Track?, width: Double?, height: Double?, rotate: Track?, opacity: Track?
    var color: String?                                  // glow
    var src: String?, shadow: Shadow?                   // image
    var runs: [Run]?, size: Double?, tracking: Double?, lineHeight: Double?, maxLines: Int?, rounded: Bool?, language: String?
    var model: String?, screen: String?, finish: String?, metallic: Float?, roughness: Float?, look: Phone.Look?, distance: Float?, yaw: Track?, elev: Track?
  }
  var canvas: [Double]; var background: String; var duration: Double?; var fps: Int?
  var layers: [Layer]
}

/// "#RRGGBB" or "#RRGGBBAA"
func parse(_ s: String) -> NSColor {
  let v = UInt64(s.dropFirst(), radix: 16)!, a = s.count == 9
  let c = a ? v >> 8 : v
  return NSColor(srgbRed: CGFloat(c >> 16 & 255) / 255, green: CGFloat(c >> 8 & 255) / 255, blue: CGFloat(c & 255) / 255, alpha: a ? CGFloat(v & 255) / 255 : 1)
}

/// Copy laid out by Core Text, so its lines can be balanced, fitted and reported, then drawn one SwiftUI Text per line.
struct Copy {
  var lines: [AttributedString] = []; var size: Double; var lineHeight: Double; var widths: [Double] = []

  static func string(_ l: Scene.Layer, _ size: Double) -> NSAttributedString {
    let s = NSMutableAttributedString()
    for r in l.runs! {
      var f = NSFont.systemFont(ofSize: size, weight: r.weight >= 700 ? .bold : r.weight >= 600 ? .semibold : .regular)
      if l.rounded == true, let d = f.fontDescriptor.withDesign(.rounded) { f = NSFont(descriptor: d, size: size)! }
      var at: [NSAttributedString.Key: Any] = [.font: f, .foregroundColor: parse(r.color), .kern: (l.tracking ?? 0) * size]
      if let lang = l.language { at[.init(kCTLanguageAttributeName as String)] = lang }
      s.append(NSAttributedString(string: r.text, attributes: at))
    }
    return s
  }

  /// Core Text's own breaks, except Japanese, where it splits inside words: there, lines fill with whole tokens from the
  /// system tokenizer, and a one-character token (a particle) stays with the word before it.
  static func breakLines(_ s: NSAttributedString, _ width: Double, _ language: String?) -> [NSRange] {
    let ts = CTTypesetterCreateWithAttributedString(s)
    var out: [NSRange] = [], i = 0
    guard language?.hasPrefix("ja") == true else {
      while i < s.length { let n = max(1, CTTypesetterSuggestLineBreak(ts, i, width)); out.append(NSRange(location: i, length: n)); i += n }
      return out
    }
    let tok = CFStringTokenizerCreate(nil, s.string as CFString, CFRangeMake(0, s.length), kCFStringTokenizerUnitLineBreak, CFLocaleCreate(nil, CFLocaleIdentifier("ja" as CFString)))
    var ends: [Int] = []
    while !CFStringTokenizerAdvanceToNextToken(tok).isEmpty {
      let r = CFStringTokenizerGetCurrentTokenRange(tok)
      if r.length == 1, !ends.isEmpty { ends.removeLast() }
      ends.append(r.location + r.length)
    }
    var start = 0, last = 0
    for e in ends {
      let w = CTLineGetTypographicBounds(CTTypesetterCreateLine(ts, CFRangeMake(start, e - start)), nil, nil, nil)
      if w > width, last > start { out.append(NSRange(location: start, length: last - start)); start = last }
      last = e
    }
    out.append(NSRange(location: start, length: s.length - start))
    return out
  }

  init(_ l: Scene.Layer) {
    let width = l.width!
    size = l.size!
    var s = Self.string(l, size), br = Self.breakLines(s, width, l.language), pct = 100.0
    while br.count > (l.maxLines ?? 3), pct > 72 { pct -= 4; size = l.size! * pct / 100; s = Self.string(l, size); br = Self.breakLines(s, width, l.language) }
    // Balance: the narrowest width that keeps the line count.
    var lo = width / 2, hi = width
    while hi - lo > 1 { let m = (lo + hi) / 2; if Self.breakLines(s, m, l.language).count > br.count { lo = m } else { hi = m } }
    br = Self.breakLines(s, hi, l.language)
    lineHeight = size * (l.lineHeight ?? 1.1)
    for r in br {
      let sub = NSMutableAttributedString(attributedString: s.attributedSubstring(from: r))
      while sub.string.hasSuffix(" ") { sub.deleteCharacters(in: NSRange(location: sub.length - 1, length: 1)) }
      var a = AttributedString()
      sub.enumerateAttributes(in: NSRange(location: 0, length: sub.length)) { at, rr, _ in
        var p = AttributedString((sub.string as NSString).substring(with: rr))
        p.swiftUI.font = Font(at[.font] as! NSFont); p.swiftUI.foregroundColor = Color(nsColor: at[.foregroundColor] as! NSColor)
        p.swiftUI.kern = at[.kern] as! Double
        a += p
      }
      lines.append(a); widths.append(CTLineGetTypographicBounds(CTLineCreateWithAttributedString(sub), nil, nil, nil))
    }
  }
}

struct SceneView: View {
  var scene: Scene; var t: Double; var images: [String: CGImage]; var phones: [Int: CGImage]

  var body: some View {
    ZStack(alignment: .topLeading) {
      Color(nsColor: parse(scene.background))
      ForEach(Array(scene.layers.enumerated()), id: \.offset) { i, l in
        layer(i, l).opacity(l.opacity?.at(t) ?? 1).offset(x: l.x?.at(t) ?? 0, y: l.y?.at(t) ?? 0)
      }
    }
    .frame(width: scene.canvas[0], height: scene.canvas[1], alignment: .topLeading).clipped()
  }

  @ViewBuilder func layer(_ i: Int, _ l: Scene.Layer) -> some View {
    switch l.type {
    case "glow":   // x, y is the centre; width, height the radii
      let c = Color(nsColor: parse(l.color!))
      EllipticalGradient(stops: [.init(color: c, location: 0), .init(color: c.opacity(0), location: 0.66)])
        .frame(width: l.width! * 2, height: l.height! * 2).offset(x: -l.width!, y: -l.height!)
    case "image":
      let im = images[l.src!]!
      let h = l.height ?? l.width! * Double(im.height) / Double(im.width)
      let v = Image(decorative: im, scale: 1).resizable().interpolation(.high).frame(width: l.width!, height: h).rotationEffect(.degrees(l.rotate?.at(t) ?? 0))
      if let s = l.shadow { v.shadow(color: Color(nsColor: parse(s.color)), radius: s.blur, y: s.y) } else { v }
    case "text":
      let c = Copy(l)
      VStack(alignment: .leading, spacing: 0) {
        ForEach(Array(c.lines.enumerated()), id: \.offset) { Text($1).fixedSize().frame(height: c.lineHeight) }
      }
    case "device3d":
      if let im = phones[i] { Image(decorative: im, scale: 1).resizable().frame(width: l.width!, height: l.height!) }
    default: EmptyView()
    }
  }
}
