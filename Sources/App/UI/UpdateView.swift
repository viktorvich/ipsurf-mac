import SwiftUI

/// «Доступно обновление»: what the new IPSurf brings, its download through the server and «Установить и перезапустить».
struct UpdateView: View {
    @ObservedObject var model: AppModel
    let install: () -> Void
    let close: () -> Void
    @State private var askDeviceWay = false

    private var status: UpdateStatus { model.update }
    private var current: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "" }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 48, height: 48)
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: status.offer.map { L("update.available", $0.version) } ?? L("update.title")).font(.headline)
                    Text(verbatim: L("update.current", current)).font(.subheadline).foregroundStyle(.secondary)
                }
            }
            if let offer = status.offer {
                ScrollView {
                    Text(verbatim: L10n.isRussian ? offer.notesRU : offer.notesEN)
                        .frame(maxWidth: .infinity, alignment: .leading).fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxHeight: 180)
            } else if status.checking {
                ProgressView().controlSize(.small)
            } else if status.problem == nil {
                Text(verbatim: L("update.newest")).foregroundStyle(.secondary)
            }
            if let fraction = status.fraction {
                ProgressView(value: fraction) { Text(verbatim: L("update.downloading", Int(fraction * 100))) }
            }
            if let problem = status.problem {
                Banner(text: problem.detail.isEmpty ? problem.text : problem.text + " (" + problem.detail + ")", systemImage: "exclamationmark.triangle")
            }
            Text(verbatim: L("update.how")).font(.footnote).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Button(L("update.later"), action: close).keyboardShortcut(.cancelAction)
                Spacer()
                if status.offer == nil {
                    Button(L("update.check")) { check(deviceWay: false) }.disabled(status.checking)
                } else if status.package != nil {
                    Button(L("update.install"), action: install).keyboardShortcut(.defaultAction)
                } else {
                    Button(status.offer.map { L("update.download", sizeText($0.size)) } ?? "") { download(deviceWay: false) }
                        .keyboardShortcut(.defaultAction).disabled(status.fraction != nil)
                }
            }
        }
        .padding(20)
        .frame(width: 460)
        .confirmationDialog(L("update.deviceWay.title"), isPresented: $askDeviceWay, titleVisibility: .visible) {
            Button(L("update.deviceWay")) {
                if status.offer == nil { check(deviceWay: true) } else { download(deviceWay: true) }
            }
            Button(L("cancel"), role: .cancel) {}
        } message: {
            Text(verbatim: L("update.deviceWay.detail"))
        }
        .onAppear { if status.offer == nil && !status.checking { check(deviceWay: false) } }
    }

    private func sizeText(_ bytes: Int) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
    }

    /// Without a verified server exit the route service answers `update.noExit`: the person may agree to this Mac's way.
    private func check(deviceWay: Bool) {
        Task { @MainActor in
            if case .failed(let notice) = await model.route.ask(.checkUpdate(deviceWay: deviceWay)), notice.key == "update.noExit" {
                askDeviceWay = true
            }
        }
    }

    private func download(deviceWay: Bool) {
        Task { @MainActor in
            if case .failed(let notice) = await model.route.ask(.downloadUpdate(deviceWay: deviceWay)), notice.key == "update.noExit" {
                askDeviceWay = true
            }
        }
    }
}
