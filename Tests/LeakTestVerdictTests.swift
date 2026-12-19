import JavaScriptCore
import XCTest

/// The built-in leak test says «no leak found» only when every measurement answered. Runs the page's own
/// verdict block (Resources/leaktest.html, between `function offsetOf(` and `// verdict:end`) as it ships.
final class LeakTestVerdictTests: XCTestCase {
    private static let contexts = ["main", "staticFrame", "dynamicFrame", "srcdoc", "sandboxed", "dataURL", "blobURL", "worker"]
    private static let rtcContexts = contexts.filter { $0 != "worker" }
    /// The page compares a context's clock with the zone's offset today, so the fixture takes today's offset too
    /// (UTC+2 in winter, UTC+3 in summer); `noon` is the hour of 15.01.2026 12:00 UTC, always winter time.
    private static let helsinki: [String: Any] = {
        let zone = TimeZone(identifier: "Europe/Helsinki")!
        return ["zone": "Europe/Helsinki", "offset": -zone.secondsFromGMT(for: Date()) / 60, "noon": 14]
    }()

    private func verdict(_ results: [String: Any], _ facts: [String: Any]) throws -> [String: Any] {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let page = try String(contentsOf: root.appendingPathComponent("Resources/leaktest.html"), encoding: .utf8)
        let start = try XCTUnwrap(page.range(of: "function offsetOf(")).lowerBound
        let end = try XCTUnwrap(page.range(of: "// verdict:end")).lowerBound
        let js = try XCTUnwrap(JSContext())
        var failure: String?
        js.exceptionHandler = { _, error in failure = error?.toString() }
        js.evaluateScript(String(page[start..<end]))
        let value = js.objectForKeyedSubscript("verdictOf").call(withArguments: [results, facts])
        XCTAssertNil(failure)
        return try XCTUnwrap(value?.toDictionary() as? [String: Any])
    }

    private func measured(_ clock: [String: Any] = helsinki) -> [String: Any] {
        [
            "contexts": Dictionary(uniqueKeysWithValues: Self.contexts.map { ($0, clock) }),
            "rtc": Dictionary(uniqueKeysWithValues: Self.rtcContexts.map { ($0, "complete") }),
            "candidates": [String](), "address4": "192.0.2.87", "address64": "192.0.2.87",
            "geolocation": "denied 1", "storage": "new",
        ]
    }

    private let facts: [String: Any] = ["exit": "192.0.2.87", "profile": "p", "zone": "Europe/Helsinki"]

    func testEverythingMeasuredAndRightIsGreen() throws {
        let v = try verdict(measured(), facts)
        XCTAssertEqual(v["failed"] as? Bool, false)
        XCTAssertEqual(v["incomplete"] as? Bool, false)
    }

    /// «Напрямую»: the Mac's own addresses are what websites should see there, not something left unmeasured;
    /// the walls are still judged (a WebRTC address of this Mac stays a leak).
    func testDirectTellsTheMacsOwnAddressAndStillJudgesTheWalls() throws {
        var results = measured()
        results["address4"] = "198.51.100.7"
        results["address64"] = "2001:db8::7"
        let v = try verdict(results, ["exit": "", "direct": "1", "profile": "p", "zone": "Europe/Helsinki"])
        XCTAssertEqual(v["failed"] as? Bool, false)
        XCTAssertEqual(v["incomplete"] as? Bool, false)
        results["candidates"] = ["main: candidate:1 1 udp 2122260223 198.51.100.7 50000 typ srflx raddr 0.0.0.0 rport 0"]
        XCTAssertEqual(try verdict(results, ["direct": "1", "profile": "p", "zone": "Europe/Helsinki"])["failed"] as? Bool, true)
        results["candidates"] = [String]()
        XCTAssertEqual(try verdict(results, ["profile": "p", "zone": "Europe/Helsinki"])["ipv6State"] as? String, "bad",
                       "a server profile still treats a second address as a way around the server")
    }

    /// The review of 0.2.1 (04.12.2026) got «no leak found» from exactly these results.
    func testSilenceErrorsAndTimeoutsAreNotMeasuredNotGreen() throws {
        var results = measured(["zone": "UTC", "offset": 0, "noon": 12])
        var contexts = results["contexts"] as! [String: Any]
        contexts["worker"] = ["error": "time zone unavailable"]
        results["contexts"] = contexts
        results["address64"] = nil
        results["geolocation"] = "denied 3"
        results["storage"] = "unavailable"
        let v = try verdict(results, ["exit": "192.0.2.87", "profile": "p"])
        XCTAssertEqual(v["failed"] as? Bool, false)
        XCTAssertEqual(v["incomplete"] as? Bool, true)
        XCTAssertEqual(v["clockState"] as? String, "unknown")
        XCTAssertEqual(v["geoState"] as? String, "unknown")
        XCTAssertEqual(v["ipv6State"] as? String, "unknown")
        XCTAssertEqual(v["noClock"] as? [String], ["worker"])
    }

