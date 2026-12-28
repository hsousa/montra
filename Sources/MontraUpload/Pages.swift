import Foundation
import MontraCore

/// What uploading needs to know of a set's file, with what it takes from the set it extends.
struct SetFile: Decodable {
    struct Slide: Decodable { var id: String; var duration, fade: Double? }
    var canvas: [Int], store: Layout.Destination?, locales: [String]?, rate: Int?, slides: [Slide]
    var isVideo: Bool { slides.contains { $0.duration != nil } }

    /// By name. One that can't be read is left out: it is reported where sets are read.
    static func all(_ project: Project) -> [String: SetFile] {
        let folder = project.screenshots.appending(path: "sets")
        func read(_ name: String) -> [String: Any]? {
            (try? Data(contentsOf: folder.appending(path: "\(name).json"))).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        }
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).filter { $0.hasSuffix(".json") && !$0.hasPrefix(".") }.map { String($0.dropLast(5)) }
        return names.reduce(into: [:]) { result, name in
            guard var root = read(name) else { return }
            if let base = root["extends"] as? String, var under = read(base) {
                under["store"] = nil
                root = under.merging(root) { $1 }
            }
            result[name] = (try? JSONSerialization.data(withJSONObject: root)).flatMap { try? JSONDecoder().decode(Self.self, from: $0) }
        }
    }

    /// As if it were drawn, for the checks that need no image.
    func layout(_ name: String, _ store: Layout.Destination?) -> Layout {
        Layout(set: name, locale: "", canvas: canvas, store: store, slides: slides.map { .init(id: $0.id, file: "", layers: [], problems: [], warnings: []) },
               video: isVideo ? .init(file: "", duration: slides.reduce(0) { $0 + ($1.duration ?? 0) - ($1.fade ?? 0) }, rate: rate ?? 30, recipe: "") : nil)
    }
}

/// Custom Product Pages. montra changes the images of pages that exist, in the languages they have, and never submits one.
extension Upload {
    static func sources(_ page: Config.Page) -> [(placement: Layout.Placement, name: String, slide: String?)] {
        [(Layout.Placement.header, page.header), (.search, page.search)].compactMap { placement, text in
            text.map(Config.Page.source).map { (placement, $0.set, $0.slide) }
        }
    }

    /// Where a set goes on a page. It needs no `store` for that, but if it has one, a video keeps its poster.
    private static func destination(_ placement: Layout.Placement, _ store: Layout.Destination?) -> Layout.Destination {
        .init(provider: "app-store", placement: placement, poster: store?.poster)
    }

    /// What is wrong with the pages, from the config and the sets alone. Without `sizes` those aren't compared.
    static func pageProblems(_ pages: [Config.Page], _ sets: [String: SetFile], _ sizes: [String: Set<[Int]>]?) -> (problems: [MontraError], warnings: [String]) {
        var problems: [MontraError] = [], warnings: [String] = []
        func add(_ found: [MontraError]) { problems += found.filter { !problems.contains($0) } }
        func bad(_ message: String, _ field: String, _ fix: String) { add([MontraError(.badConfig, message, file: Project.configPath, field: field, fix: fix)]) }
        let ids = sets.sorted { $0.key < $1.key }.filter { $1.store?.deviceType != nil && !$1.isVideo }.flatMap { $1.slides.map(\.id) }
        for (index, page) in pages.enumerated() {
            for id in page.slides ?? [] where !ids.contains(id) {
                bad("no slide \"\(id)\" for a device size in the store", "pages.\(index).slides", "Use some of: \(ids.reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }.joined(separator: ", ")).")
            }
            for (placement, name, slide) in sources(page) {
                let field = "pages.\(index).\(placement.rawValue)"
                guard let set = sets[name] else {
                    bad("no set \"\(name)\"", field, "Use one of: \(sets.keys.sorted().joined(separator: ", ")).")
                    continue
                }
                if let slide {
                    if set.isVideo { bad("\(name) is a video, and goes there whole", field, "Write \"\(name)\"."); continue }
                    if !set.slides.contains(where: { $0.id == slide }) { bad("no slide \"\(slide)\" in \(name)", field, "Use one of: \(set.slides.map(\.id).joined(separator: ", "))."); continue }
                } else if !set.isVideo, set.slides.count != 1 {
                    bad("\(name) has \(set.slides.count) slides, and one goes there", field, "Name it too, such as \"\(name)/\(set.slides.first?.id ?? "slide")\".")
                    continue
                }
                let layout = set.layout(name, destination(placement, set.store)), limits = videoLimits(layout)
                add((sizes.flatMap { wrongSize(layout, layout.store!, $0) }.map { [$0] } ?? []) + limits.problems)
                warnings += limits.warnings.filter { !warnings.contains($0) }
            }
        }
        return (problems, warnings)
    }

