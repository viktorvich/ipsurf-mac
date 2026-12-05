import XCTest

/// The filter's rule: IPSurf's browser reaches its route service's gate on IPv4 loopback and nothing
/// else, directly or through a system daemon; every other program on the Mac is left alone.
final class FilterPolicyTests: XCTestCase {
    private let ports = RegisteredPorts(gates: [50001], probes: [50002])

    private func flow(_ host: String?, _ port: Int?, tcp: Bool = true, ipv4: Bool = true, outbound: Bool = true) -> FlowShape {
        FlowShape(outbound: outbound, tcp: tcp, ipv4: ipv4, remoteHost: host, remotePort: port)
    }

    private func decide(_ shape: FlowShape, process: FlowSender = .browser, app: FlowSender = .browser) -> FilterDecision {
        FilterPolicy.decide(process: process, app: app, flow: shape, ports: ports)
    }

    func testBrowserReachesOnlyItsGate() {
        XCTAssertEqual(decide(flow("127.0.0.1", 50001)), .allow)
        let others = [
            flow("127.0.0.1", 50003), flow("127.0.0.1", 80), flow("192.168.1.1", 50001), flow("93.184.216.34", 443),
            flow("93.184.216.34", 443, tcp: false), flow("8.8.8.8", 53, tcp: false), flow("127.0.0.1", 50001, tcp: false),
            flow("::1", 50001, ipv4: false), flow("2606:4700::1111", 443, ipv4: false), flow(nil, nil),
            flow("127.0.0.1", 50001, outbound: false),
        ]
        for other in others { XCTAssertEqual(decide(other), .drop, "\(other)") }
    }

    func testTheProbeIsDenied() {
        XCTAssertEqual(decide(flow("127.0.0.1", 50002)), .dropProbe(50002))
    }

    func testDaemonsActingForTheBrowserAreDropped() {
        // The system resolver asking a name server for a page's host.
        XCTAssertEqual(decide(flow("8.8.8.8", 53, tcp: false), process: .other, app: .browser), .drop)
        // Even to the gate: only the browser's own socket may use it.
        XCTAssertEqual(decide(flow("127.0.0.1", 50001), process: .other, app: .browser), .drop)
        XCTAssertEqual(decide(flow("93.184.216.34", 443), process: .unknown, app: .browser), .drop)
        XCTAssertEqual(decide(flow("93.184.216.34", 443), process: .browser, app: .route), .drop)
    }

    func testEverythingElseIsUntouched() {
        XCTAssertEqual(decide(flow("93.184.216.34", 22), process: .other, app: .other), .allow)
        XCTAssertEqual(decide(flow("93.184.216.34", 443), process: .unknown, app: .unknown), .allow)
        XCTAssertEqual(decide(flow("203.0.113.10", 443, tcp: false), process: .route, app: .route), .allow)
        XCTAssertEqual(decide(flow("8.8.8.8", 53, tcp: false), process: .other, app: .route), .allow)
    }

    func testPortsBelongToOneLiveService() {
        let registry = PortRegistry()
        let first = UUID()
        let second = UUID()
        XCTAssertTrue(registry.register(owner: first, gate: 50001, probe: 50002))
        XCTAssertFalse(registry.register(owner: second, gate: 50001, probe: 50004), "another service cannot take a gate")
        XCTAssertFalse(registry.register(owner: second, gate: 50002, probe: 50005), "nor turn a probe into its gate")
        XCTAssertFalse(registry.register(owner: second, gate: 50006, probe: 50001))
        XCTAssertFalse(registry.register(owner: second, gate: 0, probe: 5))
        XCTAssertTrue(registry.register(owner: second, gate: 50003, probe: 50004))
        registry.recordProbeDenial(port: 50002)
        XCTAssertTrue(registry.consumeProbeDenial(owner: first))
        XCTAssertFalse(registry.consumeProbeDenial(owner: first))
        XCTAssertFalse(registry.consumeProbeDenial(owner: second))
        registry.remove(owner: first)
        XCTAssertEqual(registry.ports, RegisteredPorts(gates: [50003], probes: [50004]))
    }

    func testOnlyIPSurfsBrowserIsTheBrowser() {
        XCTAssertTrue(Identifiers.isBrowser("app.ipsurf.mac"))
        XCTAssertTrue(Identifiers.isBrowser("app.ipsurf.mac.helper"))
        XCTAssertTrue(Identifiers.isBrowser("app.ipsurf.mac.helper.renderer"))
        XCTAssertFalse(Identifiers.isBrowser("app.ipsurf.mac.route"))
        XCTAssertFalse(Identifiers.isBrowser("app.ipsurf.macintosh"))
        XCTAssertFalse(Identifiers.isBrowser("com.apple.Safari"))
    }
}
