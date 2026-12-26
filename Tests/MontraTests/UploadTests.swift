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
    var failUploadsAfter = Int.max
    /// The upload says it worked but keeps nothing.
    var forgets = false
    /// What asc says about requests it sent again.
    var retryLog = ""
    var log: [[String]] = []
    /// The Asset Library, by image id, and what is placed: language → type → placement.
    struct Asset { var file: String; var state = "PREPARE_FOR_SUBMISSION" }
    struct Placement { var id, asset: String; var video = false }
    var library: [String: Asset] = [:]
    var placed: [String: [String: Placement]] = [:]
    /// The image arrives, but asc gives up waiting for it to be processed.
    var timesOut = false
    var changes: [String] { log.filter { $0.contains("asset-library") && !$0.contains("list") }.map { "\($0[2]) \($0[3])" } }
    var uploads: [[String]] { log.filter { $0.starts(with: ["asc", "screenshots", "upload"]) } }

    func run(_ command: [String], in folder: URL?, timeout: TimeInterval, stop: Stop?) throws -> CommandResult {
        // A global flag, which asc takes only before the command.
        let logsRetries = command.dropFirst().first == "--retry-log", command = command.filter { $0 != "--retry-log" }
        log.append(command)
        guard installed else { return CommandResult(status: 127, errors: "env: asc: No such file or directory") }
        func option(_ name: String) -> String { command.firstIndex(of: name).map { command[$0 + 1] } ?? "" }
        func json(_ value: Any) throws -> CommandResult { CommandResult(output: String(decoding: try JSONSerialization.data(withJSONObject: value), as: UTF8.self)) }
        switch command.dropFirst().prefix(2).joined(separator: " ") {
        case "screenshots sizes":
            return try json(["sizes": ["APP_IPHONE_69", "APP_IPHONE_67", "APP_IPHONE_DUO"].map { ["displayType": $0, "dimensions": [["width": 4, "height": 8]]] }])
        case "versions list":
            return try json(["data": option("--version") == "1.2" ? [["id": "v1", "attributes": ["appVersionState": state]]] : []])
        case "screenshots list":
            #expect(option("--version-id") == "v1")
            return try json(["versionLocalizationId": "", "sets": [], "localizations": held.map { locale, slots in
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
        case "asset-library placements":
            let action = command[3], locale = String(option("--version-localization-id").dropFirst(3)), type = option("--placement-type")
            switch action {
            case "list":
                let mine = placed[locale, default: [:]]
                return try json(["data": mine.map { type, placement in
                    ["id": placement.id, "attributes": ["placementType": type, "state": "ACTIVE"],
                     "relationships": ["image": ["data": placement.video ? NSNull() : ["id": placement.asset] as Any], "video": ["data": placement.video ? ["id": placement.asset] as Any : NSNull()]]]
                }, "included": mine.values.map { ["id": $0.asset, "attributes": ["fileName": library[$0.asset]!.file, "state": library[$0.asset]!.state]] }])
            case "delete":
                #expect(command.contains("--confirm"))
                for locale in placed.keys { placed[locale] = placed[locale]!.filter { $0.value.id != option("--id") } }
            case "create", "swap":
                let old = placed[locale]?[type]
                #expect(action == "create" ? old == nil : old?.id == option("--placement-id") && old?.video == false && command.contains("--confirm"))
                #expect(library[option("--image-id")]?.state == "PREPARE_FOR_SUBMISSION")
                placed[locale, default: [:]][type] = Placement(id: "p\(log.count)", asset: option("--image-id"))
            default: Issue.record("unexpected \(command)")
            }
            return CommandResult(output: "{}")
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

    private func upload(app: String = "\"appStoreId\": \"42\", ", store: String = "[\"en-US\", \"en-GB\"]", version: String = "1.2") throws -> Upload {
        let config = sample.replacing("\"product\"", with: app + "\"product\"").replacing("{ \"id\": \"en\" }", with: "{ \"id\": \"en\", \"store\": \(store) }")
        return Upload(project: Project(root: root, config: try Project.parse(Data(config.utf8))), version: version, commands: asc)
    }

    /// Slides are text files here: this stage never looks inside them.
    private func draw(_ set: String = "main", _ slides: [String] = ["a", "b"], device: String = "IPHONE_69", order: [Int]? = nil, only: [String] = ["en", "pt-BR"], canvas: [Int] = [4, 8],
                      problems: [MontraError] = []) throws {
        let sets = root.appending(path: "screenshots/sets")
        try FileManager.default.createDirectory(at: sets, withIntermediateDirectories: true)
        try Data("{ \"store\": { \"provider\": \"app-store\", \"deviceType\": \"\(device)\" }, \"locales\": \(only) }".utf8).write(to: sets.appending(path: "\(set).json"))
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
        #expect(Upload.total(plan.slots) == "In all: 12 to send, 2 to replace and 0 to delete, in 9 of 9 places")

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
        case "language missing": store = "[\"en\"]"; expected = "no language en in the store"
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
}
