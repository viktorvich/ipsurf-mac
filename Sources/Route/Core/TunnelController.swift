import Foundation
import Network

/// The whole route of one browser: Chromium -> LocalGate (loopback) -> the tunnel core -> the
/// profile's server -> the internet from ONE address.
///
/// Websites open only after independent exit witnesses, sent concurrently through each masked
/// kind's own door of the exact running core instance, agree on the profile's exit address; a page
/// then passes only through a kind whose exit was seen (LocalGate). Every new core (a switch, a
/// network change, a wake) starts closed. Verification rounds are strictly bound to
/// `(generation, verifyRound, activeCore.id)`, so stale callbacks can never open the gate.
/// Used on the main queue.
final class TunnelController {
    let gate = LocalGate()
    private let store: ProfileStore
    private let region: Region
    private let log: ConnectionLog

    private var routeState: RouteStatus = .idle { didSet { if routeState != oldValue { notify() } } }
    private var gatewayWasReady = false
    private var gatewayReady = false

    var status: RouteStatus {
        if gatewayWasReady, !gatewayReady, profileID != nil { return .reconnecting(.localGateway) }
        return routeState
    }

    private var admittedExit: String?
    /// Both the listener and the current core's admission are required for a new page.
    var isOpen: Bool { gatewayReady && admittedExit != nil }
    private(set) var profileID: UUID?
    private var witnessSession: URLSession?
    /// Main-queue snapshot of the core running for the current generation.
    private var activeCore: XrayEngine.Running?
    private var generation = 0
    private var verifyRound = 0
    private var checking = false
    private var verifyAgain = false
    private var restartTask: DispatchWorkItem?
    private var needsRestart = false
    private var retryDelay: TimeInterval = 1
    private var retry: DispatchWorkItem?
    private var sleptAt: Date?
    /// Wi-Fi, a cable or a VPN switched on or off: the route to the server changed, so the exit is
    /// verified again at once instead of showing an old «verified».
    private let pathMonitor = NWPathMonitor()
    private var lastPath: String?
    var onChange: ((RouteSnapshot) -> Void)?
    var onProfileChanged: (() -> Void)?
    private(set) var offline = false { didSet { if offline != oldValue { notify() } } }
    private var periodicCheck: DispatchWorkItem?
    private var previousProof = ""
    private var checkedAt: Date?
    private var troubleCheck: DispatchWorkItem?
    private var lastTroubleCheck: TimeInterval = -.infinity
    /// When the exit of the running core stopped being proven (witnesses silent or disagreeing).
    private var unprovenSince: TimeInterval?
    /// How long to wait before replacing an unproven core; doubles
    /// while fresh cores stay unproven too (a server that is down), back to the first value once the
    /// exit is seen again.
    private var unprovenPatience = TunnelController.firstPatience
    static let firstPatience: TimeInterval = 20
    private var recovery = TransportRecovery()
    private var lastProofWasPartial = false

    init(store: ProfileStore, region: Region, log: ConnectionLog) {
        self.store = store
        self.region = region
        self.log = log
    }

    var snapshot: RouteSnapshot {
        RouteSnapshot(
            profile: profileID, status: status, admittedExit: gatewayReady ? admittedExit : nil, offline: offline,
            proof: previousProof, checkedAt: checkedAt)
    }

    private var profile: ServerProfile? { profileID.flatMap(store.profile) }

    private func setAdmission(_ exit: String?) {
        admittedExit = exit
        gate.setProfile(profileID, open: exit != nil)
    }

    private func revokeAdmission() {
        setAdmission(nil)
        gate.setVerified([])
    }

    private func notify() { onChange?(snapshot) }
    private func record(_ text: String) { log.add(text) }

