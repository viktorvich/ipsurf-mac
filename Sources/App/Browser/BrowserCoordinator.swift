import AppKit

/// The running browser: Chromium behind the proven route, for one server profile. Switching the
/// profile quits and opens the app again: each server is a browser of its own, with its own data,
/// tabs and time zone.
final class BrowserCoordinator: NSObject, IPSEngineDelegate {
    let model: AppModel
    private(set) var session: BrowserSession
    /// This Mac's own time zone, read before pages get the server's, for the app's own texts.
    private let systemZone = TimeZone.current
    private(set) var engine: IPSEngine?
    private let guardian: FilterGuard
    private let sheets = SheetPresenter()
    private var menu: MainMenu?
    private var wasOpen = false
    private var zone: String?
    private var pendingKeys: [String]
    private var pendingPages: [URL]
    private var started = false
    private var stopping = false
    /// Arguments of the instance that follows this one, once it has quit.
    private var next: [String]?
    private var observers: [NSObjectProtocol] = []
    /// What the leak test compares with now; the engine reads it off the main thread each time the page loads.
    private let leakFacts = LeakTestFacts()

    init(model: AppModel, session: BrowserSession, pendingKeys: [String], pendingPages: [URL]) {
        self.model = model
        self.session = session
        self.pendingKeys = pendingKeys
        self.pendingPages = pendingPages
        guardian = FilterGuard(route: model.route, probePort: session.info.probePort)
        super.init()
    }

    var profile: ProfileSummary? { model.profile(session.profile) }
    /// Pages see the exit's time zone; «Напрямую» goes this Mac's own way and keeps its own clock.
    private var wantedZone: String? { profile?.direct == true ? systemZone.identifier : profile?.zone }
    var profileName: String { profile.map(model.title) ?? L("profile.unnamed") }

    func run(argc: Int32, argv: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>) {
        let directory: URL
        do {
            directory = try BrowserData.prepare(session.profile)
        } catch {
            Ask.tell(L("engine.data"), error.localizedDescription)
            return
        }
        zone = wantedZone
        BrowserData.apply(zone: zone)
        let settings = IPSEngineSettings()
        settings.dataDirectory = directory.path
        settings.proxyPort = session.info.proxyPort
        settings.proxyUser = session.info.user
        settings.proxyPassword = session.info.password
        settings.locale = L10n.isRussian ? "ru" : "en-US"
        settings.acceptLanguages = L10n.isRussian ? "ru-RU,ru,en-US,en" : "en-US,en"
        settings.keychainService = "IPSurf for Mac Safe Storage"
        settings.resourcesDirectory = Bundle.main.resourcePath ?? ""
        let startPage = StartPage(folder: directory.appendingPathComponent("Default", isDirectory: true))
        let words = StartPage.Words(
            language: L10n.isRussian ? "ru" : "en", title: L("start.title"), favourites: L("start.favourites"),
            recent: L("start.recent"))
        settings.startPage = { startPage.html(words) }
        leakFacts.set(leakTestQuery())
        let facts = leakFacts
        settings.leakTestFacts = { facts.current }
        let engine = IPSEngine(settings: settings, delegate: self)
        self.engine = engine
        connect()
        guard engine.start(argc: argc, argv: argv) else {
            Ask.tell(L("engine.failed"), "")
            return
        }
        guardian.onLost = { [weak self] in self?.protectionLost() }
        guardian.start()
        observeSleep()
        engine.run()
        stopping = true
        guardian.stop()
        observers.forEach(NSWorkspace.shared.notificationCenter.removeObserver)
        if let next { Relaunch.afterExit(arguments: next) }
        engine.shutDown()
    }

    private func connect() {
        model.browsing = session.profile
        model.use = { [weak self] id in self?.switchProfile(id) }
        model.onSnapshot = { [weak self] snapshot in self?.apply(snapshot) }
        model.onProfiles = { [weak self] in self?.profilesChanged() }
        model.onFilterLost = { [weak self] in self?.protectionLost() }
        model.onKeyTrialFailed = { [weak self] failure in self?.keyTrialFailed(failure) }
        model.onUpdate = { [weak self] status in self?.updateChanged(status) }
        model.route.onInterruption = { [weak self] in self?.serviceInterrupted() }
    }

    /// The new key did not reach its exit and the saved access goes on; the person may replace it anyway.
    private func keyTrialFailed(_ failure: KeyTrialFailure) {
        let name = model.profile(failure.profile).map(model.title) ?? ""
        let model = self.model
        Task { @MainActor in
            let replace = await Ask.confirm(
                L("key.trial.failed.title"), L("key.trial.failed.detail", failure.seconds, name),
                action: L("key.replaceAnyway"), destructive: true)
            guard replace else { return }
            model.route.send(.replaceKey(failure.profile)) { reply in
                if case .failed(let notice) = reply { Ask.tell(notice.text, "") }
            }
        }
    }

