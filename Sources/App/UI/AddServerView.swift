import AppKit
import CoreImage
import SwiftUI
import UniformTypeIdentifiers

/// Add a server: by an access key (text or QR code), or by installing IPSurf's server part on the
/// person's own server over SSH.
struct AddServerView: View {
    enum Way: Hashable { case key, install }

    @ObservedObject var model: AppModel
    /// Reinstalling this profile's server: the profile keeps its identity and browser data.
    let replacing: ProfileSummary?
    let initialKey: String
    let added: (UUID) -> Void
    let cancel: (() -> Void)?
    @State private var selectedWay: Way?
    @State private var installing = false

    private var way: Way { selectedWay ?? (initialKey.isEmpty ? .install : .key) }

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
                KeyImportView(model: model, initialKey: initialKey, added: added, cancel: cancel)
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
    let cancel: (() -> Void)?
    @State private var text = ""
    @State private var preview: KeyPreview?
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
            if let problem { ProblemText(notice: problem) }
            HStack {
                if let cancel { Button(L("cancel"), action: cancel).keyboardShortcut(.cancelAction) }
                Spacer()
                if adding { ProgressView().controlSize(.small) }
                if let existing = preview?.existing {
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
            preview = nil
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
                Text(verbatim: preview.kinds.joined(separator: " + "))
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 8))
    }

    private func check() {
        let wanted = key
        guard !wanted.isEmpty else {
            preview = nil
            problem = nil
            return
        }
        model.route.send(.previewKey(wanted)) { reply in
            guard wanted == key else { return }
            switch reply {
            case .keyPreview(let value):
                preview = value
                problem = nil
            case .failed(let notice):
                preview = nil
                problem = notice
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
            preview = nil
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
