import CryptoKit
import Foundation
import MontraCore

public struct UploadResult: Encodable, Sendable {
    /// One store language, on one device size or in one of its pages' other places: what it should hold, and what that takes.
    public struct Slot: Encodable, Sendable {
        public struct Image: Encodable, Sendable {
            /// Relative to `.montra/out`.
            public var file: String
            /// Already there, so it isn't sent.
            public var held: Bool
            /// Of a preview that isn't there: it was sent earlier, and the store is still processing it (true) or it only
            /// has to be put on the page (false).
            public var processing: Bool?
            var isUnsent: Bool { !held && processing == nil }
        }
        public var locale: String
        /// For screenshots and previews.
        public var deviceType: String?
        /// The previews of `deviceType`, not its screenshots.
        public var isPreviews = false
        /// For a header or search image.
        public var placement: Layout.Placement?
        public var place: String { placement?.rawValue ?? (deviceType ?? "") + (isPreviews ? " previews" : "") }
        /// Or videos.
        public var images: [Image]
        /// What the store holds now and would be deleted. A header or search image, or a preview, only leaves its place:
        /// the app's library in the store keeps it.
        public var deletes: [String]
        /// The same images are kept in another order.
        public var reorders: Bool
        public var changes: Bool { reorders || !deletes.isEmpty || images.contains { !$0.held } }
    }
    /// A text of the store page that isn't the one in the repo.
    public struct Text: Encodable, Sendable {
        /// The store language. Nil for the copyright, which has none.
        public var locale: String?
        public var field: String
        /// What the store has now. Nil when it has none.
        public var held: String?
        public var text: String
        public var place: String { [locale, field].compactMap { $0 }.joined(separator: " ") }
    }
    public var app, version: String
    /// The version's state in the store.
    public var state = ""
    public var slots: [Slot] = []
    /// Only the texts that differ.
    public var texts: [Text] = []
    /// How many texts the store has already.
    public var textsHeld = 0
    public var changes: Bool { !texts.isEmpty || slots.contains(where: \.changes) }
    /// True once the store was changed, and then `slots` and `texts` are what is still left to do: nothing, if it worked.
    public var sent = false
    public var warnings: [String] = []
    public var problems: [MontraError] = []
}

/// The upload stage: compares `.montra/out` and the texts in `store/` with what the store holds, and makes the store match.
/// It never submits for review.
public struct Upload: Sendable {
    public var project: Project
    public var version: String
    public var commands: any CommandRunner
    /// Waits some seconds for the store to process previews. Throws to stop waiting.
    public var pause: @Sendable (TimeInterval) throws -> Void
    public init(project: Project, version: String, commands: any CommandRunner = ProcessRunner(), pause: @escaping @Sendable (TimeInterval) throws -> Void = { Thread.sleep(forTimeInterval: $0) }) {
        (self.project, self.version, self.commands, self.pause) = (project, version, commands, pause)
    }

    /// What to send: images, previews, texts or all of them. Everything there is, unless named.
    public struct Selection: Sendable {
        var images = true
        var previews = true
        /// Whether they were asked for, so that having none is a mistake.
        var needsPreviews = false
        var fields = Set(StoreText.Field.allCases)
        /// Whether texts were asked for, so that having none is a mistake.
        var needsText = false
        /// Fields asked for by name.
        var named: [StoreText.Field] = []
        /// All that the store takes for a version on sale.
        var fitsLive: Bool { !images && !previews && fields == [.promotionalText] }

        public init() {}
        public init(_ names: [String]) throws {
            named = names.compactMap(StoreText.Field.init)
            if let unknown = names.first(where: { !["images", "previews", "text"].contains($0) && StoreText.Field(rawValue: $0) == nil }) ?? (names.isEmpty ? "" : nil) {
                throw MontraError(.badConfig, "nothing to send is called \"\(unknown)\"", field: "--only",
                                  fix: "Use some of: images, previews, text, \(StoreText.Field.allCases.map(\.rawValue).joined(separator: ", ")).")
            }
            images = names.contains("images")
            previews = names.contains("previews")
            needsPreviews = previews
            needsText = names.contains("text")
            if !needsText { fields = Set(named) }
        }
    }

    /// The images or previews one slot should hold.
    private struct Wanted {
        /// `checksum` is what the store knows it by. `poster`: of a preview, in seconds.
        struct Image { var file: String; var checksum: String; var poster: Double? }
        var locale, slot: String
        var images: [Image]
        var placement: Layout.Placement? { Layout.Placement(rawValue: slot) }
        var isPreviews: Bool { AppStore.isPreviews(slot) }
    }

