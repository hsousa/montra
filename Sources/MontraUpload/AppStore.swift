import Foundation
import MontraCore

/// What the store holds for one version: the images of each slot, in order, and the texts. And for the Custom Product Pages.
struct Held {
    struct Image {
        var id, file, state: String
        /// MD5 of the file that was sent.
        var checksum: String?
        var isVideo = false
    }
    struct Locale {
        /// The store's own id for this version, or this page, in this language.
        var id: String
        /// By slot. For previews, header and search images, `id` is the placement's, not the video's or image's. So it is
        /// for the screenshots of a page, whose `checksum` is the image's id: the version's screenshot has the same one.
        var images: [String: [Image]]
        var isPage = false
        /// What `asc` calls it.
        var parent: [String] { [isPage ? "--custom-page-localization-id" : "--version-localization-id", id] }
    }
    struct Page {
        enum Access { case open, approved, locked }
        var id: String
        /// Of its newest version.
        var state: String
        /// Not read for a page that is locked.
        var locales: [String: Locale] = [:]
        /// Whether that version can be changed, or a new one made. A state montra doesn't know is left alone.
        var access: Access { ["PREPARE_FOR_SUBMISSION", "REJECTED"].contains(state) ? .open : state == "APPROVED" ? .approved : .locked }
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
    /// By name: those asked for that exist.
    var pages: [String: Page] = [:]
    var languages: Set<String> { Set((locales ?? [:]).keys).union((texts ?? [:]).keys) }
    /// The languages the version has, also those without a text, and those the app has a name in, which are separate.
    /// The app's are nil when nothing asked for them.
    var ofVersion: Set<String> = [], ofApp: Set<String>?
    /// All that the store has, to tell a new one from a misspelt one. Only read when one is missing.
    var known: Set<String>?
}

/// App Store Connect, through `asc`. Nothing outside this file knows about `asc`; it holds the credentials.
struct AppStore {
    static func limit(_ slot: String) -> Int { isPreviews(slot) ? 3 : Layout.Placement(rawValue: slot) == nil ? 10 : 1 }
    /// `asc` has these only from the store (`asc asset-library specs`), and `montra check` works without a connection.
    /// The store also takes smaller search images, which a drawn slide has no use for.
    static let creativeSizes: [String: Set<[Int]>] = [
        Layout.Placement.header.rawValue: [[3840, 1646], [5244, 2950]], Layout.Placement.search.rawValue: [[3840, 2560], [5244, 2950]],
    ]
    /// Videos for the same places: one size for the header, and any 3:2 from 1920 to 3840 wide for search. Both sides have to be even.
    static let creativeVideoSizes: [Layout.Placement: Set<[Int]>] = [.header: [[3840, 1646]], .search: Set((320...640).map { [$0 * 6, $0 * 4] })]
    /// The device sizes that take previews: what the library calls each, and the sizes of the video. From
    /// `asc asset-library specs`, December 2026.
    private static let previews: [String: (group: String, sizes: [[Int]])] = {
        func either(_ sizes: [Int]...) -> [[Int]] { sizes.flatMap { [$0, $0.reversed()] } }
        return ["APP_IPHONE_DUO": ("IPHONE_DUO_PROFILE", either([886, 1920])),
                "APP_IPHONE_67": ("IPHONE_DYNAMIC_ISLAND_LARGE_PROFILE", either([886, 1920])), "APP_IPHONE_65": ("IPHONE_FACE_ID_LARGE_PROFILE", either([886, 1920])),
                "APP_IPHONE_61": ("IPHONE_DYNAMIC_ISLAND_MEDIUM_PROFILE", either([886, 1920])), "APP_IPHONE_58": ("IPHONE_FACE_ID_MEDIUM_PROFILE", either([886, 1920])),
                "APP_IPHONE_55": ("IPHONE_HOME_BUTTON_LARGE_PROFILE", either([1080, 1920])), "APP_IPHONE_47": ("IPHONE_HOME_BUTTON_MEDIUM_PROFILE", either([750, 1334])),
                "APP_IPHONE_40": ("IPHONE_HOME_BUTTON_40_PROFILE", either([1080, 1920])),
                "APP_IPAD_PRO_3GEN_129": ("IPAD_13_PROFILE", either([1200, 1600])), "APP_IPAD_PRO_129": ("IPAD_129_PROFILE", either([1200, 1600], [900, 1200])),
                "APP_IPAD_PRO_3GEN_11": ("IPAD_11_PROFILE", either([1200, 1600])), "APP_IPAD_105": ("IPAD_105_PROFILE", either([1200, 1600])), "APP_IPAD_97": ("IPAD_97_PROFILE", either([900, 1200]))]
    }()
    /// What else a video has to be, wherever it goes. A preview's page says at least 15 seconds, and the specs 5: only the
    /// specs refuse one. A header or search video may have 60 frames a second too.
    static let videoSeconds = 5.0...30.0, previewSecondsOnPage = 15.0, previewRate = 30, videoBytes = 524_288_000
    /// Apple's own.
    static let usualPoster = 5.0
    var app: String, version: String
    var commands: any CommandRunner
    /// `asc` looks for its settings from here up, and leaves its failure reports here.
    var folder: URL

