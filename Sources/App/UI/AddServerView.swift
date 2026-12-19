import AppKit
import CoreImage
import SwiftUI
import UniformTypeIdentifiers

/// Add a server: by an access key, a list of servers or a subscription link (text or QR code), or by installing
/// IPSurf's server part on the person's own server over SSH.
struct AddServerView: View {
    enum Way: Hashable { case key, install }

    @ObservedObject var model: AppModel
    /// Reinstalling this profile's server: the profile keeps its identity and browser data.
    let replacing: ProfileSummary?
    let initialKey: String
    /// Open on «key or subscription» (the menu's «Add a key or subscription»), not on installing a server.
    var keyFirst = false
    let added: (UUID) -> Void
    /// A subscription was added (its servers are in the catalog).
    var addedSource: ((SourceSummary) -> Void)? = nil
    let cancel: (() -> Void)?
    @State private var selectedWay: Way?
    @State private var installing = false

    private var way: Way { selectedWay ?? (initialKey.isEmpty && !keyFirst ? .install : .key) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if replacing == nil {
                Picker(L("add.title"), selection: Binding(get: { way }, set: { selectedWay = $0 })) {
                    Text(L("add.install")).tag(Way.install)
                    Text(L("add.key")).tag(Way.key)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .disabled(installing)
            }
            if replacing == nil, way == .key {
                KeyImportView(model: model, initialKey: initialKey, added: added, addedSource: addedSource, cancel: cancel)
            } else {
                InstallView(model: model, replacing: replacing, added: added, cancel: cancel, running: $installing)
            }
        }
    }
}

private struct KeyImportView: View {
    @ObservedObject var model: AppModel
    let initialKey: String
    let added: (UUID) -> Void
    let addedSource: ((SourceSummary) -> Void)?
    let cancel: (() -> Void)?
    @State private var text = ""
    @State private var found: ImportPreview?
    private var preview: KeyPreview? { found?.key }
    @State private var problem: Notice?
    @State private var adding = false
    @FocusState private var typing: Bool

