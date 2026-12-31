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
            /// Of a video, the second whose frame stands for it.
            public var poster: Double?
            /// The same file goes to this language too, whose place comes first here. It is sent only once.
            public var sentWith: String?
            /// Of one that isn't there: a video that was sent earlier, and the store is still processing it (true), or the
            /// store has it and it only has to be put on the page (false).
            public var processing: Bool?
            var isUnsent: Bool { !held && processing == nil }
        }
        public var locale: String
        /// The Custom Product Page it is on. Nil for the version's own.
        public var page: String?
        /// For screenshots and previews.
        public var deviceType: String?
        /// The previews of `deviceType`, not its screenshots.
        public var isPreviews = false
        /// For a header or search image, or a video there.
        public var placement: Layout.Placement?
        /// An image is there and a video should be, or the other way round. The store swaps only like for like, so it is
        /// taken off before the new one goes there.
        public var changesKind = false
        /// Of `placement`, which takes either.
        var isVideo: Bool { images.contains { $0.poster != nil } }
        public var place: String { (placement?.rawValue ?? (deviceType ?? "") + (isPreviews ? " previews" : "")) + (page.map { " on page \"\($0)\"" } ?? "") }
        /// What it loses only leaves its place: the app's library in the store keeps it.
        var keepsRest: Bool { isPreviews || page != nil && placement == nil }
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
    /// A store language that the config names and the store lacks. The app's name and the version's texts have separate languages there.
    public struct Language: Encodable, Sendable {
        public var locale: String
        /// Where it is added: to the app, which needs a name, to the version, or to both.
        public var app, version: Bool
        /// What the store asks for before review and this run doesn't send.
        public var lacks: [String]
    }
    /// A Custom Product Page that the config names.
    public struct Page: Encodable, Sendable {
        public var name: String
        /// Of its newest version.
        public var state: String
        /// Something on it differs, and an approved version can't be changed. The new one shows once the app submits it and it is approved.
        public var makesVersion: Bool
    }
    public var app, version: String
    /// The version's state in the store.
    public var state = ""
    /// To add first.
    public var languages: [Language] = []
    public var slots: [Slot] = []
    public var pages: [Page] = []
    /// Only the texts that differ.
    public var texts: [Text] = []
    /// How many texts the store has already.
    public var textsHeld = 0
    public var changes: Bool { !languages.isEmpty || !texts.isEmpty || slots.contains(where: \.changes) }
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
    /// Waits some seconds for the store to process videos. Throws to stop waiting.
    public var pause: @Sendable (TimeInterval) throws -> Void
    public init(project: Project, version: String, commands: any CommandRunner = ProcessRunner(), pause: @escaping @Sendable (TimeInterval) throws -> Void = { Thread.sleep(forTimeInterval: $0) }) {
        (self.project, self.version, self.commands, self.pause) = (project, version, commands, pause)
    }

    /// What to send: images, previews, texts or all of them. Everything there is, unless named.
    public struct Selection: Sendable {
        /// Screenshots, and what goes in the header and search places, videos too.
        var images = true
        var previews = true
        /// Whether they were asked for, so that having none is a mistake.
        var needsPreviews = false
        var fields = Set(StoreText.Field.allCases)
        /// Whether texts were asked for, so that having none is a mistake.
        var needsText = false
        /// What was asked for, as it was written.
        var names: [String] = []
        /// Fields asked for by name.
        var named: [StoreText.Field] = []
        /// All that the store takes for a version on sale.
        var fitsLive: Bool { !images && !previews && fields == [.promotionalText] }

        /// Custom Product Pages.
        var pages = true
        /// Whether they were asked for, so that having none is a mistake.
        var needsPages = false
        /// Pages are apart from the version, which can then be in any state.
        var changesVersion: Bool { images || previews || !fields.isEmpty }

        public init() {}
        public init(_ names: [String]) throws {
            self.names = names
            named = names.compactMap(StoreText.Field.init)
            if let unknown = names.first(where: { !["images", "previews", "pages", "text"].contains($0) && StoreText.Field(rawValue: $0) == nil }) ?? (names.isEmpty ? "" : nil) {
                throw MontraError(.badConfig, "nothing to send is called \"\(unknown)\"", field: "--only",
                                  fix: "Use some of: images, previews, pages, text, \(StoreText.Field.allCases.map(\.rawValue).joined(separator: ", ")).")
            }
            images = names.contains("images")
            previews = names.contains("previews")
            needsPreviews = previews
            pages = names.contains("pages")
            needsPages = pages
            needsText = names.contains("text")
            if !needsText { fields = Set(named) }
        }
    }

    /// The images or previews one slot should hold.
    struct Wanted {
        /// `checksum` is what the store knows it by. `poster`: of a video, in seconds. `rate`: its frames a second.
        struct Image { var file: String; var checksum: String; var poster: Double?; var rate: Int? }
        var locale, slot: String
        var images: [Image]
        /// The Custom Product Page it is for. Its screenshots are the version's: `checksum` is then the store's id of each.
        var page: String?
        var label: String { "\(locale) \(slot)" + (page.map { " on page \"\($0)\"" } ?? "") }
        /// Screenshots that the store has already.
        var isChoice: Bool { page != nil && placement == nil }
        func locale(in held: Held) -> Held.Locale? { page.map { held.pages[$0]?.locales[locale] } ?? held.locales?[locale] }
        var placement: Layout.Placement? { Layout.Placement(rawValue: slot) }
        var isPreviews: Bool { AppStore.isPreviews(slot) }
        /// Previews, or a header or search video: the store takes minutes or hours to process one.
        var isVideo: Bool { images.contains { $0.poster != nil } }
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
        let texts = StoreText(project), pages = only.pages ? project.config.pages ?? [] : []
        if only.needsPages, pages.isEmpty {
            result.problems.append(MontraError(.missing, "no pages", file: Project.configPath, field: "pages", fix: "List the app's Custom Product Pages, and what each shows. `montra schema config` has the fields."))
        }
        let sets = pages.isEmpty ? [:] : SetFile.all(project), sizes = only.images || only.previews || !pages.isEmpty ? try store.sizes() : [:]
        // Those the config alone shows.
        result.problems += Self.pageProblems(pages, sets, sizes).problems
        let wantedTexts = self.texts(texts, locales, only, &result.problems)
        let wanted = only.images || only.previews ? try wanted(locales, only, sizes: sizes, hasText: texts.exists || !pages.isEmpty, &result.problems, &result.warnings) : []
        let languages = Set(project.config.locales.filter { locales?.contains($0.id) ?? true }.flatMap(StoreText.languages))
        let requests = pages.reduce(into: [:]) { $0[$1.name] = AppStore.PageRequest(languages: languages, screenshots: $1.slides != nil, placements: Self.sources($1).map(\.placement)) }
        let creativeIn = Set(wanted.filter { $0.placement != nil }.map(\.locale)), previewsIn = Set(wanted.filter(\.isPreviews).map(\.locale))
        let sendsTo = Set(wanted.map(\.locale) + wantedTexts.compactMap(\.language))
        func held() throws -> Held {
            var held = try store.held(images: only.images || only.previews || pages.contains { $0.slides != nil }, creativeIn: creativeIn, previewsIn: previewsIn, texts: wantedTexts.contains { $0.language != nil }, languages: sendsTo)
            guard !pages.isEmpty else { return held }
            let there = try store.pages(requests)
            held.pages = there.pages
            pageNames = there.names
            return held
        }
        var pageNames: [String] = []
        /// Compares all with what the store holds now. `sending`: the version still gets its images, and the pages then show those.
        func compare(_ held: Held, sending: Bool, _ result: inout UploadResult) throws -> [Wanted] {
            let all = wanted + (try wantedOnPages(pages, sets, held, names: pageNames, locales, sizes, sending: sending, &result))
            self.compare(all, wantedTexts, held, try videos(all), only, &result)
            result.pages = pages.compactMap { page in
                held.pages[page.name].map { there in .init(name: page.name, state: there.state, makesVersion: there.access == .approved && result.slots.contains { $0.page == page.name && $0.changes }) }
            }
            return all
        }
        func videos(_ all: [Wanted]) throws -> [String: AppStore.Video] { try store.videos(previews: !previewsIn.isEmpty, creative: all.contains { $0.placement != nil && $0.isVideo }) }
        let before = try held()
        var all = try compare(before, sending: only.images, &result)
        if result.slots.contains(where: { $0.isVideo && $0.images.contains(where: \.isUnsent) }), try !store.canSendVideos() {
            result.problems.append(MontraError(.missing, "`ffprobe` isn't installed, and asc needs it to send a video", fix: "Run `brew install ffmpeg`."))
        }
        guard confirm, result.problems.isEmpty, result.changes else { return result }

        var failure: MontraError?, retried: [String] = []
        var library: [String: AppStore.Sent]?
        var sent: [String: String] = [:]
        var films = zip(all, result.slots).filter { $0.isVideo && $1.changes }.map(\.0), now = before
        do {
            if !result.languages.isEmpty {
                try add(result.languages, result.texts, version: before.id, store)
                // The new ones have ids now.
                now = try held()
                let languages = result.languages.map(\.locale).filter { language in
                    !now.ofVersion.contains(language) || now.ofApp?.contains(language) == false || now.locales != nil && now.locales?[language] == nil
                }
                guard languages.isEmpty else {
                    throw MontraError(.runFailed, "\(languages.joined(separator: ", ")) was added, and doesn't show in the store yet", fix: "Run it again in a few minutes. It carries on from there.")
                }
            }
            // Videos first: the store can process them while the rest is sent.
            sent = try send(videos: films, try videos(all), store)
            let isNew = Set(result.languages.filter(\.app).map(\.locale))
            try send(result.texts.filter { text in !(text.locale.map(isNew.contains) ?? false && StoreText.Field(rawValue: text.field)!.belongsToApp) }, version: before.id, store)
        }
        catch { failure = error as? MontraError ?? MontraError(.runFailed, error.localizedDescription, fix: "Run it again.") }
        for (want, slot) in zip(wanted, result.slots) where slot.changes && !want.isVideo && failure == nil {
            progress("send   \(want.label): \(Self.summary(slot))")
            do {
                let locale = now.locales![want.locale]!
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
        // After the version, whose screenshots they show.
        if failure == nil, result.slots.contains(where: { $0.page != nil && $0.changes }) {
            do {
                for page in result.pages where page.makesVersion {
                    progress("make   a new version of page \"\(page.name)\"")
                    try store.makeVersion(ofPage: before.pages[page.name]!.id)
                }
                now = try held()
                for page in result.pages where page.makesVersion { try Self.checkVersion(ofPage: page.name, before, now) }
                var plan = UploadResult(app: app, version: version)
                all = try compare(now, sending: false, &plan)
                if let problem = plan.problems.first { throw problem }
                for (want, slot) in zip(all, plan.slots) where want.page != nil && slot.changes && !want.isVideo {
                    progress("place  \(want.label): \(Self.summary(slot))")
                    let locale = want.locale(in: now)!
                    if let placement = want.placement { try place(want.images[0], placement, on: locale, store, &library) }
                    else { try store.place(want.images.map { ($0.checksum, $0.checksum) }, in: want.slot, on: locale, insteadOf: locale.images[want.slot] ?? []) }
                }
                films = zip(all, plan.slots).filter { $0.isVideo && $1.changes }.map(\.0)
            }
            catch { failure = error as? MontraError ?? MontraError(.runFailed, error.localizedDescription, fix: "Run it again.") }
        }
        if failure == nil {
            do { try place(videos: films, sent: sent, now, there: { try videos(films) }, store) }
            catch { failure = error as? MontraError ?? MontraError(.runFailed, error.localizedDescription, fix: "Run it again.") }
        }
        if failure == Stop.error { throw Stop.error }
        // Trust what the store now lists, not what the upload said.
        var after = UploadResult(app: app, version: version, sent: true)
        after.warnings = retried
        _ = try compare(try held(), sending: failure != nil && only.images, &after)
        // Those that were added aren't new any more, and still go without.
        after.warnings += result.languages.compactMap(Self.warning).filter { !after.warnings.contains($0) }
        if let failure { after.problems.insert(failure, at: 0) }
        else if after.problems.isEmpty, let language = after.languages.first {
            after.problems.append(MontraError(.checkFailed, "\(language.locale) still isn't in the store after the upload", fix: "Run montra upload again to see what is there."))
        }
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

    /// The app's part goes first, since it needs a name. The store then makes an empty one in the version, as a rule.
    private func add(_ languages: [UploadResult.Language], _ texts: [UploadResult.Text], version: String, _ store: AppStore) throws {
        progress("add    \(languages.map(\.locale).joined(separator: ", "))")
        let toApp = languages.filter(\.app).reduce(into: [String: [StoreText.Field: String]]()) { result, language in
            for text in texts where text.locale == language.locale {
                if let field = StoreText.Field(rawValue: text.field), field.belongsToApp { result[language.locale, default: [:]][field] = text.text }
            }
        }
        if !toApp.isEmpty { try store.send(toApp) }
        for language in languages where language.version { try store.add(language: language.locale, toVersion: version) }
    }

    private static func warning(_ language: UploadResult.Language) -> String? {
        language.lacks.isEmpty ? nil : "\(language.locale) is new to the version and goes there without \(language.lacks.joined(separator: ", ")), which the store asks for before review"
    }

    /// A line of the plan.
    public static func line(_ language: UploadResult.Language, version: String) -> String {
        "\(language.locale): a new language, to add to \([language.app ? "the app" : nil, language.version ? "version \(version)" : nil].compactMap { $0 }.joined(separator: " and to "))"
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
        let sends = changed.reduce(0) { $0 + $1.images.count { $0.isUnsent && $0.sentWith == nil } }, deletes = changed.filter { $0.placement == nil && !$0.keepsRest }.reduce(0) { $0 + $1.deletes.count }
        let on = changed.filter { $0.page != nil }.reduce(0) { $0 + $1.images.count { $0.processing == false } }
        let off = changed.filter(\.keepsRest).reduce(0) { $0 + $1.deletes.count }
        let replaced = changed.count { $0.placement != nil && !$0.deletes.isEmpty }, remade = changed.count(where: \.changesKind)
        return "In all: \(sends) to send\(on > 0 ? ", \(on) to put on pages" : "")\(replaced > 0 ? ", \(replaced) to replace" : "")\(remade > 0 ? " (\(remade) by taking it off first)" : "")\(off > 0 ? ", \(off) to take off \(on > 0 ? "pages" : "the page")" : "") and \(deletes) to delete, in \(changed.count) of \(slots.count) places"
    }

    public static func summary(_ slot: UploadResult.Slot) -> String {
        let isFilm = slot.placement != nil && slot.isVideo
        guard slot.changes else { return isFilm ? "1 video, nothing to do" : "\(slot.images.count) \(slot.isPreviews ? "previews" : "images"), nothing to do" }
        let new = slot.images.count { $0.isUnsent && $0.sentWith == nil }, shared = slot.images.filter { $0.isUnsent && $0.sentWith != nil }, waiting = slot.images.count { $0.processing == true }, ready = slot.images.count { $0.processing == false }
        let kinds = slot.isVideo ? "an image for a video" : "a video for an image"
        return (["\(new) \(!isFilm ? "" : new == 1 ? "video " : "videos ")to send"] + (shared.isEmpty ? [] : ["\(shared.count) sent once with \(Set(shared.compactMap(\.sentWith)).sorted().joined(separator: ", "))"]) + (waiting > 0 ? ["\(waiting) still being processed by the store"] : []) + (ready > 0 ? ["\(ready) to put on the page"] : [])
            + ["\(slot.images.count { $0.held }) already there"] + (isFilm ? ["poster at \(slot.images[0].poster!.formatted(.number.locale(Locale(identifier: "en")).precision(.fractionLength(0...3)))) s"] : [])
            + (slot.deletes.isEmpty ? [] : slot.changesKind ? ["takes off \(slot.deletes.joined(separator: ", ")) first, since the store doesn't swap \(kinds)"] : ["\(slot.keepsRest ? "takes off" : slot.placement == nil ? "deletes" : "replaces") \(slot.deletes.joined(separator: ", "))"])
            + (slot.reorders ? ["changes the order"] : [])).joined(separator: ", ")
    }

    /// What each slot should hold, from the composed layouts.
    private func wanted(_ only: [String]?, _ selection: Selection, sizes: [String: Set<[Int]>], hasText: Bool, _ problems: inout [MontraError], _ warnings: inout [String]) throws -> [Wanted] {
        /// What decides whether a set has to be there. Its layout says the rest.
        struct Head: Decodable {
            struct Slide: Decodable { var duration: Double? }
            var store: Layout.Destination?; var locales: [String]?; var slides: [Slide]?
            /// Nil when it has its slides from another set.
            var isPreview: Bool? { slides.map { store?.placement == nil && $0.contains { $0.duration != nil } } }
        }
        func isAsked(_ isPreview: Bool) -> Bool { isPreview ? selection.previews : selection.images }
        let sets = ((try? FileManager.default.contentsOfDirectory(atPath: project.screenshots.appending(path: "sets").path)) ?? [])
            .filter { $0.hasSuffix(".json") && !$0.hasPrefix(".") }.map { String($0.dropLast(5)) }.sorted().map { name in
                (name, (try? Data(contentsOf: project.screenshots.appending(path: "sets/\(name).json"))).flatMap { try? JSONDecoder().decode(Head.self, from: $0) })
            }
        let edited = project.lastEdit()
        var wanted: [Wanted] = []
        var filledBy: [String: String] = [:]
        for locale in project.config.locales where only?.contains(locale.id) ?? true {
            var bySlot: [String: [Layout]] = [:]
            for (set, head) in sets where head.map({ $0.store != nil && $0.locales?.contains(locale.id) ?? true && $0.isPreview.map(isAsked) ?? true }) ?? true {
                let folder = project.out.appending(path: "\(locale.id)/\(set)"), file = folder.appending(path: "layout.json")
                guard let layout = Layout.load(folder) else {
                    problems.append(MontraError(.missing, "the slides aren't drawn", file: "\(locale.id)/\(set)", fix: "Run montra compose."))
                    continue
                }
                // A set that isn't for a store.
                guard let destination = layout.store, isAsked(layout.video != nil && destination.placement == nil) else { continue }
                problems += Self.outdated(layout, drawn: file, edited)
                if let problem = Self.wrongSize(layout, destination, sizes) { problems.append(problem) }
                let limits = Self.videoLimits(layout)
                problems += limits.problems
                warnings += limits.warnings.filter { !warnings.contains($0) }
                bySlot[AppStore.slot(destination, isVideo: layout.video != nil), default: []].append(layout)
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

    /// Slides that can't go out as they are drawn.
    static func outdated(_ layout: Layout, drawn file: URL, _ edited: Date?) -> [MontraError] {
        var problems: [MontraError] = []
        if let edited, edited > (Project.modified(file) ?? .distantPast) {
            problems.append(MontraError(.checkFailed, "something in screenshots/, or a capture, changed after these slides were drawn",
                                        file: "\(layout.locale)/\(layout.set)", fix: "Run montra compose, and look at the slides again."))
        }
        if let broken = layout.slides.first(where: { !$0.problems.isEmpty }) {
            problems.append(MontraError(.checkFailed, "slide \(broken.id) failed a check", file: "\(layout.locale)/\(layout.set)", fix: "Run montra compose to see it, and fix it."))
        }
        return problems
    }

    /// Puts the sets that share a slot in one order.
    func merge(_ layouts: [Layout], _ slot: String, _ locale: String, _ problems: inout [MontraError]) throws -> [Wanted.Image] {
        var placed: [(position: Int, image: Wanted.Image)] = []
        problems += Self.orderProblems(layouts, slot, locale)
        for layout in layouts {
            if let video = layout.video {
                let path = "\(locale)/\(layout.set)/\(video.file)"
                guard let data = try? Data(contentsOf: project.out.appending(path: path), options: .alwaysMapped) else {
                    problems.append(MontraError(.missing, "the video isn't drawn", file: path, fix: "Run `montra video --sets \(layout.set) --locales \(locale)`."))
                    continue
                }
                if let problem = Self.tooBig(data.count, path) { problems.append(problem) }
                let poster = layout.store?.poster ?? min(AppStore.usualPoster, max(0, video.duration - 1 / Double(video.rate)))
                // Its file is another one each time it is written. One from an older version of montra doesn't say what was drawn.
                let checksum = video.drawn.map { String($0.prefix(32)) } ?? Self.md5(data)
                placed.append((layout.store?.order?.first ?? 1, .init(file: path, checksum: AppStore.videoKey(checksum: checksum, poster: poster), poster: poster, rate: video.rate)))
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

    static func md5(_ data: Data) -> String { Insecure.MD5.hash(data: data).map { String(format: "%02x", $0) }.joined() }

    private static func tooBig(_ bytes: Int, _ path: String) -> MontraError? {
        guard bytes > AppStore.videoBytes else { return nil }
        return MontraError(.checkFailed, "\(bytes / 1_048_576) MB, and the store takes \(AppStore.videoBytes / 1_048_576)", file: path, fix: "Make it shorter.")
    }

    /// The store's limits for a video, except its size. That it has 30 or 60 frames a second is checked where sets are read.
    static func videoLimits(_ layout: Layout) -> (problems: [MontraError], warnings: [String]) {
        guard let video = layout.video, let store = layout.store else { return ([], []) }
        var problems: [MontraError] = [], warnings: [String] = []
        let isPreview = store.placement == nil, name = store.placement.map { "\($0.rawValue) video" } ?? "preview"
        let file = "screenshots/sets/\(layout.set).json", long = String(format: "%.1f", video.duration), limits = AppStore.videoSeconds
        // Durations are sums, so they can be a hair off.
        if video.duration < limits.lowerBound - 0.001 || video.duration > limits.upperBound + 0.001 {
            problems.append(MontraError(.checkFailed, "the \(name) lasts \(long) seconds, and the store takes \(Int(limits.lowerBound)) to \(Int(limits.upperBound))", file: file, field: "slides",
                                        fix: "Change the slides' durations.\(isPreview ? " Apple's page asks for at least \(Int(AppStore.previewSecondsOnPage))." : "")"))
        } else if isPreview, video.duration < AppStore.previewSecondsOnPage - 0.001 {
            warnings.append("\(layout.set): the preview lasts \(long) seconds, and Apple's page asks for at least \(Int(AppStore.previewSecondsOnPage)). The store's own specs say \(Int(limits.lowerBound)), so it may be taken")
        }
        if isPreview, video.rate > AppStore.previewRate {
            problems.append(MontraError(.checkFailed, "\(video.rate) frames a second, and the store takes \(AppStore.previewRate) in a preview", file: file, field: "rate", fix: "Remove it."))
        }
        return (problems, warnings)
    }

    static func wrongSize(_ layout: Layout, _ destination: Layout.Destination, _ sizes: [String: Set<[Int]>]) -> MontraError? {
        let isVideo = layout.video != nil
        let creative = isVideo ? destination.placement.flatMap { AppStore.creativeVideoSizes[$0] } : nil
        let taken = creative ?? sizes[AppStore.slot(destination, isVideo: isVideo)] ?? [], file = "screenshots/sets/\(layout.set).json"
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
        let kind = !isVideo ? "" : creative == nil ? "a preview of " : "a video of "
        let all = taken.sorted { $0.lexicographicallyPrecedes($1) }.map { "\($0[0])x\($0[1])" }
        return MontraError(.checkFailed, "\(name) doesn't take \(kind)\(layout.canvas[0])x\(layout.canvas[1])", file: file, field: "canvas",
                           fix: creative != nil && all.count > 1 ? "Use \(all.last!), or a smaller 3:2 down to \(all.first!)." : "Use one of: \(all.joined(separator: ", ")).")
    }

    /// Whether the sets that share a slot fit in it, in one clear order.
    private static func orderProblems(_ layouts: [Layout], _ slot: String, _ locale: String) -> [MontraError] {
        var problems: [MontraError] = []
        let previews = AppStore.isPreviews(slot), limit = AppStore.limit(slot)
        /// A video is one, however many of its frames were drawn.
        func size(_ layout: Layout) -> Int { layout.video != nil ? 1 : layout.slides.count }
        let count = layouts.map(size).reduce(0, +)
        if count > limit, limit == 1, layouts.contains(where: { $0.video != nil }) {
            problems.append(MontraError(.checkFailed, "\(count) images and videos, and the store takes one or the other", file: "\(locale) \(slot)",
                                        fix: "Keep one. These go there: \(layouts.map(\.set).joined(separator: ", "))."))
        } else if count > limit {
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

    /// The store's limits, from the set and text files: nothing has to be drawn, and the store isn't asked. Of a video that
    /// is drawn it looks at how big the file is.
    public static func check(_ project: Project, commands: any CommandRunner = ProcessRunner()) -> (problems: [MontraError], warnings: [String]) {
        let files = SetFile.all(project), pages = project.config.pages ?? []
        let sets: [(Layout, [String]?)] = files.sorted { $0.key < $1.key }.filter { $1.store != nil }.map { ($1.layout($0, $1.store), $1.locales) }
        let texts = StoreText(project)
        var problems = texts.check(), warnings = texts.checkKeywords().warnings
        guard !sets.isEmpty || !pages.isEmpty else { return (problems, warnings) }
        for limits in sets.map({ videoLimits($0.0) }) { problems += limits.problems; warnings += limits.warnings }
        do {
            let sizes = try AppStore(app: "", version: "", commands: commands, folder: project.root).sizes()
            problems += sets.compactMap { wrongSize($0.0, $0.0.store!, sizes) }
            let onPages = pageProblems(pages, files, sizes)
            problems += onPages.problems.filter { !problems.contains($0) }
            warnings += onPages.warnings.filter { !warnings.contains($0) }
        } catch {
            problems += pageProblems(pages, files, nil).problems.filter { !problems.contains($0) }
            warnings.append("the slide sizes weren't compared with the store's: \((error as? MontraError)?.message ?? error.localizedDescription)") }
        let edited = project.lastEdit() ?? .distantPast
        for locale in project.config.locales {
            let mine = sets.filter { $0.1?.contains(locale.id) ?? true }.map(\.0)
            for set in mine.filter({ $0.video != nil }).map(\.set) {
                let path = "\(locale.id)/\(set)/\(set).mp4", folder = project.out.appending(path: "\(locale.id)/\(set)")
                // One from before the last edit is about to be drawn again.
                guard let bytes = (try? FileManager.default.attributesOfItem(atPath: project.out.appending(path: path).path))?[.size] as? Int,
                      Project.modified(folder.appending(path: "layout.json")) ?? .distantPast >= edited else { continue }
                if let problem = tooBig(bytes, path) { problems.append(problem) }
            }
            for (slot, layouts) in Dictionary(grouping: mine, by: { AppStore.slot($0.store!, isVideo: $0.video != nil) }).sorted(by: { $0.key < $1.key }) {
                problems += orderProblems(layouts, slot, locale.id).filter { new in !problems.contains { $0.message == new.message && $0.field == new.field } }
            }
        }
        return (problems, warnings)
    }

    private func compare(_ wanted: [Wanted], _ texts: [StoreText.Wanted], _ held: Held, _ videos: [String: AppStore.Video], _ only: Selection, _ result: inout UploadResult) {
        result.state = held.state
        let fits = held.isLive && only.fitsLive
        if let locked = held.locked, !fits, only.changesVersion {
            result.problems.append(MontraError(.checkFailed, "\(locked), so it can't be changed", field: "--version",
                                               fix: held.isLive ? "Use a version that is being prepared. This one only takes `--only promotionalText`."
                                                   : "Use a version that is being prepared, or take this one out of review."))
        }
        addLanguages(wanted, texts, held, only, isOnSale: fits, &result)
        for want in texts {
            let there = (want.language.map { held.texts?[$0]?[want.field.rawValue] } ?? held.copyright).map(StoreText.clean).flatMap { $0.isEmpty ? nil : $0 }
            if there == want.text { result.textsHeld += 1 }
            else { result.texts.append(.init(locale: want.language, field: want.field.rawValue, held: there, text: want.text)) }
        }
        if fits, !result.texts.isEmpty { result.warnings.append("version \(version) is on sale, so people see the new promotional text right away") }
        /// The first language that a file still to be sent goes to.
        var sending: [String: String] = [:]
        for want in wanted {
            let locale = want.locale(in: held)
            let there = locale?.images[want.slot] ?? []
            for image in there where image.state != "COMPLETE" || image.checksum == nil {
                result.problems.append(MontraError(.checkFailed, "\(image.file) is \(image.state) in the store", file: want.label,
                                                   fix: "Wait a few minutes if it is being processed. If it stays, run `asc \(want.placement == nil && want.page == nil ? "screenshots" : "asset-library placements") delete --id \(image.id) --confirm`."))
            }
            let new = want.images.map(\.checksum), old = there.map { $0.checksum ?? "" }
            // The store may hold the same image twice; only one is kept.
            var kept: [String] = [], deletes: [String] = []
            for (image, checksum) in zip(there, old) {
                if new.contains(checksum) && !kept.contains(checksum) { kept.append(checksum) } else { deletes.append(image.file) }
            }
            let images = want.images.map { image in
                let isHeld = kept.contains(image.checksum), progress = isHeld ? nil : videos[image.checksum]?.progress
                var made = UploadResult.Slot.Image(file: image.file, held: isHeld, poster: image.poster, processing: progress == .processing ? true : progress == .ready || want.isChoice && !isHeld ? false : nil)
                // Screenshots are sent for each language.
                if made.isUnsent, want.placement != nil || want.isPreviews {
                    if let first = sending[image.checksum] { made.sentWith = first } else { sending[image.checksum] = want.locale + (want.page.map { " on page \"\($0)\"" } ?? "") }
                }
                return made
            }
            result.slots.append(.init(locale: want.locale, page: want.page, deviceType: want.placement == nil ? AppStore.deviceType(want.slot) : nil, isPreviews: want.isPreviews, placement: want.placement,
                                      changesKind: want.placement != nil && there.contains { $0.isVideo != want.isVideo }, images: images,
                                      deletes: deletes, reorders: kept != new.filter(kept.contains)))
        }
        let missed = !only.changesVersion ? [] : held.languages.filter { name in !wanted.contains { $0.locale == name && $0.page == nil } && !texts.contains { $0.language == name } }.sorted()
        if !missed.isEmpty { result.warnings.append("not touched: \(missed.joined(separator: ", "))") }
    }

    /// Plans the languages that something is sent to and the store lacks, or says why they can't be added. The app's name and
    /// the version's texts have separate ones, and either can be there without the other.
    private func addLanguages(_ wanted: [Wanted], _ texts: [StoreText.Wanted], _ held: Held, _ only: Selection, isOnSale: Bool, _ result: inout UploadResult) {
        let images = Set(wanted.filter { $0.page == nil }.map(\.locale))
        var onSale: [String] = []
        for locale in project.config.locales {
            for language in StoreText.languages(locale) {
                let fields = Set(texts.filter { $0.language == language }.map(\.field))
                let isOfApp = fields.contains(where: \.belongsToApp), isOfVersion = images.contains(language) || fields.contains { !$0.belongsToApp }
                guard isOfApp || isOfVersion else { continue }
                let appLacks = held.ofApp?.contains(language) == false, versionLacks = !held.ofVersion.contains(language)
                // The store gives the version every new language of the app.
                let toVersion = versionLacks && (isOfVersion || appLacks), toApp = appLacks && (isOfApp || toVersion)
                guard toVersion || toApp else {
                    if appLacks { result.warnings.append("the app has no name in \(language), which the store asks for before review") }
                    continue
                }
                if let known = held.known, !known.contains(language) {
                    let near = known.filter { $0.prefix { $0 != "-" } == language.prefix { $0 != "-" } }.sorted()
                    result.problems.append(MontraError(.badConfig, "the store has no language \(language)", file: Project.configPath, field: "locales",
                                                       fix: "List the store's own codes in the locale's `store`\(near.isEmpty ? ", as `asc localizations supported-locales` shows them" : ", such as \(near.joined(separator: ", "))")."))
                    continue
                }
                if isOnSale { onSale.append(language); continue }
                if toApp, !fields.contains(.name) {
                    let isLeftOut = !only.fields.contains(.name)
                    result.problems.append(MontraError(.missing, "\(language) is new to the app, and the store needs a name for it", file: StoreText.path(locale.id), field: StoreText.Field.name.rawValue,
                                                       fix: isLeftOut ? "Send its name too, with `--only name,\(only.names.joined(separator: ","))` or without --only. --locales leaves the language out."
                                                           : "Write the name there, or in \(StoreText.path(language)). --locales leaves the language out."))
                }
                let asked: [StoreText.Field] = toVersion ? [.description, .keywords, .supportUrl] : []
                result.languages.append(.init(locale: language, app: toApp, version: toVersion, lacks: asked.filter { !fields.contains($0) }.map(\.rawValue)))
            }
        }
        // Known by its texts, or as one that was just added. Its images need an id that only that list has.
        for language in images.sorted() where held.ofVersion.contains(language) && held.locales?[language] == nil {
            result.problems.append(MontraError(.runFailed, "version \(version) has \(language), but the store doesn't list its images yet", fix: "Run it again in a few minutes. `--only text` doesn't wait for them."))
        }
        if !onSale.isEmpty {
            result.problems.append(MontraError(.checkFailed, "version \(version) is on sale, so it takes no new language: \(onSale.joined(separator: ", "))", field: "--version",
                                               fix: "Add it with the next version. Until then --locales leaves it out."))
        }
        result.warnings += result.languages.compactMap(Self.warning)
    }

    /// Sends the videos that the app's library doesn't have, each once however many languages show it. Returns their ids by key.
    private func send(videos: [Wanted], _ library: [String: AppStore.Video], _ store: AppStore) throws -> [String: String] {
        var ids: [String: String] = [:]
        let there = library.filter { if case .failed = $1.progress { false } else { true } }
        for (image, isPreview) in videos.flatMap({ want in want.images.map { ($0, want.isPreviews) } }) where there[image.checksum] == nil && ids[image.checksum] == nil {
            progress("send   \(image.file)")
            ids[image.checksum] = try store.temporary { folder in
                let file = folder.appending(path: AppStore.videoName(String(image.file.split(separator: "/")[1]), key: image.checksum))
                try FileManager.default.copyItem(at: project.out.appending(path: image.file), to: file)
                return try store.add(video: file, poster: AppStore.timeCode(image.poster ?? 0, rate: image.rate ?? 30), isPreview: isPreview)
            }
        }
        return ids
    }

    /// Puts the videos on their pages. A place changes only once the store has processed all of its videos, so that it
    /// never shows fewer than before for long.
    private func place(videos films: [Wanted], sent: [String: String], _ held: Held, there library: () throws -> [String: AppStore.Video], _ store: AppStore) throws {
        let name = films.allSatisfy(\.isPreviews) ? "preview" : "video"
        var left = films, waited = 0.0
        while !left.isEmpty {
            let videos = try library()
            for (key, id) in sent {
                // The library can still list one that failed before.
                guard let video = videos[key], case .failed = video.progress, let why = video.failures[id] else { continue }
                throw MontraError(.runFailed, "the store couldn't process a \(name): \(why)", file: films.flatMap(\.images).first { $0.checksum == key }?.file,
                                  fix: "Look at it under the app's media in App Store Connect. Running this again sends another copy.")
            }
            var waiting: [Wanted] = []
            for want in left {
                let locale = want.locale(in: held)!, there = locale.images[want.slot] ?? []
                guard want.images.allSatisfy({ image in there.contains { $0.checksum == image.checksum } || videos[image.checksum]?.progress == .ready }) else { waiting.append(want); continue }
                progress("place  \(want.label)")
                if let placement = want.placement {
                    guard let video = videos[want.images[0].checksum] else { continue }
                    try store.place(video.id, isVideo: true, placement, on: locale, insteadOf: there.first)
                    continue
                }
                try store.place(want.images.map { ($0.checksum, videos[$0.checksum]?.id) }, in: want.slot, on: locale, insteadOf: there)
            }
            left = waiting
            guard !left.isEmpty else { return }
            guard waited < Self.patience else {
                throw MontraError(.runFailed, "the store is still processing the \(name)s of \(left.map(\.locale).reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }.joined(separator: ", ")), so they aren't on the page yet", field: "\(name)s",
                                  fix: "Run the same command again later: it puts them on the page, and doesn't send them again. Apple says it can take up to 24 hours.")
            }
            if waited == 0 { progress("wait   the store is processing the \(name)s, which often takes 10 to 15 minutes") }
            else if waited.truncatingRemainder(dividingBy: 300) == 0 { progress("wait   \(Int(waited / 60)) minutes") }
            try pause(30)
            waited += 30
        }
    }
    /// How long to wait for the store to process videos, in seconds.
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
        try store.place(id, placement, on: locale, insteadOf: locale.images[placement.rawValue]?.first)
    }

    /// The file name without its number.
    static func slide(_ file: Substring) -> Substring { file.drop { $0.isNumber }.drop { $0 == "-" } }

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
