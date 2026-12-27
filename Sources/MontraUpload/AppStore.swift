import Foundation
import MontraCore

/// What the store holds for one version: the images of each slot, in order, and the texts.
struct Held {
    struct Image {
        var id, file, state: String
        /// MD5 of the file that was sent.
        var checksum: String?
        var isVideo = false
    }
    struct Locale {
        /// The store's own id for this version in this language.
        var id: String
        /// By slot. The header and search images' `id` is the placement's, not the image's.
        var images: [String: [Image]]
    }
    /// The store's own id for the version.
    var id: String
    var state: String
    /// Why the version can't be changed now, if it can't.
    var locked: String?
    /// On sale. The store still takes another promotional text then.
    var isLive: Bool
    var copyright: String?
    /// Nil when they weren't asked for.
    var locales: [String: Locale]?
    /// By language, then by field. Nil when they weren't asked for.
    var texts: [String: [String: String]]?
    var languages: Set<String> { Set((locales ?? [:]).keys).union((texts ?? [:]).keys) }
}

/// App Store Connect, through `asc`. Nothing outside this file knows about `asc`; it holds the credentials.
struct AppStore {
    static func limit(_ slot: String) -> Int { Layout.Placement(rawValue: slot) == nil ? 10 : 1 }
    /// `asc` has these only from the store (`asc asset-library specs`), and `montra check` works without a connection.
    /// The store also takes smaller search images, which a drawn slide has no use for.
    static let creativeSizes: [String: Set<[Int]>] = [
        Layout.Placement.header.rawValue: [[3840, 1646], [5244, 2950]], Layout.Placement.search.rawValue: [[3840, 2560], [5244, 2950]],
    ]
    var app: String, version: String
    var commands: any CommandRunner
    /// `asc` looks for its settings from here up, and leaves its failure reports here.
    var folder: URL

    /// App Store Connect keeps 6.9-inch screenshots in the 6.7-inch slot, so both names mean one slot.
    static func slot(_ deviceType: String) -> String {
        let name = deviceType.contains("APP_") ? deviceType : "APP_" + deviceType
        return name.hasSuffix("IPHONE_69") ? name.dropLast(2) + "67" : name
    }

    static func slot(_ destination: Layout.Destination) -> String { destination.placement?.rawValue ?? slot(destination.deviceType ?? "") }

    private func asc(_ arguments: [String], timeout: TimeInterval = 300) throws -> Data { Data(try run(arguments, timeout: timeout).output.utf8) }

    /// `retryLog`: asc says in its errors when it sends a request again.
    private func run(_ arguments: [String], timeout: TimeInterval, retryLog: Bool = false) throws -> CommandResult {
        let result = try commands.run(["asc"] + (retryLog ? ["--retry-log"] : []) + arguments + ["--output", "json"], in: folder, timeout: timeout)
        guard result.status != 127 else {
            throw MontraError(.missing, "`asc` isn't installed", fix: "Run `brew install asc`, then `asc auth login`.")
        }
        guard result.status == 0 else {
            let detail = (result.errors.isEmpty ? result.output : result.errors).trimmingCharacters(in: .whitespacesAndNewlines).suffix(1500)
            throw MontraError(.runFailed, "`asc \(arguments.prefix(2).joined(separator: " "))` failed (\(result.status)): \(detail)",
                              fix: "Follow what asc says. `asc auth status` shows whether it is signed in.")
        }
        return result
    }

    private func read<Value: Decodable>(_ type: Value.Type, _ arguments: [String], timeout: TimeInterval = 300) throws -> Value {
        let data = try asc(arguments, timeout: timeout)
        do { return try JSONDecoder().decode(type, from: data) } catch {
            throw MontraError(.runFailed, "can't read what `asc \(arguments.prefix(2).joined(separator: " "))` printed: \(error)",
                              fix: "Check whether a newer asc changed its output.")
        }
    }