    /// What the pages should hold, in the languages that each has there.
    /// - sending: the version gets its images in this run, so a page shows those that are drawn. Otherwise what the version has.
    func wantedOnPages(_ pages: [Config.Page], _ sets: [String: SetFile], _ held: Held, names: [String], _ only: [String]?, _ sizes: [String: Set<[Int]>], sending: Bool, _ result: inout UploadResult) throws -> [Wanted] {
        var wanted: [Wanted] = []
        func add(_ problem: MontraError) { if !result.problems.contains(problem) { result.problems.append(problem) } }
        func warn(_ warning: String) { if !result.warnings.contains(warning) { result.warnings.append(warning) } }
        let faulty = Set(Self.pageProblems(pages, sets, nil).problems.compactMap(\.field))
        // What several languages and pages show is read once.
        var screenshots: [String: [String: [Choice]]] = [:], drawn: [String: [Wanted.Image]] = [:]
        for (index, page) in pages.enumerated() {
            guard let there = held.pages[page.name] else {
                add(MontraError(.missing, "App Store Connect has no page \"\(page.name)\"", file: Project.configPath, field: "pages.\(index).name",
                                fix: names.isEmpty ? "Create it there first." : "Create it there first, or use one of: \(names.joined(separator: ", "))."))
                continue
            }
            guard there.access != .locked else {
                warn("page \"\(page.name)\" is \(there.state), so it is left alone")
                continue
            }
            let mine = Set(project.config.locales.flatMap(StoreText.languages))
            guard there.locales.keys.contains(where: mine.contains) else {
                add(MontraError(.missing, "page \"\(page.name)\" has none of the project's languages", file: Project.configPath, field: "pages.\(index)",
                                fix: "Add one there, or list the right ones in the locale's `store`. It has: \(there.locales.keys.sorted().joined(separator: ", "))."))
                continue
            }
            let missed = there.locales.keys.filter { !mine.contains($0) }.sorted()
            if !missed.isEmpty { warn("not touched on page \"\(page.name)\": \(missed.joined(separator: ", "))") }
            for locale in project.config.locales where only?.contains(locale.id) ?? true {
                for language in StoreText.languages(locale) where there.locales[language] != nil {
                    if let slides = page.slides, !faulty.contains("pages.\(index).slides") {
                        if screenshots[locale.id] == nil { screenshots[locale.id] = choices(sets, locale.id) }
                        for (slot, all) in screenshots[locale.id]!.sorted(by: { $0.key < $1.key }) {
                            // A size shows the slides it has.
                            let chosen = slides.flatMap { id in all.filter { $0.id == id } }
                            guard !chosen.isEmpty else { continue }
                            guard AppStore.group(slot) != nil else {
                                add(MontraError(.badConfig, "montra can't put screenshots of \(slot) on a page", file: Project.configPath, field: "pages.\(index).slides", fix: "Only those of iPhones and iPads go there."))
                                continue
                            }
                            let has = held.locales?[language]?.images[slot] ?? []
                            let images = chosen.compactMap { choice -> Wanted.Image? in
                                // An older upload can have given it another name, and a version on sale has the slides of its time.
                                if let image = has.first(where: { $0.checksum != nil && $0.checksum == choice.checksum }) ?? (sending ? nil : has.first { Self.slide($0.file[...]) == choice.name }) {
                                    return .init(file: choice.file, checksum: image.id)
                                }
                                if sending { return .init(file: choice.file, checksum: "still to be sent: \(choice.file)") }
                                add(MontraError(.missing, "version \(version) has no slide \(choice.id) in the store, for page \"\(page.name)\"", file: "\(language) \(slot)",
                                                fix: "Upload the version's images first, or in the same run."))
                                return nil
                            }
                            wanted.append(Wanted(locale: language, slot: slot, images: images, page: page.name))
                        }
                    }
                    for (placement, name, slide) in Self.sources(page) where !faulty.contains("pages.\(index).\(placement.rawValue)") {
                        guard sets[name]?.locales?.contains(locale.id) ?? true else {
                            warn("page \"\(page.name)\" keeps its \(placement.rawValue) in \(language): \(name) isn't made in \(locale.id)")
                            continue
                        }
                        let key = "\(locale.id) \(placement.rawValue) \(name)/\(slide ?? "")"
                        if drawn[key] == nil {
                            var problems: [MontraError] = []
                            drawn[key] = try creative(name, slide, placement, locale.id, sizes, &problems)
                            problems.forEach(add)
                        }
                        if let images = drawn[key], !images.isEmpty { wanted.append(Wanted(locale: language, slot: placement.rawValue, images: images, page: page.name)) }
                    }
                }
            }
        }
        return wanted
    }

