import Foundation

/// Who made a network flow, as far as the filter can establish it.
enum FlowSender: Equatable {
    /// The route service: it carries the tunnel, so it is the one part of IPSurf that may use
    /// the network. Only a process that passes the full code-signing requirement gets this.
    case route
    /// The browser or one of Chromium's helpers. Any process claiming these identifiers gets
    /// it: the classification only ever restricts.
    case browser
    /// An identified process that is not part of IPSurf.
    case other
    /// Could not be identified (typically a process that has already exited, or unsigned code).
    case unknown
}

struct FlowShape: Equatable {
    var outbound: Bool
    var tcp: Bool
    var ipv4: Bool
    var remoteHost: String?
    var remotePort: Int?
}

/// The loopback ports the running route services registered.
struct RegisteredPorts: Equatable {
    var gates: Set<Int> = []
    var probes: Set<Int> = []
}

enum FilterDecision: Equatable {
    case allow
    case drop
    /// Denied, and it was an attempt to reach a probe port: the proof that the filter enforces.
    case dropProbe(Int)
}

/// The whole rule of the filter, without any system API (unit-tested).
///
/// The browser reaches exactly one thing: its route service's gate on IPv4 loopback. Everything
/// else it tries — directly, or through a system daemon acting for it, such as DNS — is dropped.
/// Other applications are never touched.
///
/// Dropped means that no data passes. macOS lets a TCP connection open before the filter's verdict,
/// so the engine's network process is also behind a kernel sandbox wall that refuses every
/// destination but loopback before a packet exists (tools/cef/patches/chromium/network-wall.patch).
enum FilterPolicy {
    /// - Parameters:
    ///   - process: who created the socket.
    ///   - app: the application the socket works for. They differ when a system daemon acts on
    ///     an application's behalf (mDNSResponder resolving a name for the browser).
    static func decide(process: FlowSender, app: FlowSender, flow: FlowShape, ports: RegisteredPorts) -> FilterDecision {
        // The route service's own sockets, and daemons working for it (its server's DNS).
        if process == .route || (app == .route && process != .browser) { return .allow }
        guard process == .browser || app == .browser else { return .allow }
        if process == .browser, flow.outbound, flow.tcp, flow.ipv4, flow.remoteHost == "127.0.0.1",
            let port = flow.remotePort
        {
            if ports.gates.contains(port) { return .allow }
            if ports.probes.contains(port) { return .dropProbe(port) }
        }
        return .drop
    }
}

/// Ports registered by live route-service connections. One registration per connection; closing
/// the connection (the service exited or crashed) withdraws it.
final class PortRegistry {
    private struct Entry {
        var gate: Int
        var probe: Int
        var probeDenied = false
    }

    private let lock = NSLock()
    private var entries: [UUID: Entry] = [:]

    func register(owner: UUID, gate: Int, probe: Int) -> Bool {
        guard (1...65535).contains(gate), (1...65535).contains(probe), gate != probe else { return false }
        lock.lock()
        defer { lock.unlock() }
        let others = entries.filter { $0.key != owner }.values
        guard !others.contains(where: { $0.gate == probe || $0.probe == gate || $0.gate == gate }) else {
            return false
        }
        entries[owner] = Entry(gate: gate, probe: probe)
        return true
    }

    func remove(owner: UUID) {
        lock.lock()
        defer { lock.unlock() }
        entries.removeValue(forKey: owner)
    }

    var ports: RegisteredPorts {
        lock.lock()
        defer { lock.unlock() }
        return RegisteredPorts(gates: Set(entries.values.map(\.gate)), probes: Set(entries.values.map(\.probe)))
    }

    func recordProbeDenial(port: Int) {
        lock.lock()
        defer { lock.unlock() }
        for (owner, entry) in entries where entry.probe == port { entries[owner]?.probeDenied = true }
    }

    func consumeProbeDenial(owner: UUID) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard entries[owner]?.probeDenied == true else { return false }
        entries[owner]?.probeDenied = false
        return true
    }
}
