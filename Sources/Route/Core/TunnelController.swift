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
    /// Doors of the running server that lead to another server, as last told in the log.
    private var previousForeign: String?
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
    /// A new key for a stored profile is tried before it replaces the saved one (regression test,
    /// as IPSurf for Android 0.3.7 and iPhone): it becomes the profile's key once its exit is verified; after
    /// 40 s with a network and no proof the saved key goes on and the person is asked. It waits for its
    /// profile: another server running meanwhile does not drop it.
    private struct KeyTrial {
        let profileID: UUID
        let candidate: ServerProfile
        var since: TimeInterval?
    }
    private var trial: KeyTrial?
    static let keyTrialPatience: TimeInterval = 40
    /// The tried key did not verify: the key and the stored profile's id, for «replace anyway». Main queue.
    var onKeyTrialFailed: ((ServerProfile, UUID, Int) -> Void)?

    init(store: ProfileStore, region: Region, log: ConnectionLog) {
        self.store = store
        self.region = region
        self.log = log
    }

    var snapshot: RouteSnapshot {
        RouteSnapshot(
            profile: profileID, status: status, admittedExit: gatewayReady ? admittedExit : nil, offline: offline,
            proof: previousProof, checkedAt: checkedAt,
            keyOnTrial: trial != nil && trial?.profileID == profileID && !isOpen)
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
        if offline { trial?.since = nil }  // a new key gets its 40 s only with a network
        // Which kinds worked is a fact of one network: on a new one, a kind it never carried (HOP where
        // UDP is cut) must not cost a rebuild that drops what works there (regression test).
        recovery = TransportRecovery()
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
        previousForeign = nil
        lastTroubleCheck = -.infinity
        unprovenSince = nil
        recovery.interruptObservation()
    }

    /// Try `candidate` as the key of the stored profile `id`: the profile's next start runs the candidate.
    func tryKey(_ candidate: ServerProfile, for id: UUID) {
        trial = KeyTrial(profileID: id, candidate: candidate, since: nil)
    }

    /// The links a profile's core runs: a key on trial, else the stored one.
    private func links(of profile: ServerProfile) -> [String] {
        if let trial, trial.profileID == profile.id { return trial.candidate.links }
        return profile.links
    }

    private func rejectTrial(_ reason: String, after seconds: Int) {
        guard let tried = trial else { return }
        trial = nil
        record("new key: \(reason) — the saved access goes on")
        onKeyTrialFailed?(tried.candidate, tried.profileID, seconds)
        restartCore()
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
        if profile.isDirect {
            record("«Напрямую»: this Mac's own way")
            startDirect(gen: gen)
            return
        }
        record("server start (\(profile.kinds.joined(separator: " + ")))" + (trial?.profileID == id ? ", new key on trial" : ""))
        routeState = .starting
        startCore(profile, gen: gen, what: "start")
    }

    /// «Напрямую»: the core's one door goes this Mac's own way; there is no exit to prove, the clock is the Mac's.
    /// A core that does not start is asked again, as any other.
    private func startDirect(gen: Int) {
        routeState = .starting
        XrayEngine.start(links: [], direct: true) { [weak self] result in
            guard let self, gen == self.generation else { return }
            switch result {
            case .success(let running):
                self.activeCore = running
                self.gate.setUpstream(running)
                self.gate.setVerified(running.doors.map { (port: $0.port, seconds: 0) })
                self.setAdmission(Self.directExit)
                self.retryDelay = 1
                self.checkedAt = Date()
                self.routeState = .direct
            case .failure(let error):
                self.record("core did not start: \(error)")
                self.routeState = .failed((error as? Notice) ?? Notice("core.error", detail: error.localizedDescription))
                let delay = self.retryDelay
                self.retryDelay = min(self.retryDelay * 2, 15)
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                    guard let self, gen == self.generation, self.activeCore == nil else { return }
                    self.startDirect(gen: gen)
                }
            }
        }
    }

    /// The door a subscription may take without asking: a server's proven exit, never «Напрямую»'s own way (its
    /// owner would see this Mac's address; regression test).
    var serverDoor: (door: XrayEngine.Door, user: String, password: String)? { isDirect ? nil : provenDoor }

    /// The admission mark of «Напрямую» (no exit address).
    static let directExit = ""
    var isDirect: Bool { profile?.isDirect == true }

    /// A door of the running core a request can go through now (the proven exit, or «Напрямую»'s own way), with the
    /// core's credentials: a subscription is fetched there.
    var provenDoor: (door: XrayEngine.Door, user: String, password: String)? {
        guard admittedExit != nil, let core = activeCore, let port = gate.verifiedPorts().first,
            let door = core.doors.first(where: { $0.port == port })
        else { return nil }
        return (door, core.user, core.password)
    }

    private func startCore(_ profile: ServerProfile, gen: Int, what: String) {
        XrayEngine.start(links: links(of: profile)) { [weak self] result in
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
        guard profile != nil, !isDirect, let core = activeCore else { return }
        switch routeState {
        case .verified: routeState = .reconnecting(nil)
        case .mismatch, .idle: return
        default: break
        }
        verify(gen: generation, core: core)
    }

    /// Page failures coalesce into one proof round. Committed stalls use their own short check.
    func recheckSoon() {
        guard admittedExit != nil, !isDirect, let core = activeCore, troubleCheck == nil else { return }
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
        if profile.isDirect {
            startDirect(gen: gen)
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 10) { [weak self] in
            guard let self, gen == self.generation, self.activeCore == nil else { return }
            self.record("core did not restart within 10 s")
            self.routeState = .failed(Notice("core.stuck"))
        }
        startCore(profile, gen: gen, what: "restart")
    }

    private func verify(gen: Int, core: XrayEngine.Running, missingDoorDelay: TimeInterval = 30) {
        guard !needsRestart, !isDirect else { return }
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
        if let tried = trial, tried.profileID == profileID, tried.since == nil, !offline, sleptAt == nil {
            trial?.since = started
        }
        RouteProbes.verify(core, expected: profile?.exitIPv4 ?? admittedExit,
                           settleEarly: !lastProofWasPartial, carrying: Set(gate.verifiedPorts())) { [weak self] results in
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
            let reached = verdict == .unconfirmed
            let outcome = reached ? "insufficient agreement" : "no witness responded"
            let now = ProcessInfo.processInfo.systemUptime
            // No witness agreed, yet a site's bytes kept arriving through doors of this same core while they
            // were asked (a slow link full of a download): those doors work and stay; the round is repeated
            // once pages are quiet (regression test). Differing or foreign exits close everything.
            if admittedExit != nil, case .verified = routeState {
                let carrying = gate.carryingDoors(since: started)
                if !carrying.isEmpty {
                    gate.keepVerified(Set(carrying))
                    record("exit check: \(outcome) while websites kept answering through \(carrying.count) door(s) — they stay, checked again when pages are quiet")
                    whenQuiet(gen: gen, core: core, until: now + 60, delay: delay)
                    return
                }
            }
            recovery.repairCouldNotBeChecked()
            let elapsed = Int(now - started)
            let since = unprovenSince ?? started
            unprovenSince = since
            // A failed proof closes the route. Give a brief outage time to clear before replacing
            // the core, which may have a stuck QUIC session after a cut path.
            let recent = max(started - 2, now - 4)
            let websiteResponded = gate.heardWebsite(since: recent)
            revokeAdmission()
            if let tried = trial?.since, trial?.profileID == profile.id, now - tried >= Self.keyTrialPatience,
                sleptAt == nil, !offline
            {
                rejectTrial("no verified exit in \(Int(now - tried)) s", after: Int(now - tried))
                return
            }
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
            if let tried = trial?.since, trial?.profileID == profile.id {
                return rejectTrial("its kinds leave from different addresses",
                                   after: Int(ProcessInfo.processInfo.systemUptime - tried))
            }
            routeState = .failed(Notice("exit.kindsDiffer", [list]))
            scheduleRetry(gen: gen, core: core)
        case .mismatch(let kind, let expected, let seen):
            recovery.repairCouldNotBeChecked()
            revokeAdmission()
            record("exit check: \(kind) leaves from \(seen), the profile's address is \(expected) — websites closed")
            if trial?.profileID == profile.id {
                return rejectTrial("it leaves from \(seen), not \(expected)",
                                   after: Int(ProcessInfo.processInfo.systemUptime - (trial?.since ?? started)))
            }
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
        if let tried = trial, tried.profileID == profile.id {
            // The new key reached its exit: now it replaces the saved access.
            var promoted = tried.candidate
            if promoted.exitIPv4 == nil { promoted.exitIPv4 = profile.exitIPv4 ?? exit }
            do {
                try store.upsert(promoted, updating: profile.id)
                trial = nil
                record("new key: exit verified — it replaces the saved access")
                onProfileChanged?()
            } catch {
                record("the new key was not saved: \(error)")
            }
        } else if profile.exitIPv4 == nil, let server = profile.serverID {
            do {
                try store.setExit(exit, server: server)
                onProfileChanged?()
            } catch {
                revokeAdmission()
                record("the exit address was not saved: \(error)")
                routeState = .failed((error as? Notice) ?? Notice("keychain.write", detail: error.localizedDescription))
                scheduleRetry(gen: gen, core: core)
                return
            }
        }

        let foreign = results.filter { door in !door.witnesses.isEmpty && !door.witnesses.contains(exit) }
        let foreignNote = foreign.map { "\($0.kind) → \($0.host ?? "?") (\($0.witnesses.first ?? "?"))" }
            .joined(separator: ", ")
        if !foreign.isEmpty, foreignNote != previousForeign {
            record("exit check: \(foreignNote) — another server, not \(exit): that door carries no page")
        }
        previousForeign = foreign.isEmpty ? nil : foreignNote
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
        var repairCheck: TimeInterval?
        var repairWhenQuiet = false
        switch step {
        case .regular:
            break
        case .recheck(let after):
            repairCheck = after
        case .restart(let kinds) where gate.pagesBusy():
            // A fresh core ends every connection: it waits while pages exchange bytes through the door
            // that works (regression test).
            record("exit check: \(kinds.joined(separator: " + ")) still missing — fresh core once pages are quiet")
            repairWhenQuiet = true
        case .restart(let kinds):
            recovery.repair()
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
            if repairWhenQuiet {
                self.whenQuiet(gen: gen, core: core, until: ProcessInfo.processInfo.systemUptime + delay,
                               delay: min(delay * 2, 300))
                return
            }
            self.scheduleRecheck(gen: gen, core: core, missing: self.lastProofWasPartial, delay: delay,
                                 repairCheck: repairCheck)
        }
        if !region.isKnown(exit), let session = witnessSession {
            region.lookup(exit, through: session) { [weak self] zone in
                guard let self else { return }
                // Pages never get a clock that is not the server's: without a zone for this exit they wait, with the
                // reason, and the services are asked again (regression test; the owner, 18.12: «если так
                // нельзя сделать, то он должен блокировать выход»). Before, pages opened on UTC after 15 s.
                if zone == nil, self.region.knownZone(for: exit) == nil {
                    guard !self.needsRestart, gen == self.generation, round == self.verifyRound,
                        self.activeCore?.id == core.id
                    else { return }
                    let said = self.region.unsettled(exit) ?? "0/\(Region.services.count)"
                    self.record("time zone of the exit: not known (\(said)) — websites wait")
                    self.revokeAdmission()
                    self.routeState = .reconnecting(.zoneUnknown(said))
                    self.retryDelay = max(self.retryDelay, 10)
                    self.scheduleRetry(gen: gen, core: core)
                    return
                }
                self.record("time zone of the exit: " + (zone ?? self.region.knownZone(for: exit) ?? "?"))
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

    /// A check (and a rebuild it finds due) waits while pages exchange bytes, up to `until` (system uptime).
    private func whenQuiet(gen: Int, core: XrayEngine.Running, until: TimeInterval, delay: TimeInterval) {
        periodicCheck?.cancel()
        let round = verifyRound
        let task = DispatchWorkItem { [weak self] in
            guard let self, gen == self.generation, self.activeCore?.id == core.id, round == self.verifyRound
            else { return }
            self.periodicCheck = nil
            if self.gate.pagesBusy(), ProcessInfo.processInfo.systemUptime < until {
                self.whenQuiet(gen: gen, core: core, until: until, delay: delay)
                return
            }
            self.verify(gen: gen, core: core, missingDoorDelay: delay)
        }
        periodicCheck = task
        DispatchQueue.main.asyncAfter(deadline: .now() + 5, execute: task)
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
        guard let profile = profile, let server = profile.serverID else { return }
        try store.setExit(ip, server: server)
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
    private var due: Set<String> = []

    mutating func interruptObservation() { missingSince.removeAll() }

    /// The fresh core for the kinds `observe` found due starts now (it may wait for quiet pages).
    mutating func repair() {
        repairing = due
        due.removeAll()
        interruptObservation()
    }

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
        due.removeAll()
        guard let first = missingSince.values.min() else { return .regular }
        let remaining = Self.patience - (now - first)
        if remaining > 0 { return .recheck(after: remaining) }
        due = missing
        return .restart(kinds: missing.sorted())
    }
}