    /// Review of 0.2.2 (05.12.2026): a failed WebRTC offer gathered nothing, and the page said «no leak».
    func testAFailedWebRTCOfferIsNotMeasured() throws {
        var results = measured()
        var rtc = results["rtc"] as! [String: Any]
        rtc["sandboxed"] = "error"
        rtc["blobURL"] = nil
        results["rtc"] = rtc
        let v = try verdict(results, facts)
        XCTAssertEqual(v["failed"] as? Bool, false)
        XCTAssertEqual(v["incomplete"] as? Bool, true)
        XCTAssertEqual(v["rtcState"] as? String, "unknown")
        XCTAssertEqual(v["noRtc"] as? [String], ["sandboxed", "blobURL"])
    }

    /// Review of 0.2.4 (05.12.2026): an offer only starts gathering; a context whose gathering never finished
    /// in the waiting time has not shown its candidates.
    func testAnOfferWithoutFinishedGatheringIsNotMeasured() throws {
        var results = measured()
        var rtc = results["rtc"] as! [String: Any]
        rtc["main"] = "offer"
        results["rtc"] = rtc
        let v = try verdict(results, facts)
        XCTAssertEqual(v["failed"] as? Bool, false)
        XCTAssertEqual(v["incomplete"] as? Bool, true)
        XCTAssertEqual(v["noRtc"] as? [String], ["main"])
    }

    /// Review of 0.2.2: without the profile's address, two services seeing two addresses was green.
    func testTwoAddressesAreALeakAndNoExpectedAddressIsNotGreen() throws {
        var results = measured()
        results["address64"] = "192.0.2.88"
        let split = try verdict(results, ["profile": "p", "zone": "Europe/Helsinki"])
        XCTAssertEqual(split["failed"] as? Bool, true)
        XCTAssertEqual(split["ipv6State"] as? String, "bad")
        let alone = try verdict(measured(), ["profile": "p", "zone": "Europe/Helsinki"])
        XCTAssertEqual(alone["failed"] as? Bool, false)
        XCTAssertEqual(alone["incomplete"] as? Bool, true)
        XCTAssertEqual(alone["addressState"] as? String, "unknown")
    }

    func testAContextWithTheMacsClockIsALeak() throws {
        var results = measured()
        var contexts = results["contexts"] as! [String: Any]
        contexts["sandboxed"] = ["zone": "Europe/Moscow", "offset": -180, "noon": 15]
        results["contexts"] = contexts
        let v = try verdict(results, facts)
        XCTAssertEqual(v["failed"] as? Bool, true)
        XCTAssertEqual(v["wrongClock"] as? [String], ["sandboxed"])
    }

    func testTimeZoneAliasStillRequiresBothClockReadings() throws {
        let expected = ["exit": "192.0.2.87", "profile": "p", "zone": "Asia/Kolkata"]
        var clock: [String: Any] = ["zone": "Asia/Calcutta", "offset": -330, "noon": 17]
        let good = try verdict(measured(clock), expected)
        XCTAssertEqual(good["clockState"] as? String, "ok")
        XCTAssertEqual(good["incomplete"] as? Bool, false)

        clock["offset"] = 0
        let wrongOffset = try verdict(measured(clock), expected)
        XCTAssertEqual(wrongOffset["clockState"] as? String, "bad")

        clock["offset"] = -330
        clock["noon"] = 12
        let wrongWinterHour = try verdict(measured(clock), expected)
        XCTAssertEqual(wrongWinterHour["clockState"] as? String, "bad")
    }

    func testDifferentTimeZoneWithSameClockIsALeak() throws {
        var clock = Self.helsinki
        clock["zone"] = "Europe/Tallinn"
        let v = try verdict(measured(clock), facts)
        XCTAssertEqual(v["clockState"] as? String, "bad")
    }

    func testAnotherAddressOrAGrantedLocationIsALeak() throws {
        var results = measured()
        results["address4"] = "203.0.113.5"
        XCTAssertEqual(try verdict(results, facts)["failed"] as? Bool, true)
        results = measured()
        results["geolocation"] = "allowed"
        XCTAssertEqual(try verdict(results, facts)["failed"] as? Bool, true)
    }
}
