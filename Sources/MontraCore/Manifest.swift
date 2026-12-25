import Foundation

/// `.montra/raw/manifest.json`: how later stages learn what was captured.
public struct RawManifest: Codable, Sendable {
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
        public var simulator: String
        public var runtime: String
        public var arguments: [String]
        public var capturedAt: Date
        /// The project's own file it was copied from, when montra didn't capture it.
        public var source: String?
        /// The `pixels` of the latest take, when it differed too little to see and the earlier image was kept.
        public var retake: String?
        /// Where the UI test said its named elements are: `[x, y, width, height]` in pixels.
        public var parts: [String: [Double]]?

        public init(screen: String, locale: String, device: String, appearance: Config.Appearance, path: String,
                    width: Int, height: Int, sha256: String, pixels: String, build: String, simulator: String,
                    runtime: String, arguments: [String], capturedAt: Date, source: String? = nil, retake: String? = nil, parts: [String: [Double]]? = nil) {
            self.screen = screen; self.locale = locale; self.device = device; self.appearance = appearance
            self.path = path; self.width = width; self.height = height; self.sha256 = sha256; self.pixels = pixels
            self.build = build; self.simulator = simulator; self.runtime = runtime; self.arguments = arguments
            self.capturedAt = capturedAt; self.source = source; self.retake = retake; self.parts = parts
        }
    }

    public var version = 1
    public var images: [Image]
    public init(images: [Image]) { self.images = images }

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
        let kept = images.filter { wanted.contains($0.path) && !replaced.contains($0.path) && FileManager.default.fileExists(atPath: raw.appending(path: $0.path).path) }
        return RawManifest(images: (kept + new).sorted { $0.path < $1.path })
    }
}
