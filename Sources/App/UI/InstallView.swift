import SwiftUI

/// IPSurf's server part, installed on the person's own server over SSH. The password is used for
/// this installation and not kept.
struct InstallView: View {
    @ObservedObject var model: AppModel
    let replacing: ProfileSummary?
    let added: (UUID) -> Void
    let cancel: (() -> Void)?
    @State private var host = ""
    @State private var port = "22"
    @State private var user = "root"
    @State private var password = ""
    @State private var name = ""
    @State private var running = false
    @State private var failure: InstallFailure?
    @State private var problem: Notice?

    /// The server showed a key IPSurf does not know yet: only the person's explicit confirmation goes on.
    private var askingKey: Bool { failure?.presentedHostKey != nil }

    private var ready: Bool {
        !host.trimmingCharacters(in: .whitespaces).isEmpty && !user.isEmpty && !password.isEmpty
            && (1...65535).contains(Int(port) ?? 0)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(L("install.footer")).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 10, verticalSpacing: 8) {
                field(L("install.host"), TextField(L("install.host.hint"), text: $host))
                field(L("install.port"), TextField("22", text: $port).frame(width: 80))
                field(L("install.user"), TextField("root", text: $user))
                field(L("install.password"), SecureField(L("install.password.hint"), text: $password))
                field(L("install.name"), TextField(L("install.name.hint"), text: $name))
            }
            .textFieldStyle(.roundedBorder)
            .disabled(running)
            if running || (failure != nil && !askingKey) || (!model.installSteps.isEmpty && !askingKey) { progress }
            if let failure { explain(failure) }
            if let problem { ProblemText(notice: problem) }
            if !running {
                DisclosureGroup(L("install.where")) { note(L("install.where.text")) }
                DisclosureGroup(L("install.what")) { note(L("install.what.text")) }
            }
            HStack {
                if let cancel { Button(L("cancel"), action: cancel).keyboardShortcut(.cancelAction).disabled(running) }
                Spacer()
                if running { ProgressView().controlSize(.small) }
                // While a key waits for the person's check, Return must not start anything.
                if !askingKey {
                    Button(L(replacing == nil ? "install.go" : "install.again")) { install(trusting: nil) }
                        .keyboardShortcut(.defaultAction)
                        .disabled(!ready || running)
                }
            }
        }
        // A key and its fingerprint belong to one address, port and user: changing them asks again.
        .onChange(of: host) { forgetKeyQuestion() }
        .onChange(of: port) { forgetKeyQuestion() }
        .onChange(of: user) { forgetKeyQuestion() }
        .onAppear {
            model.clearInstallSteps()
            if let replacing {
                host = replacing.managedHost ?? replacing.exitIPv4 ?? ""
                if let managedPort = replacing.managedPort { port = String(managedPort) }
                if let managedUser = replacing.managedUser, !managedUser.isEmpty { user = managedUser }
                name = replacing.name
            }
        }
    }

    private func field(_ label: String, _ control: some View) -> some View {
        GridRow {
            Text(verbatim: label).gridColumnAlignment(.trailing)
            control
        }
    }

    private func note(_ text: String) -> some View {
        Text(verbatim: text).font(.callout).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var progress: some View {
        ScrollViewReader { reader in
            ScrollView {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(Array(model.installSteps.enumerated()), id: \.offset) { item in
                        Text(verbatim: L10n.progress(item.element)).font(.callout).id(item.offset)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(height: 110)
            .onChange(of: model.installSteps.count) {
                reader.scrollTo(model.installSteps.count - 1)
            }
        }
        .padding(8)
        .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 8))
    }

    @ViewBuilder private func explain(_ failure: InstallFailure) -> some View {
        let text = L10n.problem(failure)
        VStack(alignment: .leading, spacing: 6) {
            Label(text.title, systemImage: "exclamationmark.triangle").foregroundStyle(.red)
            if !text.advice.isEmpty { note(text.advice) }
            if !failure.detail.isEmpty, failure.presentedFingerprint.map({ !failure.detail.contains($0) }) ?? true {
                Text(verbatim: failure.detail).font(.caption.monospaced()).foregroundStyle(.secondary)
                    .lineLimit(6).textSelection(.enabled)
            }
            if let key = failure.presentedHostKey, let fingerprint = failure.presentedFingerprint {
                Text(verbatim: fingerprint).font(.callout.monospaced()).textSelection(.enabled)
                let first = failure.code == "host_key_new"
                note(L(first ? "install.trustFirstKey.footer" : "install.trustNewKey.footer"))
                Button(L(first ? "install.trustFirstKey" : "install.trustNewKey")) { install(trusting: key) }
                    .disabled(!ready || running)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func forgetKeyQuestion() {
        guard askingKey, !running else { return }
        failure = nil
        model.clearInstallSteps()
    }

    private func install(trusting hostKey: String?) {
        running = true
        failure = nil
        problem = nil
        model.clearInstallSteps()
        let request = InstallRequest(
            host: host.trimmingCharacters(in: .whitespaces), port: Int(port) ?? 22,
            user: user.trimmingCharacters(in: .whitespaces), password: password,
            name: name.trimmingCharacters(in: .whitespaces), replacing: replacing?.id, trustedHostKey: hostKey)
        model.route.send(.install(request)) { reply in
            running = false
            switch reply {
            case .profile(let profile):
                password = ""
                added(profile.id)
            case .installFailed(let value): failure = value
            case .failed(let notice): problem = notice
            default: break
            }
        }
    }
}
