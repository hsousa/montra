import CryptoKit
import Foundation
import Testing
@testable import MontraCore
@testable import MontraUpload

/// Answers like `asc`, with a store in memory.
private final class FakeAsc: CommandRunner, @unchecked Sendable {
    struct Image { var id, file, checksum, state: String }
    /// Language → slot → images.
    var held: [String: [String: [Image]]] = ["en-US": [:], "en-GB": [:], "pt-BR": [:]]
    var state = "PREPARE_FOR_SUBMISSION"
    var installed = true
    var failUploadsAfter = Int.max, failPlacementsAfter = Int.max
    /// The upload says it worked but keeps nothing.
    var forgets = false
    /// What asc says about requests it sent again.
    var retryLog = ""
    var log: [[String]] = []
    /// The Asset Library, by image id, and what is placed: language → type → placement.
    struct Asset { var file: String; var state = "PREPARE_FOR_SUBMISSION" }
    struct Placement { var id, asset: String; var video = false }
    /// The store page's texts: language → field → text, as `asc metadata` splits them. And the version's copyright.
    var appTexts: [String: [String: String]] = [:], versionTexts: [String: [String: String]] = [:]
    var copyright = "2025 Example"
    /// The push says it worked, but the store keeps the old text of this field.
    var ignores: String?
    var pushFails = false
    /// The version's languages, also those without a text, which a pull leaves out.
    var languages: Set<String> { Set(held.keys).union(versionTexts.keys) }
    var addFails = false
    /// A language that was added doesn't show up.
    var hidesNew = false
    /// The version has it, and the list of screenshots doesn't say so yet.
    var unlisted: String?
    private func add(_ language: String) { if held[language] == nil, !hidesNew { held[language] = [:] } }
    var textChanges: [String] { log.filter { $0.contains("push") || $0.contains("update") }.map { "\($0[1]) \($0[2])" } }
    var library: [String: Asset] = [:]
    var placed: [String: [String: Placement]] = [:]
    /// The image arrives, but asc gives up waiting for it to be processed.
    var timesOut = false
    /// The library's videos, by id, and the previews on a page: language → group → placements, in order.
    struct Video { var file: String; var state = "PREPARE_FOR_SUBMISSION", poster = "COMPLETE", code = "", category = "APP_SCREENSHOTS_AND_PREVIEWS" }
    var videos: [String: Video] = [:]
    var previews: [String: [String: [Placement]]] = [:]
    /// How often the library is listed before a video that was sent is ready.
    var processing = 0
    var fails = false
    var hasProbe = true
    /// How a video the store is done with ends up.
    private func process() {
        processing -= 1
        for (id, video) in videos where video.state == "UPLOAD_COMPLETE" && processing < 0 { videos[id]!.state = fails ? "FAILED" : "PREPARE_FOR_SUBMISSION" }
    }
    /// Custom Product Pages by name: their versions, oldest first. A language's placements are in `placed` and `previews`
    /// under the id of its localization, `<version>-<language>`, and the screenshots in `shots`.
    struct Page { var versions: [(id: String, state: String, languages: [String])] }
    var pages: [String: Page] = [:]
    /// Localization → group → placements, whose asset is a screenshot's id.
    var shots: [String: [String: [Placement]]] = [:]
    /// The store makes a new version without what the last one had.
    var makesBareVersions = false
    var changes: [String] { log.filter { $0.contains("asset-library") && !$0.contains("list") }.map { "\($0[2]) \($0[3])" } }
    var uploads: [[String]] { log.filter { $0.starts(with: ["asc", "screenshots", "upload"]) } }

    func run(_ command: [String], in folder: URL?, timeout: TimeInterval, stop: Stop?) throws -> CommandResult {
        // A global flag, which asc takes only before the command.
        let logsRetries = command.dropFirst().first == "--retry-log", command = command.filter { $0 != "--retry-log" }
        log.append(command)
        if command.first == "ffprobe" { return CommandResult(status: hasProbe ? 0 : 127) }
        guard installed else { return CommandResult(status: 127, errors: "env: asc: No such file or directory") }
        func option(_ name: String) -> String { command.firstIndex(of: name).map { command[$0 + 1] } ?? "" }
        func json(_ value: Any) throws -> CommandResult { CommandResult(output: String(decoding: try JSONSerialization.data(withJSONObject: value), as: UTF8.self)) }
        switch command.dropFirst().prefix(2).joined(separator: " ") {
        case "screenshots sizes":
            return try json(["sizes": ["APP_IPHONE_69", "APP_IPHONE_67", "APP_IPHONE_DUO"].map { ["displayType": $0, "dimensions": [["width": 4, "height": 8]]] }])
        case "versions list":
            return try json(["data": option("--version") == "1.2" ? [["id": "v1", "attributes": ["appVersionState": state, "copyright": copyright]]] : []])
        case "versions update":
            #expect(option("--version-id") == "v1" && option("--app") == "42")
            copyright = option("--copyright")
            return CommandResult(output: "{}")
        case "metadata pull":
            #expect(option("--version") == "1.2" && option("--platform") == "IOS")
            for (name, texts) in [("app-info", appTexts), ("version/1.2", versionTexts)] {
                let folder = URL(filePath: option("--dir")).appending(path: name)
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                for (language, fields) in texts where !fields.isEmpty { try JSON.encoder().encode(fields).write(to: folder.appending(path: "\(language).json")) }
            }
            return CommandResult(output: "{}")
        case "metadata push":
            #expect(option("--version") == "1.2" && option("--platform") == "IOS" && !command.contains("--allow-deletes"))
            if pushFails { return CommandResult(status: 1, errors: "rate limited") }
            var error = "--allow-deletes is required"
            func read(_ name: String, _ held: [String: [String: String]]) throws -> [String: [String: String]]? {
                let folder = URL(filePath: option("--dir")).appending(path: name)
                guard let files = try? FileManager.default.contentsOfDirectory(atPath: folder.path) else { return held }
                // The real one takes a missing language for one to delete, and refuses.
                guard Set(files).isSuperset(of: held.filter { !$0.value.isEmpty }.keys.map { "\($0).json" }) else { return nil }
                return try files.reduce(into: held) { result, file in
                    let language = String(file.dropLast(5))
                    var new = try JSONDecoder().decode([String: String].self, from: Data(contentsOf: folder.appending(path: file)))
                    #expect(!new.isEmpty) // It refuses a file without a field.
                    if name == "app-info", held[language] == nil, new["name"] == nil { error = "requires name when creating a new locale" }
                    if let ignores { new[ignores] = nil }
                    result[language, default: [:]].merge(new) { $1 }
                }
            }
            guard let app = try read("app-info", appTexts), let version = try read("version/1.2", versionTexts), error.hasPrefix("--allow") else { return CommandResult(status: 2, errors: error) }
            // The store then makes an empty one in the version.
            for language in app.keys where appTexts[language] == nil { add(language) }
            (appTexts, versionTexts) = (app, version)
            return CommandResult(output: "{}")
        case "localizations supported-locales":
            #expect(option("--version") == "v1")
            let all = Set(["en-US", "en-GB", "en-AU", "pt-BR", "fr-FR", "de-DE", "ja"]).union(languages)
            return try json(["versionId": "v1", "locales": all.sorted().map { ["locale": $0, "configured": languages.contains($0)] }])
        case "localizations create":
            #expect(option("--version") == "v1" && option("--app") == "42" && option("--if-exists") == "skip")
            // Else the store makes the app's one from its main language.
            #expect(appTexts[option("--locale")]?["name"] != nil)
            if addFails { return CommandResult(status: 1, errors: "rate limited") }
            add(option("--locale"))
            return CommandResult(output: "{}")
        case "screenshots list":
            #expect(option("--version-id") == "v1")
            return try json(["versionLocalizationId": "", "sets": [], "localizations": held.filter { $0.key != unlisted }.map { locale, slots in
                ["locale": locale, "versionLocalizationId": "id-\(locale)", "sets": slots.map { slot, images in
                    ["set": ["id": "s", "attributes": ["screenshotDisplayType": slot]], "screenshots": images.map {
                        ["id": $0.id, "attributes": ["fileName": $0.file, "sourceFileChecksum": $0.checksum, "assetDeliveryState": ["state": $0.state]]]
                    }]
                }]
            }])
        case "screenshots upload":
            #expect(command.contains("--replace") && command.contains("--confirm") && option("--app") == "42")
            if uploads.count > failUploadsAfter { return CommandResult(status: 1, errors: "rate limited") }
            if !forgets {
                let folder = URL(filePath: option("--path"))
                #expect(!folder.path.contains("TemporaryItems")) // The real asc can't read there.
                held[String(option("--version-localization").dropFirst(3))]![option("--device-type")] = try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted().map {
                    Image(id: $0, file: $0, checksum: md5(try Data(contentsOf: folder.appending(path: $0))), state: "COMPLETE")
                }
            }
            return CommandResult(output: "{}", errors: logsRetries ? retryLog : "")
        case "product-pages custom-pages":
            let found = pages.first { "page-\($0.key)" == option("--custom-page-id") }
            switch command.dropFirst(3).prefix(2).joined(separator: " ") {
            case "list --app": return try json(["data": pages.keys.sorted().map { ["id": "page-\($0)", "attributes": ["name": $0]] }])
            case "versions list": return try json(["data": found!.value.versions.enumerated().map { ["id": $1.id, "attributes": ["version": "\($0 + 1)", "state": $1.state]] }])
            case "versions create":
                let last = found!.value.versions.last!, id = "n\(log.count)"
                #expect(last.state == "APPROVED")
                pages[found!.key]!.versions.append((id, "PREPARE_FOR_SUBMISSION", makesBareVersions ? [] : last.languages))
                for language in last.languages {
                    // Placements of its own, on the same media.
                    placed["\(id)-\(language)"] = placed["\(last.id)-\(language)"]?.mapValues { Placement(id: "\(id)-\($0.id)", asset: $0.asset, video: $0.video) }
                    shots["\(id)-\(language)"] = shots["\(last.id)-\(language)"]?.mapValues { $0.map { Placement(id: "\(id)-\($0.id)", asset: $0.asset) } }
                }
                return try json(["data": ["id": id]])
            case "localizations list":
                let version = pages.values.flatMap(\.versions).first { $0.id == option("--custom-page-version-id") }!
                return try json(["data": version.languages.map { ["id": "\(version.id)-\($0)", "attributes": ["locale": $0]] }])
            default:
                Issue.record("unexpected \(command)")
                return CommandResult(status: 1)
            }
        case "asset-library placements":
            let onPage = option("--custom-page-localization-id")
            let action = command[3], locale = onPage.isEmpty ? String(option("--version-localization-id").dropFirst(3)) : onPage, type = option("--placement-type")
            if !onPage.isEmpty, action != "list" {
                #expect(pages.values.contains { $0.versions.last.map { ["PREPARE_FOR_SUBMISSION", "REJECTED"].contains($0.state) && onPage.hasPrefix("\($0.id)-") } ?? false }, "changes a page that can't be")
            }
            if action == "create", changes.count(where: { $0 == "placements create" }) > failPlacementsAfter { return CommandResult(status: 1, errors: "rate limited") }
            if action == "delete", let there = shots.first(where: { $0.value.values.contains { $0.contains { $0.id == option("--id") } } })?.key {
                shots[there] = shots[there]!.mapValues { $0.filter { $0.id != option("--id") } }
                return CommandResult(output: "{}")
            }
            if type == "APP_SCREENSHOT" || action == "reorder" && shots[locale] != nil {
                let group = option("--placement-group"), there = shots[locale]?[group] ?? []
                if action == "create" {
                    #expect(held.values.contains { $0.values.contains { $0.contains { $0.id == option("--image-id") } } })
                    guard there.count < 10 else { return CommandResult(status: 1, errors: "full") }
                    shots[locale, default: [:]][group] = [Placement(id: "p\(log.count)", asset: option("--image-id"))] + there
                    return try json(["id": "p\(log.count)"])
                }
                if action == "reorder" {
                    let ids = option("--placement-ids").split(separator: ",").map(String.init)
                    #expect(Set(ids) == Set(there.map(\.id)))
                    shots[locale]![group] = ids.compactMap { id in there.first { $0.id == id } }
                    return CommandResult(output: "{}")
                }
            }
            if action == "list" {
                #expect(option("--sort") == "placementGroupPosition")
                let types = type.split(separator: ",").map(String.init)
                let mine = placed[locale, default: [:]].filter { types.contains($0.key) }.map { ($0, "DEFAULT_PROFILE", $1) }
                    + (types.contains("APP_SCREENSHOT") ? shots[locale, default: [:]].flatMap { group, all in all.map { ("APP_SCREENSHOT", group, $0) } } : [])
                    + (types.contains("APP_PREVIEW") ? previews[locale, default: [:]].flatMap { group, all in all.map { ("APP_PREVIEW", group, $0) } } : [])
                return try json(["data": mine.map { type, group, placement in
                    ["id": placement.id, "attributes": ["placementType": type, "placementGroup": group, "state": "ACTIVE"],
                     "relationships": ["image": ["data": placement.video ? NSNull() : ["id": placement.asset] as Any], "video": ["data": placement.video ? ["id": placement.asset] as Any : NSNull()]]]
                }, "included": mine.map { _, _, placement in
                    ["id": placement.asset, "attributes": ["fileName": videos[placement.asset]?.file ?? library[placement.asset]?.file ?? "a screenshot", "state": videos[placement.asset]?.state ?? library[placement.asset]?.state ?? "APPROVED", "stateDetails": NSNull()]]
                }])
            }
            if type == "APP_PREVIEW" || action == "reorder" || previews.values.contains(where: { $0.values.contains { $0.contains { $0.id == option("--id") } } }) {
                let group = option("--placement-group")
                switch action {
                case "create":
                    #expect(videos[option("--video-id")]?.state == "PREPARE_FOR_SUBMISSION")
                    let there = previews[locale]?[group] ?? []
                    guard there.count < 3 else { return CommandResult(status: 1, errors: "full") }
                    // At the front, since nothing says where the store puts it.
                    previews[locale, default: [:]][group] = [Placement(id: "p\(log.count)", asset: option("--video-id"), video: true)] + there
                    return try json(["id": "p\(log.count)", "created": true])
                case "reorder":
                    let there = previews[locale]![group]!, ids = option("--placement-ids").split(separator: ",").map(String.init)
                    #expect(Set(ids) == Set(there.map(\.id)))
                    previews[locale]![group] = ids.compactMap { id in there.first { $0.id == id } }
                default:
                    #expect(action == "delete" && command.contains("--confirm"))
                    previews = previews.mapValues { $0.mapValues { $0.filter { $0.id != option("--id") } } }
                }
                return CommandResult(output: "{}")
            }
            switch action {
            case "delete":
                #expect(command.contains("--confirm"))
                for locale in placed.keys { placed[locale] = placed[locale]!.filter { $0.value.id != option("--id") } }
            case "create", "swap":
                let old = placed[locale]?[type], video = option("--video-id"), asset = video.isEmpty ? option("--image-id") : video
                #expect(action == "create" ? old == nil : old?.id == option("--placement-id") && old?.video == !video.isEmpty && command.contains("--confirm"))
                #expect((video.isEmpty ? library[asset]?.state : videos[asset]?.state) == "PREPARE_FOR_SUBMISSION" && videos[video]?.category ?? "CREATIVE_ASSETS" == "CREATIVE_ASSETS")
                placed[locale, default: [:]][type] = Placement(id: "p\(log.count)", asset: asset, video: !video.isEmpty)
            default: Issue.record("unexpected \(command)")
            }
            return CommandResult(output: "{}")
        case "asset-library videos":
            let categories = option("--category").split(separator: ",").map(String.init)
            #expect(option("--app") == "42" && !categories.isEmpty && Set(categories).isSubset(of: ["APP_SCREENSHOTS_AND_PREVIEWS", "CREATIVE_ASSETS"]))
            if command[3] == "list" {
                process()
                return try json(["data": videos.filter { categories.contains($0.value.category) }.sorted { $0.key.localizedStandardCompare($1.key) == .orderedAscending }.map { id, video in
                    ["id": id, "attributes": ["fileName": video.file, "state": video.state, "specId": "s", "previewFrameImage": ["state": ["state": video.poster]],
                                              "stateDetails": [["code": "X", "description": "no sound"]]]]
                }])
            }
            #expect(command[3] == "upload" && command.contains("--no-wait"))
            // asc says that it takes HH:MM:SS.mmm too, but Apple refuses it.
            guard option("--time-code").wholeMatch(of: /[0-9]{2}:[0-5][0-9]:[0-5][0-9]:[0-5][0-9]/) != nil else {
                return CommandResult(status: 5, errors: "'\(option("--time-code"))' is not a valid timecode. Use the 'HH:MM:SS:FF' format.")
            }
            videos["v\(log.count)"] = Video(file: URL(filePath: option("--file")).lastPathComponent, state: "UPLOAD_COMPLETE", code: option("--time-code"), category: option("--category"))
            return try json(["videoId": "v\(log.count)", "state": "UPLOAD_COMPLETE"])
        case "asset-library images":
            #expect(option("--app") == "42" && option("--category") == "CREATIVE_ASSETS")
            if command[3] == "list" { return try json(["data": library.map { ["id": $0, "attributes": ["fileName": $1.file, "state": $1.state]] }]) }
            let id = "i\(log.count)"
            library[id] = Asset(file: URL(filePath: option("--file")).lastPathComponent, state: timesOut ? "UPLOAD_COMPLETE" : "PREPARE_FOR_SUBMISSION")
            return timesOut ? CommandResult(status: 1, errors: "timed out") : try json(["imageId": id])
        default:
            Issue.record("unexpected \(command)")
            return CommandResult(status: 1)
        }
    }
}