    /// App Store Connect keeps 6.9-inch screenshots in the 6.7-inch slot, so both names mean one slot.
    static func slot(_ deviceType: String) -> String {
        let name = deviceType.contains("APP_") ? deviceType : "APP_" + deviceType
        return name.hasSuffix("IPHONE_69") ? name.dropLast(2) + "67" : name
    }

    /// The previews of a device size are a slot beside that of its screenshots.
    /// What the library calls a device size, for screenshots and previews. Nil for one that isn't an iPhone or iPad.
    static func group(_ slot: String) -> String? { previews[deviceType(slot)]?.group }

    private static let mark = " previews"
    static func isPreviews(_ slot: String) -> Bool { slot.hasSuffix(mark) }
    /// The device size of a slot of screenshots or previews.
    static func deviceType(_ slot: String) -> String { isPreviews(slot) ? String(slot.dropLast(mark.count)) : slot }

    static func slot(_ destination: Layout.Destination, isVideo: Bool) -> String { destination.placement?.rawValue ?? slot(destination.deviceType ?? "") + (isVideo ? mark : "") }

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

    /// The sizes each slot takes. Needs no connection.
    func sizes() throws -> [String: Set<[Int]>] {
        struct Listing: Decodable {
            struct Size: Decodable { var displayType: String; var dimensions: [Dimension] }
            struct Dimension: Decodable { var width, height: Int }
            var sizes: [Size]
        }
        return try read(Listing.self, ["screenshots", "sizes", "--all"]).sizes.reduce(into: Self.creativeSizes.merging(Self.previews.map { ($0 + Self.mark, Set($1.sizes)) }) { $1 }) { result, size in
            result[Self.slot(size.displayType), default: []].formUnion(size.dimensions.map { [$0.width, $0.height] })
        }
    }

    /// Only what is asked for is read. `creativeIn` and `previewsIn`: the store languages whose header and search images,
    /// or previews, are wanted too. Each takes a request. `languages`: those something is sent to, which can be missing.
    func held(images: Bool, creativeIn: Set<String> = [], previewsIn: Set<String> = [], texts: Bool, languages: Set<String> = []) throws -> Held {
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
        var held = Held(id: found.id, state: state, locked: open.contains(state) ? nil : "version \(version) is \(state)",
                    isLive: ["READY_FOR_DISTRIBUTION", "READY_FOR_SALE"].contains(state), copyright: found.attributes.copyright,
                    locales: images ? try self.images(found.id, creativeIn: creativeIn, previewsIn: previewsIn) : nil)
        held.ofVersion = Set((held.locales ?? [:]).keys)
        // One that the version lacks can still be the app's, which decides whether it needs a name.
        guard texts || !languages.isSubset(of: held.ofVersion) else { return held }
        let pulled = try temporary { try pull(into: $0) }
        if texts { held.texts = pulled.languages }
        held.ofVersion.formUnion((pulled.folders[versionFolder] ?? [:]).keys)
        held.ofApp = Set((pulled.folders[Self.appFolder] ?? [:]).keys)
        if !languages.isSubset(of: held.ofVersion.intersection(held.ofApp!)) {
            // A pull leaves out a language without any text.
            let all = try self.languages(ofVersion: found.id)
            held.ofVersion.formUnion(all.filter(\.configured).map(\.locale))
            held.known = Set(all.map(\.locale))
        }
        return held
    }

