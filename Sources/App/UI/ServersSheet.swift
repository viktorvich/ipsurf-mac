import SwiftUI

/// The «Servers» sheet of the browser and the pages reached from it.
struct ServersSheet: View {
    enum Page {
        case list
        case add(key: String)
        case reinstall(ProfileSummary)
        case share(ProfileSummary, key: String?)
        case devices(ProfileSummary)
        case log
    }

    @ObservedObject var model: AppModel
    /// The profile of the running browser.
    let current: UUID?
    let use: (UUID) -> Void
    /// Remove a server and its browser data (after asking).
    let remove: (ProfileSummary) -> Void
    /// This Mac lost its access to the profile's server.
    let forget: (ProfileSummary) -> Void
    let close: () -> Void
    @State var page: Page

    var body: some View {
        content.padding(20).frame(width: 560)
    }

    @ViewBuilder private var content: some View {
        switch page {
        case .list: list
        case .add(let key):
            Text(L("add.title")).font(.title3.bold())
            AddServerView(model: model, replacing: nil, initialKey: key, added: added, cancel: { page = .list })
        case .reinstall(let profile):
            Text(L("add.reinstall", model.title(profile))).font(.title3.bold())
            AddServerView(model: model, replacing: profile, initialKey: "", added: added, cancel: { page = .list })
        case .share(let profile, let key):
            ShareView(model: model, profile: profile, key: key, done: { page = .list })
        case .devices(let profile):
            DevicesView(
                model: model, profile: profile, showKey: { page = .share(profile, key: $0) },
                revokedSelf: { forget(profile) }, done: { page = .list })
        case .log:
            ConnectionLogView(model: model, done: close)
        }
    }

    private var list: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(L("servers.title")).font(.title3.bold())
            Text(L("servers.footer")).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if let problem = model.storeProblem { ProblemText(notice: problem) }
            ServerList(
                model: model, current: current,
                actions: ServerListActions(
                    use: use,
                    share: { page = .share($0, key: nil) },
                    devices: { page = .devices($0) },
                    reinstall: { page = .reinstall($0) },
                    rename: rename,
                    duplicate: duplicate,
                    remove: remove)
            )
            .frame(height: 300)
            HStack {
                Button(L("servers.add")) { page = .add(key: "") }
                Spacer()
                Button(L("done"), action: close).keyboardShortcut(.defaultAction)
            }
        }
    }

    private func added(_ id: UUID) {
        page = .list
        guard id != current else { return }
        Task { @MainActor in
            if await Ask.confirm(L("add.switch.title"), L("add.switch.detail"), action: L("add.switch.action")) {
                use(id)
            }
        }
    }

    private func rename(_ profile: ProfileSummary) {
        Task { @MainActor in
            guard
                let name = await Ask.name(
                    L("servers.rename.title"), L("servers.rename.detail"), value: model.title(profile),
                    action: L("servers.rename"))
            else { return }
            model.route.send(.rename(profile.id, name))
        }
    }

    private func duplicate(_ profile: ProfileSummary) {
        Task { @MainActor in
            guard
                let name = await Ask.name(
                    L("servers.duplicate.title"), L("servers.duplicate.detail"),
                    value: L("servers.copyName", model.title(profile)), action: L("servers.duplicate.action"))
            else { return }
            model.route.send(.duplicate(profile.id, name: name))
        }
    }
}
