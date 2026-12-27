import CoreGraphics
import Foundation
import ImageIO
import MontraCore

/// Device frames by name: transparent PNGs of a device with an opening for the screen. montra brings a set, an
/// app can keep its own in its repo, and a person can add more on their Mac. Of the same name the app's wins, then the added one.
public struct FrameLibrary: Sendable {
    public struct Entry: Encodable, Sendable {
        public var name: String
        /// The opening's width and height: the size of the captures it is for.
        public var screen: [Int]
        /// The PNG's own size, and where in it the opening is: x and y from the top left, width, height.
        public var size: [Int]
        public var window: [Int]

        init(_ name: String, _ picture: CGImage, _ frame: Frame) {
            (self.name, screen, size) = (name, frame.screen, [picture.width, picture.height])
            window = [Int(frame.window.minX + frame.margin.x), Int(frame.window.minY + frame.margin.y)] + frame.screen
        }
    }
    /// The added ones.
    public var root: URL
    /// montra's own.
    public var bundled: URL?
    /// The app's.
    public var project: URL?
    public init(root: URL, bundled: URL? = nil) { (self.root, self.bundled) = (root, bundled) }
    /// The first that has a frame wins.
    private var folders: [URL] { [project, root, bundled].compactMap { $0 } }

    /// With the frames an app keeps in its repo.
    public func with(_ project: Project) -> FrameLibrary {
        var library = self
        library.project = project.screenshots.appending(path: "frames")
        return library
    }

    public static func standard() -> FrameLibrary {
        let added = ProcessInfo.processInfo.environment["MONTRA_FRAMES"].map { URL(filePath: $0, directoryHint: .isDirectory) }
        return FrameLibrary(root: added ?? URL.applicationSupportDirectory.appending(path: "montra/frames"), bundled: Bundle.main.executableURL.flatMap { bundled(with: $0) })
    }

    /// Where montra's frames are: `share/montra/frames` next to the `bin` it is installed in, or `frames` in the repo it was built in.
    static func bundled(with executable: URL, _ kind: String = "frames") -> URL? {
        var folder = executable.resolvingSymlinksInPath().deletingLastPathComponent()
        let installed = folder.deletingLastPathComponent().appending(path: "share/montra/\(kind)")
        if FileManager.default.fileExists(atPath: installed.path) { return installed }
        while folder.path != "/" {
            let frames = folder.appending(path: kind)
            if FileManager.default.fileExists(atPath: folder.appending(path: "Package.swift").path), FileManager.default.fileExists(atPath: frames.path) { return frames }
            folder.deleteLastPathComponent()
        }
        return nil
    }

    public func names() -> [String] {
        let files = folders.flatMap { (try? FileManager.default.contentsOfDirectory(atPath: $0.path)) ?? [] }
        return Set(files.filter { $0.hasSuffix(".png") && !$0.hasPrefix(".") }.map { String($0.dropLast(4)) }).sorted()
    }

    func file(_ name: String) -> URL {
        let files = folders.map { $0.appending(path: name + ".png") }
        return files.first { FileManager.default.fileExists(atPath: $0.path) } ?? files[0]
    }

    /// `iPhone Duo - Night Sky.png` becomes `iphone-duo-night-sky`.
    static func name(of file: URL) -> String {
        file.deletingPathExtension().lastPathComponent.lowercased().split { !($0.isASCII && ($0.isLetter || $0.isNumber)) }.joined(separator: "-")
    }