    /// The image sizes each slot takes. Needs no connection.
    func sizes() throws -> [String: Set<[Int]>] {
        struct Listing: Decodable {
            struct Size: Decodable { var displayType: String; var dimensions: [Dimension] }
            struct Dimension: Decodable { var width, height: Int }
            var sizes: [Size]
        }
        return try read(Listing.self, ["screenshots", "sizes", "--all"]).sizes.reduce(into: Self.creativeSizes) { result, size in
            result[Self.slot(size.displayType), default: []].formUnion(size.dimensions.map { [$0.width, $0.height] })
        }
    }

    /// Only what is asked for is read. `creativeIn`: the store languages whose header and search images are wanted too.
    /// Each takes a request.
    func held(images: Bool, creativeIn: Set<String> = [], texts: Bool) throws -> Held {
        struct Versions: Decodable {
            struct Version: Decodable { var id: String; var attributes: Attributes }
            struct Attributes: Decodable { var appVersionState, appStoreState, copyright: String? }
            var data: [Version]
        }
        guard let found = try read(Versions.self, ["versions", "list", "--app", app, "--version", version, "--platform", "IOS"]).data.first else {
            throw MontraError(.missing, "App Store Connect has no version \(version)", field: "--version", fix: "Create the version there first, or give one that exists.")
        }
        let state = found.attributes.appVersionState ?? found.attributes.appStoreState ?? "unknown"
        let open = ["PREPARE_FOR_SUBMISSION", "DEVELOPER_REJECTED", "REJECTED", "METADATA_REJECTED", "INVALID_BINARY"]
        return Held(id: found.id, state: state, locked: open.contains(state) ? nil : "version \(version) is \(state)",
                    isLive: ["READY_FOR_DISTRIBUTION", "READY_FOR_SALE"].contains(state), copyright: found.attributes.copyright,
                    locales: images ? try self.images(found.id, creativeIn: creativeIn) : nil, texts: texts ? try temporary { try pull(into: $0).languages } : nil)
    }

    private func images(_ version: String, creativeIn: Set<String>) throws -> [String: Held.Locale] {
        struct Listing: Decodable {
            struct Locale: Decodable { var locale, versionLocalizationId: String; var sets: [Slot] }
            struct Slot: Decodable { var set: Info; var screenshots: [Image]? }
            struct Info: Decodable { var attributes: Attributes }
            struct Attributes: Decodable { var screenshotDisplayType: String }
            struct Image: Decodable { var id: String; var attributes: File }
            struct File: Decodable { var fileName, sourceFileChecksum: String?; var assetDeliveryState: Delivery? }
            struct Delivery: Decodable { var state: String? }
            var localizations: [Locale]
        }
        let listing = try read(Listing.self, ["screenshots", "list", "--version-id", version])
        var locales: [String: Held.Locale] = [:]
        for locale in listing.localizations {
            var images: [String: [Held.Image]] = [:]
            for slot in locale.sets {
                images[Self.slot(slot.set.attributes.screenshotDisplayType)] = (slot.screenshots ?? []).map {
                    Held.Image(id: $0.id, file: $0.attributes.fileName ?? $0.id, state: $0.attributes.assetDeliveryState?.state ?? "unknown",
                               checksum: $0.attributes.sourceFileChecksum?.lowercased())
                }
            }
            if creativeIn.contains(locale.locale) { images.merge(try creative(locale.versionLocalizationId)) { $1 } }
            locales[locale.locale] = Held.Locale(id: locale.versionLocalizationId, images: images)
        }
        return locales
    }

    /// Makes a slot hold exactly the images in `images`, in name order. What is there already isn't sent again.
    /// Returns what asc said about requests it had to send again.
    func replace(locale: String, slot: String, with images: URL) throws -> [String] {
        // asc waits up to half an hour for another upload on this Mac, then for the store to process each image.
        let result = try run(["screenshots", "upload", "--app", app, "--version-localization", locale, "--device-type", slot,
                     "--path", images.path, "--replace", "--confirm"], timeout: 3600, retryLog: true)
        return result.errors.split(separator: "\n").map(String.init).filter { $0.localizedCaseInsensitiveContains("retry") }
    }

