import AppKit
import SwiftUI

/// One IPSurf sheet at a time, on the front browser window (or its own window without one).
final class SheetPresenter: NSObject, NSWindowDelegate {
    private var panel: NSWindow?

    var isShowing: Bool { panel != nil }

    func show<Content: View>(@ViewBuilder _ content: (@escaping () -> Void) -> Content) {
        dismiss()
        let window = NSWindow(contentRect: .zero, styleMask: [.titled, .closable], backing: .buffered, defer: true)
        let controller = NSHostingController(rootView: content({ [weak self] in self?.dismiss() }))
        controller.sizingOptions = [.preferredContentSize]
        window.contentViewController = controller
        window.title = "IPSurf for Mac"
        window.isReleasedWhenClosed = false
        window.delegate = self
        panel = window
        NSApp.activate(ignoringOtherApps: true)
        if let parent = Self.browserWindow(excluding: window) {
            parent.beginSheet(window)
        } else {
            window.center()
            window.makeKeyAndOrderFront(nil)
        }
    }

    func dismiss() {
        guard let window = panel else { return }
        panel = nil
        window.delegate = nil
        if let parent = window.sheetParent {
            parent.endSheet(window)
        }
        window.orderOut(nil)
    }

    func windowWillClose(_ notification: Notification) {
        panel = nil
    }

    /// The window a sheet belongs to: the front browser window.
    static func browserWindow(excluding own: NSWindow? = nil) -> NSWindow? {
        let candidates = [NSApp.mainWindow, NSApp.keyWindow].compactMap { $0 } + NSApp.orderedWindows
        return candidates.first {
            $0 !== own && $0.isVisible && !$0.isSheet && $0.styleMask.contains(.titled) && $0.sheetParent == nil
                && !($0 is NSPanel)
        }
    }
}

/// A short remark that must not be missed.
struct Banner: View {
    let text: String
    let systemImage: String

    var body: some View {
        Label {
            Text(verbatim: text).fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: systemImage)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.orange.opacity(0.15), in: RoundedRectangle(cornerRadius: 8))
    }
}

/// Standard alerts for small questions.
enum Ask {
    /// A question is a sheet of whatever is in front, the browser window or the sheet already open
    /// on it, so that it reads as part of the app rather than as another window. Without a window it
    /// stands alone.
    private static func front() -> NSWindow? {
        guard var parent = SheetPresenter.browserWindow() else { return nil }
        while let sheet = parent.attachedSheet { parent = sheet }
        return parent
    }

    /// A question is awaited, never answered in a modal loop nested inside the action that asked: from a
    /// button of a sheet's list AppKit then left the alert's own button undrawn (the device list's «Revoke»
    /// asked a question that showed only «Cancel», 05.12.2026).
    @MainActor
    private static func answer(_ alert: NSAlert) async -> NSApplication.ModalResponse {
        guard let parent = front() else { return alert.runModal() }
        return await alert.beginSheetModal(for: parent)
    }

    @MainActor
    static func confirm(_ title: String, _ detail: String, action: String, destructive: Bool = false) async -> Bool {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = detail
        let button = alert.addButton(withTitle: action)
        button.hasDestructiveAction = destructive
        alert.addButton(withTitle: L("cancel"))
        return await answer(alert) == .alertFirstButtonReturn
    }

    @MainActor
    static func name(_ title: String, _ detail: String, value: String, action: String) async -> String? {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = detail
        let field = NSTextField(string: value)
        field.frame = NSRect(x: 0, y: 0, width: 280, height: 24)
        alert.accessoryView = field
        alert.addButton(withTitle: action)
        alert.addButton(withTitle: L("cancel"))
        alert.window.initialFirstResponder = field
        guard await answer(alert) == .alertFirstButtonReturn else { return nil }
        return field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// A change of the network filter that breaks other programs' open connections: «Later», the default,
    /// changes nothing.
    @MainActor
    static func aboutConnections() async -> Bool {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = L("filter.connections.title")
        alert.informativeText = L("filter.connections.detail")
        alert.addButton(withTitle: L("filter.connections.later"))
        alert.addButton(withTitle: L("filter.connections.now")).hasDestructiveAction = true
        return await answer(alert) == .alertSecondButtonReturn
    }

    /// A message waits until it is read: some paths tell and then end the app. It is only shown from
    /// callbacks and failures, never from inside a button's action.
    static func tell(_ title: String, _ detail: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = detail
        guard let parent = front() else {
            _ = alert.runModal()
            return
        }
        alert.beginSheetModal(for: parent) { NSApp.stopModal(withCode: $0) }
        _ = NSApp.runModal(for: alert.window)
    }
}