    /// Copies frames in: PNG files, or every PNG in a folder. One that isn't a frame is an error when it is named, and skipped in a folder.
    public func add(_ paths: [URL]) throws -> (added: [Entry], skipped: [String]) {
        var added: [Entry] = [], skipped: [String] = []
        for path in paths {
            var isFolder: ObjCBool = false
            guard FileManager.default.fileExists(atPath: path.path, isDirectory: &isFolder) else {
                throw MontraError(.missing, "no such file", file: path.path, fix: "Give a PNG, or a folder of them.")
            }
            let files = isFolder.boolValue
                ? (FileManager.default.enumerator(at: path, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)?.allObjects as? [URL] ?? [])
                    .filter { $0.pathExtension.lowercased() == "png" }.sorted { $0.path < $1.path }
                : [path]
            for file in files {
                let data = try Data(contentsOf: file), name = Self.name(of: file)
                guard !name.isEmpty, let picture = Picture.load(data), let frame = Frame(picture) else {
                    guard isFolder.boolValue else {
                        throw MontraError(.badConfig, "not a device frame", file: file.path, fix: "Use a PNG that is transparent around the device and where the screen goes.")
                    }
                    skipped.append(file.lastPathComponent)
                    continue
                }
                try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
                try data.write(to: root.appending(path: name + ".png"), options: .atomic)
                added.append(Entry(name, picture, frame))
            }
        }
        return (added, skipped)
    }

    public func list() -> [Entry] {
        names().compactMap { name in
            (try? Data(contentsOf: file(name))).flatMap(Picture.load).flatMap { picture in Frame(picture).map { Entry(name, picture, $0) } }
        }
    }

    /// Writes empty frames as they are, for a page that puts its own screen behind one.
    public func export(_ names: [String], to folder: URL) throws -> [Entry] {
        let entries = try names.map { name in
            guard self.names().contains(name), let data = try? Data(contentsOf: file(name)), let picture = Picture.load(data), let frame = Frame(picture) else {
                throw MontraError(.missing, "no frame \"\(name)\"", fix: "Use names that `montra frames list` shows. \"simple\" has no file.")
            }
            return (Entry(name, picture, frame), data)
        }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for (entry, data) in entries {
            let file = folder.appending(path: entry.name + ".png")
            // Untouched when it is the same, so that a build that watches it has nothing to do.
            if (try? Data(contentsOf: file)) != data { try data.write(to: file, options: .atomic) }
        }
        return entries.map(\.0)
    }
}

enum Picture {
    static func load(_ data: Data) -> CGImage? {
        CGImageSourceCreateWithData(data as CFData, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }
    }

    /// A transparent canvas, drawn on from its bottom left corner.
    static func make(_ width: Int, _ height: Int, _ body: (CGContext) -> Void) -> CGImage? {
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.interpolationQuality = .high
        body(context)
        return context.makeImage()
    }

    static func png(_ image: CGImage) -> Data? {
        let out = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(out, "public.png" as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        return CGImageDestinationFinalize(destination) ? out as Data : nil
    }

    /// Without the empty rows and columns around it.
    static func trimmed(_ image: CGImage) -> CGImage? { drawn(image).flatMap(image.cropping) }

    /// What is left of it without those, from its top left.
    static func drawn(_ image: CGImage) -> CGRect? {
        let (width, height) = (image.width, image.height)
        var alpha = [UInt8](repeating: 0, count: width * height)
        guard alpha.withUnsafeMutableBytes({ bytes in
            CGContext(data: bytes.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(),
                      bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue)?.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height)) != nil
        }) else { return nil }
        let rows = (0..<height).filter { y in alpha[y * width..<(y + 1) * width].contains { $0 > 0 } }
        guard let top = rows.first, let bottom = rows.last else { return nil }
        let columns = (0..<width).filter { x in (top...bottom).contains { alpha[$0 * width + x] > 0 } }
        return CGRect(x: columns.first!, y: top, width: columns.last! - columns.first! + 1, height: bottom - top + 1)
    }
}

/// A device frame, measured from its own transparency, so that it needs no description.
struct Frame {
    /// Cut to the device: Apple's have a wide empty margin.
    var image: CGImage
    /// White where the capture may show: inside the device's outline. A capture has square corners, which would
    /// otherwise stick out past a round one.
    private var inside: CGImage
    /// The opening for the screen, from the top left of `image`.
    var window: CGRect
    /// What was cut off the picture's left and top.
    var margin: CGPoint
    var screen: [Int] { [Int(window.width), Int(window.height)] }

