import Foundation
import Network
import os.log

/// The loopback proxy the browser is started with, in front of the tunnel core. Its address and
/// the browser's credential stay the same while the core behind it restarts or switches servers.
///
/// Two roles with separate credentials: the browser (websites, only while the gate is open for its
/// profile) and the exit witness (only the IP-echo and time-zone hosts). Other programs on the Mac
/// can reach 127.0.0.1 too; without a session credential they get 407.
///
/// Behind the gate the core has one door per masked kind. A page passes only through a door whose
/// own exit was verified to be the profile's address since this core started (the
/// TunnelController's witness, per kind). The core answers a CONNECT before it has reached
/// anything, so a door is trusted with a connection only once the site's first bytes came back
/// through it («commit»). Until then the gate keeps what the browser sent and gives it to the next
/// verified door if this one closes without an answer and what it got cannot have had an effect at
/// the site (`isReplaySafe`), or, for a TLS handshake, also runs the next door alongside a door that
/// stays silent for longer than it should. A door that lost a connection is tried last and
/// reported, and the witness re-checks it.
///
/// A connection the browser keeps open (HTTP/2) cannot be handed over: when a request through it
/// hears nothing for longer than its door's patience while nothing at all comes through that door,
/// the gate checks that channel's responsiveness and can reopen the stalled connection through an
/// already verified, responding alternative.
final class LocalGate {
    struct Upstream: Equatable {
        let port: Int
        let authorization: String
        /// How long the site's first answer may take through this door before the next door
        /// is tried alongside it (TLS only).
        let patience: TimeInterval
    }

    struct StallCheck {
        let port: Int
        let alternatives: [Int]
        let timeout: TimeInterval
    }

    struct Endpoint {
        let port: Int
        /// A URLSession proxy for the witness role.
        let witness: ProxyConfiguration
    }

    private struct PendingStall {
        let id = UUID()
        let started: TimeInterval
    }

    private struct StallCooldown {
        let until: TimeInterval
        let lastReply: TimeInterval
    }

    private enum ListenerProblem: Error { case unexpectedPort, cancelled, unresponsive }

    private struct ListenerCheck {
        let connection: NWConnection
        let header: Data
        let deadline: DispatchWorkItem
    }

    enum Admission: Equatable {
        case through([Upstream])
        case wait, refuse
    }

    /// The IP-echo hosts, and the location services asked once per exit address (Region).
    static let witnessHosts: Set<String> = Set([
        "checkip.amazonaws.com:443", "api.ipify.org:443", "ipv4.icanhazip.com:443",
    ]).union(Region.services.map { $0.url.host! + ":443" })

    static let log = Logger(subsystem: Identifiers.route, category: "gate")

    /// How long a page's connection waits for its profile's route to be verified.
    var holdLimit: TimeInterval = 12

    private let queue = DispatchQueue(label: "app.ipsurf.mac.gate", qos: .userInitiated)
    private var listener: NWListener?
    private var starting: ((Result<Endpoint, Error>) -> Void)?
    private var preferredPort: NWEndpoint.Port?
    private var listening = false
    private var listenerCheck: ListenerCheck?
    private var reopenTask: DispatchWorkItem?
    private var reopenDelay: TimeInterval = 0.25
    /// Called on the main queue when the listener becomes (un)available.
    var availabilityChanged: ((Bool) -> Void)?
    private var bridges: [UUID: GateBridge] = [:]
    private let witnessPassword = UUID().uuidString + UUID().uuidString
    /// Browser credentials of this service run: Basic authorization -> profile.
    private var profileOf: [String: UUID] = [:]
    private var passwords: [UUID: String] = [:]
    /// The profile the tunnel runs for, and whether its pages may pass now.
    private var profile: UUID?
    private var open = false
    /// The core's doors (one per kind) and those verified, fastest first, with their latency.
    private var doors: [XrayEngine.Door] = []
    private var authorization = ""
    private var verified: [Int] = []
    private var latency: [Int: TimeInterval] = [:]
    private var held: [(bridge: GateBridge, since: Date)] = []
    private(set) var port: NWEndpoint.Port?
    /// A connection failed before the site answered, or no door could carry it (nil). Main queue.
    var upstreamFailure: ((Int?) -> Void)?
    /// A running website stream is stalled. Probe independently of the exit audit. Main queue.
    var checkStall: ((StallCheck, @escaping (Set<Int>) -> Void) -> Void)?
    private var suspended: [Int: TimeInterval] = [:]
    private var deprioritized: [Int: TimeInterval] = [:]
    private var pendingStalls: [Int: PendingStall] = [:]
    private var cooldowns: [Int: StallCooldown] = [:]
    private var siteReplies: [Int: TimeInterval] = [:]
    private var availableDoors: [Int] {
        let active = verified.filter { suspended[$0] == nil }
        return active.filter { deprioritized[$0] == nil } + active.filter { deprioritized[$0] != nil }
    }
    private var sweepScheduled = false

