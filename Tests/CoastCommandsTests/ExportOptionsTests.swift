import XCTest
@testable import CoastCommands

final class ExportOptionsTests: XCTestCase {
    func testDefaultsAndOverrides() throws {
        let defaults = try ExportOptions(["--image"])
        XCTAssertNil(defaults.seed)
        XCTAssertEqual(defaults.width, 1920)
        XCTAssertEqual(defaults.height, 1080)
        XCTAssertEqual(defaults.quality.rawValue, "balanced")
        let options = try ExportOptions(["--video", "--seed", String(UInt64.max), "--4k", "--width", "2048",
                                         "--quality", "high", "--duration", "12", "--fps", "30", "-o", "loop.mp4"])
        XCTAssertEqual(options.seed, UInt64.max)
        XCTAssertEqual(options.width, 2048)
        XCTAssertEqual(options.height, 2160)
        XCTAssertEqual(options.destination?.lastPathComponent, "loop.mp4")
        XCTAssertEqual(options.duration * options.fps, 360)
    }

    func testMalformedAndConflictingExportsFail() {
        for args in [["--seed", "-1"], ["--size", "10x90"], ["--video", "--size", "721x400"],
                     ["--image", "--fps", "30"], ["--image", "a.png", "-o", "b.png"],
                     ["--video", "--image"], ["--video", "wrong.png"], ["--quality", "ultra"],
                     ["--duration", "121"], ["--width", "8193"], ["--time", "nan"]] {
            XCTAssertThrowsError(try ExportOptions(args), args.joined(separator: " "))
        }
    }
}