    /// Nil when the picture has no closed opening in its middle.
    init?(_ source: CGImage) {
        let (width, height) = (source.width, source.height), whole = CGRect(x: 0, y: 0, width: width, height: height)
        guard width > 2, height > 2 else { return nil }
        var alpha = [UInt8](repeating: 0, count: width * height)
        guard alpha.withUnsafeMutableBytes({ bytes in
            CGContext(data: bytes.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(),
                      bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue)?.draw(source, in: whole) != nil
        }) else { return nil }

        // From the edge of the picture, up to the solid part of the device.
        var border: [Int] = []
        for x in 0..<width { border += [x, (height - 1) * width + x] }
        for y in 0..<height { border += [y * width, y * width + width - 1] }
        let outside = Self.flood(alpha, width, height, from: border, below: 250)
        let middle = height / 2 * width + width / 2
        guard !outside.reached[middle] else { return nil }
        let opening = Self.flood(alpha, width, height, from: [middle], below: 128)
        guard opening.box.width * opening.box.height > 0.3 * whole.width * whole.height else { return nil }

        var body = CGRect.null
        for y in 0..<height {
            let row = y * width..<(y + 1) * width
            guard let first = row.first(where: { !outside.reached[$0] || alpha[$0] >= 16 }), let last = row.last(where: { !outside.reached[$0] || alpha[$0] >= 16 }) else { continue }
            body = body.union(CGRect(x: first - row.lowerBound, y: y, width: last - first + 1, height: 1))
        }
        let mask = outside.reached.map { $0 ? UInt8(0) : 255 }
        guard let provider = CGDataProvider(data: Data(mask) as CFData),
              let inside = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(),
                                   bitmapInfo: [], provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)?.cropping(to: body),
              let image = source.cropping(to: body) else { return nil }
        (self.image, self.inside) = (image, inside)
        window = opening.box.offsetBy(dx: -body.minX, dy: -body.minY)
        margin = body.origin
    }

    /// Everything reachable from `start` through pixels less solid than `limit`.
    private static func flood(_ alpha: [UInt8], _ width: Int, _ height: Int, from start: [Int], below limit: UInt8) -> (reached: [Bool], box: CGRect) {
        var reached = [Bool](repeating: false, count: alpha.count), stack = start
        var (left, right, top, bottom) = (width, -1, height, -1)
        alpha.withUnsafeBufferPointer { alpha in
            reached.withUnsafeMutableBufferPointer { reached in
                while let index = stack.popLast() {
                    guard !reached[index], alpha[index] < limit else { continue }
                    reached[index] = true
                    let y = index / width, x = index - y * width
                    (left, right, top, bottom) = (min(left, x), max(right, x), min(top, y), max(bottom, y))
                    if x > 0 { stack.append(index - 1) }
                    if x < width - 1 { stack.append(index + 1) }
                    if y > 0 { stack.append(index - width) }
                    if y < height - 1 { stack.append(index + width) }
                }
            }
        }
        return (reached, right < 0 ? .zero : CGRect(x: left, y: top, width: right - left + 1, height: bottom - top + 1))
    }

    /// Drawn here, for any screen: a dark bezel with a coloured edge.
    static func simple(_ screen: [Int], edge: CGColor, radius: Double?) -> Frame? {
        let (width, height) = (Double(screen[0]), Double(screen[1])), short = min(width, height), long = max(width, height)
        // Phones have much rounder screens than tablets.
        let corner = min(radius ?? short * (long / short > 1.9 ? 0.14 : 0.045), short / 2)
        let rim = max((short * 0.009).rounded(), 1), bezel = rim + max((short * 0.024).rounded(), 1)
        let image = Picture.make(screen[0] + Int(bezel) * 2, screen[1] + Int(bezel) * 2) { context in
            func fill(_ inset: Double, _ radius: Double, _ color: CGColor) {
                let rect = CGRect(x: inset, y: inset, width: width + 2 * (bezel - inset), height: height + 2 * (bezel - inset))
                context.addPath(CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil))
                context.setFillColor(color)
                context.fillPath()
            }
            fill(0, corner + bezel, edge)
            fill(rim, corner + bezel - rim, CGColor(srgbRed: 0.02, green: 0.02, blue: 0.025, alpha: 1))
            context.setBlendMode(.clear)
            fill(bezel, corner, edge)
        }
        return image.flatMap { Frame($0) }
    }

    /// Whether a capture has the opening's shape.
    func fits(_ width: Int, _ height: Int) -> Bool {
        abs(window.width / window.height / (Double(width) / Double(height)) - 1) < 0.02
    }

    /// On its side, with its top to the left.
    func turned() -> Frame? {
        Picture.make(image.height, image.width) { context in
            context.translateBy(x: Double(image.height), y: 0)
            context.rotate(by: .pi / 2)
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        }.flatMap { Frame($0) }
    }

    /// The capture behind the frame.
    func around(_ capture: CGImage) -> CGImage? {
        let whole = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        return Picture.make(image.width, image.height) { context in
            context.saveGState()
            context.clip(to: whole, mask: inside)
            // Fills the opening, also when it is a pixel off.
            let scale = max(window.width / Double(capture.width), window.height / Double(capture.height))
            let size = CGSize(width: Double(capture.width) * scale, height: Double(capture.height) * scale)
            context.draw(capture, in: CGRect(x: window.midX - size.width / 2, y: whole.height - window.midY - size.height / 2, width: size.width, height: size.height))
            context.restoreGState()
            context.draw(image, in: whole)
        }
    }
}

