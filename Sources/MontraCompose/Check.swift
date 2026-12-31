import Foundation
import MontraCore

public struct CheckResult: Encodable, Sendable {
    public var sets: [String] = []
    /// Slides looked at, over all locales.
    public var slides = 0
    public var warnings: [String] = []
    public var problems: [MontraError] = []
    /// What montra could do here besides. Nothing is wrong.
    public var hints: [String] = []
    public init() {}
    public mutating func add(_ error: any Error) {
        let error = error as? MontraError ?? MontraError(.checkFailed, error.localizedDescription, fix: "Correct it.")
        if !problems.contains(error) { problems.append(error) } // A set is read once per locale.
    }
}

extension Compose {
    /// Everything that can be wrong before there are captures. Finds all of it, not only the first.
    /// - needsSlides: refuses a project without a set. Asking for some sets always needs them.
    public func check(sets: [String]? = nil, locales: [String]? = nil, needsSlides: Bool = true) throws -> CheckResult {
        try known(sets: sets, locales: locales, needsSlides: needsSlides || sets != nil)
        var result = CheckResult()
        let all = project.config.locales.map(\.id), frameNames = Set(frames.names() + ["simple"])
        let screens = self.screens(), models = Models(self.models)
        result.sets = self.sets().filter { sets?.contains($0) ?? true }
        for locale in all where locales?.contains(locale) ?? true {
            var copy: Copy?
            for name in result.sets {
                var set: SlideSet
                do { set = try SlideSet.load(project.screenshots.appending(path: "sets/\(name).json"), locale: locale, locales: all) { result.add($0) } }
                catch {
                    result.add(error)
                    let note = "the slides of \(name) weren't checked, because the set can't be read"
                    if !result.warnings.contains(note) { result.warnings.append(note) }
                    continue
                }
                guard set.locales?.contains(locale) ?? true else { continue }
                set = try moved(set, name) { result.add($0) }
                for warning in set.videoWarnings.map({ "\(name): \($0)" }) where !result.warnings.contains(warning) { result.warnings.append(warning) }
                if let music = set.music { do { _ = try self.music(music, name) } catch { result.add(error) } }
                if copy == nil {
                    do { copy = try Copy.load(project, locale: locale) } catch { result.add(error); copy = Copy.unreadable }
                }
                for (index, slide) in set.slides.enumerated() {
                    result.slides += 1
                    check(slide.layers, "slides.\(index).layers", set, name, slide.id, locale, copy!, frameNames, models, screens, &result)
                }
            }
        }
        // They belong to no set.
        guard sets == nil else { return result }
        let manifest = RawManifest.load(from: project.raw), captured = manifest?.stills ?? []
        for (name, export) in (project.config.exports ?? [:]).sorted(by: { $0.key < $1.key }) where export.model != nil {
            // A recording isn't on every device.
            for device in Set(exports().filter { $0.name == name }.map(\.device)).sorted() {
                do { _ = try models.get(export.layer, for: captured.first { $0.device == device }.map { [$0.width, $0.height] }, file: Project.configPath, field: "exports.\(name)") }
                catch { result.add(error) }
            }
            guard export.motion != nil else { continue }
            for item in exports() where item.name == name && locales?.contains(item.locale) ?? true {
                let entry = manifest?.images.first { $0.path == item.capture }
                // What is wrong with the model is said above.
                guard let device = try? models.get(export.layer, for: entry.map { [$0.width, $0.height] }, file: Project.configPath, field: "") else { continue }
                let layer = try moving(item, height: models.front(export.model!, device.stand).height(export.width!), seconds: entry?.recording?.duration, report: { result.add($0) })
                if let recording = entry?.recording, let warning = Self.seam(item, layer, recording.duration), !result.warnings.contains(warning) { result.warnings.append(warning) }
            }
        }
        return result
    }

