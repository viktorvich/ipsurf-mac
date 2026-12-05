import AppKit
import CoreImage.CIFilterBuiltins
import SwiftUI

/// A server's access key as text and as a QR code, for IPSurf on another device.
struct ShareView: View {
    @ObservedObject var model: AppModel
    let profile: ProfileSummary
    /// A key just made for a new device; without one the profile's own key is shown.
    let key: String?
    let done: () -> Void
    @State private var text = ""
    @State private var problem: Notice?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(L("share.title", model.title(profile))).font(.title3.bold())
            Text(L("share.footer")).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if let code = Self.code(text) {
                Image(nsImage: code).interpolation(.none).resizable().scaledToFit()
                    .frame(width: 280, height: 280).padding(10).background(.white)
                    .frame(maxWidth: .infinity)
                    .accessibilityLabel(L("share.code"))
            }
            Text(verbatim: text).font(.caption.monospaced()).lineLimit(4).truncationMode(.middle)
                .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
            if let problem { ProblemText(notice: problem) }
            HStack {
                Button(L("share.copy")) { Pasteboard.copySecret(text) }.disabled(text.isEmpty)
                Spacer()
                Button(L("done"), action: done).keyboardShortcut(.defaultAction)
            }
        }
        .onAppear {
            if let key {
                text = key
                return
            }
            model.route.send(.accessKey(profile.id)) { reply in
                switch reply {
                case .text(let value): text = value
                case .failed(let notice): problem = notice
                default: break
                }
            }
        }
    }

    private static func code(_ text: String) -> NSImage? {
        guard !text.isEmpty else { return nil }
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 6, y: 6)) else { return nil }
        let representation = NSCIImageRep(ciImage: output)
        let image = NSImage(size: representation.size)
        image.addRepresentation(representation)
        return image
    }
}

/// The devices that may use a server this Mac installed.
struct DevicesView: View {
    @ObservedObject var model: AppModel
    let profile: ProfileSummary
    let showKey: (String) -> Void
    /// This Mac's own access was revoked.
    let revokedSelf: () -> Void
    let done: () -> Void
    @State private var devices: [String]?
    @State private var busy = false
    @State private var failure: InstallFailure?
    @State private var problem: Notice?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(L("devices.title", model.title(profile))).font(.title3.bold())
            if let devices {
                List(devices, id: \.self) { device in
                    HStack {
                        Text(verbatim: device)
                        if device == profile.managedDevice {
                            Text(L("devices.thisMac")).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button(L("devices.revoke")) { revoke(device) }.disabled(busy)
                    }
                }
                .frame(height: 180)
            }
            if busy { ProgressRow(text: L("devices.asking")) }
            if let failure {
                let text = L10n.problem(failure)
                Label(text.title, systemImage: "exclamationmark.triangle").foregroundStyle(.red)
                Text(verbatim: text.advice).font(.callout).fixedSize(horizontal: false, vertical: true)
            }
            if let problem { ProblemText(notice: problem) }
            HStack {
                Button(L("devices.add")) { add() }.disabled(busy || devices == nil)
                Spacer()
                Button(L("done"), action: done).keyboardShortcut(.defaultAction)
            }
        }
        .onAppear(perform: load)
    }

    private func load() {
        ask(.devices(profile.id)) { reply in
            if case .devices(let value) = reply { devices = value }
        }
    }

    private func add() {
        Task { @MainActor in
            guard
                let name = await Ask.name(
                    L("devices.add.title"), L("devices.add.detail"), value: "", action: L("devices.add.action")),
                !name.isEmpty
            else { return }
            let device = DeviceName.make(name)
            failure = nil
            problem = nil
            guard !device.isEmpty else {
                problem = Notice("devices.badName")
                return
            }
            guard devices?.contains(device) != true else {
                problem = Notice("devices.duplicate")
                return
            }
            ask(.addDevice(profile.id, name: device)) { reply in
                if case .text(let key) = reply { showKey(key) }
            }
        }
    }

    private func revoke(_ device: String) {
        let own = device == profile.managedDevice
        Task { @MainActor in
            guard
                await Ask.confirm(
                    L(own ? "devices.revokeSelf.title" : "devices.revoke.title", device),
                    L(own ? "devices.revokeSelf.detail" : "devices.revoke.detail"),
                    action: L("devices.revoke"), destructive: true)
            else { return }
            ask(.revokeDevice(profile.id, name: device)) { reply in
                guard case .done = reply else { return }
                if own { revokedSelf() } else { load() }
            }
        }
    }

    private func ask(_ request: RouteRequest, _ handle: @escaping (RouteReply) -> Void) {
        busy = true
        failure = nil
        problem = nil
        model.route.send(request) { reply in
            busy = false
            switch reply {
            case .installFailed(let value) where value.code == "device_exists": problem = Notice("devices.duplicate")
            case .installFailed(let value): failure = value
            case .failed(let notice): problem = notice
            default: handle(reply)
            }
        }
    }
}

/// A device's name on the server: lowercase letters, digits and hyphens, 32 at most.
enum DeviceName {
    static func make(_ text: String) -> String {
        let mapped = text.lowercased().map { character -> Character in
            ("a"..."z").contains(character) || ("0"..."9").contains(character) ? character : "-"
        }
        let trimmed = String(mapped).split(separator: "-", omittingEmptySubsequences: true).joined(separator: "-")
        return String(trimmed.prefix(32)).trimmingCharacters(in: CharacterSet(charactersIn: "-"))
    }
}

enum Pasteboard {
    /// A text that carries credentials: clipboard history tools are asked not to keep it.
    static func copySecret(_ text: String) {
        let board = NSPasteboard.general
        board.clearContents()
        board.setString(text, forType: .string)
        board.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"))
    }
}
