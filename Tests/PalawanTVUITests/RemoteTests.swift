import XCTest

final class RemoteTests: XCTestCase {
    func testPauseResolutionAndNewCoast() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-coastSeed", "8316", "-renderHeight", "1080"]
        app.launch()
        let coast = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "Coast")).firstMatch
        XCTAssertTrue(coast.waitForExistence(timeout: 30))
        XCTAssertEqual(coast.value as? String, "Seed 8316, 1080p")

        let remote = XCUIRemote.shared
        remote.press(.playPause)
        let paused = app.staticTexts["Paused"]
        XCTAssertTrue(paused.waitForExistence(timeout: 5))
        remote.press(.playPause)
        XCTAssertTrue(paused.waitForNonExistence(timeout: 5))

        remote.press(.select)
        let resolution = app.buttons.matching(identifier: "720p").firstMatch
        XCTAssertTrue(resolution.waitForExistence(timeout: 5))
        for _ in 0..<5 {
            if resolution.hasFocus { break }
            remote.press(.down)
        }
        XCTAssertTrue(resolution.hasFocus)
        remote.press(.select)
        let resized = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "Seed 8316, 720p"), object: coast)
        XCTAssertEqual(XCTWaiter.wait(for: [resized], timeout: 10), .completed)

        remote.press(.select)
        let newCoast = app.buttons.matching(identifier: "New Coast").firstMatch
        XCTAssertTrue(newCoast.waitForExistence(timeout: 5))
        for _ in 0..<5 {
            if newCoast.hasFocus { break }
            remote.press(.up)
        }
        XCTAssertTrue(newCoast.hasFocus)
        remote.press(.select)
        let regenerated = XCTNSPredicateExpectation(
            predicate: NSPredicate { _, _ in
                guard coast.exists, let value = coast.value as? String else { return false }
                return value.hasSuffix(", 720p") && value != "Seed 8316, 720p"
            }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [regenerated], timeout: 30), .completed)
    }
}