    // MARK: engine

    func engineDidStart() {
        started = true
        let menu = MainMenu(browser: self)
        menu.install()
        self.menu = menu
        apply(model.snapshot)
        for key in pendingKeys { showAdd(key: key) }
        pendingKeys = []
        let pages = pendingPages
        pendingPages = []
        pages.forEach(open)
    }

    func engineDidFail(message: String) {
        Ask.tell(L("engine.failed"), message)
        exit(1)
    }

    func engineRouteChipPressed() {
        ServerMenu.popUp(for: self)
    }

    func engineDidCloseLastWindow() {
        sheets.dismiss()
    }

    /// A click on the Dock icon with no window open.
    func reopen() {
        guard let engine, engine.isRunning, !engine.hasWindows else { return }
        engine.openWindow()
    }

    func quit() { engine?.quit() }

    /// A web address another app opens here; before the engine is up, it waits.
    func open(_ url: URL) {
        guard started, let engine else {
            pendingPages.append(url)
            return
        }
        engine.openPage(url.absoluteString)
    }

    // MARK: route

    private func apply(_ snapshot: RouteSnapshot) {
        leakFacts.set(leakTestQuery())
        guard let engine else { return }
        let chip = RouteChip.make(
            snapshot, name: profileName, flag: model.flag(profile), time: format)
        engine.showRoute(chip.label, hint: chip.hint, state: chip.state)
        let open: Bool
        switch snapshot.status {
        case .verified, .direct: open = true
        default: open = false
        }
        if open, !wasOpen { engine.reloadFailedPages() }
        wasOpen = open
    }

    private func format(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = L10n.locale
        formatter.timeZone = systemZone
        formatter.dateStyle = .none
        formatter.timeStyle = .short
        return formatter.string(from: date)
    }

    /// The zone follows the profile's exit address: a new address whose zone is not known yet gives UTC
    /// (and the leak test no zone to compare), never the previous address's clock.
    private func profilesChanged() {
        let new = wantedZone
        if new != zone {
            zone = new
            BrowserData.apply(zone: new)
        }
        apply(model.snapshot)
    }

    func checkRoute() { model.route.send(.retry) }

    func acceptExit(_ ip: String) {
        Task { @MainActor in
            guard await Ask.confirm(L("mismatch.title"), L("mismatch.confirm", ip), action: L("mismatch.accept"), destructive: true)
            else { return }
            model.route.send(.acceptExit(ip)) { reply in
                if case .failed(let notice) = reply { Ask.tell(notice.text, notice.detail) }
            }
        }
    }

    /// The route service restarted: it gets the session again, on the same port.
    private func serviceInterrupted() {
        guard !stopping else { return }
        guardian.stop()
        reopenSession(attempt: 0)
    }