    private func check(_ layers: [Layer], _ path: String, _ set: SlideSet, _ name: String, _ slide: String, _ locale: String,
                       _ copy: Copy, _ frameNames: Set<String>, _ models: Models, _ screens: (String, String) -> String?, _ result: inout CheckResult) {
        for (index, layer) in layers.enumerated() {
            let field = "\(path).\(index)", file = "screenshots/sets/\(name).json"
            do {
                switch layer.type {
                case .text: _ = try copy.text(set: name, extends: set.extends, slide: slide, key: layer.copy)
                case .image:
                    let src = layer.source(locale)
                    if !FileManager.default.fileExists(atPath: project.screenshots.appending(path: src).path) { throw MontraError.noImage(layer, locale, field) }
                    try LFS.check(project.screenshots.appending(path: src), as: "screenshots/\(src)", field: "\(field).src")
                case .capture, .device, .model:
                    let device = try target(layer, set, locale: locale, file: file, field: field)
                    if let source = project.file(layer.screen!, locale: locale, device: device, appearance: appearance(layer, set)) {
                        let own = project.root.appending(path: source)
                        guard FileManager.default.fileExists(atPath: own.path) else {
                            throw MontraError(.missing, "no such file, for screen \(layer.screen!)", file: source, field: "\(file): \(field)", fix: "Add it, or correct screens.\(layer.screen!).file.")
                        }
                        try LFS.check(own, as: source, field: "\(file): \(field)")
                    }
                    if let path = project.config.screens[layer.screen!]?.home?.wallpaper {
                        let wallpaper = Project.fill(path, locale: locale, device: device, appearance: appearance(layer, set))
                        try LFS.check(project.root.appending(path: wallpaper), as: wallpaper, field: "screens.\(layer.screen!).home.wallpaper")
                    }
                    if layer.type == .device, let frame = layer.frame ?? project.config.devices[device]?.frame, !frameNames.contains(frame) {
                        throw Frames.missing(frame, layer.frame == nil ? (Project.configPath, "devices.\(device).frame") : (file, "\(field).frame"))
                    }
                    if layer.type == .device, let frame = layer.frame ?? project.config.devices[device]?.frame, frame != "simple" {
                        try LFS.check(frames.file(frame), as: frames.file(frame).path, field: "\(file): \(field).frame")
                    }
                    if layer.type == .device, let frame = layer.frame ?? project.config.devices[device]?.frame, let wrong = screens(frame, device) {
                        let own = layer.frame == nil
                        throw MontraError(.badConfig, wrong, file: own ? Project.configPath : file, field: own ? "devices.\(device).frame" : "\(field).frame",
                                          fix: "Use the frame of the device it is captured on; `montra frames list` shows their sizes.")
                    }
                    if layer.type == .model {
                        let captured = RawManifest.load(from: project.raw)?.stills.first { $0.device == device }.map { [$0.width, $0.height] }
                        _ = try models.get(layer, for: captured, file: file, field: field)
                    }
                case .symbol: _ = try SymbolArt(layer, file, field)
                case .shape, .group: break
                }
            } catch { result.add(error) }
            check(layer.layers ?? [], field + ".layers", set, name, slide, locale, copy, frameNames, models, screens, &result)
        }
    }

    /// Tells what is wrong with a frame for a device, going by the captures there are: before the first, nothing is known.
    private func screens() -> (_ frame: String, _ device: String) -> String? {
        let images = RawManifest.load(from: project.raw)?.stills ?? []
        var measured: [String: Frame?] = [:]
        return { name, device in
            guard name != "simple" else { return nil }
            if measured[name] == nil { measured[name] = .some((try? Data(contentsOf: frames.file(name))).flatMap(Picture.load).flatMap { Frame($0) }) }
            guard let frame = measured[name] ?? nil else { return "\"\(name)\" isn't a device frame: it has to be transparent around the device and where the screen goes" }
            let captured = images.first { $0.device == device }.map { [[$0.width, $0.height]] }
            guard let sizes = captured ?? self.sizes[device], !sizes.isEmpty else { return nil }
            guard !sizes.contains(where: { frame.fits($0[0], $0[1]) || frame.fits($0[1], $0[0]) }) else { return nil }
            return "the frame \"\(name)\" is for \(frame.screen[0])x\(frame.screen[1]) screens, and \(device) has \(sizes.map { "\($0[0])x\($0[1])" }.joined(separator: " and "))"
        }
    }

    /// The device whose captures a layer shows, once it and the screen are known to exist.
    func target(_ layer: Layer, _ set: SlideSet, locale: String, file: String, field: String) throws -> String {
        let device = layer.device ?? set.device
        for (value, all, name) in [(device, Array(project.config.devices.keys), "device"), (layer.screen!, Array(project.config.screens.keys), "screen")]
        where !all.contains(value) {
            throw MontraError(.badConfig, "no \(name) \"\(value)\" in montra.json", file: file, field: "\(field).\(name)",
                              fix: "Use one of: \(all.sorted().joined(separator: ", ")).")
        }
        guard let taken = project.config.takes(layer.screen!) else {
            for (value, name) in [(layer.from != nil, "from"), (layer.volume != nil, "volume"), (layer.taps != nil, "taps")] where value {
                throw MontraError(.badConfig, "\"\(layer.screen!)\" is an image, not a recording", file: file, field: "\(field).\(name)", fix: "Remove it, or show a screen with \"record\".")
            }
            return device
        }
        guard set.isVideo else {
            throw MontraError(.badConfig, "\"\(layer.screen!)\" is a recording, and these slides are images", file: file, field: "\(field).screen",
                              fix: "Give every slide a \"duration\" for a video, or add a screen with the same arguments and steps, and no \"record\". An export can write the recording too.")
        }
        guard layer.part == nil else { throw MontraError(.badConfig, "a recording has no parts", file: file, field: "\(field).part", fix: "Use \"crop\".") }
        for (value, all, list) in [(locale, taken.locales, "locales"), (device, taken.devices, "devices"), (appearance(layer, set).rawValue, taken.appearances.map(\.rawValue), "appearances")] where !all.contains(value) {
            throw MontraError(.badConfig, "\"\(layer.screen!)\" isn't recorded in \"\(value)\"", file: file, field: "\(field).screen", fix: "Add it to screens.\(layer.screen!).\(list) in \(Project.configPath).")
        }
        return device
    }