    /// A slide that a page can show.
    private struct Choice {
        var id, file: String
        /// Of its file in the store, without the position before it.
        var name: String
        /// Nil when it isn't drawn.
        var checksum: String?
        var position: Int
    }

    /// The version's slides in one language, by slot and in its order.
    private func choices(_ sets: [String: SetFile], _ locale: String) -> [String: [Choice]] {
        var slots: [String: [Choice]] = [:]
        for (name, set) in sets.sorted(by: { $0.key < $1.key }) where !set.isVideo && set.locales?.contains(locale) ?? true {
            guard let store = set.store, store.deviceType != nil else { continue }
            for (index, slide) in set.slides.enumerated() {
                let file = "\(locale)/\(name)/" + String(format: "%02d-%@.png", index + 1, slide.id), order = store.order ?? []
                slots[AppStore.slot(store, isVideo: false), default: []].append(.init(id: slide.id, file: file, name: "\(name)-\(slide.id).png",
                    checksum: (try? Data(contentsOf: project.out.appending(path: file))).map(Self.md5), position: index < order.count ? order[index] : index + 1))
            }
        }
        return slots.mapValues { $0.enumerated().sorted { ($0.element.position, $0.offset) < ($1.element.position, $1.offset) }.map(\.element) }
    }

    /// The image or video for a page's header or search place, held to the same checks as the version's own.
    private func creative(_ set: String, _ slide: String?, _ placement: Layout.Placement, _ locale: String, _ sizes: [String: Set<[Int]>], _ problems: inout [MontraError]) throws -> [Wanted.Image] {
        let folder = project.out.appending(path: "\(locale)/\(set)")
        guard var layout = Layout.load(folder) else {
            problems.append(MontraError(.missing, "the slides aren't drawn", file: "\(locale)/\(set)", fix: "Run montra compose."))
            return []
        }
        let store = Self.destination(placement, layout.store)
        layout.store = store
        // The rest of the set may be for other pages.
        if let slide { layout.slides.removeAll { $0.id != slide } }
        problems += Self.outdated(layout, drawn: folder.appending(path: "layout.json"), project.lastEdit())
        if let problem = Self.wrongSize(layout, store, sizes) { problems.append(problem) }
        problems += Self.videoLimits(layout).problems
        return try merge([layout], placement.rawValue, locale, &problems)
    }

    /// The store is expected to start a new version from the approved one. montra adds no language: its texts would be missing.
    static func checkVersion(ofPage name: String, _ before: Held, _ after: Held) throws {
        guard let old = before.pages[name], let new = after.pages[name], new.access == .open else {
            throw MontraError(.runFailed, "the new version of page \"\(name)\" doesn't show yet", fix: "Run it again in a few minutes.")
        }
        let lost = Set(old.locales.keys).subtracting(new.locales.keys).sorted()
        guard lost.isEmpty else {
            throw MontraError(.runFailed, "the store made a new version of page \"\(name)\" without \(lost.joined(separator: ", "))", fix: "Add the languages with their texts in App Store Connect, then run it again.")
        }
    }
}
