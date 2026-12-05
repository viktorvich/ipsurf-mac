import CryptoKit
import XCTest

/// macOS replaces the network filter only when its build number changes, and next to another filter
/// that replacement breaks other programs' open connections. So the number (Config/Version.xcconfig)
/// moves with the filter's code - or an update would keep the old filter running - and only with it.
/// This records which code the number stands for.
final class FilterVersionTests: XCTestCase {
    private static let recorded = "23 421c02cd97cebb4e20d8753bf806c73e8eda2e38ebf5347834c37510bbf579ca"

    func testTheFilterBuildNumberStandsForTheFilterCode() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let read = { (path: String) in try Data(contentsOf: root.appendingPathComponent(path)) }
        let filter = try FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("Sources/Filter").path)
            .sorted().map { "Sources/Filter/\($0)" }
        var hash = SHA256()
        for path in filter + ["Sources/Shared/Identifiers.swift", "Sources/Shared/FilterXPC.swift",
                              "Config/Filter-Info.plist", "Config/Filter.entitlements"]
        {
            hash.update(data: Data(path.utf8))
            hash.update(data: try read(path))
        }
        let digest = hash.finalize().map { String(format: "%02x", $0) }.joined()
        let versions = String(decoding: try read("Config/Version.xcconfig"), as: UTF8.self)
        let build = try XCTUnwrap(versions.split(separator: "\n").first { $0.hasPrefix("IPSURF_FILTER_BUILD") }?
            .split(separator: "=").last?.trimmingCharacters(in: .whitespaces))
        XCTAssertEqual("\(build) \(digest)", Self.recorded,
                       "The filter's code changed: raise IPSURF_FILTER_BUILD (and its version) and record this line.")
    }

    /// After a replacement macOS keeps the old filter's XPC name until a restart (FB17032197): the name
    /// must change with the build, and the route service must call the filter by that very name.
    func testTheRouteServiceCallsTheFilterByItsBuildsOwnName() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let plist = { (path: String) in
            try XCTUnwrap(
                PropertyListSerialization.propertyList(
                    from: Data(contentsOf: root.appendingPathComponent(path)), format: nil) as? [String: Any])
        }
        let provider = try XCTUnwrap(try plist("Config/Filter-Info.plist")["NetworkExtension"] as? [String: Any])
        let listens = try XCTUnwrap(provider["NEMachServiceName"] as? String)
        XCTAssertEqual(listens, "$(DEVELOPMENT_TEAM).app.ipsurf.mac.filter.$(IPSURF_FILTER_BUILD)")
        XCTAssertEqual(try plist("Config/Route-Info.plist")["IPSurfFilterService"] as? String, listens)
    }
}