    private struct Language: Decodable { var locale: String; var configured: Bool }
    /// All that the store has, and whether the version has each.
    private func languages(ofVersion id: String) throws -> [Language] {
        struct Listing: Decodable { var locales: [Language] }
        return try read(Listing.self, ["localizations", "supported-locales", "--version", id]).locales
    }

    /// Adds a language without any text to the version, unless it is there. The app needs a name in it first, or the store
    /// may give it the one of the main language.
    func add(language: String, toVersion id: String) throws {
        _ = try asc(["localizations", "create", "--app", app, "--version", id, "--locale", language, "--if-exists", "skip"])
    }

    private func images(_ version: String, creativeIn: Set<String>, previewsIn: Set<String>) throws -> [String: Held.Locale] {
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
            let types = (creativeIn.contains(locale.locale) ? Self.types.values.sorted() : []) + (previewsIn.contains(locale.locale) ? [Self.previewType] : [])
            if !types.isEmpty { images.merge(try placed(Held.Locale(id: locale.versionLocalizationId, images: [:]), types)) { $1 } }
            locales[locale.locale] = Held.Locale(id: locale.versionLocalizationId, images: images)
        }
        return locales
    }

    // MARK: Custom Product Pages

    /// What to read of a page, by its name in the store.
    struct PageRequest { var languages: Set<String>; var screenshots: Bool; var placements: [Layout.Placement] }

    /// The names of all pages, and those asked for. Each takes a few requests, and one more for each language.
    func pages(_ wanted: [String: PageRequest]) throws -> (names: [String], pages: [String: Held.Page]) {
        struct Pages: Decodable {
            struct Page: Decodable { var id: String; var attributes: Attributes }
            struct Attributes: Decodable { var name: String }
            var data: [Page]
        }
        struct Versions: Decodable {
            struct Version: Decodable { var id: String; var attributes: Attributes }
            struct Attributes: Decodable { var version, state: String? }
            var data: [Version]
        }
        struct Localizations: Decodable {
            struct Localization: Decodable { var id: String; var attributes: Attributes }
            struct Attributes: Decodable { var locale: String }
            var data: [Localization]
        }
        let all = try read(Pages.self, Self.customPages + ["list", "--app", app, "--paginate"]).data
        var pages: [String: Held.Page] = [:]
        for (name, request) in wanted {
            guard let id = all.first(where: { $0.attributes.name == name })?.id else { continue }
            let versions = try read(Versions.self, Self.customPages + ["versions", "list", "--custom-page-id", id, "--paginate"]).data
            let newest = versions.max { Int($0.attributes.version ?? "") ?? 0 < Int($1.attributes.version ?? "") ?? 0 }
            var page = Held.Page(id: id, state: newest?.attributes.state ?? "without a version")
            if let newest, page.access != .locked {
                let types = (request.screenshots ? [Self.screenshotType] : []) + request.placements.map { Self.types[$0]! }
                for place in try read(Localizations.self, Self.customPages + ["localizations", "list", "--custom-page-version-id", newest.id, "--paginate"]).data {
                    var locale = Held.Locale(id: place.id, images: [:], isPage: true)
                    if request.languages.contains(place.attributes.locale) { locale.images = try placed(locale, types) }
                    page.locales[place.attributes.locale] = locale
                }
            }
            pages[name] = page
        }
        return (all.map(\.attributes.name).sorted(), pages)
    }

