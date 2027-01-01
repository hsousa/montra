import AppKit
import Foundation
import Testing
@testable import MontraCompose
@testable import MontraCore
@testable import MontraReview

private let slides = """
{ "canvas": [200, 400], "device": "phone",
  "styles": { "title": { "type": "text", "x": 10, "y": 10, "width": 180, "size": 20, "color": "#FFFFFF" } },
  "slides": [
    { "id": "one", "background": "#FF0000", "layers": [
      { "style": "title" },
      { "type": "capture", "screen": "home", "crop": [0, 4, 4, 4], "x": 50, "y": 200, "width": 100, "locales": { "pt-BR": { "crop": [0, 0, 4, 8], "width": 80 } } } ] },
    { "id": "two", "background": "#00FF00", "layers": [
      { "style": "title", "copy": "big", "size": 30 },
      { "type": "group", "x": 100, "y": 300, "width": 50, "height": 50, "fill": "#0000FF", "layers": [
        { "type": "image", "src": "assets/dot.svg", "x": 25, "y": 0, "width": 50 } ] } ] } ] }
"""

@Suite struct ComposeTests {
    let root = scratch()

    private func compose(_ set: String = slides, big: String = "Big words") throws -> Compose {
        let project = Project(root: root, config: try Project.parse(Data(sample.utf8)))
        func write(_ text: String, _ path: String) throws {
            let file = project.screenshots.appending(path: path)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: file)
        }
        try write(set, "sets/main.json")
        for locale in ["en", "pt-BR"] { try write("{ \"main\": { \"one\": \"Hello\", \"two\": { \"big\": \"\(big)\" } } }", "strings/\(locale).json") }
        // A colour that macOS only draws once the variable is replaced.
        try write("<svg xmlns='http://www.w3.org/2000/svg' viewBox='0 0 10 10'><rect width='10' height='10' fill='var(--ink, #ffff00)'/></svg>", "assets/dot.svg")
        var images: [RawManifest.Image] = []
        for locale in ["en", "pt-BR"] {
            let path = "\(locale)/phone/light/home.png", file = project.raw.appending(path: path)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try png(0x30).write(to: file) // the lower half is blue
            images.append(.init(screen: "home", locale: locale, device: "phone", appearance: .light, path: path, width: 4, height: 8, sha256: "",
                                pixels: "p", build: "", simulator: "", runtime: "", arguments: [], capturedAt: Date(timeIntervalSince1970: 0)))
        }
        try RawManifest(images: images).save(to: project.raw)
        return Compose(project: project, store: Store(root: root.appending(path: "store")))
    }

    private func color(_ file: URL, _ x: Int, _ y: Int) throws -> [Int] {
        let image = try #require(NSBitmapImageRep(data: Data(contentsOf: file)))
        #expect(!image.hasAlpha)
        var pixel = [0, 0, 0, 0]
        image.getPixel(&pixel, atX: x, y: y)
        return Array(pixel.prefix(3))
    }

    @Test func drawsReusesAndReports() throws {
        let compose = try compose()
        let first = try compose.run()
        #expect((first.composed, first.reused) == (4, 0))
        #expect(first.problems == [])
        let folder = compose.project.out.appending(path: "en/main")
        #expect(try color(folder.appending(path: "01-one.png"), 5, 390) == [255, 0, 0])
        #expect(try color(folder.appending(path: "01-one.png"), 100, 290) == [0, 0, 255]) // the crop's lower half
        #expect(try color(folder.appending(path: "02-two.png"), 110, 325) == [0, 0, 255])
        #expect(try color(folder.appending(path: "02-two.png"), 140, 325) == [255, 255, 0])
        #expect(try color(folder.appending(path: "02-two.png"), 160, 325) == [0, 255, 0]) // cut to the group
        // The locale's own crop and width.
        let boxes = try ["en", "pt-BR"].map { try #require(Layout.load(compose.project.out.appending(path: "\($0)/main"))).slides[0].layers[1].box }
        #expect(boxes == [.init(x: 50, y: 200, width: 100, height: 100), .init(x: 50, y: 200, width: 80, height: 160)])

        #expect(try compose.run().reused == 4)
        // Changing one slide redraws that one, and a renamed slide's old image goes away.
        let changed = try self.compose(slides.replacing("\"two\", \"background\": \"#00FF00\"", with: "\"two\", \"background\": \"#00FE00\""))
        #expect(try changed.run(locales: ["en"]).composed == 1)

        #expect(throws: MontraError.self) { try Review(project: compose.project).run(locales: ["xx"]) }
        #expect(throws: MontraError.self) { try Review(project: compose.project).run(sets: ["none"]) }
        let review = try Review(project: compose.project).run()
        #expect(review.sheets.count == 1)
        #expect(try String(contentsOfFile: review.page, encoding: .utf8).contains("../out/en/main/01-one.png"))
    }

    @Test func leavesNoSeamBetweenALayerItsStrokeAndItsShadow() throws {
        let layer = ##"{ "type": "shape", "x": 20, "y": 100, "width": 150, "height": 60, "rotate": 3, "radius": 12, "fill": "#000000", "stroke": { "width": 7, "color": "#000000" }, "shadow": { "y": 18, "color": "#000000" } }"##
        let compose = try compose(slides.replacing("{ \"style\": \"title\" },", with: layer + ","))
        _ = try compose.run(locales: ["en"])
        let file = compose.project.out.appending(path: "en/main/01-one.png")
        #expect(try (110...175).allSatisfy { try color(file, 95, $0) == [0, 0, 0] })
    }

    /// A grey device 48x88 with round corners and a 40x80 opening, in a margin of 10. An island floats in the opening.
    private func frame(closed: Bool = true) throws -> Data {
        let image = try #require(Picture.make(68, 108) { context in
            context.setFillColor(CGColor(srgbRed: 0.5, green: 0.5, blue: 0.5, alpha: 1))
            context.addPath(CGPath(roundedRect: CGRect(x: 10, y: 10, width: 48, height: 88), cornerWidth: 8, cornerHeight: 8, transform: nil))
            context.fillPath()
            context.clear(CGRect(x: 14, y: 14, width: 40, height: 80))
            if !closed { context.clear(CGRect(x: 30, y: 0, width: 6, height: 20)) }
            context.fill(CGRect(x: 30, y: 84, width: 8, height: 4))
        })
        return try #require(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
    }

    @Test func bringsItsFrames() throws {
        // Installed: next to bin, also through a link. Built: in the repo.
        let files = FileManager.default, home = root.resolvingSymlinksInPath().appending(path: "home")
        for folder in ["bin", "links", "share/montra/frames", "repo/.build/release", "repo/frames"] {
            try files.createDirectory(at: home.appending(path: folder), withIntermediateDirectories: true)
        }
        for file in ["bin/montra", "repo/Package.swift", "repo/.build/release/montra"] { try Data().write(to: home.appending(path: file)) }
        try files.createSymbolicLink(at: home.appending(path: "links/montra"), withDestinationURL: home.appending(path: "bin/montra"))
        #expect(FrameLibrary.bundled(with: home.appending(path: "links/montra"))?.path == home.appending(path: "share/montra/frames").path)
        #expect(FrameLibrary.bundled(with: home.appending(path: "repo/.build/release/montra"))?.path == home.appending(path: "repo/frames").path)

        // An added one replaces the one of the same name.
        let bundled = home.appending(path: "repo/frames"), library = FrameLibrary(root: home.appending(path: "added"), bundled: bundled)
        for name in ["phone", "tablet"] { try frame().write(to: bundled.appending(path: "\(name).png")) }
        #expect(library.names() == ["phone", "tablet"])
        try frame().write(to: home.appending(path: "Phone.png"))
        #expect(try library.add([home.appending(path: "Phone.png")]).added.map(\.name) == ["phone"])
        #expect(library.names() == ["phone", "tablet"])
        #expect(["phone", "tablet"].map { library.file($0).deletingLastPathComponent().lastPathComponent } == ["added", "frames"])
    }

    @Test func anAppKeepsItsOwnFrames() throws {
        let layer = ##"{ "type": "device", "screen": "home", "frame": "ours", "x": 50, "y": 100, "width": 96 }"##
        let compose = try compose(slides.replacing("{ \"type\": \"capture\", \"screen\": \"home\", \"crop\": [0, 4, 4, 4], \"x\": 50, \"y\": 200, \"width\": 100, \"locales\": { \"pt-BR\": { \"crop\": [0, 0, 4, 8], \"width\": 80 } } }", with: layer))
        let folder = compose.project.screenshots.appending(path: "frames"), added = root.appending(path: "added")
        for place in [folder, added] {
            try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
            try frame().write(to: place.appending(path: "ours.png"))
        }
        #expect(try compose.run(locales: ["en"]).problems == [])
        #expect(try color(compose.project.out.appending(path: "en/main/01-one.png"), 53, 180).allSatisfy { abs($0 - 128) < 6 })
        #expect(FrameLibrary(root: added).with(compose.project).file("ours").path == folder.appending(path: "ours.png").path)
        try frame(closed: false).write(to: folder.appending(path: "ours.png"))
        let broken = #expect(throws: MontraError.self) { try compose.run(locales: ["en"]) }
        #expect(broken?.message.contains("isn't a device frame") == true)
        #expect(try compose.check(locales: ["en"]).problems.contains { $0.message.contains("isn't a device frame") }) // and before any capture
    }

    /// A device 6x10x1 with a 4x8 screen on its front, which faces away until it is turned.
    private func model() -> Data {
        func face(_ x: Float, _ y: Float, _ z: Float, _ way: Float) -> [Float] {
            [[-x, -y], [x, -y], [x, y], [-x, y]].flatMap { [$0[0], $0[1], z, 0, 0, way] }
        }
        let floats = face(3, 5, -0.5, -1) + face(3, 5, 0.5, 1) + face(2, 4, -0.51, -1)
        var body = floats.withUnsafeBytes { Data($0) }
        body.append(contentsOf: [0, 1, 2, 0, 2, 3, 4, 5, 6, 4, 6, 7, 0, 1, 2, 0, 2, 3])
        body.append(contentsOf: [0, 0])
        let json = """
        { "asset": { "version": "2.0" }, "nodes": [{ "children": [1] }, { "mesh": 0, "rotation": [0, 0, 0, 1], "scale": [2, 2, 2] }],
          "materials": [{ "name": "Metal" }, { "name": "Glass", "pbrMetallicRoughness": { "baseColorFactor": [0, 0, 0, 1] } }],
          "meshes": [{ "primitives": [{ "attributes": { "POSITION": 0, "NORMAL": 1 }, "indices": 2, "material": 0 }, { "attributes": { "POSITION": 3, "NORMAL": 4 }, "indices": 5, "material": 1 }] }],
          "bufferViews": [{ "byteLength": 288, "byteStride": 24 }, { "byteOffset": 288, "byteLength": 18 }],
          "accessors": [{ "bufferView": 0, "componentType": 5126, "count": 8, "type": "VEC3" }, { "bufferView": 0, "byteOffset": 12, "componentType": 5126, "count": 8, "type": "VEC3" },
            { "bufferView": 1, "componentType": 5121, "count": 12, "type": "SCALAR" },
            { "bufferView": 0, "byteOffset": 192, "componentType": 5126, "count": 4, "type": "VEC3" }, { "bufferView": 0, "byteOffset": 204, "componentType": 5126, "count": 4, "type": "VEC3" },
            { "bufferView": 1, "byteOffset": 12, "componentType": 5121, "count": 6, "type": "SCALAR" }] }
        """
        var text = Data(json.utf8)
        while text.count % 4 > 0 { text.append(0x20) }
        func words(_ values: [Int]) -> Data { values.map(UInt32.init).withUnsafeBytes { Data($0) } }
        return words([0x4654_6C67, 2, 28 + text.count + body.count, text.count, 0x4E4F_534A]) + text + words([body.count, 0x004E_4942]) + body
    }
    private let parts = ##"{ "finish": "red", "finishes": { "red": { "body": { "color": "#FF0000", "metallic": 0 } }, "blue": { "body": { "color": "#0000FF", "metallic": 0 } } }, "poses": [{ "screen": "Glass", "facing": 180 }], "materials": { "Metal": { "role": "body" } } }"##

    @Test func drawsACaptureOnA3DDevice() throws {
        let layer = ##"{ "type": "model", "model": "test", "screen": "home", "x": 40, "y": 150, "width": 120, "turn": 20, "tilt": 10 }"##
        func made(_ layer: String) throws -> Compose {
            try self.compose(slides.replacing(#/\{ "type": "capture", "screen": "home".*?"width": 80 \} \} \}/#, with: layer).replacing("#FF0000", with: "#FFFFFF"))
        }
        let compose = try made(layer), folder = compose.project.screenshots.appending(path: "models")
        #expect(try compose.check(locales: ["en"]).problems.map(\.field) == ["slides.0.layers.1.model"])

        // Described, but not on this Mac.
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(parts.utf8).write(to: folder.appending(path: "test.json"))
        #expect(try compose.check(locales: ["en"]).problems.first?.message.contains("isn't on this Mac") == true)
        #expect(try compose.models.list().first { $0.name == "test" }?.isHere == false)
        try model().write(to: folder.appending(path: "test.glb"))
        #expect(try compose.check(locales: ["en"]).problems == [])

        #expect(try compose.run(locales: ["en"]).problems == [])
        let out = compose.project.out.appending(path: "en/main"), slide = out.appending(path: "01-one.png"), box = try #require(Layout.load(out)).slides[0].layers[1].box
        #expect((box.x, box.y, box.width) == (40, 150, 120))
        #expect(box.height > 190 && box.height < 260)
        // The capture's own colours, the right way up: a dark red, then blue.
        let middle = Int(box.x + box.width / 2), upper = Int(box.y + box.height * 0.3), lower = Int(box.y + box.height * 0.7)
        #expect(try color(slide, middle, upper) == [0x30, 0, 0])
        #expect(try color(slide, middle, lower) == [0, 0, 255])
        // The finish, on the rim; a shadow beside its foot, and none above it.
        let rim = try color(slide, middle, Int(box.y) + 9)
        #expect(rim[0] > rim[2] + 40)
        #expect(try color(slide, 30, Int(box.y + box.height) - 8)[0] < 250)
        #expect(try color(slide, 30, 160) == [255, 255, 255])

        // The same pixels when drawn anew, and other ones in another finish or colour.
        let first = try Data(contentsOf: slide)
        try FileManager.default.removeItem(at: compose.store.root)
        #expect(try compose.run(locales: ["en"]).composed == 2)
        #expect(try Data(contentsOf: slide) == first)
        for change in ["\"finish\": \"blue\"", "\"fill\": \"#0000FF\""] {
            let blue = try made(layer.replacing("\"turn\"", with: change + ", \"turn\""))
            #expect(try blue.run(locales: ["en"]).problems == [])
            let rim = try color(slide, middle, Int(box.y) + 9)
            #expect(rim[2] > rim[0] + 40)
        }
        #expect(try made(layer.replacing("\"turn\"", with: "\"finish\": \"gold\", \"turn\"")).check(locales: ["en"]).problems.map(\.field) == ["slides.0.layers.1.finish"])
        #expect(try made(layer.replacing("\"turn\"", with: "\"crop\": [0, 0, 2, 2], \"turn\"")).check(locales: ["en"]).problems.map(\.field) == ["slides.0.layers.1.crop"])
    }

    @Test func addsAModel() throws {
        let folder = root.appending(path: "downloads"), library = ModelLibrary(root: root.appending(path: "models"))
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appending(path: "My Phone.glb")
        try model().write(to: file)
        #expect(throws: MontraError.self) { try library.add(file, as: nil) } // nothing describes it
        try Data(parts.utf8).write(to: folder.appending(path: "My Phone.json"))
        #expect(try library.add(file, as: nil).name == "my-phone")
        #expect(try library.list().map(\.finishes) == [["blue", "red"]])
        // Another shape of capture is refused.
        let layer = try JSONDecoder().decode(Layer.self, from: Data(#"{ "type": "model", "width": 9, "model": "my-phone", "screen": "home" }"#.utf8))
        #expect(throws: MontraError.self) { try Models(library).get(layer, for: [8, 4], file: "", field: "") }
        // A model without a description doesn't take the place of one that has its own.
        let brought = root.appending(path: "brought"), both = ModelLibrary(root: root.appending(path: "added"), bundled: brought)
        try FileManager.default.createDirectory(at: brought, withIntermediateDirectories: true)
        try Data(parts.utf8).write(to: brought.appending(path: "test.json"))
        let alone = folder.appending(path: "alone.glb")
        try model().write(to: alone)
        #expect(try both.add(alone, as: "test").isHere)
        try Data("glTF".utf8).write(to: both.root.appending(path: "test.glb"))
        #expect(throws: MontraError.self) { try both.load("test", at: ("", "")) }
        try model().write(to: brought.appending(path: "test.glb"))
        #expect(try both.load("test", at: ("", "")).stands.count == 1)
        #expect(throws: MontraError.self) { try both.add(alone, as: "test") }
        try Data("glTF".utf8).write(to: file)
        #expect(throws: MontraError.self) { try library.add(file, as: nil) }
    }

    /// Every model in the repo can be used, and says whom to credit.
    @Test func itsModelsHaveAScreen() throws {
        let library = ModelLibrary(root: root.appending(path: "none"), bundled: URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../models"))
        let entries = try library.list()
        #expect(entries.map(\.name).contains("iphone-duo"))
        for entry in entries {
            #expect(entry.isHere)
            #expect(entry.credit != nil)
            #expect(try !library.load(entry.name, at: ("", "")).stands.isEmpty)
        }
    }

    /// Every frame in the repo can be used.
    @Test func itsFramesHaveAnOpening() {
        let library = FrameLibrary(root: root.appending(path: "none"), bundled: URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../frames"))
        #expect(!library.names().isEmpty)
        #expect(library.list().map(\.name) == library.names())
    }

    @Test func framesACapture() throws {
        let folder = root.appending(path: "downloads"), library = FrameLibrary(root: root.appending(path: "frames"))
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try frame().write(to: folder.appending(path: "Test Phone - Grey.png"))
        try frame(closed: false).write(to: folder.appending(path: "Broken.png"))
        let result = try library.add([folder])
        #expect(result.added.map(\.name) == ["test-phone-grey"])
        #expect(result.added.map(\.screen) == [[40, 80]])
        #expect(result.skipped == ["Broken.png"])
        #expect(result.added.map(\.size) == [[68, 108]])
        #expect(result.added.map(\.window) == [[14, 14, 40, 80]])
        let site = root.appending(path: "site")
        #expect(try library.export(["test-phone-grey"], to: site).map(\.name) == ["test-phone-grey"])
        #expect(try Data(contentsOf: site.appending(path: "test-phone-grey.png")) == frame())
        #expect(throws: MontraError.self) { try library.export(["test-phone-grey", "nope"], to: root.appending(path: "none")) }
        #expect(!FileManager.default.fileExists(atPath: root.appending(path: "none").path)) // all or nothing
        #expect(throws: MontraError.self) { try library.add([folder.appending(path: "Broken.png")]) }

        // The device is placed by its own edge, not by the picture's margin.
        let layer = ##"{ "type": "device", "screen": "home", "frame": "test-phone-grey", "x": 50, "y": 100, "width": 96 }"##
        func compose(_ layer: String) throws -> Compose {
            var compose = try self.compose(slides.replacing("{ \"type\": \"capture\", \"screen\": \"home\", \"crop\": [0, 4, 4, 4], \"x\": 50, \"y\": 200, \"width\": 100, \"locales\": { \"pt-BR\": { \"crop\": [0, 0, 4, 8], \"width\": 80 } } }", with: layer))
            compose.frames = library
            return compose
        }
        let framed = try compose(layer)
        #expect(try framed.run(locales: ["en"]).problems == [])
        let out = framed.project.out.appending(path: "en/main")
        #expect(try #require(Layout.load(out)).slides[0].layers[1].box == .init(x: 50, y: 100, width: 96, height: 176))
        let image = out.appending(path: "01-one.png")
        func near(_ x: Int, _ y: Int, _ wanted: [Int]) throws -> Bool { zip(try color(image, x, y), wanted).allSatisfy { abs($0 - $1) < 6 } }
        #expect(try near(53, 180, [128, 128, 128])) // the bezel
        #expect(try near(98, 250, [0, 0, 255])) // the capture's lower half
        #expect(try near(98, 124, [128, 128, 128])) // the island, over the capture
        #expect(try near(51, 101, [255, 0, 0])) // the background outside the round corner

        // The same slide isn't drawn again, another frame is, and every capture has a frame of its own size without one.
        #expect(try framed.run(locales: ["en"]).composed == 0)
        #expect(try compose(layer.replacing("test-phone-grey", with: "simple")).run(locales: ["en"]).composed == 1)
        let missing = #expect(throws: MontraError.self) { try compose(layer.replacing("test-phone-grey", with: "nope")).run() }
        #expect((missing?.status, missing?.field) == (.missing, "slides.0.layers.1.frame"))
        #expect(throws: MontraError.self) { try compose(layer.replacing("\"x\"", with: "\"crop\": [0, 0, 1, 1], \"x\"")).run() }
        // Copy over the device is reported.
        #expect(try compose(layer.replacing("\"y\": 100", with: "\"y\": 15")).run(locales: ["en"]).problems.map(\.field) == ["slides.0.layers.0"])
    }

    /// Slide "one" with other layers.
    private func with(_ layers: String, background: String = "\"#FF0000\"") -> String {
        slides.replacing(#/(?s)"background": "#FF0000", "layers": \[.*?\] \},\n/#, with: "\"background\": \(background), \"layers\": [{ \"style\": \"title\", \"overlap\": true }\(layers.isEmpty ? "" : ", " + layers)] },\n")
    }

    @Test func drawsGradients() throws {
        let down = ##"{ "gradient": "linear", "stops": [{ "at": 0, "color": "#000000" }, { "at": 1, "color": "#FF0000" }] }"##
        let across = ##"{ "gradient": "linear", "angle": -90, "stops": [{ "at": 0, "color": "#000000" }, { "at": 1, "color": "#0000FF" }] }"##
        let glow = ##"{ "gradient": "radial", "center": [0.5, 0], "radii": [40, 20], "stops": [{ "at": 0, "color": "#FFFFFFFF" }, { "at": 1, "color": "#FFFFFF00" }] }"##
        let compose = try compose(with("{ \"type\": \"shape\", \"x\": 0, \"y\": 100, \"width\": 200, \"height\": 50, \"fill\": \(across) }, { \"type\": \"shape\", \"x\": 0, \"y\": 200, \"width\": 200, \"height\": 100, \"fill\": \(glow) }", background: down))
        #expect(try compose.run(locales: ["en"]).problems == [])
        let image = compose.project.out.appending(path: "en/main/01-one.png")
        func near(_ x: Int, _ y: Int, _ wanted: [Int]) throws -> Bool { zip(try color(image, x, y), wanted).allSatisfy { abs($0 - $1) < 5 } }
        #expect(try near(5, 0, [0, 0, 0]) && near(5, 180, [115, 0, 0]) && near(5, 399, [255, 0, 0]))
        #expect(try near(1, 125, [0, 0, 1]) && near(100, 125, [0, 0, 128]) && near(198, 125, [0, 0, 254]))
        #expect(try near(100, 200, [252, 249, 249])) // the glow's middle is at the top of its layer
        #expect(try near(150, 200, [128, 0, 0]) && near(100, 230, [147, 0, 0]) && near(100, 199, [127, 0, 0])) // beyond its reach, and never above
        for (broken, field) in [(down.replacing("\"at\": 1", with: "\"at\": 2"), "slides.0.background.stops"), (down.replacing("linear", with: "conic"), "slides.0.background.gradient")] {
            let error = #expect(throws: MontraError.self) { try self.compose(with("", background: broken)).run() }
            #expect(error?.field == field)
        }
    }

    @Test func mixesStylesInOneText() throws {
        #expect(Typeset.parts("**A lead.** The rest").map(\.text) == ["A lead.", " The rest"])
        #expect(Typeset.parts("**A lead.** The rest").map(\.strong) == [true, false])
        #expect(Typeset.parts("2 ** 3").map(\.text) == ["2 ", "** 3"])
        func layer(_ more: String = "") throws -> Layer {
            try JSON.decoder().decode(Layer.self, from: Data("{ \"type\": \"text\", \"width\": 2000, \"size\": 40, \"color\": \"#000000\", \"weight\": \"regular\"\(more) }".utf8))
        }
        let plain = try Typeset("A lead. The rest", layer(), locale: "en"), marked = try Typeset("**A lead.** The rest", layer(), locale: "en")
        #expect(marked.texts == ["A lead. The rest"])
        #expect(marked.widths[0] > plain.widths[0]) // bold is wider
        #expect(try Typeset("**A lead.** The rest", layer(", \"strong\": { \"color\": \"#FF0000\" }"), locale: "en").widths == plain.widths)
        // One paragraph, broken anywhere.
        var narrow = try layer()
        narrow.width = 200
        #expect(Typeset("**A longer lead.** The rest", narrow, locale: "en").texts.joined(separator: " ") == "A longer lead. The rest")
    }

    @Test func textGrowsFromItsAnchor() throws {
        func box(_ anchor: String, _ copy: String) throws -> Layout.Box {
            let compose = try compose(slides.replacing("\"size\": 30 }", with: "\"size\": 20, \"y\": 200, \"anchor\": \"\(anchor)\" }"), big: copy)
            #expect(try compose.run(locales: ["en"]).problems == [])
            return try #require(Layout.load(compose.project.out.appending(path: "en/main"))).slides[1].layers[0].box
        }
        let two = "Words that need two lines"
        #expect(try box("top", "One").y == 200)
        #expect(try box("bottom", "One") == .init(x: 10, y: 178, width: box("top", "One").width, height: 22))
        #expect(try (box("bottom", two).y, box("bottom", two).height) == (156, 44))
        #expect(try (box("middle", two).y, box("middle", two).height) == (178, 44))
    }

    @Test func picksImagesAndSetsByLanguage() throws {
        let compose = try compose(slides.replacing("assets/dot.svg", with: "assets/dot-{locale}.svg").replacing("\"device\": \"phone\",", with: "\"device\": \"phone\", \"locales\": [\"en\"],"))
        let assets = compose.project.screenshots.appending(path: "assets")
        let missing = #expect(throws: MontraError.self) { try compose.run() }
        #expect(missing?.file == "screenshots/assets/dot-en.svg")
        try FileManager.default.copyItem(at: assets.appending(path: "dot.svg"), to: assets.appending(path: "dot-en.svg"))
        let old = compose.project.out.appending(path: "pt-BR/main")
        try FileManager.default.createDirectory(at: old, withIntermediateDirectories: true)
        let result = try compose.run()
        #expect((result.composed + result.reused, result.layouts.count) == (2, 1))
        #expect(!FileManager.default.fileExists(atPath: old.path))
        #expect(try #require(Layout.load(compose.project.out.appending(path: "en/main"))).slides[1].layers[1].shows == "assets/dot-en.svg")
    }

    @Test func turnsAFrameAndRefusesAnotherShape() throws {
        let library = FrameLibrary(root: root.appending(path: "frames"))
        let file = root.appending(path: "phone.png")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try frame().write(to: file)
        _ = try library.add([file])
        let frames = Frames(library)
        func get(_ width: Int, _ height: Int, _ name: String = "phone") throws -> Frame {
            try frames.get(name, for: [width, height], edge: nil, radius: nil, at: ("set", "frame")).frame
        }
        #expect(try get(40, 80).window == CGRect(x: 4, y: 4, width: 40, height: 80))
        #expect(try get(80, 40).screen == [80, 40])
        #expect(throws: MontraError.self) { try get(60, 80) }
        #expect(try get(300, 400, "simple").screen == [300, 400])
        #expect(try get(400, 200, "simple").screen == [400, 200])

        // Known before composing, once the device has any capture.
        var compose = try compose(slides.replacing("{ \"style\": \"title\" }", with: "{ \"style\": \"title\" }, { \"type\": \"device\", \"screen\": \"home\", \"frame\": \"phone\", \"width\": 9 }"))
        compose.frames = library
        #expect(try compose.check().problems == [])
        var manifest = try #require(RawManifest.load(from: compose.project.raw))
        manifest.images[0].height = 5
        try manifest.save(to: compose.project.raw)
        #expect(try compose.check().problems.map(\.field) == ["slides.0.layers.1.frame"])
        // Or before that, from the simulator's own screens.
        try FileManager.default.removeItem(at: compose.project.raw)
        #expect(try compose.check().problems == [])
        compose.sizes = ["phone": [[300, 400]]]
        #expect(try compose.check().problems.map(\.field) == ["slides.0.layers.1.frame"])
        compose.sizes = ["phone": [[300, 400], [40, 80]]]
        #expect(try compose.check().problems == [])
    }

    @Test func removesOldImages() throws {
        _ = try compose().run()
        let renamed = try compose(slides.replacing("\"id\": \"one\"", with: "\"id\": \"start\""))
        #expect(throws: MontraError.self) { try renamed.run() } // no copy for "start"
        let shorter = try compose(slides.replacing(#/(?s)    \{ "id": "one".*?\] \},\n/#, with: ""))
        _ = try shorter.run()
        #expect(try FileManager.default.contentsOfDirectory(atPath: shorter.project.out.appending(path: "en/main").path).sorted() == ["01-two.png", "layout.json"])
    }

    @Test func shrinksThenFails() throws {
        let shrunk = try compose(big: "Dampfschiffer").run(locales: ["en"])
        #expect(shrunk.problems == [])
        #expect(shrunk.warnings.count == 1)
        let layout = try #require(Layout.load(root.appending(path: ".montra/out/en/main")))
        #expect(layout.slides[1].layers[0].text?.lines == ["Dampfschiffer"]) // never split
        let failed = try compose(big: "Donaudampfschifffahrtsgesellschaftskapitän").run(locales: ["en"])
        #expect(failed.problems.map(\.status) == [.checkFailed, .checkFailed]) // doesn't fit, so it also leaves the canvas
        #expect(failed.composed == 1)
    }

    @Test func findsOverlapsAndBadCrops() throws {
        let over = slides.replacing("\"y\": 200", with: "\"y\": 20")
        #expect(try compose(over).run(locales: ["en"]).problems.map(\.field) == ["slides.0.layers.0"])
        let allowed = over.replacing("{ \"style\": \"title\" }", with: "{ \"style\": \"title\", \"overlap\": true }")
        #expect(try compose(allowed).run(locales: ["en"]).problems == [])
        #expect(try compose(slides.replacing("[0, 4, 4, 4]", with: "[0, 6, 4, 4]")).run(locales: ["en"]).problems.map(\.field) == ["slides.0.layers.1.crop"])
    }

    @Test(arguments: [
        ("\"screen\": \"home\"", "\"screen\": \"nope\"", "slides.0.layers.1.screen"),
        ("\"crop\": [0, 4, 4, 4]", "\"corp\": [0, 4, 4, 4]", "slides.0.layers.1.corp"),
        ("{ \"style\": \"title\" }", "{ \"style\": \"titel\" }", "slides.0.layers.0.style"),
        ("#0000FF", "blue", "slides.1.layers.1.fill"),
        ("{ \"pt-BR\"", "{ \"pt\"", "slides.0.layers.1.locales"),
        ("\"copy\": \"big\"", "\"copy\": \"small\"", "main.two.small"),
        ("\"crop\": [0, 4, 4, 4]", "\"crop\": [0, 4, 4, 4], \"corners\": \"continuous\"", "slides.0.layers.1.radius"),
    ])
    func namesTheField(change: String, to replacement: String, field: String) throws {
        let compose = try compose(slides.replacing(change, with: replacement))
        let error = #expect(throws: MontraError.self) { try compose.run() }
        #expect(error?.field == field)
        #expect(error?.status == .badConfig)
    }

    @Test func breaksWhereItReadsBest() throws {
        var layer = try JSON.decoder().decode(Layer.self, from: Data(##"{ "type": "text", "width": 1120, "size": 104, "color": "#000000", "strong": {}, "weight": "regular" }"##.utf8))
        func lines(_ copy: String) -> [String] { Typeset(copy, layer, locale: "de").texts }
        // A phrase stays together.
        layer.width = 900
        #expect(lines("Dosen, Besuche, Mahlzeiten, an einem Ort.") == ["Dosen, Besuche,", "Mahlzeiten,", "an einem Ort."]
            || lines("Dosen, Besuche, Mahlzeiten, an einem Ort.") == ["Dosen, Besuche,", "Mahlzeiten, an einem Ort."])
        // So does the lead, when it fits on a line.
        layer.width = 1160
        #expect(lines("**Keine Dosis verpassen,** kein Rätseln, ob sie gegeben wurde.").first == "Keine Dosis verpassen,")
        // Not at the price of a word alone on a line.
        layer.width = 1130
        #expect(lines("**Vergiss keine Pflanze.** Sieh, was jetzt Wasser braucht.") == ["Vergiss keine Pflanze.", "Sieh, was jetzt", "Wasser braucht."])
        // Without either, lines of similar width.
        layer.width = 1000
        let even = Typeset("one two three four five six seven", layer, locale: "en")
        #expect(even.lines.count == 2)
        #expect(even.widths.min()! > even.widths.max()! * 0.7)
        // A written break is kept, and what is around it still balanced.
        #expect(lines("Eins\nzwei drei") == ["Eins", "zwei drei"])
    }

    @Test func saysWhenATextNearlyTookALineLess() throws {
        var layer = try JSON.decoder().decode(Layer.self, from: Data(##"{ "type": "text", "width": 9000, "size": 100, "color": "#000000" }"##.utf8))
        let full = Typeset("Never forget a plant", layer, locale: "en").widths[0] - 2
        layer.width = full
        let text = Typeset("Never forget a plant", layer, locale: "en")
        #expect((text.lines.count, text.shorterAt) == (2, 99))
        layer.width *= 0.8
        #expect(Typeset("Never forget a plant", layer, locale: "en").shorterAt == nil)
        // Or let it do that by itself, or never mention it.
        layer.width = full
        layer.tighten = 0.95
        let tight = Typeset("Never forget a plant", layer, locale: "en")
        #expect(tight.lines.count == 1 && tight.tightened && tight.scale >= 0.95 && tight.shorterAt == nil)
        layer.tighten = 1
        let loose = Typeset("Never forget a plant", layer, locale: "en")
        #expect(loose.lines.count == 2 && loose.scale == 1 && loose.shorterAt == nil)
    }

    @Test func breaksJapaneseBetweenWords() throws {
        var layer = try JSON.decoder().decode(Layer.self, from: Data(##"{ "type": "text", "width": 420, "size": 60, "color": "#000000" }"##.utf8))
        let text = Typeset("嘘つきを見つけよう。", layer, locale: "ja")
        #expect(text.lines.count == 2)
        #expect(text.texts == ["嘘つきを", "見つけよう。"])
        #expect(Typeset("みんな何かを見ていた。", layer, locale: "ja").texts.allSatisfy { !$0.hasPrefix("か") })
        #expect(Typeset("PDFで共有、獣医さんにも読みやすく。", layer, locale: "ja").texts.allSatisfy { !$0.hasPrefix("にも") })
        // Korean: the space after marked text ends the line.
        let korean = Typeset("**몇 주 앞까지,** 이미 준비됐어요.", layer, locale: "ko")
        #expect(korean.texts.count > 1)
        #expect(korean.texts.allSatisfy { !$0.hasPrefix(" ") && !$0.hasSuffix(" ") })
        layer.width = 2000
        #expect(Typeset("One\ntwo", layer, locale: "en").texts == ["One", "two"])
    }

    @Test func warnsWhenALocaleMovesContentAcrossACrop() throws {
        let compose = try compose(slides.replacing(", \"locales\": { \"pt-BR\": { \"crop\": [0, 0, 4, 8], \"width\": 80 } }", with: ""))
        #expect(try compose.run().warnings == [])
        // The same screen, all one colour in the second language.
        try png(0x30, blank: true).write(to: compose.project.raw.appending(path: "pt-BR/phone/light/home.png"))
        let warnings = try compose.run().warnings
        #expect(warnings.count == 1)
        #expect(warnings.first?.hasPrefix("pt-BR/main/one: the top and bottom") == true)
        // A crop chosen for the language is trusted.
        try CropEditor(project: compose.project).save([0, 4, 4, 4], set: "main", slide: 0, layer: "layers.1", locale: "pt-BR")
        #expect(try compose.run().warnings == [])
    }

    @Test func savesACropAndNothingElse() throws {
        let compose = try compose(), editor = CropEditor(project: compose.project)
        func text() throws -> String { try String(contentsOf: compose.project.screenshots.appending(path: "sets/main.json"), encoding: .utf8) }
        try editor.save([1, 2.4, 3, 4], set: "main", slide: 0, layer: "layers.1", locale: nil)
        #expect(try text() == slides.replacing("[0, 4, 4, 4]", with: "[1, 2, 3, 4]"))
        try editor.save([0, 1, 2, 3], set: "main", slide: 0, layer: "layers.1", locale: "pt-BR")
        #expect(try text().contains("{ \"pt-BR\": { \"crop\": [0, 1, 2, 3], \"width\": 80 } }"))
        try editor.save([5, 5, 5, 5], set: "main", slide: 0, layer: "layers.1", locale: "en")
        #expect(try text().contains("\"width\": 80 }, \"en\": { \"crop\": [5, 5, 5, 5] } }"))
        for (set, slide, layer, locale) in [("../montra", 0, "layers.1", nil), ("main", 9, "layers.1", nil), ("main", 0, "layers.7", nil), ("main", 0, "layers.1", "fr")] {
            #expect(throws: MontraError.self) { try editor.save([0, 0, 1, 1], set: set, slide: slide, layer: layer, locale: locale) }
        }
        #expect(throws: MontraError.self) { try editor.save([0, 0, 0, 1], set: "main", slide: 0, layer: "layers.1", locale: nil) }

        var lines = JSONText(bytes: Array("{\n  \"a}\\\"\": [1, {\n    \"b\": -2.5\n  }],\n  \"c\": {}\n}".utf8))
        lines.set("crop", to: "[1]", in: ["a}\"", "1"])
        lines.set("crop", to: "[2]", in: ["c"])
        #expect(String(decoding: lines.bytes, as: UTF8.self) == "{\n  \"a}\\\"\": [1, {\n    \"b\": -2.5,\n    \"crop\": [1]\n  }],\n  \"c\": { \"crop\": [2] }\n}")
    }

    @Test func servesOnlyThePreview() async throws {
        let folder = root.appending(path: ".montra")
        for (path, text) in [("review/index.html", "page"), ("other/secret.txt", "no")] {
            try FileManager.default.createDirectory(at: folder.appending(path: path).deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: folder.appending(path: path))
        }
        try Data("no".utf8).write(to: root.appending(path: "montra.json"))
        let server = try Server(root: folder) { change in if change.set != "main" { throw MontraError(.badConfig, "no such set", fix: "") } }
        let page = try #require(URL(string: server.address)), base = server.address.replacing("/review/index.html", with: "")
        func get(_ address: String, post: String? = nil) async throws -> (Int, String) {
            var request = URLRequest(url: try #require(URL(string: address)))
            if let post { request.httpMethod = "POST"; request.httpBody = Data(post.utf8) }
            let (data, response) = try await URLSession.shared.data(for: request)
            return ((response as? HTTPURLResponse)?.statusCode ?? 0, String(decoding: data, as: UTF8.self))
        }
        #expect(try await get(server.address) == (200, "page"))
        for path in ["/other/secret.txt", "/review/%2e%2e/%2e%2e/montra.json", "/review/..%2F..%2Fmontra.json", ""] { #expect(try await get(base + path).0 == 404) }
        #expect(try await get("http://127.0.0.1:\(page.port ?? 0)/review/index.html").0 == 404)
        let change = "{ \"set\": \"main\", \"slide\": 0, \"layer\": \"layers.1\", \"crop\": [0, 0, 1, 1] }"
        #expect(try await get(base + "/crop", post: change).0 == 204)
        #expect(try await get(base + "/crop", post: change.replacing("main", with: "nope")) == (400, "no such set"))
        #expect(try await get("http://127.0.0.1:\(page.port ?? 0)/crop", post: change).0 == 404)
    }

    /// Browsers ask for parts of a video.
    @Test func servesPartsOfAFile() async throws {
        let folder = root.appending(path: ".montra")
        for (path, text) in [("out/film.mp4", "0123456789"), ("out/empty.mp4", ""), ("other/secret.txt", "0123456789")] {
            try FileManager.default.createDirectory(at: folder.appending(path: path).deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: folder.appending(path: path))
        }
        let server = try Server(root: folder) { _ in }
        let base = server.address.replacing("/review/index.html", with: "")
        func get(_ range: String?, _ path: String = "/out/film.mp4") async throws -> [String?] {
            var request = URLRequest(url: try #require(URL(string: base + path)))
            request.setValue(range, forHTTPHeaderField: "Range")
            let (data, response) = try await URLSession.shared.data(for: request)
            let http = try #require(response as? HTTPURLResponse)
            return ["\(http.statusCode)", http.value(forHTTPHeaderField: "Content-Range"), http.value(forHTTPHeaderField: "Content-Length"), String(decoding: data, as: UTF8.self)]
        }
        for (range, part, text) in [("bytes=0-1", "0-1", "01"), ("bytes=2-5", "2-5", "2345"), ("bytes=9-9", "9-9", "9"), ("bytes=7-", "7-9", "789"), ("bytes=0-", "0-9", "0123456789"),
                                    ("bytes=-3", "7-9", "789"), ("bytes=8-99", "8-9", "89"), ("bytes=-99", "0-9", "0123456789"), ("Bytes=2-5", "2-5", "2345")] {
            #expect(try await get(range) == ["206", "bytes \(part)/10", "\(text.count)", text], "\(range)")
        }
        for range in ["bytes=10-", "bytes=10-12", "bytes=-0"] { #expect(try await get(range) == ["416", "bytes */10", "0", ""], "\(range)") }
        #expect(try await get("bytes=0-", "/out/empty.mp4") == ["416", "bytes */0", "0", ""])
        for range in [nil, "bytes=0-1,4-5", "bytes=5-2", "bytes=-", "bytes=", "bytes=a-b", "bytes=+1-2", "bytes=1", "bytes=1-2-3", "lines=0-1"] {
            #expect(try await get(range) == ["200", nil, "10", "0123456789"], "\(range ?? "none")")
        }
        for path in ["/other/secret.txt", "/out/..%2Fother/secret.txt"] { #expect(try await get("bytes=0-1", path)[0] == "404") }
    }

    /// For an app that keeps only the listing's texts.
    @Test func checksWithoutSlidesWhenNoneAreNeeded() throws {
        let compose = try compose()
        try FileManager.default.removeItem(at: compose.project.screenshots.appending(path: "sets"))
        func error(_ body: () throws -> CheckResult) -> MontraError? {
            do { _ = try body(); return nil } catch { return error as? MontraError }
        }
        #expect(error { try compose.check() }?.message == "no slides yet")
        #expect(error { try compose.check(needsSlides: false) } == nil)
        #expect(error { try compose.check(locales: ["en"], needsSlides: false) } == nil)
        #expect(error { try compose.check(locales: ["fr"], needsSlides: false) }?.field == "--locales")
        #expect(error { try compose.check(sets: ["main"], needsSlides: false) }?.message == "no slides yet")
    }

    @Test func checksWithoutCaptures() throws {
        #expect(try compose().check().problems == [])
        let set = slides.replacing("\"assets/dot.svg\"", with: "\"assets/gone.svg\"")
            .replacing("\"screen\": \"home\"", with: "\"screen\": \"hom\"")
            .replacing("{ \"type\": \"group\"", with: "{ \"type\": \"device\", \"screen\": \"home\", \"frame\": \"gone\", \"width\": 9 }, { \"type\": \"group\"")
        let broken = try compose(set)
        try Data(#"{ "main": { "one": "Olá" } }"#.utf8).write(to: broken.project.screenshots.appending(path: "strings/pt-BR.json"))
        try FileManager.default.removeItem(at: broken.project.generated)
        let result = try broken.check()
        #expect(result.slides == 4)
        // Each once, though the set is read for two languages.
        #expect(result.problems.map(\.field) == ["slides.0.layers.1.screen", "slides.1.layers.1.frame", "slides.1.layers.2.layers.0.src", "main.two.big"])
        #expect(try broken.check(locales: ["en"]).problems.count == 3)
        try FileManager.default.removeItem(at: broken.project.screenshots.appending(path: "strings/pt-BR.json"))
        #expect(try broken.check(locales: ["pt-BR"]).problems.count == 4) // one for the file, not one per text
    }

    /// The listing's texts often come in more languages than the slides.
    @Test func saysHowToLeaveALanguageWithoutSlidesOut() throws {
        let set = slides.replacing("\"assets/dot.svg\"", with: "\"assets/{locale}.svg\"")
        let compose = try compose(set), screenshots = compose.project.screenshots
        try FileManager.default.copyItem(at: screenshots.appending(path: "assets/dot.svg"), to: screenshots.appending(path: "assets/en.svg"))
        try FileManager.default.removeItem(at: screenshots.appending(path: "strings/pt-BR.json"))
        let problems = try compose.check().problems
        #expect(problems.map(\.message) == ["no copy for this locale", "no such image"])
        #expect(problems.allSatisfy { $0.fix.contains("`locales` of the set") && $0.fix.contains("pt-BR") }, "\(problems)")
        try Data(set.replacing(/^\s*\{/, with: "{ \"locales\": [\"en\"],").utf8).write(to: screenshots.appending(path: "sets/main.json"))
        #expect(try compose.check().problems == [])
        // An image that every language shares is just missing.
        try FileManager.default.removeItem(at: screenshots.appending(path: "assets/dot.svg"))
        try Data(slides.utf8).write(to: screenshots.appending(path: "sets/main.json"))
        #expect(try compose.check(locales: ["en"]).problems.map(\.fix) == ["Add it, or correct the path."])
    }

    @Test func namesFilesLFSHasNotDownloaded() throws {
        let pointer = Data("version https://git-lfs.github.com/spec/v1\noid sha256:4d7a\nsize 12345\n".utf8)
        let set = slides.replacing("{ \"type\": \"group\"", with: """
            { "type": "device", "screen": "home", "frame": "ours", "width": 9 }, { "type": "model", "model": "test", "screen": "home", "width": 9 },
            { "type": "capture", "screen": "watch", "width": 9 }, { "type": "capture", "screen": "widgets", "width": 9 }, { "type": "group"
            """)
        var compose = try compose(set)
        compose.project.config.screens["watch"] = try JSON.decoder().decode(Config.Screen.self, from: Data(#"{ "file": "captures/{locale}.png" }"#.utf8))
        compose.project.config.screens["widgets"] = try JSON.decoder().decode(Config.Screen.self, from: Data(#"{ "home": { "items": [], "wallpaper": "art/{device}.jpg" } }"#.utf8))
        let files = ["screenshots/frames/ours.png", "screenshots/models/test.glb", "captures/en.png", "art/phone.jpg", "screenshots/assets/dot.svg"]
        for file in files + ["screenshots/models/test.json"] {
            let place = root.appending(path: file)
            try FileManager.default.createDirectory(at: place.deletingLastPathComponent(), withIntermediateDirectories: true)
            try (file.hasSuffix("json") ? Data(parts.utf8) : pointer).write(to: place)
        }
        let problems = try compose.check(locales: ["en"]).problems
        #expect(problems.count == files.count)
        for (problem, file) in zip(problems, files) {
            #expect(problem.file?.hasSuffix(file) == true)
            #expect(problem.status == .missing && problem.message.contains("hasn't been downloaded") && problem.fix.contains("git lfs pull"))
        }
        // Drawing without a check first says it too.
        let art = try self.compose()
        try pointer.write(to: art.project.screenshots.appending(path: "assets/dot.svg"))
        let drawn = #expect(throws: MontraError.self) { try art.run(locales: ["en"]) }
        #expect(drawn?.message.contains("hasn't been downloaded") == true)
    }

    @Test func checksPastUnknownFields() throws {
        let compose = try compose(slides.replacing("\"y\": 200", with: "\"yy\": 200").replacing("\"y\": 0", with: "\"yyy\": 0").replacing("dot.svg", with: "gone.svg"))
        let result = try compose.check(locales: ["en"])
        #expect(result.problems.map(\.field) == ["slides.0.layers.1.yy", "slides.1.layers.1.layers.0.yyy", "slides.1.layers.1.layers.0.src"])
        #expect(result.slides == 2)
        let unreadable = try self.compose(slides.replacing("\"y\": 200", with: "\"y\": \"low\"")).check()
        #expect((unreadable.problems.count, unreadable.warnings.count) == (1, 1))
    }

    @Test func drawsTheRestWhenCapturesAreMissing() throws {
        let compose = try compose()
        _ = try compose.run()
        for locale in ["en", "pt-BR"] { try FileManager.default.removeItem(at: compose.project.raw.appending(path: "\(locale)/phone/light/home.png")) }
        let result = try compose.run()
        #expect(result.problems.map(\.status) == [.missing, .missing]) // each named, not only the first
        #expect(result.reused == 2)
        let folder = compose.project.out.appending(path: "en/main")
        #expect(!FileManager.default.fileExists(atPath: folder.appending(path: "01-one.png").path))
        #expect(Layout.load(folder)?.slides.map(\.problems.count) == [1, 0]) // so an upload refuses it
    }

    @Test func knowsWhichCapturesTheSlidesShow() throws {
        let layer = "{ \"type\": \"group\", \"x\": 0, \"y\": 0, \"width\": 9, \"height\": 9, \"layers\": [{ \"type\": \"device\", \"screen\": \"result\", \"device\": \"duo-outer\", \"width\": 9, \"locales\": { \"pt-BR\": { \"appearance\": \"dark\" } } }] }, "
        let compose = try compose(slides.replacing("{ \"style\": \"title\" }", with: layer + "{ \"style\": \"title\" }"))
        #expect(try compose.captures() == ["en/phone/light/home.png", "pt-BR/phone/light/home.png", "en/duo-outer/light/result.png", "pt-BR/duo-outer/dark/result.png"])
        #expect(try compose.captures(sets: ["main"], locales: ["en"])?.count == 2)
        try FileManager.default.removeItem(at: compose.project.screenshots.appending(path: "sets"))
        #expect(try compose.captures() == nil)
    }

    @Test func holdsSlidesToTheirRules() throws {
        let device = "{ \"type\": \"device\", \"screen\": \"home\", \"x\": 50, \"y\": 230, \"width\": 100 }"
        func problems(_ rules: String, _ layer: String) throws -> [String] {
            let set = slides.replacing("\"slides\": [", with: "\"rules\": \(rules), \"slides\": [")
                .replacing("\"y\": 200, \"width\": 100, \"locales\"", with: "\"y\": 200, \"width\": 10, \"locales\"").replacing("{ \"style\": \"title\" },", with: "{ \"style\": \"title\" }, \(layer),")
            return try compose(set).run(locales: ["en"]).problems.map(\.message)
        }
        // The frame of a 4x8 capture is 8x12, so this one is 150 high: 20 from the bottom.
        #expect(try problems("{}", device) == [])
        #expect(try problems("{ \"edge\": 20 }", device) == [])
        #expect(try problems("{ \"edge\": 24 }", device).first?.contains("bottom edge: 20 px away") == true)
        let cut = device.replacing("230", with: "260")
        #expect(try problems("{ \"edge\": 20, \"bleed\": 10 }", cut) == [])
        #expect(try problems("{ \"bleed\": 40 }", cut).first?.contains("bottom edge: 10 px outside") == true)
        // A side at a time, or not for this layer.
        #expect(try problems("{ \"bleed\": { \"left\": 40, \"bottom\": 10 } }", cut) == [])
        #expect(try problems("{ \"bleed\": { \"bottom\": 40 } }", cut).count == 1)
        #expect(try problems("{ \"bleed\": 40 }", cut.replacing("\"x\"", with: "\"exempt\": true, \"x\"")) == [])
        #expect(throws: MontraError.self) { try problems("{ \"bleed\": { \"botom\": 40 } }", cut) }
        #expect(try problems("{}", cut.replacing("\"x\"", with: "\"whole\": true, \"x\"")).first?.contains("10 px outside") == true)
        // The title ends at about 34.
        let near = "{ \"type\": \"image\", \"src\": \"assets/dot.svg\", \"x\": 10, \"y\": 45, \"width\": 20 }"
        #expect(try problems("{ \"copyGap\": 3 }", near) == [])
        #expect(try problems("{ \"copyGap\": 30 }", near).first?.contains("the rule is 30") == true)
        #expect(throws: MontraError.self) { try problems("{ \"edge\": -1 }", device) }
    }

    /// `compose`, with a part on the English capture alone, taller than in the other language.
    private func withParts(_ set: String = slides, exports: String) throws -> Compose {
        var compose = try compose(set)
        var manifest = try #require(RawManifest.load(from: compose.project.raw))
        for index in manifest.images.indices { manifest.images[index].parts = ["card": manifest.images[index].locale == "en" ? [0, 4, 4, 4] : [0, 0, 4, 8]] }
        try manifest.save(to: compose.project.raw)
        compose.project.config = try Project.parse(Data(sample.replacing("\"capture\"", with: "\"exports\": { \(exports) }, \"capture\"").utf8))
        return compose
    }

    @Test func showsAPartWhereverItIs() throws {
        let set = slides.replacing("\"crop\": [0, 4, 4, 4], ", with: "\"part\": \"card\", ").replacing(", \"locales\": { \"pt-BR\": { \"crop\": [0, 0, 4, 8], \"width\": 80 } }", with: "")
        let compose = try withParts(set, exports: "")
        #expect(try compose.run().problems == [])
        let layers = try ["en", "pt-BR"].map { try #require(Layout.load(compose.project.out.appending(path: "\($0)/main"))).slides[0].layers[1] }
        #expect(layers.map(\.box.height) == [100, 200])
        #expect(layers.allSatisfy { $0.crop == nil }) // not one to change by hand in the preview
        #expect(try color(compose.project.out.appending(path: "en/main/01-one.png"), 100, 290) == [0, 0, 255])
        // A bar over it shows on the slide too.
        var manifest = try #require(RawManifest.load(from: compose.project.raw))
        for index in manifest.images.indices where manifest.images[index].locale == "en" { manifest.images[index].covered = ["card": "a toolbar"] }
        try manifest.save(to: compose.project.raw)
        #expect(try compose.run().warnings.count { $0.contains("en/main/one") && $0.contains("under a toolbar") } == 1)
        #expect(throws: MontraError.self) { try withParts(set.replacing("\"card\"", with: "\"crad\""), exports: "").run() }
    }

    @Test func exportsCaptures() throws {
        let compose = try withParts(exports: """
            "web": { "to": "web/{locale}/{screen}.png", "screens": ["home"], "devices": ["phone"] },
            "framed": { "to": "web/framed.png", "screens": ["home"], "devices": ["phone"], "locales": ["en"], "frame": "simple" },
            "card": { "to": "web/card.png", "screens": ["home"], "devices": ["phone"], "locales": ["en"], "part": "card", "radius": 2 }
            """)
        // Captured for the exports alone, and not when only some sets are asked for.
        #expect(try compose.captures()?.contains("pt-BR/phone/light/home.png") == true)
        let first = try compose.export()
        #expect(first.problems == [])
        #expect(first.written == ["web/card.png", "web/framed.png", "web/en/home.png", "web/pt-BR/home.png"])
        #expect(try Data(contentsOf: root.appending(path: "web/en/home.png")) == png(0x30))
        let card = try #require(NSBitmapImageRep(data: Data(contentsOf: root.appending(path: "web/card.png"))))
        #expect((card.pixelsWide, card.pixelsHigh) == (4, 4))
        #expect(card.colorAt(x: 0, y: 0)!.alphaComponent < 0.9 && card.colorAt(x: 2, y: 2)!.alphaComponent == 1)
        let framed = try #require(NSBitmapImageRep(data: Data(contentsOf: root.appending(path: "web/framed.png"))))
        #expect(framed.pixelsWide > 4)
        let second = try compose.export(["web"], locales: ["en"])
        #expect((second.written, second.unchanged) == ([], 1))
        #expect(try withParts(exports: #""web": { "to": "web/{device}-{locale}.png", "screens": ["home"], "locales": ["en"] }"#).export().problems.count == 2) // the Duo isn't captured
        #expect(try withParts(exports: #""a": { "to": "x.png", "screens": ["home"], "devices": ["phone"], "locales": ["en"] }, "b": { "to": "X.png", "screens": ["home"], "devices": ["phone"], "locales": ["en"] }"#)
            .export().problems.first?.message.contains("twice") == true)
        #expect(throws: MontraError.self) { try compose.export(["wbe"]) }
    }

    @Test func drawsLayersWithContinuousCorners() throws {
        func shape(_ corners: String) throws -> Int {
            let layer = ##"{ "type": "shape", "x": 20, "y": 100, "width": 120, "height": 120, "radius": 40, "fill": "#000000"\##(corners) }"##
            let compose = try compose(slides.replacing("{ \"style\": \"title\" }", with: layer))
            #expect(try compose.run(locales: ["en"]).problems == [])
            let image = try #require(NSBitmapImageRep(data: Data(contentsOf: compose.project.out.appending(path: "en/main/01-one.png"))))
            return (20..<60).reduce(0) { sum, x in sum + (100..<140).count { image.colorAt(x: x, y: $0)!.redComponent < 0.5 } }
        }
        let usual = try shape("")
        #expect(try shape(#", "corners": "circular""#) == usual)
        #expect(try shape(#", "corners": "continuous""#) < usual - 10)
    }

    /// A white card with round corners on a green page, as iOS draws one: its edge is mixed with what is behind it.
    /// - inset: how much further in than Core Graphics it fades.
    private func card(_ corners: Config.Corners, inset: Double = 0, line: CGColor? = nil, fill: CGColor = CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)) throws -> Data {
        let image = try #require(Picture.make(200, 160) { context in
            context.setFillColor(CGColor(srgbRed: 0, green: 1, blue: 0, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: 200, height: 160))
            let box = CGRect(x: 40, y: 40, width: 120, height: 80)
            context.setFillColor(line ?? fill)
            context.addPath(corners.outline(box, 30 + inset))
            context.fillPath()
            guard line != nil else { return }
            context.setFillColor(fill)
            context.addPath(corners.outline(box.insetBy(dx: 2, dy: 2), 28))
            context.fillPath()
        })
        return try #require(Picture.png(image))
    }

    private func cutOut(_ capture: Data, _ export: String, radii: [String: Double]? = nil, home: Bool = false, parts: [String: [Double]] = ["card": [40, 40, 120, 80]], covered: [String: String]? = nil) throws -> (result: ExportResult, image: NSBitmapImageRep?) {
        var compose = try withParts(exports: #""card": { "to": "web/card.png", "screens": ["home"], "devices": ["phone"], "locales": ["en"], "part": "card", \#(export) }"#)
        if home { compose.project.config.screens["home"]?.home = .init(items: [.init(widget: "Next", size: .small, name: "card")]) }
        try capture.write(to: compose.project.raw.appending(path: "en/phone/light/home.png"))
        var manifest = try #require(RawManifest.load(from: compose.project.raw))
        for index in manifest.images.indices { (manifest.images[index].width, manifest.images[index].height, manifest.images[index].parts, manifest.images[index].radii, manifest.images[index].covered) = (200, 160, parts, radii, covered) }
        try manifest.save(to: compose.project.raw)
        let file = root.appending(path: "web/card.png")
        try? FileManager.default.removeItem(at: file)
        let result = try compose.export()
        return (result, (try? Data(contentsOf: file)).flatMap(NSBitmapImageRep.init))
    }

    /// The most that a pixel that shows differs from white, and how many are partly see-through.
    private func fringe(_ image: NSBitmapImageRep) -> (worst: Int, soft: Int) {
        var worst = 0, soft = 0
        for y in 0..<image.pixelsHigh { for x in 0..<image.pixelsWide {
            var value = [Int](repeating: 0, count: 4)
            image.getPixel(&value, atX: x, y: y)
            guard value[3] > 0 else { continue }
            if value[3] < 255 { soft += 1 }
            worst = max(worst, value[0..<3].map { 255 - $0 }.max()!)
        } }
        return (worst, soft)
    }

    @Test(arguments: [0, 0.8]) func cutsAlongContinuousCorners(inset: Double) throws {
        let capture = try card(.continuous, inset: inset)
        let round = try #require(try cutOut(capture, #""radius": 30"#).image), continuous = try #require(try cutOut(capture, #""radius": 30, "corners": "continuous""#).image)
        #expect(fringe(round).worst > 200) // the page shows at the corners
        let found = fringe(continuous)
        #expect(found.worst <= 3) // of 255
        #expect(found.soft > 20)
        #expect((continuous.pixelsWide, continuous.pixelsHigh) == (120, 80))
    }

    @Test func takesTheBackgroundOutOfALighterRim() throws {
        // A dark card with a grey rim, as iOS gives widgets in dark.
        let grey = CGColor(srgbRed: 0.4, green: 0.4, blue: 0.4, alpha: 1), dark = CGColor(srgbRed: 0.1, green: 0.1, blue: 0.1, alpha: 1)
        let image = try #require(try cutOut(try card(.continuous, inset: 0.4, line: grey, fill: dark), #""radius": 30, "corners": "continuous""#).image)
        var most = 0
        for y in 0..<image.pixelsHigh { for x in 0..<image.pixelsWide {
            var value = [Int](repeating: 0, count: 4)
            image.getPixel(&value, atX: x, y: y)
            if value[3] > 0 { most = max(most, value[1] - max(value[0], value[2])) }
        } }
        #expect(most <= 8) // of 255; 60 and more without it
    }

    @Test func keepsALineAroundACard() throws {
        let grey = CGColor(srgbRed: 0.6, green: 0.6, blue: 0.6, alpha: 1)
        let image = try #require(try cutOut(try card(.continuous, line: grey), #""radius": 30, "corners": "continuous""#).image)
        // On the diagonal, from the corner in.
        let first = try #require((0..<40).compactMap { image.colorAt(x: $0, y: $0) }.first { $0.alphaComponent == 1 })
        #expect(abs(first.redComponent - 0.6) < 0.03 && abs(first.greenComponent - 0.6) < 0.03)
    }

    @Test func oldCornersStayAsTheyWere() throws {
        let capture = try card(.continuous), image = try #require(Picture.load(capture)?.cropping(to: CGRect(x: 40, y: 40, width: 120, height: 80)))
        let expected = try #require(Picture.make(120, 80) { context in
            context.addPath(CGPath(roundedRect: CGRect(x: 0, y: 0, width: 120, height: 80), cornerWidth: 30, cornerHeight: 30, transform: nil))
            context.clip()
            context.draw(image, in: CGRect(x: 0, y: 0, width: 120, height: 80))
        }.flatMap(Picture.png))
        _ = try cutOut(capture, #""radius": 30"#)
        #expect(try Data(contentsOf: root.appending(path: "web/card.png")) == expected)
    }

    @Test func usesAWidgetsOwnCorners() throws {
        let image = try #require(try cutOut(try card(.continuous), #""radius": "own""#, radii: ["card": 30], home: true).image)
        #expect(fringe(image).worst == 0)
        #expect(try cutOut(try card(.continuous), #""radius": "own""#).result.problems.map(\.field) == ["exports.card.radius"])
    }

    @Test func leavesRoomAroundAPart() throws {
        let capture = try card(.continuous)
        let sides = try #require(try cutOut(capture, #""margin": { "top": 10, "right": 25 }"#).image)
        #expect((sides.pixelsWide, sides.pixelsHigh) == (145, 90))
        #expect(sides.colorAt(x: 60, y: 9)!.redComponent < 0.1 && sides.colorAt(x: 60, y: 10)!.redComponent > 0.9) // the page, then the card
        #expect(sides.colorAt(x: 119, y: 50)!.redComponent > 0.9 && sides.colorAt(x: 120, y: 50)!.redComponent < 0.1)
        // The radius rounds the larger box.
        let all = try #require(try cutOut(capture, #""margin": 40, "radius": 20"#).image)
        #expect((all.pixelsWide, all.pixelsHigh) == (200, 160))
        #expect(all.colorAt(x: 0, y: 0)!.alphaComponent == 0 && all.colorAt(x: 40, y: 80)!.redComponent > 0.9)
        #expect(all.colorAt(x: 20, y: 20)!.greenComponent > 0.9 && all.colorAt(x: 20, y: 20)!.redComponent < 0.1)

        let far = try cutOut(capture, #""margin": { "left": 41, "bottom": 41, "top": 40 }"#).result
        #expect(far.written == [])
        #expect(far.problems.map(\.field) == ["exports.card.margin"])
        #expect(far.problems.first?.message.contains("the left and the bottom of") == true)
        #expect(far.problems.first?.fix.contains("40 pixels at the left and 40 pixels at the bottom") == true)
    }

    @Test func namesAWidgetThatIsntOnThePage() throws {
        func problem(_ parts: [String: [Double]]) throws -> MontraError? { try cutOut(try card(.continuous), #""radius": "own""#, home: true, parts: parts).result.problems.first }
        let off = try problem(["card": []]), unknown = try problem(["other": []])
        #expect(off?.message == "the widget \"card\" isn't entirely on the Home Screen in en/phone/light/home.png")
        #expect(unknown?.fix.contains("screens.home.home.items") == true)
    }

    @Test func warnsOfAPartUnderABar() throws {
        let result = try cutOut(try card(.continuous), #""radius": 0"#, covered: ["card": "the tab bar"]).result
        #expect((result.problems, result.written) == ([], ["web/card.png"]))
        #expect(result.warnings.count == 1 && result.warnings[0].contains(#"the part "card" is partly under the tab bar"#))
        #expect(try cutOut(try card(.continuous), #""radius": 0"#, covered: ["other": "the tab bar"]).result.warnings == [])
    }

    @Test func exportsACaptureOnA3DDevice() throws {
        func made(_ name: String, _ more: String = "") throws -> Compose {
            try withParts(exports: #""hero": { "to": "web/hero.png", "screens": ["home"], "devices": ["phone"], "locales": ["en"], "model": "\(name)", "width": 120, "turn": 20\#(more) }"#
                .replacing("\\(name)", with: name))
        }
        let compose = try made("test"), folder = compose.project.screenshots.appending(path: "models"), file = root.appending(path: "web/hero.png")
        #expect(try compose.check(locales: ["en"]).problems.map(\.field) == ["exports.hero.model"])
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(parts.utf8).write(to: folder.appending(path: "test.json"))
        try model().write(to: folder.appending(path: "test.glb"))
        #expect(try compose.check(locales: ["en"]).problems == [])
        #expect(try compose.export().written == ["web/hero.png"])
        func picture() throws -> NSBitmapImageRep { try #require(NSBitmapImageRep(data: Data(contentsOf: file))) }
        // Cut to the device, see-through around it.
        let bare = try picture()
        #expect((118...122).contains(bare.pixelsWide))
        #expect(bare.hasAlpha)
        #expect(bare.colorAt(x: 60, y: bare.pixelsHigh / 2)!.alphaComponent == 1)
        // From the store the second time.
        let first = try Data(contentsOf: file)
        try FileManager.default.removeItem(at: file)
        #expect(try compose.export().written == ["web/hero.png"])
        #expect(try Data(contentsOf: file) == first)
        // Seen from above it has a shadow, all of which is in the picture: black, fading to nothing at the sides.
        #expect(try made("test", #", "tilt": 10"#).export().problems == [])
        let shaded = try picture()
        #expect(shaded.pixelsWide > bare.pixelsWide + 10)
        for y in 0..<shaded.pixelsHigh { #expect(shaded.colorAt(x: 0, y: y)!.alphaComponent < 0.03) }
        let beside = (0..<shaded.pixelsWide).map { shaded.colorAt(x: $0, y: shaded.pixelsHigh - 20)! }.filter { $0.alphaComponent > 0.1 && $0.alphaComponent < 0.6 }
        #expect(!beside.isEmpty)
        #expect(try made("test", #", "finish": "gold""#).check(locales: ["en"]).problems.map(\.field) == ["exports.hero.finish"])
    }

    @Test func aSetCanExtendAnother() throws {
        let compose = try compose(slides.replacing("\"device\": \"phone\",", with: "\"device\": \"phone\", \"store\": { \"provider\": \"app-store\", \"deviceType\": \"X\" },"))
        let set = compose.project.screenshots.appending(path: "sets/test.json"), strings = compose.project.screenshots.appending(path: "strings/en.json")
        try Data(#"{ "extends": "main", "locales": ["en"] }"#.utf8).write(to: set)
        try Data(#"{ "main": { "one": "Hello", "two": { "big": "Big words" } }, "test": { "one": "Other" } }"#.utf8).write(to: strings)
        #expect(try compose.check().problems == [])
        #expect(try compose.run().problems == [])
        let layout = try #require(Layout.load(compose.project.out.appending(path: "en/test")))
        #expect(layout.slides.map { $0.layers[0].shows } == ["Other", "Big words"])
        #expect(layout.store == nil) // never uploaded in place of the other
        #expect(Layout.load(compose.project.out.appending(path: "pt-BR/test")) == nil)
        try Data(#"{ "extends": "nothing" }"#.utf8).write(to: set)
        #expect(try compose.check().problems.first?.field == "extends")
    }

    /// Drawn at the size it ends up, not at its layer's and then enlarged.
    @Test func aScaledSymbolStaysSharp() throws {
        let compose = try compose(with(##"{ "type": "symbol", "symbol": "square.fill", "color": "#0000FF", "x": 95, "y": 195, "width": 10, "scale": 15 }"##))
        #expect(try compose.run(locales: ["en"]).problems == [])
        let image = try #require(NSBitmapImageRep(data: Data(contentsOf: compose.project.out.appending(path: "en/main/01-one.png"))))
        let row = (0..<200).map { x in var pixel = [0, 0, 0, 0]; image.getPixel(&pixel, atX: x, y: 200); return pixel[2] }
        #expect(row[100] == 255 && row[5] == 0)
        // One soft pixel on each side.
        #expect(row.count { (10...245).contains($0) } <= 2, "\(row)")
    }

    /// The colours of one line of slide "one".
    private func row(_ compose: Compose, _ y: Int) throws -> [[Int]] {
        let image = try #require(NSBitmapImageRep(data: Data(contentsOf: compose.project.out.appending(path: "en/main/01-one.png"))))
        return (0..<200).map { x in var pixel = [0, 0, 0, 0]; image.getPixel(&pixel, atX: x, y: y); return Array(pixel.prefix(3)) }
    }

    /// Seen at an edge in the middle of it: its own edge is cut sharp whatever is in it.
    @Test(arguments: [##"{ "type": "image", "src": "assets/inner.svg", "x": 95, "y": 195, "width": 10, "scale": 15 }"##,
                      ##"{ "type": "group", "x": 25, "y": 125, "width": 150, "height": 150, "scale": 1.5, "layers": [{ "type": "image", "src": "assets/inner.svg", "x": 70, "y": 70, "width": 10, "scale": 10 }] }"##])
    func aScaledSVGStaysSharp(layer: String) throws {
        let compose = try compose(with(layer))
        try Data("<svg xmlns='http://www.w3.org/2000/svg' viewBox='0 0 10 10'><rect x='2.5' y='2.5' width='5' height='5' fill='#ffff00'/></svg>".utf8).write(to: compose.project.screenshots.appending(path: "assets/inner.svg"))
        #expect(try compose.run(locales: ["en"]).problems == [])
        let row = try row(compose, 200).map { $0[1] }
        #expect(row[100] == 255 && row[50] == 0 && row[150] == 0)
        #expect(row.count { (10...245).contains($0) } <= 2, "\(row)")
    }

    /// With both a width and a height it fills them.
    @Test func anSVGIsStretchedToItsSize() throws {
        let compose = try compose(with(##"{ "type": "image", "src": "assets/dot.svg", "x": 50, "y": 100, "width": 20, "height": 200 }"##))
        #expect(try compose.run(locales: ["en"]).problems == [])
        let file = compose.project.out.appending(path: "en/main/01-one.png")
        #expect(try color(file, 60, 102) == [255, 255, 0] && color(file, 60, 297) == [255, 255, 0] && color(file, 45, 200) == [255, 0, 0])
    }

    @Test func aStrokeIsEnoughForAShape() throws {
        let ring = ##"{ "type": "shape", "x": 50, "y": 150, "width": 100, "height": 100, "stroke": { "width": 10, "color": "#0000FF" } }"##
        let compose = try compose(with(ring))
        #expect(try compose.run(locales: ["en"]).problems == [])
        // Outside its size, and nothing inside.
        let blue = try row(compose, 200).indices { $0 == [0, 0, 255] }
        #expect(blue == RangeSet([40..<50, 150..<160]))
        let error = #expect(throws: MontraError.self) { try self.compose(with(##"{ "type": "shape", "width": 10, "height": 10 }"##)).run() }
        #expect(error?.field == "slides.0.layers.1.fill" && error?.fix.contains("stroke") == true)
    }

    @Test(arguments: [("outside", 40..<50), ("center", 45..<55), ("inside", 50..<60)]) func aStrokeGoesWhereItIsTold(position: String, wanted: Range<Int>) throws {
        // Over what the layer shows, with round corners too.
        for kind in [##""type": "shape", "fill": "#FFFF00""##, ##""type": "shape", "fill": "#FFFF00", "radius": 4"##, ##""type": "image", "src": "assets/dot.svg""##] {
            let compose = try compose(with("{ \(kind), \"x\": 50, \"y\": 150, \"width\": 100, \"height\": 100, \"stroke\": { \"width\": 10, \"color\": \"#0000FF\", \"position\": \"\(position)\" } }"))
            #expect(try compose.run(locales: ["en"]).problems == [])
            let line = try row(compose, 200)
            #expect(line.indices { $0 == [0, 0, 255] } == RangeSet([wanted, 200 - wanted.upperBound..<200 - wanted.lowerBound]), "\(kind)")
            #expect(line[100] == [255, 255, 0])
        }
    }

    /// Its soft edge has none of the fill in it.
    @Test func aStrokeInsideHidesTheFill() throws {
        let compose = try compose(with(##"{ "type": "shape", "x": 50, "y": 150, "width": 100, "height": 100, "radius": 50, "fill": "#00FF00", "stroke": { "width": 10, "color": "#0000FF", "position": "inside" } }"##))
        #expect(try compose.run(locales: ["en"]).problems == [])
        let image = try #require(NSBitmapImageRep(data: Data(contentsOf: compose.project.out.appending(path: "en/main/01-one.png"))))
        var pixel = [0, 0, 0, 0]
        for y in 145..<255 {
            for x in 45..<155 where hypot(Double(x) + 0.5 - 100, Double(y) + 0.5 - 200) > 44 { image.getPixel(&pixel, atX: x, y: y); #expect(pixel[1] <= 3, "\(x), \(y)") }
        }
    }

    @Test func aGroupCanLeaveWhatIsInsideWhole() throws {
        func right(_ more: String) throws -> [Int] {
            let compose = try compose(with(##"{ "type": "group", "x": 50, "y": 150, "width": 50, "height": 100, "fill": "#00FF00", "radius": 10\##(more), "layers": [{ "type": "shape", "x": 20, "y": 20, "width": 60, "height": 60, "fill": "#0000FF" }] }"##))
            #expect(try compose.run(locales: ["en"]).problems == [])
            let line = try row(compose, 200)
            #expect(line[60] == [0, 255, 0] && line[90] == [0, 0, 255])
            return line[120]
        }
        #expect(try right("") == [255, 0, 0])
        #expect(try right(#", "clip": true"#) == [255, 0, 0])
        #expect(try right(#", "clip": false"#) == [0, 0, 255])
    }

    private func inRow(_ more: String = "", icon: String = "", text: String = "") -> String {
        ##"{ "type": "group", "x": 10, "y": 100, "width": 180, "height": 80, "row": 8\##(more), "layers": [{ "type": "shape", "width": 20, "height": 30, "fill": "#0000FF"\##(icon) }, { "type": "text", "width": 150, "size": 20, "color": "#FFFFFF"\##(text) }] }"##
    }

    @Test func aRowPutsAnIconBesideAWord() throws {
        func boxes(_ layer: String) throws -> [Layout.Box] {
            let compose = try compose(with(layer))
            #expect(try compose.run(locales: ["en"]).problems == [])
            return try #require(Layout.load(compose.project.out.appending(path: "en/main"))).slides[0].layers.dropFirst().map(\.box)
        }
        // Shapes aren't in the report, so an image stands in for the icon.
        func pair(_ more: String, _ inner: String = "") -> String { inRow(more, text: inner).replacing(##""type": "shape", "width": 20, "height": 30, "fill": "#0000FF""##, with: ##""type": "image", "src": "assets/dot.svg", "width": 20, "height": 30"##) }
        let left = try boxes(pair("")), word = left[1].width
        #expect(left[0] == .init(x: 10, y: 125, width: 20, height: 30))
        #expect(left[1].x == 38 && left[1].y == 129 && left[1].height == 22 && word < 100)
        let middle = try boxes(pair(#", "align": "center""#))
        #expect(abs((middle[0].x + middle[1].x + word) / 2 - 100) <= 1 && abs(middle[1].x - middle[0].x - 28) <= 1)
        let right = try boxes(pair(#", "align": "right""#))
        #expect(abs(right[1].x + word - 190) <= 1)
        // How the words are aligned in their own width makes no difference, and x and y move a layer from its place.
        #expect(try boxes(pair("", #", "align": "right", "anchor": "bottom""#)) == left)
        let moved = try boxes(pair("", #", "x": 3, "y": -4"#))
        #expect(moved[0] == left[0] && moved[1].x == 41 && moved[1].y == 125)
    }

    @Test func aRowHasToFit() throws {
        let problems = try compose(with(inRow(icon: #", "x": 0"#).replacing("\"width\": 20,", with: "\"width\": 128,"))).run(locales: ["en"]).problems
        #expect(problems.map(\.field) == ["slides.0.layers.1"] && problems.first?.message.contains("wider than its group") == true, "\(problems)")
    }

    @Test(arguments: [(##"{ "type": "shape", "width": 9, "height": 9, "fill": "#000000", "clip": false }"##, "clip"), (##"{ "type": "shape", "width": 9, "height": 9, "fill": "#000000", "row": 4 }"##, "row"),
                      (##"{ "type": "group", "width": 9, "height": 9, "row": -4, "layers": [] }"##, "row")])
    func onlyAGroupHasARow(layer: String, field: String) throws {
        let error = #expect(throws: MontraError.self) { try compose(with(layer)).run() }
        #expect(error?.field == "slides.0.layers.1.\(field)")
    }

    /// A slide with one group, whose texts are `head` and `sub`. Lines are 22 high, and `dot` is an image, since shapes aren't in the report.
    private func grouped(_ group: String, _ layers: String, head: String = "Hello", portuguese: String? = nil) throws -> Compose {
        let set = ##"{ "canvas": [200, 400], "device": "phone", "styles": { "words": { "type": "text", "size": 20, "color": "#FFFFFF" }, "dot": { "type": "image", "src": "assets/dot.svg", "width": 20 } }, "slides": [{ "id": "one", "background": "#FF0000", "layers": [{ "type": "group", \##(group), "layers": [\##(layers)] }] }] }"##
        let compose = try compose(set)
        for (locale, head) in [("en", head), ("pt-BR", portuguese ?? head)] {
            try Data(#"{ "main": { "one": { "head": "\#(head)", "sub": "Under it" } } }"#.utf8).write(to: compose.project.screenshots.appending(path: "strings/\(locale).json"))
        }
        return compose
    }
    private func boxes(_ compose: Compose, _ locale: String = "en") throws -> [Layout.Box] {
        #expect(try compose.run(locales: [locale]).problems == [])
        return try #require(Layout.load(compose.project.out.appending(path: "\(locale)/main"))).slides[0].layers.map(\.box)
    }
    private static let block = ##"{ "style": "words", "copy": "head" }, { "style": "words", "copy": "sub", "gap": 6 }, { "style": "dot" }"##

    @Test func aStackFollowsTheHeightOfItsTexts() throws {
        let compose = try grouped(#""x": 10, "y": 50, "width": 120, "height": 200, "stack": 30"#, Self.block, portuguese: "Hello there, all of you out there")
        let one = try boxes(compose), more = try boxes(compose, "pt-BR")
        #expect(one.map(\.y) == [50, 78, 130] && one.map(\.height) == [22, 22, 20])
        #expect(one.allSatisfy { $0.x == 10 })
        // Every line more moves what is below by as much.
        let taller = more[0].height - 22
        #expect(taller >= 22 && more.map(\.y) == [50, 78 + taller, 130 + taller])
        // A text that shrinks makes the room smaller.
        let shrunk = try boxes(grouped(#""x": 10, "y": 50, "width": 120, "height": 200, "stack": 30"#, Self.block.replacing(#""copy": "head""#, with: #""copy": "head", "maxLines": 1, "minScale": 0.4"#), head: "Hello there, my dear"))
        #expect(shrunk[0].height < 22 && (0...1).contains(shrunk[1].y - 50 - shrunk[0].height - 6) && shrunk[2].y == shrunk[1].y + 52, "\(shrunk)")
    }

    @Test(arguments: [("top", 50.0), ("middle", 100), ("bottom", 150)]) func theRestOfAStacksHeightGoesWhereItSays(anchor: String, top: Double) throws {
        #expect(try boxes(grouped(#""x": 10, "y": 50, "width": 120, "height": 200, "stack": 30, "anchor": "\#(anchor)""#, Self.block))[0].y == top)
    }

    @Test func aStackAlignsItsLayersAndTheirWords() throws {
        func aligned(_ align: String, _ text: String = "") throws -> [Layout.Box] {
            try boxes(grouped(#""x": 10, "y": 50, "width": 120, "height": 200, "stack": 30, "align": "\#(align)""#, Self.block.replacing(#""copy": "head""#, with: #""copy": "head"\#(text)"#)))
        }
        for box in try aligned("center") { #expect(abs(box.x + box.width / 2 - 70) <= 1) }
        for box in try aligned("right") { #expect(abs(box.x + box.width - 130) <= 1) }
        // Its own width and align win.
        #expect(try aligned("center", #", "align": "left""#)[0].x == 10)
        #expect(try aligned("right", #", "align": "left", "width": 100"#)[0].x == 30)
    }

    @Test func aNudgeInAStackMovesOneLayerOnly() throws {
        let plain = #""x": 10, "y": 50, "width": 120, "height": 200, "stack": 30"#, still = try boxes(grouped(plain, Self.block))
        let nudged = try boxes(grouped(plain, Self.block.replacing(#""gap": 6"#, with: #""gap": 6, "x": 3, "y": -4"#)))
        #expect(nudged[0] == still[0] && nudged[2] == still[2] && nudged[1].x == still[1].x + 3 && nudged[1].y == still[1].y - 4)
        // Turning and scaling don't change the room a layer takes, and which part of a text `y` places makes no difference.
        #expect(try boxes(grouped(plain, Self.block.replacing(#""copy": "sub""#, with: #""copy": "sub", "scale": 0.5, "rotate": 9, "anchor": "bottom""#)))[2] == still[2])
    }

    /// Every kind takes the height it is drawn with, also in a group that has none of its own.
    @Test func aStackTakesItsHeightFromItsContents() throws {
        let inner = ##"{ "type": "group", "stack": 10, "layers": [{ "style": "words", "copy": "head" }, { "type": "shape", "height": 15, "fill": "#0000FF" }] }"##
        let row = ##"{ "type": "group", "row": 5, "layers": [{ "style": "dot" }, { "type": "symbol", "symbol": "square.fill", "color": "#0000FF", "width": 10, "height": 40 }] }"##
        let all = ##"\##(inner), \##(row), { "type": "capture", "screen": "home", "crop": [0, 0, 4, 2], "width": 40 }, { "type": "device", "screen": "home", "frame": "simple", "width": 20 }, { "style": "dot" }"##
        let found = try boxes(grouped(#""x": 10, "y": 20, "width": 120, "stack": 8"#, all))
        // head; dot and symbol, in the middle of the higher; capture; device; dot
        #expect(Array(found.map(\.y).prefix(4)) == [20, 75 + 10, 75, 123], "\(found)")
        #expect(found[4].y == 123 + 20 + 8 && found[5].y == found[4].y + found[4].height + 8, "\(found)")
        // Without a height, `y` places the part that `anchor` says, as for a text.
        for (anchor, top) in [("top", 200.0), ("middle", 150), ("bottom", 100)] {
            #expect(try boxes(grouped(#""x": 10, "y": 200, "width": 120, "stack": 30, "anchor": "\#(anchor)""#, Self.block))[0].y == top)
        }
    }

    /// Its own height is what its fill covers. A shadow or a letter that reaches outside isn't cut.
    @Test func aStackIsFilledToItsHeightAndCutsNothing() throws {
        let shape = ##"{ "type": "shape", "width": 20, "height": 30, "fill": "#0000FF" }, { "type": "shape", "x": -15, "width": 20, "height": 30, "fill": "#0000FF" }"##
        for (more, outside) in [("", [0, 0, 255]), (#", "clip": true"#, [255, 0, 0])] {
            let compose = try grouped(##""x": 50, "y": 100, "width": 100, "stack": 10, "fill": "#00FF00"\##(more)"##, shape)
            #expect(try compose.run(locales: ["en"]).problems == [])
            let file = compose.project.out.appending(path: "en/main/01-one.png")
            #expect(try color(file, 120, 168) == [0, 255, 0] && color(file, 120, 172) == [255, 0, 0])
            #expect(try color(file, 40, 150) == outside)
        }
    }

    @Test func aStackHasToFit() throws {
        let problems = try grouped(#""x": 10, "y": 50, "width": 120, "height": 70, "stack": 30"#, Self.block).run(locales: ["en"]).problems
        #expect(problems.map(\.field) == ["slides.0.layers.0"] && problems.first?.message.contains("the stack is 30 px higher than its group") == true, "\(problems)")
        // Said once, also inside another.
        let inner = #"{ "type": "group", "height": 70, "stack": 30, "layers": [\#(Self.block)] }"#
        #expect(try grouped(#""x": 10, "y": 50, "width": 120, "stack": 30"#, inner).run(locales: ["en"]).problems.map(\.field) == ["slides.0.layers.0.layers.0"])
    }

    @Test func aLanguageCanHaveItsOwnGaps() throws {
        let compose = try grouped(#""x": 10, "y": 50, "width": 120, "height": 200, "stack": 30, "locales": { "pt-BR": { "stack": 10, "width": 140, "align": "right" } }"#, Self.block.replacing(#""gap": 6"#, with: #""gap": 6, "locales": { "pt-BR": { "gap": 9 } }"#))
        #expect(try boxes(compose).map(\.y) == [50, 78, 130])
        let own = try boxes(compose, "pt-BR")
        #expect(own.map(\.y) == [50, 81, 113] && own.allSatisfy { abs($0.x + $0.width - 150) <= 1 })
    }

    @Test(arguments: [(##""width": 9, "height": 9, "stack": -4"##, "{}", "stack"), (##""width": 9, "height": 9, "stack": 4, "row": 4"##, "{}", "stack"), (##""width": 9"##, "{}", "height"),
                      (##""width": 9, "height": 9"##, ##""gap": 4"##, "layers.0.gap"), (##""width": 9, "height": 9, "row": 4"##, ##""gap": 4"##, "layers.0.gap"), (##""width": 9, "stack": 4"##, ##""gap": -4"##, "layers.0.gap"),
                      (##""width": 9, "stack": 4"##, ##""stack": 4"##, "layers.0.stack")])
    func refusesAStackThatMakesNoSense(group: String, inner: String, field: String) throws {
        let layers = inner == "{}" ? "" : ##"{ "type": "shape", "width": 9, "height": 9, "fill": "#000000", \##(inner) }"##
        let error = #expect(throws: MontraError.self) { try grouped(group, layers).run() }
        #expect(error?.field == "slides.0.layers.0.\(field)", "\(String(describing: error))")
    }

    @Test func drawsSymbols() throws {
        let compose = try compose(with(##"{ "type": "symbol", "symbol": "square.fill", "color": "#0000FF", "x": 50, "y": 100, "width": 100 }"##))
        #expect(try compose.run(locales: ["en"]).problems == [])
        let file = compose.project.out.appending(path: "en/main/01-one.png")
        #expect(try color(file, 100, 140) == [0, 0, 255])
        #expect(try color(file, 20, 140) == [255, 0, 0])
        // With a height it keeps its shape, in the middle.
        let tall = try self.compose(with(##"{ "type": "symbol", "symbol": "square.fill", "color": "#0000FF", "x": 50, "y": 100, "width": 60, "height": 200 }"##))
        #expect(try tall.run(locales: ["en"]).problems == [])
        #expect(try color(file, 80, 200) == [0, 0, 255])
        #expect(try color(file, 80, 120) == [255, 0, 0])
        let wrong = try self.compose(with(##"{ "type": "symbol", "symbol": "no.such.symbol", "color": "#0000FF", "width": 100 }"##))
        #expect(try wrong.check(locales: ["en"]).problems.first?.field?.hasSuffix(".symbol") == true)
    }

    @Test(arguments: [("\"placement\": \"header\"", nil), ("\"deviceType\": \"IPHONE_69\", \"order\": [1, 2]", nil), ("\"placement\": \"banner\"", "store.placement"),
                      ("\"placement\": \"header\", \"deviceType\": \"IPHONE_69\"", "store"), ("\"order\": [1]", "store"), ("\"deviceType\": \"IPHONE_69\", \"poster\": 1", "store.poster"), ("\"placement\": \"search\", \"order\": [1]", "store.order")])
    func storeIsOnePlace(_ store: String, _ field: String?) throws {
        let set = slides.replacing("\"device\": \"phone\",", with: "\"device\": \"phone\", \"store\": { \"provider\": \"app-store\", \(store) },")
        #expect(try compose(set).check(locales: ["en"]).problems.first?.field == field)
    }

    @Test func schemaMatches() throws {
        let file = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../schema/set.schema.json")
        let schema = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        func keys(_ path: String) throws -> Set<String> {
            let node = path.split(separator: "/").reduce(schema as Any) { ($0 as? [String: Any])?[String($1)] as Any }
            return Set(try #require(node as? [String: Any]).keys)
        }
        // Mirror sees every field, set or not.
        func fields(_ value: Any) -> Set<String> { Set(Mirror(reflecting: value).children.compactMap { $0.label.map { String($0.trimmingPrefix("_")) } }) } // `_`: one that can have keyframes
        let layer = try JSON.decoder().decode(Layer.self, from: Data(##"{ "type": "shape", "width": 1, "motion": "m", "stroke": { "width": 1, "color": "#000000" }, "shadow": { "color": "#000000" }, "strong": {}, "fill": { "gradient": "linear", "stops": [{ "at": 0, "color": "#000000" }] } }"##.utf8))
        let set = try JSON.decoder().decode(SlideSet.self, from: Data(##"{ "canvas": [], "device": "", "store": { "provider": "", "deviceType": "" }, "music": { "src": "" }, "slides": [{ "id": "", "background": "#000000", "layers": [] }] }"##.utf8))
        #expect(try keys("$defs/fields/properties") == fields(layer).union(["style", "locales"]))
        #expect(try keys("$defs/fields/properties/stroke/properties") == fields(layer.stroke!))
        #expect(try keys("$defs/fields/properties/shadow/properties") == fields(layer.shadow!))
        let motion = try #require(((schema["$defs"] as? [String: Any])?["motion"] as? [String: Any])?["anyOf"] as? [[String: Any]])
        #expect(Set(try #require(motion.last?["properties"] as? [String: Any]).keys) == fields(layer.motion!.list[0]).subtracting(["place"]))
        guard case .gradient(let gradient)? = layer.fill else { Issue.record("not a gradient"); return }
        #expect(try keys("$defs/fields/properties/strong/properties") == fields(layer.strong!))
        #expect(try keys("$defs/gradient/properties") == fields(gradient))
        #expect(try keys("$defs/gradient/properties/stops/items/properties") == fields(gradient.stops[0]))
        #expect(try keys("properties") == fields(set).subtracting(["schema", "localCrops"]).union(["$schema", "styles"]))
        #expect(try keys("properties/store/properties") == fields(set.store!))
        #expect(try keys("properties/music/properties") == fields(set.music!))
        let rules = try JSON.decoder().decode(Rules.self, from: Data("{}".utf8))
        #expect(try keys("properties/rules/properties") == fields(rules))
        #expect(try keys("properties/slides/items/properties") == fields(set.slides[0]))
    }
}
