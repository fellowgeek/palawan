import XCTest

final class RemoteTests: XCTestCase {
    func testMoviePlaysAt1080pAndReopensFromCache() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-coastSeed", "7210", "-renderHeight", "720"]
        app.launch()
        let movie = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "Coast")).firstMatch
        XCTAssertTrue(movie.waitForExistence(timeout: 120))
        XCTAssertEqual(movie.value as? String, "Seed 7210, 1080p")
        XCUIRemote.shared.press(.playPause)
        XCTAssertTrue(app.staticTexts["Paused"].waitForExistence(timeout: 5))
        XCUIRemote.shared.press(.playPause)
        XCTAssertTrue(app.staticTexts["Paused"].waitForNonExistence(timeout: 5))
        app.terminate()
        app.launch()
        XCTAssertTrue(movie.waitForExistence(timeout: 5))
        XCUIRemote.shared.press(.select)
        XCTAssertTrue(app.buttons.matching(identifier: "1080p ✓").firstMatch.waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["Seed 7210"].exists)
        XCTAssertFalse(app.buttons.matching(identifier: "720p").firstMatch.exists)
    }

    func testClockAndDateSettingsPersist() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-coastSeed", "7210", "-renderHeight", "1080"]
        app.launch()
        let movie = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "Coast")).firstMatch
        XCTAssertTrue(movie.waitForExistence(timeout: 120))
        let time = app.staticTexts["coast.time"], date = app.staticTexts["coast.date"]
        let hadTime = time.exists, hadDate = date.exists
        let remote = XCUIRemote.shared

        func toggleBoth() {
            remote.press(.select)
            let settings = app.buttons.matching(identifier: "Clock & Date").firstMatch
            XCTAssertTrue(settings.waitForExistence(timeout: 5))
            for _ in 0..<7 {
                if settings.hasFocus { break }
                remote.press(.down)
            }
            XCTAssertTrue(settings.hasFocus)
            remote.press(.select)
            let timeOption = app.descendants(matching: .any).matching(identifier: "settings.time").firstMatch
            let dateOption = app.descendants(matching: .any).matching(identifier: "settings.date").firstMatch
            XCTAssertTrue(timeOption.waitForExistence(timeout: 5))
            XCTAssertTrue(timeOption.hasFocus)
            remote.press(.select)
            for _ in 0..<4 {
                if dateOption.hasFocus { break }
                remote.press(.down)
            }
            XCTAssertTrue(dateOption.hasFocus)
            remote.press(.select)
            remote.press(.menu)
            XCTAssertTrue(timeOption.waitForNonExistence(timeout: 5))
        }

        toggleBoth()
        XCTAssertEqual(time.exists, !hadTime)
        XCTAssertEqual(date.exists, !hadDate)
        app.terminate()
        app.launch()
        XCTAssertTrue(movie.waitForExistence(timeout: 6))
        XCTAssertEqual(time.exists, !hadTime)
        XCTAssertEqual(date.exists, !hadDate)
        toggleBoth()
        XCTAssertEqual(time.exists, hadTime)
        XCTAssertEqual(date.exists, hadDate)
    }

    func testClockFormats() {
        let app = XCUIApplication()
        for use24Hours in [false, true] {
            app.launchArguments = ["-coastSeed", "7210", "-renderHeight", "1080", "-coastShowsTime", "YES",
                                   "-coastShowsDate", "NO", "-coastUses24Hours", use24Hours ? "YES" : "NO"]
            app.launch()
            let time = app.staticTexts["coast.time"]
            XCTAssertTrue(time.waitForExistence(timeout: 120))
            let pattern = use24Hours ? #"^([01][0-9]|2[0-3]):[0-5][0-9]$"# : #"^(1[0-2]|[1-9]):[0-5][0-9] [AP]M$"#
            XCTAssertNotNil(time.label.range(of: pattern, options: .regularExpression))
            XCTAssertFalse(app.staticTexts["coast.date"].exists)
            app.terminate()
        }
    }

    func testPauseResolutionAndNewCoast() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--live", "-coastSeed", "8316", "-renderHeight", "1080"]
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
