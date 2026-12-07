import Foundation

/// The route service of one running IPSurf: server profiles, the gate and tunnel, the exit check,
/// the server installer and the registration with the network filter. All state is on the main queue.
final class RouteService: NSObject, RouteServiceXPC {
    private let store: ProfileStore
    private let region: Region
    private let log: ConnectionLog
    private let tunnel: TunnelController
    private let installer: ServerInstaller
    private let filter = FilterLink()
    private let defaults: UserDefaults
    private var probe: ProbeListener?
    private var gatePort: Int?
    private var booting: [(Result<Int, Error>) -> Void] = []
    private var connections: [NSXPCConnection] = []
    private var activity: NSObjectProtocol?
    private let activeKey = "activeProfile"

    init(store: ProfileStore, region: Region, log: ConnectionLog, installScript: Data, defaults: UserDefaults = .standard) {
        self.store = store
        self.region = region
        self.log = log
        self.defaults = defaults
        tunnel = TunnelController(store: store, region: region, log: log)
        installer = ServerInstaller(script: installScript, store: store)
        super.init()
        tunnel.onChange = { [weak self] snapshot in self?.broadcast(.snapshot(snapshot)) }
        tunnel.onProfileChanged = { [weak self] in self?.changed() }
        region.onChange = { [weak self] in self?.changed() }
        filter.onLost = { [weak self] in
            self?.log.add("the network filter went away")
            self?.broadcast(.filterLost)
        }
    }

    func attach(_ connection: NSXPCConnection) {
        // Set before the connection is resumed; the main queue keeps the removal after the append.
        connection.invalidationHandler = { [weak self, weak connection] in
            DispatchQueue.main.async {
                guard let self, let connection else { return }
                self.connections.removeAll { $0 === connection }
                if self.connections.isEmpty { self.endSession() }
            }
        }
        DispatchQueue.main.async { self.connections.append(connection) }
    }

    /// The browser is gone: close the route and the filter registration.
    private func endSession() {
        tunnel.activate(nil)
        filter.close()
        probe = nil
        if let activity { ProcessInfo.processInfo.endActivity(activity) }
        activity = nil
    }

    private func broadcast(_ event: RouteEvent) {
        let data = Wire.encode(event)
        for connection in connections {
            (connection.remoteObjectProxy as? RouteEventsXPC)?.receive(data)
        }
    }

    func send(_ data: Data, reply: @escaping (Data) -> Void) {
        let respond: (RouteReply) -> Void = { reply(Wire.encode($0)) }
        guard let request = Wire.decode(RouteRequest.self, from: data) else {
            respond(.failed(Notice("request.invalid")))
            return
        }
        DispatchQueue.main.async { self.handle(request, respond) }
    }

    private func summary(_ profile: ServerProfile) -> ProfileSummary {
        ProfileSummary(
            id: profile.id, name: profile.ownName, exitIPv4: profile.exitIPv4,
            country: region.knownCountry(for: profile.exitIPv4), zone: region.knownZone(for: profile.exitIPv4),
            kinds: profile.kinds, managedHost: profile.management?.host,
            managedPort: profile.management?.port, managedUser: profile.management?.user,
            managedDevice: profile.management?.device)
    }

    private func profileList() -> ProfileList {
        let active = defaults.string(forKey: activeKey).flatMap(UUID.init)
        return ProfileList(
            profiles: store.profiles.map(summary),
            activeID: active.flatMap { store.profile($0)?.id } ?? store.profiles.first?.id, problem: store.problem)
    }

    private func changed() { broadcast(.profiles(profileList())) }

