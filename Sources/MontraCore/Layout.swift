import Foundation

/// `.montra/out/<locale>/<set>/layout.json`: the composed images, and what was laid out where. Later stages read
/// this, and so does an agent before it opens any image.
public struct Layout: Codable, Sendable {
    public struct Box: Codable, Sendable, Equatable {
        public var x, y, width, height: Double
        public init(x: Double, y: Double, width: Double, height: Double) {
            (self.x, self.y, self.width, self.height) = (x, y, width, height)
        }
        public func overlaps(_ other: Box) -> Bool {
            x < other.x + other.width && other.x < x + width && y < other.y + other.height && other.y < y + height
        }
        /// The empty space between the two, zero when they touch.
        public func distance(to other: Box) -> Double {
            let across = max(other.x - x - width, x - other.x - other.width, 0), down = max(other.y - y - height, y - other.y - other.height, 0)
            return (across * across + down * down).squareRoot()
        }
        public func contains(_ other: Box) -> Bool {
            x <= other.x && y <= other.y && other.x + other.width <= x + width && other.y + other.height <= y + height
        }
    }
    public struct Text: Codable, Sendable, Equatable {
        public var lines: [String]
        /// The type size used, and as a share of the size asked for: under 1, it was shrunk to fit.
        public var size, scale: Double
        public init(lines: [String], size: Double, scale: Double) { (self.lines, self.size, self.scale) = (lines, size, scale) }
    }
    /// The part of a capture that is shown, in the capture's pixels.
    public struct Crop: Codable, Sendable, Equatable {
        public var rect: [Double]
        /// The capture's width and height.
        public var of: [Int]
        /// Set for this locale alone.
        public var local: Bool
        public init(rect: [Double], of: [Int], local: Bool) { (self.rect, self.of, self.local) = (rect, of, local) }
    }
    public struct Layer: Codable, Sendable {
        /// Its place in the set file, such as `layers.2`, and what it shows.
        public var path, type, shows: String
        /// On the canvas, after rotation. A text's box is its lines, not the width it was given.
        public var box: Box
        public var text: Text?
        public var crop: Crop?
        public init(path: String, type: String, shows: String, box: Box, text: Text? = nil, crop: Crop? = nil) {
            (self.path, self.type, self.shows, self.box, self.text, self.crop) = (path, type, shows, box, text, crop)
        }
    }
    public struct Slide: Codable, Sendable {
        public var id, file: String
        public var layers: [Layer]
        public var problems: [MontraError]
        /// Worth a look, but not a failure.
        public var warnings: [String]
        /// Of a video: which slide this image is from, counted from 0, and seconds into it. Several images show one slide.
        public var moment: Moment?
        public init(id: String, file: String, layers: [Layer], problems: [MontraError], warnings: [String], moment: Moment? = nil) {
            (self.id, self.file, self.layers, self.problems, self.warnings, self.moment) = (id, file, layers, problems, warnings, moment)
        }
    }
    public struct Moment: Codable, Sendable, Equatable {
        public var slide: Int, seconds: Double
        public init(slide: Int, seconds: Double) { (self.slide, self.seconds) = (slide, seconds) }
    }
    /// What the slides are made into, when they have a duration.
    public struct Video: Codable, Sendable, Equatable {
        /// Beside this layout, once `montra video` has drawn it.
        public var file: String
        public var duration: Double
        public var rate: Int
        /// What decides how it looks and sounds. The file is taken away when this changes.
        public var recipe: String
        /// What was drawn: a hash of every frame before it was encoded, the sound, and what the encoder was told. The store knows the video by it, since the file differs each time
        /// it is written. None until it is drawn, and in what an older version drew.
        public var drawn: String?
        public init(file: String, duration: Double, rate: Int, recipe: String, drawn: String? = nil) {
            (self.file, self.duration, self.rate, self.recipe, self.drawn) = (file, duration, rate, recipe, drawn)
        }
    }
    /// A place on the store's pages for one image or video of its own, beside the screenshots.
    public enum Placement: String, Codable, Sendable, CaseIterable {
        /// Across the top of the app's page.
        case header
        /// In search results, instead of screenshots.
        case search
    }
    /// Where the slides go: either among the screenshots of `deviceType`, or a video among its previews, or in `placement`.
    public struct Destination: Codable, Sendable {
        public var provider: String
        public var deviceType: String?
        public var placement: Placement?
        /// Each slide's position in the slot, from 1; a video has one. Needed when several sets share a slot.
        public var order: [Int]?
        /// Of a video: the moment, in seconds, whose frame stands for it until it plays.
        public var poster: Double?
        public init(provider: String, deviceType: String? = nil, placement: Placement? = nil, order: [Int]? = nil, poster: Double? = nil) {
            (self.provider, self.deviceType, self.placement, self.order, self.poster) = (provider, deviceType, placement, order, poster)
        }
    }

    public var version = 2
    public var set, locale: String
    public var canvas: [Int]
    public var store: Destination?
    /// Set for a video. `slides` are then a few of its frames.
    public var video: Video?
    public var slides: [Slide]
    public init(set: String, locale: String, canvas: [Int], store: Destination?, slides: [Slide], video: Video? = nil) {
        (self.set, self.locale, self.canvas, self.store, self.slides, self.video) = (set, locale, canvas, store, slides, video)
    }

    public static func load(_ folder: URL) -> Layout? {
        (try? Data(contentsOf: folder.appending(path: "layout.json"))).flatMap { try? JSON.decoder().decode(Self.self, from: $0) }
    }
    public func save(_ folder: URL) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try JSON.encoder().encode(self).write(to: folder.appending(path: "layout.json"), options: .atomic)
    }
}
