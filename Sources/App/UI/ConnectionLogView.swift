import AppKit
import SwiftUI

/// What the route did: network changes, restarts and exit checks.
struct ConnectionLogView: View {
    @ObservedObject var model: AppModel
    let done: () -> Void
    @State private var text = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(L("log.title")).font(.title3.bold())
            ScrollViewReader { reader in
                ScrollView {
                    Text(verbatim: text.isEmpty ? L("log.empty") : text)
                        .font(.caption.monospaced())
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Color.clear.frame(height: 1).id("end")
                }
                .onChange(of: text) { reader.scrollTo("end") }
            }
            .frame(width: 640, height: 320)
            .padding(8)
            .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 8))
            HStack {
                Button(L("log.copy")) {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(text, forType: .string)
                }
                .disabled(text.isEmpty)
                Button(L("log.clear")) { model.route.send(.clearLog) { _ in load() } }
                Spacer()
                Button(L("done"), action: done).keyboardShortcut(.defaultAction)
            }
        }
        .onAppear(perform: load)
    }

    private func load() {
        model.route.send(.connectionLog) { reply in
            if case .text(let value) = reply { text = value }
        }
    }
}
