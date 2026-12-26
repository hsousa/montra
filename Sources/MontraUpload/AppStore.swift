import Foundation
import MontraCore

/// What the store holds for one version: the screenshots of each slot, in order.
struct Held {
    struct Image {
        var id, file, state: String
        /// MD5 of the file that was sent.
        var checksum: String?
    }
    struct Locale {
        /// The store's own id for this version in this language.
        var id: String
        /// By slot.
        var images: [String: [Image]]
    }
    /// Why the version can't be changed now, if it can't.
    var locked: String?
    var state: String
    var locales: [String: Locale]
}

/// App Store Connect, through `asc`. Nothing outside this file knows about `asc`; it holds the credentials.
struct AppStore {
    static let limit = 10
    var app: String, version: String
    var commands: any CommandRunner
    /// `asc` looks for its settings from here up, and leaves its failure reports here.
    var folder: URL

    /// App Store Connect keeps 6.9-inch screenshots in the 6.7-inch slot, so both names mean one slot.
    static func slot(_ deviceType: String) -> String {
        let name = deviceType.contains("APP_") ? deviceType : "APP_" + deviceType
        return name.hasSuffix("IPHONE_69") ? name.dropLast(2) + "67" : name
    }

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

    private func read<Value: Decodable>(_ type: Value.Type, _ arguments: [String]) throws -> Value {
        let data = try asc(arguments)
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
        return try read(Listing.self, ["screenshots", "sizes", "--all"]).sizes.reduce(into: [:]) { result, size in
            result[Self.slot(size.displayType), default: []].formUnion(size.dimensions.map { [$0.width, $0.height] })
        }
    }

    func held() throws -> Held {
        struct Versions: Decodable {
            struct Version: Decodable { var id: String; var attributes: Attributes }
            struct Attributes: Decodable { var appVersionState, appStoreState: String? }
            var data: [Version]
        }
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
        guard let found = try read(Versions.self, ["versions", "list", "--app", app, "--version", version, "--platform", "IOS"]).data.first else {
            throw MontraError(.missing, "App Store Connect has no version \(version)", field: "--version", fix: "Create the version there first, or give one that exists.")
        }
        let state = found.attributes.appVersionState ?? found.attributes.appStoreState ?? "unknown"
        let open = ["PREPARE_FOR_SUBMISSION", "DEVELOPER_REJECTED", "REJECTED", "METADATA_REJECTED", "INVALID_BINARY"]
        let listing = try read(Listing.self, ["screenshots", "list", "--version-id", found.id])
        var locales: [String: Held.Locale] = [:]
        for locale in listing.localizations {
            var images: [String: [Held.Image]] = [:]
            for slot in locale.sets {
                images[Self.slot(slot.set.attributes.screenshotDisplayType)] = (slot.screenshots ?? []).map {
                    Held.Image(id: $0.id, file: $0.attributes.fileName ?? $0.id, state: $0.attributes.assetDeliveryState?.state ?? "unknown",
                               checksum: $0.attributes.sourceFileChecksum?.lowercased())
                }
            }
            locales[locale.locale] = Held.Locale(id: locale.versionLocalizationId, images: images)
        }
        return Held(locked: open.contains(state) ? nil : "version \(version) is \(state)", state: state, locales: locales)
    }

    /// Makes a slot hold exactly the images in `images`, in name order. What is there already isn't sent again.
    /// Returns what asc said about requests it had to send again.
    func replace(locale: String, slot: String, with images: URL) throws -> [String] {
        // asc waits up to half an hour for another upload on this Mac, then for the store to process each image.
        let result = try run(["screenshots", "upload", "--app", app, "--version-localization", locale, "--device-type", slot,
                     "--path", images.path, "--replace", "--confirm"], timeout: 3600, retryLog: true)
        return result.errors.split(separator: "\n").map(String.init).filter { $0.localizedCaseInsensitiveContains("retry") }
    }
}
