import AppKit

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
  private(set) var browsers: [Browser] = [] // One for each window

  func applicationDidFinishLaunching(_ notification: Notification) {
    NSWindow.allowsAutomaticWindowTabbing = false // The app has its own tabs
    NSApp.mainMenu = makeMenu()
    newWindow(nil)
    NSApp.activate(ignoringOtherApps: true)
  }

  @objc func newWindow(_ sender: Any?) {
    // A little below and to the right of the current window, so both can be seen.
    let from = browsers.first { $0.window === NSApp.mainWindow }?.window
    let browser = Browser(below: from)
    browser.onClose = { [weak self, weak browser] in self?.browsers.removeAll { $0 === browser } }
    browsers.append(browser)
  }

  /// Reached only while a page's question is open, so Cmd+W can still close a tab that keeps asking.
  @objc func closeTab(_ sender: Any?) {
    browsers.first { $0.window.attachedSheet != nil && $0.window.attachedSheet === NSApp.keyWindow }?.closeTab(sender)
  }

  func applicationWillTerminate(_ notification: Notification) { History.shared.saveNow(wait: true) }

  // MARK: History

  /// Opens a page in a new tab, or in the current one if that is still empty.
  private func open(_ url: URL) {
    guard let browser = NSApp.orderedWindows.lazy.compactMap({ window in self.browsers.first { $0.window === window } }).first ?? browsers.last else { return }
    if browser.active.page.url != nil { browser.newTab(nil) }
    browser.open(url)
    browser.window.makeKeyAndOrderFront(nil)
  }

  @objc private func openFromMenu(_ item: NSMenuItem) { if let url = item.representedObject as? URL { open(url) } }

  @objc func clearHistory(_ sender: Any?) {
    let alert = NSAlert()
    alert.messageText = "Clear all history?"
    alert.informativeText = "This can't be undone. Cookies stay, so you stay signed in to sites."
    alert.addButton(withTitle: "Clear History").hasDestructiveAction = true
    alert.addButton(withTitle: "Cancel")
    if alert.runModal() == .alertFirstButtonReturn { History.shared.removeAll() }
  }

  /// Fills in the latest pages each time the History menu opens.
  func menuNeedsUpdate(_ menu: NSMenu) {
    menu.items.filter { $0.action == #selector(openFromMenu) }.forEach(menu.removeItem)
    for visit in History.shared.recent().prefix(10).reversed() {
      let title = visit.title.isEmpty ? visit.short : visit.title
      let item = NSMenuItem(title: title.count > 60 ? title.prefix(59) + "…" : title, action: #selector(openFromMenu), keyEquivalent: "")
      item.representedObject = visit.url
      item.toolTip = visit.url.absoluteString
      menu.insertItem(item, at: menu.items.count - 2) // Above the line and Clear History
    }
  }

  func applicationShouldTerminateAfterLastWindowClosed(_ app: NSApplication) -> Bool { true }

  private func makeMenu() -> NSMenu {
    func item(_ title: String, _ action: Selector, _ key: String, _ modifiers: NSEvent.ModifierFlags = .command) -> NSMenuItem {
      let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
      item.keyEquivalentModifierMask = modifiers
      return item
    }
    let menus: [(String, [NSMenuItem])] = [
      ("Simple Browser", [
        item("About Simple Browser", #selector(NSApplication.orderFrontStandardAboutPanel(_:)), ""),
        .separator(),
        item("Hide Simple Browser", #selector(NSApplication.hide(_:)), "h"),
        item("Quit Simple Browser", #selector(NSApplication.terminate(_:)), "q"),
      ]),
      ("File", [
        item("New Window", #selector(newWindow(_:)), "n"),
        item("New Tab", #selector(Browser.newTab(_:)), "t"),
        item("Open Address", #selector(Browser.focusAddress(_:)), "l"),
        item("Close Tab", #selector(Browser.closeTab(_:)), "w"),
      ]),
      ("Edit", [
        item("Undo", Selector(("undo:")), "z"),
        item("Redo", Selector(("redo:")), "z", [.command, .shift]),
        .separator(),
        item("Cut", #selector(NSText.cut(_:)), "x"),
        item("Copy", #selector(NSText.copy(_:)), "c"),
        item("Paste", #selector(NSText.paste(_:)), "v"),
        item("Select All", #selector(NSText.selectAll(_:)), "a"),
        .separator(),
        item("Copy for AI", #selector(Browser.copyForAI(_:)), "c", [.command, .shift]),
      ]),
      ("View", [
        item("Reload", #selector(Browser.reloadPage(_:)), "r"),
        .separator(),
        item("Enter Full Screen", #selector(NSWindow.toggleFullScreen(_:)), "f", [.command, .control]),
      ]),
      ("History", [
        item("Back", #selector(Browser.goBack(_:)), "["),
        item("Forward", #selector(Browser.goForward(_:)), "]"),
        item("Show All History", #selector(Browser.toggleHistory(_:)), "y"),
        .separator(),
        .separator(),
        item("Clear History…", #selector(clearHistory(_:)), ""),
      ]),
      ("Window", [
        item("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m"),
        item("Zoom", #selector(NSWindow.performZoom(_:)), ""),
        .separator(),
        item("Next Tab", #selector(Browser.nextTab(_:)), "\t", .control),
        item("Previous Tab", #selector(Browser.previousTab(_:)), "\t", [.control, .shift]),
      ]),
    ]
    let main = NSMenu()
    for (title, items) in menus {
      let menu = NSMenu(title: title)
      menu.items = items
      let holder = NSMenuItem()
      holder.submenu = menu
      main.addItem(holder)
      if title == "Window" { NSApp.windowsMenu = menu }
      if title == "History" { menu.delegate = self }
    }
    return main
  }
}
