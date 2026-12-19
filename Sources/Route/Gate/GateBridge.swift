import Foundation
import Network

/// One browser connection: the request (CONNECT, or a plain `http://` request), the admission,
/// then the doors tried for it until one carries the site's answer.
final class GateBridge {
    /// One try through one door of the core.
    private final class Attempt {
        let upstream: LocalGate.Upstream
        let connection: NWConnection
        /// The core accepted the CONNECT: what the browser sent goes to this door too.
        var accepted = false
        var sent = 0
        var sending = false
        var patienceArmed = false
        init(upstream: LocalGate.Upstream, connection: NWConnection) {
            self.upstream = upstream
            self.connection = connection
        }
    }

    private static let replayLimit = 256 * 1024
    private static let answerLimit: TimeInterval = 40

    private let client: NWConnection
    private let queue: DispatchQueue
    private weak var gate: LocalGate?
    private let finish: () -> Void
    private var header = Data()
    private var stopped = false
    private var waited = false
    private var target = ""
    /// A plain `http://` request: the browser gets no «connected», and the site's response head is
    /// marked as the last one on this connection.
    private var response: ResponseHeadRewriter?
    /// What the browser sent before a door was committed (bounded to `replayLimit`; replayed only while safe).
    private var pending = Data()
    private var replayable = true
    private var singleRecipient = false
    private var readPaused = false
    /// A door that closed before answering was given one more try (when it was the only one left).
    private var retried = false
    private var candidates: [LocalGate.Upstream] = []
    private var attempts: [Attempt] = []
    private var committed: Attempt?
    private var sentAt = Date.distantPast
    private(set) var isWitness = false
    /// The door carrying this connection once committed, when it last sent anything, and since when
    /// the browser has been waiting for it (nil = not waiting).
    private(set) var committedPort: Int?
    private(set) var heardAt = Date()
    private(set) var askedAt: Date?
    /// A door was chosen for it (for CONNECT the browser was told «connected»).
    private(set) var admittedThrough = false
    /// When the browser or the site last sent bytes through this connection (system uptime).
    private(set) var activeAt = ProcessInfo.processInfo.systemUptime
    private var spoke = false
    /// The browser has spoken and no door has answered yet.
    var choosing: Bool { !stopped && admittedThrough && committed == nil && spoke }
    /// The profile whose page opened this connection (nil for the witness).
    private(set) var profile: UUID?

    init(client: NWConnection, queue: DispatchQueue, gate: LocalGate, finish: @escaping () -> Void) {
        self.client = client
        self.queue = queue
        self.gate = gate
        self.finish = finish
    }

    func start() {
        client.stateUpdateHandler = { [weak self] state in
            if case .failed = state { self?.stop() }
        }
        client.start(queue: queue)
        armDeadline(after: Self.answerLimit)
        readHeader()
    }