    /// Only shows the plan without `confirm`. Sends nothing at all if anything is wrong.
    public func run(locales: [String]? = nil, only: Selection = Selection(), confirm: Bool = false) throws -> UploadResult {
        guard let app = project.config.app.appStoreId else {
            throw MontraError(.badConfig, "which app to upload to isn't set", file: Project.configPath, field: "app.appStoreId",
                              fix: "Add the app's Apple ID, the number shown under App Information in App Store Connect.")
        }
        let known = project.config.locales.map(\.id)
        if let unknown = locales?.first(where: { !known.contains($0) }) {
            throw MontraError(.badConfig, "no \"\(unknown)\" in the project", field: "--locales", fix: "Use one of: \(known.joined(separator: ", ")).")
        }
        try FileManager.default.createDirectory(at: project.generated, withIntermediateDirectories: true)
        let store = AppStore(app: app, version: version, commands: commands, folder: project.generated)

        var result = UploadResult(app: app, version: version)
        let texts = StoreText(project)
        let wantedTexts = self.texts(texts, locales, only, &result.problems)
        let wanted = only.images || only.previews ? try wanted(locales, only, sizes: try store.sizes(), hasText: texts.exists, &result.problems, &result.warnings) : []
        let creativeIn = Set(wanted.filter { $0.placement != nil }.map(\.locale)), previewsIn = Set(wanted.filter(\.isPreviews).map(\.locale))
        func held() throws -> Held {
            try store.held(images: only.images || only.previews, creativeIn: creativeIn, previewsIn: previewsIn, texts: wantedTexts.contains { $0.language != nil })
        }
        func videos() throws -> [String: AppStore.Video] { previewsIn.isEmpty ? [:] : try store.videos() }
        let before = try held()
        compare(wanted, wantedTexts, before, try videos(), only, &result)
        if result.slots.contains(where: { $0.isPreviews && $0.images.contains(where: \.isUnsent) }), try !store.canSendVideos() {
            result.problems.append(MontraError(.missing, "`ffprobe` isn't installed, and asc needs it to send a video", fix: "Run `brew install ffmpeg`."))
        }
        guard confirm, result.problems.isEmpty, result.changes else { return result }

        var failure: MontraError?, retried: [String] = []
        var library: [String: AppStore.Sent]?
        var sent: [String: String] = [:]
        let previews = zip(wanted, result.slots).filter { $0.isPreviews && $1.changes }.map(\.0)
        // Previews first: the store can process them while the rest is sent.
        do {
            sent = try send(previews: previews, store)
            try send(result.texts, version: before.id, store)
        }
        catch { failure = error as? MontraError ?? MontraError(.runFailed, error.localizedDescription, fix: "Run it again.") }
        for (want, slot) in zip(wanted, result.slots) where slot.changes && !slot.isPreviews && failure == nil {
            progress("send   \(want.locale) \(want.slot): \(Self.summary(slot))")
            do {
                let locale = before.locales![want.locale]!
                if let placement = want.placement {
                    try place(want.images[0], placement, on: locale, store, &library)
                    continue
                }
                let retries = try send(want, to: locale.id, store)
                if let last = retries.last {
                    retried.append("\(want.locale) \(want.slot): asc sent \(retries.count) requests again (\(last)). The store may have done the first one too, so look for a second copy in a few minutes")
                }
            }
            catch {
                // What is wrong with one is usually wrong with all. Running it again carries on from here.
                failure = error as? MontraError ?? MontraError(.runFailed, error.localizedDescription, fix: "Run it again.")
                break
            }
        }
        if failure == nil {
            do { try place(previews: previews, sent: sent, before, store) }
            catch { failure = error as? MontraError ?? MontraError(.runFailed, error.localizedDescription, fix: "Run it again.") }
        }
        if failure == Stop.error { throw Stop.error }
        // Trust what the store now lists, not what the upload said.
        var after = UploadResult(app: app, version: version, sent: true)
        after.warnings = retried
        compare(wanted, wantedTexts, try held(), try videos(), only, &after)
        if let failure { after.problems.insert(failure, at: 0) }
        else if after.problems.isEmpty, let slot = after.slots.first(where: \.changes) {
            after.problems.append(MontraError(.checkFailed, "\(slot.locale) \(slot.place) still differs after the upload: \(Self.summary(slot))",
                                              fix: "Run montra upload again to see what is there."))
        }
        else if after.problems.isEmpty, let text = after.texts.first {
            after.problems.append(MontraError(.checkFailed, "\(text.place) still differs after the upload", fix: text.field == StoreText.Field.whatsNew.rawValue
                ? "Run montra upload again to see what is there. The first version of an app takes no What's New." : "Run montra upload again to see what is there."))
        }
        return after
    }

