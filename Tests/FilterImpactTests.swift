import XCTest

/// Where macOS would break other programs' open connections, IPSurf must ask before it changes its filter.
final class FilterImpactTests: XCTestCase {
    func testNextToAFilterThatDoesNotKeepConnectionsEveryChangeBreaksThem() {
        // Turning IPSurf's filter on; replacing or removing it while it runs.
        XCTAssertTrue(FilterImpact.breaksConnections(.init(active: 1, keepsConnections: false), filterRuns: false))
        XCTAssertTrue(FilterImpact.breaksConnections(.init(active: 2, keepsConnections: false), filterRuns: true))
        XCTAssertTrue(FilterImpact.breaksConnections(nil, filterRuns: false), "an unknown kernel answer asks")
    }

    func testAloneOrAmongFiltersThatKeepConnectionsNothingBreaks() {
        XCTAssertFalse(FilterImpact.breaksConnections(.init(active: 0, keepsConnections: false), filterRuns: false))
        // An earlier IPSurf filter running alone, whose configuration did not ask to keep them yet.
        XCTAssertFalse(FilterImpact.breaksConnections(.init(active: 1, keepsConnections: false), filterRuns: true))
        // macOS's own firewall asks to keep them.
        XCTAssertFalse(FilterImpact.breaksConnections(.init(active: 2, keepsConnections: true), filterRuns: true))
        XCTAssertFalse(FilterImpact.breaksConnections(.init(active: 1, keepsConnections: true), filterRuns: false))
    }
}