    /// Listen on 127.0.0.1: on `preferredPort` if it is free (the port a browser already uses after
    /// this service was restarted), otherwise on any free port. `completion` runs on the main queue.
    func start(preferredPort: Int?, completion: @escaping (Result<Endpoint, Error>) -> Void) {
        queue.async {
            self.starting = completion
            self.preferredPort = preferredPort.flatMap { UInt16(exactly: $0) }.flatMap { NWEndpoint.Port(rawValue: $0) }
            self.listen()
        }
    }

    /// The browser keeps the proxy's endpoint for its whole life: after the first bind the gate only
    /// ever listens on that same port again.
    private func listen() {
        stopListening()
        do {
            let tcp = NWProtocolTCP.Options()
            tcp.noDelay = true
            let parameters = NWParameters(tls: nil, tcp: tcp)
            parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: port ?? preferredPort ?? .any)
            // Reuse only to rebind our own port after our own listener went away.
            parameters.allowLocalEndpointReuse = port != nil
            let next = try NWListener(using: parameters)
            listener = next
            next.stateUpdateHandler = { [weak self, weak next] state in
                guard let self, let next, self.listener === next else { return }
                switch state {
                case .ready:
                    guard let bound = next.port, self.port == nil || self.port == bound else {
                        self.listenerLost(ListenerProblem.unexpectedPort)
                        return
                    }
                    if self.port == nil { self.port = bound }
                    self.reopenTask?.cancel()
                    self.reopenTask = nil
                    self.reopenDelay = 0.25
                    self.setListening(true)
                    self.finishStart(
                        .success(
                            Endpoint(
                                port: Int(bound.rawValue),
                                witness: Self.proxy(port: bound, user: "witness", password: self.witnessPassword))))
                case .waiting(let error):
                    if self.port == nil {
                        self.listenerLost(error)
                    } else {
                        self.setListening(false)
                        self.scheduleListen(after: 2)
                    }
                case .failed(let error):
                    self.listenerLost(error)
                case .cancelled:
                    self.listenerLost(ListenerProblem.cancelled)
                default:
                    break
                }
            }
            next.newConnectionHandler = { [weak self, weak next] client in
                guard let self, let next, self.listener === next, self.bridges.count < 256 else {
                    client.cancel()
                    return
                }
                let id = UUID()
                let bridge = GateBridge(client: client, queue: self.queue, gate: self) { [weak self] in
                    self?.bridges.removeValue(forKey: id)
                }
                self.bridges[id] = bridge
                bridge.start()
            }
            next.start(queue: queue)
        } catch {
            listenerLost(error)
        }
    }

    private func finishStart(_ result: Result<Endpoint, Error>) {
        guard let done = starting else { return }
        starting = nil
        DispatchQueue.main.async { done(result) }
    }

    private func setListening(_ value: Bool) {
        guard value != listening else { return }
        listening = value
        DispatchQueue.main.async { [weak self] in self?.availabilityChanged?(value) }
    }

    private func stopListening() {
        cancelListenerCheck()
        reopenTask?.cancel()
        reopenTask = nil
        let previous = listener
        listener = nil
        previous?.cancel()
        setListening(false)
    }

    private func listenerLost(_ error: Error) {
        stopListening()
        if port == nil {
            if preferredPort != nil {
                preferredPort = nil
                listen()
                return
            }
            finishStart(.failure(error))
            return
        }
        scheduleListen(after: reopenDelay)
        reopenDelay = min(reopenDelay * 2, 8)
    }

    private func scheduleListen(after delay: TimeInterval) {
        guard reopenTask == nil else { return }
        let task = DispatchWorkItem { [weak self] in self?.listen() }
        reopenTask = task
        queue.asyncAfter(deadline: .now() + delay, execute: task)
    }

    /// After sleep: check our actual accept path before trusting the listener's state.
    func verifyListener() {
        queue.async { self.checkListener() }
    }

    private func checkListener() {
        guard listenerCheck == nil else { return }
        guard let port, listener != nil else {
            listen()
            return
        }
        setListening(false)
        // Send only a fresh marker. The check can succeed solely when our own bridge sees it.
        // A TCP connection or bytes returned by an unrelated listener do not establish readiness.
        let header = Data("IPSurf listener \(UUID().uuidString)".utf8)
        let connection = NWConnection(host: "127.0.0.1", port: port, using: .tcp)
        let deadline = DispatchWorkItem { [weak self, weak connection] in
            guard let self, let connection, self.listenerCheck?.connection === connection else { return }
            self.listenerLost(ListenerProblem.unresponsive)
        }
        listenerCheck = ListenerCheck(connection: connection, header: header, deadline: deadline)
        connection.stateUpdateHandler = { [weak self, weak connection] state in
            guard let self, let connection, self.listenerCheck?.connection === connection else { return }
            switch state {
            case .ready:
                connection.send(content: header + Data("\r\n\r\n".utf8), completion: .idempotent)
            case .waiting(.posix(.ECONNREFUSED)), .failed(.posix(.ECONNREFUSED)):
                // A refused loopback connection has already proved the port is not accepting.
                self.listen()
            case .failed(let error):
                self.listenerLost(error)
            default:
                break
            }
        }
        queue.asyncAfter(deadline: .now() + 1, execute: deadline)
        connection.start(queue: queue)
    }

    private func cancelListenerCheck() {
        let check = listenerCheck
        listenerCheck = nil
        check?.deadline.cancel()
        check?.connection.cancel()
    }

    func acceptListenerCheck(_ header: Data) -> Bool {
        guard let check = listenerCheck, check.header == header else { return false }
        cancelListenerCheck()
        reopenTask?.cancel()
        reopenTask = nil
        setListening(true)
        return true
    }

    private static func proxy(port: NWEndpoint.Port, user: String, password: String) -> ProxyConfiguration {
        var proxy = ProxyConfiguration(httpCONNECTProxy: .hostPort(host: "127.0.0.1", port: port))
        proxy.allowFailover = false
        proxy.excludedDomains = []
        proxy.matchDomains = []
        proxy.applyCredential(username: user, password: password)
        return proxy
    }

    /// The user name and password of one profile's browser (the same for this service's life).
    func browserCredential(for profile: UUID) -> (user: String, password: String) {
        queue.sync {
            let user = "p-" + profile.uuidString.prefix(8).lowercased()
            if let existing = passwords[profile] { return (user, existing) }
            let password = UUID().uuidString + UUID().uuidString
            passwords[profile] = password
            profileOf[Self.basic(user, password)] = profile
            return (user, password)
        }
    }

    static func basic(_ user: String, _ password: String) -> String {
        "Basic " + Data("\(user):\(password)".utf8).base64EncodedString()
    }

    /// The doors a request can go through now (verified, not suspended), fastest first.
    func verifiedPorts() -> [Int] { queue.sync { availableDoors } }

    /// The core behind the gate. Nil = no tunnel: every connection is refused locally. A new core
    /// starts with no verified door: pages wait for the witness.
    func setUpstream(_ running: XrayEngine.Running?) {
        queue.async {
            self.doors = running?.doors ?? []
            self.authorization = running?.authorization ?? ""
            self.verified = []
            self.latency = [:]
            self.suspended = [:]
            self.deprioritized = [:]
            self.pendingStalls = [:]
            self.cooldowns = [:]
            self.siteReplies = [:]
            if running == nil { self.closeAll(includingWitness: true) }
        }
    }

    /// The doors whose exit the witness saw as the profile's address, fastest first, with the
    /// time the witness took through each.
    func setVerified(_ list: [(port: Int, seconds: TimeInterval)], observedAt: [Int: TimeInterval] = [:]) {
        queue.async {
            let known = list.filter { item in self.doors.contains { $0.port == item.port } }
            let revoked = Set(self.verified).subtracting(known.map(\.port))
            self.verified = known.map(\.port)
            if !revoked.isEmpty {
                for bridge in Array(self.bridges.values) where !bridge.isWitness {
                    bridge.revokeDoors(revoked)
                }
                for port in revoked {
                    self.pendingStalls.removeValue(forKey: port)
                    self.cooldowns.removeValue(forKey: port)
                    self.siteReplies.removeValue(forKey: port)
                }
            }
            // A proof collected before suspension cannot restore the door just because it arrived later.
            self.suspended = self.suspended.filter { port, since in
                self.verified.contains(port) && (observedAt[port] ?? 0) <= since
            }
            self.deprioritized = self.deprioritized.filter { port, since in
                self.verified.contains(port) && (observedAt[port] ?? 0) <= since
            }
            self.latency = Dictionary(known.map { ($0.port, $0.seconds) }, uniquingKeysWith: { first, _ in first })
            self.release()
            self.sweep()
        }
    }

    func scheduleSweep() {
        guard !sweepScheduled else { return }
        sweepScheduled = true
        queue.asyncAfter(deadline: .now() + 1) { [weak self] in
            self?.sweepScheduled = false
            self?.sweep()
        }
    }

    /// Recent site traffic distinguishes a silent check from a silent route.
    func heardWebsite(since: TimeInterval) -> Bool {
        queue.sync { siteReplies.values.contains { $0 >= since } }
    }

    /// The verified doors through which a site's bytes arrived since `since` (system uptime): a slow link
    /// full of a download keeps them working while a witness round times out on it.
    func carryingDoors(since: TimeInterval) -> [Int] {
        queue.sync { verified.filter { (siteReplies[$0] ?? -.infinity) >= since } }
    }

    /// Withdraw every verified door except these, keeping their measured times.
    func keepVerified(_ ports: Set<Int>) {
        queue.async {
            let kept = self.verified.filter { ports.contains($0) }.map { (port: $0, seconds: self.latency[$0] ?? 1) }
            self.setVerified(kept)
        }
    }

    /// Pages are exchanging bytes: a connection still choosing its door after the browser spoke, or bytes
    /// either way in the last 5 s. A fresh core would end them, so a rebuild waits (regression test).
    func pagesBusy() -> Bool {
        queue.sync {
            let now = ProcessInfo.processInfo.systemUptime
            return bridges.values.contains { bridge in
                !bridge.isWitness && (bridge.choosing || (bridge.admittedThrough && now - bridge.activeAt < 5))
            }
        }
    }

    func siteAnswered(on port: Int) {
        guard verified.contains(port) else { return }
        siteReplies[port] = ProcessInfo.processInfo.systemUptime
        deprioritized.removeValue(forKey: port)
    }

    private func sweep() {
        let now = Date()
        let uptime = ProcessInfo.processInfo.systemUptime
        var byPort: [Int: [GateBridge]] = [:]
        for bridge in bridges.values where !bridge.isWitness {
            if let port = bridge.committedPort { byPort[port, default: []].append(bridge) }
        }
        guard !byPort.isEmpty else { return }
        let available = availableDoors
        for (port, list) in byPort {
            let patience = Self.patience(after: latency[port])
            if !available.contains(port) {
                guard !available.isEmpty else { continue }
                for bridge in list where now.timeIntervalSince(bridge.heardAt) > patience { bridge.stop() }
                continue
            }
            let alternatives = available.filter { $0 != port }
            let heard = list.map(\.heardAt).max() ?? .distantPast
            guard pendingStalls[port] == nil,
                let asked = list.compactMap(\.askedAt).min(),
                now.timeIntervalSince(max(heard, asked)) > max(2, patience),
                let probe = checkStall
            else { continue }
            let lastReply = siteReplies[port] ?? 0
            if let cooldown = cooldowns[port], uptime < cooldown.until, lastReply <= cooldown.lastReply { continue }
            let pending = PendingStall(started: uptime)
            pendingStalls[port] = pending
            let timeout = min(8, max(2.5, 2.5 * (latency[port] ?? 1)))
            let check = StallCheck(port: port, alternatives: alternatives, timeout: timeout)
            DispatchQueue.main.async { [weak self] in
                probe(check) { responding in
                    self?.queue.async { [weak self] in self?.applyStall(check, pending: pending, responding: responding) }
                }
            }
        }
        scheduleSweep()
    }

    private func applyStall(_ check: StallCheck, pending: PendingStall, responding: Set<Int>) {
        let port = check.port
        guard pendingStalls[port]?.id == pending.id else { return }
        pendingStalls.removeValue(forKey: port)
        let lastReply = siteReplies[port] ?? 0
        let healthy = responding.contains(port) || lastReply >= pending.started
        // A successful check cools down this stall. Subsequent site bytes allow a new stall to be checked.
        cooldowns[port] = StallCooldown(
            until: ProcessInfo.processInfo.systemUptime + (healthy ? 60 : 5), lastReply: lastReply)
        guard !healthy, availableDoors.contains(port) else { return }
        let canSwitch = availableDoors.contains { other in
            other != port && (responding.contains(other) || (siteReplies[other] ?? 0) >= pending.started)
        }
        if canSwitch {
            suspended[port] = ProcessInfo.processInfo.systemUptime
            release()
            sweep()
        }
        DispatchQueue.main.async { [weak self] in self?.upstreamFailure?(canSwitch ? port : nil) }
    }

    /// The profile the tunnel runs for, open or still being verified (nil = none). Every website
    /// connection of any other profile is cut; while not open, its own pages wait.
    func setProfile(_ id: UUID?, open: Bool) {
        queue.async {
            self.profile = id
            self.open = open && id != nil
            for bridge in Array(self.bridges.values) where !bridge.isWitness {
                let foreign = id == nil || bridge.profile != id
                if foreign || (!self.open && bridge.admittedThrough) { bridge.stop() }
            }
            self.release()
        }
    }

    /// A door lost a connection before the site answered through it: try it last from now on and
    /// let the witness look at it.
    func doorFailed(_ port: Int) {
        if verified.contains(port) { deprioritized[port] = ProcessInfo.processInfo.systemUptime }
        DispatchQueue.main.async { self.upstreamFailure?(port) }
    }

    /// No verified door could carry a connection, or the last one to try stays silent: the witnesses
    /// are asked whether the route still works.
    func routeFailed() { DispatchQueue.main.async { self.upstreamFailure?(nil) } }

    func hold(_ bridge: GateBridge) {
        held.append((bridge, Date()))
        queue.asyncAfter(deadline: .now() + holdLimit) { [weak self, weak bridge] in
            guard let self, let bridge, let i = self.held.firstIndex(where: { $0.bridge === bridge }) else { return }
            self.held.remove(at: i)
            bridge.admit()
        }
    }

    /// Held connections go on once their profile is open with a verified door (or are refused).
    private func release() {
        guard !held.isEmpty, open, !availableDoors.isEmpty else { return }
        let waiting = held
        held.removeAll()
        for item in waiting { item.bridge.admit() }
    }

    func closeAll() { queue.async { self.closeAll(includingWitness: true) } }

    private func closeAll(includingWitness: Bool) {
        for bridge in Array(bridges.values) where includingWitness || !bridge.isWitness { bridge.stop() }
    }

    /// Which role an authorization is: the witness, a profile's browser, or nothing (407).
    func role(of authorization: String) -> (witness: Bool, profile: UUID?)? {
        if authorization == Self.basic("witness", witnessPassword) { return (true, nil) }
        if let p = profileOf[authorization] { return (false, p) }
        return nil
    }

    /// Where a connection may go: the witness through any door (verified first; it only reaches
    /// the IP-echo and time-zone services), a page only through verified doors of the open profile;
    /// the active profile's pages wait while its exit is being verified.
    func admission(witness: Bool, profile: UUID?, mayWait: Bool) -> Admission {
        Self.admission(
            witness: witness, profile: profile, mayWait: mayWait, activeProfile: self.profile, open: open,
            doors: doors.map(\.port), verified: availableDoors, latency: latency, authorization: authorization)
    }

    /// The admission rule itself, without state (unit-tested).
    static func admission(
        witness: Bool, profile: UUID?, mayWait: Bool, activeProfile: UUID?, open: Bool, doors: [Int],
        verified: [Int], latency: [Int: TimeInterval], authorization: String
    ) -> Admission {
        func upstream(_ port: Int) -> Upstream {
            Upstream(port: port, authorization: authorization, patience: patience(after: latency[port]))
        }
        if witness {
            let ordered = verified + doors.filter { !verified.contains($0) }
            return ordered.isEmpty ? .refuse : .through(ordered.map(upstream))
        }
        guard let profile, profile == activeProfile else { return .refuse }
        if open, !verified.isEmpty { return .through(verified.map(upstream)) }
        return mayWait ? .wait : .refuse
    }

    /// Bytes that may be sent to a site a second time: TLS handshake records only (a ClientHello:
    /// nothing has happened at the site before its answer; early application data is not), or one
    /// request of an idempotent HTTP method (RFC 9110 9.2.2). A plain POST and anything after it
    /// are never repeated.
    static func isReplaySafe(_ data: Data) -> Bool { isHandshakeOnly(data) || isIdempotentRequest(data) }

    static func isHandshakeOnly(_ data: Data) -> Bool {
        let bytes = [UInt8](data)
        guard !bytes.isEmpty else { return false }
        var offset = 0
        while offset < bytes.count {
            guard bytes[offset] == 0x16 else { return false }
            guard offset + 5 <= bytes.count else { return true }  // the rest of this record is still coming
            offset += 5 + (Int(bytes[offset + 3]) << 8 | Int(bytes[offset + 4]))
        }
        return true
    }

    static func isIdempotentRequest(_ data: Data) -> Bool {
        guard let space = data.firstIndex(of: 0x20), space - data.startIndex <= 8,
            let method = String(data: data[data.startIndex..<space], encoding: .ascii),
            ["GET", "HEAD", "OPTIONS", "TRACE"].contains(method)
        else { return false }
        // exactly one request, nothing pipelined after it
        guard let end = data.range(of: Data("\r\n\r\n".utf8)) else { return true }
        return end.upperBound == data.endIndex
    }

    /// A TLS server answers a ClientHello within about the time the witness's whole request took
    /// through the same door; twice that, within 1.5-6 s, before the next door joins in.
    static func patience(after witnessSeconds: TimeInterval?) -> TimeInterval {
        guard let witnessSeconds else { return 3 }
        return min(max(witnessSeconds * 2, 1.5), 6)
    }
}
