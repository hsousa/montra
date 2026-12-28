import Foundation
import Testing
@testable import MontraCompose
@testable import MontraCore

private let swoop = #"{ "duration": 2, "direction": "up", "keys": { "x": [[0, 0.1], [1, 0]], "y": [[0, 0.5], [1, 0]], "turn": [[0, -80], [1, 0]], "tilt": [[0, 10], [1, 0]], "rotate": [[0, 20], [1, 0]], "scale": [[0, 0.5], [1, 1]], "opacity": [[0, 0], [1, 1]] } }"#

@Suite struct MotionTests {
    let root = scratch()
    private var added: URL { root.appending(path: "added") }

    private func write(_ text: String, _ file: URL) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: file)
    }

    /// An app with a video of one slide of 4 seconds.
    private func app(in name: String = "app", canvas: String = "[200, 400]", _ layers: String, motion: String? = swoop, slide: String = #""duration": 4,"#) throws -> Compose {
        let project = Project(root: root.appending(path: name), config: try Project.parse(Data(sample.utf8)))
        try write(##"{ "canvas": \##(canvas), "device": "phone", "locales": ["en"], "slides": [{ "id": "one", \##(slide) "background": "#000000", "layers": [\##(layers)] }] }"##, project.screenshots.appending(path: "sets/clip.json"))
        for locale in ["en", "pt-BR"] { try write(#"{ "clip": { "one": "Hello" } }"#, project.screenshots.appending(path: "strings/\(locale).json")) }
        if let motion { try write(motion, project.screenshots.appending(path: "motions/swoop.json")) }
        return Compose(project: project, store: Store(root: root.appending(path: "store")), motions: MotionLibrary(root: added))
    }
    private func shape(_ motion: String, _ more: String = "") -> String { ##"{ "type": "shape", "x": 40, "y": 100, "width": 100, "height": 50, "fill": "#FFFFFF", \##(more) "motion": \##(motion) }"## }

    private func layer(_ compose: Compose) throws -> Layer {
        let set = try SlideSet.load(compose.project.screenshots.appending(path: "sets/clip.json"), locale: "en", locales: ["en", "pt-BR"])
        return try compose.moved(set, "clip").slides[0].layers[0]
    }

    @Test func goesOnTopOfTheLayersOwn() throws {
        let moved = try layer(app(shape(#""swoop""#, #""start": 1, "rotate": 5, "scale": 2, "opacity": 0.8, "turn": [[1, 0], [3, 40]],"#)))
        #expect(moved.at(0.5) == nil)
        let first = try #require(moved.at(1)), half = try #require(moved.at(2)), last = try #require(moved.at(3))
        #expect([first.x, first.y, first.rotate, first.scale, first.opacity, first.turn, first.tilt] == [60, 300, 25, 1, 0, -80, 10])
        #expect([half.x, half.y, half.rotate, half.scale, half.opacity, half.turn, half.tilt] == [50, 200, 15, 1.5, 0.4, -20, 5])
        #expect([last.x, last.y, last.rotate, last.scale, last.opacity, last.turn, last.tilt] == [40, 100, 5, 2, 0.8, 40, 0])
        #expect(last.motion == nil)
    }

    /// Where it starts, seen from its place, and how it is turned there.
    @Test(arguments: [("up", [20, 200, -80, 20]), ("down", [20, -200, -80, 20]), ("right", [-100, 40, -80, 20]), ("left", [100, 40, 80, -20])])
    func directionTurnsThePath(_ direction: String, _ expected: [Double]) throws {
        let first = try #require(layer(app(shape(#"{ "name": "swoop", "direction": "\#(direction)" }"#))).at(0))
        #expect(zip([first.x! - 40, first.y! - 100, first.turn!, first.rotate!], expected).allSatisfy { abs($0 - $1) < 1e-9 }, "\([first.x! - 40, first.y! - 100, first.turn!, first.rotate!])")
    }

    @Test func leftMirrorsRightWhicheverItIsWrittenFor() throws {
        for (written, asked) in [("right", "left"), ("left", "right")] {
            let file = swoop.replacing(#""up""#, with: "\"\(written)\"")
            let own = try #require(layer(app(shape(#""swoop""#), motion: file)).at(0)), other = try #require(layer(app(shape(#"{ "name": "swoop", "direction": "\#(asked)" }"#), motion: file)).at(0))
            #expect([own.x! - 40, own.y!, own.turn!, own.rotate!, own.tilt!] == [-(other.x! - 40), other.y!, -other.turn!, -other.rotate!, other.tilt!])
            #expect(own.x == 60 && own.turn == -80)
        }
    }

    @Test func repeatsAsOftenAsItIsTold() throws {
        let twice = try layer(app(shape(#"{ "name": "swoop", "duration": 1, "repeat": 2 }"#)))
        #expect([0, 0.5, 1, 1.5, 2, 3.5].map { twice.at($0)?.y } == [300, 200, 300, 200, 100, 100])
        let always = try layer(app(shape(#"{ "name": "swoop", "duration": 1, "repeat": true }"#)))
        #expect([0.5, 1.5, 3.5].map { always.at($0)?.y } == [200, 200, 200])
        let own = try layer(app(shape(#""swoop""#), motion: swoop.replacing(#""duration": 2"#, with: #""duration": 1, "repeat": 3"#)))
        #expect(own.at(2.5)?.y == 200 && own.at(3)?.y == 100)
    }

    /// The same file, unchanged, in two apps with different canvases.
    @Test func worksOnAnyCanvasAndLayer() throws {
        let file = root.appending(path: "shared/swoop.json")
        try write(#"{ "duration": 1, "direction": "up", "keys": { "y": [[0, 0.8], [1, 0, "easeOut"]] } }"#, file)
        #expect(try MotionLibrary(root: added).add([file]).added.map(\.name) == ["swoop"])
        let words = ##"{ "type": "text", "x": 10, "y": 200, "width": 180, "size": 20, "color": "#FFFFFF", "motion": "swoop" }"##
        let group = ##"{ "type": "group", "x": 0, "y": 0, "width": 100, "height": 100, "motion": "swoop", "layers": [{ "type": "text", "width": 100, "size": 20, "color": "#FFFFFF" }] }"##
        for (name, canvas, height) in [("tall", "[200, 400]", 400.0), ("wide", "[1920, 1080]", 1080)] {
            for (kind, layers, start) in [("text", words, 200.0), ("group", group, 0)] {
                let compose = try app(in: "\(name)-\(kind)", canvas: canvas, layers, motion: nil, slide: #""duration": 3, "stills": [0, 2],"#)
                #expect(try compose.check(locales: ["en"]).problems == [])
                #expect(try compose.run().problems == [])
                let layout = try #require(Layout.load(compose.project.out.appending(path: "en/clip")))
                let at = layout.slides.compactMap { $0.layers.first?.box.y }
                #expect(at.count == 2 && abs(at[1] - start) <= 1 && abs(at[0] - start - 0.8 * height) <= 1, "\(name) \(kind): \(at)")
            }
        }
    }

    @Test func anEditOfTheFileDrawsAgain() throws {
        let layers = shape(#""swoop""#), slide = #""duration": 4, "stills": [1],"#
        #expect(try app(layers, slide: slide).run().composed == 1)
        #expect(try app(layers, slide: slide).run().composed == 0)
        // Between the moments that are looked at for the video, too.
        let recipe = { try #require(Layout.load(root.appending(path: "app/.montra/out/en/clip"))?.video?.recipe) }, before = try recipe()
        #expect(try app(layers, motion: swoop.replacing("[[0, 0.5], [1, 0]]", with: "[[0, 0.5], [0.501, 0.3], [0.502, 0.25], [1, 0]]"), slide: slide).run().problems == [])
        #expect(try recipe() != before)
        // What it is about changes nothing.
        #expect(try app(layers, motion: swoop.replacing(#"{ "duration""#, with: #"{ "about": "Up", "duration""#), slide: slide).run().composed == 0)
        #expect(try recipe() == before)
    }

    @Test func theAppsOwnWins() throws {
        let compose = try app(shape(#""swoop""#))
        let brought = root.appending(path: "brought")
        try write(swoop.replacing(#""duration": 2"#, with: #""duration": 3"#), added.appending(path: "swoop.json"))
        try write(swoop.replacing(#""duration": 2"#, with: #""duration": 4"#), brought.appending(path: "swoop.json"))
        try write(swoop, brought.appending(path: "drift.json"))
        var library = MotionLibrary(root: added, bundled: brought)
        #expect(try library.list().map(\.name) == ["drift", "swoop"])
        #expect(try library.load("swoop", at: ("", "")).duration == 3)
        #expect(try library.with(compose.project).load("swoop", at: ("", "")).duration == 2)
        library.root = root.appending(path: "none")
        #expect(try library.load("swoop", at: ("", "")).duration == 4)
        // The disk doesn't mind, but the next Mac's may.
        #expect(throws: MontraError.self) { try library.load("Swoop", at: ("", "")) }
    }

    @Test func saysWhereItLooked() throws {
        let compose = try app(shape(#""swop""#) + "," + shape(#""gone""#))
        let problems = try compose.check(locales: ["en"]).problems
        #expect(problems.map(\.field) == ["slides.0.layers.0.motion", "slides.0.layers.1.motion"])
        #expect(problems.allSatisfy { $0.status == .missing && $0.file == "screenshots/sets/clip.json" })
        #expect(problems[0].message.contains("swop") && problems[0].message.contains("screenshots/motions") && problems[0].message.contains("added"))
        #expect(problems[0].fix.contains("Use one of: swoop"))
        #expect(throws: MontraError.self) { try compose.run() }
    }

    @Test func addsFilesAndFolders() throws {
        let folder = root.appending(path: "download"), library = MotionLibrary(root: added)
        try write(swoop, folder.appending(path: "in/My_Swoop.json"))
        try write(#"{ "canvas": [1, 1] }"#, folder.appending(path: "set.json"))
        let (new, skipped) = try library.add([folder])
        #expect(new.map(\.name) == ["My_Swoop"] && skipped.count == 1 && skipped[0].hasPrefix("set.json: "))
        #expect(try Data(contentsOf: added.appending(path: "My_Swoop.json")) == Data(swoop.utf8))
        #expect(throws: MontraError.self) { try library.add([folder.appending(path: "set.json")]) }
        #expect(throws: MontraError.self) { try library.add([folder.appending(path: "none.json")]) }
    }

    @Test(arguments: [(#"{ "duration": 0, "keys": { "y": [[0, 1], [1, 0]] } }"#, "duration"), (#"{ "duration": 1, "keys": {} }"#, "keys"), (#"{ "duration": 1, "keys": { "y": [[0, 1], [2, 0]] } }"#, "keys.y"),
                      (#"{ "duration": 1, "keys": { "y": [] } }"#, "keys.y"), (#"{ "duration": 1, "keys": { "y": [[0, 1], [1, 0.2]] } }"#, "keys.y"), (#"{ "duration": 1, "keys": { "scale": [[0, 1], [1, 0]] } }"#, "keys.scale"),
                      (#"{ "duration": 1, "keys": { "opacity": [[0, 2], [1, 1]] } }"#, "keys.opacity"), (#"{ "duration": 1, "keys": { "width": [[0, 2], [1, 1]] } }"#, "keys.width"),
                      (#"{ "duration": 1, "repeat": 0, "keys": { "y": [[0, 1], [1, 0]] } }"#, "repeat"), (#"{ "duration": 1, "direction": "north", "keys": { "y": [[0, 1], [1, 0]] } }"#, "direction")])
    func saysWhatIsWrongWithAFile(_ text: String, _ field: String) throws {
        let error = #expect(throws: MontraError.self) { try Motion.read(Data(text.utf8), file: "x.json") }
        #expect(error?.field == field && error?.file == "x.json" && error?.fix.isEmpty == false)
    }

    @Test(arguments: [(#"{ "name": "swoop", "direcion": "left" }"#, "", "motion.direcion"), (#"{ "name": "swoop", "found": {} }"#, "", "motion.found"), (#"{ "name": "swoop", "duration": 0 }"#, "", "motion.duration"),
                      (#"{ "name": "swoop", "repeat": 3 }"#, "", "motion"), (#""swoop""#, #""start": 3,"#, "motion"), (#"{ "duration": 1 }"#, "", "motion.name")])
    func saysWhatIsWrongInASet(_ motion: String, _ more: String, _ field: String) throws {
        #expect(try app(shape(motion, more)).check(locales: ["en"]).problems.map(\.field) == ["slides.0.layers.0.\(field)"])
    }

    @Test func otherMistakes() throws {
        let still = try app(shape(#""swoop""#), slide: "").check(locales: ["en"]).problems
        #expect(still.map(\.field) == ["slides.0.layers.0.motion"] && still[0].message == "only for a video")
        let straight = swoop.replacing(#""direction": "up", "#, with: "")
        #expect(try app(shape(#""swoop""#), motion: straight).check(locales: ["en"]).problems == [])
        #expect(try app(shape(#"{ "name": "swoop", "direction": "left" }"#), motion: straight).check(locales: ["en"]).problems.map(\.field) == ["slides.0.layers.0.motion.direction"])
        // 75 is fine, and so are the motion's 10, but not together.
        let device = { (tilt: Int) in #"{ "type": "model", "model": "m", "screen": "home", "width": 100, "tilt": \#(tilt), "motion": "swoop" }"# }
        #expect(throws: MontraError.self) { try self.layer(self.app(device(75))) }
        #expect(try layer(app(device(60))).at(0)?.tilt == 70)
    }

    @Test func schemaMatches() throws {
        let file = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../schema/motion.schema.json")
        let schema = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any]), properties = try #require(schema["properties"] as? [String: Any])
        func fields(_ value: Any) -> Set<String> { Set(Mirror(reflecting: value).children.compactMap(\.label)) }
        let motion = try Motion.read(Data(swoop.utf8), file: "")
        #expect(Set(properties.keys) == fields(motion).subtracting(["schema"]).union(["$schema"]))
        #expect(Set(try #require((properties["keys"] as? [String: Any])?["properties"] as? [String: Any]).keys) == fields(motion.keys))
    }

    @Test func theExamplesIsAMotion() throws {
        let folder = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../Example/screenshots/motions")
        #expect(try MotionLibrary(root: folder).list().map(\.name) == ["swoop"])
    }
}
