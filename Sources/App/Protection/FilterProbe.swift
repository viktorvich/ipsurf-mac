import Darwin

/// One attempt to reach the probe port, where `ProbeListener` sends every byte back.
///
/// With IPSurf's filter alone, macOS 27 fails the connect itself (EBADF, although the descriptor
/// stays valid before and after). Next to another content filter the connect can succeed before
/// IPSurf's drop lands. So the filter holds only if no byte gets through - and says it dropped the
/// attempt (`FilterGuard`).
enum FilterProbe {
    struct Attempt: Equatable {
        /// The connection was refused, or it opened and carried nothing.
        var blocked: Bool
        /// A byte went to the listener and came back: nothing filters this app.
        var reached: Bool
    }

    static func attempt(port: Int) -> Attempt {
        let nothing = Attempt(blocked: false, reached: false)
        let descriptor = socket(AF_INET, SOCK_STREAM, 0)
        guard descriptor >= 0 else { return nothing }
        defer { close(descriptor) }
        var timeout = timeval(tv_sec: 1, tv_usec: 0)
        let size = socklen_t(MemoryLayout<timeval>.size)
        setsockopt(descriptor, SOL_SOCKET, SO_SNDTIMEO, &timeout, size)
        setsockopt(descriptor, SOL_SOCKET, SO_RCVTIMEO, &timeout, size)
        var quiet: Int32 = 1
        setsockopt(descriptor, SOL_SOCKET, SO_NOSIGPIPE, &quiet, socklen_t(MemoryLayout<Int32>.size))
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = in_port_t(UInt16(clamping: port).bigEndian)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        let validBefore = fcntl(descriptor, F_GETFD) >= 0
        let result = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        if result != 0 {
            let code = errno
            let validAfter = fcntl(descriptor, F_GETFD) >= 0
            let refused = validBefore && validAfter && [EPERM, EACCES, EBADF, ECONNRESET].contains(code)
            return Attempt(blocked: refused, reached: false)
        }
        var byte: UInt8 = 0x49
        var answer: UInt8 = 0
        let reached = send(descriptor, &byte, 1, 0) == 1 && recv(descriptor, &answer, 1, 0) == 1 && answer == byte
        return Attempt(blocked: !reached, reached: reached)
    }
}