/// Finds and keeps the frames one run uses: measuring one takes a moment.
final class Frames {
    private let library: FrameLibrary
    private var kept: [String: (frame: Frame, fingerprint: String)] = [:]
    init(_ library: FrameLibrary) { self.library = library }

    static func missing(_ name: String, _ place: (file: String, field: String)) -> MontraError {
        MontraError(.missing, "no frame \"\(name)\"", file: place.file, field: place.field,
                    fix: "Use one that `montra frames list` shows, or \"simple\", or put your own PNG in screenshots/frames/.")
    }

    /// - at: the file and field that ask for it, for an error.
    func get(_ name: String, for size: [Int], edge: Paint?, radius: Double?, at place: (file: String, field: String)) throws -> (frame: Frame, fingerprint: String) {
        func bad(_ status: ExitStatus, _ message: String, _ fix: String) -> MontraError { MontraError(status, message, file: place.file, field: place.field, fix: fix) }
        let edge = edge?.cgColor ?? CGColor(srgbRed: 0.33, green: 0.33, blue: 0.35, alpha: 1)
        let key = name == "simple" ? "simple \(size) \(edge.components ?? []) \(radius ?? -1)" : "\(name) \(size)"
        if let found = kept[key] { return found }
        let made: (Frame, String)
        if name == "simple" {
            guard let frame = Frame.simple(size, edge: edge, radius: radius) else { throw bad(.runFailed, "the frame could not be drawn", "Correct the layer's radius.") }
            made = (frame, key)
        } else {
            guard library.names().contains(name), let data = try? Data(contentsOf: library.file(name)) else { throw Self.missing(name, place) }
            try LFS.check(library.file(name), as: library.file(name).path, field: "\(place.file): \(place.field)")
            guard let picture = Picture.load(data), let frame = Frame(picture) else {
                throw bad(.badConfig, "\(library.file(name).path) isn't a device frame", "Use a PNG that is transparent around the device and where the screen goes.")
            }
            let fitting = frame.fits(size[0], size[1]) ? frame : frame.fits(size[1], size[0]) ? frame.turned() : nil
            guard let fitting else {
                throw bad(.badConfig, "the frame \"\(name)\" is for \(frame.screen[0])x\(frame.screen[1]) screens, and the capture is \(size[0])x\(size[1])",
                          "Use the frame of the device it was captured on; `montra frames list` shows their sizes.")
            }
            made = (fitting, Fingerprint.of(data))
        }
        kept[key] = made
        return made
    }
}
