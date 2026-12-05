import SwiftUI

/// What can be done with a server in the list; an action that is nil is not offered.
struct ServerListActions {
    var use: (UUID) -> Void
    var share: ((ProfileSummary) -> Void)?
    var devices: ((ProfileSummary) -> Void)?
    var reinstall: ((ProfileSummary) -> Void)?
    var rename: ((ProfileSummary) -> Void)?
    var duplicate: ((ProfileSummary) -> Void)?
    var remove: ((ProfileSummary) -> Void)?
}

struct ServerList: View {
    @ObservedObject var model: AppModel
    /// The profile of the running browser.
    let current: UUID?
    let actions: ServerListActions

    var body: some View {
        List(model.profiles) { profile in
            HStack(spacing: 10) {
                Text(verbatim: L10n.flag(profile.country)).font(.title2).frame(width: 28)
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
                menu(profile)
            }
            .padding(.vertical, 4)
        }
        .listStyle(.inset)
    }

    private func details(_ profile: ProfileSummary) -> String {
        var parts = [profile.exitIPv4 ?? L("servers.exitUnknown"), profile.kinds.joined(separator: " + ")]
        if profile.managedHost != nil { parts.append(L("servers.managed")) }
        return parts.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    @ViewBuilder private func menu(_ profile: ProfileSummary) -> some View {
        if actions.share != nil || actions.remove != nil {
            Menu {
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
