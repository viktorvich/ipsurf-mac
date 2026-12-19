import SwiftUI

/// The «Profiles and servers» sheet of the browser and the pages reached from it.
struct ServersSheet: View {
    enum Page {
        case list
        case catalog
        /// Choose the server a profile goes out through.
        case picker(ProfileSummary)
        case add(key: String, keyFirst: Bool = false)
        case reinstall(ProfileSummary)
        case share(ProfileSummary, key: String?)
        case devices(ProfileSummary)
        case log
    }

    @ObservedObject var model: AppModel
    /// The profile of the running browser.
    let current: UUID?
    let use: (UUID) -> Void
    /// Remove a profile and its browser data (after asking).
    let remove: (ProfileSummary) -> Void
    /// This Mac lost its access to the profile's server.
    let forget: (ProfileSummary) -> Void
    let close: () -> Void
    @State var page: Page
    @State private var busy: Set<UUID> = []
    @State private var problem: Notice?

    var body: some View {
        content.padding(20).frame(width: 580)
    }

    @ViewBuilder private var content: some View {
        switch page {
        case .list: list
        case .catalog: catalog
        case .picker(let profile): picker(profile)
        case .add(let key, let keyFirst):
            Text(L("add.title")).font(.title3.bold())
            AddServerView(
                model: model, replacing: nil, initialKey: key, keyFirst: keyFirst, added: added,
                addedSource: { _ in page = .catalog }, cancel: { page = .list })
        case .reinstall(let profile):
            Text(L("add.reinstall", model.title(profile))).font(.title3.bold())
            AddServerView(model: model, replacing: profile, initialKey: "", added: added, cancel: { page = .list })
        case .share(let profile, let key):
            ShareView(model: model, profile: profile, key: key, done: { page = .list })
        case .devices(let profile):
            DevicesView(
                model: model, profile: profile, showKey: { page = .share(profile, key: $0) },
                revokedSelf: { revokedSelf(server: profile.id) }, done: { page = .list })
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
                    changeServer: { page = .picker($0) },
                    share: { page = .share(model.serverTarget($0), key: nil) },
                    devices: { page = .devices(model.serverTarget($0)) },
                    reinstall: { page = .reinstall($0) },
                    rename: rename,
                    duplicate: duplicate,
                    remove: remove)
            )
            .frame(height: 300)
            HStack {
                Button(L("servers.add")) { page = .add(key: "") }
                Button(L("catalog.title")) { page = .catalog }
                Spacer()
                Button(L("done"), action: close).keyboardShortcut(.defaultAction)
            }
        }
    }

    private var catalog: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(L("catalog.title")).font(.title3.bold())
            Text(L("catalog.footer")).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if let problem { ProblemText(notice: problem) }
            ServerCatalog(
                model: model,
                newProfile: newProfile,
                share: { page = .share(model.serverTarget($0), key: nil) },
                devices: { page = .devices(model.serverTarget($0)) },
                renameServer: renameServer,
                removeServer: { server in send(.removeServer(server.id)) },
                refreshSource: { refresh($0) },
                renameSource: renameSource,
                removeSource: removeSource,
                busy: busy
            )
            .frame(height: 340)
            HStack {
                Button(L("servers.add")) { page = .add(key: "") }
                Spacer()
                Button(L("back")) { page = .list }.keyboardShortcut(.defaultAction)
            }
        }
    }

    private func picker(_ profile: ProfileSummary) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(L("picker.title", model.title(profile))).font(.title3.bold())
            Text(L("picker.footer")).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if let problem { ProblemText(notice: problem) }
            ServerCatalog(model: model, chosen: profile.serverID, pick: { assign(profile, to: $0) })
                .frame(height: 340)
            HStack {
                Button(L("servers.add")) { page = .add(key: "") }
                Spacer()
                Button(L("cancel")) { page = .list }.keyboardShortcut(.cancelAction)
            }
        }
    }

    private func send(_ request: RouteRequest) {
        problem = nil
        model.route.send(request) { reply in
            if case .failed(let notice) = reply { problem = notice }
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

    /// A profile's server changes on the fly: its address and location for websites change, open connections close,
    /// its browser data stays.
    private func assign(_ profile: ProfileSummary, to server: ServerSummary) {
        Task { @MainActor in
            let running = profile.id == current
            guard
                await Ask.confirm(
                    L("picker.confirm.title", model.title(server)),
                    L(running ? "picker.confirm.running" : "picker.confirm.detail"), action: L("picker.confirm.action"))
            else { return }
            problem = nil
            model.route.send(.assign(profile.id, server: server.id)) { reply in
                switch reply {
                case .profile: page = .list
                case .failed(let notice): problem = notice
                default: break
                }
            }
        }
    }

    private func newProfile(_ server: ServerSummary) {
        Task { @MainActor in
            guard
                let name = await Ask.name(
                    L("catalog.newProfile.title"), L("catalog.newProfile.detail"), value: model.title(server),
                    action: L("catalog.newProfile.action"))
            else { return }
            problem = nil
            model.route.send(.newProfile(server: server.id, name: name)) { reply in
                switch reply {
                case .profile(let profile): added(profile.id)
                case .failed(let notice): problem = notice
                default: break
                }
            }
        }
    }

    /// Through a server's proven exit; on «Напрямую» or without a server only on the person's word.
    private func refresh(_ source: SourceSummary, deviceWay: Bool = false) {
        busy.insert(source.id)
        problem = nil
        model.route.send(.refreshSource(source.id, deviceWay: deviceWay)) { reply in
            busy.remove(source.id)
            switch reply {
            case .failed(let why) where why.key == "sub.noExit" && !deviceWay:
                Task { @MainActor in
                    if await Ask.confirm(L("sub.deviceWay.title"), L("sub.deviceWay.detail"), action: L("sub.deviceWay")) {
                        refresh(source, deviceWay: true)
                    }
                }
            case .failed(let notice): problem = notice
            default: break
            }
        }
    }

    private func renameSource(_ source: SourceSummary) {
        Task { @MainActor in
            guard
                let name = await Ask.name(
                    L("servers.rename.title"), L("catalog.renameSource.detail"), value: source.name,
                    action: L("servers.rename"))
            else { return }
            send(.renameSource(source.id, name))
        }
    }

    private func removeSource(_ source: SourceSummary) {
        Task { @MainActor in
            guard
                await Ask.confirm(
                    L("catalog.removeSource.title", source.name), L("catalog.removeSource.detail"),
                    action: L("catalog.removeSource"), destructive: true)
            else { return }
            send(.removeSource(source.id))
        }
    }

    private func renameServer(_ server: ServerSummary) {
        Task { @MainActor in
            guard
                let name = await Ask.name(
                    L("servers.rename.title"), L("catalog.renameServer.detail"), value: model.title(server),
                    action: L("servers.rename"))
            else { return }
            send(.renameServer(server.id, name))
        }
    }

    /// This Mac's access to a server was revoked: the profiles going out through it cannot work any more.
    private func revokedSelf(server: UUID) {
        page = .list
        for profile in model.profiles where profile.serverID == server { forget(profile) }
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