    /// Start the gate (on `preferredPort` when it is free) and watch the network.
    func boot(preferredPort: Int?, _ ready: @escaping (Result<Int, Error>) -> Void) {
        gate.upstreamFailure = { [weak self] _ in self?.recheckSoon() }
        gate.availabilityChanged = { [weak self] available in
            guard let self else { return }
            self.gatewayReady = available
            if available { self.gatewayWasReady = true }
            self.record(available ? "local gateway listening" : "local gateway restarting")
            self.notify()
        }
        gate.checkStall = { [weak self] check, done in
            guard let self, self.admittedExit != nil, let core = self.activeCore else {
                done([])
                return
            }
            let gen = self.generation
            RouteProbes.checkStall(check, in: core) { [weak self] responsive in
                guard let self, self.generation == gen, self.activeCore?.id == core.id else {
                    done([])
                    return
                }
                done(responsive)
            }
        }
        gate.start(preferredPort: preferredPort) { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(let endpoint):
                let configuration = URLSessionConfiguration.ephemeral
                configuration.proxyConfigurations = [endpoint.witness]
                configuration.timeoutIntervalForRequest = 12
                configuration.timeoutIntervalForResource = 15
                configuration.urlCache = nil
                configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
                self.witnessSession = URLSession(configuration: configuration)
                ready(.success(endpoint.port))
            case .failure(let error):
                self.routeState = .failed(Notice("gate.failed", detail: error.localizedDescription))
                ready(.failure(error))
            }
        }
        pathMonitor.pathUpdateHandler = { [weak self] path in
            let signature =
                path.availableInterfaces.map { "\($0.type)\($0.name)" }.joined(separator: ",") + "|\(path.status)"
            DispatchQueue.main.async { self?.pathChanged(path, signature: signature) }
        }
        pathMonitor.start(queue: DispatchQueue(label: "app.ipsurf.mac.path"))
    }

    private func pathChanged(_ path: NWPath, signature: String) {
        offline =
            path.status != .satisfied
            || !path.availableInterfaces.contains { [.wifi, .cellular, .wiredEthernet].contains($0.type) }
        defer { lastPath = signature }
        guard lastPath != signature else { return }
        record("network: " + ConnectionLog.describe(path))
        if lastPath != nil { scheduleCoreRestart() }
    }

    func sleepChanged(asleep: Bool) {
        if asleep {
            sleptAt = Date()
            record("the Mac goes to sleep")
            return
        }
        gate.verifyListener()
        guard let since = sleptAt else { return }
        sleptAt = nil
        let seconds = Int(Date().timeIntervalSince(since))
        record("awake after \(seconds) s")
        if seconds > 25 { needsRestart = true }
        if needsRestart { scheduleCoreRestart() } else { check() }
    }

    /// Wake and network changes share a single restart after the path settles.
    private func scheduleCoreRestart() {
        guard profileID != nil else { return }
        needsRestart = true
        if admittedExit != nil {
            revokeAdmission()
            if routeState == .reconnecting(nil) { notify() } else { routeState = .reconnecting(nil) }
        }
        restartTask?.cancel()
        restartTask = nil
        guard sleptAt == nil, !offline else { return }
        let task = DispatchWorkItem { [weak self] in
            guard let self, self.sleptAt == nil, !self.offline else { return }
            self.record("network or wake settled: fresh core")
            self.restartCore()
        }
        restartTask = task
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: task)
    }

    private func cancelScheduledChecks() {
        retry?.cancel()
        retry = nil
        periodicCheck?.cancel()
        periodicCheck = nil
        troubleCheck?.cancel()
        troubleCheck = nil
        restartTask?.cancel()
        restartTask = nil
        needsRestart = false
        retryDelay = 1
        previousProof = ""
        lastTroubleCheck = -.infinity
        unprovenSince = nil
        recovery.interruptObservation()
    }

    /// Start (or switch to) a profile. Existing website connections are closed: a connection must
    /// never continue on another server's exit.
    func activate(_ id: UUID?) {
        cancelScheduledChecks()
        unprovenPatience = Self.firstPatience
        recovery = TransportRecovery()
        lastProofWasPartial = false
        generation += 1
        verifyRound += 1
        let gen = generation
        activeCore = nil
        verifyAgain = false
        checkedAt = nil
        profileID = id
        setAdmission(nil)
        gate.setUpstream(nil)
        guard let profile = profile else {
            XrayEngine.stop()
            routeState = .idle
            record("no server")
            return
        }
        record("server start (\(profile.kinds.joined(separator: " + ")))")
        routeState = .starting
        startCore(profile, gen: gen, what: "start")
    }

    private func startCore(_ profile: ServerProfile, gen: Int, what: String) {
        XrayEngine.start(links: profile.links) { [weak self] result in
            guard let self, gen == self.generation else { return }
            switch result {
            case .success(let running):
                self.activeCore = running
                self.gate.setUpstream(running)
                self.verify(gen: gen, core: running)
            case .failure(let error):
                self.record("core did not \(what): \(error)")
                self.routeState = .failed((error as? Notice) ?? Notice("core.error", detail: error.localizedDescription))
            }
        }
    }

    /// Verify the exit again, showing «reconnecting» meanwhile (a short sleep, a manual retry).
    func check() {
        guard profile != nil, let core = activeCore else { return }
        switch routeState {
        case .verified: routeState = .reconnecting(nil)
        case .mismatch, .idle: return
        default: break
        }
        verify(gen: generation, core: core)
    }

    /// Page failures coalesce into one proof round. Committed stalls use their own short check.
    func recheckSoon() {
        guard admittedExit != nil, let core = activeCore, troubleCheck == nil else { return }
        let gen = generation
        let delay = max(0, lastTroubleCheck + 15 - ProcessInfo.processInfo.systemUptime)
        let task = DispatchWorkItem { [weak self] in
            guard let self, gen == self.generation, self.activeCore?.id == core.id else { return }
            self.troubleCheck = nil
            guard self.admittedExit != nil else { return }
            self.lastTroubleCheck = ProcessInfo.processInfo.systemUptime
            self.verify(gen: gen, core: core)
        }
        troubleCheck = task
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: task)
    }

    /// «Check the route again»: a verified route is checked again; a route that waits gets a fresh
    /// core, because the old one may be the reason it waits.
    func retryConnection() {
        if gatewayWasReady, !gatewayReady {
            gate.verifyListener()
            return
        }
        switch routeState {
        case .verified: check()
        case .starting, .reconnecting: activeCore != nil ? restartCore() : activate(profileID)
        default: activate(profileID)
        }
    }

    /// A fresh core for the same server after a network change or a wake. Pages and forms stay as
    /// they are; new requests wait (LocalGate holds them) until the new core's kinds are verified.
    /// If the new core does not start within 10 s the person sees it.
    private func restartCore() {
        guard let profile = profile else { return }
        cancelScheduledChecks()
        generation += 1
        verifyRound += 1
        let gen = generation
        activeCore = nil
        verifyAgain = false
        setAdmission(nil)
        routeState = .starting
        gate.setUpstream(nil)
        DispatchQueue.main.asyncAfter(deadline: .now() + 10) { [weak self] in
            guard let self, gen == self.generation, self.activeCore == nil else { return }
            self.record("core did not restart within 10 s")
            self.routeState = .failed(Notice("core.stuck"))
        }
        startCore(profile, gen: gen, what: "restart")
    }

    private func verify(gen: Int, core: XrayEngine.Running, missingDoorDelay: TimeInterval = 30) {
        guard !needsRestart else { return }
        // One round at a time. A queued request runs against the core current when this round ends.
        guard !checking else {
            verifyAgain = true
            return
        }
        retry?.cancel()
        retry = nil
        periodicCheck?.cancel()
        periodicCheck = nil
        checking = true
        verifyRound += 1
        let round = verifyRound
        let started = ProcessInfo.processInfo.systemUptime
        RouteProbes.verify(core, expected: profile?.exitIPv4 ?? admittedExit,
                           settleEarly: !lastProofWasPartial) { [weak self] results in
            guard let self else { return }
            self.checking = false
            let again = self.verifyAgain
            self.verifyAgain = false
            if !self.needsRestart, gen == self.generation, round == self.verifyRound, self.activeCore?.id == core.id,
                let profile = self.profile
            {
                self.applyProof(results, profile: profile, gen: gen, core: core, since: started, delay: missingDoorDelay)
            }
            if again, let current = self.activeCore {
                if case .mismatch = self.routeState { return }
                self.verify(gen: self.generation, core: current)
            }
        }
    }

    private func applyProof(
        _ results: [KindWitness], profile: ServerProfile, gen: Int, core: XrayEngine.Running,
        since started: TimeInterval, delay: TimeInterval
    ) {
        let verdict = ExitVerdict.decide(results, expected: profile.exitIPv4 ?? admittedExit)
        switch verdict {
        case .silent, .unconfirmed:
            recovery.repairCouldNotBeChecked()
            let reached = verdict == .unconfirmed
            let outcome = reached ? "insufficient agreement" : "no witness responded"
            let now = ProcessInfo.processInfo.systemUptime
            let elapsed = Int(now - started)
            let since = unprovenSince ?? started
            unprovenSince = since
            // A failed proof closes the route. Give a brief outage time to clear before replacing
            // the core, which may have a stuck QUIC session after a cut path.
            let recent = max(started - 2, now - 4)
            let websiteResponded = gate.heardWebsite(since: recent)
            revokeAdmission()
            if now - since >= unprovenPatience, sleptAt == nil, !offline {
                record("exit check: \(outcome), unproven for \(Int(now - since)) s — websites wait, fresh core")
                unprovenPatience = min(unprovenPatience * 2, 120)
                restartCore()
                return
            }
            record("exit check: \(outcome) (\(elapsed) s), route waiting")
            routeState = .reconnecting(
                reached ? .noAgreement : .noReply(kinds: results.map(\.kind), websiteResponded: websiteResponded))
            scheduleRetry(gen: gen, core: core)
        case .kindsDiffer(let list):
            recovery.repairCouldNotBeChecked()
            revokeAdmission()
            record("exit check: split egress (\(list)) — websites closed")
            routeState = .failed(Notice("exit.kindsDiffer", [list]))
            scheduleRetry(gen: gen, core: core)
        case .mismatch(let kind, let expected, let seen):
            recovery.repairCouldNotBeChecked()
            revokeAdmission()
            record("exit check: \(kind) leaves from \(seen), the profile's address is \(expected) — websites closed")
            routeState = .mismatch(expected: expected, seen: seen)
        case .open(let exit, let doors):
            confirmExit(exit, doors: doors, results: results, profile: profile, gen: gen, core: core,
                        since: started, delay: delay)
        }
    }

    private func confirmExit(
        _ exit: String, doors: [KindWitness], results: [KindWitness], profile: ServerProfile,
        gen: Int, core: XrayEngine.Running, since started: TimeInterval, delay: TimeInterval
    ) {
        unprovenSince = nil
        unprovenPatience = Self.firstPatience
        if profile.exitIPv4 == nil {
            var pinned = profile
            pinned.exitIPv4 = exit
            do {
                try store.upsert(pinned, updating: profile.id)
                onProfileChanged?()
            } catch {
                revokeAdmission()
                record("the exit address was not saved: \(error)")
                routeState = .failed((error as? Notice) ?? Notice("keychain.write", detail: error.localizedDescription))
                scheduleRetry(gen: gen, core: core)
                return
            }
        }

        // Admission is what this round proved. Remove silent doors from both new and open connections.
        let observedAt = Dictionary(uniqueKeysWithValues: doors.map { ($0.port, started + $0.seconds) })
        gate.setVerified(doors.map { (port: $0.port, seconds: $0.seconds) }, observedAt: observedAt)
        let proof = Self.summary(results)
        if case .verified = routeState {
            if proof != previousProof { record("kinds re-checked: " + proof) }
        } else {
            record("exit check: \(exit) — " + proof + (admittedExit != nil ? "" : " — websites open"))
        }
        previousProof = proof
        checkedAt = Date()
        retryDelay = 1

        lastProofWasPartial = doors.count != core.doors.count
        let step = recovery.observe(proven: Set(doors.map(\.kind)), now: ProcessInfo.processInfo.systemUptime)
        let repairCheck: TimeInterval?
        switch step {
        case .regular:
            repairCheck = nil
        case .recheck(let after):
            repairCheck = after
        case .restart(let kinds):
            record("exit check: \(kinds.joined(separator: " + ")) still missing — fresh core")
            restartCore()
            return
        }

        let round = verifyRound
        let open = { [weak self] in
            guard let self, !self.needsRestart, gen == self.generation, round == self.verifyRound,
                self.activeCore?.id == core.id
            else { return }
            self.setAdmission(exit)
            self.routeState = .verified(ip: exit)
            self.notify()
            self.scheduleRecheck(gen: gen, core: core, missing: self.lastProofWasPartial, delay: delay,
                                 repairCheck: repairCheck)
        }
        if !region.isKnown(exit), let session = witnessSession {
            region.lookup(exit, through: session) { [weak self] zone in
                self?.record("time zone of the exit: " + (zone ?? "not known yet"))
                open()
            }
        } else {
            open()
        }
    }

    private func scheduleRetry(gen: Int, core: XrayEngine.Running) {
        retry?.cancel()
        let delay = retryDelay
        retryDelay = min(retryDelay * 2, 15)
        let round = verifyRound
        let task = DispatchWorkItem { [weak self] in
            guard let self, gen == self.generation, self.activeCore?.id == core.id, round == self.verifyRound
            else { return }
            self.verify(gen: gen, core: core)
        }
        retry = task
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: task)
    }

    private func scheduleRecheck(
        gen: Int, core: XrayEngine.Running, missing: Bool, delay: TimeInterval, repairCheck: TimeInterval?
    ) {
        let round = verifyRound
        let task = DispatchWorkItem { [weak self] in
            guard let self, gen == self.generation, self.activeCore?.id == core.id, round == self.verifyRound
            else { return }
            self.verify(gen: gen, core: core, missingDoorDelay: missing ? min(delay * 2, 300) : 30)
        }
        periodicCheck = task
        let interval = missing ? min(delay, repairCheck ?? delay) : 600
        DispatchQueue.main.asyncAfter(deadline: .now() + interval, execute: task)
    }

    private static func summary(_ results: [KindWitness]) -> String {
        results.map { r in
            if r.ip != nil { return "\(r.kind) " + String(format: "%.1f s", r.seconds) }
            if Set(r.witnesses).count > 1 { return "\(r.kind) split(\(Set(r.witnesses).sorted().joined(separator: "/")))" }
            return "\(r.kind) no answer"
        }.joined(separator: ", ")
    }

    /// Accept a new exit address the person confirmed (e.g. the server moved).
    func acceptExit(_ ip: String) throws {
        guard var profile = profile else { return }
        profile.exitIPv4 = ip
        try store.upsert(profile, updating: profile.id)
        activate(profile.id)
    }
}