    /// A stored profile can change under the running tunnel: a new key for the same server, a
    /// reinstall that already revoked the old access, or a new exit address in the key. The core and
    /// its admission belong to the old ones, so the tunnel starts again, closed until the exit the
    /// profile now names is seen (website connections close, as with any change of route).
    private func upsertRestarting(_ profile: ServerProfile, updating target: UUID?, renaming: Bool = false) throws -> ServerProfile {
        let running = tunnel.profileID.flatMap(store.profile)
        let stored = try store.upsert(profile, updating: target, renaming: renaming)
        if stored.id == tunnel.profileID, stored.links != running?.links || stored.exitIPv4 != running?.exitIPv4 {
            tunnel.activate(stored.id)
        }
        return stored
    }

    /// Run a store change and answer; failures become a notice. The new list goes first: when the
    /// app reads the answer, it already knows the profile the answer names.
    private func change(_ respond: (RouteReply) -> Void, _ body: () throws -> RouteReply) {
        do {
            let answer = try body()
            changed()
            respond(answer)
        } catch {
            respond(.failed(Self.notice(error)))
        }
    }

    private static func notice(_ error: Error) -> Notice {
        if let notice = error as? Notice { return notice }
        if let problem = error as? AccessKey.Problem { return problem.notice }
        return Notice("error.other", detail: error.localizedDescription)
    }

    private func handle(_ request: RouteRequest, _ respond: @escaping (RouteReply) -> Void) {
        switch request {
        case .profiles:
            store.reload()
            respond(.profiles(profileList()))
            publishSnapshot()
        case .openSession(let id, let preferred):
            openSession(id, preferredPort: preferred, respond)
        case .confirmGuard(let reached):
            // The proof: no byte got through from the browser and the filter says it dropped the
            // attempt. The probe listener may still see the connection: macOS can open it before a
            // filter's verdict.
            let listening = probe != nil
            filter.consumeProbeDenial { denied in respond(.confirmed(listening && denied && !reached)) }
        case .retry:
            tunnel.retryConnection()
            respond(.done)
        case .acceptExit(let ip):
            change(respond) {
                try tunnel.acceptExit(ip)
                return .done
            }
        case .sleepChanged(let asleep):
            tunnel.sleepChanged(asleep: asleep)
            respond(.done)
        case .previewKey(let text):
            do {
                let profile = try AccessKey.decode(text)
                respond(
                    .keyPreview(
                        KeyPreview(
                            name: profile.ownName, exitIPv4: profile.exitIPv4, kinds: profile.kinds,
                            existing: store.existing(for: profile).map(summary))))
            } catch {
                respond(.failed(Self.notice(error)))
            }
        case .addKey(let text, let update):
            change(respond) {
                let profile = try AccessKey.decode(text)
                // «Update» writes only into the profile of this key's own server, whatever the window
                // showed a moment before: a key of another server is never poured into a profile.
                if let update, store.existing(for: profile, preferring: update)?.id != update {
                    throw Notice("import.otherServer")
                }
                let stored = try update.map { try upsertRestarting(profile, updating: $0) } ?? store.add(profile)
                return .profile(summary(stored))
            }
        case .rename(let id, let name):
            change(respond) {
                try store.rename(id, to: name)
                return .done
            }
        case .duplicate(let id, let name):
            change(respond) { .profile(summary(try store.duplicate(id, name: name))) }
        case .remove(let id):
            change(respond) {
                if tunnel.profileID == id { tunnel.activate(nil) }
                try store.remove(id)
                return .done
            }
        case .accessKey(let id):
            guard let profile = store.profile(id) else {
                respond(.failed(Notice("profiles.missing")))
                return
            }
            respond(.text(AccessKey.encode(name: profile.ownName, exit: profile.exitIPv4, links: profile.links)))
        case .install(let request):
            install(request, respond)
        case .devices(let id):
            manage(id, respond) { installer, profile in .devices(try await installer.devices(profile)) }
        case .addDevice(let id, let name):
            manage(id, respond) { installer, profile in
                let links = try await installer.addDevice(profile, name: name)
                return .text(AccessKey.encode(name: profile.ownName, exit: profile.exitIPv4, links: links))
            }
        case .revokeDevice(let id, let name):
            manage(id, respond) { installer, profile in
                try await installer.revoke(profile, device: name)
                return .done
            }
        case .connectionLog:
            respond(.text(log.shareableText))
        case .clearLog:
            log.clear()
            respond(.done)
        }
    }

