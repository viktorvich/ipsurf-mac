import Combine
import Foundation

/// The browser session the preparation produced.
struct BrowserSession {
    let profile: UUID
    var info: SessionInfo
}

/// Everything that happens before Chromium starts: the network filter, a server profile, the route
/// and the proof that the filter enforces. Each step that needs the person is shown in one window.
@MainActor
final class LaunchFlow: ObservableObject {
    enum Step: Equatable {
        case starting
        case filter(FilterInstaller.Progress)
        /// Changing the filter now would break other programs' open connections: now or later.
        case connections
        case addServer
        case opening(String)
        /// The first confirmation of the exit address, which also gives the server's time zone.
        case confirmingExit(String)
        case failed(Notice)
    }

    @Published private(set) var step: Step = .starting
    /// An access key opened as a link while preparing: the first-server form shows it.
    @Published private(set) var offeredKey = ""
    /// The previous browser was stopped because the filter stopped protecting it.
    let protectionLost: Bool
    let model: AppModel
    private let filter = FilterInstaller()
    private var chosen: UUID?
    private var waiting: CheckedContinuation<Void, Never>?
    private var agreement: CheckedContinuation<Bool, Never>?
    private var skipExitWait = false

    init(model: AppModel, chosen: UUID?, protectionLost: Bool) {
        self.model = model
        self.chosen = chosen
        self.protectionLost = protectionLost
        filter.onProgress = { [weak self] progress in self?.step = .filter(progress) }
        filter.agree = { [weak self] in await self?.askAboutConnections() ?? false }
    }

    func run() async -> BrowserSession {
        model.use = { [weak self] id in self?.choose(id) }
        while true {
            do {
                return try await attempt()
            } catch {
                step = .failed((error as? Notice) ?? Notice("error.other", detail: error.localizedDescription))
                await pause()
            }
        }
    }

    /// «Try again», or a step the person finished.
    func proceed() {
        waiting?.resume()
        waiting = nil
    }

    func startWithoutExit() { skipExitWait = true }

    /// «Now» or «Later», on the step about other programs' connections.
    func answerAboutConnections(now: Bool) {
        agreement?.resume(returning: now)
        agreement = nil
    }

    private func askAboutConnections() async -> Bool {
        step = .connections
        return await withCheckedContinuation { agreement = $0 }
    }

    func choose(_ id: UUID) {
        chosen = id
        proceed()
    }

    func offer(_ key: String) { offeredKey = key }

    /// The first-server form added a server: the link it showed is used up.
    func addedFirstServer(_ id: UUID) {
        offeredKey = ""
        choose(id)
    }

    private func pause() async {
        await withCheckedContinuation { waiting = $0 }
    }

    private func attempt() async throws -> BrowserSession {
        step = .starting
        if let problem = await model.refresh() { throw problem }
        try await filter.ensureEnabled()
        // The first start: a server first («Напрямую» is there, but IPSurf is for going out through a server); the
        // person may open «Напрямую» from that step.
        while model.serverProfiles.isEmpty, model.profile(chosen)?.direct != true {
            step = .addServer
            await pause()
        }
        guard let profile = model.profile(chosen) ?? model.profile(model.activeID) ?? model.profiles.first else {
            throw Notice("profiles.missing")
        }
        chosen = profile.id
        step = .opening(model.title(profile))
        let info: SessionInfo
        switch await model.route.ask(.openSession(profile: profile.id, preferredPort: nil)) {
        case .session(let value): info = value
        case .failed(let notice): throw notice
        default: throw Notice("request.invalid")
        }
        try await prove(info)
        await confirmExit(profile.id)
        return BrowserSession(profile: profile.id, info: info)
    }

    /// The browser starts only once the filter has demonstrably dropped a connection of ours.
    private func prove(_ info: SessionInfo) async throws {
        let check = FilterGuard(route: model.route, probePort: info.probePort)
        for _ in 0..<12 {
            switch await check.check() {
            case .enforcing: return
            case .open: throw Notice("filter.open")
            case .unproven: try? await Task.sleep(nanoseconds: 500_000_000)
            }
        }
        throw Notice("filter.unproven")
    }

    /// Pages see the server's time zone from the first one: a new profile waits (15 s at most) for
    /// the first exit check, which tells it.
    private func confirmExit(_ id: UUID) async {
        guard let profile = model.profile(id), !profile.direct, profile.zone == nil else { return }
        step = .confirmingExit(model.profile(id).map(model.title) ?? "")
        skipExitWait = false
        for _ in 0..<60 {
            if skipExitWait || model.profile(id)?.zone != nil { return }
            if case .mismatch = model.snapshot.status { return }
            try? await Task.sleep(nanoseconds: 250_000_000)
        }
    }
}
