import XCTest

/// Only masked kinds become profiles, and a key carries its name, exit and links unchanged.
final class AccessKeyTests: XCTestCase {
    // Made-up values on a documentation address (TEST-NET-3): nothing here opens any server.
    private static let password = String(repeating: "x", count: 16)
    private static let id = "00000000-0000-0000-0000-000000000000"
    private static let encryption = "mlkem768x25519plus.native.0rtt." + String(repeating: "x", count: 32)
    private let hop =
        "hy2://phone:\(AccessKeyTests.password)@203.0.113.10:443,20000-29999/?sni=example.net&obfs=salamander"
        + "&obfs-password=\(AccessKeyTests.password)#HOP"
    private let xhttp =
        "vless://\(AccessKeyTests.id)@203.0.113.10:443?encryption=\(AccessKeyTests.encryption)"
        + "&security=tls&type=xhttp&path=%2Fp&mode=auto&alpn=h2&fp=chrome#XHTTP"

    func testKeyRoundTrip() throws {
        let key = AccessKey.encode(name: "My server", exit: "203.0.113.10", links: [hop, xhttp])
        let parsed = try AccessKey.parse(key)
        XCTAssertEqual(parsed.name, "My server")
        XCTAssertEqual(parsed.exit, "203.0.113.10")
        XCTAssertEqual(parsed.links, [hop, xhttp])
    }

    func testRawLinksAreAccepted() throws {
        let parsed = try AccessKey.parse(hop + "\n" + xhttp + "\n")
        XCTAssertEqual(parsed.links.count, 2)
        XCTAssertNil(parsed.exit, "a raw link names no exit: the first verified one is pinned later")
        XCTAssertEqual(parsed.name, "HOP")
    }

    func testHysteriaWithoutSalamanderIsRefused() {
        let plain = "hy2://phone:\(Self.password)@203.0.113.10:443/?sni=example.net#plain"
        XCTAssertThrowsError(try AccessKey.parse(plain)) { error in
            XCTAssertEqual(error as? AccessKey.Problem, .unmasked("hop"))
        }
        let emptyPassword = plain.replacingOccurrences(of: "#plain", with: "&obfs=salamander&obfs-password=#x")
        XCTAssertThrowsError(try AccessKey.parse(emptyPassword))
    }

    func testVlessWithoutEncryptionOrXhttpIsRefused() {
        let none = xhttp.replacingOccurrences(of: "encryption=\(Self.encryption)", with: "encryption=none")
        XCTAssertThrowsError(try AccessKey.parse(none)) { error in
            XCTAssertEqual(error as? AccessKey.Problem, .unmasked("encryption"))
        }
        let reality = xhttp.replacingOccurrences(of: "security=tls", with: "security=reality")
        XCTAssertThrowsError(try AccessKey.parse(reality)) { error in
            XCTAssertEqual(error as? AccessKey.Problem, .unmasked("xhttp"))
        }
        let tcp = xhttp.replacingOccurrences(of: "type=xhttp", with: "type=tcp")
        XCTAssertThrowsError(try AccessKey.parse(tcp))
    }

    func testOneUnmaskedLinkRefusesTheWholeKey() {
        let key = AccessKey.encode(name: "x", exit: nil, links: [hop, "hy2://a:b@203.0.113.10:443/#plain"])
        XCTAssertThrowsError(try AccessKey.parse(key))
    }

    func testNotAKey() {
        XCTAssertThrowsError(try AccessKey.parse("hello")) { error in
            XCTAssertEqual(error as? AccessKey.Problem, .invalid)
        }
        XCTAssertThrowsError(try AccessKey.parse("ipbrowser://add?n=x&l=%%%"))
    }

    func testMalformedQueryPairsDoNotCrash() throws {
        // Previously crashed with index-out-of-range when splitting "=" with empty subsequences omitted.
        XCTAssertThrowsError(try AccessKey.parse("hy2://a:b@203.0.113.10:443/?="))
        XCTAssertThrowsError(try AccessKey.parse("hy2://a:b@203.0.113.10:443/?&&=&=val"))
        XCTAssertThrowsError(try AccessKey.parse("vless://id@203.0.113.10:443?=&"))
        let ok = "hy2://a:b@203.0.113.10:443/?=&obfs=salamander&obfs-password=\(Self.password)"
        let parsed = try AccessKey.parse(ok)
        XCTAssertEqual(parsed.links, [ok])
        XCTAssertEqual(AccessKey.Link(ok)?.host, "203.0.113.10")
        XCTAssertEqual(AccessKey.Link("hy2://u:p@[2001:db8::1]:443,20000-29999/?obfs=salamander")?.host, "2001:db8::1")
    }

    func testSchemeHostAndExitIPv4Validation() {
        let valid = AccessKey.encode(name: "My server", exit: "203.0.113.10", links: [hop])
        let wrongHost = valid.replacingOccurrences(of: "ipbrowser://add?", with: "ipbrowser://evil?")
        XCTAssertThrowsError(try AccessKey.parse(wrongHost)) { error in
            XCTAssertEqual(error as? AccessKey.Problem, .invalid)
        }
        let badIP = valid.replacingOccurrences(of: "ip=203.0.113.10", with: "ip=not-an-ip")
        XCTAssertThrowsError(try AccessKey.parse(badIP)) { error in
            XCTAssertEqual(error as? AccessKey.Problem, .invalid)
        }
    }
}
