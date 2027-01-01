import CoreGraphics
import Foundation
import Testing
@testable import MontraCompose
@testable import MontraCore

/// Whole slides, compared with the images in `References/`. When the drawing was meant to change:
/// `MONTRA_RECORD=1 swift test --filter ReferenceTests`, then look at every image git says changed.
@Suite struct ReferenceTests {
    static let repo = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../..").standardizedFileURL
    static let references = repo.appending(path: "Tests/MontraTests/References")
    static let recording = ProcessInfo.processInfo.environment["MONTRA_RECORD"] == "1"

    /// Between them, every kind of layer and everything one can be given.
    private static let look = ##"""
    { "canvas": [330, 716], "device": "phone", "locales": ["en"],
      "slides": [
        { "id": "cards", "background": { "gradient": "linear", "angle": 20, "stops": [{ "at": 0, "color": "#3F8F5B" }, { "at": 1, "color": "#102C4C" }] }, "layers": [
          { "type": "shape", "width": 330, "height": 300, "fill": { "gradient": "radial", "center": [0.5, 0], "radii": [260, 280], "stops": [{ "at": 0, "color": "#FFFFFF90" }, { "at": 1, "color": "#FFFFFF00" }] } },
          { "type": "capture", "screen": "home", "crop": [60, 300, 1200, 900], "x": 30, "y": 60, "width": 250, "radius": 24, "rotate": -5, "stroke": { "width": 5, "color": "#FFFFFF" }, "shadow": { "x": 6, "y": 14, "blur": 24, "color": "#000000A0" } },
          { "type": "capture", "screen": "home", "part": "card", "x": 60, "y": 290, "width": 240, "radius": 18, "opacity": 0.6 },
          { "type": "group", "x": 30, "y": 440, "width": 270, "height": 130, "radius": 30, "fill": "#F2C14E", "rotate": 4, "shadow": { "y": 8, "color": "#00000080" }, "layers": [
            { "type": "image", "src": "assets/badge.svg", "x": 200, "y": 50, "width": 110 },
            { "type": "shape", "x": 20, "y": 20, "width": 120, "height": 60, "radius": 12, "fill": "#B3261E", "stroke": { "width": 3, "color": "#1D1B20" } } ] },
          { "type": "symbol", "symbol": "star.fill", "color": "#FFFFFF", "x": 40, "y": 610, "width": 70 } ] },
        { "id": "frames", "background": "#E8E2D4", "layers": [
          { "type": "device", "screen": "home", "frame": "simple", "fill": "#7A5C8E", "x": -40, "y": 210, "width": 190, "rotate": -7, "shadow": { "y": 12, "blur": 20, "color": "#00000080" } },
          { "type": "device", "screen": "home", "frame": "apple-iphone-17-pro-max-silver", "x": 120, "y": 80, "width": 250, "shadow": { "y": 12, "blur": 20, "color": "#00000080" } } ] },
        { "id": "model", "background": "#FFFFFF", "layers": [
          { "type": "model", "model": "iphone-17-pro", "finish": "cosmic-orange", "screen": "home", "x": 50, "y": 90, "width": 230, "turn": 24, "tilt": 8 } ] } ] }
    """##

    /// Apart, because system fonts change with macOS.
    private static let type = ##"""
    { "canvas": [330, 716], "device": "phone",
      "styles": { "words": { "type": "text", "x": 20, "width": 290, "size": 30, "color": "#1D1B20" } },
      "slides": [
        { "id": "type", "background": "#F4EFE6", "layers": [
          { "style": "words", "copy": "lead", "y": 30, "design": "rounded", "weight": "regular", "align": "center", "strong": { "weight": "bold", "color": "#B3261E" } },
          { "style": "words", "copy": "serif", "y": 330, "anchor": "bottom", "size": 40, "design": "serif", "weight": "black", "lineHeight": 0.95 },
          { "style": "words", "copy": "small", "y": 360, "size": 16, "design": "monospaced", "weight": "medium", "align": "right", "uppercase": true, "tracking": 0.1 },
          { "style": "words", "copy": "long", "y": 460, "maxLines": 1, "minScale": 0.4, "weight": "semibold" },
          { "type": "shape", "x": 20, "y": 540, "width": 290, "height": 130, "radius": 20, "fill": "#2D7A6B" },
          { "style": "words", "copy": "turned", "y": 605, "anchor": "middle", "size": 44, "color": "#FFFFFFD0", "weight": "heavy", "align": "center", "rotate": -6, "overlap": true, "shadow": { "y": 4, "blur": 6, "color": "#000000" } } ] },
        { "id": "rows", "background": "#1F5C3C", "layers": [
          { "type": "group", "x": 20, "y": 40, "width": 290, "height": 80, "radius": 40, "fill": "#F4EFE6", "row": 12, "align": "center", "clip": false, "layers": [
            { "type": "symbol", "symbol": "star.fill", "color": "#B3261E", "width": 40, "shadow": { "y": 10, "blur": 4, "color": "#000000A0" } },
            { "style": "words", "copy": "turned", "x": 0, "width": 200 },
            { "type": "image", "src": "assets/badge.svg", "width": 12, "scale": 4, "rotate": 12, "x": 14 } ] },
          { "type": "shape", "x": 30, "y": 170, "width": 120, "height": 120, "radius": 60, "stroke": { "width": 14, "color": "#F2C14E", "position": "center" } },
          { "type": "shape", "x": 180, "y": 170, "width": 120, "height": 120, "radius": 30, "corners": "continuous", "fill": "#7A5C8E", "stroke": { "width": 14, "color": "#FFFFFF", "position": "inside" } },
          { "type": "shape", "x": 30, "y": 330, "width": 120, "height": 120, "radius": 60, "stroke": { "width": 14, "color": "#F2C14E" } } ] },
        { "id": "stack", "background": "#1F5C3C", "layers": [
          { "type": "group", "x": 20, "y": 20, "width": 290, "height": 420, "stack": 24, "anchor": "middle", "align": "center", "layers": [
            { "style": "words", "x": 0, "copy": "head", "size": 40, "color": "#FFFFFF" },
            { "style": "words", "x": 0, "copy": "sub", "gap": 6, "size": 20, "weight": "regular", "color": "#E9F5E1" },
            { "type": "image", "src": "assets/badge.svg", "width": 90, "shadow": { "y": 6, "blur": 10, "color": "#000000A0" } },
            { "type": "group", "row": 10, "align": "center", "layers": [
              { "type": "symbol", "symbol": "star.fill", "color": "#F2C14E", "width": 30 },
              { "style": "words", "x": 0, "copy": "star", "width": 200, "color": "#FFFFFF" } ] } ] },
          { "type": "group", "x": 20, "y": 696, "width": 290, "stack": 12, "anchor": "bottom", "radius": 24, "fill": "#F4EFE6", "layers": [
            { "style": "words", "copy": "card", "width": 250, "size": 24, "tighten": 1 },
            { "type": "shape", "height": 60, "fill": "#F2C14E", "radius": 24 } ] } ] } ] }
    """##
    private static let words = [
        "en": ##"{ "look": {}, "type": { "type": { "lead": "**A lead in bold.** The rest of it says a little more.", "serif": "Two lines of serif type", "small": "Set small, to the right", "long": "One line that has to shrink to fit", "turned": "Turned" }, "rows": { "turned": "Favourite" }, "stack": { "head": "Short head", "sub": "A line that goes with it.", "star": "Favourite", "card": "As high as what is in it" } } }"##,
        "ja": ##"{ "look": {}, "type": { "type": { "lead": "**水やりを忘れない。**今日必要なことがひと目でわかります。", "serif": "二行にわたる見出し", "small": "右に小さく", "long": "縮めて一行に収める長い見出しです", "turned": "かたむき" }, "rows": { "turned": "お気に入り" }, "stack": { "head": "見出しは二行になることもあります", "sub": "見出しのすぐ下に続く説明の文です。", "star": "お気に入り", "card": "中身に合わせた高さのカードです" } } }"##,
    ]

    /// Stands in for an iPhone's screenshot, in its colour space: strong colours that sRGB hasn't got, fine lines, and corners told apart.
    private static func capture() throws -> Data {
        let (width, height) = (1320, 2868), space = try #require(CGColorSpace(name: CGColorSpace.displayP3))
        let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        func fill(_ color: [Double], _ x: Int, _ y: Int, _ wide: Int, _ high: Int) {
            context.setFillColor(CGColor(colorSpace: space, components: color.map { CGFloat($0) } + [1])!)
            context.fill(CGRect(x: x, y: height - y - high, width: wide, height: high))
        }
        fill([0.96, 0.97, 0.94], 0, 0, width, height)
        fill([0.1, 0.35, 0.2], 0, 0, width, 260)
        for (index, color) in [[0.9, 0.15, 0.1], [0.1, 0.75, 0.2], [0.1, 0.25, 0.9], [0.95, 0.75, 0.1], [0.6, 0.6, 0.6], [0, 0, 0]].enumerated() {
            fill(color, 100 + index % 3 * 390, 360 + index / 3 * 390, 340, 340)
        }
        fill([0.8, 0.9, 1], 100, 1300, 1120, 420)
        for line in 0..<8 { fill([0.2, 0.2, 0.3], 160, 1350 + line * 42, 1000 - line * 90, 14) }
        fill([0.9, 0.4, 0.7], 0, 2468, 400, 400)
        fill([0.2, 0.7, 0.8], 920, 2468, 400, 400)
        let image = try #require(context.makeImage())
        return try #require(Picture.png(image))
    }

    private static func compose() throws -> Compose {
        let project = Project(root: scratch(), config: try Project.parse(Data(sample.replacing("pt-BR", with: "ja").utf8)))
        func write(_ data: Data, _ file: URL) throws {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: file)
        }
        func write(_ text: String, _ path: String) throws { try write(Data(text.utf8), project.screenshots.appending(path: path)) }
        try write(look, "sets/look.json")
        try write(type, "sets/type.json")
        for (locale, text) in words { try write(text, "strings/\(locale).json") }
        try write("<svg xmlns='http://www.w3.org/2000/svg' viewBox='0 0 20 20'><circle cx='10' cy='10' r='9' fill='#2D7A6B' stroke='#ffffff' stroke-width='2'/><path d='M6 10l3 3 5-6' fill='none' stroke='#ffffff' stroke-width='2'/></svg>", "assets/badge.svg")
        let path = "en/phone/light/home.png"
        try write(try capture(), project.raw.appending(path: path))
        try RawManifest(images: [.init(screen: "home", locale: "en", device: "phone", appearance: .light, path: path, width: 1320, height: 2868, sha256: "",
                                       pixels: "p", build: "", simulator: "", runtime: "", arguments: [], capturedAt: Date(timeIntervalSince1970: 0),
                                       parts: ["card": [100, 1300, 1120, 420]])]).save(to: project.raw)
        // The repo's own, whatever this Mac has added.
        let none = project.root.appending(path: "none")
        return Compose(project: project, store: Store(root: project.root.appending(path: "store")),
                       frames: FrameLibrary(root: none, bundled: repo.appending(path: "frames")), models: ModelLibrary(root: none, bundled: repo.appending(path: "models")))
    }

    @Test(arguments: ["look", "type"]) func drawsWhatItDrewBefore(set: String) throws {
        let compose = try Self.compose()
        #expect(try compose.run(sets: [set]).problems == [])
        for layout in compose.project.config.locales.compactMap({ Layout.load(compose.project.out.appending(path: "\($0.id)/\(set)")) }) {
            for slide in layout.slides {
                let name = "\(slide.id)-\(layout.locale).png", drawn = compose.project.out.appending(path: "\(layout.locale)/\(set)/\(slide.file)")
                let reference = Self.references.appending(path: name)
                if Self.recording {
                    try FileManager.default.createDirectory(at: Self.references, withIntermediateDirectories: true)
                    try Data(contentsOf: drawn).write(to: reference)
                    continue
                }
                let found = try Difference(Data(contentsOf: drawn), Data(contentsOf: reference))
                #expect(found.worst <= Difference.allowed, """
                    \(name) differs most around \(found.x), \(found.y). It was drawn to \(drawn.path)
                    If that is what it should look like: MONTRA_RECORD=1 swift test --filter ReferenceTests
                    """)
            }
        }
    }
}

/// How far apart two slides are, by the average colour of small cells: a glyph's edge drawn a little otherwise averages
/// out, a layer that moved, went missing or changed colour doesn't.
struct Difference {
    static let cell = 6
    /// Drawing twice on one Mac gives 0. Moving a layer or a text by one pixel gives 35 or more, an opacity of 0.55 for 0.6 gives 9.
    static let allowed = 8.0
    /// Of a colour's 255 levels, in the cell that differs most, and that cell's corner.
    var worst = 0.0, x = 0, y = 0

    init(_ one: Data, _ other: Data) throws {
        let (one, other) = try (#require(Picture.load(one)), #require(Picture.load(other)))
        try #require((one.width, one.height) == (other.width, other.height))
        let (a, b) = try (Self.bytes(one), Self.bytes(other)), (width, height) = (one.width, one.height)
        for top in stride(from: 0, to: height, by: Self.cell) {
            for left in stride(from: 0, to: width, by: Self.cell) {
                var sum = [0, 0, 0], count = 0
                for y in top..<min(top + Self.cell, height) {
                    for x in left..<min(left + Self.cell, width) {
                        for part in 0..<3 { sum[part] += Int(a[(y * width + x) * 4 + part]) - Int(b[(y * width + x) * 4 + part]) }
                        count += 1
                    }
                }
                let found = sum.map { Double(abs($0)) / Double(count) }.max()!
                if found > worst { (worst, x, y) = (found, left, top) }
            }
        }
    }

    private static func bytes(_ image: CGImage) throws -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: image.width * image.height * 4)
        try bytes.withUnsafeMutableBytes { place in
            let context = try #require(CGContext(data: place.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
                                                 space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        }
        return bytes
    }
}