    /// A browser may open an idle local socket and never send a request, and a connection whose
    /// doors all stay silent must end too. A plain upload still on its way to the site may take
    /// longer: it ends only once nothing has been sent for a while.
    private func armDeadline(after delay: TimeInterval) {
        queue.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, !self.stopped, self.committed == nil else { return }
            if self.response != nil, !self.replayable, Date().timeIntervalSince(self.sentAt) < 30 {
                self.armDeadline(after: 30)
                return
            }
            if self.admittedThrough { self.gate?.routeFailed() }
            self.stop()
        }
    }

    private func readHeader() {
        client.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { [weak self] data, _, done, error in
            guard let self, !self.stopped else { return }
            if let data { self.header.append(data) }
            if let range = self.header.range(of: Data("\r\n\r\n".utf8)), range.lowerBound <= 65_536 {
                self.request(header: self.header[..<range.lowerBound], remainder: self.header[range.upperBound...])
            } else if self.header.count > 65_536 {
                self.reject(431)
            } else if done || error != nil {
                self.stop()
            } else {
                self.readHeader()
            }
        }
    }

    private func request(header: Data.SubSequence, remainder: Data.SubSequence) {
        if remainder.isEmpty, gate?.acceptListenerCheck(Data(header)) == true {
            stop()
            return
        }
        guard let text = String(data: Data(header), encoding: .utf8) else {
            reject(400)
            return
        }
        let lines = text.components(separatedBy: "\r\n")
        let first = lines[0].split(separator: " ")
        guard first.count == 3, first[2] == "HTTP/1.1" || first[2] == "HTTP/1.0" else {
            reject(400)
            return
        }
        let connect = first[0] == "CONNECT"
        let plain = connect ? nil : PlainRequest(lines: lines)
        guard connect || plain != nil else {
            reject(405)
            return
        }
        let auths = lines.dropFirst().filter { $0.lowercased().hasPrefix("proxy-authorization:") }
        guard auths.count == 1,
            let authorization = auths[0].split(separator: ":", maxSplits: 1).last?
                .trimmingCharacters(in: .whitespaces),
            let role = gate?.role(of: authorization)
        else {
            reject(407)
            return
        }
        let target = plain?.authority ?? String(first[1])
        if connect {
            guard target.utf8.count < 300, !target.contains("@"), !target.contains("/"),
                let colon = target.lastIndex(of: ":"), let port = Int(target[target.index(after: colon)...]),
                (1...65535).contains(port)
            else {
                reject(400)
                return
            }
        }
        isWitness = role.witness
        profile = role.profile
        if isWitness, !connect || !LocalGate.witnessHosts.contains(target.lowercased()) {
            reject(403)
            return
        }
        self.target = target
        if let plain {
            response = ResponseHeadRewriter()
            pending = plain.head + Data(remainder)
        } else {
            pending = Data(remainder)
        }
        self.header.removeAll()
        admit()
    }

    /// Ask the gate where this connection may go (again after a wait).
    func admit() {
        guard !stopped, let gate else { return }
        let decision = gate.admission(witness: isWitness, profile: profile, mayWait: !waited)
        switch decision {
        case .refuse: reject(503)
        case .wait:
            waited = true
            gate.hold(self)
        case .through(let list):
            candidates = list
            admittedThrough = true
            if response != nil {
                tryNextDoor()
                readClient()
                return
            }
            // The browser sends its first bytes (a TLS ClientHello) only after «connected»; they
            // are kept until a door carries the answer.
            client.send(
                content: Data("HTTP/1.1 200 Connection Established\r\n\r\n".utf8),
                completion: .contentProcessed { [weak self] error in
                    guard let self, !self.stopped else { return }
                    if error != nil {
                        self.stop()
                        return
                    }
                    self.readClient()
                    self.tryNextDoor()
                })
        }
    }

    // MARK: doors

    /// Dial the next candidate door; with nothing left and nothing running, the connection ends.
    private func tryNextDoor() {
        guard !stopped, committed == nil else { return }
        guard !candidates.isEmpty, replayable else {
            if attempts.isEmpty {
                gate?.routeFailed()
                stop()
            }
            return
        }
        let upstream = candidates.removeFirst()
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        let parameters = NWParameters(tls: nil, tcp: tcp)
        parameters.requiredInterfaceType = .loopback
        let connection = NWConnection(
            host: "127.0.0.1", port: NWEndpoint.Port(rawValue: UInt16(upstream.port))!,
            using: parameters)
        let attempt = Attempt(upstream: upstream, connection: connection)
        attempts.append(attempt)
        connection.stateUpdateHandler = { [weak self, weak attempt] state in
            guard let self, let attempt, !self.stopped else { return }
            switch state {
            case .ready:
                let request =
                    "CONNECT \(self.target) HTTP/1.1\r\nHost: \(self.target)\r\n"
                    + "Proxy-Authorization: \(upstream.authorization)\r\n\r\n"
                connection.send(
                    content: Data(request.utf8),
                    completion: .contentProcessed { [weak self] error in
                        guard let self, !self.stopped else { return }
                        if error != nil {
                            self.lost(attempt)
                            return
                        }
                        self.readCoreReply(attempt)
                    })
            case .failed: self.lost(attempt)
            default: break
            }
        }
        connection.start(queue: queue)
    }

    /// A TLS site answers the ClientHello at once; a door silent for longer than its patience
    /// after receiving the handshake gets the next door alongside (never for other protocols).
    /// With no next door the connection keeps waiting, and a check of the route is asked for: a
    /// server that has gone silent must not stay shown as working.
    private func armPatience(_ attempt: Attempt) {
        guard !attempt.patienceArmed else { return }
        attempt.patienceArmed = true
        queue.asyncAfter(deadline: .now() + attempt.upstream.patience) { [weak self, weak attempt] in
            guard let self, let attempt, !self.stopped, self.committed == nil, !self.singleRecipient,
                self.attempts.last === attempt, self.replayable, LocalGate.isHandshakeOnly(self.pending)
            else {
                return
            }
            if self.candidates.isEmpty { self.gate?.routeFailed() }
            self.tryNextDoor()
        }
    }

    /// Guarantee a single upstream recipient whenever non-handshake bytes arrive (or the buffer
    /// reaches its limit): cancel any parallel speculative door BEFORE those bytes can ever be sent
    /// to more than one door.
    private func enforceSingleRecipient(disableReplay: Bool) {
        singleRecipient = true
        if disableReplay { replayable = false }
        guard attempts.count > 1 else { return }
        let keeper = attempts.first(where: { $0.accepted }) ?? attempts[0]
        for other in attempts where other !== keeper {
            other.connection.cancel()
        }
        attempts = [keeper]
    }

    /// The core's own reply to the CONNECT («200» comes before it reached anything).
    private func readCoreReply(_ attempt: Attempt, buffer: Data = Data()) {
        attempt.connection.receive(minimumIncompleteLength: 1, maximumLength: 16_384) {
            [weak self, weak attempt] data, _, done, error in
            guard let self, let attempt, !self.stopped, self.attempts.contains(where: { $0 === attempt }) else {
                return
            }
            var buffer = buffer
            if let data { buffer.append(data) }
            if let range = buffer.range(of: Data("\r\n\r\n".utf8)) {
                let head = String(data: buffer[..<range.lowerBound], encoding: .utf8) ?? ""
                guard head.split(separator: " ").dropFirst().first == "200" else {
                    self.lost(attempt)
                    return
                }
                attempt.accepted = true
                self.forward(to: attempt)
                let rest = Data(buffer[range.upperBound...])
                if !rest.isEmpty { self.commit(attempt, first: rest) } else { self.awaitAnswer(attempt) }
            } else if done || error != nil || buffer.count > 16_384 {
                self.lost(attempt)
            } else {
                self.readCoreReply(attempt, buffer: buffer)
            }
        }
    }

    /// The site's first bytes through this door decide it.
    private func awaitAnswer(_ attempt: Attempt) {
        attempt.connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) {
            [weak self, weak attempt] data, _, done, error in
            guard let self, let attempt, !self.stopped, self.attempts.contains(where: { $0 === attempt }) else {
                return
            }
            if let data, !data.isEmpty {
                self.commit(attempt, first: data)
            } else if done || error != nil {
                self.lost(attempt)
            } else {
                self.awaitAnswer(attempt)
            }
        }
    }

    /// A door closed or failed before the site answered through it.
    private func lost(_ attempt: Attempt) {
        guard let i = attempts.firstIndex(where: { $0 === attempt }) else { return }
        attempts.remove(at: i)
        attempt.connection.cancel()
        // What already went through this door may have reached the site: it is given to another door
        // only if that cannot have had an effect there.
        if attempt.sent > 0, !LocalGate.isReplaySafe(pending) { replayable = false }
        // The only door left closed before answering (a stream lost on the way, not a dead path - a
        // dead path is the stall probe's business): what may be repeated is tried through it once
        // more, after a moment.
        if attempts.isEmpty, candidates.isEmpty, replayable, !retried {
            retried = true
            candidates = [attempt.upstream]
            queue.asyncAfter(deadline: .now() + 0.3) { [weak self] in self?.tryNextDoor() }
            return
        }
        gate?.doorFailed(attempt.upstream.port)
        if !isWitness { LocalGate.log.debug("door \(attempt.upstream.port) lost before an answer") }
        if attempts.isEmpty { tryNextDoor() }
    }

    private func commit(_ attempt: Attempt, first: Data) {
        guard committed == nil else { return }
        committed = attempt
        for other in attempts where other !== attempt {
            other.connection.cancel()
            // It was asked first and stayed silent while this one answered.
            gate?.doorFailed(other.upstream.port)
        }
        attempts = [attempt]
        pending = Data()
        attempt.sent = 0
        committedPort = attempt.upstream.port
        heardAt = Date()
        askedAt = nil
        if !isWitness { gate?.siteAnswered(on: attempt.upstream.port) }
        gate?.scheduleSweep()
        deliver(first) { [weak self] ok in
            guard let self, !self.stopped else { return }
            if !ok {
                self.stop()
                return
            }
            self.resumeClientReadIfNeeded()
            self.relayAnswers(from: attempt.connection)
        }
    }

    // MARK: bytes

    /// Site bytes on their way to the browser (through the head rewriter on a plain connection).
    private func deliver(_ data: Data, then: @escaping (Bool) -> Void) {
        var out = data
        if response != nil {
            guard let rewritten = response?.feed(data) else {
                then(false)
                return
            }
            out = rewritten
        }
        guard !out.isEmpty else {
            then(true)
            return
        }
        client.send(content: out, completion: .contentProcessed { error in then(error == nil) })
    }

    private func shouldPauseClientRead() -> Bool {
        if pending.count >= Self.replayLimit { return true }
        if !replayable, attempts.contains(where: { $0.sending }) { return true }
        return false
    }

    private func resumeClientReadIfNeeded() {
        guard !stopped, readPaused else { return }
        if committed != nil || !shouldPauseClientRead() {
            readPaused = false
            readClient()
        }
    }

    /// What the browser sends: bounded handshake/replay buffer with backpressure until a door
    /// commits, and strict single-recipient forwarding once non-handshake application data arrives.
    private func readClient() {
        guard !stopped, !readPaused else { return }
        client.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, done, error in
            guard let self, !self.stopped else { return }
            if let data, !data.isEmpty {
                self.spoke = true
                self.activeAt = ProcessInfo.processInfo.systemUptime
                if let committed = self.committed {
                    if self.askedAt == nil { self.askedAt = Date() }
                    committed.connection.send(
                        content: data,
                        completion: .contentProcessed { [weak self] error in
                            guard let self, !self.stopped else { return }
                            if error != nil || done { self.stop() } else { self.readClient() }
                        })
                    return
                }
                self.pending.append(data)
                let overLimit = self.pending.count > Self.replayLimit
                let handshakeOnly = !overLimit && LocalGate.isHandshakeOnly(self.pending)
                if overLimit || !handshakeOnly {
                    // Non-handshake bytes must never go to two parallel doors; if they are also not
                    // replay-safe (or exceed the replay buffer), forbid all future replays too.
                    let canStillReplay = !overLimit && self.attempts.count <= 1 && LocalGate.isReplaySafe(self.pending)
                    self.enforceSingleRecipient(disableReplay: !canStillReplay)
                }
                for attempt in self.attempts where attempt.accepted { self.forward(to: attempt) }
                if done || error != nil {
                    self.stop()
                    return
                }
                if self.shouldPauseClientRead() {
                    self.readPaused = true
                    return
                }
                self.readClient()
                return
            }
            if done || error != nil { self.stop() } else { self.readClient() }
        }
    }

    /// Bring a door up to date with what the browser has sent so far, applying write backpressure.
    private func forward(to attempt: Attempt) {
        guard !attempt.sending, pending.count > attempt.sent else { return }
        if attempts.count > 1, !LocalGate.isHandshakeOnly(pending) {
            enforceSingleRecipient(disableReplay: true)
            guard attempts.contains(where: { $0 === attempt }) else { return }
        }
        let chunk = pending.subdata(in: attempt.sent..<pending.count)
        if !replayable, attempts.count == 1 {
            // Single-recipient non-replayable stream: release sent bytes immediately so pending stays bounded.
            pending.removeAll(keepingCapacity: false)
            attempt.sent = 0
        } else {
            attempt.sent = pending.count
        }
        attempt.sending = true
        sentAt = Date()
        if !singleRecipient, replayable, LocalGate.isHandshakeOnly(pending) {
            armPatience(attempt)
        }
        attempt.connection.send(
            content: chunk,
            completion: .contentProcessed { [weak self, weak attempt] error in
                guard let self, let attempt, !self.stopped else { return }
                attempt.sending = false
                if error != nil {
                    if self.committed !== attempt { self.lost(attempt) } else { self.stop() }
                    return
                }
                if self.committed == nil, self.attempts.contains(where: { $0 === attempt }),
                    self.pending.count > attempt.sent
                {
                    self.forward(to: attempt)
                } else {
                    self.resumeClientReadIfNeeded()
                }
            })
    }

    /// The site's bytes to the browser, noting that the door is alive.
    private func relayAnswers(from upstream: NWConnection) {
        upstream.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, done, error in
            guard let self, !self.stopped else { return }
            if let data, !data.isEmpty {
                self.heardAt = Date()
                self.activeAt = ProcessInfo.processInfo.systemUptime
                self.askedAt = nil
                if !self.isWitness, let port = self.committedPort { self.gate?.siteAnswered(on: port) }
                self.deliver(data) { [weak self] ok in
                    guard let self, !self.stopped else { return }
                    if !ok || error != nil || done {
                        self.stop()
                    } else {
                        self.relayAnswers(from: upstream)
                    }
                }
            } else if done || error != nil {
                self.stop()
            } else {
                self.relayAnswers(from: upstream)
            }
        }
    }

    private func reject(_ status: Int) {
        var headers = "Content-Length: 0\r\n"
        var body = ""
        if status == 407 { headers = "Proxy-Authenticate: Basic realm=\"IPSurf\"\r\n" + headers }
        if status == 503 {
            body = "<!doctype html><meta charset=utf-8><title>IPSurf</title>"
                + "<p style=\"font:15px -apple-system;margin:3em\">IPSurf: the connection to your server is not confirmed. "
                + "Nothing was sent. Reload the page when the status shows the server again."
            headers = "Content-Type: text/html; charset=utf-8\r\nContent-Length: \(body.utf8.count)\r\n"
        }
        let reply = "HTTP/1.1 \(status) Unavailable\r\n\(headers)Connection: close\r\n\r\n\(body)"
        client.send(content: Data(reply.utf8), completion: .contentProcessed { [weak self] _ in self?.stop() })
    }

    /// Called on the gate queue. A stream committed to a revoked door ends. Before the site answered, only
    /// the tries through revoked doors end: a try through a door that stays goes on, and with none left the
    /// connection moves to a staying door when that is safe, never replaying a request that may have reached
    /// its destination (regression test, IPSurf Android 0.3.7).
    func revokeDoors(_ ports: Set<Int>) {
        guard admittedThrough else { return }
        candidates.removeAll { ports.contains($0.port) }
        if let committed {
            if ports.contains(committed.upstream.port) { stop() }
            return
        }
        for attempt in attempts where ports.contains(attempt.upstream.port) {
            attempts.removeAll { $0 === attempt }
            attempt.connection.cancel()
            if attempt.sent > 0, !LocalGate.isReplaySafe(pending) { replayable = false }
        }
        guard attempts.isEmpty else { return }
        if candidates.isEmpty || !replayable { stop() } else { tryNextDoor() }
    }

    func stop() {
        guard !stopped else { return }
        stopped = true
        client.cancel()
        for attempt in attempts { attempt.connection.cancel() }
        attempts.removeAll()
        finish()
    }
}