    private func reopenSession(attempt: Int) {
        model.route.send(.openSession(profile: session.profile, preferredPort: session.info.proxyPort)) { [weak self] reply in
            guard let self, !self.stopping else { return }
            if case .session(let info) = reply {
                if info.proxyPort == self.session.info.proxyPort {
                    self.session.info = info
                    self.engine?.updateProxy(user: info.user, password: info.password)
                    self.guardian.probePort = info.probePort
                    self.guardian.start(after: 0.2)
                } else {
                    // The browser can only use the port it started with.
                    self.restart(with: ["--profile=\(self.session.profile.uuidString)"])
                }
            } else if attempt < 5 {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) { self.reopenSession(attempt: attempt + 1) }
            } else {
                self.protectionLost()
            }
        }
    }

    /// The filter no longer demonstrably protects this browser: it stops at once, and the next
    /// instance explains and repairs.
    private func protectionLost() {
        guard !stopping else { return }
        stopping = true
        guardian.stop()
        Relaunch.afterExit(arguments: ["--profile=\(session.profile.uuidString)", "--protection-lost"])
        engine?.abortNow()
    }

    private func observeSleep() {
        let center = NSWorkspace.shared.notificationCenter
        observers = [
            center.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
                self?.guardian.stop()
                self?.model.route.send(.sleepChanged(asleep: true))
            },
            center.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
                guard let self, !self.stopping else { return }
                self.model.route.send(.sleepChanged(asleep: false))
                self.guardian.start(after: 1)
            },
        ]
    }

    // MARK: profiles

    func switchProfile(_ id: UUID) {
        guard id != session.profile else { return }
        sheets.dismiss()
        restart(with: ["--profile=\(id.uuidString)"])
    }

    private func restart(with arguments: [String]) {
        next = arguments
        quit()
        // A page may ask to stay and the person agree: then nothing follows.
        DispatchQueue.main.asyncAfter(deadline: .now() + 30) { [weak self] in
            if self?.engine?.isRunning == true { self?.next = nil }
        }
    }

    private func removeProfile(_ profile: ProfileSummary) {
        Task { @MainActor in
            guard
                await Ask.confirm(
                    L("servers.remove.title", model.title(profile)), L("servers.remove.detail"),
                    action: L("servers.remove.action"), destructive: true)
            else { return }
            forget(profile)
        }
    }

    private func forget(_ profile: ProfileSummary) {
        let current = profile.id == session.profile
        model.route.send(.remove(profile.id)) { [weak self] reply in
            guard let self else { return }
            if case .failed(let notice) = reply {
                Ask.tell(notice.text, notice.detail)
                return
            }
            if !current {
                BrowserData.remove(profile.id)
                return
            }
            // The running browser's data goes once it has quit.
            var arguments = ["--forget=\(profile.id.uuidString)"]
            if let other = self.model.serverProfiles.first(where: { $0.id != profile.id }) ?? self.model.direct {
                arguments.append("--profile=\(other.id.uuidString)")
            }
            self.sheets.dismiss()
            self.restart(with: arguments)
        }
    }

    // MARK: sheets and pages

    private func showServers(_ page: ServersSheet.Page) {
        sheets.show { close in
            ServersSheet(
                model: model, current: session.profile, use: { [weak self] id in self?.switchProfile(id) },
                remove: { [weak self] profile in self?.removeProfile(profile) },
                forget: { [weak self] profile in self?.forget(profile) }, close: close, page: page)
        }
    }

    func showServers() { showServers(.list) }
    /// Choose another server for the running profile.
    func showServerPicker() {
        guard let profile, !profile.direct else { return }
        showServers(.picker(profile))
    }
    func showAdd(key: String) { showServers(.add(key: key, keyFirst: true)) }
    func showLog() { showServers(.log) }

    // MARK: IPSurf's own update

    /// «Доступно обновление» shows itself once per new version, when no other sheet is open; the menu has it always.
    private func updateChanged(_ status: UpdateStatus) {
        guard let offer = status.offer, !sheets.isShowing, engine?.hasWindows == true else { return }
        let shown = "updateShown"
        guard UserDefaults.standard.string(forKey: shown) != offer.version else { return }
        UserDefaults.standard.set(offer.version, forKey: shown)
        showUpdate()
    }

    func showUpdate() {
        sheets.show { close in
            UpdateView(model: model, install: { [weak self] in self?.installUpdate() }, close: close)
        }
    }

    /// The checked package to macOS's installer (an administrator's password, macOS's own dialog), then this IPSurf
    /// quits; the new one opens by itself.
    private func installUpdate() {
        guard let offer = model.update.offer, let package = model.update.package else { return }
        Task { @MainActor in
            if let notice = UpdateInstaller.start(package: package, sha256: offer.sha256, version: offer.version) {
        if notice.key != "update.cancelled" {
                    let detail = notice.detail.isEmpty ? notice.text : notice.text + "\n\n" + notice.detail
                    _ = await Ask.confirm(L("update.installFailed.title"), detail, action: L("update.retryLater"))
                }
                return
            }
            sheets.dismiss()
            next = nil
            quit()
        }
    }

    func openLeakTest() {
        leakFacts.set(leakTestQuery())
        engine?.openPage("ipsurf://leaktest/#" + leakFacts.current)
    }

    /// The leak test's facts: the profile's exit and zone as they are now.
    private func leakTestQuery() -> String {
        var facts = URLComponents()
        facts.queryItems = [
            URLQueryItem(name: "exit", value: profile?.exitIPv4 ?? model.snapshot.admittedExit ?? ""),
            // «Напрямую» has no server: the page tells this Mac's own address and clock instead of comparing them.
            URLQueryItem(name: "direct", value: profile?.direct == true ? "1" : ""),
            URLQueryItem(name: "zone", value: zone ?? ""),
            URLQueryItem(name: "lang", value: L10n.isRussian ? "ru" : "en"),
            URLQueryItem(name: "profile", value: String(session.profile.uuidString.prefix(8))),
            URLQueryItem(name: "pname", value: profileName),
        ]
        return facts.percentEncodedQuery ?? ""
    }

    /// Removing the filter happens after the browser has quit, in the instance that follows. Where that breaks
    /// other programs' open connections, the person agrees first, while the browser is still there.
    func uninstallFilter() {
        Task { @MainActor in
            guard await Ask.confirm(L("uninstall.title"), L("uninstall.detail"), action: L("uninstall.action"), destructive: true)
            else { return }
            var arguments = ["--uninstall-filter"]
            if FilterImpact.breaksConnections(FilterImpact.Kernel.current(), filterRuns: true) {
                guard await Ask.aboutConnections() else { return }
                arguments.append("--connections-agreed")
            }
            restart(with: arguments)
        }
    }
}

/// The leak test's facts behind a lock: set on the main thread, read by the engine's page server on its own.
final class LeakTestFacts: @unchecked Sendable {
    private let lock = NSLock()
    private var query = ""
    var current: String { lock.withLock { query } }
    func set(_ new: String) { lock.withLock { query = new } }
}
