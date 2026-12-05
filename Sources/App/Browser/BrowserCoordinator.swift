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

    init(model: AppModel, session: BrowserSession, pendingKeys: [String], pendingPages: [URL]) {
        self.model = model
        self.session = session
        self.pendingKeys = pendingKeys
        self.pendingPages = pendingPages
        guardian = FilterGuard(route: model.route, probePort: session.info.probePort)
        super.init()
    }

    var profile: ProfileSummary? { model.profile(session.profile) }
    var profileName: String { profile.map(model.title) ?? L("profile.unnamed") }

    func run(argc: Int32, argv: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>) {
        let directory: URL
        do {
            directory = try BrowserData.prepare(session.profile)
        } catch {
            Ask.tell(L("engine.data"), error.localizedDescription)
            return
        }
        zone = profile?.zone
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
        model.route.onInterruption = { [weak self] in self?.serviceInterrupted() }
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
        guard let engine else { return }
        let chip = RouteChip.make(
            snapshot, name: profileName, flag: L10n.flag(profile?.country), time: format)
        engine.showRoute(chip.label, hint: chip.hint, state: chip.state)
        let open: Bool
        if case .verified = snapshot.status { open = true } else { open = false }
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
        let new = profile?.zone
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
            if let other = self.model.profiles.first(where: { $0.id != profile.id }) {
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
    func showAdd(key: String) { showServers(.add(key: key)) }
    func showLog() { showServers(.log) }

    func openLeakTest() {
        var facts = URLComponents()
        facts.queryItems = [
            URLQueryItem(name: "exit", value: profile?.exitIPv4 ?? model.snapshot.admittedExit ?? ""),
            URLQueryItem(name: "zone", value: zone ?? ""),
            URLQueryItem(name: "lang", value: L10n.isRussian ? "ru" : "en"),
            URLQueryItem(name: "profile", value: String(session.profile.uuidString.prefix(8))),
            URLQueryItem(name: "pname", value: profileName),
        ]
        engine?.openPage("ipsurf://leaktest/#" + (facts.percentEncodedQuery ?? ""))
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
