import AppKit

/// The route and the servers: the menu behind the toolbar chip and «Server» in the menu bar.
final class ServerMenu: NSObject {
    private unowned let browser: BrowserCoordinator
    private var accepting: String?

    private init(_ browser: BrowserCoordinator) { self.browser = browser }

    /// Keeps the actions' target alive as long as the menu.
    private static var key: UInt8 = 0

    static func popUp(for browser: BrowserCoordinator) {
        let menu = NSMenu()
        fill(menu, for: browser)
        menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
    }

    static func fill(_ menu: NSMenu, for browser: BrowserCoordinator) {
        let target = ServerMenu(browser)
        menu.removeAllItems()
        menu.autoenablesItems = false
        target.addStatus(to: menu)
        menu.addItem(.separator())
        // The profiles: «Напрямую» first, then those going out through a server.
        let profiles = browser.model.profiles.filter(\.direct) + browser.model.serverProfiles
        for profile in profiles {
            let item = target.item(
                "\(browser.model.flag(profile)) \(browser.model.title(profile))", #selector(use(_:)))
            item.representedObject = profile.id
            item.state = profile.id == browser.session.profile ? .on : .off
            menu.addItem(item)
        }
        menu.addItem(.separator())
        if browser.profile?.direct == false {
            menu.addItem(target.item(L("menu.changeServer"), #selector(changeServer)))
        }
        menu.addItem(target.item(L("menu.addServer"), #selector(add)))
        menu.addItem(target.item(L("menu.servers"), #selector(servers)))
        menu.addItem(.separator())
        menu.addItem(target.item(L("menu.check"), #selector(check)))
        menu.addItem(target.item(L("menu.leakTest"), #selector(leakTest)))
        menu.addItem(target.item(L("menu.log"), #selector(log)))
        objc_setAssociatedObject(menu, &key, target, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
    }

    private func addStatus(to menu: NSMenu) {
        let snapshot = browser.model.snapshot
        var lines = [browser.profileName]
        if let country = browser.profile.flatMap(browser.model.countryLine) { lines.append(country) }
        switch snapshot.status {
        case .direct: lines.append(L("menu.status.direct"))
        case .verified(let ip): lines.append(L("menu.status.verified", ip))
        case .starting: lines.append(L("chip.hint.waiting"))
        case .reconnecting(let issue):
            lines.append(snapshot.offline ? L("chip.hint.offline") : L10n.issue(issue))
            if let ip = snapshot.admittedExit { lines.append(L("menu.status.lastVerified", ip)) }
        case .mismatch(let expected, let seen):
            lines.append(L("mismatch.detail", seen, expected))
            accepting = seen
        case .failed(let notice): lines.append(notice.text)
        case .idle: lines.append(L("chip.noServer"))
        }
        let measured = lines.count
        if !snapshot.proof.isEmpty { lines.append(snapshot.proof) }
        // What the profile is, where sites see it and why it waits: read as text, not as a greyed-out command (review
        // regression test: 2.2:1 against 8.9:1 of the copy command). Only the measured times stay secondary.
        for (n, line) in lines.enumerated() where !line.isEmpty {
            let item = NSMenuItem(title: line, action: nil, keyEquivalent: "")
            item.attributedTitle = NSAttributedString(
                string: Self.wrapped(line),
                attributes: [.font: NSFont.menuFont(ofSize: 0),
                             .foregroundColor: n < measured ? NSColor.labelColor : NSColor.secondaryLabelColor])
            item.isEnabled = false
            menu.addItem(item)
        }
        if browser.profile?.direct != true, let ip = snapshot.admittedExit ?? browser.profile?.exitIPv4 {
            let copy = item(L("menu.copyExit", ip), #selector(copyExit(_:)))
            copy.representedObject = ip
            menu.addItem(copy)
        }
        if accepting != nil { menu.addItem(item(L("mismatch.accept") + "…", #selector(accept))) }
    }

    /// An explanation broken between words, so that a long one does not stretch the menu across the screen.
    private static func wrapped(_ text: String, columns: Int = 56) -> String {
        text.split(separator: " ").reduce(into: [""]) { lines, word in
            let last = lines[lines.count - 1]
            if last.isEmpty {
                lines[lines.count - 1] = String(word)
            } else if last.count + 1 + word.count > columns {
                lines.append(String(word))
            } else {
                lines[lines.count - 1] = "\(last) \(word)"
            }
        }.joined(separator: "\n")
    }

    private func item(_ title: String, _ action: Selector) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        return item
    }

    @objc private func use(_ sender: NSMenuItem) {
        if let id = sender.representedObject as? UUID { browser.switchProfile(id) }
    }

    @objc private func copyExit(_ sender: NSMenuItem) {
        guard let ip = sender.representedObject as? String else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(ip, forType: .string)
    }

    @objc private func add() { browser.showAdd(key: "") }
    @objc private func changeServer() { browser.showServerPicker() }
    @objc private func servers() { browser.showServers() }
    @objc private func check() { browser.checkRoute() }
    @objc private func leakTest() { browser.openLeakTest() }
    @objc private func log() { browser.showLog() }

    @objc private func accept() {
        if let accepting { browser.acceptExit(accepting) }
    }
}
