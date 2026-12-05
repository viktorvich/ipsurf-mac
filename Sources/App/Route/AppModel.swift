import Combine
import Foundation

/// What the app knows of the server profiles and the route: the one source for its windows, menus
/// and toolbar. The route service is the authority; this mirrors its answers. Main thread only.
final class AppModel: ObservableObject {
    let route: RouteClient
    @Published private(set) var profiles: [ProfileSummary] = []
    @Published private(set) var activeID: UUID?
    /// The stored servers cannot be read.
    @Published private(set) var storeProblem: Notice?
    @Published private(set) var snapshot = RouteSnapshot.idle
    @Published private(set) var installSteps: [InstallProgress.Kind] = []
    /// The profile whose browser is running; nil while the app prepares.
    @Published var browsing: UUID?
    /// «Browse as this profile»: chosen at launch, or a switch of the running browser.
    var use: (UUID) -> Void = { _ in }
    var onSnapshot: ((RouteSnapshot) -> Void)?
    var onProfiles: (() -> Void)?
    var onFilterLost: (() -> Void)?

    init(route: RouteClient) {
        self.route = route
        route.onEvent = { [weak self] in self?.receive($0) }
    }

    func profile(_ id: UUID?) -> ProfileSummary? {
        id.flatMap { wanted in profiles.first { $0.id == wanted } }
    }

    /// The name shown for a profile: the person's own, else the exit's country, else its address.
    func title(_ profile: ProfileSummary) -> String {
        if !profile.name.isEmpty { return profile.name }
        if let country = profile.country, let name = L10n.countryName(country) { return name }
        return profile.exitIPv4 ?? profile.managedHost ?? L("profile.unnamed")
    }

    func apply(_ list: ProfileList) {
        profiles = list.profiles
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
        }
    }
}
