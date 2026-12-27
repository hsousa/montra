import CoreGraphics
import CoreText
import Foundation
import ImageIO
import MontraCore

public struct ReviewResult: Encodable, Sendable {
    /// For a person: every image at full size, by set and locale.
    public var page = ""
    /// For an agent: one small image per set, a row per locale.
    public var sheets: [String] = []
}

/// The review stage: reads `.montra/out`, writes `.montra/review`.
public struct Review: Sendable {
    public var project: Project
    public init(project: Project) { self.project = project }

    /// - live: for `Server`: the page reloads itself whenever this runs again, and crops can be changed on it.
    public func run(sets chosen: [String]? = nil, locales: [String]? = nil, live: Bool = false) throws -> ReviewResult {
        if let unknown = locales?.first(where: { id in !project.config.locales.contains { $0.id == id } }) {
            throw MontraError(.badConfig, "no \"\(unknown)\" in the config", field: "--locales", fix: "Use one of: \(project.config.locales.map(\.id).joined(separator: ", ")).")
        }
        // In the config's order, main language first.
        let layouts = project.config.locales.filter { locales?.contains($0.id) != false }.flatMap { locale -> [Layout] in
            let folder = project.out.appending(path: locale.id)
            let sets = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
            return sets.filter { chosen?.contains($0) != false }.sorted().compactMap { Layout.load(folder.appending(path: $0)) }
        }
        // They belong to no set.
        let recordings = (chosen != nil ? [] : RawManifest.load(from: project.raw)?.images ?? []).filter { $0.recording != nil && locales?.contains($0.locale) != false }
        guard !layouts.isEmpty || !recordings.isEmpty else {
            throw MontraError(.missing, "nothing composed yet", file: project.out.path, fix: "Run `montra compose`.")
        }
        try FileManager.default.createDirectory(at: project.review, withIntermediateDirectories: true)
        var result = ReviewResult(), body = "", crops: [[String: Any]] = []
        for set in Set(layouts.map(\.set)).sorted() {
            let rows = layouts.filter { $0.set == set }
            let sheet = project.review.appending(path: "\(set).png")
            try Self.sheet(rows, project.out, to: sheet)
            result.sheets.append(sheet.path)
            body += "<h1>\(Self.escape(set)) <small>\(rows[0].canvas.map(String.init).joined(separator: " × "))</small></h1>\n"
            for layout in rows {
                body += "<h2>\(Self.escape(layout.locale))</h2>\n<div class=row>\n"
                if let video = layout.video {
                    let file = "\(layout.locale)/\(set)/\(video.file)", length = String(format: "%.1f s", video.duration)
                    if FileManager.default.fileExists(atPath: project.out.appending(path: file).path) {
                        body += "<figure><video controls preload=metadata src=\"\(Self.escape("../out/\(file)?\(video.recipe.prefix(8))"))\"></video><figcaption>the whole, \(length)</figcaption></figure>\n"
                    } else { body += "<figure><figcaption>\(length), not drawn yet: run <code>montra video</code></figcaption></figure>\n" }
                }
                for (index, slide) in layout.slides.enumerated() {
                    let file = "\(layout.locale)/\(set)/\(slide.file)"
                    // The date makes the browser load a changed image again.
                    let date = (try? FileManager.default.attributesOfItem(atPath: project.out.appending(path: file).path)[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
                    let link = Self.escape("../out/\(file)?\(Int(date * 1000))")
                    body += "<figure><div class=slide><a href=\"\(link)\"><img loading=lazy src=\"\(link)\"></a>"
                    if live {
                        for layer in slide.layers {
                            guard let crop = layer.crop else { continue }
                            let (wide, high) = (Double(layout.canvas[0]), Double(layout.canvas[1]))
                            // Only the part on the canvas can be clicked.
                            let (left, top) = (max(layer.box.x, 0), max(layer.box.y, 0))
                            let (right, bottom) = (min(layer.box.x + layer.box.width, wide), min(layer.box.y + layer.box.height, high))
                            guard right > left, bottom > top else { continue }
                            body += "<button aria-label=\"Crop \(Self.escape(layer.shows))\" title=\"Crop \(Self.escape(layer.path))\" data-crop=\(crops.count) style=\"left:\(left / wide * 100)%;top:\(top / high * 100)%;width:\((right - left) / wide * 100)%;height:\((bottom - top) / high * 100)%\"></button>"
                            crops.append(["set": set, "slide": slide.moment?.slide ?? index, "layer": layer.path, "locale": layout.locale, "capture": layer.shows,
                                          "rect": crop.rect, "of": crop.of, "local": crop.local])
                        }
                    }
                    body += "</div><figcaption>\(Self.escape(slide.id))\(slide.moment.map { String(format: ", at %.1f s", $0.seconds) } ?? "")"
                    for problem in slide.problems { body += "<p>\(Self.escape(problem.message))</p>" }
                    for warning in slide.warnings { body += "<p class=warning>\(Self.escape(warning))</p>" }
                    body += "</figcaption></figure>\n"
                }
                body += "</div>\n"
            }
        }
        if !recordings.isEmpty { body += "<h1>Recordings</h1>\n<div class=row>\n" }
        for image in recordings {
            guard let recording = image.recording else { continue }
            let strip = project.review.appending(path: "recording-\(image.path.dropLast(4).replacing("/", with: "-")).png")
            try Self.strip(image, recording, project.raw, to: strip)
            result.sheets.append(strip.path)
            let link = Self.escape("../raw/\(image.path)?\(image.sha256.prefix(8))")
            body += "<figure><video controls preload=metadata src=\"\(link)\"></video><figcaption>\(Self.escape(image.path)), \(String(format: "%.1f", recording.duration)) s"
            if let sound = recording.sound { body += "<audio controls preload=none src=\"\(Self.escape("../raw/\(sound)?\(image.sha256.prefix(8))"))\"></audio>" } else { body += ", no sound" }
            body += "</figcaption></figure>\n<figure class=strip><img src=\"\(Self.escape(strip.lastPathComponent))?\(image.sha256.prefix(8))\"></figure>\n"
        }
        if !recordings.isEmpty { body += "</div>\n" }
        let stamp = UUID().uuidString
        let page = project.review.appending(path: "index.html")
        let reload = """
        <script>const STAMP="\(stamp)",CROPS=\(String(decoding: try JSONSerialization.data(withJSONObject: crops), as: UTF8.self).replacing("<", with: "\\u003c"))</script>
        \(String(decoding: PackageResources.crop_html, as: UTF8.self))
        """
        try Data("""
        <!doctype html><meta charset=utf-8><title>Review</title>
        <style>body{margin:24px;background:#e6e4e1;color:#222;font:14px system-ui}h1{font-size:22px;margin:32px 0 0}h2{font-size:15px;margin:20px 0 8px}
        small{font-weight:400;color:#777}.row{display:flex;gap:16px;overflow-x:auto}figure{margin:0;flex:none;width:230px}
        img,video,audio{width:100%;display:block;border-radius:10px}.strip{width:auto}.strip img{width:auto;height:480px}figcaption{padding:6px 2px;color:#555}p{margin:4px 0;color:#b3261e}.warning{color:#8a5a00}.slide{position:relative}</style>
        \(body)\(live ? reload : "")
        """.utf8).write(to: page, options: .atomic)
        try Data(stamp.utf8).write(to: project.review.appending(path: "stamp.txt"), options: .atomic)
        result.page = page.path
        return result
    }

    static func escape(_ text: String) -> String {
        text.replacing("&", with: "&amp;").replacing("<", with: "&lt;").replacing(">", with: "&gt;").replacing("\"", with: "&quot;")
    }

    /// A few frames of a recording side by side, for whoever can't play it: the first, the last, and four between.
    private static func strip(_ image: RawManifest.Image, _ recording: RawManifest.Recording, _ raw: URL, to file: URL) throws {
        let movie = try Movie(raw.appending(path: image.path)), count = 6, gap = 12
        let height = 480, width = max(1, height * movie.width / max(1, movie.height))
        guard let context = CGContext(data: nil, width: count * (width + gap) + gap, height: height + gap * 2, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return }
        context.setFillColor(CGColor(gray: 0.9, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: context.width, height: context.height))
        context.interpolationQuality = .high
        for index in 0..<count {
            let last = max(0, recording.duration - 1 / Double(Movie.rate))
            context.draw(try movie.image(at: last * Double(index) / Double(count - 1)), in: CGRect(x: gap + index * (width + gap), y: gap, width: width, height: height))
        }
        try write(context, to: file)
    }

    private static func write(_ context: CGContext, to file: URL) throws {
        guard let destination = CGImageDestinationCreateWithURL(file as CFURL, "public.png" as CFString, 1, nil), let image = context.makeImage() else {
            throw MontraError(.runFailed, "can't write the contact sheet", file: file.path, fix: "Check the folder's permissions.")
        }
        CGImageDestinationAddImage(destination, image, nil)
        CGImageDestinationFinalize(destination)
    }

    private static func sheet(_ rows: [Layout], _ out: URL, to file: URL) throws {
        let gap = 16, label = 60, width = 230
        let height = width * rows[0].canvas[1] / rows[0].canvas[0]
        let columns = rows.map(\.slides.count).max() ?? 0
        let size = (width: label + columns * (width + gap) + gap, height: rows.count * (height + gap) + gap)
        guard let context = CGContext(data: nil, width: size.width, height: size.height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else {
            throw MontraError(.runFailed, "the contact sheet is too large", fix: "Compose fewer locales or slides.")
        }
        context.setFillColor(CGColor(gray: 0.9, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: size.width, height: size.height))
        context.interpolationQuality = .high
        for (row, layout) in rows.enumerated() {
            let bottom = size.height - (row + 1) * (height + gap)
            let name = NSAttributedString(string: layout.locale, attributes: [
                .init(kCTFontAttributeName as String): CTFontCreateUIFontForLanguage(.system, 15, nil)!,
            ])
            context.textPosition = CGPoint(x: 12, y: bottom + height - 18)
            CTLineDraw(CTLineCreateWithAttributedString(name), context)
            for (column, slide) in layout.slides.enumerated() {
                let source = CGImageSourceCreateWithURL(out.appending(path: "\(layout.locale)/\(layout.set)/\(slide.file)") as CFURL, nil)
                let options = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: max(width, height) * 2] as CFDictionary
                guard let image = source.flatMap({ CGImageSourceCreateThumbnailAtIndex($0, 0, options) }) else { continue }
                let frame = CGRect(x: label + column * (width + gap), y: bottom, width: width, height: height)
                context.draw(image, in: frame)
                if !slide.problems.isEmpty {
                    context.setStrokeColor(CGColor(srgbRed: 0.85, green: 0.1, blue: 0.1, alpha: 1))
                    context.stroke(frame.insetBy(dx: -4, dy: -4), width: 6)
                }
            }
        }
        try write(context, to: file)
    }
}