    // MARK: Header and search images
    //
    // They live in the app's Asset Library, and a placement puts one on a page. The store doesn't say what the file it
    // got was, so its checksum goes in the file's name, which the store keeps.

    private static let types: [Layout.Placement: String] = [.header: "PRODUCT_PAGE_HEADER_ASSET", .search: "APP_STORE_SEARCH_RESULTS_ASSET"]
    static func fileName(_ name: String, checksum: String) -> String { "\(name)-\(checksum).png" }
    private static func checksum(_ fileName: String?) -> String? { (fileName?.firstMatch(of: /-([0-9a-f]{32})\.png$/)?.1).map(String.init) }

    private struct Asset: Decodable {
        struct Attributes: Decodable { var fileName, state: String? }
        var id: String
        var attributes: Attributes
        var state: String { attributes.state ?? "unknown" }
        /// Sent, but the store isn't done with it.
        var isProcessing: Bool { state == "UPLOAD_COMPLETE" }
        /// Never arrived, or can't be shown: another copy has to be sent.
        var isUnusable: Bool { ["AWAITING_UPLOAD", "FAILED", "REJECTED", "ARCHIVED"].contains(state) }
    }

    private func creative(_ localization: String) throws -> [String: [Held.Image]] {
        struct Listing: Decodable {
            struct Placement: Decodable { var id: String; var attributes: Attributes; var relationships: Media }
            struct Attributes: Decodable { var placementType: String }
            struct Media: Decodable { var image, video: Link? }
            struct Link: Decodable { var data: Reference? }
            struct Reference: Decodable { var id: String }
            var data: [Placement]
            var included: [Asset]?
        }
        let listing = try read(Listing.self, ["asset-library", "placements", "list", "--version-localization-id", localization,
                                              "--placement-type", Self.types.values.sorted().joined(separator: ","), "--include", "image,video", "--paginate"])
        let assets = Dictionary((listing.included ?? []).map { ($0.id, $0) }) { first, _ in first }
        return listing.data.reduce(into: [:]) { result, placement in
            guard let type = Self.types.first(where: { $0.value == placement.attributes.placementType })?.key else { return }
            let media = placement.relationships, asset = (media.image?.data ?? media.video?.data).flatMap { assets[$0.id] }
            // One that montra didn't send, or that can't be shown, matches no slide, so it is replaced.
            let checksum = asset?.isUnusable == false ? Self.checksum(asset?.attributes.fileName) : nil
            result[type.rawValue, default: []].append(Held.Image(id: placement.id, file: asset?.attributes.fileName ?? placement.id,
                                                                 state: asset?.isProcessing == true ? asset!.state : "COMPLETE", checksum: checksum ?? "",
                                                                 isVideo: media.video?.data != nil))
        }
    }

    struct Sent { var id: String; var isProcessing: Bool }

    /// The images in the app's library that montra sent, by checksum: one serves every language and version.
    func library() throws -> [String: Sent] {
        struct Listing: Decodable { var data: [Asset] }
        let assets = try read(Listing.self, ["asset-library", "images", "list", "--app", app, "--category", "CREATIVE_ASSETS", "--paginate"]).data
        return assets.reduce(into: [:]) { result, asset in
            guard let checksum = Self.checksum(asset.attributes.fileName), !asset.isUnusable, result[checksum]?.isProcessing != false else { return }
            result[checksum] = Sent(id: asset.id, isProcessing: asset.isProcessing)
        }
    }

    /// Adds an image to the app's library, and waits until the store has processed it.
    func add(_ file: URL) throws -> String {
        struct Receipt: Decodable { var imageId: String }
        return try read(Receipt.self, ["asset-library", "images", "upload", "--app", app, "--category", "CREATIVE_ASSETS", "--file", file.path], timeout: 3900).imageId
    }

