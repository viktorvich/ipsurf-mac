import Darwin
import Foundation

/// A listening loopback port nothing may reach. The browser tries to (`FilterProbe`), and this
/// listener sends back the byte it gets. With the filter enforcing, the connect fails, or - next to
/// another content filter - opens and carries nothing, and the filter records the drop. A byte that
/// comes back means nothing contains the browser.
final class ProbeListener {
    let port: Int
    private let source: DispatchSourceRead

    init?() {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let bound = withUnsafeMutablePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { raw -> Bool in
                bind(fd, raw, length) == 0 && listen(fd, 16) == 0 && getsockname(fd, raw, &length) == 0
            }
        }
        guard bound else {
            close(fd)
            return nil
        }
        port = Int(UInt16(bigEndian: address.sin_port))
        _ = fcntl(fd, F_SETFL, O_NONBLOCK)
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: DispatchQueue(label: "app.ipsurf.mac.probe"))
        self.source = source
        source.setEventHandler {
            let client = accept(fd, nil, nil)
            guard client >= 0 else { return }
            DispatchQueue.global(qos: .userInitiated).async { Self.sendBack(client) }
        }
        source.setCancelHandler { close(fd) }
        source.resume()
    }

    deinit { source.cancel() }

    /// Waits a second at most for one byte and returns it.
    private static func sendBack(_ client: Int32) {
        defer { close(client) }
        // an accepted socket inherits the listener's non-blocking mode
        _ = fcntl(client, F_SETFL, 0)
        var timeout = timeval(tv_sec: 1, tv_usec: 0)
        setsockopt(client, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        var quiet: Int32 = 1
        setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &quiet, socklen_t(MemoryLayout<Int32>.size))
        var byte: UInt8 = 0
        if recv(client, &byte, 1, 0) == 1 { _ = send(client, &byte, 1, 0) }
    }
}
