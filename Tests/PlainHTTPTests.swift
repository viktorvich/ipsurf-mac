import XCTest

/// Plain http:// requests through the gate: nothing meant for the local proxy reaches a site, and the
/// browser cannot send a second request (with its proxy headers) down the same connection.
final class PlainHTTPTests: XCTestCase {
    func testProxyHeadersNeverReachTheSite() throws {
        let request = try XCTUnwrap(
            PlainRequest(lines: [
                "GET http://example.com:8080/path?q=1#part HTTP/1.1", "Proxy-Authorization: Basic TEST",
                "Proxy-Connection: keep-alive", "Connection: x-hop, keep-alive", "X-Hop: 1", "Accept: */*",
            ]))
        XCTAssertEqual(request.host, "example.com")
        XCTAssertEqual(request.port, 8080)
        let head = String(decoding: request.head, as: UTF8.self)
        XCTAssertTrue(head.hasPrefix("GET /path?q=1 HTTP/1.1\r\n"), head)
        XCTAssertFalse(head.lowercased().contains("proxy-"), head)
        XCTAssertFalse(head.contains("X-Hop"), head)
        XCTAssertTrue(head.contains("Host: example.com:8080\r\n"), head)
        XCTAssertTrue(head.hasSuffix("Connection: close\r\n\r\n"), head)
    }

    func testOnlyAbsoluteHTTPRequestsAreTaken() {
        for line in [
            "GET https://example.com/ HTTP/1.1", "CONNECT example.com:443 HTTP/1.1", "GET /relative HTTP/1.1",
            "GET http://user@example.com/ HTTP/1.1", "GET http:///nohost HTTP/1.1",
        ] {
            XCTAssertNil(PlainRequest(lines: [line]), line)
        }
    }

    func testTheSitesAnswerEndsTheConnection() {
        var rewriter = ResponseHeadRewriter()
        let first = rewriter.feed(Data("HTTP/1.1 100 Continue\r\n\r\nHTTP/1.1 200 OK\r\nConnection: keep-alive\r\n".utf8))
        XCTAssertEqual(first, Data("HTTP/1.1 100 Continue\r\n\r\n".utf8))
        let rest = rewriter.feed(Data("Content-Length: 2\r\n\r\nok".utf8))
        XCTAssertEqual(rest, Data("HTTP/1.1 200 OK\r\nContent-Length: 2\r\nConnection: close\r\n\r\nok".utf8))
    }
}