    func appearance(_ layer: Layer, _ set: SlideSet) -> Config.Appearance {
        layer.appearance ?? set.appearance ?? project.config.appearances?.first ?? .light
    }

    /// The file with a video's music.
    func music(_ music: SlideSet.Music, _ name: String) throws -> URL {
        let file = project.screenshots.appending(path: music.src)
        guard FileManager.default.fileExists(atPath: file.path) else {
            throw MontraError(.missing, "no such file", file: "screenshots/\(music.src)", field: "screenshots/sets/\(name).json: music.src", fix: "Add it, or correct the path.")
        }
        try LFS.check(file, as: "screenshots/\(music.src)", field: "screenshots/sets/\(name).json: music.src")
        return file
    }

    /// Where a layer's capture is, in a locale's folder of `raw/`.
    func place(_ layer: Layer, _ set: SlideSet) -> String {
        "\(layer.device ?? set.device)/\(appearance(layer, set).rawValue)/\(layer.screen!).\(project.config.screens[layer.screen!]?.record == nil ? "png" : "mp4")"
    }

    /// The captures the slides show, as paths in `raw/`; nil when there are no slides yet.
    public func captures(sets: [String]? = nil, locales: [String]? = nil) throws -> Set<String>? {
        let all = project.config.locales.map(\.id)
        // Exports belong to no set, so asking for some sets leaves them out.
        var found = Set(sets == nil ? exports().filter { locales?.contains($0.locale) ?? true }.map(\.capture) : [])
        guard !self.sets().isEmpty else { return found.isEmpty ? nil : found }
        try known(sets: sets, locales: locales)
        for name in self.sets() where sets?.contains(name) ?? true {
            for locale in all where locales?.contains(locale) ?? true {
                let set = try SlideSet.load(project.screenshots.appending(path: "sets/\(name).json"), locale: locale, locales: all)
                guard set.locales?.contains(locale) ?? true else { continue }
                func look(_ layers: [Layer]) {
                    for layer in layers {
                        if layer.screen != nil, layer.showsScreen { found.insert("\(locale)/\(place(layer, set))") }
                        look(layer.layers ?? [])
                    }
                }
                set.slides.forEach { look($0.layers) }
            }
        }
        return found
    }

    func known(sets: [String]?, locales: [String]?, needsSlides: Bool = true) throws {
        let available = self.sets()
        guard !available.isEmpty || !needsSlides else {
            throw MontraError(.missing, "no slides yet", file: "screenshots/sets", fix: "Add a set; schema/set.schema.json describes it.")
        }
        for (wanted, all, option) in [(sets, available, "sets"), (locales, project.config.locales.map(\.id), "locales")] {
            if let unknown = wanted?.first(where: { !all.contains($0) }) {
                throw MontraError(.badConfig, "no \"\(unknown)\" in the project", field: "--\(option)", fix: "Use one of: \(all.joined(separator: ", ")).")
            }
        }
    }
}

extension Layer {
    var showsScreen: Bool { type == .capture || type == .device || type == .model }
    func source(_ locale: String) -> String { src!.replacing("{locale}", with: locale) }
}

extension MontraError {
    static func noImage(_ layer: Layer, _ locale: String, _ field: String) -> MontraError {
        MontraError(.missing, "no such image", file: "screenshots/\(layer.source(locale))", field: "\(field).src",
                    fix: "Add it, or correct the path." + (layer.src!.contains("{locale}") ? " If \(locale) has no slides, \(leaveOut(locale))." : ""))
    }

    /// How a language that has only the listing's texts goes without slides.
    static func leaveOut(_ locale: String) -> String { "list the languages that do in the `locales` of the set, without \(locale). --locales leaves it out of one run only" }
}
