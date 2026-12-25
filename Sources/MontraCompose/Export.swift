import CoreGraphics
import Foundation
import ImageIO
import MontraCore

public struct ExportResult: Encodable, Sendable {
    /// Relative to the project folder.
    public var written: [String] = []
    /// Already there, and the same.
    public var unchanged = 0
    public var problems: [MontraError] = []
}

extension MontraError {
    static func noPart(_ part: String, in image: RawManifest.Image, file: String, field: String) -> MontraError {
        if image.parts?[part]?.isEmpty == true {
            return MontraError(.missing, "the part \"\(part)\" isn't entirely on the screen in \(image.path)", file: file, field: field,
                               fix: "Scroll to it first, with a scrollTo step of screens.\(image.screen) or in the app's test, or give it a screen of its own. Then capture it again.")
        }
        let known = (image.parts ?? [:]).filter { !$0.value.isEmpty }.keys.sorted()
        return MontraError(.missing, "\(image.path) has no part \"\(part)\"", file: file, field: field,
                           fix: known.isEmpty ? "Add it to screens.\(image.screen).parts in \(Project.configPath), then capture it again."
                               : "Use one of: \(known.joined(separator: ", ")).")
    }
}

/// Writes captures under the names the config's `exports` give them.
extension Compose {
    struct Exported { var name, locale, capture, to: String; var export: Config.Export; var device: String }

    func exports() -> [Exported] {
        let config = project.config
        var found: [Exported] = []
        for (name, export) in (config.exports ?? [:]).sorted(by: { $0.key < $1.key }) {
            for locale in export.locales ?? config.locales.map(\.id) {
                for device in export.devices ?? config.devices.keys.sorted() {
                    for appearance in export.appearances ?? config.appearances ?? [.light] {
                        for screen in export.screens {
                            let to = Project.fill(export.to, locale: locale, device: device, appearance: appearance).replacing("{screen}", with: screen)
                            found.append(Exported(name: name, locale: locale, capture: "\(locale)/\(device)/\(appearance.rawValue)/\(screen).png",
                                                  to: to, export: export, device: device))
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
        let frames = Frames(self.frames)
        var result = ExportResult(), places: [String: String] = [:]
        for item in exports() where (names?.contains(item.name) ?? true) && (locales?.contains(item.locale) ?? true) {
            let field = "exports.\(item.name)"
            do {
                // Two exports, or a name that differs only in a way the disk doesn't see.
                if let other = places.updateValue(field, forKey: item.to.lowercased()) {
                    throw MontraError(.badConfig, "\(item.to) is written twice, also by \(other)", file: Project.configPath, field: "\(field).to", fix: "Give each its own name.")
                }
                guard let entry = captures[item.capture], let data = try? Data(contentsOf: project.raw.appending(path: item.capture)) else {
                    throw MontraError(.missing, "not captured yet: \(item.capture)", file: Project.configPath, field: field, fix: "Run `montra capture`.")
                }
                let made = try png(item.export, entry, data, device: item.device, field: field, frames)
                let file = project.root.appending(path: item.to)
                if (try? Data(contentsOf: file)) == made { result.unchanged += 1; continue }
                try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                try made.write(to: file, options: .atomic)
                result.written.append(item.to)
            } catch { result.problems.append(error as? MontraError ?? MontraError(.runFailed, error.localizedDescription, file: item.to, fix: "Check that it can be written.")) }
        }
        return result
    }

    private func png(_ export: Config.Export, _ entry: RawManifest.Image, _ data: Data, device: String, field: String, _ frames: Frames) throws -> Data {
        if export.frame == nil, export.part == nil, export.radius == nil { return data }
        let failed = MontraError(.runFailed, "\(entry.path) could not be drawn", fix: "Capture it again.")
        guard var image = Picture.load(data) else { throw failed }
        if let part = export.part {
            guard let box = entry.parts?[part], box.count == 4, let cropped = image.cropping(to: CGRect(x: box[0], y: box[1], width: box[2], height: box[3])) else {
                throw MontraError.noPart(part, in: entry, file: Project.configPath, field: "\(field).part")
            }
            image = cropped
        }
        if let wanted = export.frame {
            let name = wanted == "own" ? project.config.devices[device]?.frame ?? "simple" : wanted
            let found = try frames.get(name, for: image, edge: nil, radius: nil, at: (Project.configPath, "\(field).frame"))
            guard let framed = found.frame.around(image) else { throw failed }
            image = framed
        } else if let radius = export.radius {
            let size = CGRect(x: 0, y: 0, width: image.width, height: image.height), corner = min(radius, size.width / 2, size.height / 2)
            guard let cut = Picture.make(image.width, image.height, { context in
                context.addPath(CGPath(roundedRect: size, cornerWidth: corner, cornerHeight: corner, transform: nil))
                context.clip()
                context.draw(image, in: size)
            }) else { throw failed }
            image = cut
        }
        let out = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(out, "public.png" as CFString, 1, nil) else { throw failed }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { throw failed }
        return out as Data
    }
}
