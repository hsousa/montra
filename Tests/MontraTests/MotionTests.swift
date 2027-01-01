import Foundation
import Testing
@testable import MontraCompose
@testable import MontraCore

private let swoop = #"{ "duration": 2, "direction": "up", "keys": { "x": [[0, 0.1], [1, 0]], "y": [[0, 0.5], [1, 0]], "turn": [[0, -80], [1, 0]], "tilt": [[0, 10], [1, 0]], "rotate": [[0, 20], [1, 0]], "scale": [[0, 0.5], [1, 1]], "opacity": [[0, 0], [1, 1]] } }"#

@Suite struct MotionTests {
    let root = scratch()
    private var added: URL { root.appending(path: "added") }

    fileprivate func write(_ text: String, _ file: URL) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: file)
    }

    /// An app with a video of one slide of 4 seconds.
    fileprivate func app(in name: String = "app", canvas: String = "[200, 400]", _ layers: String, motion: String? = swoop, slide: String = #""duration": 4,"#) throws -> Compose {
        let project = Project(root: root.appending(path: name), config: try Project.parse(Data(sample.utf8)))
        try write(##"{ "canvas": \##(canvas), "device": "phone", "locales": ["en"], "slides": [{ "id": "one", \##(slide) "background": "#000000", "layers": [\##(layers)] }] }"##, project.screenshots.appending(path: "sets/clip.json"))
        for locale in ["en", "pt-BR"] { try write(#"{ "clip": { "one": "Hello" } }"#, project.screenshots.appending(path: "strings/\(locale).json")) }
        if let motion { try write(motion, project.screenshots.appending(path: "motions/swoop.json")) }
        return Compose(project: project, store: Store(root: root.appending(path: "store")), motions: MotionLibrary(root: added))
    }
    fileprivate func shape(_ motion: String, _ more: String = "") -> String { ##"{ "type": "shape", "x": 40, "y": 100, "width": 100, "height": 50, "fill": "#FFFFFF", \##(more) "motion": \##(motion) }"## }

    fileprivate func layer(_ compose: Compose) throws -> Layer {
        let set = try SlideSet.load(compose.project.screenshots.appending(path: "sets/clip.json"), locale: "en", locales: ["en", "pt-BR"])
        return try compose.moved(set, "clip").slides[0].layers[0]
    }

    @Test func goesOnTopOfTheLayersOwn() throws {
        let moved = try layer(app(shape(#""swoop""#, #""start": 1, "rotate": 5, "scale": 2, "opacity": 0.8, "turn": [[1, 0], [3, 40]],"#)))
        #expect(moved.at(0.5) == nil)
        let first = try #require(moved.at(1)), half = try #require(moved.at(2)), last = try #require(moved.at(3))
        #expect([first.x, first.y, first.rotate, first.scale, first.opacity, first.turn, first.tilt] == [60, 300, 25, 1, 0, -80, 10])
        #expect([half.x, half.y, half.rotate, half.scale, half.opacity, half.turn, half.tilt] == [50, 200, 15, 1.5, 0.4, -20, 5])
        #expect([last.x, last.y, last.rotate, last.scale, last.opacity, last.turn, last.tilt ?? 0] == [40, 100, 5, 2, 0.8, 40, 0])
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

    @Test(arguments: [(#"{ "name": "swoop", "direcion": "left" }"#, "", "motion.direcion"), (#"{ "name": "swoop", "place": {} }"#, "", "motion.place"), (#"{ "name": "swoop", "duration": 0 }"#, "", "motion.duration"),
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
        #expect(Set(properties.keys) == fields(motion).subtracting(["schema", "steps"]).union(["$schema"]))
        #expect(Set(try #require((properties["keys"] as? [String: Any])?["properties"] as? [String: Any]).keys) == fields(motion.keys))
    }

    @Test func theExamplesIsAMotion() throws {
        let folder = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../Example/screenshots/motions")
        #expect(try MotionLibrary(root: folder).list().map(\.name) == ["swoop"])
    }
}

@Suite struct FormulaTests {
    @Test(arguments: [("1 + 2 * 3", 7.0), ("(1 + 2) * 3", 9), ("-2 ^ 2", -4), ("2 ^ -1", 0.5), ("2 ^ 3 ^ 2", 512), ("10 - 3 - 2", 5), ("8 / 4 / 2", 1), ("-1 % 4", 3), (".5 + 1.25", 1.75), ("2 - -a", 5), ("a * -2", -6),
                      ("if(a > 2, 10, 20)", 10), ("if(a <= 2, 10, 20)", 20), ("clamp(a, 0, 1)", 1), ("mix(10, 20, 0.25)", 12.5), ("max(1, a, 2)", 3), ("cos(tau / 2)", -1), ("easeOut(0.5)", 0.875), ("smooth(7)", 1), ("hypot(a, 4)", 5), ("floor(-0.5)", -1)])
    func works(_ text: String, _ value: Double) throws { #expect(try abs(Formula(text).value(["a": 3]) - value) < 1e-12) }

    @Test(arguments: ["", "1 +", "(1", "1)", "1 2", "sin", "sin()", "sin(1, 2)", "atan2(1)", "exec(1)", "a.b", "a; b", "\"a\"", "1 < 2 < 3", "2 * * 3", "a = 1", String(repeating: "(", count: 1000) + "1" + String(repeating: ")", count: 900),
                      String(repeating: "2^", count: 900) + "2", String(repeating: "1+", count: 1500) + "1"])
    func refuses(_ text: String) { #expect(throws: Formula.Mistake.self) { try Formula(text) } }

    @Test func chanceIsAlwaysTheSame() throws {
        let values = try (0..<100).map { try Formula("random(i)").value(["i": Double($0)]) }
        #expect(try values == (0..<100).map { try Formula("random(i)").value(["i": Double($0)]) } && Set(values).count == 100 && values.allSatisfy { (0..<1).contains($0) })
        #expect(abs(values.reduce(0, +) / 100 - 0.5) < 0.1)
        // What a build of montra gives, the next has to give too.
        #expect(abs(values[1] - 0.5345422839126993) < 1e-12)
    }
}

extension MotionTests {
    private static let orbit = #"{ "duration": 4, "settings": { "across": 0.25, "turns": 1 }, "let": { "angle": "start + tau * turns * t", "start": "tau * i / n" }, "keys": { "x": "0.5 + across * cos(angle) - x", "y": "0.5 + 0.2 * sin(angle) - y" } }"#
    private func dots(_ motion: String, _ inner: String = "") -> String {
        let dot = { (x: Int) in ##"{ "type": "shape", "x": \##(x), "y": 40, "width": 20, "height": 20, "fill": "#FFFFFF"\##(inner) }"## }
        return ##"{ "type": "group", "width": 200, "height": 400, "motion": \##(motion), "layers": [\##(dot(0)), \##(dot(30))] }"##
    }
    private func layers(_ layer: Layer, _ time: Double) -> [Layer?] { layer.layers!.map { $0.at(time) } }

    /// Two dots, wherever they are placed, go round the middle of the canvas opposite each other.
    @Test func aFormulaKnowsWhereALayerIsAndWhichOne() throws {
        let group = try layer(app(dots(#"{ "name": "swoop", "each": 0, "settings": { "across": 0.4 } }"#), motion: Self.orbit))
        #expect(group.motion == nil)
        for (time, x, y) in [(0.0, 80.0, 0.0), (1, 0, 80), (2, -80, 0)] {
            let now = layers(group, time).map { [$0!.x! + 10 - 100, $0!.y! + 10 - 200] }
            #expect(abs(now[0][0] - x) < 1e-9 && abs(now[0][1] - y) < 1e-9 && abs(now[1][0] + x) < 1e-9 && abs(now[1][1] + y) < 1e-9, "\(time): \(now)")
        }
    }

    /// A row places its layers later, so a formula can't know where one is. Other motions work there.
    @Test func aRowsLayersTakeMotionsButNotOnesThatAskWhereTheyAre() throws {
        let row = dots(#"{ "name": "swoop", "each": 0 }"#).replacing(#""height": 400,"#, with: #""height": 400, "row": 10,"#)
        #expect(try app(row, motion: Self.orbit).check(locales: ["en"]).problems.map(\.field) == ["slides.0.layers.0.motion"])
        #expect(try app(row, motion: #"{ "duration": 1, "keys": { "y": [[0, 0.5], [1, 0]] } }"#).check(locales: ["en"]).problems == [])
        let stack = row.replacing("\"row\"", with: "\"stack\"")
        #expect(try app(stack, motion: Self.orbit).check(locales: ["en"]).problems.map(\.field) == ["slides.0.layers.0.motion"])
        #expect(try app(stack, motion: #"{ "duration": 1, "keys": { "y": [[0, 0.5], [1, 0]] } }"#).check(locales: ["en"]).problems == [])
    }

    @Test func aLayerKeepsItsPlaceInARowWhileItIsAway() throws {
        let icon = ##"{ "type": "shape", "width": [[0, 20], [2, 60]], "height": 30, "fill": "#FFFFFF", "end": 1 }"##, word = ##"{ "type": "text", "width": 100, "size": 20, "color": "#FFFFFF" }"##
        let compose = try app(##"{ "type": "group", "x": 10, "y": 100, "width": 180, "height": 80, "row": 8, "layers": [\##(icon), \##(word)] }"##, motion: nil, slide: #""duration": 4, "stills": [0, 0.5, 3],"#)
        #expect(try compose.run().problems == [])
        let layout = try #require(Layout.load(compose.project.out.appending(path: "en/clip")))
        #expect(layout.slides.map { $0.layers.first { $0.text != nil }?.box.x } == [38, 48, 78])
    }

    /// One that grows pushes what is below, also before it comes and after it goes. One that only moves doesn't.
    @Test func aLayerKeepsItsPlaceInAStackWhileItIsAway() throws {
        func tops(_ art: String, stills: String) throws -> [Double?] {
            let word = ##"{ "type": "text", "size": 20, "color": "#FFFFFF" }"##
            let compose = try app(in: "app\(stills.count)\(art.count)", ##"{ "type": "group", "x": 10, "y": 100, "width": 180, "stack": 8, "layers": [{ "type": "shape", "width": 20, "fill": "#FFFFFF", \##(art) }, \##(word)] }"##, slide: #""duration": 4, "stills": \#(stills),"#)
            #expect(try compose.run().problems == [])
            return try #require(Layout.load(compose.project.out.appending(path: "en/clip"))).slides.map { $0.layers.first { $0.text != nil }?.box.y }
        }
        #expect(try tops(#""height": [[0, 20], [2, 60]], "end": 1"#, stills: "[0, 0.5, 3]") == [128, 138, 168])
        #expect(try tops(#""height": 20, "motion": "swoop""#, stills: "[0, 1, 3.5]") == [128, 128, 128])
    }

    /// What isn't there still decides where the others are, so two moments without it can look different.
    @Test(arguments: [("row", "width", "height"), ("stack", "height", "width")]) func drawsAgainWhenALayerThatIsAwayPushes(field: String, grows: String, stays: String) throws {
        let away = ##"{ "type": "shape", "\##(grows)": [[0, 20], [4, 100]], "\##(stays)": 20, "fill": "#FFFFFF", "end": 0.5 }"##, other = ##"{ "type": "shape", "width": 20, "height": 20, "fill": "#FFFFFF" }"##
        let compose = try app(##"{ "type": "group", "width": 200, "height": 200, "\##(field)": 8, "layers": [\##(away), \##(other)] }"##, motion: nil, slide: #""duration": 4, "stills": [1, 3],"#)
        let result = try compose.run()
        #expect(result.problems == [] && result.composed == 2, "\(result)")
    }

    @Test func theLayersOfAGroupTakeTurns() throws {
        let file = #"{ "duration": 1, "keys": { "y": [[0, 0.5], [1, 0]] } }"#
        let come = try layer(app(dots(#"{ "name": "swoop", "each": 0.5, "delay": 1 }"#), motion: file))
        #expect([0, 1.5, 2, 2.5].map { layers(come, $0).map { $0!.y! } } == [[240, 240], [140, 240], [40, 140], [40, 40]])
        // The last one is done when they all go.
        let leave = try layer(app(dots(#"{ "name": "swoop", "each": 0.5, "leave": true }"#), motion: file))
        #expect([0, 2.5, 3, 3.5].map { layers(leave, $0).map { $0!.y! } } == [[40, 40], [40, 40], [140, 40], [240, 140]])
        #expect(try app(dots(#"{ "name": "swoop", "each": 4 }"#), motion: file).check(locales: ["en"]).problems.map(\.field) == ["slides.0.layers.0.motion"])
    }

    @Test func leavesBackwards() throws {
        let gone = try layer(app(shape(#"{ "name": "swoop", "leave": true, "duration": 1 }"#, #""start": 0.5, "end": 3,"#)))
        #expect([0.5, 2, 2.5].map { gone.at($0)?.y } == [100, 100, 200] && gone.at(3) == nil)
        #expect(try abs(#require(gone.at(2.999)?.y) - 299.8) < 1e-6)
    }

    /// Both work from where the layer is placed, not from each other.
    @Test func severalAddUp() throws {
        let compose = try app(shape(#"["swoop", { "name": "bob", "settings": { "high": 0.1 } }, { "name": "swoop", "duration": 1, "leave": true }]"#))
        try write(#"{ "duration": 1, "repeat": true, "settings": { "high": 0.01 }, "keys": { "y": "if(y < 0.32, high, 100)", "scale": "0.5" } }"#, compose.project.screenshots.appending(path: "motions/bob.json"))
        let moved = try layer(compose)
        #expect([0, 1, 2, 3.5].map { moved.at($0)?.y } == [340, 240, 140, 240])
        #expect(moved.at(1)?.scale == 0.375)
    }

    /// What a layer is in shows later, and goes sooner.
    @Test func playsFromWhenItCanBeSeen() throws {
        let group = ##"{ "type": "group", "width": 200, "height": 400, "start": 1, "end": 3.5, "layers": [\##(shape(#"{ "name": "swoop", "duration": 1 }"#)), \##(shape(#"{ "name": "swoop", "duration": 1, "leave": true }"#))] }"##
        #expect(try [1, 1.5, 2, 3].map { layers(try layer(app(group)), $0).map { $0!.y! } } == [[300, 100], [200, 100], [100, 100], [100, 200]])
        #expect(try app(group.replacing(#""end": 3.5"#, with: #""end": 1.5"#)).check(locales: ["en"]).problems.count == 2)
    }

    @Test(arguments: [(#""settings": { "sin": 1 }, "keys": { "y": "t" }"#, "settings.sin"), (#""settings": { "x": 1 }, "keys": { "y": "t" }"#, "settings.x"), (#""settings": { "a b": 1 }, "keys": { "y": "t" }"#, "settings.a b"),
                      (#""settings": { "a": 1 }, "let": { "a": "1" }, "keys": { "y": "t" }"#, "let.a"), (#""let": { "a": "b", "b": "a" }, "keys": { "y": "a" }"#, "let"), (#""let": { "a": "a" }, "keys": { "y": "a" }"#, "let"),
                      (#""keys": { "y": "t * wide" }"#, "keys.y"), (#""let": { "a": "wide" }, "keys": { "y": "t" }"#, "let.a"), (#""keys": { "y": "t *" }"#, "keys.y"), (#""direction": "up", "keys": { "y": "0.5 - y" }"#, "direction")])
    func saysWhatIsWrongWithFormulas(_ text: String, _ field: String) throws {
        let error = #expect(throws: MontraError.self) { try Motion.read(Data(#"{ "duration": 1, \#(text) }"#.utf8), file: "x.json") }
        #expect(error?.field == field, "\(String(describing: error))")
    }

    @Test(arguments: [(#"{ "name": "swoop", "settings": { "wide": 1 } }"#, #""y": "t""#, "motion.settings.wide"), (#"{ "name": "swoop", "each": 1 }"#, #""y": "t""#, "motion.each"), (#"["swoop", { "name": "swoop", "each": 1 }]"#, #""y": "t""#, "motion.1.each"),
                      (#"{ "name": "swoop", "leave": true, "delay": 1 }"#, #""y": "t""#, "motion.delay"), (#"{ "name": "swoop", "leave": true, "repeat": true }"#, #""y": "t""#, "motion.leave"), (#"{ "name": "swoop", "delay": 3.5 }"#, #""y": "t""#, "motion"),
                      (#"[{ "name": "swoop", "dealy": 1 }]"#, #""y": "t""#, "motion.0.dealy"),
                      (#""swoop""#, #""y": "1 / floor(t)""#, "motion"), (#""swoop""#, #""scale": "t - 0.5""#, "motion"), (#""swoop""#, #""opacity": "2 * t""#, "motion")])
    func saysWhatAFormulaDoesWrong(_ motion: String, _ keys: String, _ field: String) throws {
        let problems = try app(shape(motion), motion: #"{ "duration": 1, "keys": { \#(keys) } }"#).check(locales: ["en"]).problems
        #expect(problems.map(\.field) == ["slides.0.layers.0.\(field)"], "\(problems)")
    }

    @Test func aCentreNeedsAHeight() throws {
        let words = ##"{ "type": "text", "x": 10, "y": 20, "width": 180, "size": 20, "color": "#FFFFFF", "motion": "swoop" }"##
        let compose = try app(words, motion: #"{ "duration": 1, "keys": { "y": "0.5 - y" } }"#)
        #expect(try compose.check(locales: ["en"]).problems.map(\.field) == ["slides.0.layers.0.motion"])
        #expect(try app(words, motion: #"{ "duration": 1, "keys": { "x": "0.5 - x" } }"#).check(locales: ["en"]).problems == [])
    }

    @Test func aSettingDrawsAgain() throws {
        let draw = { (across: Double) in try self.app(self.dots(#"{ "name": "swoop", "each": 0, "settings": { "across": \#(across) } }"#), motion: Self.orbit, slide: #""duration": 4, "stills": [1.5],"#).run() }
        #expect(try draw(0.2).composed == 1 && draw(0.2).composed == 0 && draw(0.3).composed == 1)
    }

    private static let shift = #"{ "duration": 1, "settings": { "far": 0.1, "down": { "default": 0.1, "about": "Shares of the canvas." } }, "keys": { "x": "far", "y": "down" } }"#

    /// The layer's own, then the slide's, then the file's.
    @Test func aSlideSetsWhatItsMotionsShare() throws {
        let slide = #""duration": 4, "settings": { "far": 0.2 },"#
        let own = try layer(app(shape(#"{ "name": "swoop", "settings": { "far": 0.3 } }"#), motion: Self.shift, slide: slide)).at(0)
        #expect(own?.x == 100 && own?.y == 140)
        #expect(try layer(app(shape(#""swoop""#), motion: Self.shift, slide: slide)).at(0)?.x == 80)
        #expect(try layer(app(shape(#""swoop""#), motion: Self.shift)).at(0)?.x == 60)
        // Also those in a group, and the ones the group gives them.
        for group in [dots(#"{ "name": "swoop", "each": 0 }"#), dots(#""still""#, #", "motion": "swoop""#)] {
            let compose = try app(group, motion: Self.shift, slide: slide)
            try write(#"{ "duration": 1, "keys": { "x": "0" } }"#, compose.project.screenshots.appending(path: "motions/still.json"))
            #expect(try compose.check(locales: ["en"]).problems == [])
            #expect(try layers(layer(compose), 0).map { $0?.x } == [40, 70])
        }
    }

    @Test func aSlidesSettingHasToBeSomeMotions() throws {
        let slide = #""duration": 4, "settings": { "fra": 0.2 },"#
        let problems = try app(shape(#""swoop""#), motion: Self.shift, slide: slide).check(locales: ["en"]).problems
        #expect(problems.map(\.field) == ["slides.0.settings.fra"] && problems.first?.fix.contains("down, far") == true, "\(problems)")
        // One that can't be read may have it.
        #expect(try app(shape(#""swop""#), motion: Self.shift, slide: slide).check(locales: ["en"]).problems.map(\.field) == ["slides.0.layers.0.motion"])
        #expect(try app(##"{ "type": "shape", "width": 10, "height": 10, "fill": "#FFFFFF" }"##, slide: #""settings": { "far": 1 },"#).check(locales: ["en"]).problems.map(\.field) == ["slides.0.settings"])
    }

    @Test func aSettingInASetCanBeAFormula() throws {
        let moved = try layer(app(shape(#"{ "name": "swoop", "settings": { "far": "cos(tau / 6) / 5" } }"#), motion: Self.shift, slide: #""duration": 4, "settings": { "down": "40 / 400 + 0.1" },"#))
        let first = try #require(moved.at(0))
        #expect(abs(first.x! - 60) < 1e-9 && abs(first.y! - 180) < 1e-9)
    }

    @Test(arguments: [("t / 3", "\"t\""), ("far * 2", "\"far\""), ("1 +", "ends too soon"), ("1 / 0", "isn't a number"), ("exec(1)", "no function")])
    func saysWhatASettingCantBe(_ text: String, _ says: String) throws {
        for (motion, slide, field) in [(#"{ "name": "swoop", "settings": { "far": "\#(text)" } }"#, "", "slides.0.layers.0.motion.settings.far"), (#""swoop""#, #""settings": { "far": "\#(text)" },"#, "slides.0.settings.far")] {
            let problems = try app(shape(motion), motion: Self.shift, slide: #""duration": 4, \#(slide)"#).check(locales: ["en"]).problems
            #expect(problems.map(\.field) == [field] && problems.first?.message.contains(says) == true, "\(problems)")
        }
    }

    @Test func aSettingCanSayWhatItDoes() throws {
        _ = try app(shape(#""swoop""#), motion: Self.shift)
        let entry = try #require(MotionLibrary(root: root.appending(path: "app/screenshots/motions")).list().first)
        #expect(entry.settings == ["far": 0.1, "down": 0.1])
        #expect(String(decoding: try JSON.encoder().encode(entry), as: UTF8.self).contains("Shares of the canvas."))
        for (setting, field) in [(#"{ "default": 1, "abuot": "x" }"#, "settings.a.abuot"), (#"{ "about": "x" }"#, "settings.a.default"), (#""tau""#, "settings.a")] {
            let error = #expect(throws: MontraError.self) { try Motion.read(Data(#"{ "duration": 1, "settings": { "a": \#(setting) }, "keys": { "y": "a" } }"#.utf8), file: "x.json") }
            #expect(error?.field == field, "\(String(describing: error))")
        }
    }

    /// Where a number is written, and what is said about it, change nothing in the image.
    @Test func onlyWhatASettingDoesDrawsAgain() throws {
        let draw = { (motion: String, file: String, slide: String) in try self.app(self.shape(motion), motion: file, slide: #""duration": 4, "stills": [1.5], \#(slide)"#).run() }
        let recipe = { try #require(Layout.load(self.root.appending(path: "app/.montra/out/en/clip"))?.video?.recipe) }
        #expect(try draw(#"{ "name": "swoop", "settings": { "far": 0.25 } }"#, Self.shift, "").composed == 1)
        let before = try recipe()
        #expect(try draw(#""swoop""#, Self.shift, #""settings": { "far": "1 / 4" },"#).composed == 0 && recipe() == before)
        #expect(try draw(#"{ "name": "swoop", "settings": { "far": 0.25 } }"#, Self.shift.replacing("Shares of", with: "In shares of"), "").composed == 0 && recipe() == before)
        #expect(try draw(#""swoop""#, Self.shift, #""settings": { "far": 0.5 },"#).composed == 1 && recipe() != before)
    }

    private static let rise = #"{ "duration": 1, "keys": { "y": [[0, 0.5], [1, 0]] } }"#

    /// There, gone in one second, away, and back in half of one.
    @Test func goesAwayAndComesBack() throws {
        let moved = try layer(app(shape(#"{ "name": "swoop", "play": [[0.5, 1], [1.5, 0], [2.5, 0], [3, 1]] }"#), motion: Self.rise))
        #expect([0, 0.5, 1, 1.5, 2, 2.5, 2.75, 3, 3.9].map { moved.at($0)?.y } == [100, 100, 200, 300, 300, 300, 200, 100, 100])
        let eased = try layer(app(shape(#"{ "name": "swoop", "play": [[0, 0], [1, 1, "easeOut"], [2, 0]] }"#), motion: Self.rise))
        #expect([0, 0.5, 1, 1.5, 2].map { eased.at($0)?.y } == [300, 125, 100, 200, 300])
    }

    /// The last one to come is the first to go, at whatever speed the timeline has.
    @Test func layersShareOneTimeline() throws {
        let slide = #""duration": 4, "play": [[0, 2], [1, 0], [2, 0], [4, 2]],"#
        for group in [dots(#"{ "name": "swoop", "each": 1, "play": true }"#), dots(#""still""#).replacing(##""fill": "#FFFFFF" }, {"##, with: ##""fill": "#FFFFFF", "motion": { "name": "swoop", "play": true } }, {"##)
            .replacing(##""fill": "#FFFFFF" }]"##, with: ##""fill": "#FFFFFF", "motion": { "name": "swoop", "delay": 1, "play": true } }]"##)] {
            let compose = try app(group, motion: Self.rise, slide: slide)
            try write(#"{ "duration": 1, "keys": { "x": "0" } }"#, compose.project.screenshots.appending(path: "motions/still.json"))
            let moved = try layer(compose)
            #expect([0, 0.25, 0.5, 0.75, 1, 2.5, 3, 3.5].map { layers(moved, $0).map { $0!.y! } } == [[40, 40], [40, 140], [40, 240], [140, 240], [240, 240], [140, 240], [40, 240], [40, 140]])
        }
    }

    /// `play` counts the slide's seconds, also for a layer that shows later, and one that doesn't follow it plays as ever.
    @Test func onlyThoseThatFollowIt() throws {
        let slide = #""duration": 4, "play": [[0, 0], [1, 1], [2, 0]],"#
        #expect(try layer(app(shape(#"{ "name": "swoop", "play": true }"#, #""start": 0.5,"#), motion: Self.rise, slide: slide)).at(0.5)?.y == 200)
        let two = try layer(app(shape(#"[{ "name": "swoop", "play": true }, { "name": "swoop", "duration": 4 }]"#), motion: Self.rise, slide: slide))
        #expect([0, 1, 2].map { two.at($0)?.y } == [500, 250, 400])
    }

    /// `t` and `seconds` are the motion's own time, and run back with it. `now` is the slide's.
    @Test func formulasKnowBothTimes() throws {
        let file = #"{ "duration": 2, "keys": { "x": "t", "y": "seconds", "rotate": "now" } }"#
        let moved = try layer(app(shape(#"{ "name": "swoop", "play": [[0, 2], [1, 0], [3, 2]] }"#), motion: file))
        let at = try [0.5, 1, 2].map { let now = try #require(moved.at($0)); return [(now.x! - 40) / 200, (now.y! - 100) / 400, now.rotate ?? 0] }
        #expect(at == [[0.5, 1, 0.5], [0, 0, 1], [0.5, 1, 2]])
        // Files from before may have the name for themselves.
        for own in [#""settings": { "now": 7 },"#, #""let": { "now": "3 + 4" },"#] {
            #expect(try layer(app(shape(#""swoop""#), motion: #"{ "duration": 2, \#(own) "keys": { "rotate": "now" } }"#)).at(1)?.rotate == 7)
        }
    }

    @Test func repeatsThereAndBack() throws {
        let moved = try layer(app(shape(#"{ "name": "swoop", "repeat": 2, "play": [[0, 2], [2, 0], [4, 2]] }"#), motion: Self.rise))
        #expect([0, 0.5, 1.5, 2, 2.5, 3.5].map { moved.at($0)?.y } == [100, 200, 200, 300, 200, 200])
    }

    @Test(arguments: [(#"{ "name": "swoop", "play": true }"#, "", "", "motion.play"), (#"{ "name": "swoop", "play": false }"#, "", "", "motion.play"), (#"{ "name": "swoop", "play": [[0, 1]] }"#, "", "", "motion.play"),
                      (#"{ "name": "swoop", "play": [[1, 1], [0, 0]] }"#, "", "", "motion.play"), (#"{ "name": "swoop", "play": [[0, 1], [5, 0]] }"#, "", "", "motion.play"), (#"{ "name": "swoop", "play": [[0, 1], [1, -1]] }"#, "", "", "motion.play"),
                      (#"{ "name": "swoop", "play": [[0, 0.9], [1, 0]] }"#, "", "", "motion.play"), (#"{ "name": "swoop", "play": [[0, 1], [1, 0]] }"#, #""start": 0.5,"#, "", "motion.play"), (#"{ "name": "swoop", "delay": 0.5, "play": [[0, 1], [1, 0]] }"#, "", "", "motion.play"),
                      (#"{ "name": "swoop", "leave": true, "play": [[0, 1], [1, 0]] }"#, "", "", "motion.play"), (#"{ "name": "swoop", "repeat": true, "play": [[0, 1], [1, 0]] }"#, "", "", "motion.play"),
                      (#""swoop""#, "", #""play": [[0, 1], [1, 0]],"#, "play"), (#"{ "name": "swoop", "play": true }"#, "", #""play": [[0, 1]],"#, "play")])
    func saysWhatIsWrongWithATimeline(_ motion: String, _ more: String, _ slide: String, _ field: String) throws {
        let problems = try app(shape(motion, more), motion: Self.rise, slide: #""duration": 4, \#(slide)"#).check(locales: ["en"]).problems
        #expect(problems.map(\.field) == [slide.isEmpty ? "slides.0.layers.0.\(field)" : "slides.0.\(field)"], "\(problems)")
        #expect(problems.allSatisfy { !$0.message.contains("unknown field") })
    }

    @Test func aTimelineDrawsAgainWhereItIsFollowed() throws {
        let draw = { (motion: String, slide: String) in try self.app(self.shape(motion), motion: Self.rise, slide: #""duration": 4, "stills": [1.5], \#(slide)"#).run() }
        let recipe = { try #require(Layout.load(self.root.appending(path: "app/.montra/out/en/clip"))?.video?.recipe) }
        #expect(try draw(#"{ "name": "swoop", "play": true }"#, #""play": [[1, 1], [2, 0]],"#).composed == 1)
        let before = try recipe()
        #expect(try draw(#"{ "name": "swoop", "play": [[1, 1], [2, 0]] }"#, "").composed == 0 && recipe() == before)
        #expect(try draw(#"{ "name": "swoop", "play": true }"#, #""play": [[1, 1], [2.5, 0]],"#).composed == 1 && recipe() != before)
    }
}
