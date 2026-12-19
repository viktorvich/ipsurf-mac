import Combine
import Foundation

/// What the app knows of the server profiles and the route: the one source for its windows, menus
/// and toolbar. The route service is the authority; this mirrors its answers. Main thread only.
final class AppModel: ObservableObject {
    let route: RouteClient
    @Published private(set) var profiles: [ProfileSummary] = []
    /// Every server: the person's own and those of subscriptions.
    @Published private(set) var servers: [ServerSummary] = []
    @Published private(set) var sources: [SourceSummary] = []
    @Published private(set) var activeID: UUID?
    /// The stored servers cannot be read.
    @Published private(set) var storeProblem: Notice?
    @Published private(set) var snapshot = RouteSnapshot.idle
    @Published private(set) var installSteps: [InstallProgress.Kind] = []
    /// IPSurf's own update, as the route service knows it.
    @Published private(set) var update = UpdateStatus()
    /// The profile whose browser is running; nil while the app prepares.
    @Published var browsing: UUID?
    /// «Browse as this profile»: chosen at launch, or a switch of the running browser.
    var use: (UUID) -> Void = { _ in }
    var onSnapshot: ((RouteSnapshot) -> Void)?
    var onProfiles: (() -> Void)?
    var onFilterLost: (() -> Void)?
    var onKeyTrialFailed: ((KeyTrialFailure) -> Void)?
    var onUpdate: ((UpdateStatus) -> Void)?

    init(route: RouteClient) {
        self.route = route
        route.onEvent = { [weak self] in self?.receive($0) }
    }

    func profile(_ id: UUID?) -> ProfileSummary? {
        id.flatMap { wanted in profiles.first { $0.id == wanted } }
    }

    func server(_ id: UUID?) -> ServerSummary? { id.flatMap { wanted in servers.first { $0.id == wanted } } }
    var direct: ProfileSummary? { profiles.first(where: \.direct) }
    /// Profiles that go out through a server.
    var serverProfiles: [ProfileSummary] { profiles.filter { !$0.direct } }

    /// The name shown for a profile: the person's own, else the exit's country, else its address.
    func title(_ profile: ProfileSummary) -> String {
        if !profile.name.isEmpty { return profile.name }
        if profile.direct { return L("profile.direct") }
        if let country = profile.country, let name = L10n.countryName(country) { return name }
        return profile.exitIPv4 ?? profile.managedHost ?? L("profile.unnamed")
    }

    func title(_ server: ServerSummary) -> String {
        if !server.name.isEmpty { return server.name }
        if let country = server.country, let name = L10n.countryName(country) { return name }
        return server.exitIPv4 ?? server.host ?? L("profile.unnamed")
    }

    /// A flag for the exit's country; «Напрямую» has the Mac's own way, shown as a globe with a cable.
    func flag(_ profile: ProfileSummary?) -> String { profile?.direct == true ? "🔗" : L10n.flag(profile?.country) }

    /// What the server-level pages (share, devices) act on: the profile's server, as a profile summary whose id is
    /// that server's.
    func serverTarget(_ profile: ProfileSummary) -> ProfileSummary {
        var target = profile
        target.id = profile.serverID ?? profile.id
        return target
    }

    func serverTarget(_ server: ServerSummary) -> ProfileSummary {
        ProfileSummary(
            id: server.id, name: server.name, exitIPv4: server.exitIPv4, country: server.country, zone: nil, kinds: [],
            serverID: server.id, serverName: server.name, doors: server.doors, managedHost: server.managedHost,
            managedPort: server.managedPort, managedUser: server.managedUser, managedDevice: server.managedDevice)
    }

    /// «Финляндия · 5 из 7 · Google: Великобритания»: how many location services agree, and Google apart.
    func countryLine(_ profile: ProfileSummary) -> String? {
        guard !profile.direct, let code = profile.country else { return nil }
        var parts = [L10n.countryName(code) ?? code]
        if let votes = profile.votes, let total = profile.total { parts.append(L("region.votes", votes, total)) }
        if let google = profile.google { parts.append(L("region.google", L10n.countryName(google) ?? google)) }
        return parts.joined(separator: " · ")
    }

    func apply(_ list: ProfileList) {
        profiles = list.profiles
        servers = list.servers
        sources = list.sources
        activeID = list.activeID
        storeProblem = list.problem
        onProfiles?()
    }

    @MainActor
    @discardableResult
    func refresh() async -> Notice? {
        switch await route.ask(.profiles) {
        case .profiles(let list):
            apply(list)
            return list.problem
        case .failed(let notice): return notice
        default: return Notice("request.invalid")
        }
    }

    func clearInstallSteps() { installSteps = [] }

    private func receive(_ event: RouteEvent) {
        switch event {
        case .snapshot(let value):
            snapshot = value
            onSnapshot?(value)
        case .profiles(let list):
            apply(list)
        case .installProgress(let progress):
            installSteps.append(progress.kind)
        case .filterLost:
            onFilterLost?()
        case .keyTrialFailed(let failure):
            onKeyTrialFailed?(failure)
        case .update(let status):
            update = status
            onUpdate?(status)
        }
    }
}
