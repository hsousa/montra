import Foundation
import MontraCore

public struct CheckResult: Encodable, Sendable {
    public var sets: [String] = []
    /// Slides looked at, over all locales.
    public var slides = 0
    public var warnings: [String] = []
    public var problems: [MontraError] = []
    public init() {}
    public mutating func add(_ error: any Error) {
        let error = error as? MontraError ?? MontraError(.checkFailed, error.localizedDescription, fix: "Correct it.")
        if !problems.contains(error) { problems.append(error) } // A set is read once per locale.
    }
}

extension Compose {
    /// Everything that can be wrong before there are captures. Finds all of it, not only the first.
    public func check(sets: [String]? = nil, locales: [String]? = nil) throws -> CheckResult {
        try known(sets: sets, locales: locales)
        var result = CheckResult()
        let all = project.config.locales.map(\.id), frameNames = Set(frames.names() + ["simple"])
        result.sets = self.sets().filter { sets?.contains($0) ?? true }
        for locale in all where locales?.contains(locale) ?? true {
            var copy: Copy?
            for name in result.sets {
                let set: SlideSet
                do { set = try SlideSet.load(project.screenshots.appending(path: "sets/\(name).json"), locale: locale, locales: all) }
                catch { result.add(error); continue }
                guard set.locales?.contains(locale) ?? true else { continue }
                if copy == nil {
                    do { copy = try Copy.load(project, locale: locale) } catch { result.add(error); copy = Copy.unreadable }
                }
                for (index, slide) in set.slides.enumerated() {
                    result.slides += 1
                    check(slide.layers, "slides.\(index).layers", set, name, slide.id, locale, copy!, frameNames, &result)
                }
            }
        }
        return result
    }

    private func check(_ layers: [Layer], _ path: String, _ set: SlideSet, _ name: String, _ slide: String, _ locale: String,
                       _ copy: Copy, _ frameNames: Set<String>, _ result: inout CheckResult) {
        for (index, layer) in layers.enumerated() {
            let field = "\(path).\(index)", file = "screenshots/sets/\(name).json"
            do {
                switch layer.type {
                case .text: _ = try copy.text(set: name, slide: slide, key: layer.copy)
                case .image:
                    let src = layer.source(locale)
                    if !FileManager.default.fileExists(atPath: project.screenshots.appending(path: src).path) { throw MontraError.noImage(src, field) }
                case .capture, .device:
                    let device = try target(layer, set, file: file, field: field)
                    if let source = project.file(layer.screen!, locale: locale, device: device, appearance: appearance(layer, set)),
                       !FileManager.default.fileExists(atPath: project.root.appending(path: source).path) {
                        throw MontraError(.missing, "no such file, for screen \(layer.screen!)", file: source, field: "\(file): \(field)", fix: "Add it, or correct screens.\(layer.screen!).file.")
                    }
                    if layer.type == .device, let frame = layer.frame ?? project.config.devices[device]?.frame, !frameNames.contains(frame) {
                        throw Frames.missing(frame, layer.frame == nil ? (Project.configPath, "devices.\(device).frame") : (file, "\(field).frame"))
                    }
                case .shape, .group: break
                }
            } catch { result.add(error) }
            check(layer.layers ?? [], field + ".layers", set, name, slide, locale, copy, frameNames, &result)
        }
    }

    /// The device whose captures a layer shows, once it and the screen are known to exist.
    func target(_ layer: Layer, _ set: SlideSet, file: String, field: String) throws -> String {
        let device = layer.device ?? set.device
        for (value, all, name) in [(device, Array(project.config.devices.keys), "device"), (layer.screen!, Array(project.config.screens.keys), "screen")]
        where !all.contains(value) {
            throw MontraError(.badConfig, "no \(name) \"\(value)\" in montra.json", file: file, field: "\(field).\(name)",
                              fix: "Use one of: \(all.sorted().joined(separator: ", ")).")
        }
        return device
    }

    func appearance(_ layer: Layer, _ set: SlideSet) -> Config.Appearance {
        layer.appearance ?? set.appearance ?? project.config.appearances?.first ?? .light
    }

    /// Where a layer's capture is, in a locale's folder of `raw/`.
    func place(_ layer: Layer, _ set: SlideSet) -> String {
        "\(layer.device ?? set.device)/\(appearance(layer, set).rawValue)/\(layer.screen!).png"
    }

    /// The captures the slides show, as paths in `raw/`; nil when there are no slides yet.
    public func captures(sets: [String]? = nil, locales: [String]? = nil) throws -> Set<String>? {
        guard !self.sets().isEmpty else { return nil }
        try known(sets: sets, locales: locales)
        let all = project.config.locales.map(\.id)
        var found: Set<String> = []
        for name in self.sets() where sets?.contains(name) ?? true {
            for locale in all where locales?.contains(locale) ?? true {
                let set = try SlideSet.load(project.screenshots.appending(path: "sets/\(name).json"), locale: locale, locales: all)
                guard set.locales?.contains(locale) ?? true else { continue }
                func look(_ layers: [Layer]) {
                    for layer in layers {
                        if layer.screen != nil, layer.type == .capture || layer.type == .device { found.insert("\(locale)/\(place(layer, set))") }
                        look(layer.layers ?? [])
                    }
                }
                set.slides.forEach { look($0.layers) }
            }
        }
        return found
    }

    func known(sets: [String]?, locales: [String]?) throws {
        let available = self.sets()
        guard !available.isEmpty else {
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
    func source(_ locale: String) -> String { src!.replacing("{locale}", with: locale) }
}

extension MontraError {
    static func noImage(_ src: String, _ field: String) -> MontraError {
        MontraError(.missing, "no such image", file: "screenshots/\(src)", field: "\(field).src", fix: "Add it, or correct the path.")
    }
}
