import XCTest

/// The proof of the filter is «no byte gets through»: next to another content filter a connect can
/// succeed although IPSurf's filter drops it. Without a filter the byte must come back, or the
/// browser would trust a filter that is not there; a connection that opens and carries nothing must
/// not count as open, or the browser would never start next to another filter.
final class FilterProbeTests: XCTestCase {
    func testWithoutAFilterTheByteComesBack() throws {
        let listener = try XCTUnwrap(ProbeListener())
        XCTAssertEqual(FilterProbe.attempt(port: listener.port), FilterProbe.Attempt(blocked: false, reached: true))
    }

    func testAConnectionThatOpensAndCarriesNothingIsBlocked() throws {
        // what is left of a dropped attempt next to another filter: the connect succeeds (the kernel
        // finishes it from the backlog), and nothing ever comes back
        let silent = try XCTUnwrap(SilentPort())
        XCTAssertEqual(FilterProbe.attempt(port: silent.port), FilterProbe.Attempt(blocked: true, reached: false))
    }
}

/// A loopback port that listens and never accepts.
private final class SilentPort {
    let port: Int
    private let descriptor: Int32

    init?() {
        descriptor = socket(AF_INET, SOCK_STREAM, 0)
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let fd = descriptor
        let bound = withUnsafeMutablePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { raw in
                bind(fd, raw, length) == 0 && listen(fd, 4) == 0 && getsockname(fd, raw, &length) == 0
            }
        }
        guard bound else { return nil }
        port = Int(UInt16(bigEndian: address.sin_port))
    }

    deinit { close(descriptor) }
}
