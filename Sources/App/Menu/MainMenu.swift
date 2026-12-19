import AppKit

/// The menu bar. Browser commands go to the front window as Chromium's own commands
/// (`commandDispatch:` with the command's number), which also keeps them enabled or not.
final class MainMenu: NSObject, NSMenuDelegate {
    private unowned let browser: BrowserCoordinator
    private let serverMenu = NSMenu(title: L("menu.server"))

    init(browser: BrowserCoordinator) {
        self.browser = browser
    }

    func install() {
        let main = NSMenu()
        main.addItem(submenu(applicationMenu()))
        main.addItem(submenu(fileMenu()))
        main.addItem(submenu(Self.editMenu(find: [
            command(L("menu.find"), "IDC_FIND", "f"), command(L("menu.findNext"), "IDC_FIND_NEXT", "g"),
            command(L("menu.findPrevious"), "IDC_FIND_PREVIOUS", "g", [.command, .shift]),
        ])))
        main.addItem(submenu(viewMenu()))
        main.addItem(submenu(historyMenu()))
        main.addItem(submenu(bookmarksMenu()))
        serverMenu.delegate = self
        main.addItem(submenu(serverMenu))
        let window = windowMenu()
        main.addItem(submenu(window))
        let help = NSMenu(title: L("menu.help"))
        help.addItem(action(L("menu.leakTest"), #selector(leakTest)))
        help.addItem(action(L("menu.log"), #selector(connectionLog)))
        main.addItem(submenu(help))
        NSApp.mainMenu = main
        NSApp.windowsMenu = window
        NSApp.helpMenu = help
        ServerMenu.fill(serverMenu, for: browser)
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        if menu === serverMenu { ServerMenu.fill(menu, for: browser) }
    }

    /// The menus of the preparation: enough to quit and to type a key.
    static func installPreparing() {
        let main = NSMenu()
        let application = NSMenu(title: "IPSurf for Mac")
        application.addItem(NSMenuItem(title: L("menu.quit"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        for menu in [application, editMenu(find: [])] {
            let item = NSMenuItem(title: menu.title, action: nil, keyEquivalent: "")
            item.submenu = menu
            main.addItem(item)
        }
        NSApp.mainMenu = main
    }

    private func submenu(_ menu: NSMenu) -> NSMenuItem {
        let item = NSMenuItem(title: menu.title, action: nil, keyEquivalent: "")
        item.submenu = menu
        return item
    }

    private func menu(_ title: String, _ items: [NSMenuItem]) -> NSMenu {
        let menu = NSMenu(title: title)
        items.forEach(menu.addItem)
        return menu
    }

    private func command(
        _ title: String, _ name: String, _ key: String = "", _ modifiers: NSEvent.ModifierFlags = .command
    ) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: Selector(("commandDispatch:")), keyEquivalent: key)
        item.keyEquivalentModifierMask = modifiers
        item.tag = IPSEngine.command(named: name)
        if item.tag == 0 {
            NSLog("IPSurf: unknown browser command %@", name)
            item.isHidden = true
        }
        return item
    }

    /// An invisible second shortcut for a command.
    private func shortcut(_ name: String, _ key: String, _ modifiers: NSEvent.ModifierFlags = .command) -> NSMenuItem {
        let item = command(name, name, key, modifiers)
        item.isHidden = true
        item.allowsKeyEquivalentWhenHidden = true
        return item
    }

    private func action(
        _ title: String, _ selector: Selector, _ key: String = "", _ modifiers: NSEvent.ModifierFlags = .command
    ) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: selector, keyEquivalent: key)
        item.keyEquivalentModifierMask = modifiers
        item.target = self
        return item
    }

    /// A command that opens a window when there is none.
    private func opening(
        _ title: String, _ name: String, _ key: String, _ modifiers: NSEvent.ModifierFlags = .command
    ) -> NSMenuItem {
        let item = action(title, #selector(openCommand(_:)), key, modifiers)
        item.tag = IPSEngine.command(named: name)
        return item
    }

    private func applicationMenu() -> NSMenu {
        let services = NSMenu(title: L("menu.services"))
        NSApp.servicesMenu = services
        let hideOthers = NSMenuItem(
            title: L("menu.hideOthers"), action: #selector(NSApplication.hideOtherApplications(_:)), keyEquivalent: "h")
        hideOthers.keyEquivalentModifierMask = [.command, .option]
        return menu("IPSurf for Mac", [
            action(L("menu.about"), #selector(about)),
            action(L("menu.update"), #selector(update)),
            .separator(),
            action(L("menu.servers"), #selector(servers), ",", [.command, .option]),
            command(L("menu.settings"), "IDC_OPTIONS", ","),
            command(L("menu.clearData"), "IDC_CLEAR_BROWSING_DATA", "\u{8}", [.command, .shift]),
            .separator(),
            submenu(services),
            .separator(),
            NSMenuItem(title: L("menu.hide"), action: #selector(NSApplication.hide(_:)), keyEquivalent: "h"),
            hideOthers,
            NSMenuItem(title: L("menu.showAll"), action: #selector(NSApplication.unhideAllApplications(_:)), keyEquivalent: ""),
            .separator(),
            action(L("menu.uninstall"), #selector(uninstall)),
            .separator(),
            NSMenuItem(title: L("menu.quit"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"),
        ])
    }

    private func fileMenu() -> NSMenu {
        menu(L("menu.file"), [
            opening(L("menu.newTab"), "IDC_NEW_TAB", "t"),
            opening(L("menu.newWindow"), "IDC_NEW_WINDOW", "n"),
            opening(L("menu.newIncognito"), "IDC_NEW_INCOGNITO_WINDOW", "n", [.command, .shift]),
            command(L("menu.reopenTab"), "IDC_RESTORE_TAB", "t", [.command, .shift]),
            command(L("menu.openLocation"), "IDC_FOCUS_LOCATION", "l"),
            .separator(),
            command(L("menu.closeTab"), "IDC_CLOSE_TAB", "w"),
            command(L("menu.closeWindow"), "IDC_CLOSE_WINDOW", "w", [.command, .shift]),
            command(L("menu.savePage"), "IDC_SAVE_PAGE", "s"),
            command(L("menu.print"), "IDC_PRINT", "p"),
        ])
    }

    static func editMenu(find: [NSMenuItem]) -> NSMenu {
        func item(_ title: String, _ selector: String, _ key: String, _ modifiers: NSEvent.ModifierFlags = .command) -> NSMenuItem {
            let item = NSMenuItem(title: title, action: Selector((selector)), keyEquivalent: key)
            item.keyEquivalentModifierMask = modifiers
            return item
        }
        let menu = NSMenu(title: L("menu.edit"))
        [
            item(L("menu.undo"), "undo:", "z"), item(L("menu.redo"), "redo:", "z", [.command, .shift]), .separator(),
            item(L("menu.cut"), "cut:", "x"), item(L("menu.copy"), "copy:", "c"), item(L("menu.paste"), "paste:", "v"),
            item(L("menu.pasteStyle"), "pasteAndMatchStyle:", "v", [.command, .shift, .option]),
            item(L("menu.delete"), "delete:", ""), item(L("menu.selectAll"), "selectAll:", "a"),
        ].forEach(menu.addItem)
        if !find.isEmpty {
            menu.addItem(.separator())
            find.forEach(menu.addItem)
        }
        return menu
    }

    private func viewMenu() -> NSMenu {
        let developer = menu(L("menu.developer"), [
            command(L("menu.viewSource"), "IDC_VIEW_SOURCE", "u", [.command, .option]),
            command(L("menu.devTools"), "IDC_DEV_TOOLS", "i", [.command, .option]),
            command(L("menu.console"), "IDC_DEV_TOOLS_CONSOLE", "j", [.command, .option]),
        ])
        return menu(L("menu.view"), [
            command(L("menu.bookmarksBar"), "IDC_SHOW_BOOKMARK_BAR", "b", [.command, .shift]),
            .separator(),
            command(L("menu.stop"), "IDC_STOP", "."),
            command(L("menu.reload"), "IDC_RELOAD", "r"),
            command(L("menu.forceReload"), "IDC_RELOAD_BYPASSING_CACHE", "r", [.command, .shift]),
            .separator(),
            command(L("menu.actualSize"), "IDC_ZOOM_NORMAL", "0"),
            command(L("menu.zoomIn"), "IDC_ZOOM_PLUS", "+"),
            shortcut("IDC_ZOOM_PLUS", "="),
            command(L("menu.zoomOut"), "IDC_ZOOM_MINUS", "-"),
            .separator(),
            fullScreenItem(),
            submenu(developer),
        ])
    }

    /// AppKit's own full screen command: with it in the menu, macOS adds no second one.
    private func fullScreenItem() -> NSMenuItem {
        let item = NSMenuItem(title: L("menu.fullScreen"), action: #selector(NSWindow.toggleFullScreen(_:)), keyEquivalent: "f")
        item.keyEquivalentModifierMask = [.command, .control]
        return item
    }

    private func historyMenu() -> NSMenu {
        var items = [
            command(L("menu.back"), "IDC_BACK", "["), command(L("menu.forward"), "IDC_FORWARD", "]"),
            NSMenuItem.separator(),
            command(L("menu.showHistory"), "IDC_SHOW_HISTORY", "y"),
            command(L("menu.downloads"), "IDC_SHOW_DOWNLOADS", "j", [.command, .shift]),
        ]
        items.append(shortcut("IDC_BACK", String(UnicodeScalar(NSLeftArrowFunctionKey)!)))
        items.append(shortcut("IDC_FORWARD", String(UnicodeScalar(NSRightArrowFunctionKey)!)))
        return menu(L("menu.history"), items)
    }

    private func bookmarksMenu() -> NSMenu {
        menu(L("menu.bookmarks"), [
            command(L("menu.bookmarkTab"), "IDC_BOOKMARK_THIS_TAB", "d"),
            command(L("menu.bookmarkAll"), "IDC_BOOKMARK_ALL_TABS", "d", [.command, .shift]),
            command(L("menu.bookmarkManager"), "IDC_SHOW_BOOKMARK_MANAGER", "b", [.command, .option]),
        ])
    }

    private func windowMenu() -> NSMenu {
        let right = String(UnicodeScalar(NSRightArrowFunctionKey)!)
        let left = String(UnicodeScalar(NSLeftArrowFunctionKey)!)
        var items = [
            NSMenuItem(title: L("menu.minimize"), action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m"),
            NSMenuItem(title: L("menu.zoomWindow"), action: #selector(NSWindow.performZoom(_:)), keyEquivalent: ""),
            .separator(),
            command(L("menu.nextTab"), "IDC_SELECT_NEXT_TAB", right, [.command, .option]),
            command(L("menu.previousTab"), "IDC_SELECT_PREVIOUS_TAB", left, [.command, .option]),
            shortcut("IDC_SELECT_NEXT_TAB", "\t", .control),
            shortcut("IDC_SELECT_PREVIOUS_TAB", "\t", [.control, .shift]),
            shortcut("IDC_SELECT_LAST_TAB", "9"),
        ]
        for index in 0..<8 { items.append(shortcut("IDC_SELECT_TAB_\(index)", String(index + 1))) }
        items.append(.separator())
        items.append(NSMenuItem(title: L("menu.bringAll"), action: #selector(NSApplication.arrangeInFront(_:)), keyEquivalent: ""))
        return menu(L("menu.window"), items)
    }

    @objc private func openCommand(_ sender: NSMenuItem) {
        guard let engine = browser.engine else { return }
        let dispatch = Selector(("commandDispatch:"))
        if engine.hasWindows, NSApp.sendAction(dispatch, to: nil, from: sender) { return }
        engine.openWindow()
        if sender.tag == IPSEngine.command(named: "IDC_NEW_INCOGNITO_WINDOW") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) { NSApp.sendAction(dispatch, to: nil, from: sender) }
        }
    }

    @objc private func about() {
        let credits = NSAttributedString(
            string: L("about.credits", IPSEngine.chromiumVersion()),
            attributes: [.font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize), .foregroundColor: NSColor.secondaryLabelColor])
        NSApp.orderFrontStandardAboutPanel(options: [.credits: credits])
        NSApp.activate(ignoringOtherApps: true)
    }

    @objc private func servers() { browser.showServers() }
    @objc private func update() { browser.showUpdate() }
    @objc private func leakTest() { browser.openLeakTest() }
    @objc private func connectionLog() { browser.showLog() }
    @objc private func uninstall() { browser.uninstallFilter() }
}