    /// Puts an image of the library in its place on a page. What was there stays in the library.
    func place(_ image: String, _ placement: Layout.Placement, localization: String, insteadOf old: Held.Image?) throws {
        let place = ["--version-localization-id", localization, "--image-id", image, "--placement-type", Self.types[placement]!]
        if let old, !old.isVideo {
            _ = try asc(["asset-library", "placements", "swap"] + place + ["--placement-id", old.id, "--confirm"])
            return
        }
        // The store doesn't swap a video for an image.
        if let old { _ = try asc(["asset-library", "placements", "delete", "--id", old.id, "--confirm"]) }
        _ = try asc(["asset-library", "placements", "create"] + place)
    }

    // MARK: Text

    /// The folders of `asc metadata`: what belongs to the app, and what belongs to the version.
    private static let appFolder = "app-info"
    private var versionFolder: String { "version/\(version)" }

    private struct Pulled {
        /// Folder → language → field → text.
        var folders: [String: [String: [String: String]]] = [:]
        var languages: [String: [String: String]] { folders.values.reduce(into: [:]) { $0.merge($1) { $0.merging($1) { $1 } } } }
    }

    private func pull(into folder: URL) throws -> Pulled {
        _ = try asc(["metadata", "pull", "--app", app, "--version", version, "--platform", "IOS", "--dir", folder.path])
        var pulled = Pulled()
        for name in [Self.appFolder, versionFolder] {
            let files = ((try? FileManager.default.contentsOfDirectory(atPath: folder.appending(path: name).path)) ?? []).filter { $0.hasSuffix(".json") }
            for file in files {
                do {
                    let texts = try JSONDecoder().decode([String: String?].self, from: Data(contentsOf: folder.appending(path: "\(name)/\(file)")))
                    pulled.folders[name, default: [:]][String(file.dropLast(5))] = texts.compactMapValues { $0 }
                } catch {
                    throw MontraError(.runFailed, "can't read what `asc metadata pull` wrote: \(error)", file: "\(name)/\(file)", fix: "Check whether a newer asc changed its output.")
                }
            }
        }
        return pulled
    }

    /// Changes these texts, by language, and no others. asc takes a language that its folder lacks for one to delete, and
    /// then refuses it all, so it gets every language with what the store holds now.
    func send(_ texts: [String: [StoreText.Field: String]]) throws {
        try temporary { folder in
            let held = try pull(into: folder.appending(path: "held")), wanted = folder.appending(path: "wanted")
            for (name, isApps) in [(Self.appFolder, true), (versionFolder, false)] {
                let changes = texts.mapValues { $0.filter { $0.key.belongsToApp == isApps } }.filter { !$0.value.isEmpty }
                // Without its folder, asc leaves all of that alone.
                guard !changes.isEmpty else { continue }
                try FileManager.default.createDirectory(at: wanted.appending(path: name), withIntermediateDirectories: true)
                var languages = held.folders[name] ?? [:]
                for (language, fields) in changes { for (field, text) in fields { languages[language, default: [:]][field.rawValue] = text } }
                for (language, fields) in languages { try JSON.encoder().encode(fields).write(to: wanted.appending(path: "\(name)/\(language).json")) }
            }
            _ = try asc(["metadata", "push", "--app", app, "--version", version, "--platform", "IOS", "--dir", wanted.path], timeout: 1800)
        }
    }

    func setCopyright(_ text: String, version id: String) throws {
        _ = try asc(["versions", "update", "--app", app, "--version-id", id, "--copyright", text])
    }

    /// A folder that is gone afterwards.
    func temporary<Value>(_ body: (URL) throws -> Value) throws -> Value {
        // Not the system's folder for temporary items: asc isn't allowed to open the folder above it.
        let folder = folder.appending(path: "upload-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        return try body(folder)
    }
}
