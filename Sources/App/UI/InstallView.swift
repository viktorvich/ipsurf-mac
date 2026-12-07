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
    @Binding var running: Bool
    @State private var advanced = false
    @State private var completed: UUID?
    @State private var completedWarnings: [InstallProgress.Kind] = []
    @State private var failure: InstallFailure?
    @State private var problem: Notice?

    /// The server showed a key IPSurf does not know yet: only the person's explicit confirmation goes on.
    private var askingKey: Bool { failure?.presentedHostKey != nil }

    private var ready: Bool {
        !host.trimmingCharacters(in: .whitespaces).isEmpty && !user.trimmingCharacters(in: .whitespaces).isEmpty && !password.isEmpty
            && (1...65535).contains(Int(port) ?? 0)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let completed {
                Label(L("install.saved"), systemImage: "checkmark.circle").font(.headline)
                warnings(completedWarnings)
                HStack {
                    Spacer()
                    Button(L("install.continue")) {
                        running = false
                        added(completed)
                    }
                    .keyboardShortcut(.defaultAction)
                }
            } else {
                form
                if running { currentStep }
                if let failure { explain(failure) }
                if let problem { ProblemText(notice: problem) }
                if !askingKey {
                    warnings(warningEvents)
                    if !running, !model.installSteps.isEmpty { diagnostics }
                }
                actions
            }
        }
        .interactiveDismissDisabled(running || completed != nil)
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

    private var form: some View {
        VStack(alignment: .leading, spacing: 10) {
            note(L("install.footer"))
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 10, verticalSpacing: 8) {
                field(L("install.host"), TextField(L("install.host.hint"), text: $host))
                field(L("install.password"), SecureField(L("install.password.hint"), text: $password))
            }
            DisclosureGroup(L("install.advanced"), isExpanded: $advanced) {
                Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 10, verticalSpacing: 8) {
                    field(L("install.user"), TextField("root", text: $user))
                    field(L("install.port"), TextField("22", text: $port))
                    field(L("install.name"), TextField(L("install.name.hint"), text: $name))
                }
                .padding(.top, 6)
            }
        }
        .textFieldStyle(.roundedBorder)
        .disabled(running)
    }

    private var actions: some View {
        HStack {
            if let cancel { Button(L("cancel"), action: cancel).keyboardShortcut(.cancelAction).disabled(running) }
            Spacer()
            if !askingKey, !running {
                Button(L(replacing == nil ? "install.go" : "install.again")) { install(trusting: nil) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!ready)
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

    private var currentStep: some View {
        let current = model.installSteps.last { event in
            if case .warning = event { return false }
            return true
        }
        return HStack(spacing: 8) {
            ProgressView().controlSize(.small)
            Text(verbatim: current.map(L10n.progress) ?? L("install.starting"))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var warningEvents: [InstallProgress.Kind] {
        model.installSteps.filter { event in
            if case .warning = event { return true }
            return false
        }
    }

    @ViewBuilder private func warnings(_ events: [InstallProgress.Kind]) -> some View {
        ForEach(Array(events.enumerated()), id: \.offset) { _, event in
            if case .warning(_, let detail) = event {
                VStack(alignment: .leading, spacing: 4) {
                    Label(L10n.progress(event), systemImage: "exclamationmark.triangle")
                    if let detail { diagnosticLine(detail) }
                }
                .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var diagnostics: some View {
        DisclosureGroup(L("install.diagnostics")) {
            ScrollView {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(Array(model.installSteps.enumerated()), id: \.offset) { _, event in
                        if case .step(let number, let total, _) = event {
                            diagnosticLine("\(number)/\(total)  \(L10n.progress(event))")
                        } else {
                            diagnosticLine(L10n.progress(event))
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(height: 110)
        }
    }

    private func diagnosticLine(_ text: String) -> some View {
        Text(verbatim: text).font(.caption.monospaced()).foregroundStyle(.secondary)
            .lineLimit(4).textSelection(.enabled)
    }

    @ViewBuilder private func explain(_ failure: InstallFailure) -> some View {
        let text = L10n.problem(failure)
        VStack(alignment: .leading, spacing: 6) {
            Label(text.title, systemImage: "exclamationmark.triangle").foregroundStyle(.red)
            if !text.advice.isEmpty { note(text.advice) }
            if !failure.detail.isEmpty, failure.presentedFingerprint.map({ !failure.detail.contains($0) }) ?? true {
                diagnosticLine(failure.detail)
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
            case .installed(let profile, let warnings):
                password = ""
                if warnings.isEmpty {
                    added(profile.id)
                } else {
                    completedWarnings = warnings
                    completed = profile.id
                    running = true
                }
            case .installFailed(let value): failure = value
            case .failed(let notice): problem = notice
            default: problem = Notice("problem.other.title")
            }
        }
    }
}