    /// The texts to have in the store, once nothing is wrong with them.
    private func texts(_ texts: StoreText, _ locales: [String]?, _ only: Selection, _ problems: inout [MontraError]) -> [StoreText.Wanted] {
        // Images alone don't wait for a text to be corrected.
        guard !only.fields.isEmpty else { return [] }
        problems += texts.check(only.fields, locales: locales)
        let wanted = texts.wanted(only.fields, locales: locales)
        if only.needsText, wanted.isEmpty, problems.isEmpty {
            problems.append(MontraError(.missing, "no texts for the store", file: StoreText.folder, fix: "Write \(StoreText.path("<language>")); `montra schema text` lists the fields. `montra text import` takes fastlane's."))
        }
        for field in only.named where !wanted.contains(where: { $0.field == field }) && !problems.contains(where: { $0.field == field.rawValue }) {
            problems.append(MontraError(.missing, field == .copyright && locales != nil ? "it belongs to the version, not to some languages" : "no text for it", file: StoreText.folder, field: field.rawValue,
                                        fix: field == .copyright && locales != nil ? "Leave out --locales." : "Write it, or leave it out of --only."))
        }
        return wanted
    }

    private func send(_ texts: [UploadResult.Text], version: String, _ store: AppStore) throws {
        guard !texts.isEmpty else { return }
        progress("send   texts: \(texts.count)")
        for text in texts where text.locale == nil { try store.setCopyright(text.text, version: version) }
        let byLanguage = texts.reduce(into: [String: [StoreText.Field: String]]()) { result, text in
            if let locale = text.locale { result[locale, default: [:]][StoreText.Field(rawValue: text.field)!] = text.text }
        }
        if !byLanguage.isEmpty { try store.send(byLanguage) }
    }

