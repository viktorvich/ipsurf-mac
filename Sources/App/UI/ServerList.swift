import SwiftUI

/// What can be done with a profile in the list; an action that is nil is not offered.
struct ServerListActions {
    var use: (UUID) -> Void
    /// Choose another server for the profile (its browser data stays).
    var changeServer: ((ProfileSummary) -> Void)? = nil
    var share: ((ProfileSummary) -> Void)? = nil
    var devices: ((ProfileSummary) -> Void)? = nil
    var reinstall: ((ProfileSummary) -> Void)? = nil
    var rename: ((ProfileSummary) -> Void)? = nil
    var duplicate: ((ProfileSummary) -> Void)? = nil
    var remove: ((ProfileSummary) -> Void)? = nil
}

/// The profiles: each a browser of its own (its data, tabs and clock) going out through one server, and «Напрямую».
struct ServerList: View {
    @ObservedObject var model: AppModel
    /// The profile of the running browser.
    let current: UUID?
    let actions: ServerListActions

    var body: some View {
        List(model.profiles) { profile in
            HStack(spacing: 10) {
                Text(verbatim: model.flag(profile)).font(.title2).frame(width: 28)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: model.title(profile)).font(.body.weight(profile.id == current ? .semibold : .regular))
                    Text(verbatim: details(profile)).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if profile.id == current {
                    Text(L("servers.current")).font(.caption).foregroundStyle(.secondary)
                } else {
                    Button(L("servers.use")) { actions.use(profile.id) }
                }
                if !profile.direct { menu(profile) }
            }
            .padding(.vertical, 4)
        }
        .listStyle(.inset)
    }

    private func details(_ profile: ProfileSummary) -> String {
        if profile.direct { return L("profile.direct.detail") }
        var parts: [String] = []
        if let server = profile.serverName, !server.isEmpty, server != model.title(profile) { parts.append(server) }
        parts.append(profile.exitIPv4 ?? L("servers.exitUnknown"))
        parts.append((profile.doors.isEmpty ? profile.kinds : profile.doors).joined(separator: " + "))
        if profile.managedHost != nil { parts.append(L("servers.managed")) }
        return parts.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    @ViewBuilder private func menu(_ profile: ProfileSummary) -> some View {
        if actions.share != nil || actions.remove != nil || actions.changeServer != nil {
            Menu {
                if let changeServer = actions.changeServer { Button(L("servers.change")) { changeServer(profile) } }
                if let share = actions.share { Button(L("servers.share")) { share(profile) } }
                if profile.managedHost != nil {
                    if let devices = actions.devices { Button(L("servers.devices")) { devices(profile) } }
                    if let reinstall = actions.reinstall { Button(L("servers.reinstall")) { reinstall(profile) } }
                }
                if let rename = actions.rename { Button(L("servers.rename")) { rename(profile) } }
                if let duplicate = actions.duplicate { Button(L("servers.duplicate")) { duplicate(profile) } }
                if let remove = actions.remove {
                    Divider()
                    Button(L("servers.remove"), role: .destructive) { remove(profile) }
                }
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
        }
    }
}

/// Every server, the person's own first, then each subscription with its servers. `pick` chooses one (the picker
/// of a profile's server); without it the rows offer what can be done with a server.
struct ServerCatalog: View {
    @ObservedObject var model: AppModel
    /// The server the profile goes out through now (marked).
    var chosen: UUID? = nil
    var pick: ((ServerSummary) -> Void)? = nil
    var newProfile: ((ServerSummary) -> Void)? = nil
    var share: ((ServerSummary) -> Void)? = nil
    var devices: ((ServerSummary) -> Void)? = nil
    var renameServer: ((ServerSummary) -> Void)? = nil
    var removeServer: ((ServerSummary) -> Void)? = nil
    var refreshSource: ((SourceSummary) -> Void)? = nil
    var renameSource: ((SourceSummary) -> Void)? = nil
    var removeSource: ((SourceSummary) -> Void)? = nil
    /// Subscriptions being fetched now.
    var busy: Set<UUID> = []

    private var own: [ServerSummary] { model.servers.filter { $0.source == nil } }

    var body: some View {
        List {
            if !own.isEmpty {
                Section(L("catalog.own")) { ForEach(own) { row($0) } }
            }
            ForEach(model.sources) { source in
                Section {
                    ForEach(model.servers.filter { $0.source == source.id }) { row($0) }
                } header: {
                    sourceHeader(source)
                }
            }
            if own.isEmpty, model.sources.isEmpty {
                Text(L("catalog.empty")).foregroundStyle(.secondary)
            }
        }
        .listStyle(.inset)
    }

    private func sourceHeader(_ source: SourceSummary) -> some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: source.name).font(.headline)
                Text(verbatim: sourceLine(source)).font(.caption).foregroundStyle(source.error == nil ? Color.secondary : .red)
            }
            Spacer()
            if busy.contains(source.id) { ProgressView().controlSize(.small) }
            if pick == nil {
                Menu {
                    if let refreshSource { Button(L("catalog.refresh")) { refreshSource(source) } }
                    if let renameSource { Button(L("servers.rename")) { renameSource(source) } }
                    if let removeSource {
                        Divider()
                        Button(L("catalog.removeSource"), role: .destructive) { removeSource(source) }
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
            }
        }
    }

    private func sourceLine(_ source: SourceSummary) -> String {
        // A subscription without a title of its own is named by its host: the host is not said twice.
        var parts = source.name == source.host ? [] : [source.host]
        parts.append(L("catalog.count", model.servers.filter { $0.source == source.id && !$0.gone }.count))
        if let error = source.error {
            let known = NSLocalizedString(error, comment: "")
            parts.append(L("catalog.failed", known))
        } else if let updated = source.updated {
            parts.append(L("catalog.updated", updated.formatted(.relative(presentation: .named))))
        }
        return parts.joined(separator: " · ")
    }

    private func row(_ server: ServerSummary) -> some View {
        HStack(spacing: 10) {
            Text(verbatim: L10n.flag(server.country)).font(.title3).frame(width: 26)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: model.title(server)).fontWeight(server.id == chosen ? .semibold : .regular)
                Text(verbatim: details(server)).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if let pick {
                if server.id == chosen {
                    Image(systemName: "checkmark").foregroundStyle(Color.accentColor)
                } else {
                    Button(L("picker.choose")) { pick(server) }
                }
            } else {
                menu(server)
            }
        }
        .padding(.vertical, 2)
        .opacity(server.gone ? 0.6 : 1)
    }

    private func details(_ server: ServerSummary) -> String {
        var parts = [server.doors.joined(separator: " + ")]
        if let exit = server.exitIPv4 { parts.append(exit) }
        if server.managedHost != nil { parts.append(L("servers.managed")) }
        if !server.users.isEmpty {
            parts.append(L("catalog.users", server.users.count))
        }
        if server.gone { parts.append(L("catalog.gone")) }
        return parts.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    private func menu(_ server: ServerSummary) -> some View {
        Menu {
            if let newProfile { Button(L("catalog.newProfile")) { newProfile(server) } }
            if let share { Button(L("servers.share")) { share(server) } }
            if server.managedHost != nil, let devices { Button(L("servers.devices")) { devices(server) } }
            if server.source == nil, let renameServer { Button(L("servers.rename")) { renameServer(server) } }
            if server.users.isEmpty, server.source == nil || server.gone, let removeServer {
                Divider()
                Button(L("catalog.removeServer"), role: .destructive) { removeServer(server) }
            }
        } label: {
            Image(systemName: "ellipsis.circle")
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
    }
}