private func md5(_ data: Data) -> String { Insecure.MD5.hash(data: data).map { String(format: "%02x", $0) }.joined() }

@Suite struct UploadTests {
    let root = scratch()
    private let asc = FakeAsc()

    private func upload(app: String = "\"appStoreId\": \"42\", ", store: String = "[\"en-US\", \"en-GB\"]", version: String = "1.2", pages: String? = nil) throws -> Upload {
        let config = sample.replacing("\"capture\"", with: (pages.map { "\"pages\": [\($0)], " } ?? "") + "\"capture\"").replacing("\"product\"", with: app + "\"product\"").replacing("{ \"id\": \"en\" }", with: "{ \"id\": \"en\", \"store\": \(store) }")
        return Upload(project: Project(root: root, config: try Project.parse(Data(config.utf8))), version: version, commands: asc, pause: { [waits] in waits.add($0) })
    }
    private final class Waits: @unchecked Sendable { var seconds = 0.0; func add(_ more: Double) { seconds += more } }
    private let waits = Waits()

    /// Slides are text files here: this stage never looks inside them.
    private func draw(_ set: String = "main", _ slides: [String] = ["a", "b"], device: String = "IPHONE_69", order: [Int]? = nil, only: [String] = ["en", "pt-BR"], canvas: [Int] = [4, 8],
                      problems: [MontraError] = []) throws {
        let sets = root.appending(path: "screenshots/sets")
        try FileManager.default.createDirectory(at: sets, withIntermediateDirectories: true)
        let ids = slides.map { "{ \"id\": \"\($0)\" }" }.joined(separator: ","), place = order.map { ", \"order\": \($0)" } ?? ""
        try Data("{ \"canvas\": \(canvas), \"slides\": [\(ids)], \"store\": { \"provider\": \"app-store\", \"deviceType\": \"\(device)\"\(place) }, \"locales\": \(only) }".utf8).write(to: sets.appending(path: "\(set).json"))
        for locale in only {
            let folder = root.appending(path: ".montra/out/\(locale)/\(set)")
            let layout = Layout(set: set, locale: locale, canvas: canvas, store: .init(provider: "app-store", deviceType: device, order: order),
                                slides: slides.enumerated().map { .init(id: $1, file: "0\($0 + 1)-\($1).png", layers: [], problems: problems, warnings: []) })
            try layout.save(folder)
            for slide in layout.slides { try Data("\(locale) \(set) \(slide.id)".utf8).write(to: folder.appending(path: slide.file)) }
        }
        // Edited before it was drawn, also when a test draws a second set.
        try edit(set, Date(timeIntervalSinceNow: -100))
    }
    private func edit(_ set: String, _ date: Date) throws {
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: root.appending(path: "screenshots/sets/\(set).json").path)
    }

    private func files(_ locale: String, _ slot: String = "APP_IPHONE_67") -> [String]? { asc.held[locale]?[slot]?.map(\.file) }

    // MARK: Custom Product Pages

    private static let visits = #"{ "name": "Visits", "slides": ["b", "a"], "header": "header", "search": "find/s" }"#
    /// A set that has no `store`, for pages alone.
    private func drawForPages(_ set: String = "find", _ slides: [String] = ["r", "s"], canvas: [Int] = [3840, 2560], only: [String] = ["en", "pt-BR"]) throws {
        try draw(set, slides, only: only, canvas: canvas)
        for locale in only {
            let folder = root.appending(path: ".montra/out/\(locale)/\(set)")
            var layout = try #require(Layout.load(folder))
            layout.store = nil
            try layout.save(folder)
        }
        let ids = slides.map { "{ \"id\": \"\($0)\" }" }.joined(separator: ",")
        try Data("{ \"canvas\": \(canvas), \"slides\": [\(ids)], \"locales\": \(only) }".utf8).write(to: root.appending(path: "screenshots/sets/\(set).json"))
        try edit(set, Date(timeIntervalSinceNow: -100))
    }
    /// A page as the store has it, in English and in a language that isn't in the project.
    private func addPage(_ name: String = "Visits", state: String = "PREPARE_FOR_SUBMISSION", languages: [String] = ["en-US", "fr-FR"]) {
        asc.pages[name] = .init(versions: [("old", "REPLACED_WITH_NEW_VERSION", ["en-US"]), ("cpv", state, languages)])
    }
    private func onPage(_ localization: String) -> [String]? { asc.shots[localization]?["IPHONE_DYNAMIC_ISLAND_LARGE_PROFILE"]?.map(\.asset) }
    private func pageChanges() -> [[String]] { asc.log.filter { $0.contains("--custom-page-localization-id") && !$0.contains("list") || $0.contains("versions") && $0.contains("create") } }

    @Test func putsImagesOnAPage() throws {
        try draw()
        try drawCreative(same: true)
        try drawForPages()
        addPage()
        // Someone's own image, and a screenshot that the page shouldn't have.
        asc.library = ["theirs": .init(file: "logo.png", state: "APPROVED")]
        asc.placed["cpv-en-US"] = ["PRODUCT_PAGE_HEADER_ASSET": .init(id: "p-a", asset: "theirs")]
        asc.shots["cpv-en-US"] = ["IPHONE_DYNAMIC_ISLAND_LARGE_PROFILE": [.init(id: "p-b", asset: "gone")], "IPAD_13_PROFILE": [.init(id: "p-c", asset: "ipad")]]

        let plan = try upload(pages: Self.visits).run()
        #expect(plan.problems == [])
        let slots = plan.slots.filter { $0.page != nil }
        #expect(slots.map(\.locale) == ["en-US", "en-US", "en-US"])
        #expect(slots.map(\.place) == ["APP_IPHONE_67 on page \"Visits\"", "header on page \"Visits\"", "search on page \"Visits\""])
        #expect(slots.map(Upload.summary) == ["0 to send, 2 to put on the page, 0 already there, takes off a screenshot", "0 to send, 1 sent once with en-US, 0 already there, replaces logo.png", "1 to send, 0 already there"])
        #expect(Upload.total(slots) == "In all: 1 to send, 2 to put on pages, 1 to replace, 1 to take off pages and 0 to delete, in 3 of 3 places")
        #expect(plan.pages.map(\.makesVersion) == [false])
        #expect(plan.warnings.contains { $0.contains("Visits") && $0.contains("fr-FR") })
        #expect(asc.changes == [] && asc.uploads == [])

        let done = try upload(pages: Self.visits).run(confirm: true)
        #expect(done.problems == [])
        #expect(done.slots.allSatisfy { !$0.changes })
        // The version's own screenshots, in the page's order. Nothing is sent twice.
        #expect(onPage("cpv-en-US") == ["02-main-b.png", "01-main-a.png"])
        #expect(asc.changes.count { $0 == "images upload" } == 2)
        #expect(asc.placed["cpv-en-US"]?["PRODUCT_PAGE_HEADER_ASSET"]?.asset == asc.placed["en-US"]?["PRODUCT_PAGE_HEADER_ASSET"]?.asset)
        #expect(asc.library[asc.placed["cpv-en-US"]?["APP_STORE_SEARCH_RESULTS_ASSET"]?.asset ?? ""]?.file.hasPrefix("find-s-") == true)
        // A device size that no set is for stays as it is.
        #expect(asc.shots["cpv-en-US"]?["IPAD_13_PROFILE"]?.count == 1)

        let before = asc.changes.count
        #expect(try !upload(pages: Self.visits).run(confirm: true).sent)
        #expect(asc.changes.count == before)
        // Only the order differs.
        asc.shots["cpv-en-US"]!["IPHONE_DYNAMIC_ISLAND_LARGE_PROFILE"]!.reverse()
        #expect(try upload(pages: Self.visits).run(confirm: true).problems == [])
        #expect(asc.changes.dropFirst(before) == ["placements reorder"])
    }

    @Test func leavesAloneWhatAPageDoesNotName() throws {
        try draw()
        addPage()
        asc.library = ["theirs": .init(file: "logo.png", state: "APPROVED")]
        asc.placed["cpv-en-US"] = ["PRODUCT_PAGE_HEADER_ASSET": .init(id: "p-a", asset: "theirs")]
        #expect(try upload(pages: #"{ "name": "Visits", "slides": ["a"] }"#).run(confirm: true).problems == [])
        #expect(onPage("cpv-en-US") == ["01-main-a.png"])
        #expect(asc.placed["cpv-en-US"]?["PRODUCT_PAGE_HEADER_ASSET"]?.id == "p-a")
        #expect(asc.changes == ["placements create"])
    }

    @Test func makesANewVersionOfAnApprovedPageOnlyWhenItDiffers() throws {
        try draw()
        addPage(state: "APPROVED")
        let page = #"{ "name": "Visits", "slides": ["b", "a"] }"#
        let plan = try upload(pages: page).run()
        #expect(plan.pages.map(\.makesVersion) == [true])
        #expect(pageChanges() == [])
        let done = try upload(pages: page).run(confirm: true)
        #expect(done.problems == [])
        #expect(done.pages.map(\.state) == ["PREPARE_FOR_SUBMISSION"])
        #expect(asc.pages["Visits"]?.versions.map(\.state) == ["REPLACED_WITH_NEW_VERSION", "APPROVED", "PREPARE_FOR_SUBMISSION"])
        let id = try #require(asc.pages["Visits"]?.versions.last?.id)
        #expect(onPage("\(id)-en-US") == ["02-main-b.png", "01-main-a.png"])
        #expect(onPage("cpv-en-US") == nil)

        // Approved, and as it should be.
        asc.pages["Visits"]!.versions[2].state = "APPROVED"
        let again = try upload(pages: page).run(confirm: true)
        #expect(!again.sent && again.pages.map(\.makesVersion) == [false])
        #expect(asc.pages["Visits"]?.versions.count == 3)
    }

    @Test func carriesOnWithAPageAfterAFailure() throws {
        try draw()
        try drawForPages()
        addPage(state: "APPROVED")
        let page = #"{ "name": "Visits", "slides": ["b", "a"], "search": "find/s" }"#
        asc.failPlacementsAfter = 1
        let failed = try upload(pages: page).run(confirm: true)
        #expect(failed.sent && failed.problems.first?.message.contains("rate limited") == true)
        #expect(failed.problems.count == 1)
        #expect(failed.slots.filter(\.changes).allSatisfy { $0.page == "Visits" })
        asc.failPlacementsAfter = .max
        #expect(try upload(pages: page).run(confirm: true).problems == [])
        // One new version, and nothing twice.
        #expect(asc.pages["Visits"]?.versions.count == 3)
        #expect(asc.changes.count { $0 == "images upload" } == 1)
        let id = try #require(asc.pages["Visits"]?.versions.last?.id)
        #expect(onPage("\(id)-en-US") == ["02-main-b.png", "01-main-a.png"])
    }

    @Test func addsNoLanguageToANewVersionOfAPage() throws {
        try draw()
        addPage(state: "APPROVED")
        asc.makesBareVersions = true
        let result = try upload(pages: #"{ "name": "Visits", "slides": ["a"] }"#).run(confirm: true)
        #expect(result.problems.first?.message.contains("without en-US, fr-FR") == true, "\(result.problems)")
        #expect(pageChanges().count == 1)
    }

    @Test(arguments: ["READY_FOR_REVIEW", "WAITING_FOR_REVIEW", "IN_REVIEW", "ACCEPTED", "SOMETHING_NEW"]) func leavesAPageInReviewAlone(state: String) throws {
        try draw()
        addPage(state: state)
        let result = try upload(pages: #"{ "name": "Visits", "slides": ["a"] }"#).run(confirm: true)
        #expect(result.problems == [])
        #expect(result.sent) // the version's own images
        #expect(result.warnings.contains { $0.contains("\"Visits\" is \(state)") })
        #expect(result.slots.allSatisfy { $0.page == nil })
        #expect(pageChanges() == [])
    }

    @Test func sendsPagesApart() throws {
        try draw()
        addPage()
        let page = #"{ "name": "Visits", "slides": ["b", "a"] }"#
        #expect(try upload(pages: page).run(only: .init(["images"]), confirm: true).pages.isEmpty)
        #expect(pageChanges() == [])
        // The version is on sale. Its slides were drawn anew since, so they are known by name.
        asc.state = "READY_FOR_DISTRIBUTION"
        try Data("another".utf8).write(to: root.appending(path: ".montra/out/en/main/02-b.png"))
        #expect(try upload(pages: page).run(confirm: true).problems.first?.message.contains("can't be changed") == true)
        let sent = asc.uploads.count, result = try upload(pages: page).run(only: .init(["pages"]), confirm: true)
        #expect(result.problems == [])
        #expect(result.slots.count == 1 && asc.uploads.count == sent)
        #expect(!result.warnings.contains { $0.contains("en-GB") })
        #expect(onPage("cpv-en-US") == ["02-main-b.png", "01-main-a.png"])
        // Nor does it need the slides to be drawn at all.
        try FileManager.default.removeItem(at: root.appending(path: ".montra/out"))
        #expect(try upload(pages: page).run(only: .init(["pages"])).problems == [])
        #expect(try upload().run(only: .init(["pages"])).problems.map(\.field) == ["pages"])
        #expect(try upload(pages: page).run(locales: ["pt-BR"], only: .init(["pages"])).slots.isEmpty)
    }

    @Test func putsAVideoOnAPage() throws {
        try draw()
        try drawFilm()
        addPage(state: "APPROVED")
        asc.processing = 2
        let page = #"{ "name": "Visits", "header": "loop" }"#
        #expect(try upload(pages: page).run(confirm: true).problems == [])
        let id = try #require(asc.pages["Visits"]?.versions.last?.id), there = try #require(asc.placed["\(id)-en-US"]?["PRODUCT_PAGE_HEADER_ASSET"])
        #expect(there.video && there.asset == asc.placed["en-US"]?["PRODUCT_PAGE_HEADER_ASSET"]?.asset)
        #expect(try !upload(pages: page).run(confirm: true).sent)
    }

    @Test func mixesSetsOnAPageAsTheVersionDoes() throws {
        try draw("outer", ["a", "b"], device: "IPHONE_DUO", order: [1, 3])
        try draw("inner", ["c", "a"], device: "IPHONE_DUO", order: [2, 4])
        try draw("main", ["b", "d"])
        addPage()
        #expect(try upload(pages: #"{ "name": "Visits", "slides": ["d", "a", "c"] }"#).run(confirm: true).problems == [])
        // Each size shows the slides it has.
        #expect(asc.shots["cpv-en-US"]?["IPHONE_DUO_PROFILE"]?.map(\.asset) == ["01-outer-a.png", "04-inner-a.png", "02-inner-c.png"])
        #expect(onPage("cpv-en-US") == ["02-main-d.png"])
    }

    @Test(arguments: [
        (#"{ "name": "Visits", "slides": ["x"] }"#, "no slide \"x\""), (#"{ "name": "Visits", "search": "nope" }"#, "no set \"nope\""),
        (#"{ "name": "Visits", "search": "find" }"#, "2 slides"), (#"{ "name": "Visits", "search": "find/x" }"#, "no slide \"x\""),
        (#"{ "name": "Visits", "header": "find/s" }"#, "doesn't take 3840x2560"), (#"{ "name": "Visits", "header": "loop/f" }"#, "is a video"),
    ]) func checksPagesWithoutTheStore(page: String, message: String) throws {
        try draw()
        try drawFilm()
        try drawForPages()
        addPage()
        let upload = try upload(pages: page), found = Upload.check(upload.project, commands: asc).problems
        #expect(found.count == 1 && found[0].message.contains(message), "\(found)")
        #expect(!asc.log.contains { $0.contains("list") })
        // A run finds the same, and sends nothing.
        let result = try upload.run(confirm: true)
        #expect(!result.sent && result.problems.contains { $0.message.contains(message) }, "\(result.problems)")
    }

    @Test func saysWhatAPageLacks() throws {
        try draw()
        try drawForPages(only: ["pt-BR"])
        func run(_ page: String) throws -> UploadResult { try upload(pages: page).run(only: .init(["pages"]), confirm: true) }
        addPage()
        #expect(try run(#"{ "name": "Visitors", "slides": ["a"] }"#).problems.map(\.message) == ["App Store Connect has no page \"Visitors\""])
        // The version hasn't got these screenshots yet.
        #expect(try run(#"{ "name": "Visits", "slides": ["a"] }"#).problems.first?.message.contains("version 1.2 has no slide a") == true)
        let warned = try run(#"{ "name": "Visits", "search": "find/s" }"#)
        #expect(warned.problems == [] && warned.warnings.contains { $0.contains("find isn't made in en") }, "\(warned.warnings)")
        asc.pages = [:]
        addPage("Other", languages: ["fr-FR"])
        #expect(try run(#"{ "name": "Other", "slides": ["a"] }"#).problems.first?.message.contains("none of the project's languages") == true)
        #expect(pageChanges() == [])
    }

    @Test func onlyPlansWithoutConfirm() throws {
        try draw()
        let result = try upload().run()
        #expect(result.problems == [])
        #expect(result.slots.map(\.locale) == ["en-US", "en-GB", "pt-BR"])
        #expect(result.slots.allSatisfy { $0.images.map(\.held) == [false, false] && $0.changes })
        #expect(!result.sent)
        #expect(asc.uploads == [])
    }

    @Test func sendsWhatDiffersAndChecksIt() throws {
        try draw()
        let first = try upload().run(confirm: true)
        #expect(first.sent)
        #expect(first.problems == [])
        #expect(first.slots.allSatisfy { !$0.changes })
        // One app locale fills two store ones, and 6.9-inch images land in the 6.7-inch slot.
        #expect(files("en-US") == ["01-main-a.png", "02-main-b.png"])
        #expect(files("en-GB") == files("en-US"))
        #expect(asc.uploads.count == 3)
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.appending(path: ".montra").path) == ["out"])

        // Nothing changed: nothing is sent.
        let again = try upload().run(confirm: true)
        #expect(!again.sent)
        #expect(asc.uploads.count == 3)

        // Another order, and an image that has to go, in one language.
        asc.held["pt-BR"]!["APP_IPHONE_67"]!.reverse()
        asc.held["pt-BR"]!["APP_IPHONE_67"]!.append(.init(id: "x", file: "old.png", checksum: "0", state: "COMPLETE"))
        let plan = try upload().run()
        let differing = plan.slots.first { $0.changes }
        let slot = try #require(differing)
        #expect(plan.slots.count(where: \.changes) == 1)
        #expect((slot.locale, slot.deletes, slot.reorders) == ("pt-BR", ["old.png"], true))
        #expect(try upload().run(confirm: true).problems == [])
        #expect(asc.uploads.count == 4)
        #expect(files("pt-BR") == ["01-main-a.png", "02-main-b.png"])
    }

    /// A set for the header or search image. Every language gets the same file when `same`.
    private func drawCreative(_ set: String = "header", _ placement: Layout.Placement = .header, _ slides: [String] = ["h"], canvas: [Int] = [3840, 1646], same: Bool = false) throws {
        try draw(set, slides, canvas: canvas)
        for locale in ["en", "pt-BR"] {
            let folder = root.appending(path: ".montra/out/\(locale)/\(set)")
            var layout = try #require(Layout.load(folder))
            layout.store = .init(provider: "app-store", placement: placement)
            try layout.save(folder)
            if same { for slide in layout.slides { try Data("\(set) \(slide.id)".utf8).write(to: folder.appending(path: slide.file)) } }
        }
        let ids = slides.map { "{ \"id\": \"\($0)\" }" }.joined(separator: ",")
        try Data("{ \"canvas\": \(canvas), \"slides\": [\(ids)], \"store\": { \"provider\": \"app-store\", \"placement\": \"\(placement.rawValue)\" } }".utf8)
            .write(to: root.appending(path: "screenshots/sets/\(set).json"))
        try edit(set, Date(timeIntervalSinceNow: -100))
    }

    @Test func placesHeaderAndSearchImages() throws {
        try draw()
        try drawCreative(same: true)
        try drawCreative("find", .search, ["s"], canvas: [3840, 2560])
        // What is in a place now: someone's own image, and a video, which can't be swapped for an image.
        asc.library = ["theirs": .init(file: "logo.png", state: "APPROVED"), "clip": .init(file: "loop.mp4", state: "APPROVED")]
        asc.placed = ["en-US": ["PRODUCT_PAGE_HEADER_ASSET": .init(id: "p-a", asset: "theirs")], "pt-BR": ["APP_STORE_SEARCH_RESULTS_ASSET": .init(id: "p-b", asset: "clip", video: true)]]

        let plan = try upload().run()
        #expect(plan.problems == [])
        #expect(plan.slots.map(\.place) == ["APP_IPHONE_67", "APP_IPHONE_67", "header", "header", "search", "search", "APP_IPHONE_67", "header", "search"])
        #expect(plan.slots.map(\.deletes) == [[], [], ["logo.png"], [], [], [], [], [], ["loop.mp4"]])
        #expect(asc.changes == [])
        #expect(Upload.summary(plan.slots[2]) == "1 to send, 0 already there, replaces logo.png")
        // Six screenshots, a header for all, and a search image for each app language.
        #expect(Upload.total(plan.slots) == "In all: 9 to send, 2 to replace (1 by taking it off first) and 0 to delete, in 9 of 9 places")
        #expect(Upload.summary(plan.slots[3]) == "0 to send, 1 sent once with en-US, 0 already there")
        #expect(Upload.summary(plan.slots[8]) == "1 to send, 0 already there, takes off loop.mp4 first, since the store doesn't swap a video for an image")

        #expect(try upload().run(confirm: true).problems == [])
        // The header is one file for three languages, the search image one for each app language.
        #expect(asc.changes.count { $0 == "images upload" } == 3)
        #expect(asc.changes.count { $0 == "placements swap" } == 1)
        #expect(asc.changes.count { $0 == "placements delete" } == 1)
        #expect(asc.changes.count { $0 == "placements create" } == 5)
        #expect(asc.library["theirs"] != nil)
        #expect(asc.library.values.contains { $0.file == AppStore.fileName("header-h", checksum: md5(Data("header h".utf8))) })
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.appending(path: ".montra").path) == ["out"])

        // Nothing changed: nothing is sent. Emptied places are filled again from the library.
        let before = asc.changes.count
        #expect(try !upload().run(confirm: true).sent)
        #expect(asc.changes.count == before)
        asc.placed["en-GB"] = [:]
        #expect(try upload().run(confirm: true).problems == [])
        #expect(asc.changes.dropFirst(before) == ["placements create", "placements create"])
    }

    @Test func waitsForAnImageThatIsBeingProcessed() throws {
        try drawCreative(same: true)
        asc.timesOut = true
        #expect(try upload().run(confirm: true).problems.first?.message.contains("timed out") == true)
        // It arrived, so a second copy isn't sent.
        #expect(try upload().run(confirm: true).problems.first?.message.contains("still processing") == true)
        #expect(asc.changes == ["images upload"])
        asc.timesOut = false
        let id = try #require(asc.library.keys.first)
        asc.library[id]!.state = "PREPARE_FOR_SUBMISSION"
        #expect(try upload().run(confirm: true).problems == [])
        #expect(asc.changes.count { $0 == "images upload" } == 1)
        // One that review rejected is sent again.
        asc.library[id]!.state = "REJECTED"
        #expect(try upload().run(confirm: true).problems == [])
        #expect(asc.changes.count { $0 == "images upload" } == 2)
    }

    @Test func asksForNoHeaderWithoutOne() throws {
        try draw()
        _ = try upload().run(confirm: true)
        #expect(!asc.log.contains { $0.contains("asset-library") })
    }

    @Test func takesOneHeaderOfTheRightSize() throws {
        func messages() throws -> [String] {
            let run = try upload().run(confirm: true).problems.map(\.message)
            let check = Upload.check(try upload().project, commands: asc).problems.map(\.message)
            #expect(Set(run) == Set(check))
            return check
        }
        try drawCreative()
        #expect(Upload.check(try upload().project, commands: asc).problems == [])
        try drawCreative(canvas: [3840, 2560])
        #expect(try messages() == ["header doesn't take 3840x2560"])
        try drawCreative("header", .header, ["a", "b"])
        #expect(try messages() == ["2 images, and the store takes 1"])
        try drawCreative()
        try drawCreative("other")
        #expect(try messages() == ["2 images, and the store takes 1"])
        #expect(asc.changes == [])
    }

    // MARK: Previews

    /// A video set, in English and Portuguese. Its file is only text here.
    private func drawPreview(_ set: String = "play", seconds: Double = 16, rate: Int = 30, canvas: [Int] = [886, 1920], device: String = "IPHONE_69", order: Int? = nil, poster: Double? = nil,
                             only: [String] = ["en", "pt-BR"], drawn: Bool = true, look: String? = nil, file: String = "") throws {
        try draw(set, [], device: device, only: only, canvas: canvas)
        let store = Layout.Destination(provider: "app-store", deviceType: device, order: order.map { [$0] }, poster: poster)
        for locale in only {
            let folder = root.appending(path: ".montra/out/\(locale)/\(set)")
            let frame = Layout.Slide(id: "a", file: "01-a-0.50s.png", layers: [], problems: [], warnings: [])
            try Layout(set: set, locale: locale, canvas: canvas, store: store, slides: [frame, frame, frame, frame], video: .init(file: "\(set).mp4", duration: seconds, rate: rate, recipe: "", drawn: look)).save(folder)
            if drawn { try Data("\(locale) \(set)\(file)".utf8).write(to: folder.appending(path: "\(set).mp4")) }
        }
        let place = String(decoding: try JSON.encoder().encode(store), as: UTF8.self)
        try Data("{ \"canvas\": \(canvas), \"rate\": \(rate), \"locales\": \(only), \"store\": \(place), \"slides\": [{ \"id\": \"a\", \"duration\": 1 }, { \"id\": \"b\", \"duration\": \(seconds - 0.5), \"fade\": 0.5 }] }".utf8)
            .write(to: root.appending(path: "screenshots/sets/\(set).json"))
        try edit(set, Date(timeIntervalSinceNow: -100))
    }
    private let large = "IPHONE_DYNAMIC_ISLAND_LARGE_PROFILE"
    private func shown(_ locale: String) -> [String] { (asc.previews[locale]?[large] ?? []).map { String(asc.videos[$0.asset]!.file.prefix { $0 != "-" }) } }
    private func count(_ change: String) -> Int { asc.changes.count { $0 == change } }

    @Test func placesPreviewsOnceTheyAreProcessed() throws {
        try draw()
        try drawPreview()
        asc.videos = ["theirs": .init(file: "old.mp4", state: "APPROVED")]
        asc.previews = ["en-US": [large: [.init(id: "p-a", asset: "theirs", video: true)], "IPAD_13_PROFILE": [.init(id: "p-b", asset: "theirs", video: true)]]]
        asc.processing = 5

        let plan = try upload().run()
        #expect(plan.problems == [] && plan.warnings == [])
        #expect(plan.slots.map(\.place) == ["APP_IPHONE_67", "APP_IPHONE_67", "APP_IPHONE_67 previews", "APP_IPHONE_67 previews", "APP_IPHONE_67", "APP_IPHONE_67 previews"])
        #expect(Upload.summary(plan.slots[2]) == "1 to send, 0 already there, takes off old.mp4")
        #expect(Upload.total(plan.slots) == "In all: 8 to send, 1 to take off the page and 0 to delete, in 6 of 6 places")
        #expect(asc.changes == [] && waits.seconds == 0)

        let result = try upload().run(confirm: true)
        #expect(result.problems == [] && result.sent && !result.changes)
        // Once for both kinds of English, with the poster at 5 seconds. The store works on them while the images are sent.
        #expect(count("videos upload") == 2 && waits.seconds > 0)
        #expect(try #require(asc.log.firstIndex { $0.contains("videos") && $0.contains("upload") }) < #require(asc.log.firstIndex { $0.contains("screenshots") && $0.contains("upload") }))
        let key = AppStore.videoKey(checksum: md5(Data("en play".utf8)), poster: 5)
        #expect(asc.videos.values.contains { $0.file == "play-\(key).mp4" && $0.code == "00:00:05:00" })
        #expect(["en-US", "en-GB", "pt-BR"].map(shown) == [["play"], ["play"], ["play"]])
        // What was there stays in the library, and on the device size montra has nothing for.
        #expect(asc.videos["theirs"] != nil && asc.previews["en-US"]?["IPAD_13_PROFILE"]?.count == 1)
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.appending(path: ".montra").path) == ["out"])

        let before = asc.changes.count
        #expect(try !upload().run(confirm: true).sent)
        #expect(asc.changes.count == before)
        // Taken off by hand: put back from the library.
        asc.previews["en-GB"] = [:]
        #expect(try Upload.summary(upload().run().slots[3]) == "0 to send, 1 to put on the page, 0 already there")
        #expect(try upload().run(confirm: true).problems == [])
        #expect(asc.changes.dropFirst(before) == ["placements create"])
        // Another poster is another video.
        try drawPreview(poster: 7.25)
        #expect(try upload().run(confirm: true).problems == [])
        #expect(count("videos upload") == 4 && asc.videos.values.contains { $0.code == "00:00:07:07" })
        #expect(shown("en-US") == ["play"])
    }

    /// The bytes of a video differ each time it is written, so they don't make it another one.
    @Test func sendsAVideoAgainOnlyWhenItWasDrawnDifferently() throws {
        let look = String(repeating: "ab", count: 32), other = String(repeating: "cd", count: 32)
        try drawPreview(only: ["en"], look: look)
        #expect(try upload().run(confirm: true).problems == [])
        #expect(count("videos upload") == 1 && asc.videos.values.contains { $0.file == "play-\(look.prefix(32))-5000.mp4" })
        try drawPreview(only: ["en"], look: look, file: " written again")
        #expect(try !upload().run(confirm: true).sent)
        #expect(count("videos upload") == 1)
        try drawPreview(only: ["en"], look: other, file: " written again")
        #expect(try upload().run(confirm: true).problems == [])
        #expect(count("videos upload") == 2)
    }

    @Test func saysThatPreviewsAreStillProcessed() throws {
        try drawPreview()
        asc.previews = ["en-US": [large: [.init(id: "p-a", asset: "theirs", video: true)]]]
        asc.videos = ["theirs": .init(file: "old.mp4")]
        asc.processing = 1000
        let result = try upload().run(confirm: true)
        #expect(result.problems.count == 1 && result.problems.first?.message.contains("still processing the previews of en-US, en-GB, pt-BR") == true)
        #expect(result.problems.first?.fix.contains("doesn't send them again") == true)
        #expect(waits.seconds == Upload.patience)
        // The page keeps what it has until then.
        #expect(shown("en-US") == ["old.mp4"])
        #expect(try Upload.summary(upload().run().slots[0]) == "0 to send, 1 still being processed by the store, 0 already there, takes off old.mp4")
        asc.processing = 0
        #expect(try upload().run(confirm: true).problems == [])
        #expect(count("videos upload") == 2)
        #expect(shown("en-US") == ["play"])
    }

    @Test func waitsForThePosterToo() throws {
        try drawPreview(only: ["pt-BR"])
        let key = AppStore.videoKey(checksum: md5(Data("pt-BR play".utf8)), poster: 5)
        asc.videos = ["v": .init(file: "play-\(key).mp4", poster: "PROCESSING")]
        #expect(try upload().run().slots[0].images[0].processing == true)
        // One montra doesn't know may be on its way as well.
        asc.videos["v"]!.poster = "COMPLETE"; asc.videos["v"]!.state = "SOMETHING_NEW"
        #expect(try upload().run().slots[0].images[0].processing == true)
        asc.videos["v"]!.state = "APPROVED"
        #expect(try upload().run().slots[0].images[0].processing == false)
    }

    @Test func saysThatTheStoreRefusedAPreview() throws {
        try drawPreview(only: ["pt-BR"])
        asc.fails = true
        let result = try upload().run(confirm: true)
        #expect(result.problems.first?.message == "the store couldn't process a preview: it is FAILED: no sound")
        #expect(result.problems.first?.file == "pt-BR/play/play.mp4" && shown("pt-BR") == [])
        // Another copy, while the library still lists the first.
        asc.fails = false
        #expect(try upload().run(confirm: true).problems == [])
        #expect(count("videos upload") == 2 && shown("pt-BR") == ["play"])
    }

    // MARK: Header and search videos

    /// A video set for the header or search place. Every language gets the same file when `same`.
    private func drawFilm(_ set: String = "loop", _ placement: Layout.Placement = .header, seconds: Double = 16, rate: Int = 30, canvas: [Int] = [3840, 1646], poster: Double? = 0, only: [String] = ["en", "pt-BR"],
                          same: Bool = false, drawn: Bool = true) throws {
        try drawPreview(set, seconds: seconds, rate: rate, canvas: canvas, only: only, drawn: drawn)
        let store = Layout.Destination(provider: "app-store", placement: placement, poster: poster)
        for locale in only {
            let folder = root.appending(path: ".montra/out/\(locale)/\(set)")
            var layout = try #require(Layout.load(folder))
            layout.store = store
            try layout.save(folder)
            if same, drawn { try Data(set.utf8).write(to: folder.appending(path: "\(set).mp4")) }
        }
        let place = String(decoding: try JSON.encoder().encode(store), as: UTF8.self)
        try Data("{ \"canvas\": \(canvas), \"rate\": \(rate), \"locales\": \(only), \"store\": \(place), \"slides\": [{ \"id\": \"a\", \"duration\": \(seconds) }] }".utf8)
            .write(to: root.appending(path: "screenshots/sets/\(set).json"))
        try edit(set, Date(timeIntervalSinceNow: -100))
    }
    /// What is in a place of a language's page: the start of the file's name.
    private func inPlace(_ locale: String, _ type: String = "PRODUCT_PAGE_HEADER_ASSET") -> String? {
        asc.placed[locale]?[type].flatMap { asc.videos[$0.asset]?.file ?? asc.library[$0.asset]?.file }.map { String($0.prefix { $0 != "-" }) }
    }

    @Test func placesHeaderAndSearchVideos() throws {
        try draw()
        try drawFilm(same: true)
        try drawFilm("find", .search, canvas: [3840, 2560], poster: 1.5)
        // An image can't be swapped for a video. A video can.
        asc.library = ["theirs": .init(file: "logo.png", state: "APPROVED")]
        asc.videos = ["clip": .init(file: "old.mp4", state: "APPROVED", category: "CREATIVE_ASSETS")]
        asc.placed = ["en-US": ["PRODUCT_PAGE_HEADER_ASSET": .init(id: "p-a", asset: "theirs")], "pt-BR": ["APP_STORE_SEARCH_RESULTS_ASSET": .init(id: "p-b", asset: "clip", video: true)]]
        asc.processing = 5

        let plan = try upload().run()
        #expect(plan.problems == [] && asc.changes == [])
        #expect(plan.slots.map(\.place) == ["APP_IPHONE_67", "APP_IPHONE_67", "header", "header", "search", "search", "APP_IPHONE_67", "header", "search"])
        #expect([2, 3, 4, 8].map { Upload.summary(plan.slots[$0]) } == [
            "1 video to send, 0 already there, poster at 0 s, takes off logo.png first, since the store doesn't swap an image for a video",
            "0 videos to send, 1 sent once with en-US, 0 already there, poster at 0 s",
            "1 video to send, 0 already there, poster at 1.5 s",
            "1 video to send, 0 already there, poster at 1.5 s, replaces old.mp4",
        ])
        #expect(Upload.total(plan.slots) == "In all: 9 to send, 2 to replace (1 by taking it off first) and 0 to delete, in 9 of 9 places")

        let result = try upload().run(confirm: true)
        #expect(result.problems == [] && result.sent && !result.changes && waits.seconds > 0)
        // The header is one file for three languages, the search video one for each app language. The store works on them while the images are sent.
        #expect(count("videos upload") == 3 && count("placements swap") == 1 && count("placements delete") == 1 && count("placements create") == 5)
        #expect(try #require(asc.log.firstIndex { $0.contains("videos") && $0.contains("upload") }) < #require(asc.log.firstIndex { $0.contains("screenshots") && $0.contains("upload") }))
        #expect(["en-US", "en-GB", "pt-BR"].allSatisfy { inPlace($0) == "loop" && inPlace($0, "APP_STORE_SEARCH_RESULTS_ASSET") == "find" })
        let key = AppStore.videoKey(checksum: md5(Data("loop".utf8)), poster: 0)
        #expect(asc.videos.values.contains { $0.file == "loop-\(key).mp4" && $0.code == "00:00:00:00" && $0.category == "CREATIVE_ASSETS" })
        #expect(asc.videos.values.contains { $0.file.hasPrefix("find-") && $0.code == "00:00:01:15" })
        #expect(asc.library["theirs"] != nil && asc.videos["clip"] != nil)

        // Nothing changed: nothing is sent.
        let before = asc.changes.count
        let again = try upload().run(confirm: true)
        #expect(!again.sent && asc.changes.count == before)
        #expect(Upload.summary(again.slots[2]) == "1 video, nothing to do")
        // Back to an image: the video goes off first, and stays in the library.
        try FileManager.default.removeItem(at: root.appending(path: "screenshots/sets/loop.json"))
        try drawCreative(same: true)
        #expect(try upload().run(confirm: true).problems == [])
        #expect(Array(asc.changes.dropFirst(before)) == ["images upload"] + Array(repeating: ["placements delete", "placements create"], count: 3).flatMap { $0 })
        #expect(inPlace("pt-BR") == "header" && asc.videos.count == 4)
    }

    @Test(arguments: [(0.0, 30, "00:00:00:00"), (1.5, 30, "00:00:01:15"), (1.5, 60, "00:00:01:30"), (0.1, 30, "00:00:00:03"), (0.033, 30, "00:00:00:01"), (4.9999, 30, "00:00:05:00"), (4.999, 30, "00:00:04:29"), (4.99, 60, "00:00:04:59"), (75.7, 30, "00:01:15:21")])
    func namesThePostersFrame(seconds: Double, rate: Int, code: String) { #expect(AppStore.timeCode(seconds, rate: rate) == code) }
    /// 60 frames a second also when sent.
    @Test func countsThePosterInTheVideosOwnFrames() throws {
        try drawFilm(rate: 60, poster: 1.5, same: true)
        #expect(try upload().run(confirm: true).problems == [])
        #expect(asc.videos.values.map(\.code) == ["00:00:01:30"])
    }

    @Test func leavesThePlaceAloneUntilItsVideoIsReady() throws {
        try drawFilm(same: true)
        asc.library = ["theirs": .init(file: "logo.png", state: "APPROVED")]
        asc.placed = ["en-US": ["PRODUCT_PAGE_HEADER_ASSET": .init(id: "p-a", asset: "theirs")]]
        asc.processing = 1000
        let result = try upload().run(confirm: true)
        #expect(result.problems.first?.message.contains("still processing the videos of en-US, en-GB, pt-BR") == true)
        #expect(inPlace("en-US") == "logo.png" && asc.changes == ["videos upload"])
        #expect(try Upload.summary(upload().run().slots[1]) == "0 videos to send, 1 still being processed by the store, 0 already there, poster at 0 s")
        asc.processing = 0
        #expect(try upload().run(confirm: true).problems == [])
        #expect(count("videos upload") == 1 && inPlace("en-US") == "loop" && inPlace("pt-BR") == "loop")
        // One that failed is sent again, and is told from the first copy, which the library still lists before it.
        asc.placed = [:]; asc.fails = true
        for id in asc.videos.keys { asc.videos[id]!.state = "FAILED" }
        #expect(try upload().run(confirm: true).problems.first?.message == "the store couldn't process a video: it is FAILED: no sound")
        #expect(count("videos upload") == 2)
    }

    /// Previews and header videos are in one library, and in different parts of it.
    @Test func placesPreviewsBesideAHeaderVideo() throws {
        try drawPreview()
        try drawFilm(same: true)
        #expect(try upload().run(confirm: true).problems == [])
        #expect(shown("en-US") == ["play"] && inPlace("en-US") == "loop")
        #expect(try !upload().run(confirm: true).sent)
        // It is one of the pictures of the page, not a preview.
        #expect(try upload().run(only: .init(["images"])).slots.map(\.place) == ["header", "header", "header"])
        #expect(try upload().run(only: .init(["previews"])).slots.allSatisfy(\.isPreviews))
    }

    @Test func holdsHeaderVideosToTheStoresLimits() throws {
        func messages() throws -> [String] {
            let run = try upload().run(confirm: true), check = Upload.check(try upload().project, commands: asc)
            #expect(Set(run.problems.map(\.message)) == Set(check.problems.map(\.message)))
            #expect(check.warnings == [])
            return check.problems.map(\.message)
        }
        for (seconds, rate) in [(5.0, 60), (30, 30)] { try drawFilm(seconds: seconds, rate: rate, drawn: true); #expect(Upload.check(try upload().project, commands: asc).problems == []) }
        try drawFilm(seconds: 4.5)
        #expect(try messages() == ["the header video lasts 4.5 seconds, and the store takes 5 to 30"])
        try drawFilm("loop", .search, seconds: 31, canvas: [3840, 2560])
        #expect(try messages() == ["the search video lasts 31.0 seconds, and the store takes 5 to 30"])
        // An image may have this size, a video not.
        try drawFilm(canvas: [5244, 2950])
        #expect(try messages() == ["header doesn't take a video of 5244x2950"])
        try drawFilm("loop", .search, canvas: [1500, 1000])
        #expect(try messages() == ["search doesn't take a video of 1500x1000"])
        #expect(Upload.check(try upload().project, commands: asc).problems.first?.fix == "Use 3840x2560, or a smaller 3:2 down to 1920x1280.")
        try drawFilm("loop", .search, canvas: [1920, 1280])
        #expect(Upload.check(try upload().project, commands: asc).problems == [])
        // One place holds an image or a video.
        try drawFilm()
        try drawCreative()
        #expect(try messages() == ["2 images and videos, and the store takes one or the other"])
        try FileManager.default.removeItem(at: root.appending(path: "screenshots/sets/header.json"))
        // Longer than the store takes, without filling the disk.
        let file = root.appending(path: ".montra/out/en/loop/loop.mp4"), handle = try FileHandle(forWritingTo: file)
        try handle.truncate(atOffset: 501 * 1_048_576)
        try handle.close()
        #expect(try messages() == ["501 MB, and the store takes 500"])
        try drawFilm(drawn: false)
        try FileManager.default.removeItem(at: root.appending(path: ".montra/out/en/loop/loop.mp4"))
        #expect(try upload().run(confirm: true).problems.first?.fix == "Run `montra video --sets loop --locales en`.")
        asc.hasProbe = false
        try drawFilm()
        #expect(try upload().run(confirm: true).problems.first?.message.contains("ffprobe") == true)
        #expect(asc.changes == [])
    }

    @Test func ordersPreviewsFromSeveralSets() throws {
        try drawPreview("second", order: 2, only: ["pt-BR"])
        try drawPreview("first", order: 1, only: ["pt-BR"])
        #expect(try upload().run(confirm: true).problems == [])
        #expect(shown("pt-BR") == ["first", "second"])
        asc.previews["pt-BR"]![large]!.reverse()
        #expect(try upload().run().slots.first?.reorders == true)
        #expect(try upload().run(confirm: true).problems == [])
        #expect(shown("pt-BR") == ["first", "second"] && count("videos upload") == 2)
        // A full place makes room first.
        try drawPreview("third", order: 3, only: ["pt-BR"])
        asc.videos["theirs"] = .init(file: "old.mp4")
        asc.previews["pt-BR"]![large]!.append(.init(id: "p-x", asset: "theirs", video: true))
        #expect(try upload().run(confirm: true).problems == [])
        #expect(shown("pt-BR") == ["first", "second", "third"])
    }

    @Test func holdsPreviewsToTheStoresLimits() throws {
        func messages() throws -> [String] {
            let run = try upload().run(confirm: true), check = Upload.check(try upload().project, commands: asc)
            #expect(Set(run.problems.map(\.message)) == Set(check.problems.map(\.message)))
            return check.problems.map(\.message)
        }
        try drawPreview(seconds: 4.5)
        #expect(try messages() == ["the preview lasts 4.5 seconds, and the store takes 5 to 30"])
        try drawPreview(seconds: 30.5)
        #expect(try messages() == ["the preview lasts 30.5 seconds, and the store takes 5 to 30"])
        try drawPreview(rate: 60)
        #expect(try messages() == ["60 frames a second, and the store takes 30 in a preview"])
        try drawPreview(canvas: [1080, 1920])
        #expect(try messages() == ["IPHONE_69 doesn't take a preview of 1080x1920"])
        try drawPreview(device: "WATCH_ULTRA")
        #expect(try messages() == ["the store has no previews for a device type WATCH_ULTRA"])
        try drawPreview(order: 1)
        for (index, name) in ["b", "c", "d"].enumerated() { try drawPreview(name, order: index + 2) }
        #expect(try messages() == ["4 previews, and the store takes 3"])
        #expect(asc.changes == [])
        for name in ["b", "c", "d"] { try FileManager.default.removeItem(at: root.appending(path: "screenshots/sets/\(name).json")) }

        // Apple's page and its specs differ, so this one goes.
        try drawPreview(seconds: 12)
        let short = Upload.check(try upload().project, commands: asc)
        #expect(short.problems == [] && short.warnings.count == 1 && short.warnings.first?.contains("at least 15") == true)
        #expect(try upload().run().warnings == short.warnings)
        for seconds in [15.0, 30] { try drawPreview(seconds: seconds); #expect(Upload.check(try upload().project, commands: asc).warnings == []) }
        try drawPreview(canvas: [1600, 1200], device: "IPAD_PRO_3GEN_129")
        #expect(try upload().run().problems == [])
        try drawPreview(canvas: [1920, 886], device: "IPHONE_DUO")
        #expect(try upload().run().problems == [])
    }

    @Test func sendsPreviewsApart() throws {
        try draw()
        #expect(try upload().run(only: .init(["previews"])).problems.first?.message.contains("no video says") == true)
        #expect(!asc.log.contains { $0.contains("asset-library") })
        try drawPreview(drawn: false)
        // Images don't wait for a video that isn't drawn.
        #expect(try upload().run(only: .init(["images"]), confirm: true).problems == [])
        #expect(asc.uploads.count == 3 && !asc.log.contains { $0.contains("asset-library") })
        #expect(try upload().run(confirm: true).problems.first?.fix == "Run `montra video --sets play --locales en`.")
        try drawPreview()
        asc.held["pt-BR"] = [:]
        asc.hasProbe = false
        #expect(try upload().run(only: .init(["previews"]), confirm: true).problems.first?.message.contains("ffprobe") == true)
        #expect(asc.changes == [])
        asc.hasProbe = true
        let result = try upload().run(only: .init(["previews"]), confirm: true)
        #expect(result.problems == [] && result.slots.allSatisfy(\.isPreviews))
        #expect(asc.uploads.count == 3 && shown("pt-BR") == ["play"])
        // On sale, the store takes neither.
        asc.state = "READY_FOR_DISTRIBUTION"
        #expect(try upload().run(only: .init(["previews", "promotionalText"])).problems.contains { $0.message.contains("can't be changed") })
    }

    @Test func mixesSetsThatShareASlot() throws {
        try draw("outer", ["a", "b"], device: "IPHONE_DUO", order: [1, 3])
        try draw("inner", ["c"], device: "IPHONE_DUO", order: [2])
        #expect(try upload().run(confirm: true).problems == [])
        #expect(files("en-US", "APP_IPHONE_DUO") == ["01-outer-a.png", "02-inner-c.png", "03-outer-b.png"])
    }

    @Test func skipsWhatASetIsNotMadeFor() throws {
        try draw()
        try draw("ads", ["x"], device: "IPHONE_DUO", only: ["en"])
        // Not for a store, and never drawn.
        try Data("{ \"canvas\": [1, 1] }".utf8).write(to: root.appending(path: "screenshots/sets/social.json"))
        try edit("social", Date(timeIntervalSinceNow: -100))
        let result = try upload().run()
        #expect(result.problems == [])
        #expect(result.slots.map { "\($0.locale) \($0.place)" }
            == ["en-US APP_IPHONE_67", "en-GB APP_IPHONE_67", "en-US APP_IPHONE_DUO", "en-GB APP_IPHONE_DUO", "pt-BR APP_IPHONE_67"])
    }

    @Test func onlyTheLocalesAskedFor() throws {
        try draw()
        let result = try upload().run(locales: ["pt-BR"], confirm: true)
        #expect(result.slots.map(\.locale) == ["pt-BR"])
        #expect(result.warnings == ["not touched: en-GB, en-US"])
        #expect(files("en-US") == nil)
        #expect(throws: MontraError.self) { try upload().run(locales: ["fr"]) }
    }

    /// Each of these is found before anything is sent.
    @Test(arguments: ["not drawn", "edited since", "failed a check", "wrong size", "unknown device", "too many", "no order", "same position", "same image",
                      "language missing", "filled twice", "in review", "still processing"])
    func refuses(_ what: String) throws {
        var store = "[\"en-US\"]"
        if what != "not drawn" { try draw() }
        let expected: String
        switch what {
        case "not drawn":
            try draw(); try FileManager.default.removeItem(at: root.appending(path: ".montra/out/en/main")); expected = "aren't drawn"
        case "edited since": try edit("main", Date(timeIntervalSinceNow: 100)); expected = "changed after"
        case "failed a check": try draw(problems: [Stop.error]); expected = "failed a check"
        case "wrong size": try draw(canvas: [5, 8]); expected = "doesn't take 5x8"
        case "unknown device": try draw(device: "IPHONE_99"); expected = "no device type"
        case "too many": try draw("main", (1...11).map { "s\($0)" }); expected = "11 images"
        case "no order": try draw("other", ["c"], device: "IPHONE_67"); expected = "shares APP_IPHONE_67 with"
        case "same position": try draw(order: [1, 1]); expected = "same position"
        case "same image":
            try Data("en main a".utf8).write(to: root.appending(path: ".montra/out/en/main/02-b.png")); expected = "same image"
        case "language missing": store = "[\"en\"]"; expected = "the store has no language en"
        case "filled twice": store = "[\"en-US\", \"pt-BR\"]"; expected = "filled by both"
        case "in review": asc.state = "IN_REVIEW"; expected = "is IN_REVIEW"
        default: asc.held["en-US"]!["APP_IPHONE_67"] = [.init(id: "x", file: "x.png", checksum: "", state: "UPLOAD_COMPLETE")]; expected = "is UPLOAD_COMPLETE"
        }
        let result = try upload(store: store).run(confirm: true)
        #expect(result.problems.contains { $0.message.contains(expected) }, "\(result.problems)")
        #expect(!result.sent)
        #expect(asc.uploads == [])
    }

    @Test func checksTheLimitsWithoutSlides() throws {
        let upload = try upload(), sets = root.appending(path: "screenshots/sets")
        try FileManager.default.createDirectory(at: sets, withIntermediateDirectories: true)
        func set(_ name: String, _ order: [Int]?, _ count: Int, canvas: [Int] = [4, 8]) throws {
            let ids = (0..<count).map { "{ \"id\": \"s\($0)\" }" }.joined(separator: ",")
            let store = "\"deviceType\": \"IPHONE_DUO\", \"provider\": \"app-store\"" + (order.map { ", \"order\": \($0)" } ?? "")
            try Data("{ \"canvas\": \(canvas), \"store\": { \(store) }, \"slides\": [\(ids)] }".utf8).write(to: sets.appending(path: name + ".json"))
        }
        func messages() -> [String] { Upload.check(upload.project, commands: asc).problems.map(\.message) }
        try set("outer", [1, 3], 2)
        try set("inner", [2], 1)
        #expect(messages() == [])
        try set("inner", [3], 1)
        #expect(messages() == ["two slides have the same position"]) // once, not per language
        try set("inner", nil, 9, canvas: [5, 8])
        #expect(messages().count == 3) // size, no order, eleven images
        #expect(!asc.log.contains { $0.contains("list") })
    }

    @Test func saysWhatIsMissing() throws {
        try draw()
        func status(_ body: () throws -> UploadResult) -> MontraCore.ExitStatus? { #expect(throws: MontraError.self) { _ = try body() }?.status }
        #expect(status { try upload(app: "").run() } == .badConfig)
        #expect(status { try upload(version: "9.9").run() } == .missing)
        asc.installed = false
        #expect(status { try upload().run() } == .missing)
    }

    @Test func carriesOnAfterAFailure() throws {
        try draw()
        asc.failUploadsAfter = 1
        let result = try upload().run(confirm: true)
        #expect(result.sent)
        #expect(result.problems.first?.message.contains("rate limited") == true)
        #expect(result.slots.count(where: \.changes) == 2)
        asc.failUploadsAfter = .max
        let before = asc.uploads.count
        #expect(try upload().run(confirm: true).problems == [])
        #expect(asc.uploads.count == before + 2)
    }

    @Test func saysWhatThePlanComesToAndWhatWasSentAgain() throws {
        try draw()
        asc.held["pt-BR"]!["APP_IPHONE_67"] = [.init(id: "x", file: "old.png", checksum: "0", state: "COMPLETE")]
        #expect(Upload.total(try upload().run().slots) == "In all: 6 to send and 1 to delete, in 3 of 3 places")
        asc.retryLog = "Uploading\nretrying POST after 500"
        let result = try upload().run(confirm: true)
        #expect(result.problems == [])
        #expect(result.warnings.count == 3)
        #expect(result.warnings.first?.contains("asc sent 1 requests again (retrying POST after 500)") == true)
        #expect(Upload.total(result.slots) == nil)
    }

    @Test func believesTheListNotTheUpload() throws {
        try draw()
        asc.forgets = true
        #expect(try upload().run(confirm: true).problems.first?.message.contains("still differs") == true)
    }

    // MARK: Text

    private func write(_ files: [String: [String: String]]) throws {
        let folder = root.appending(path: "store/app-store")
        try? FileManager.default.removeItem(at: folder)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for (name, texts) in files { try JSON.encoder().encode(texts).write(to: folder.appending(path: "\(name).json")) }
    }

    /// Texts in the store for all three languages, and others in the repo.
    private func writeTexts() throws {
        for language in ["en-US", "en-GB", "pt-BR"] {
            asc.appTexts[language] = ["name": "Old", "privacyPolicyText": "theirs"]
            asc.versionTexts[language] = ["description": "One\nTwo", "whatsNew": "Old news", "marketingUrl": "https://example.com"]
        }
        try write(["default": ["supportUrl": "https://example.com/help", "copyright": "2026 Example"],
                   "en": ["$schema": "x", "name": "Sprout", "description": "One\r\nThree\n", "whatsNew": "Colors"], "en-GB": ["whatsNew": "Colours"],
                   "pt-BR": ["name": "Broto", "description": "Um", "whatsNew": "Cores"]])
    }

    @Test func plansTexts() throws {
        try writeTexts()
        let result = try upload().run(only: .init(["text"]))
        #expect(result.problems == [])
        #expect(!result.sent && result.slots.isEmpty && result.changes)
        #expect(asc.textChanges == [])
        #expect(result.texts.first.map { [$0.locale, $0.field, $0.held, $0.text] } == [nil, "copyright", "2025 Example", "2026 Example"])
        #expect(result.texts.filter { $0.field == "whatsNew" }.map(\.text) == ["Colors", "Colours", "Cores"])
        let description = try #require(result.texts.first { $0.field == "description" })
        #expect(Upload.lines(description) == ["en-US description: changes", "  - Two", "  + Three"])
        let help = try #require(result.texts.first { $0.field == "supportUrl" })
        #expect(help.held == nil && Upload.lines(help) == ["en-US supportUrl: new", "  + https://example.com/help"])
        // Text alone doesn't ask about images.
        #expect(!asc.log.contains { $0.contains("screenshots") })
    }

    @Test func sendsTextsAndReadsThemBack() throws {
        try writeTexts()
        // A language the store has and the repo doesn't.
        asc.appTexts["fr-FR"] = ["name": "Pousse"]
        asc.versionTexts["fr-FR"] = ["description": "Un"]
        let result = try upload().run(only: .init(["text"]), confirm: true)
        #expect(result.problems == [])
        #expect(result.sent && result.texts.isEmpty && result.textsHeld == 13)
        #expect(result.warnings == ["not touched: fr-FR"])
        #expect(asc.copyright == "2026 Example")
        #expect(asc.versionTexts["en-GB"] == ["description": "One\nThree", "whatsNew": "Colours", "supportUrl": "https://example.com/help", "marketingUrl": "https://example.com"])
        #expect(asc.appTexts["en-US"] == ["name": "Sprout", "privacyPolicyText": "theirs"])
        #expect(asc.versionTexts["fr-FR"] == ["description": "Un"])
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.appending(path: ".montra").path) == [])

        let before = asc.textChanges
        #expect(before == ["versions update", "metadata push"])
        #expect(try !upload().run(only: .init(["text"]), confirm: true).sent)
        #expect(asc.textChanges == before)
    }

    @Test func sendsOnlySomeFields() throws {
        try writeTexts()
        // A mistake in another field doesn't hold up a hotfix.
        try write(["en": ["whatsNew": "Fixes", "name": String(repeating: "n", count: 31)], "pt-BR": ["whatsNew": "Correções", "name": "Broto"]])
        #expect(try upload().run(only: .init(["whatsNew"]), confirm: true).problems == [])
        #expect(asc.versionTexts.mapValues { $0["whatsNew"] } == ["en-US": "Fixes", "en-GB": "Fixes", "pt-BR": "Correções"])
        #expect(asc.appTexts["en-US"]?["name"] == "Old")
        #expect(asc.versionTexts["en-US"]?["description"] == "One\nTwo")

        #expect(try upload().run(locales: ["pt-BR"], only: .init(["name"]), confirm: true).problems == [])
        #expect(asc.appTexts.mapValues { $0["name"] } == ["en-US": "Old", "en-GB": "Old", "pt-BR": "Broto"])
        #expect(throws: MontraError.self) { try Upload.Selection(["whatsnew"]) }
        #expect(throws: MontraError.self) { try Upload.Selection([]) }
    }

    @Test func sendsImagesAndTextsTogetherOrApart() throws {
        try draw()
        try writeTexts()
        // Images alone: a broken text doesn't matter.
        try Data("{".utf8).write(to: root.appending(path: "store/app-store/en-GB.json"))
        #expect(try upload().run(only: .init(["images"]), confirm: true).problems == [])
        #expect(asc.uploads.count == 3 && asc.textChanges == [])
        #expect(try upload().run(confirm: true).problems.first?.file == "store/app-store/en-GB.json")
        #expect(asc.textChanges == [])

        try writeTexts()
        asc.held["pt-BR"] = [:]
        let result = try upload().run(confirm: true)
        #expect(result.problems == [] && result.sent)
        #expect(asc.uploads.count == 4 && asc.textChanges == ["versions update", "metadata push"])
        #expect(!result.changes)
    }

    @Test func needsNoSlidesForItsTexts() throws {
        try writeTexts()
        #expect(try upload().run(confirm: true).problems == [])
        try FileManager.default.removeItem(at: root.appending(path: "store"))
        #expect(try upload().run().problems.first?.message.contains("no set says") == true)
        #expect(try upload().run(only: .init(["text"])).problems.map(\.status) == [.missing])
        #expect(try upload().run(only: .init(["whatsNew"])).problems.first?.field == "whatsNew")
    }

    @Test func carriesOnAfterATextFails() throws {
        try draw()
        try writeTexts()
        asc.pushFails = true
        let failed = try upload().run(confirm: true)
        #expect(failed.sent && failed.problems.first?.message.contains("rate limited") == true)
        #expect(!failed.texts.contains { $0.field == "copyright" } && failed.texts.contains { $0.field == "name" })
        #expect(asc.uploads == []) // What is wrong with one is usually wrong with all.
        asc.pushFails = false
        #expect(try upload().run(confirm: true).problems == [])

        try writeTexts()
        asc.ignores = "whatsNew"
        let kept = try upload().run(only: .init(["text"]), confirm: true)
        #expect(kept.problems.map(\.message) == ["en-US whatsNew still differs after the upload"])
        #expect(kept.problems.first?.fix.contains("first version") == true)
    }

    @Test func changesOnlyThePromotionalTextOfALiveVersion() throws {
        try writeTexts()
        try write(["default": ["promotionalText": "Now with ferns"], "en": ["name": "Sprout"], "pt-BR": ["name": "Broto"]])
        for state in ["WAITING_FOR_REVIEW", "IN_REVIEW"] {
            asc.state = state
            #expect(try upload().run(only: .init(["promotionalText"]), confirm: true).problems.first?.message.contains("is \(state)") == true)
        }
        asc.state = "READY_FOR_DISTRIBUTION"
        for only in [["text"], ["name"], ["promotionalText", "name"], ["images", "promotionalText"]] {
            #expect(try upload().run(only: .init(only), confirm: true).problems.contains { $0.fix.contains("--only promotionalText") }, "\(only)")
        }
        #expect(asc.textChanges == [])
        #expect(try upload().run(only: .init(["promotionalText"])).warnings.first?.contains("right away") == true)
        #expect(try upload().run(only: .init(["promotionalText"]), confirm: true).problems == [])
        #expect(asc.versionTexts["en-GB"]?["promotionalText"] == "Now with ferns")
        #expect(asc.appTexts["en-US"]?["name"] == "Old")
    }

    // MARK: Languages

    /// Nothing was written to the store.
    private var isUntouched: Bool { asc.textChanges == [] && asc.uploads == [] && asc.changes == [] && !asc.log.contains { $0.contains("create") } }
    private func remove(_ language: String, app: Bool = true, version: Bool = true) {
        if app { asc.appTexts[language] = nil }
        if version { (asc.versionTexts[language], asc.held[language]) = (nil, nil) }
    }
    private func added(_ result: UploadResult) -> [String] { result.languages.map { "\($0.locale)\($0.app ? " app" : "")\($0.version ? " version" : "")" } }

    @Test func addsALanguageWithItsTextsAndImages() throws {
        try draw()
        try drawCreative()
        try writeTexts()
        asc.held["fr-FR"] = [:]
        asc.appTexts["fr-FR"] = ["name": "Pousse"]
        remove("pt-BR")
        let plan = try upload().run()
        #expect(plan.problems == [] && plan.changes)
        #expect(added(plan) == ["pt-BR app version"])
        #expect(plan.languages.first?.lacks == ["keywords"] && plan.warnings.contains { $0.contains("pt-BR") && $0.contains("without keywords") })
        #expect(plan.texts.filter { $0.locale == "pt-BR" }.map(\.field) == ["name", "description", "whatsNew", "supportUrl"])
        #expect(plan.slots.filter { $0.locale == "pt-BR" }.map(Upload.summary) == ["2 to send, 0 already there", "1 to send, 0 already there"])
        #expect(isUntouched)

        let done = try upload().run(confirm: true)
        #expect(done.problems == [] && done.sent && !done.changes && done.languages.isEmpty)
        #expect(done.warnings.contains { $0.contains("without keywords") })
        #expect(asc.appTexts["pt-BR"] == ["name": "Broto"])
        #expect(asc.versionTexts["pt-BR"] == ["description": "Um", "whatsNew": "Cores", "supportUrl": "https://example.com/help"])
        #expect(files("pt-BR") == ["01-main-a.png", "02-main-b.png"] && asc.placed["pt-BR"]?.count == 1)
        // What was there is as it was.
        #expect(asc.appTexts["fr-FR"] == ["name": "Pousse"] && asc.held["fr-FR"]?.isEmpty == true)
        #expect(try !upload().run(confirm: true).sent)
    }

    /// The app's name and the version's texts have separate languages there.
    @Test func addsALanguageOnlyWhereItIsMissing() throws {
        try writeTexts()
        remove("pt-BR", app: false)
        #expect(added(try upload().run(only: .init(["text"]))) == ["pt-BR version"])
        #expect(try upload().run(only: .init(["text"]), confirm: true).problems == [])
        #expect(asc.versionTexts["pt-BR"]?["description"] == "Um" && asc.appTexts["pt-BR"]?["privacyPolicyText"] == "theirs")

        try writeTexts()
        remove("pt-BR", version: false)
        #expect(added(try upload().run(only: .init(["text"]))) == ["pt-BR app"])
        #expect(try upload().run(only: .init(["text"]), confirm: true).problems == [])
        #expect(asc.appTexts["pt-BR"] == ["name": "Broto"] && asc.versionTexts["pt-BR"]?["marketingUrl"] == "https://example.com")

        // One that the version has without any text isn't new.
        asc.versionTexts["pt-BR"] = nil
        #expect(added(try upload().run(only: .init(["text"]))) == [])
    }

    @Test func addsOnlyWhatIsAskedFor() throws {
        try draw()
        try writeTexts()
        for language in ["en-GB", "pt-BR"] { remove(language) }
        #expect(added(try upload().run(locales: ["pt-BR"])) == ["pt-BR app version"])
        #expect(try upload().run(locales: ["pt-BR"], confirm: true).problems == [])
        #expect(asc.appTexts["en-GB"] == nil && asc.held["en-GB"] == nil)

        // Nothing of the version is asked for, so its missing language doesn't matter.
        remove("pt-BR", app: false)
        #expect(added(try upload().run(locales: ["pt-BR"], only: .init(["name"]))) == [])
        #expect(added(try upload().run(only: .init(["name"]))) == ["en-GB app version"])
        // Images alone add a language that the app has a name in.
        #expect(added(try upload().run(locales: ["pt-BR"], only: .init(["images"]))) == ["pt-BR version"])
        #expect(try upload().run(locales: ["pt-BR"], only: .init(["images"]), confirm: true).problems == [])
        #expect(files("pt-BR")?.count == 2 && asc.versionTexts["pt-BR"] == nil)
        // Pages are apart, and get no languages.
        addPage(languages: ["en-US"])
        try drawCreative()
        let pages = try upload(pages: #"{ "name": "Visits", "header": "header" }"#).run(only: .init(["pages"]))
        #expect(pages.problems == [] && added(pages) == [])
    }

    @Test func needsANameForANewLanguage() throws {
        try draw()
        try writeTexts()
        remove("pt-BR")
        for only in [["images"], ["whatsNew"], ["images", "whatsNew"]] {
            let result = try upload().run(only: .init(only), confirm: true)
            #expect(result.problems.map(\.message) == ["pt-BR is new to the app, and the store needs a name for it"], "\(only)")
            #expect(result.problems.first?.fix.contains("--only name,\(only.joined(separator: ","))") == true)
        }
        try write(["en": ["description": "One"], "pt-BR": ["description": "Um"]])
        let result = try upload().run(confirm: true)
        #expect(result.problems.map(\.field) == ["name"] && result.problems.first?.file == "store/app-store/pt-BR.json")
        #expect(isUntouched)
    }

    @Test func refusesACodeTheStoreDoesNotHave() throws {
        try writeTexts()
        let result = try upload(store: "[\"en\", \"en-GB\"]").run(only: .init(["text"]), confirm: true)
        #expect(result.problems.map(\.message) == ["the store has no language en"])
        #expect(result.problems.first?.fix.contains("en-AU, en-GB, en-US") == true)
        #expect(added(result) == [] && isUntouched)
    }

    @Test func addsNoLanguageToAVersionThatCannotChange() throws {
        try writeTexts()
        try write(["default": ["promotionalText": "Now with ferns"], "en": ["name": "Sprout"], "pt-BR": ["name": "Broto"]])
        remove("pt-BR", app: false)
        asc.state = "READY_FOR_DISTRIBUTION"
        #expect(try upload().run(only: .init(["promotionalText"]), confirm: true).problems.map(\.message) == ["version 1.2 is on sale, so it takes no new language: pt-BR"])
        #expect(try upload().run(locales: ["en"], only: .init(["promotionalText"])).problems == [])
        asc.state = "IN_REVIEW"
        #expect(try upload().run(only: .init(["text"]), confirm: true).problems.first?.message.contains("is IN_REVIEW") == true)
        #expect(isUntouched)
    }

    @Test func carriesOnWithALanguageThatWasHalfAdded() throws {
        try draw()
        try writeTexts()
        remove("pt-BR")
        asc.addFails = true
        asc.hidesNew = true
        let failed = try upload().run(confirm: true)
        #expect(failed.problems.first?.message.contains("rate limited") == true)
        #expect(failed.warnings.count { $0.contains("without keywords") } == 1)
        #expect(added(failed) == ["pt-BR version"] && asc.uploads == []) // The app has it now.
        asc.addFails = false
        let hidden = try upload().run(confirm: true)
        #expect(hidden.problems.first?.message == "pt-BR was added, and doesn't show in the store yet")
        #expect(asc.uploads == [])
        asc.hidesNew = false
        #expect(try upload().run(confirm: true).problems == [])
        #expect(files("pt-BR")?.count == 2 && asc.versionTexts["pt-BR"]?["description"] == "Um")
        #expect(!asc.log.contains { $0.contains("--allow-deletes") || $0.contains("delete") })
    }

    @Test func waitsForTheImagesOfANewLanguage() throws {
        try draw()
        try drawFilm()
        try writeTexts()
        remove("pt-BR")
        asc.unlisted = "pt-BR"
        #expect(try upload().run(confirm: true).problems.first?.message == "pt-BR was added, and doesn't show in the store yet")
        // It isn't new any more, and still has no place for images.
        let again = try upload().run(confirm: true)
        #expect(again.problems.map(\.message) == ["version 1.2 has pt-BR, but the store doesn't list its images yet"] && !again.sent)
        asc.unlisted = nil
        #expect(try upload().run(confirm: true).problems == [])
    }

    @Test func saysThatTheAppLacksAName() throws {
        try writeTexts()
        try write(["en": ["whatsNew": "Colors"], "pt-BR": ["whatsNew": "Cores"]])
        remove("pt-BR", version: false)
        let result = try upload().run(only: .init(["text"]), confirm: true)
        #expect(result.problems == [] && result.warnings.contains { $0.contains("no name in pt-BR") })
    }

    /// Found by `check`, which asks the store nothing, and before anything is sent.
    @Test(arguments: [
        (["en": ["name": "a"], "pt-BR": [:]], "store/app-store/pt-BR.json", "name", "no text for pt-BR"),
        (["en-US": ["name": "a"], "pt-BR": ["name": "b"]], "store/app-store/en.json", "name", "no text for en-GB"),
        (["default": ["keywords": String(repeating: "é", count: 101)]], "store/app-store/default.json", "keywords", "101 characters, and the store takes 100"),
        (["default": ["release_notes": "a"]], "store/app-store/default.json", "release_notes", "unknown field"),
        (["default": ["whatsNew": " \n"]], "store/app-store/default.json", "whatsNew", "empty"),
        (["default": ["supportUrl": "example.com"]], "store/app-store/default.json", "supportUrl", "not a web address"),
        (["default": ["name": "a"], "fr-FR": ["name": "b"]], "store/app-store/fr-FR.json", nil, "no app locale or store language is called fr-FR"),
        (["en": ["copyright": "a"]], "store/app-store/en.json", "copyright", "the copyright has no language"),
    ] as [([String: [String: String]], String, String?, String)])
    func checksTexts(_ files: [String: [String: String]], _ file: String, _ field: String?, _ message: String) throws {
        for language in ["en-US", "en-GB", "pt-BR"] { (asc.appTexts[language], asc.versionTexts[language]) = (["name": "Old"], ["description": "Old"]) }
        try write(files)
        let problem = try #require(Upload.check(try upload().project, commands: asc).problems.first)
        #expect(asc.log.isEmpty)
        #expect((problem.file, problem.field) == (file, field))
        #expect(problem.message.contains(message), "\(problem)")
        #expect(try upload().run(only: .init(["text"]), confirm: true).problems.contains(problem))
        #expect(asc.textChanges == [])
    }

    @Test func countsCharactersAsTheStoreDoes() throws {
        try write(["default": ["keywords": String(repeating: "字", count: 100)]])
        #expect(Upload.check(try upload().project, commands: asc).problems == [])
        // The names of two locales' files can't mean two things.
        try write(["pt-BR": ["name": "a"], "en": ["name": "b"]])
        #expect(Upload.check(try upload(store: "[\"en-US\", \"pt-BR\"]").project, commands: asc).problems.map(\.message) == ["pt-BR is filled by both en and pt-BR"])
    }

    @Test func takesInFastlanesTexts() throws {
        let source = root.appending(path: "fastlane/metadata")
        func file(_ path: String, _ text: String) throws {
            let file = source.appending(path: path)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: file)
        }
        let given = ["en-US": ["name": "Sprout", "release_notes": "Colors\n- one"], "en-GB": ["name": "Sprout", "release_notes": "Colours"],
                     "pt-BR": ["name": "Broto", "release_notes": "Cores"], "it": ["name": "Germoglio", "release_notes": "Colori"]]
        for (language, texts) in given {
            for (name, text) in texts { try file("\(language)/\(name).txt", text + "\n") }
            try file("\(language)/support_url.txt", "https://example.com/help\n")
        }
        try file("en-US/subtitle.txt", "")
        try file("copyright.txt", "2026 Example\n")
        try file("primary_category.txt", "UTILITIES")
        try file("review_information/notes.txt", "secret")
        let project = try upload().project
        let result = try TextImport(from: source, into: project, schema: "s")
        #expect(result.files == ["default", "en", "en-GB", "it", "pt-BR"].map(StoreText.path))
        #expect(result.warnings == ["empty, so not taken: en-US/subtitle.txt", "no locale in screenshots/montra.json fills it", "not taken: primary_category.txt", "not taken: review_information"])

        let texts = StoreText(project)
        #expect(texts.files["default"] == [.supportUrl: "https://example.com/help", .copyright: "2026 Example"])
        #expect(texts.files["en-GB"] == [.whatsNew: "Colours"])
        for locale in project.config.locales {
            for language in StoreText.languages(locale) {
                #expect(texts.text(.name, language, locale) == given[language]?["name"])
                #expect(texts.text(.whatsNew, language, locale) == given[language]?["release_notes"])
            }
        }
        // It never writes over texts.
        #expect(throws: MontraError.self) { try TextImport(from: source, into: project, schema: "s") }
        try FileManager.default.removeItem(at: root.appending(path: "store"))
        #expect(throws: MontraError.self) { try TextImport(from: root.appending(path: "nowhere"), into: project, schema: "s") }
    }

    // MARK: Keywords

    /// What is found in one language's keywords, as `check` gives it.
    private func keywords(_ keywords: String, name: String = "Sprout", subtitle: String = "Plant care", language: String = "en-US", avoid: [String]? = nil) throws -> (problems: [MontraError], warnings: [String]) {
        try write(["en": ["name": name, "subtitle": subtitle, "keywords": keywords], "pt-BR": ["name": "x", "subtitle": "y", "keywords": "z"]])
        var project = try upload(store: "[\"\(language)\"]").project
        project.config.avoidKeywords = avoid
        return Upload.check(project, commands: asc)
    }

    @Test func findsWhatWastesRoomInKeywords() throws {
        let found = try keywords("plant,fern,Fern, cactus,diary,otherapp,", subtitle: "Easy plant care diary", avoid: ["OtherApp", "free"])
        #expect(found.problems.map(\.message) == ["\"fern\" is there twice", "a space beside a comma, at \"cactus\"", "nothing between two commas, or after the last", "\"otherapp\" has a word from avoidKeywords"])
        #expect(found.problems.allSatisfy { $0.status == .checkFailed && $0.file == "store/app-store/en.json" && $0.field == "keywords" })
        #expect(found.warnings.count == 1 && found.warnings[0].contains("\"plant\", \"diary\"") && found.warnings[0].contains("en-US"))
        #expect(asc.log.isEmpty)
        #expect(try keywords("cactus") == ([], []))
        // Without a list nothing is unwanted.
        #expect(try keywords("otherapp").problems == [])
    }

    @Test(arguments: [
        ("a,b", ""), ("a b,c", ""), ("a ,b", "a"), ("a, b , c", "a"), ("a,\nb", "b"),
    ]) func findsSpacesBesideCommas(keywords text: String, term: String) throws {
        let messages = try keywords(text).problems.map(\.message)
        #expect(term.isEmpty ? messages == [] : messages.count == 1 && messages[0].hasPrefix("a space beside a comma, at \"\(text.contains(", b ,") ? "b\", \"c" : term)\""), "\(messages)")
    }

    @Test(arguments: ["a,,b", ",a", "a,", "a, ,b", ","]) func findsEmptyTerms(text: String) throws {
        #expect(try keywords(text).problems.map(\.message) == ["nothing between two commas, or after the last"])
    }

    /// Whole words where a language has spaces, and all of the term where it has none.
    @Test(arguments: [
        ("en-US", "plants", "Plant Care", false), ("en-US", "PLANT", "Plant Care", true), ("en-US", "plant care", "Plant Care", true), ("en-US", "care plant", "Plant Care", false),
        ("en-US", "art", "Smart Garden", false), ("en-US", "to-do", "My To Do List", true), ("en-US", "+", "Notes +", false),
        ("fr-FR", "été", "Jardin d'été", true), ("tr", "ışık", "IŞIK", true), ("ko", "식물", "식물 관리", true), ("ko", "식물", "식물관리", false),
        ("ja", "推理", "推理パズル", true), ("ja", "推理ゲーム", "推理パズル", false), ("ja", "app", "HAPPY推理", false), ("ja", "app", "App推理", true),
        ("zh-Hans", "解谜", "侦探解谜", true), ("zh-Hant", "解謎遊戲", "偵探解謎", false), ("th", "ต้นไม้", "ดูแลต้นไม้", true),
    ]) func findsWhatTheNameHasAlready(language: String, term: String, name: String, repeats: Bool) throws {
        #expect(try keywords(term, name: name, subtitle: "–", language: language).warnings.count == (repeats ? 1 : 0))
        #expect(try keywords(term, name: "–", subtitle: name, language: language).warnings.count == (repeats ? 1 : 0))
        #expect(try keywords(term, language: language).problems == [])
    }

    @Test func findsWordsToAvoidInsideATerm() throws {
        func found(_ text: String, _ avoid: String, _ language: String = "en-US") throws -> Bool { try !keywords(text, language: language, avoid: [avoid]).problems.isEmpty }
        #expect(try found("apps like otherapp", "OtherApp") && found("free plants guide", "free plants"))
        #expect(try !found("otherapps", "otherapp") && !found("free,plants", "free plants"))
        #expect(try found("無料ゲーム", "無料", "ja") && !found("有料", "無料", "ja"))
        // An I in Turkish is another letter, but not in a name from elsewhere.
        #expect(try found("instagram", "Instagram", "tr") && found("ışık", "IŞIK", "tr"))
        #expect(try keywords("Instagram,instagram", language: "tr").problems.map(\.message) == ["\"Instagram\" is there twice"])
    }

    /// Each language gets its own name and keywords, and a file that several share is named once.
    @Test func checksKeywordsAsEachLanguageGetsThem() throws {
        try write(["default": ["keywords": "fern,fern"], "en": ["name": "Fern", "subtitle": "a"], "en-GB": ["name": "Sprout"], "pt-BR": ["name": "Samambaia", "subtitle": "b", "keywords": "fern"]])
        let project = try upload().project, found = Upload.check(project, commands: asc)
        #expect(found.problems.map(\.file) == ["store/app-store/default.json"])
        #expect(found.warnings.count == 1 && found.warnings[0].contains("en-US") && !found.warnings[0].contains("en-GB") && !found.warnings[0].contains("pt-BR"))
        // An upload that doesn't send them isn't held up.
        for language in ["en-US", "en-GB", "pt-BR"] { (asc.appTexts[language], asc.versionTexts[language]) = (["name": "Old"], ["description": "Old"]) }
        #expect(try upload().run(only: .init(["name"])).problems == [])
        #expect(try upload().run(only: .init(["keywords"])).problems.map(\.message) == ["\"fern\" is there twice"])
        #expect(try upload().run(locales: ["pt-BR"], only: .init(["keywords"])).problems == [])
    }

    @Test func knowsWhetherThereAreTexts() throws {
        let project = try upload().project
        #expect(!Upload.hasTexts(project))
        try write([:]) // An empty folder says that they are kept elsewhere.
        #expect(!Upload.hasTexts(project))
        try write(["en": ["name": "Sprout"]])
        #expect(Upload.hasTexts(project))
        // One that can't be read is there too, for `check` to name.
        try write([:])
        try Data("{".utf8).write(to: root.appending(path: "store/app-store/en.json"))
        #expect(Upload.hasTexts(project))
    }

    @Test func saysThatItCanKeepTheTexts() throws {
        let project = try upload().project
        func file(_ path: String) throws {
            let file = root.appending(path: path)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("{}".utf8).write(to: file)
        }
        func hint(_ environment: [String: String] = [:]) -> String? { Upload.textsHint(project, environment: environment) }
        let plain = try #require(hint())
        #expect(plain.contains("store/app-store") && plain.contains("montra schema text") && !plain.contains("metadata"))
        #expect(hint(["CI": "1"]) == nil)
        // Folders of those names that hold something else.
        try file("metadata/notes.json")
        try file("fastlane/metadata/android/en-US/title.txt")
        #expect(hint() == plain)
        try file("metadata/version/1.2/en-US.json")
        let asc = try #require(hint())
        #expect(asc.contains("metadata/version/<version>/<language>.json") && !asc.contains("`montra text import metadata`"))
        try file("fastlane/metadata/en-US/name.txt")
        #expect(hint()?.contains("`montra text import fastlane/metadata`") == true)
        // Also an empty one, for an app that keeps its texts elsewhere.
        try FileManager.default.createDirectory(at: root.appending(path: "store/app-store"), withIntermediateDirectories: true)
        #expect(hint() == nil)
    }

    @Test func textSchemaMatches() throws {
        let file = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../schema/text.schema.json")
        let schema = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        let properties = try #require(schema["properties"] as? [String: [String: Any]])
        #expect(Set(properties.keys) == Set(StoreText.Field.allCases.map(\.rawValue) + ["$schema"]))
        for field in StoreText.Field.allCases { #expect(properties[field.rawValue]?["maxLength"] as? Int == field.limit) }
    }

    /// The example has texts, and they are right.
    @Test func exampleHasTexts() throws {
        let project = try Project.load(URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../Example").standardizedFileURL)
        let texts = StoreText(project)
        #expect(texts.exists && texts.check() == [] && texts.checkKeywords() == ([], []))
    }
}
