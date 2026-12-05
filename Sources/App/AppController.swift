import AppKit
import Combine
import SwiftUI

/// The app's life: prepare (filter, server, route, proof), then browse until quit.
final class AppController: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private let options: LaunchOptions
    private let model = AppModel(route: RouteClient())
    private var browser: BrowserCoordinator?
    private var session: BrowserSession?
    private var window: NSWindow?
    private var flow: LaunchFlow?
    /// Access keys opened as links (ipbrowser://) that the browser still has to offer, and web
    /// addresses other apps asked to open before the browser was up.
    private var pendingKeys: [String] = []
    private var pendingPages: [URL] = []
    private var steps: Any?

    init(options: LaunchOptions) {
        self.options = options
    }

    func run(argc: Int32, argv: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>) {
        MainMenu.installPreparing()
        if let forget = options.forget { BrowserData.remove(forget) }
        if options.uninstallFilter {
            uninstall()
            return
        }
        guard let session = prepare() else { return }
        let browser = BrowserCoordinator(model: model, session: session, pendingKeys: pendingKeys, pendingPages: pendingPages)
        pendingKeys = []
        pendingPages = []
        self.browser = browser
        browser.run(argc: argc, argv: argv)
    }

    /// Runs the application until the launch flow has a session to browse with.
    private func prepare() -> BrowserSession? {
        let flow = MainActor.assumeIsolated {
            LaunchFlow(model: model, chosen: options.profile, protectionLost: options.protectionLost)
        }
        self.flow = flow
        // The window appears when something needs the person, or when preparing takes a moment.
        // @Published sends a step before it stores it: act once it is stored, or a window made
        // here would keep showing the step before it.
        steps = MainActor.assumeIsolated {
            flow.$step.sink { [weak self] step in
                DispatchQueue.main.async { self?.follow(step) }
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in self?.showLaunch() }
        Task { @MainActor in
            session = await flow.run()
            Self.stopLoop()
        }
        NSApp.run()
        steps = nil
        window?.delegate = nil
        window?.orderOut(nil)
        window = nil
        MainActor.assumeIsolated {
            if !flow.offeredKey.isEmpty { pendingKeys.append(flow.offeredKey) }
        }
        self.flow = nil
        return session
    }

    private func follow(_ step: LaunchFlow.Step) {
        switch step {
        case .filter(.awaitingApproval), .filter(.awaitingPermission), .connections, .addServer, .confirmingExit, .failed:
            showLaunch()
        default: break
        }
        // The window takes its content's size; it stays in the middle of the screen.
        DispatchQueue.main.async { [weak self] in self?.window?.center() }
    }

    private func showLaunch() {
        guard window == nil, session == nil, let flow else { return }
        let view = MainActor.assumeIsolated { LaunchView(flow: flow, model: model, quit: { NSApp.terminate(nil) }) }
        let controller = NSHostingController(rootView: view)
        controller.sizingOptions = [.preferredContentSize]
        let new = NSWindow(contentViewController: controller)
        new.styleMask = [.titled, .closable, .miniaturizable]
        new.title = "IPSurf for Mac"
        new.isReleasedWhenClosed = false
        new.delegate = self
        new.setContentSize(controller.sizeThatFits(in: NSSize(width: 540, height: 2000)))
        new.center()
        new.makeKeyAndOrderFront(nil)
        window = new
        NSApp.activate()
    }

    /// Removing the network filter, then the app ends.
    private func uninstall() {
        // A restart of the Mac while this still runs must not reopen the app: that launch would install the filter again.
        NSApp.disableRelaunchOnLogin()
        let filter = FilterInstaller()
        // The browser asked already when it started this removal.
        let agreed = options.connectionsAgreed
        filter.agree = {
            if agreed { return true }
            return await Ask.aboutConnections()
        }
        Task { @MainActor in
            do {
                try await filter.uninstall()
                Ask.tell(L("uninstall.done"), L("uninstall.done.detail"))
            } catch let notice as Notice where notice.key == "filter.later" {
                // «Later»: nothing was changed.
            } catch {
                Ask.tell(L("uninstall.failed"), error.localizedDescription)
            }
            Self.stopLoop()
        }
        NSApp.run()
    }

    private static func stopLoop() {
        NSApp.stop(nil)
        if let wake = NSEvent.otherEvent(
            with: .applicationDefined, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
            subtype: 0, data1: 0, data2: 0)
        {
            NSApp.postEvent(wake, atStart: true)
        }
    }

    // MARK: delegate

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply { .terminateNow }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if let browser {
            if !hasVisibleWindows { browser.reopen() }
            return false
        }
        window?.makeKeyAndOrderFront(nil)
        return false
    }

    /// An access key clicked as a link (ipbrowser://), or a web address another app opens here (as
    /// the default browser or by «Open With»).
    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls {
            switch url.scheme?.lowercased() {
            case "ipbrowser":
                if let browser {
                    browser.showAdd(key: url.absoluteString)
                } else if let flow {
                    MainActor.assumeIsolated { flow.offer(url.absoluteString) }
                    window?.makeKeyAndOrderFront(nil)
                } else {
                    pendingKeys.append(url.absoluteString)
                }
            case "http", "https":
                if let browser {
                    browser.open(url)
                } else {
                    pendingPages.append(url)
                    window?.makeKeyAndOrderFront(nil)
                }
            default:
                break
            }
        }
    }

    func windowWillClose(_ notification: Notification) {
        if session == nil { NSApp.terminate(nil) }
    }
}
