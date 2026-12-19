import XCTest

/// A profile switch quits and opens the app again; the next instance must read this Mac's own time
/// zone, not the one the last server's pages were given.
final class RelaunchTests: XCTestCase {
    func testTheNextInstanceDoesNotInheritThePagesTimeZone() {
        let current = ["TZ": "Europe/Helsinki", "HOME": "/Users/someone", "LANG": "ru_RU.UTF-8"]
        let next = Relaunch.environment(from: current)
        XCTAssertNil(next["TZ"])
        XCTAssertEqual(next["HOME"], "/Users/someone")
        XCTAssertEqual(next["LANG"], "ru_RU.UTF-8")
    }

    func testTheProfileArgumentStillReachesTheNextInstance() {
        let id = UUID()
        XCTAssertEqual(LaunchOptions(["IPSurf for Mac", "--profile=\(id.uuidString)"]).profile, id)
    }
}
