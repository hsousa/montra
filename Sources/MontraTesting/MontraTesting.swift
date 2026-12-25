#if canImport(XCUIAutomation) && os(iOS)
import XCTest

/// What montra gets, in points.
private struct Request: Encodable {
    var screen: String
    var size: [Double]
    var parts: [String: [Double]]
    /// It measures them again when asked, because they can move with the appearance or the orientation.
    var again = true
}

/// What montra leaves in the folder it shares with the test. `UITests.swift` in MontraCapture writes it.
private struct Job: Decodable {
    var arguments: [String]
    var environment: [String: String]
}

private let folder = ProcessInfo.processInfo.environment["MONTRA_CAPTURE"].map { URL(filePath: $0) }

/// Whether montra runs this test, for one that should do nothing without it.
public let isMontraRunning = folder != nil

extension XCUIApplication {
    /// Gives the app the language, arguments and clock of montra's config. Call it before `launch()`.
    /// Without montra it does nothing.
    @MainActor public func prepareForCapture() {
        guard let folder else { return }
        do {
            let job = try JSONDecoder().decode(Job.self, from: Data(contentsOf: folder.appending(path: "job.json")))
            launchArguments += job.arguments
            launchEnvironment.merge(job.environment) { $1 }
        } catch { XCTFail("montra's job can't be read: \(error)") }
    }
}

/// Has montra capture the screen as it is now, under a name from the config's `screens`. It waits for the screen to
/// hold still, takes it in each appearance and orientation the config has, and puts both back before this returns.
/// Without montra it does nothing, so the test still runs with the others.
///
/// - parts: elements a slide or an export shows by themselves, under names of your choice. All of each has to be on the screen.
@MainActor public func capture(_ screen: String, parts: [String: XCUIElement] = [:], file: StaticString = #filePath, line: UInt = #line) {
    guard let folder else { return }
    let id = UUID().uuidString
    let answer = folder.appending(path: "\(id).answer")
    func box(_ frame: CGRect) -> [Double] { [frame.minX, frame.minY, frame.width, frame.height].map(Double.init) }
    for (name, element) in parts where !element.waitForExistence(timeout: 10) {
        return XCTFail("the part \"\(name)\" isn't on the screen", file: file, line: line)
    }
    func measure() throws -> Data {
        // Until nothing moves.
        var boxes = parts.mapValues { box($0.frame) }
        for _ in 0..<20 where !parts.isEmpty {
            Thread.sleep(forTimeInterval: 0.25)
            let now = parts.mapValues { box($0.frame) }
            if now == boxes { break }
            boxes = now
        }
        let window = parts.isEmpty ? .zero : XCUIApplication().frame
        return try JSONEncoder().encode(Request(screen: screen, size: [window.width, window.height], parts: boxes))
    }
    do { try measure().write(to: folder.appending(path: "\(id).request"), options: .atomic) } catch {
        return XCTFail("montra can't be asked: \(error)", file: file, line: line)
    }
    let deadline = ProcessInfo.processInfo.systemUptime + 600
    while ProcessInfo.processInfo.systemUptime < deadline {
        if let text = try? String(contentsOf: answer, encoding: .utf8) {
            if !text.isEmpty { XCTFail("montra: \(text)", file: file, line: line) }
            return
        }
        let question = folder.appending(path: "\(id).measure")
        if FileManager.default.fileExists(atPath: question.path) {
            try? FileManager.default.removeItem(at: question)
            do { try measure().write(to: folder.appending(path: "\(id).parts"), options: .atomic) } catch {
                return XCTFail("the parts can't be measured: \(error)", file: file, line: line)
            }
        }
        Thread.sleep(forTimeInterval: 0.05)
    }
    XCTFail("montra did not answer", file: file, line: line)
}
#endif
