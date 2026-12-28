#if canImport(XCUIAutomation) && os(iOS)
import XCTest

/// What montra gets, in points.
struct Request: Encodable {
    var screen: String
    var size: [Double] = []
    var parts: [String: [Double]] = [:]
    /// Those that a bar covers in some places, and which bar.
    var covered: [String: String]?
    /// It measures them again when asked, because they can move with the appearance or the orientation.
    var again: Bool?

    // Only montra's own runner, which is built with this file, asks for these.
    struct Failure: Encodable { var field: String?; var message, fix: String }
    /// Which way up this is about, as the job says it.
    var turn: String?
    /// Not an image, but the app installed anew.
    var install: Bool?
    /// Not an image, but the device turned, now that the app is open.
    var launched: Bool?
    /// Not an image, but the screen recorded from now on.
    var record: Bool?
    /// The steps taken meanwhile, once the last has settled.
    struct Event: Encodable {
        /// In seconds since the Mac started.
        var from, to: Double
        /// The middle of what was tapped, in points.
        var at: [Double]?
    }
    var recorded: [Event]?
    /// Why there is no image to take.
    var failed: Failure?
}

/// What montra leaves in the folder it shares with the test. `UITests.swift` in MontraCapture writes it.
private struct Job: Decodable {
    var arguments: [String]
    var environment: [String: String]
    /// Whether the device is held another way than by itself. An older montra doesn't say.
    var turned: Bool?
}

let folder = ProcessInfo.processInfo.environment["MONTRA_CAPTURE"].map { URL(filePath: $0) }

/// Whether montra runs this test, for one that should do nothing without it.
public let isMontraRunning = folder != nil

extension XCUIApplication {
    /// Gives the app the language, arguments and clock of montra's config, and turns the device as the config has it, so
    /// that what the test scrolls to is still there in the image. Call it before `launch()`.
    /// Without montra it does nothing.
    @MainActor public func prepareForCapture() {
        guard let folder else { return }
        do {
            let job = try JSONDecoder().decode(Job.self, from: Data(contentsOf: folder.appending(path: "job.json")))
            launchArguments += job.arguments
            launchEnvironment.merge(job.environment) { $1 }
            // An unfolded Duo counts from landscape, so there it is `landscapeLeft` that is upright.
            if let turned = job.turned { XCUIDevice.shared.orientation = turned ? .landscapeLeft : .portrait }
        } catch { XCTFail("montra's job can't be read: \(error)") }
    }
}

/// Has montra capture the screen as it is now, under a name from the config's `screens`. It waits for the screen to
/// hold still, takes it in each appearance the config has, and puts that back before this returns.
/// Without montra it does nothing, so the test still runs with the others.
///
/// - parts: elements a slide or an export shows by themselves, under names of your choice. All of each has to be on the screen.
@MainActor public func capture(_ screen: String, parts: [String: XCUIElement] = [:], file: StaticString = #filePath, line: UInt = #line) {
    capture(screen, parts: parts, in: XCUIApplication(), file: file, line: line)
}

@MainActor func capture(_ screen: String, parts: [String: XCUIElement], in app: XCUIApplication, turn: String? = nil, file: StaticString = #filePath, line: UInt = #line) {
    guard folder != nil else { return }
    func box(_ frame: CGRect) -> [Double] { [frame.minX, frame.minY, frame.width, frame.height].map(Double.init) }
    for (name, element) in parts where !element.waitForExistence(timeout: 10) {
        return XCTFail("the part \"\(name)\" isn't on the screen", file: file, line: line)
    }
    func measure() -> Request {
        // Until nothing moves.
        var boxes = parts.mapValues { box($0.frame) }
        for _ in 0..<20 where !parts.isEmpty {
            Thread.sleep(forTimeInterval: 0.25)
            let now = parts.mapValues { box($0.frame) }
            if now == boxes { break }
            boxes = now
        }
        let window = parts.isEmpty ? .zero : screenFrame(app)
        let covered = parts.isEmpty ? [:] : bars(over: parts.mapValues(\.frame), app)
        return Request(screen: screen, size: [window.width, window.height], parts: boxes, covered: covered.isEmpty ? nil : covered, again: true, turn: turn)
    }
    if let problem = ask(measure(), again: measure) { XCTFail(problem, file: file, line: line) }
}

/// Which of these a bar covers in some places. Of a navigation bar only what is in it counts: a page shows through the rest.
/// One that is in the bar, or that the whole bar is in, is meant to be seen with it.
@MainActor private func bars(over parts: [String: CGRect], _ app: XCUIApplication) -> [String: String] {
    func frames(_ query: XCUIElementQuery) -> [CGRect] { query.allElementsBoundByIndex.map(\.frame).filter { $0.width > 0 && $0.height > 0 } }
    let bars = [("the tab bar", app.tabBars), ("a toolbar", app.toolbars), ("the navigation bar", app.navigationBars)].flatMap { name, query in
        frames(query).map { (name: name, bar: $0, drawn: name == "the navigation bar" ? frames(query.buttons) + frames(query.staticTexts) : [$0]) }
    }
    return parts.compactMapValues { part in
        bars.first { bar in
            !bar.bar.insetBy(dx: -1, dy: -1).contains(part) && !part.insetBy(dx: -1, dy: -1).contains(bar.bar)
                && bar.drawn.contains { let both = $0.intersection(part); return both.width > 1 && both.height > 1 }
        }?.name
    }
}

/// The screen, in the elements' points. The app's own frame is upright on the Duo's inner screen, which is not.
@MainActor func screenFrame(_ app: XCUIApplication) -> CGRect {
    app.windows.allElementsBoundByIndex.map(\.frame).max { $0.width * $0.height < $1.width * $1.height } ?? app.frame
}

/// Asks montra for something and waits until it is done. Returns what went wrong.
@MainActor func ask(_ request: Request, again measure: () -> Request? = { nil }) -> String? {
    guard let folder else { return nil }
    let place = folder.appending(path: UUID().uuidString)
    let answer = place.appendingPathExtension("answer"), question = place.appendingPathExtension("measure")
    do {
        try JSONEncoder().encode(request).write(to: place.appendingPathExtension("request"), options: .atomic)
        let deadline = ProcessInfo.processInfo.systemUptime + 600
        while ProcessInfo.processInfo.systemUptime < deadline {
            if let text = try? String(contentsOf: answer, encoding: .utf8) { return text.isEmpty ? nil : "montra: \(text)" }
            if FileManager.default.fileExists(atPath: question.path) {
                try? FileManager.default.removeItem(at: question)
                try JSONEncoder().encode(measure()).write(to: place.appendingPathExtension("parts"), options: .atomic)
            }
            Thread.sleep(forTimeInterval: 0.05)
        }
    } catch { return "montra can't be asked: \(error)" }
    return "montra did not answer"
}
#endif