    /// The store starts it from the approved one, which stays on sale until the new one is approved too.
    func makeVersion(ofPage id: String) throws { _ = try asc(Self.customPages + ["versions", "create", "--custom-page-id", id]) }

    private static let customPages = ["product-pages", "custom-pages"], screenshotType = "APP_SCREENSHOT"

    /// Makes a slot hold exactly the images in `images`, in name order. What is there already isn't sent again.
    /// Returns what asc said about requests it had to send again.
    func replace(locale: String, slot: String, with images: URL) throws -> [String] {
        // asc waits up to half an hour for another upload on this Mac, then for the store to process each image.
        let result = try run(["screenshots", "upload", "--app", app, "--version-localization", locale, "--device-type", slot,
                     "--path", images.path, "--replace", "--confirm"], timeout: 3600, retryLog: true)
        return result.errors.split(separator: "\n").map(String.init).filter { $0.localizedCaseInsensitiveContains("retry") }
    }

    // MARK: Header and search images, and previews
    //
    // They live in the app's Asset Library, and a placement puts one on a page. The store doesn't say what the file it
    // got was, so its checksum goes in the file's name, which the store keeps.

    private static let types: [Layout.Placement: String] = [.header: "PRODUCT_PAGE_HEADER_ASSET", .search: "APP_STORE_SEARCH_RESULTS_ASSET"]
    static func fileName(_ name: String, checksum: String) -> String { "\(name)-\(checksum).png" }
    private static func checksum(_ fileName: String?) -> String? { (fileName?.firstMatch(of: /-([0-9a-f]{32})\.png$/)?.1).map(String.init) }
    /// A video goes by what was drawn, since its file differs each time it is written. Its name also has its poster, in
    /// milliseconds: the store doesn't let it change once the video is approved, and other pages may show the same one. So
    /// another poster is another video.
    static func videoKey(checksum: String, poster: Double) -> String { "\(checksum)-\(Int((poster * 1000).rounded()))" }
    static func videoName(_ name: String, key: String) -> String { "\(name)-\(key).mp4" }
    private static func videoKey(_ fileName: String?) -> String? { (fileName?.firstMatch(of: /-([0-9a-f]{32}-[0-9]+)\.mp4$/)?.1).map(String.init) }

    private struct Asset: Decodable {
        struct Attributes: Decodable { var fileName, state, specId: String?; var stateDetails: Details?; var previewFrameImage: Poster? }
        struct Poster: Decodable { struct Delivery: Decodable { var state: String? }; var state: Delivery? }
        /// Only for telling people, so any shape will do.
        struct Details: Decodable {
            struct Detail: Decodable { var code, description: String? }
            var text: String
            init(from decoder: any Decoder) throws {
                text = ((try? [Detail](from: decoder)) ?? []).compactMap { $0.description ?? $0.code }.joined(separator: "; ")
            }
        }
        var id: String
        var attributes: Attributes
        var state: String { attributes.state ?? "unknown" }
        /// Sent, but the store isn't done with it.
        var isProcessing: Bool { state == "UPLOAD_COMPLETE" }
        /// Never arrived, or can't be shown: another copy has to be sent.
        var isUnusable: Bool { ["AWAITING_UPLOAD", "FAILED", "REJECTED", "ARCHIVED"].contains(state) }
        /// Of a video. A state montra doesn't know counts as not ready, so that no copy is sent.
        var progress: Video.Progress {
            let poster = attributes.previewFrameImage?.state?.state
            if isUnusable || poster == "FAILED" {
                return .failed(["it is \(isUnusable ? state : "without its poster frame")", attributes.stateDetails?.text ?? ""].filter { !$0.isEmpty }.joined(separator: ": "))
            }
            let done = ["PREPARE_FOR_SUBMISSION", "READY_FOR_REVIEW", "WAITING_FOR_REVIEW", "IN_REVIEW", "ACCEPTED", "APPROVED"].contains(state)
            return done && attributes.specId != nil && poster == "COMPLETE" ? .ready : .processing
        }
    }