    private func publishSnapshot() { broadcast(.snapshot(tunnel.snapshot)) }

    private func openSession(_ id: UUID, preferredPort: Int?, _ respond: @escaping (RouteReply) -> Void) {
        guard store.profile(id) != nil else {
            respond(.failed(store.problem ?? Notice("profiles.missing")))
            return
        }
        defaults.set(id.uuidString, forKey: activeKey)
        if activity == nil {
            activity = ProcessInfo.processInfo.beginActivity(
                options: [.userInitiatedAllowingIdleSystemSleep, .suddenTerminationDisabled, .automaticTerminationDisabled],
                reason: "browsing through the tunnel")
        }
        bootGate(preferredPort: preferredPort) { [weak self] result in
            guard let self else { return }
            guard case .success(let port) = result, let probe = self.probe ?? ProbeListener() else {
                respond(.failed(Notice("gate.failed")))
                return
            }
            self.probe = probe
            self.filter.register(gate: port, probe: probe.port) { [weak self] registered in
                guard let self else { return }
                guard registered else {
                    self.log.add("the network filter did not accept the session")
                    respond(.failed(Notice("filter.unreachable")))
                    return
                }
                if self.tunnel.profileID != id { self.tunnel.activate(id) }
                let credential = self.tunnel.gate.browserCredential(for: id)
                respond(
                    .session(SessionInfo(proxyPort: port, user: credential.user, password: credential.password, probePort: probe.port)))
                self.changed()
                self.publishSnapshot()
            }
        }
    }

    private func bootGate(preferredPort: Int?, _ done: @escaping (Result<Int, Error>) -> Void) {
        if let gatePort {
            done(.success(gatePort))
            return
        }
        booting.append(done)
        guard booting.count == 1 else { return }
        tunnel.boot(preferredPort: preferredPort) { [weak self] result in
            guard let self else { return }
            if case .success(let port) = result { self.gatePort = port }
            let waiting = self.booting
            self.booting = []
            waiting.forEach { $0(result) }
        }
    }

    private func install(_ request: InstallRequest, _ respond: @escaping (RouteReply) -> Void) {
        Task { [self] in
            do {
                let installation = try await installer.install(request) { [weak self] kind in
                    self?.broadcast(.installProgress(InstallProgress(kind: kind)))
                }
                await MainActor.run {
                    self.change(respond) {
                        // The name typed in the install window is the person's latest word, also when the
                        // server already had a profile here: it goes into the same write as the new access.
                        var named = installation.profile
                        let name = request.name.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !name.isEmpty { named.name = name }
                        let stored = try self.upsertRestarting(named, updating: request.replacing, renaming: !name.isEmpty)
                        return .installed(self.summary(stored), warnings: installation.warnings)
                    }
                }
            } catch {
                await MainActor.run { self.fail(error, respond) }
            }
        }
    }

    private func manage(
        _ id: UUID, _ respond: @escaping (RouteReply) -> Void,
        _ body: @escaping (ServerInstaller, ServerProfile) async throws -> RouteReply
    ) {
        guard let profile = store.profile(id) else {
            respond(.failed(Notice("profiles.missing")))
            return
        }
        Task {
            do {
                let answer = try await body(installer, profile)
                await MainActor.run { respond(answer) }
            } catch {
                await MainActor.run { self.fail(error, respond) }
            }
        }
    }

    private func fail(_ error: Error, _ respond: (RouteReply) -> Void) {
        if let problem = error as? InstallProblem {
            respond(.installFailed(problem.failure))
        } else {
            respond(.failed(Self.notice(error)))
        }
    }
}
