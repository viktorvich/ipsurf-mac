import NetworkExtension
import XCTest

/// Other programs' open connections survive the filter being turned on or replaced.
final class FilterConfigurationTests: XCTestCase {
    func testTheFilterAsksMacOSToKeepOpenConnections() {
        let configuration = FilterConfiguration.wanted()
        XCTAssertTrue(FilterConfiguration.isCurrent(configuration))
        // The property has no public header: if a new macOS drops it, other programs' connections
        // would be cut again, and this says so.
        XCTAssertTrue(configuration.responds(to: NSSelectorFromString("preserveExistingConnections")))
        XCTAssertEqual(configuration.value(forKey: "preserveExistingConnections") as? Bool, true)
    }

    func testAConfigurationWithoutItIsSavedAgain() {
        let earlier = NEFilterProviderConfiguration()
        earlier.filterSockets = true
        earlier.filterDataProviderBundleIdentifier = Identifiers.filter
        XCTAssertFalse(FilterConfiguration.isCurrent(earlier))
    }
}