/// Give a previously working transport a fresh core while another one still works. A repair
/// counts once the fresh core can prove a route. A transport that later returns can be repaired
/// again in its next outage.
struct TransportRecovery {
    enum Step: Equatable {
        case regular
        case recheck(after: TimeInterval)
        case restart(kinds: [String])
    }

    private static let patience: TimeInterval = 20
    private var known: Set<String> = []
    private var attempted: Set<String> = []
    private var repairing: Set<String> = []
    private var missingSince: [String: TimeInterval] = [:]

    mutating func interruptObservation() { missingSince.removeAll() }

    mutating func repairCouldNotBeChecked() {
        interruptObservation()
        repairing.removeAll()
    }

    mutating func observe(proven: Set<String>, now: TimeInterval) -> Step {
        known.formUnion(proven)
        attempted.formUnion(repairing)
        attempted.subtract(proven)
        repairing.removeAll()
        let missing = known.subtracting(proven).subtracting(attempted)
        missingSince = missingSince.filter { missing.contains($0.key) }
        for kind in missing where missingSince[kind] == nil { missingSince[kind] = now }
        guard let first = missingSince.values.min() else { return .regular }
        let remaining = Self.patience - (now - first)
        if remaining > 0 { return .recheck(after: remaining) }
        repairing = missing
        interruptObservation()
        return .restart(kinds: missing.sorted())
    }
}