    private var key: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(L("import.footer")).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            // The key holds the server's passwords: it is shown as dots, and the preview says
            // which server it is.
            SecureField(L("import.field"), text: $text)
                .textFieldStyle(.roundedBorder)
                .focused($typing)
            HStack {
                Button(L("import.paste")) { paste() }
                Button(L("import.image")) { chooseImage() }
                Spacer()
                if !text.isEmpty { Button(L("import.clear")) { text = "" } }
            }
            if let preview { summary(preview) }
            if let list = found?.list { choices(list) }
            if let host = found?.subscription { subscription(host) }
            if let problem { ProblemText(notice: problem) }
            HStack {
                if let cancel { Button(L("cancel"), action: cancel).keyboardShortcut(.cancelAction) }
                Spacer()
                if adding { ProgressView().controlSize(.small) }
                if found?.subscription != nil {
                    Button(L("sub.add")) { addSubscription(deviceWay: false) }.keyboardShortcut(.defaultAction).disabled(adding)
                } else if found?.list != nil {
                    EmptyView()
                } else if let existing = preview?.existing {
                    Button(L("import.addAsNew")) { add(update: nil) }.disabled(adding)
                    Button(L("import.update", model.title(existing))) { add(update: existing.id) }
                        .keyboardShortcut(.defaultAction).disabled(adding)
                } else {
                    Button(L("import.add")) { add(update: nil) }.keyboardShortcut(.defaultAction).disabled(preview == nil || adding)
                }
            }
        }
        .onAppear {
            text = initialKey
            typing = true
            check()
        }
        .onChange(of: text) {
            // The buttons speak of the key in the field, never of the one before it.
            found = nil
            problem = nil
            check()
        }
    }

    private func summary(_ preview: KeyPreview) -> some View {
        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 12, verticalSpacing: 4) {
            GridRow {
                Text(L("import.server")).foregroundStyle(.secondary)
                Text(verbatim: preview.name.isEmpty ? L("profile.unnamed") : preview.name)
            }
            GridRow {
                Text(L("import.exit")).foregroundStyle(.secondary)
                Text(verbatim: preview.exitIPv4 ?? L("import.exitFirstCheck"))
            }
            GridRow {
                Text(L("import.ways")).foregroundStyle(.secondary)
                Text(verbatim: (preview.doors.isEmpty ? preview.kinds : preview.doors).joined(separator: " + "))
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 8))
    }

    /// The servers of a pasted list (a Clash/Stash profile, Base64, links): each can become a profile.
    private func choices(_ list: [ImportPreview.Choice]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(L("import.list", list.count)).font(.callout).foregroundStyle(.secondary)
            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(list, id: \.host) { choice in
                        HStack {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(verbatim: choice.name)
                                Text(verbatim: choice.doors.joined(separator: " + ")).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button(L("import.add")) { addChoice(choice.host) }.disabled(adding)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 180)
        }
        .padding(10)
        .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 8))
    }

    private func subscription(_ host: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 12, verticalSpacing: 4) {
                GridRow {
                    Text(L("sub.one")).foregroundStyle(.secondary)
                    Text(verbatim: host)
                }
            }
            Text(L("sub.how")).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 8))
    }

    private func check() {
        let wanted = key
        guard !wanted.isEmpty else {
            found = nil
            problem = nil
            return
        }
        model.route.send(.previewImport(wanted)) { reply in
            guard wanted == key else { return }
            switch reply {
            case .importPreview(let value):
                found = value
                problem = nil
            case .failed(let notice):
                found = nil
                problem = notice
            default: break
            }
        }
    }

    private func addChoice(_ host: String) {
        adding = true
        model.route.send(.addChoice(key, host: host)) { reply in
            adding = false
            switch reply {
            case .profile(let profile):
                text = ""
                added(profile.id)
            case .failed(let notice): problem = notice
            default: break
            }
        }
    }

    /// Through the running profile's proven exit; with none (the first server), this Mac's own way only after the
    /// person agreed.
    private func addSubscription(deviceWay: Bool) {
        adding = true
        problem = nil
        model.route.send(.addSubscription(key, deviceWay: deviceWay)) { reply in
            adding = false
            switch reply {
            case .source(let source):
                text = ""
                if let addedSource {
                    addedSource(source)
                } else {
                    Ask.tell(L("sub.added.title", source.name), L("sub.added.detail"))
                }
            case .failed(let why) where why.key == "sub.noExit" && !deviceWay:
                Task { @MainActor in
                    if await Ask.confirm(L("sub.deviceWay.title"), L("sub.deviceWay.detail"), action: L("sub.deviceWay")) {
                        addSubscription(deviceWay: true)
                    }
                }
            case .failed(let notice): problem = notice
            default: break
            }
        }
    }

    private func add(update: UUID?) {
        adding = true
        model.route.send(.addKey(key, update: update)) { reply in
            adding = false
            switch reply {
            case .profile(let profile):
                text = ""
                added(profile.id)
            case .failed(let notice): problem = notice
            default: break
            }
        }
    }

    private func paste() {
        let board = NSPasteboard.general
        if let string = board.string(forType: .string), !string.isEmpty {
            text = string
        } else if let data = board.data(forType: .png) ?? board.data(forType: .tiff), let image = CIImage(data: data) {
            read(image)
        }
    }

    private func chooseImage() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.message = L("import.image.message")
        let chosen: (NSApplication.ModalResponse) -> Void = { response in
            guard response == .OK, let url = panel.url, let image = CIImage(contentsOf: url) else { return }
            read(image)
        }
        if let window = NSApp.keyWindow {
            panel.beginSheetModal(for: window, completionHandler: chosen)
        } else {
            chosen(panel.runModal())
        }
    }

    private func read(_ image: CIImage) {
        let detector = CIDetector(ofType: CIDetectorTypeQRCode, context: nil, options: [CIDetectorAccuracy: CIDetectorAccuracyHigh])
        if let message = detector?.features(in: image).compactMap({ ($0 as? CIQRCodeFeature)?.messageString }).first {
            text = message
        } else {
            found = nil
            problem = Notice("import.noCode")
        }
    }
}

struct ProblemText: View {
    let notice: Notice

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Label(notice.text, systemImage: "exclamationmark.triangle").foregroundStyle(.red)
            if !notice.detail.isEmpty {
                Text(verbatim: notice.detail).font(.caption.monospaced()).foregroundStyle(.secondary)
            }
        }
        .textSelection(.enabled)
        .fixedSize(horizontal: false, vertical: true)
    }
}