    /// What is placed on a page, by slot and in its order.
    private func placed(_ locale: Held.Locale, _ types: [String]) throws -> [String: [Held.Image]] {
        struct Listing: Decodable {
            struct Placement: Decodable { var id: String; var attributes: Attributes; var relationships: Media }
            struct Attributes: Decodable { var placementType: String; var placementGroup: String? }
            struct Media: Decodable { var image, video: Link? }
            struct Link: Decodable { var data: Reference? }
            struct Reference: Decodable { var id: String }
            var data: [Placement]
            var included: [Asset]?
        }
        let listing = try read(Listing.self, ["asset-library", "placements", "list"] + locale.parent + [
                                              "--placement-type", types.joined(separator: ","), "--include", "image,video", "--sort", "placementGroupPosition", "--paginate"])
        let assets = Dictionary((listing.included ?? []).map { ($0.id, $0) }) { first, _ in first }
        return listing.data.reduce(into: [:]) { result, placement in
            let isPreview = placement.attributes.placementType == Self.previewType, isScreenshot = placement.attributes.placementType == Self.screenshotType, isVideo = placement.relationships.video?.data != nil
            guard let slot = isPreview || isScreenshot ? Self.previews.first(where: { $0.value.group == placement.attributes.placementGroup }).map({ $0.key + (isPreview ? Self.mark : "") })
                : Self.types.first(where: { $0.value == placement.attributes.placementType })?.key.rawValue else { return }
            let media = placement.relationships, asset = (media.image?.data ?? media.video?.data).flatMap { assets[$0.id] }
            // One that montra didn't send, or that can't be shown, matches no slide, so it is replaced.
            let checksum = asset?.isUnusable == false ? (isScreenshot ? asset?.id : isVideo ? Self.videoKey(asset?.attributes.fileName) : Self.checksum(asset?.attributes.fileName)) : nil
            result[slot, default: []].append(Held.Image(id: placement.id, file: asset?.attributes.fileName ?? placement.id,
                                                                 state: asset?.isProcessing == true && !isVideo ? asset!.state : "COMPLETE", checksum: checksum ?? "",
                                                                 isVideo: isVideo))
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

    /// Puts an image or a video of the library in its place on a page. What was there stays in the library.
    func place(_ media: String, isVideo: Bool = false, _ placement: Layout.Placement, on locale: Held.Locale, insteadOf old: Held.Image?) throws {
        let place = locale.parent + [isVideo ? "--video-id" : "--image-id", media, "--placement-type", Self.types[placement]!]
        if let old, old.isVideo == isVideo {
            _ = try asc(["asset-library", "placements", "swap"] + place + ["--placement-id", old.id, "--confirm"])
            return
        }
        // The store doesn't swap an image for a video, or a video for an image.
        if let old { _ = try asc(["asset-library", "placements", "delete", "--id", old.id, "--confirm"]) }
        _ = try asc(["asset-library", "placements", "create"] + place)
    }

    // MARK: Videos of the library

    private static let previewType = "APP_PREVIEW"
    private static func category(isPreview: Bool) -> String { isPreview ? "APP_SCREENSHOTS_AND_PREVIEWS" : "CREATIVE_ASSETS" }

    struct Video {
        enum Progress: Equatable { case failed(String), processing, ready }
        var id: String; var progress: Progress
        /// Every copy of it that the store couldn't process, by id, and why.
        var failures: [String: String] = [:]
    }

    /// The videos in the app's library that montra sent, by key: previews, header and search videos, or both. Of two with one key, the one that got further.
    func videos(previews: Bool, creative: Bool) throws -> [String: Video] {
        struct Listing: Decodable { var data: [Asset] }
        func rank(_ video: Video) -> Int { switch video.progress { case .failed: 0; case .processing: 1; case .ready: 2 } }
        let categories = (previews ? [Self.category(isPreview: true)] : []) + (creative ? [Self.category(isPreview: false)] : [])
        guard !categories.isEmpty else { return [:] }
        return try read(Listing.self, ["asset-library", "videos", "list", "--app", app, "--category", categories.joined(separator: ","), "--paginate"]).data.reduce(into: [:]) { result, asset in
            guard let key = Self.videoKey(asset.attributes.fileName) else { return }
            let video = Video(id: asset.id, progress: asset.progress), other = result[key]
            var best = other.map { rank($0) < rank(video) ? video : $0 } ?? video
            best.failures = other?.failures ?? [:]
            if case .failed(let why) = video.progress { best.failures[video.id] = why }
            result[key] = best
        }
    }

    /// asc looks into a video with it before sending one.
    func canSendVideos() throws -> Bool { try commands.run(["ffprobe", "-version"], in: folder, timeout: 60).status != 127 }

    /// The frame that shows at a moment, as HH:MM:SS:FF. `asc` says that it takes HH:MM:SS.mmm as well, but Apple refuses that.
    static func timeCode(_ seconds: Double, rate: Int) -> String {
        // A frame's moment written in milliseconds can be a hair before it: 0.033 is the second of 30.
        let frame = Int(((seconds + 0.0005) * Double(rate)).rounded(.down)), whole = frame / rate
        return String(format: "%02d:%02d:%02d:%02d", whole / 3600, whole / 60 % 60, whole % 60, frame % rate)
    }

    /// Adds a video to the app's library. The store then processes it, for minutes or longer; this doesn't wait.
    /// - poster: the time code of the frame that stands for it.
    func add(video file: URL, poster: String, isPreview: Bool) throws -> String {
        struct Receipt: Decodable { var videoId: String }
        return try read(Receipt.self, ["asset-library", "videos", "upload", "--app", app, "--category", Self.category(isPreview: isPreview), "--file", file.path, "--time-code", poster, "--no-wait"], timeout: 3900).videoId
    }

    /// Makes a slot of previews, or of a Custom Product Page's screenshots, hold exactly these of the library, in order.
    /// What else is in it stays in the library.
    /// - media: each one's key, and its id for one that isn't on the page yet.
    func place(_ media: [(key: String, id: String?)], in slot: String, on locale: Held.Locale, insteadOf old: [Held.Image]) throws {
        struct Receipt: Decodable { var id: String }
        let group = Self.group(slot)!, isVideo = Self.isPreviews(slot)
        var kept: [String: String] = [:]
        // First, since a full slot takes no more.
        for image in old {
            if let key = image.checksum, media.contains(where: { $0.key == key }), kept[key] == nil { kept[key] = image.id }
            else { _ = try asc(["asset-library", "placements", "delete", "--id", image.id, "--confirm"]) }
        }
        var order = old.map(\.id).filter(kept.values.contains), isNew = false
        for one in media where kept[one.key] == nil {
            guard let asset = one.id else { continue }
            let id = try read(Receipt.self, ["asset-library", "placements", "create"] + locale.parent + [isVideo ? "--video-id" : "--image-id", asset,
                                             "--placement-type", isVideo ? Self.previewType : Self.screenshotType, "--placement-group", group]).id
            kept[one.key] = id
            order.append(id)
            isNew = true
        }
        let wanted = media.compactMap { kept[$0.key] }
        // The store puts a new one last.
        guard wanted.count > 1, isNew || order != wanted else { return }
        _ = try asc(["asset-library", "placements", "reorder"] + locale.parent + ["--placement-group", group, "--placement-ids", wanted.joined(separator: ",")])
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

    /// Changes these texts, by language, and no others. A language that the app or the version lacks is added. asc takes a language that its folder lacks for one to delete, and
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
