import MontraTesting
import XCTest

/// The screens montra can't open with launch arguments. They run as ordinary tests too.
@MainActor final class ScreenshotTests: XCTestCase {
    func testReminder() {
        let app = XCUIApplication()
        app.prepareForCapture()
        app.launch()
        if isMontraRunning { XCTAssert(app.staticTexts["date"].label.contains("15"), "the clock in montra.json isn't set") }
        capture("list", parts: ["fern": app.buttons["fern"]])
        app.buttons["fern"].tap()
        app.buttons["remind"].tap()
        XCTAssert(app.descendants(matching: .any)["reminder"].waitForExistence(timeout: 10))
        capture("reminder")
    }
}
