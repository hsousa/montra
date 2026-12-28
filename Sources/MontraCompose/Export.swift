import CoreGraphics
import Foundation
import ImageIO
import MontraCore

public struct ExportResult: Encodable, Sendable {
    /// Relative to the project folder.
    public var written: [String] = []
    /// Already there, and the same.
    public var unchanged = 0
    public var warnings: [String] = []
    public var problems: [MontraError] = []
}

extension MontraError {
    static func noPart(_ part: String, in image: RawManifest.Image, of config: Config, file: String, field: String) -> MontraError {
        let isHome = config.screens[image.screen]?.home != nil
        if image.parts?[part]?.isEmpty == true {
            if isHome {
                return MontraError(.missing, "the widget \"\(part)\" isn't entirely on the Home Screen in \(image.path)", file: file, field: field,
                                   fix: "Move it up in screens.\(image.screen).home.items, or give it a Home Screen of its own. Then capture it again.")
            }
            return MontraError(.missing, "the part \"\(part)\" isn't entirely on the screen in \(image.path)", file: file, field: field,
                               fix: "Scroll to it first, with a scrollTo step of screens.\(image.screen) or in the app's test, or give it a screen of its own. Then capture it again.")
        }
        let known = (image.parts ?? [:]).filter { !$0.value.isEmpty }.keys.sorted()
        return MontraError(.missing, "\(image.path) has no part \"\(part)\"", file: file, field: field,
                           fix: known.isEmpty ? isHome ? "Give the widget that \"name\" in screens.\(image.screen).home.items, then capture it again." : "Add it to screens.\(image.screen).parts in \(Project.configPath), then capture it again."
                               : "Use one of: \(known.joined(separator: ", ")).")
    }
}

/// Writes captures under the names the config's `exports` give them.
extension Compose {
    struct Exported { var name, locale, capture, to: String; var poster: String?; var export: Config.Export; var device: String }

    func exports() -> [Exported] {
        let config = project.config
        var found: [Exported] = []
        for (name, export) in (config.exports ?? [:]).sorted(by: { $0.key < $1.key }) {
            for locale in export.locales ?? config.locales.map(\.id) {
                for device in export.devices ?? config.devices.keys.sorted() {
                    for appearance in export.appearances ?? config.appearances ?? [.light] {
                        for screen in export.screens where config.takes(screen, locale: locale, device: device, appearance: appearance) {
                            func fill(_ path: String) -> String { Project.fill(path, locale: locale, device: device, appearance: appearance).replacing("{screen}", with: screen) }
                            let to = fill(export.to)
                            found.append(Exported(name: name, locale: locale, capture: "\(locale)/\(device)/\(appearance.rawValue)/\(screen).\(config.screens[screen]?.record == nil ? "png" : "mp4")",
                                                  to: to, poster: export.poster.map(fill), export: export, device: device))
                        }
                    }
                }
            }
        }
        return found
    }

    /// - names: `nil` means every export.
    public func export(_ names: [String]? = nil, locales: [String]? = nil) throws -> ExportResult {
        let all = project.config.exports ?? [:]
        guard !all.isEmpty else {
            throw MontraError(.badConfig, "nothing to export", file: Project.configPath, field: "exports", fix: "Add an export; `montra schema config` describes it.")
        }
        for (wanted, known, field) in [(names, Array(all.keys), "exports"), (locales, project.config.locales.map(\.id), "--locales")] {
            if let unknown = wanted?.first(where: { !known.contains($0) }) {
                throw MontraError(.badConfig, "no \"\(unknown)\" in the project", field: field, fix: "Use some of: \(known.sorted().joined(separator: ", ")).")
            }
        }
        let captures = Dictionary((RawManifest.load(from: project.raw)?.images ?? []).map { ($0.path, $0) }) { $1 }
        let frames = Frames(self.frames), models = Models(self.models), tool = try Self.tool()
        var opened: Studio?
        func studio() throws -> Studio {
            if let opened { return opened }
            opened = try Studio.open()
            return opened!
        }
        var result = ExportResult(), places: [String: String] = [:]
        for item in exports() where (names?.contains(item.name) ?? true) && (locales?.contains(item.locale) ?? true) {
            let field = "exports.\(item.name)"
            do {
                // Two exports, or a name that differs only in a way the disk doesn't see.
                for (path, place) in [(item.to, "to"), (item.poster, "poster")] {
                    if let path, let other = places.updateValue(field, forKey: path.lowercased()) {
                        throw MontraError(.badConfig, "\(path) is written twice, also by \(other)", file: Project.configPath, field: "\(field).\(place)", fix: "Give each its own name.")
                    }
                }
                guard let entry = captures[item.capture], let data = try? Data(contentsOf: project.raw.appending(path: item.capture)) else {
                    throw MontraError(.missing, "not captured yet: \(item.capture)", file: Project.configPath, field: field, fix: "Run `montra capture`.")
                }
                if let warning = item.export.part.flatMap({ entry.warning(ofPart: $0) }) { result.warnings.append("\(item.to): \(warning)") }
                let made: [(path: String, data: Data)]
                if let recording = entry.recording, item.export.sound == true, recording.sound == nil {
                    result.warnings.append("\(item.to) is silent: \(entry.path) was recorded without sound. Only what the app plays with AVAudioEngine is recorded, not AVAudioPlayer or system sounds")
                }
                if let recording = entry.recording {
                    made = item.export.isClip ? try clip(item, entry, recording, field, frames, models, tool, studio) { result.warnings.append($0) } : try video(item, entry, recording, data, tool)
                } else {
                    made = [(item.to, item.export.model == nil ? try png(item.export, entry, data, device: item.device, field: field, frames)
                        : try stood(item, entry, data, field, models, tool, studio))]
                }
                for (path, data) in made {
                    let file = project.root.appending(path: path)
                    if (try? Data(contentsOf: file, options: .alwaysMapped)) == data { result.unchanged += 1; continue }
                    try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try data.write(to: file, options: .atomic)
                    result.written.append(path)
                }
            } catch { result.problems.append(error as? MontraError ?? MontraError(.runFailed, error.localizedDescription, file: item.to, fix: "Check that it can be written.")) }
        }
        return result
    }