    /// The lines that change, old and then new. Whole texts are too long to find a change in.
    public static func lines(_ text: UploadResult.Text) -> [String] {
        func split(_ text: String) -> [String] { text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init) }
        let change = split(text.text).difference(from: text.held.map(split) ?? [])
        func line(_ change: CollectionDifference<String>.Change) -> String {
            switch change { case .insert(_, let line, _): "  + \(line)"; case .remove(_, let line, _): "  - \(line)" }
        }
        return ["\(text.place): \(text.held == nil ? "new" : "changes")"] + change.removals.map(line) + change.insertions.map(line)
    }

    /// What the whole plan comes to, or nil when there is nothing to do.
    public static func total(_ slots: [UploadResult.Slot]) -> String? {
        let changed = slots.filter(\.changes)
        guard !changed.isEmpty else { return nil }
        let sends = changed.reduce(0) { $0 + $1.images.count(where: \.isUnsent) }, deletes = changed.filter { $0.placement == nil && !$0.isPreviews }.reduce(0) { $0 + $1.deletes.count }
        let off = changed.filter(\.isPreviews).reduce(0) { $0 + $1.deletes.count }
        let replaced = changed.count { $0.placement != nil && !$0.deletes.isEmpty }
        return "In all: \(sends) to send\(replaced > 0 ? ", \(replaced) to replace" : "")\(off > 0 ? ", \(off) to take off the page" : "") and \(deletes) to delete, in \(changed.count) of \(slots.count) places"
    }

    public static func summary(_ slot: UploadResult.Slot) -> String {
        guard slot.changes else { return "\(slot.images.count) \(slot.isPreviews ? "previews" : "images"), nothing to do" }
        let new = slot.images.count(where: \.isUnsent), waiting = slot.images.count { $0.processing == true }, ready = slot.images.count { $0.processing == false }
        return (["\(new) to send"] + (waiting > 0 ? ["\(waiting) still being processed by the store"] : []) + (ready > 0 ? ["\(ready) to put on the page"] : [])
            + ["\(slot.images.count { $0.held }) already there"] + (slot.deletes.isEmpty ? [] : ["\(slot.isPreviews ? "takes off" : slot.placement == nil ? "deletes" : "replaces") \(slot.deletes.joined(separator: ", "))"])
            + (slot.reorders ? ["changes the order"] : [])).joined(separator: ", ")
    }

    /// What each slot should hold, from the composed layouts.
    private func wanted(_ only: [String]?, _ selection: Selection, sizes: [String: Set<[Int]>], hasText: Bool, _ problems: inout [MontraError], _ warnings: inout [String]) throws -> [Wanted] {
        /// What decides whether a set has to be there. Its layout says the rest.
        struct Head: Decodable {
            struct Slide: Decodable { var duration: Double? }
            var store: Layout.Destination?; var locales: [String]?; var slides: [Slide]?
            /// Nil when it has its slides from another set.
            var isVideo: Bool? { slides.map { $0.contains { $0.duration != nil } } }
        }
        func isAsked(_ isVideo: Bool) -> Bool { isVideo ? selection.previews : selection.images }
        let sets = ((try? FileManager.default.contentsOfDirectory(atPath: project.screenshots.appending(path: "sets").path)) ?? [])
            .filter { $0.hasSuffix(".json") && !$0.hasPrefix(".") }.map { String($0.dropLast(5)) }.sorted().map { name in
                (name, (try? Data(contentsOf: project.screenshots.appending(path: "sets/\(name).json"))).flatMap { try? JSONDecoder().decode(Head.self, from: $0) })
            }
        let edited = project.lastEdit()
        var wanted: [Wanted] = []
        var filledBy: [String: String] = [:]
        for locale in project.config.locales where only?.contains(locale.id) ?? true {
            var bySlot: [String: [Layout]] = [:]
            for (set, head) in sets where head.map({ $0.store != nil && $0.locales?.contains(locale.id) ?? true && $0.isVideo.map(isAsked) ?? true }) ?? true {
                let folder = project.out.appending(path: "\(locale.id)/\(set)"), file = folder.appending(path: "layout.json")
                guard let layout = Layout.load(folder) else {
                    problems.append(MontraError(.missing, "the slides aren't drawn", file: "\(locale.id)/\(set)", fix: "Run montra compose."))
                    continue
                }
                // A set that isn't for a store.
                guard let destination = layout.store, isAsked(layout.video != nil) else { continue }
                if let edited, edited > (Project.modified(file) ?? .distantPast) {
                    problems.append(MontraError(.checkFailed, "something in screenshots/, or a capture, changed after these slides were drawn",
                                                file: "\(locale.id)/\(set)", fix: "Run montra compose, and look at the slides again."))
                }
                if let broken = layout.slides.first(where: { !$0.problems.isEmpty }) {
                    problems.append(MontraError(.checkFailed, "slide \(broken.id) failed a check", file: "\(locale.id)/\(set)", fix: "Run montra compose to see it, and fix it."))
                }
                let slot = AppStore.slot(destination, isVideo: layout.video != nil)
                if let problem = Self.wrongSize(layout, destination, sizes) { problems.append(problem) }
                let limits = Self.previewLimits(layout)
                problems += limits.problems
                warnings += limits.warnings.filter { !warnings.contains($0) }
                bySlot[slot, default: []].append(layout)
            }
            for (slot, layouts) in bySlot.sorted(by: { $0.key < $1.key }) {
                let images = try merge(layouts, slot, locale.id, &problems)
                for name in locale.store ?? [locale.id] {
                    if let other = filledBy.updateValue(locale.id, forKey: "\(name) \(slot)") {
                        let problem = StoreText.filledTwice(name, other, locale.id)
                        if !problems.contains(problem) { problems.append(problem) }
                    }
                    wanted.append(Wanted(locale: name, slot: slot, images: images))
                }
            }
        }
        // An app may keep only its texts here.
        if wanted.isEmpty && problems.isEmpty && selection.needsPreviews {
            problems.append(MontraError(.missing, "no video says that it is a preview", file: "screenshots/sets", field: "store",
                                        fix: "Add \"store\": { \"provider\": \"app-store\", \"deviceType\": … } to a set whose slides have a duration, then run montra video."))
        } else if wanted.isEmpty && problems.isEmpty && !hasText {
            problems.append(MontraError(.missing, "no set says where it goes in the store", file: "screenshots/sets", field: "store",
                                        fix: "Add \"store\": { \"provider\": \"app-store\", \"deviceType\": … } to a set, then run montra compose."))
        }
        return wanted
    }

    /// Puts the sets that share a slot in one order.
    private func merge(_ layouts: [Layout], _ slot: String, _ locale: String, _ problems: inout [MontraError]) throws -> [Wanted.Image] {
        var placed: [(position: Int, image: Wanted.Image)] = []
        problems += Self.orderProblems(layouts, slot, locale)
        for layout in layouts {
            if let video = layout.video {
                let path = "\(locale)/\(layout.set)/\(video.file)"
                guard let data = try? Data(contentsOf: project.out.appending(path: path), options: .alwaysMapped) else {
                    problems.append(MontraError(.missing, "the video isn't drawn", file: path, fix: "Run `montra video --sets \(layout.set) --locales \(locale)`."))
                    continue
                }
                if data.count > AppStore.previewBytes {
                    problems.append(MontraError(.checkFailed, "\(data.count / 1_048_576) MB, and the store takes \(AppStore.previewBytes / 1_048_576)", file: path, fix: "Make it shorter."))
                }
                let poster = layout.store?.poster ?? min(AppStore.usualPoster, max(0, video.duration - 1 / Double(video.rate)))
                placed.append((layout.store?.order?.first ?? 1, .init(file: path, checksum: AppStore.videoKey(checksum: Self.md5(data), poster: poster), poster: poster)))
                continue
            }
            let order = layout.store?.order ?? Array(1...max(layout.slides.count, 1))
            for (slide, position) in zip(layout.slides, order) {
                let path = "\(locale)/\(layout.set)/\(slide.file)"
                guard let data = try? Data(contentsOf: project.out.appending(path: path)) else {
                    problems.append(MontraError(.missing, "the image is missing", file: path, fix: "Run montra compose."))
                    continue
                }
                placed.append((position, .init(file: path, checksum: Self.md5(data))))
            }
        }
        if Set(placed.map(\.image.checksum)).count != placed.count {
            problems.append(MontraError(.checkFailed, AppStore.isPreviews(slot) ? "two previews are the same video" : "two slides are the same image", file: "\(locale) \(slot)", fix: "Remove one: the store refuses duplicates."))
        }
        return placed.enumerated().sorted { ($0.element.position, $0.offset) < ($1.element.position, $1.offset) }.map(\.element.image)
    }

    private static func md5(_ data: Data) -> String { Insecure.MD5.hash(data: data).map { String(format: "%02x", $0) }.joined() }

    /// The store's limits for a video among the previews, except its size.
    private static func previewLimits(_ layout: Layout) -> (problems: [MontraError], warnings: [String]) {
        guard let video = layout.video, layout.store?.deviceType != nil else { return ([], []) }
        var problems: [MontraError] = [], warnings: [String] = []
        let file = "screenshots/sets/\(layout.set).json", long = String(format: "%.1f", video.duration), limits = AppStore.previewSeconds
        // Durations are sums, so they can be a hair off.
        if video.duration < limits.lowerBound - 0.001 || video.duration > limits.upperBound + 0.001 {
            problems.append(MontraError(.checkFailed, "the preview lasts \(long) seconds, and the store takes \(Int(limits.lowerBound)) to \(Int(limits.upperBound))", file: file, field: "slides",
                                        fix: "Change the slides' durations. Apple's page asks for at least \(Int(AppStore.previewSecondsOnPage))."))
        } else if video.duration < AppStore.previewSecondsOnPage - 0.001 {
            warnings.append("\(layout.set): the preview lasts \(long) seconds, and Apple's page asks for at least \(Int(AppStore.previewSecondsOnPage)). The store's own specs say \(Int(limits.lowerBound)), so it may be taken")
        }
        if video.rate > AppStore.previewRate {
            problems.append(MontraError(.checkFailed, "\(video.rate) frames a second, and the store takes \(AppStore.previewRate) in a preview", file: file, field: "rate", fix: "Remove it."))
        }
        return (problems, warnings)
    }

    private static func wrongSize(_ layout: Layout, _ destination: Layout.Destination, _ sizes: [String: Set<[Int]>]) -> MontraError? {
        let isVideo = layout.video != nil
        let taken = sizes[AppStore.slot(destination, isVideo: isVideo)] ?? [], file = "screenshots/sets/\(layout.set).json"
        let name = destination.placement?.rawValue ?? destination.deviceType ?? ""
        if taken.isEmpty, isVideo {
            return MontraError(.badConfig, "the store has no previews for a device type \(name)", file: file, field: "store.deviceType",
                               fix: "Use the name of an iPhone or iPad from `asc screenshots sizes --all`.")
        }
        if taken.isEmpty {
            return MontraError(.badConfig, "the store has no device type \(name)", file: file, field: "store.deviceType",
                               fix: "Use a name from `asc screenshots sizes --all`.")
        }
        guard !taken.contains(layout.canvas) else { return nil }
        let accepted = taken.sorted { $0.lexicographicallyPrecedes($1) }.map { "\($0[0])x\($0[1])" }.joined(separator: ", ")
        return MontraError(.checkFailed, "\(name) doesn't take \(isVideo ? "a preview of " : "")\(layout.canvas[0])x\(layout.canvas[1])", file: file, field: "canvas", fix: "Use one of: \(accepted).")
    }

    /// Whether the sets that share a slot fit in it, in one clear order.
    private static func orderProblems(_ layouts: [Layout], _ slot: String, _ locale: String) -> [MontraError] {
        var problems: [MontraError] = []
        let previews = AppStore.isPreviews(slot), limit = AppStore.limit(slot)
        /// A video is one, however many of its frames were drawn.
        func size(_ layout: Layout) -> Int { previews ? 1 : layout.slides.count }
        let count = layouts.map(size).reduce(0, +)
        if count > limit {
            problems.append(MontraError(.checkFailed, "\(count) \(previews ? "previews" : "images"), and the store takes \(limit)", file: "\(locale) \(slot)",
                                        fix: previews ? "Remove \"store\" from some of \(layouts.map(\.set).joined(separator: ", "))." : limit > 1 ? "Remove some slides." : "Keep one slide in one set. These have some: \(layouts.map(\.set).joined(separator: ", "))."))
        }
        // One image has no order.
        guard limit > 1 else { return problems }
        for layout in layouts {
            let file = "screenshots/sets/\(layout.set).json"
            if let given = layout.store?.order {
                if given.count != size(layout) {
                    problems.append(MontraError(.badConfig, "\(given.count) positions for \(previews ? "one video" : "\(layout.slides.count) slides")", file: file, field: "store.order",
                                                fix: previews ? "Give its position among the previews, such as [2]." : "Give each slide its position."))
                }
            } else if layouts.count > 1 {
                problems.append(MontraError(.badConfig, "shares \(slot) with \(layouts.map(\.set).filter { $0 != layout.set }.joined(separator: ", "))", file: file,
                                            field: "store.order", fix: previews ? "Give the video its position among the previews, such as [2]." : "Give each slide its position among all of them, such as [1, 3, 5]."))
            }
        }
        let positions = layouts.compactMap(\.store?.order).flatMap { $0 }
        if Set(positions).count != positions.count {
            problems.append(MontraError(.checkFailed, "two \(previews ? "previews" : "slides") have the same position", file: "\(locale) \(slot)", fix: "Give each its own number in store.order."))
        }
        return problems
    }

    /// The store's limits, from the set and text files alone: nothing has to be drawn, and the store isn't asked.
    public static func check(_ project: Project, commands: any CommandRunner = ProcessRunner()) -> (problems: [MontraError], warnings: [String]) {
        struct Head: Decodable {
            struct Slide: Decodable { var id: String; var duration, fade: Double? }
            var canvas: [Int], store: Layout.Destination?, locales: [String]?, rate: Int?, slides: [Slide]
            var video: Layout.Video? {
                guard slides.contains(where: { $0.duration != nil }) else { return nil }
                return .init(file: "", duration: slides.reduce(0) { $0 + ($1.duration ?? 0) - ($1.fade ?? 0) }, rate: rate ?? 30, recipe: "")
            }
        }
        let folder = project.screenshots.appending(path: "sets")
        let files = ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).filter { $0.hasSuffix(".json") && !$0.hasPrefix(".") }.sorted()
        let sets: [(Layout, [String]?)] = files.compactMap { file in
            // A set that can't be read is reported where sets are read.
            guard let head = (try? Data(contentsOf: folder.appending(path: file))).flatMap({ try? JSONDecoder().decode(Head.self, from: $0) }), head.store != nil else { return nil }
            return (Layout(set: String(file.dropLast(5)), locale: "", canvas: head.canvas, store: head.store,
                           slides: head.slides.map { .init(id: $0.id, file: "", layers: [], problems: [], warnings: []) }, video: head.video), head.locales)
        }
        var problems = StoreText(project).check(), warnings: [String] = []
        guard !sets.isEmpty else { return (problems, []) }
        for limits in sets.map({ previewLimits($0.0) }) { problems += limits.problems; warnings += limits.warnings }
        do {
            let sizes = try AppStore(app: "", version: "", commands: commands, folder: project.root).sizes()
            problems += sets.compactMap { wrongSize($0.0, $0.0.store!, sizes) }
        } catch { warnings.append("the slide sizes weren't compared with the store's: \((error as? MontraError)?.message ?? error.localizedDescription)") }
        for locale in project.config.locales {
            let mine = sets.filter { $0.1?.contains(locale.id) ?? true }.map(\.0)
            for (slot, layouts) in Dictionary(grouping: mine, by: { AppStore.slot($0.store!, isVideo: $0.video != nil) }).sorted(by: { $0.key < $1.key }) {
                problems += orderProblems(layouts, slot, locale.id).filter { new in !problems.contains { $0.message == new.message && $0.field == new.field } }
            }
        }
        return (problems, warnings)
    }

    private func compare(_ wanted: [Wanted], _ texts: [StoreText.Wanted], _ held: Held, _ videos: [String: AppStore.Video], _ only: Selection, _ result: inout UploadResult) {
        result.state = held.state
        let fits = held.isLive && only.fitsLive
        if let locked = held.locked, !fits {
            result.problems.append(MontraError(.checkFailed, "\(locked), so it can't be changed", field: "--version",
                                               fix: held.isLive ? "Use a version that is being prepared. This one only takes `--only promotionalText`."
                                                   : "Use a version that is being prepared, or take this one out of review."))
        }
        var absent: Set<String> = []
        func isAbsent(_ language: String, from there: some Collection<String>) -> Bool {
            guard !there.contains(language) else { return false }
            if absent.insert(language).inserted {
                result.problems.append(MontraError(.missing, "version \(version) has no language \(language) in the store", file: Project.configPath, field: "locales",
                                                   fix: "Add the language there, or list the right ones in the locale's `store`. It has: \(there.sorted().joined(separator: ", "))."))
            }
            return true
        }
        for want in texts {
            if let language = want.language, isAbsent(language, from: (held.texts ?? [:]).keys) { continue }
            let there = (want.language.map { held.texts?[$0]?[want.field.rawValue] } ?? held.copyright).map(StoreText.clean).flatMap { $0.isEmpty ? nil : $0 }
            if there == want.text { result.textsHeld += 1 }
            else { result.texts.append(.init(locale: want.language, field: want.field.rawValue, held: there, text: want.text)) }
        }
        if fits, !result.texts.isEmpty { result.warnings.append("version \(version) is on sale, so people see the new promotional text right away") }
        for want in wanted {
            _ = isAbsent(want.locale, from: (held.locales ?? [:]).keys)
            let locale = held.locales?[want.locale]
            let there = locale?.images[want.slot] ?? []
            for image in there where image.state != "COMPLETE" || image.checksum == nil {
                result.problems.append(MontraError(.checkFailed, "\(image.file) is \(image.state) in the store", file: "\(want.locale) \(want.slot)",
                                                   fix: "Wait a few minutes if it is being processed. If it stays, run `asc \(want.placement == nil ? "screenshots" : "asset-library placements") delete --id \(image.id) --confirm`."))
            }
            let new = want.images.map(\.checksum), old = there.map { $0.checksum ?? "" }
            // The store may hold the same image twice; only one is kept.
            var kept: [String] = [], deletes: [String] = []
            for (image, checksum) in zip(there, old) {
                if new.contains(checksum) && !kept.contains(checksum) { kept.append(checksum) } else { deletes.append(image.file) }
            }
            let images = want.images.map { image in
                let isHeld = kept.contains(image.checksum), progress = isHeld ? nil : videos[image.checksum]?.progress
                return UploadResult.Slot.Image(file: image.file, held: isHeld, processing: progress == .processing ? true : progress == .ready ? false : nil)
            }
            result.slots.append(.init(locale: want.locale, deviceType: want.placement == nil ? AppStore.deviceType(want.slot) : nil, isPreviews: want.isPreviews, placement: want.placement, images: images,
                                      deletes: deletes, reorders: kept != new.filter(kept.contains)))
        }
        let missed = held.languages.filter { name in !wanted.contains { $0.locale == name } && !texts.contains { $0.language == name } }.sorted()
        if !missed.isEmpty { result.warnings.append("not touched: \(missed.joined(separator: ", "))") }
    }

    /// Sends the previews that the app's library doesn't have, each once however many languages show it. Returns their ids by key.
    private func send(previews: [Wanted], _ store: AppStore) throws -> [String: String] {
        guard !previews.isEmpty else { return [:] }
        var ids: [String: String] = [:]
        let there = try store.videos().filter { if case .failed = $1.progress { false } else { true } }
        for image in previews.flatMap(\.images) where there[image.checksum] == nil && ids[image.checksum] == nil {
            progress("send   \(image.file)")
            ids[image.checksum] = try store.temporary { folder in
                let file = folder.appending(path: AppStore.videoName(String(image.file.split(separator: "/")[1]), key: image.checksum))
                try FileManager.default.copyItem(at: project.out.appending(path: image.file), to: file)
                return try store.add(video: file, poster: image.poster ?? 0)
            }
        }
        return ids
    }

    /// Puts the previews on their pages. A page changes only once the store has processed all of its previews, so that it
    /// never shows fewer than before for long.
    private func place(previews: [Wanted], sent: [String: String], _ held: Held, _ store: AppStore) throws {
        var left = previews, waited = 0.0
        while !left.isEmpty {
            let videos = try store.videos()
            for (key, id) in sent {
                // The library can still list one that failed before.
                guard let video = videos[key], video.id == id, case .failed(let why) = video.progress else { continue }
                throw MontraError(.runFailed, "the store couldn't process a preview: \(why)", file: previews.flatMap(\.images).first { $0.checksum == key }?.file,
                                  fix: "Look at it under the app's media in App Store Connect. Running this again sends another copy.")
            }
            var waiting: [Wanted] = []
            for want in left {
                let locale = held.locales![want.locale]!, there = locale.images[want.slot] ?? []
                guard want.images.allSatisfy({ image in there.contains { $0.checksum == image.checksum } || videos[image.checksum]?.progress == .ready }) else { waiting.append(want); continue }
                progress("place  \(want.locale) \(want.slot)")
                try store.place(previews: want.images.map { ($0.checksum, videos[$0.checksum]?.id) }, in: want.slot, localization: locale.id, insteadOf: there)
            }
            left = waiting
            guard !left.isEmpty else { return }
            guard waited < Self.patience else {
                throw MontraError(.runFailed, "the store is still processing the previews of \(left.map(\.locale).joined(separator: ", ")), so they aren't on the page yet", field: "previews",
                                  fix: "Run the same command again later: it puts them on the page, and doesn't send them again. Apple says it can take up to 24 hours.")
            }
            if waited == 0 { progress("wait   the store is processing the previews, which often takes 10 to 15 minutes") }
            else if waited.truncatingRemainder(dividingBy: 300) == 0 { progress("wait   \(Int(waited / 60)) minutes") }
            try pause(30)
            waited += 30
        }
    }
    /// How long to wait for the store to process previews, in seconds.
    static let patience = 1800.0

    /// Languages often share a header, so an image the app's library has isn't sent again.
    private func place(_ image: Wanted.Image, _ placement: Layout.Placement, on locale: Held.Locale, _ store: AppStore, _ library: inout [String: AppStore.Sent]?) throws {
        var sent = try library ?? store.library()
        if sent[image.checksum]?.isProcessing == true {
            throw MontraError(.runFailed, "the store is still processing this image from an earlier upload", file: image.file, fix: "Run it again in a few minutes.")
        }
        let id = try sent[image.checksum]?.id ?? store.temporary { folder in
            let parts = image.file.split(separator: "/")
            let file = folder.appending(path: AppStore.fileName("\(parts[1])-\(Self.slide(parts[2]).dropLast(4))", checksum: image.checksum))
            try FileManager.default.copyItem(at: project.out.appending(path: image.file), to: file)
            return try store.add(file)
        }
        sent[image.checksum] = .init(id: id, isProcessing: false)
        library = sent
        try store.place(id, placement, localization: locale.id, insteadOf: locale.images[placement.rawValue]?.first)
    }

    /// The file name without its number.
    private static func slide(_ file: Substring) -> Substring { file.drop { $0.isNumber }.drop { $0 == "-" } }

    private func send(_ want: Wanted, to locale: String, _ store: AppStore) throws -> [String] {
        try store.temporary { folder in
            for (index, image) in want.images.enumerated() {
                // Sent in name order. The set's name tells two sets in one slot apart.
                let parts = image.file.split(separator: "/")
                try FileManager.default.copyItem(at: project.out.appending(path: image.file), to: folder.appending(path: String(format: "%02d-\(parts[1])-\(Self.slide(parts[2]))", index + 1)))
            }
            return try store.replace(locale: locale, slot: want.slot, with: folder)
        }
    }
}
