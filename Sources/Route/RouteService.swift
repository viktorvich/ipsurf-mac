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
    /// Keys that did not verify on trial, kept in memory only for «replace anyway».
    private var rejectedKeys: [UUID: ServerProfile] = [:]
    /// IPSurf's own update (Updates): the feed is read after a server's exit is proven, at most every few hours.
    private var update = UpdateStatus()
    private var downloading = false
    private let updateCheckedKey = "updateChecked"

    init(store: ProfileStore, region: Region, log: ConnectionLog, installScript: Data, defaults: UserDefaults = .standard) {
        self.store = store
        self.region = region
        self.log = log
        self.defaults = defaults
        tunnel = TunnelController(store: store, region: region, log: log)
        installer = ServerInstaller(script: installScript, store: store)
        super.init()
        tunnel.onChange = { [weak self] snapshot in
            self?.broadcast(.snapshot(snapshot))
            switch snapshot.status {
            case .verified:
                self?.refreshDue()
                self?.updateDue()
            case .direct: self?.refreshDue()
            default: break
            }
        }
        tunnel.onProfileChanged = { [weak self] in self?.changed() }
        tunnel.onKeyTrialFailed = { [weak self] candidate, id, seconds in
            guard let self else { return }
            self.rejectedKeys[id] = candidate
            self.broadcast(.keyTrialFailed(KeyTrialFailure(profile: id, seconds: seconds)))
        }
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
        let located = profile.isDirect ? nil : region.located(profile.exitIPv4)
        let server = profile.serverID.flatMap(store.server)
        return ProfileSummary(
            id: profile.id, name: profile.ownName, exitIPv4: profile.exitIPv4, country: located?.country,
            zone: located?.zone, kinds: profile.kinds, direct: profile.isDirect, serverID: profile.serverID,
            serverName: profile.serverName, doors: server?.doorNames ?? [], votes: located?.votes,
            total: located?.total, google: located?.google, managedHost: profile.management?.host,
            managedPort: profile.management?.port, managedUser: profile.management?.user,
            managedDevice: profile.management?.device)
    }

    private func summary(_ server: Server) -> ServerSummary {
        ServerSummary(
            id: server.id, name: server.name, host: server.host, exitIPv4: server.exitIPv4,
            country: region.knownCountry(for: server.exitIPv4), doors: server.doorNames, source: server.source,
            gone: server.gone == true, managedHost: server.management?.host, managedPort: server.management?.port,
            managedUser: server.management?.user, managedDevice: server.management?.device,
            users: store.users(of: server.id).map(\.id))
    }

    private func summary(_ source: Source) -> SourceSummary {
        SourceSummary(
            id: source.id, name: source.name, host: URL(string: source.url)?.host ?? "", hours: source.hours,
            updated: source.updated, error: source.error)
    }

    private func profileList() -> ProfileList {
        let active = defaults.string(forKey: activeKey).flatMap(UUID.init)
        return ProfileList(
            profiles: store.profiles.map(summary),
            activeID: active.flatMap { store.profile($0)?.id } ?? store.profiles.first { !$0.isDirect }?.id
                ?? store.direct?.id,
            problem: store.problem, servers: store.servers.map(summary), sources: store.sources.map(summary))
    }

    /// A key as the person pasted it: an IPSurf key or share links, else one server Kit read from the text.
    private func decodeKey(_ text: String) throws -> ServerProfile {
        do { return try AccessKey.decode(text) } catch {
            guard let found = try? Kit.servers(text), found.servers.count == 1 else { throw error }
            let one = found.servers[0]
            return ServerProfile(name: one.name, links: one.links, exitIPv4: nil, origin: .imported)
        }
    }

    private func keyPreview(_ profile: ServerProfile) -> KeyPreview {
        KeyPreview(
            name: profile.ownName, exitIPv4: profile.exitIPv4, kinds: profile.kinds,
            doors: ServerProfile.doorNames(profile.links), existing: store.existing(for: profile).map(summary))
    }

    // MARK: subscriptions

    private var refreshing: Set<UUID> = []

    /// Fetch one subscription and store its servers (`id` nil: a new one). Through the proven door of the running
    /// profile; this Mac's own way only for a new one the person agreed to.
    private func fetchSource(_ id: UUID?, url: URL, deviceWay: Bool, _ done: @escaping (Result<Source, Notice>) -> Void) {
        let door = tunnel.serverDoor
        guard door != nil || deviceWay else {
            done(.failure(Notice("sub.noExit")))
            return
        }
        if let id { refreshing.insert(id) }
        Task {
            let result: Result<Subscriptions.Fetched, Error>
            do { result = .success(try await Subscriptions.fetch(url, through: door)) } catch { result = .failure(error) }
            await MainActor.run {
                if let id { self.refreshing.remove(id) }
                do {
                    let fetched = try result.get()
                    let found = try Kit.servers(fetched.text)
                    let source = try self.store.setSource(
                        id, name: fetched.title, url: url.absoluteString, hours: fetched.hours, servers: found.servers)
                    self.log.add("subscription: \(found.servers.count) servers (\(found.format)), \(found.skipped) skipped")
                    self.changed()
                    done(.success(source))
                } catch {
                    let why = Self.notice(error)
                    if let id {
                        self.store.sourceFailed(id, error: why.detail.isEmpty ? why.key : why.detail)
                        self.changed()
                    }
                    done(.failure(why))
                }
            }
        }
    }

    /// Subscriptions whose owner's interval passed are fetched again once a server's exit is proven — never quietly
    /// on «Напрямую». A failure is kept on the subscription and tried again after an hour.
    private func refreshDue() {
        guard tunnel.serverDoor != nil else { return }
        let now = Date()
        for s in store.sources where !refreshing.contains(s.id) {
            let last = max(s.updated ?? .distantPast, s.tried ?? .distantPast)
            let failed = s.error != nil && (s.tried ?? .distantPast) > (s.updated ?? .distantPast)
            let wait = failed ? 3600 : TimeInterval(s.hours) * 3600
            guard now.timeIntervalSince(last) >= wait, let url = URL(string: s.url) else { continue }
            fetchSource(s.id, url: url, deviceWay: false) { _ in }
        }
    }

    private func changed() { broadcast(.profiles(profileList())) }

    // MARK: IPSurf's own update

    /// Once a server's exit is proven and the last look is older than `Updates.every`: the feed, through that server.
    private func updateDue() {
        guard tunnel.serverDoor != nil, !update.checking, !downloading else { return }
        let last = defaults.object(forKey: updateCheckedKey) as? Date ?? .distantPast
        guard Date().timeIntervalSince(last) >= Updates.every else { return }
        checkUpdate(deviceWay: false) { _ in }
    }

    private func publishUpdate() { broadcast(.update(update)) }

    private func checkUpdate(deviceWay: Bool, _ respond: @escaping (RouteReply) -> Void) {
        let door = tunnel.serverDoor
        guard door != nil || deviceWay else {
            respond(.failed(Notice("update.noExit")))
            return
        }
        guard !update.checking else {
            respond(.update(update))
            return
        }
        update.checking = true
        publishUpdate()
        Task {
            let result: Result<UpdateOffer?, Error>
            do { result = .success(try await Updates.check(through: door)) } catch { result = .failure(error) }
            await MainActor.run {
                self.update.checking = false
                self.update.checked = Date()
                self.defaults.set(self.update.checked, forKey: self.updateCheckedKey)
                switch result {
                case .success(let offer):
                    if offer != self.update.offer {
                        self.update.package = nil
                        self.update.fraction = nil
                    }
                    self.update.offer = offer
                    self.update.problem = nil
                    self.log.add(offer.map { "update: IPSurf for Mac \($0.version) is out" } ?? "update: this IPSurf is the newest")
                case .failure(let error):
                    self.update.problem = Self.notice(error)
                    self.log.add("update: the feed could not be read (\(self.update.problem?.key ?? ""))")
                }
                self.publishUpdate()
                respond(.update(self.update))
            }
        }
    }

    private func downloadUpdate(deviceWay: Bool, _ respond: @escaping (RouteReply) -> Void) {
        guard let offer = update.offer else {
            respond(.failed(Notice("update.none")))
            return
        }
        let door = tunnel.serverDoor
        guard door != nil || deviceWay else {
            respond(.failed(Notice("update.noExit")))
            return
        }
        if let package = update.package, (try? Updates.check(URL(fileURLWithPath: package), offer)) != nil {
            respond(.update(update))
            return
        }
        guard !downloading else {
            respond(.update(update))
            return
        }
        downloading = true
        update.package = nil
        update.problem = nil
        update.fraction = 0
        publishUpdate()
        respond(.update(update))
        let folder = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("app.ipsurf.mac.update", isDirectory: true)
        Task {
            let result: Result<URL, Error>
            do {
                result = .success(try await Updates.download(offer, through: door, into: folder) { fraction in
                    DispatchQueue.main.async {
                        guard self.downloading else { return }
                        self.update.fraction = fraction
                        self.publishUpdate()
                    }
                })
            } catch { result = .failure(error) }
            await MainActor.run {
                self.downloading = false
                self.update.fraction = nil
                switch result {
                case .success(let package):
                    self.update.package = package.path
                    self.log.add("update: IPSurf for Mac \(offer.version) downloaded and checked")
                case .failure(let error):
                    self.update.problem = Self.notice(error)
                    self.log.add("update: the download failed (\(self.update.problem?.key ?? ""))")
                }
                self.publishUpdate()
            }
        }
    }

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
        case .previewImport(let text):
            previewImport(text, respond)
        case .previewKey(let text):
            do { respond(.keyPreview(keyPreview(try decodeKey(text)))) } catch { respond(.failed(Self.notice(error))) }
        case .addChoice(let text, let host):
            change(respond) {
                guard let one = try Kit.servers(text).servers.first(where: { $0.host == host }) else {
                    throw Notice("kit.none")
                }
                let stored = try store.add(ServerProfile(name: one.name, links: one.links, exitIPv4: nil, origin: .imported))
                return .profile(summary(stored))
            }
        case .addSubscription(let text, let deviceWay):
            guard let url = Subscriptions.link(text) else {
                respond(.failed(Notice("sub.invalid")))
                return
            }
            let same = store.sources.first { $0.url == url.absoluteString }?.id
            fetchSource(same, url: url, deviceWay: deviceWay) { [weak self] result in
                guard let self else { return }
                switch result {
                case .success(let source): respond(.source(self.summary(source)))
                case .failure(let why): respond(.failed(why))
                }
            }
        case .refreshSource(let id, let deviceWay):
            guard let source = store.sources.first(where: { $0.id == id }), let url = URL(string: source.url) else {
                respond(.failed(Notice("profiles.missing")))
                return
            }
            fetchSource(id, url: url, deviceWay: deviceWay) { [weak self] result in
                guard let self else { return }
                switch result {
                case .success(let source): respond(.source(self.summary(source)))
                case .failure(let why): respond(.failed(why))
                }
            }
        case .renameSource(let id, let name):
            change(respond) {
                try store.renameSource(id, to: name)
                return .done
            }
        case .removeSource(let id):
            change(respond) {
                try store.removeSource(id)
                return .done
            }
        case .assign(let id, let server):
            change(respond) {
                let stored = try store.assign(id, server: server)
                // The running profile goes out through the new server at once: closed until its exit is proven.
                if tunnel.profileID == id { tunnel.activate(id) }
                return .profile(summary(stored))
            }
        case .newProfile(let server, let name):
            change(respond) { .profile(summary(try store.newProfile(named: name, server: server))) }
        case .renameServer(let id, let name):
            change(respond) {
                try store.renameServer(id, to: name)
                return .done
            }
        case .removeServer(let id):
            change(respond) {
                guard try store.removeServer(id) != nil else { throw Notice("servers.inUse") }
                return .done
            }
        case .deviceKey:
            do { respond(.text(try DeviceIdentity.publicLine())) } catch { respond(.failed(Self.notice(error))) }
        case .readSSHKey(let text, let passphrase):
            do {
                let read = try Kit.sshKey(text, passphrase: passphrase)
                respond(.text(read.kind + " · " + read.fingerprint))
            } catch {
                respond(.failed(Self.notice(error)))
            }
        case .addKey(let text, let update):
            change(respond) {
                let profile = try decodeKey(text)
                // «Update» writes only into the profile of this key's own server, whatever the window
                // showed a moment before: a key of another server is never poured into a profile.
                if let update, store.existing(for: profile, preferring: update)?.id != update {
                    throw Notice("import.otherServer")
                }
                guard let update, let saved = store.profile(update) else {
                    return .profile(summary(try store.add(profile)))
                }
                // A new key for a stored server is tried before it replaces the saved one (review
                // regression test): a key that does not work never takes away the access that does.
                let candidate = store.merged(profile, updating: update)
                if candidate.links == saved.links {
                    return .profile(summary(try upsertRestarting(profile, updating: update)))
                }
                rejectedKeys[update] = nil
                tunnel.tryKey(candidate, for: update)
                if tunnel.profileID == update { tunnel.activate(update) }
                return .profile(summary(saved))
            }
        case .replaceKey(let id):
            change(respond) {
                guard let candidate = rejectedKeys.removeValue(forKey: id), store.profile(id) != nil else {
                    throw Notice("profiles.missing")
                }
                return .profile(summary(try upsertRestarting(candidate, updating: id)))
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
            // A profile, or a server of the catalog.
            guard let profile = store.server(id).map(ServerProfile.of) ?? store.profile(id), !profile.isDirect else {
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
        case .updateStatus:
            respond(.update(update))
        case .checkUpdate(let deviceWay):
            checkUpdate(deviceWay: deviceWay, respond)
        case .downloadUpdate(let deviceWay):
            downloadUpdate(deviceWay: deviceWay, respond)
        case .connectionLog:
            respond(.text(log.shareableText))
        case .clearLog:
            log.clear()
            respond(.done)
        }
    }

    private func publishSnapshot() { broadcast(.snapshot(tunnel.snapshot)) }

    /// What a pasted text is: a subscription link, one key, or a list of servers.
    private func previewImport(_ text: String, _ respond: (RouteReply) -> Void) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let url = Subscriptions.link(t) {
            respond(.importPreview(ImportPreview(subscription: url.host)))
            return
        }
        if let profile = try? AccessKey.decode(t) {
            respond(.importPreview(ImportPreview(key: keyPreview(profile))))
            return
        }
        do {
            let found = try Kit.servers(t).servers
            if found.count == 1 {
                let one = ServerProfile(name: found[0].name, links: found[0].links, exitIPv4: nil, origin: .imported)
                respond(.importPreview(ImportPreview(key: keyPreview(one))))
            } else {
                respond(.importPreview(ImportPreview(list: found.map { .init(name: $0.name, host: $0.host, doors: $0.doors) })))
            }
        } catch {
            // When the text is a key the app refuses, its own reason says more than «nothing found».
            do { _ = try AccessKey.decode(t) } catch let refused as AccessKey.Problem {
                respond(.failed(refused.notice))
                return
            } catch {}
            respond(.failed(Self.notice(error)))
        }
    }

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
        guard let profile = store.server(id).map(ServerProfile.of) ?? store.profile(id), profile.management != nil else {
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