    /// A recording as it is, or with its sound or dots, which takes seconds, so the store keeps it. And its first frame.
    private func video(_ item: Exported, _ entry: RawManifest.Image, _ recording: RawManifest.Recording, _ data: Data, _ tool: String) throws -> [(path: String, data: Data)] {
        let dots = item.export.taps == true && !recording.taps.isEmpty ? TapDots(taps: recording.taps, scale: recording.scale) : nil
        let sound = item.export.sound == true ? recording.sound.map { project.raw.appending(path: $0) } : nil
        let folder = FileManager.default.temporaryDirectory.appending(path: "montra-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        var made = data
        if dots != nil || sound != nil {
            let heard = try sound.map { Fingerprint.of(try Data(contentsOf: $0)) } ?? ""
            let recipe = Fingerprint.of(Data([tool, "video", entry.sha256, heard, dots == nil ? "" : String(decoding: try JSON.encoder().encode(recording.taps), as: UTF8.self)].joined(separator: "\n").utf8))
            if let earlier = store.recall(recipe, as: String.self) { made = try store.read(earlier.sha256) } else {
                let file = folder.appending(path: "made.mp4"), rate = Double(Movie.rate)
                try Movie(project.raw.appending(path: entry.path)).write(to: file, moments: (0..<Int((recording.duration * rate).rounded())).map { Double($0) / rate }, sound: sound,
                                                                         draws: { dots?.shows(at: Double($0) / rate) ?? false }) { dots?.draw(on: $1, at: Double($0) / rate) }
                made = try Data(contentsOf: file)
                try store.remember(recipe, sha256: try store.add(made), details: item.to)
                progress("done   \(item.to)")
            }
        }
        guard let poster = item.poster else { return [(item.to, made)] }
        let file = folder.appending(path: "poster.mp4")
        try made.write(to: file)
        guard let first = Picture.png(try Movie(file).image(at: 0)) else { throw MontraError(.runFailed, "\(entry.path) could not be drawn", fix: "Record it again.") }
        return [(item.to, made), (poster, first)]
    }

    private func png(_ asked: Config.Export, _ entry: RawManifest.Image, _ data: Data, device: String, field: String, _ frames: Frames) throws -> Data {
        var export = asked
        if export.frame == nil, export.part == nil, export.radius == nil { return data }
        let failed = MontraError(.runFailed, "\(entry.path) could not be drawn", fix: "Capture it again.")
        guard var image = Picture.load(data) else { throw failed }
        if let part = export.part {
            guard let box = entry.parts?[part], box.count == 4 else { throw MontraError.noPart(part, in: entry, of: project.config, file: Project.configPath, field: "\(field).part") }
            let element = CGRect(x: box[0], y: box[1], width: box[2], height: box[3])
            guard let cropped = image.cropping(to: try room(around: element, export.margin, part, in: entry, field)) else { throw failed }
            image = cropped
            if export.radius == .own {
                guard let radius = entry.radii?[part] else {
                    throw MontraError(.badConfig, "only a widget of a Home Screen says what its corners are, and \"\(part)\" in \(entry.path) doesn't", file: Project.configPath, field: "\(field).radius",
                                      fix: "Write a number: the radius in the app's code, times the pixels in a point.")
                }
                (export.radius, export.corners) = (.pixels(radius), export.corners ?? .continuous)
            }
        }
        guard let data = Picture.png(try dress(image, export, device: device, field: field, frames, cleans: true)) else { throw failed }
        return data
    }

    /// The part with its margin, which has to be on the capture: there is nothing to draw beyond it.
    private func room(around box: CGRect, _ margin: Config.Export.Margin?, _ part: String, in image: RawManifest.Image, _ field: String) throws -> CGRect {
        guard let margin else { return box }
        let there = ["top": box.minY, "left": box.minX, "bottom": Double(image.height) - box.maxY, "right": Double(image.width) - box.maxX]
        let short = margin.sides.filter { Double($0.pixels) > there[$0.name]! }
        guard short.isEmpty else {
            throw MontraError(.badConfig, "the margin of \"\(part)\" goes past the \(short.map(\.name).joined(separator: " and the ")) of \(image.path)", file: Project.configPath, field: "\(field).margin",
                              fix: "There \(short.count == 1 ? "is" : "are") \(short.map { "\(Int(there[$0.name]!)) pixels at the \($0.name)" }.joined(separator: " and ")): ask for no more, or scroll the part further in.")
        }
        let sides = Dictionary(uniqueKeysWithValues: margin.sides.map { ($0.name, Double($0.pixels)) })
        return CGRect(x: box.minX - sides["left"]!, y: box.minY - sides["top"]!, width: box.width + sides["left"]! + sides["right"]!, height: box.height + sides["top"]! + sides["bottom"]!)
    }

    func frame(_ wanted: String, for size: [Int], device: String, field: String, _ frames: Frames) throws -> (frame: Frame, fingerprint: String) {
        try frames.get(wanted == "own" ? project.config.devices[device]?.frame ?? "simple" : wanted, for: size, edge: nil, radius: nil, at: (Project.configPath, "\(field).frame"))
    }

    /// In its frame, or with its round corners.
    /// - cleans: takes what is behind an element out of the edge of its continuous corners.
    func dress(_ image: CGImage, _ export: Config.Export, device: String, field: String, _ frames: Frames, cleans: Bool = false) throws -> CGImage {
        let failed = MontraError(.runFailed, "the picture could not be drawn", fix: "Free some memory, then run it again.")
        if let wanted = export.frame {
            guard let framed = try frame(wanted, for: [image.width, image.height], device: device, field: field, frames).frame.around(image) else { throw failed }
            return framed
        } else if case .pixels(let radius)? = export.radius {
            let size = CGRect(x: 0, y: 0, width: image.width, height: image.height), corners = export.corners ?? .circular
            if cleans, corners == .continuous {
                guard let cut = Cutout.make(image, corners.outline(size, radius * Cutout.tighter)) else { throw failed }
                return cut
            }
            guard let cut = Picture.make(image.width, image.height, { context in
                context.addPath(corners.outline(size, radius))
                context.clip()
                context.draw(image, in: size)
            }) else { throw failed }
            return cut
        }
        return image
    }

    /// The capture on a 3D device. It takes seconds, so the store keeps it, as it does a slide.
    private func stood(_ item: Exported, _ entry: RawManifest.Image, _ data: Data, _ field: String, _ models: Models, _ tool: String, _ studio: () throws -> Studio) throws -> Data {
        let layer = item.export.layer
        let (model, stand) = try models.get(layer, for: [entry.width, entry.height], file: Project.configPath, field: field)
        // Apple changes how RealityKit draws now and then.
        let recipe = Fingerprint.of(Data([tool, "export", String(decoding: try JSON.encoder().encode(layer), as: UTF8.self), model.fingerprint, entry.pixels,
                                          ProcessInfo.processInfo.operatingSystemVersionString].joined(separator: "\n").utf8))
        if let earlier = store.recall(recipe, as: String.self) { return try store.read(earlier.sha256) }
        guard let capture = Picture.load(data) else { throw MontraError(.runFailed, "\(entry.path) could not be drawn", fix: "Capture it again.") }
        let shot = ModelShot(model: model, stand: stand, layer: layer, capture: capture)
        try shot.render(in: studio)
        guard let made = shot.image.flatMap(Picture.trimmed).flatMap(Picture.png) else { throw Studio.failed }
        try store.remember(recipe, sha256: try store.add(made), details: item.to)
        progress("done   \(item.to)")
        return made
    }
}

extension Config.Export {
    /// What draws it, for one with a model.
    var layer: Layer {
        var layer = Layer(type: .model, width: width!)
        (layer.model, layer.finish, layer.turn, layer.tilt, layer.ground) = (model, finish, turn, tilt, ground)
        return layer
    }
}
