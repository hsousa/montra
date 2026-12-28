import Foundation

/// `.montra/raw/manifest.json`: how later stages learn what was captured.
public struct RawManifest: Codable, Sendable {
    /// What a recording has besides its picture. Times are seconds from its start.
    public struct Recording: Codable, Sendable, Equatable {
        /// A finger on the screen: from when to when, and where, in the video's pixels.
        public struct Tap: Codable, Sendable, Equatable {
            public var from, to, x, y: Double
            /// Of a drag: where the finger was from each moment on, `[time, x, y]`. `x` and `y` are where it began. None in what an older version recorded.
            public var path: [[Double]]?
            public init(from: Double, to: Double, x: Double, y: Double, path: [[Double]]? = nil) { (self.from, self.to, self.x, self.y, self.path) = (from, to, x, y, path) }

            /// Where the finger is at a moment. Not on a line between two places: the app knew only these, and what it drags is there.
            public func place(at time: Double) -> (x: Double, y: Double) {
                guard let at = path?.last(where: { $0[0] <= time }), at.count == 3 else { return (x, y) }
                return (at[1], at[2])
            }
        }
        public var duration: Double
        public var taps: [Tap]
        /// The video's pixels in one of the screen's points.
        public var scale: Double
        /// A WAV as long as the video, relative to `raw/`; nil when the app made none.
        public var sound: String?
        /// The settings and steps it was recorded with. It is kept until they change.
        public var recipe: String
        public init(duration: Double, taps: [Tap], scale: Double, sound: String?, recipe: String) {
            (self.duration, self.taps, self.scale, self.sound, self.recipe) = (duration, taps, scale, sound, recipe)
        }
    }

    public struct Image: Codable, Sendable, Equatable {
        public var screen: String
        public var locale: String
        public var device: String
        public var appearance: Config.Appearance
        /// Relative to `raw/`.
        public var path: String
        public var width: Int
        public var height: Int
        /// The file, and its pixels alone: two captures of the same screen share `pixels`.
        public var sha256: String
        public var pixels: String
        /// The app's fingerprint.
        public var build: String
        /// Its name, which can be anything, and its model: Apple's identifier. No model in what another program or an older version took.
        public var simulator: String
        public var model: String?
        public var runtime: String
        public var arguments: [String]
        public var capturedAt: Date
        /// The project's own file it was copied from, when montra didn't capture it.
        public var source: String?
        /// The `pixels` of the latest take, when it differed too little to see and the earlier image was kept.
        public var retake: String?
        /// Where the UI test said its named elements are: `[x, y, width, height]` in pixels.
        public var parts: [String: [Double]]?
        /// The corner radius of those montra knows it of, the widgets of a Home Screen, in pixels.
        public var radii: [String: Double]?
        /// The parts that a bar of the app covers in some places, and which bar.
        public var covered: [String: String]?
        /// Set for a video. `width` and `height` are its frames'.
        public var recording: Recording?

        /// What to say where a part is used that a bar covers. Not an error: a bar can be see-through where the part is.
        public func warning(ofPart part: String) -> String? {
            covered?[part].map { "the part \"\(part)\" is partly under \($0) in \(path), which shows in the picture; bring it clear of the bars with a scrollTo step of screens.\(screen) or in the app's test, then capture it again" }
        }

        /// What it is made of, relative to `raw/`.
        public var files: [String] { [path] + [recording?.sound].compactMap { $0 } }

        public init(screen: String, locale: String, device: String, appearance: Config.Appearance, path: String,
                    width: Int, height: Int, sha256: String, pixels: String, build: String, simulator: String, model: String? = nil,
                    runtime: String, arguments: [String], capturedAt: Date, source: String? = nil, retake: String? = nil, parts: [String: [Double]]? = nil, radii: [String: Double]? = nil, covered: [String: String]? = nil, recording: Recording? = nil) {
            self.screen = screen; self.locale = locale; self.device = device; self.appearance = appearance
            self.path = path; self.width = width; self.height = height; self.sha256 = sha256; self.pixels = pixels
            self.build = build; self.simulator = simulator; self.model = model; self.runtime = runtime; self.arguments = arguments
            self.capturedAt = capturedAt; self.source = source; self.retake = retake; self.parts = parts
            self.radii = radii; self.covered = covered; self.recording = recording
        }
    }

    public var version = 1
    public var images: [Image]
    public init(images: [Image]) { self.images = images }
    /// Those that aren't videos, whose size can differ from the screen's.
    public var stills: [Image] { images.filter { $0.recording == nil } }

    public static func load(from raw: URL) -> RawManifest? {
        (try? Data(contentsOf: raw.appending(path: "manifest.json"))).flatMap { try? JSON.decoder().decode(Self.self, from: $0) }
    }

    public func save(to raw: URL) throws {
        try FileManager.default.createDirectory(at: raw, withIntermediateDirectories: true)
        try JSON.encoder().encode(self).write(to: raw.appending(path: "manifest.json"), options: .atomic)
    }

    /// The new images, plus the earlier ones they don't replace that are still `wanted` and whose files are still there.
    public func merging(_ new: [Image], wanted: Set<String>, raw: URL) -> RawManifest {
        let replaced = Set(new.map(\.path))
        let kept = images.filter { wanted.contains($0.path) && !replaced.contains($0.path) && $0.files.allSatisfy { FileManager.default.fileExists(atPath: raw.appending(path: $0).path) } }
        return RawManifest(images: (kept + new).sorted { $0.path < $1.path })
    }
}
