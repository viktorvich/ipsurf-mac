import AppKit
import SwiftUI

/// The window of the preparation: what is happening, what macOS asks, and the first server.
struct LaunchView: View {
    @ObservedObject var flow: LaunchFlow
    @ObservedObject var model: AppModel
    let quit: () -> Void
    @State private var managing = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 44, height: 44)
                VStack(alignment: .leading) {
                    Text(verbatim: "IPSurf for Mac").font(.title2.bold())
                    Text(L("launch.subtitle")).foregroundStyle(.secondary)
                }
            }
            if flow.protectionLost {
                Banner(text: L("launch.protectionLost"), systemImage: "exclamationmark.shield")
            }
            content
        }
        .padding(24)
        .frame(width: 540)
    }

    @ViewBuilder private var content: some View {
        switch flow.step {
        case .starting:
            ProgressRow(text: L("launch.starting"))
        case .filter(let progress):
            FilterStepView(progress: progress)
        case .connections:
            ConnectionsQuestion(answer: flow.answerAboutConnections)
        case .addServer:
            AddServerView(
                model: model, replacing: nil, initialKey: flow.offeredKey, added: { flow.addedFirstServer($0) },
                cancel: nil
            )
            .id(flow.offeredKey)
            if let direct = model.direct {
                Divider()
                HStack {
                    Text(L("launch.direct.detail")).font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button(L("launch.direct")) { flow.choose(direct.id) }
                }
            }
        case .opening(let name):
            ProgressRow(text: L("launch.opening", name))
            Text(L("launch.opening.detail")).font(.callout).foregroundStyle(.secondary)
        case .confirmingExit(let name):
            ProgressRow(text: L("launch.exit", name))
            Text(L("launch.exit.detail")).font(.callout).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button(L("launch.exit.skip")) { flow.startWithoutExit() }
            }
        case .failed(let notice):
            Label(notice.text, systemImage: "xmark.octagon").foregroundStyle(.red).textSelection(.enabled)
            if !notice.detail.isEmpty {
                Text(verbatim: notice.detail).font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
            }
            if managing {
                ServerList(model: model, current: nil, actions: ServerListActions(use: { flow.choose($0) }))
                    .frame(height: 220)
            }
            HStack {
                Button(L("quit"), action: quit)
                Spacer()
                if !model.profiles.isEmpty {
                    Button(L(managing ? "servers.hide" : "servers.menu")) { managing.toggle() }
                }
                Button(L("launch.retry")) { flow.proceed() }.keyboardShortcut(.defaultAction)
            }
        }
    }
}

/// «Later» is the default and holds the keyboard focus: neither Return nor Space breaks anything.
private struct ConnectionsQuestion: View {
    let answer: (Bool) -> Void
    @FocusState private var onLater: Bool

    var body: some View {
        Label(L("filter.connections.title"), systemImage: "exclamationmark.triangle")
            .font(.headline).fixedSize(horizontal: false, vertical: true)
        Text(L("filter.connections.detail")).fixedSize(horizontal: false, vertical: true)
        HStack {
            Spacer()
            Button(L("filter.connections.now")) { answer(true) }
            Button(L("filter.connections.later")) { answer(false) }
                .keyboardShortcut(.defaultAction)
                .focused($onLater)
        }
        .onAppear { onLater = true }
    }
}

private struct FilterStepView: View {
    let progress: FilterInstaller.Progress

    var body: some View {
        switch progress {
        case .checking, .installing, .enabling:
            ProgressRow(text: L(progress == .installing ? "filter.installing" : "filter.checking"))
        case .awaitingApproval:
            Text(L("filter.approve.title")).font(.headline)
            Text(L("filter.approve.detail")).fixedSize(horizontal: false, vertical: true)
            HStack {
                ProgressView().controlSize(.small)
                Text(L("filter.approve.waiting")).foregroundStyle(.secondary)
                Spacer()
                Button(L("filter.openSettings")) { SystemSettings.openExtensions() }.keyboardShortcut(.defaultAction)
            }
        case .awaitingPermission:
            Text(L("filter.allow.title")).font(.headline)
            Text(L("filter.allow.detail")).fixedSize(horizontal: false, vertical: true)
            ProgressRow(text: L("filter.approve.waiting"))
        }
    }
}

struct ProgressRow: View {
    let text: String
    var body: some View {
        HStack(spacing: 10) {
            ProgressView().controlSize(.small)
            Text(verbatim: text)
        }
    }
}

enum SystemSettings {
    /// System Settings → General → Login Items & Extensions → Network Extensions, opened right on
    /// the list with IPSurf's switch.
    static func openExtensions() {
        let pane = "x-apple.systempreferences:com.apple.ExtensionsPreferences?"
            + "extensionPointIdentifier=com.apple.system_extension.network_extension.extension-point"
        if let url = URL(string: pane) {
            NSWorkspace.shared.open(url)
        }
    }
}
