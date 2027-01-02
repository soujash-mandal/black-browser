import WebKit

/// Extensions made for Chrome or Safari, run by WebKit itself. That needs macOS 15.4, so everything outside this file goes through `Plugins`, which does nothing on an older Mac.
/// The app keeps a copy of each one in its own folder, so what was allowed can't change behind someone's back.
struct Plugin: Codable, Equatable {
  let id: String
  let file: String // Its copy, a folder or a ZIP file
  var name: String
  var isOn = true
  var permissions: [String]
  var sites: [String] // As patterns, such as *://*.example.com/*
  var store: String? // Its ID in the Chrome Web Store, if it came from there
}

/// What the app shows of a plugin.
struct PluginFace {
  let id: String, label: String, badge: String, icon: NSImage?, isEnabled: Bool
}

@MainActor enum Plugins {
  static let changed = Notification.Name("PluginsChanged")
  static var isSupported: Bool { if #available(macOS 15.4, *) { true } else { false } }

  private(set) static var all: [Plugin] {
    get { UserDefaults.standard.data(forKey: "plugins").flatMap { try? JSONDecoder().decode([Plugin].self, from: $0) } ?? [] }
    set {
      UserDefaults.standard.set(try? JSONEncoder().encode(newValue), forKey: "plugins")
      NotificationCenter.default.post(name: changed, object: nil)
    }
  }

  static func put(_ plugin: Plugin) {
    if let index = all.firstIndex(where: { $0.id == plugin.id }) { all[index] = plugin } else { all.append(plugin) }
  }
  static func drop(_ id: String) { all.removeAll { $0.id == id } }

  /// Runs `then` once the plugins are ready, so they also work in the first pages. A slow one doesn't keep the app from opening.
  static func start(then: @escaping @MainActor () -> Void) {
    guard #available(macOS 15.4, *), all.contains(where: \.isOn) else { return then() }
    var isDone = false
    let once = { if !isDone { isDone = true; then() } }
    Task { await PluginHost.shared.loadAll(); once() }
    Task { try? await Task.sleep(for: .seconds(2)); once() }
  }

  static func prepare(_ configuration: WKWebViewConfiguration) {
    if #available(macOS 15.4, *) { configuration.webExtensionController = PluginHost.shared.controller }
  }

  // MARK: What the person does

  static func choose(in browser: Browser) { if #available(macOS 15.4, *) { PluginHost.shared.choose(in: browser) } }
  static func addFromStore(in browser: Browser) { if #available(macOS 15.4, *), let id = storeID(browser.active.page.url) { PluginHost.shared.addFromStore(id, in: browser) } }
  static func remove(_ plugin: Plugin, in browser: Browser) { if #available(macOS 15.4, *) { PluginHost.shared.askToRemove(plugin, in: browser) } }
  static func toggle(_ plugin: Plugin, in browser: Browser) { if #available(macOS 15.4, *) { PluginHost.shared.toggle(plugin, in: browser) } }
  static func openOptions(_ plugin: Plugin, in browser: Browser) { if #available(macOS 15.4, *) { PluginHost.shared.openOptions(plugin.id, in: browser) } }
  static func press(_ id: String, in browser: Browser) { if #available(macOS 15.4, *) { PluginHost.shared.press(id, in: browser) } }

  // MARK: The Chrome Web Store

  static let store = URL(string: "https://chromewebstore.google.com/category/extensions")!

  /// Of the extension that a page of the store is about.
  static func storeID(_ url: URL?) -> String? {
    guard let url, url.scheme == "https", url.host == store.host, url.pathComponents.dropFirst().first == "detail" else { return nil }
    return url.pathComponents.first { $0.count == 32 && $0.allSatisfy { ("a"..."p").contains($0) } }
  }

  /// What its button says, and if it can be clicked.
  static func storeButton(for tab: Tab) -> (title: String, isEnabled: Bool)? {
    guard #available(macOS 15.4, *), tab.own == nil, let id = storeID(tab.page.url) else { return nil }
    if PluginHost.shared.adding.contains(id) { return ("Adding…", false) }
    return all.contains { $0.store == id } ? ("Added", false) : ("Add to Simple Browser", true)
  }

  private static let world = WKContentWorld.world(name: "store") // Pages can't see or change what runs in here

  /// The store turns its own button off outside Chrome, so one that works takes its place. The one beside the address stays, for when the store changes its pages.
  static let script = WKUserScript(source: #"""
    if (location.host === 'chromewebstore.google.com') {
      let state, theirs, ours, asked;
      const ask = () => { asked = location.pathname; webkit.messageHandlers.store.postMessage(''); };
      const place = () => {
        if (asked !== location.pathname) ask();
        const isHere = state && location.pathname.split('/').includes(state.id);
        if (ours && (!isHere || !theirs.isConnected || !ours.isConnected)) { ours.remove(); theirs.style.display = ''; ours = null; }
        if (!isHere) return;
        if (!ours) {
          const section = [...document.querySelectorAll('section')].find((el) => el.querySelector('h1') && el.checkVisibility());
          theirs = [...section?.querySelectorAll('button[disabled]') ?? []].find((el) => el.querySelector('[jsname="V67aGc"]'));
          if (!theirs) return;
          ours = theirs.cloneNode(true);
          for (const name of ['jscontroller', 'jsaction', 'jslog', 'aria-describedby', 'aria-label']) ours.removeAttribute(name);
          ours.addEventListener('click', (event) => { if (event.isTrusted) webkit.messageHandlers.store.postMessage(state.id); });
          theirs.style.display = 'none';
          theirs.after(ours);
        }
        const advert = document.querySelector('div:has(> iframe[name="callout"])'); // For Chrome, over the button
        if (advert && advert.style.display !== 'none') advert.style.display = 'none';
        const label = ours.querySelector('[jsname="V67aGc"]');
        if (label.textContent !== state.title) label.textContent = state.title;
        if (ours.disabled === state.isEnabled) ours.disabled = !state.isEnabled;
      };
      globalThis.showStore = (id, title, isEnabled) => { state = { id, title, isEnabled }; place(); };
      new MutationObserver(place).observe(document, { childList: true, subtree: true });
      addEventListener('pageshow', ask); // Also after going back
    }
    """#, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: world)

  static func add(to controller: WKUserContentController) { controller.add(StoreHandler(), contentWorld: world, name: "store") }

  static func showStoreButton(in tab: Tab) {
    guard let button = storeButton(for: tab), let id = storeID(tab.page.url) else { return }
    tab.page.evaluateJavaScript("globalThis.showStore?.('\(id)', '\(button.title)', \(button.isEnabled))", in: nil, in: world)
  }

  // MARK: What the app shows

  static func faces(for tab: Tab) -> [PluginFace] { if #available(macOS 15.4, *) { PluginHost.shared.faces(for: tab) } else { [] } }
  static func menuItems(for tab: Tab) -> [NSMenuItem] { if #available(macOS 15.4, *) { PluginHost.shared.controller.extensionContexts.flatMap { $0.menuItems(for: tab) } } else { [] } }
  static func icon(of plugin: Plugin) -> NSImage? { if #available(macOS 15.4, *) { PluginHost.shared.read[plugin.id]?.icon(for: NSSize(width: 64, height: 64)) } else { nil } }
  static func facts(of plugin: Plugin) -> (version: String, summary: String) {
    guard #available(macOS 15.4, *), let found = PluginHost.shared.read[plugin.id] else { return ("", "") }
    return (found.displayVersion ?? found.version ?? "", found.displayDescription ?? "")
  }
  static func readAll() { if #available(macOS 15.4, *) { PluginHost.shared.readAll() } }
  static func hasOptions(_ plugin: Plugin) -> Bool { if #available(macOS 15.4, *) { PluginHost.shared.contexts[plugin.id]?.optionsPageURL != nil } else { false } }
  static func about(_ plugin: Plugin) -> String { if #available(macOS 15.4, *) { PluginHost.shared.about(plugin) } else { "" } }

  // MARK: What happens to windows and tabs

  static func opened(_ window: Browser) { if #available(macOS 15.4, *) { PluginHost.shared.controller.didOpenWindow(window) } }
  static func closed(_ window: Browser) {
    guard #available(macOS 15.4, *) else { return }
    for tab in window.tabs { PluginHost.shared.controller.didCloseTab(tab, windowIsClosing: true) }
    PluginHost.shared.controller.didCloseWindow(window)
  }
  static func focused(_ window: Browser) { if #available(macOS 15.4, *) { PluginHost.shared.controller.didFocusWindow(window) } }
  static func opened(_ tab: Tab) { if #available(macOS 15.4, *) { PluginHost.shared.controller.didOpenTab(tab) } }
  static func closed(_ tab: Tab) { if #available(macOS 15.4, *) { PluginHost.shared.controller.didCloseTab(tab) } }
  static func selected(_ tab: Tab, after old: Tab?) { if #available(macOS 15.4, *), tab !== old { PluginHost.shared.controller.didActivateTab(tab, previousActiveTab: old) } }
  static func moved(_ tab: Tab, from index: Int, in window: Browser) { if #available(macOS 15.4, *) { PluginHost.shared.controller.didMoveTab(tab, from: index, in: window) } }
  enum Change { case title, url, loading }
  static func changed(_ tab: Tab, _ what: Change) {
    if #available(macOS 15.4, *) { PluginHost.shared.controller.didChangeTabProperties(what == .title ? .title : what == .url ? .URL : .loading, for: tab) }
  }
}

@available(macOS 15.4, *)
@MainActor private final class PluginHost: NSObject, WKWebExtensionControllerDelegate {
  static let shared = PluginHost()
  let controller: WKWebExtensionController
  private(set) var contexts: [String: WKWebExtensionContext] = [:] // Those that are on, by id
  private(set) var read: [String: WKWebExtension] = [:] // Also those that are off, once the page that shows them was open
  private var failed: Set<String> = []
  private(set) var adding: Set<String> = [] // From the store
  private var stopped: [String: TimeInterval] = [:] // When each was turned off
  private static let rest: TimeInterval = 6 // WebKit keeps a plugin's process for a few seconds. One that starts in that process again doesn't work
  private var closed: (popover: NSPopover?, at: TimeInterval) = (nil, 0)
  private var folder: URL? { History.shared.folder?.appendingPathComponent("plugins") }

  override init() {
    let configuration = WKWebExtensionController.Configuration.default(), pages = WKWebViewConfiguration()
    pages.applicationNameForUserAgent = UserAgent.name
    configuration.webViewConfiguration = pages
    configuration.defaultWebsiteDataStore = Browser.dataStore
    controller = WKWebExtensionController(configuration: configuration)
    super.init()
    controller.delegate = self
    let center = NotificationCenter.default
    center.addObserver(self, selector: #selector(popoverClosed), name: NSPopover.didCloseNotification, object: nil)
    center.addObserver(self, selector: #selector(errorsChanged), name: WKWebExtensionContext.errorsDidUpdateNotification, object: nil)
  }

  @objc private func errorsChanged() { NotificationCenter.default.post(name: Plugins.changed, object: nil) }

  // MARK: Add and remove

  func loadAll() async {
    for plugin in Plugins.all where plugin.isOn { await load(plugin) }
    NotificationCenter.default.post(name: Plugins.changed, object: nil)
  }

  @discardableResult private func load(_ plugin: Plugin) async -> Bool {
    guard contexts[plugin.id] == nil, let folder else { return contexts[plugin.id] != nil }
    do {
      let found = try await WKWebExtension(resourceBaseURL: folder.appendingPathComponent(plugin.file))
      if contexts[plugin.id] != nil { return true }
      guard Plugins.all.contains(where: { $0.id == plugin.id && $0.isOn }) else { return false } // Turned off meanwhile
      let context = WKWebExtensionContext(for: found)
      context.uniqueIdentifier = plugin.id // What it has saved is kept under these two
      context.baseURL = URL(string: "webkit-extension://\(plugin.id)")!
      allow(plugin, in: context)
      try controller.load(context)
      contexts[plugin.id] = context
      read[plugin.id] = found
      failed.remove(plugin.id)
      NotificationCenter.default.post(name: Plugins.changed, object: nil)
      return true
    } catch {
      failed.insert(plugin.id)
      return false
    }
  }

  /// Without starting any.
  func readAll() {
    guard let folder else { return }
    for plugin in Plugins.all where !plugin.isOn && read[plugin.id] == nil {
      Task {
        guard let found = try? await WKWebExtension(resourceBaseURL: folder.appendingPathComponent(plugin.file)), read[plugin.id] == nil, Plugins.all.contains(where: { $0.id == plugin.id }) else { return }
        read[plugin.id] = found
        NotificationCenter.default.post(name: Plugins.changed, object: nil)
      }
    }
  }

  private func allow(_ plugin: Plugin, in context: WKWebExtensionContext) {
    for permission in plugin.permissions { context.setPermissionStatus(.grantedExplicitly, for: WKWebExtension.Permission(rawValue: permission)) }
    for site in plugin.sites { if let pattern = try? WKWebExtension.MatchPattern(string: site) { context.setPermissionStatus(.grantedExplicitly, for: pattern) } }
  }

  func choose(in browser: Browser) {
    guard browser.window.attachedSheet == nil else { return }
    let panel = NSOpenPanel()
    panel.canChooseDirectories = true
    panel.allowedContentTypes = [.zip]
    panel.prompt = "Choose"
    panel.message = "Choose the folder or ZIP file of an extension for Chrome or Safari."
    panel.beginSheetModal(for: browser.window) { [weak browser] answer in
      guard answer == .OK, let source = panel.url, let browser else { return }
      panel.orderOut(nil) // There can be only one sheet, and the question is next
      Task { await self.add(source, in: browser) }
    }
  }

  func addFromStore(_ id: String, in browser: Browser) {
    guard adding.insert(id).inserted else { return }
    NotificationCenter.default.post(name: Plugins.changed, object: nil)
    Task {
      let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".zip")
      if let zip = await PluginHost.download(id), (try? zip.write(to: file)) != nil { await add(file, from: id, in: browser) }
      else { browser.showNote("Couldn't get it from the Chrome Web Store") }
      try? FileManager.default.removeItem(at: file)
      adding.remove(id)
      NotificationCenter.default.post(name: Plugins.changed, object: nil)
    }
  }

  /// The store gives a ZIP file with a header before it, which has the ID in it.
  private static func download(_ id: String) async -> Data? {
    let address = "https://clients2.google.com/service/update2/crx?response=redirect&acceptformat=crx3&prodversion=999.0&x=id%3D\(id)%26uc"
    guard let (data, answer) = try? await URLSession(configuration: .ephemeral).data(from: URL(string: address)!), (answer as? HTTPURLResponse)?.statusCode == 200,
          let url = answer.url, url.scheme == "https", let host = url.host, host.hasSuffix(".google.com") || host.hasSuffix(".googleusercontent.com"),
          data.count > 12, data.prefix(8) == Data("Cr24".utf8) + [3, 0, 0, 0] else { return nil }
    let start = 12 + data[8..<12].reversed().reduce(0) { $0 << 8 | Int($1) }
    let letters = id.utf8.map { $0 - 97 }, bytes = stride(from: 0, to: 32, by: 2).map { letters[$0] << 4 | letters[$0 + 1] }
    guard start < data.count, data[12..<start].range(of: Data(bytes)) != nil else { return nil }
    return Data(data[start...])
  }

  func add(_ source: URL, from store: String? = nil, in browser: Browser) async {
    guard let folder else { return browser.showNote("Couldn't add the extension") }
    let id = UUID().uuidString.lowercased()
    let file = source.pathExtension.lowercased() == "zip" ? id + ".zip" : id, copy = folder.appendingPathComponent(file)
    let isCopied = await Task.detached {
      try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
      return (try? FileManager.default.copyItem(at: source, to: copy)) != nil
    }.value
    guard isCopied else {
      try? FileManager.default.removeItem(at: copy)
      return browser.showNote("Couldn't copy the extension")
    }
    guard let found = try? await WKWebExtension(resourceBaseURL: copy) else {
      try? FileManager.default.removeItem(at: copy)
      return browser.showNote(store == nil ? "That isn't an extension. Choose the folder that has manifest.json in it." : "This one doesn't work in Simple Browser")
    }
    let plugin = Plugin(id: id, file: file, name: PluginHost.short(found.displayName ?? source.deletingPathExtension().lastPathComponent),
                        permissions: found.requestedPermissions.map(\.rawValue).sorted(), sites: found.allRequestedMatchPatterns.map(\.string).sorted(), store: store)
    guard await ask("Add “\(plugin.name)”?", question(plugin, found), yes: "Add", in: browser) else {
      try? FileManager.default.removeItem(at: copy)
      return
    }
    Plugins.put(plugin)
    if await load(plugin) { return browser.showNote("Added \(plugin.name). Reload open pages to use it there.") }
    forget(plugin)
    browser.showNote("Couldn't start \(plugin.name)")
  }

  func askToRemove(_ plugin: Plugin, in browser: Browser) {
    Task {
      guard await ask("Remove “\(plugin.name)”?", "What it has saved goes too. This can't be undone.", yes: "Remove", isRisky: true, in: browser) else { return }
      if let context = contexts[plugin.id] {
        let types = WKWebExtensionController.allExtensionDataTypes
        if let record = await controller.dataRecord(ofTypes: types, for: context) { await controller.removeData(ofTypes: types, from: [record]) }
      }
      forget(plugin)
    }
  }

  private func forget(_ plugin: Plugin) {
    unload(plugin)
    failed.remove(plugin.id)
    read[plugin.id] = nil
    if let folder { try? FileManager.default.removeItem(at: folder.appendingPathComponent(plugin.file)) }
    Plugins.drop(plugin.id)
  }

  /// With its popup and its own pages, as those can't work without it.
  private func unload(_ plugin: Plugin) {
    guard let context = contexts.removeValue(forKey: plugin.id) else { return }
    var hadTabs = false
    for browser in browsers {
      for tab in browser.tabs {
        context.action(for: tab)?.closePopup()
        guard let url = tab.page.url, isOwn(url, of: context) else { continue }
        hadTabs = true
        if browser.tabs.count == 1 { browser.newTab(nil) } // Or the window would close
        browser.close(tab)
      }
    }
    stopped[plugin.id] = ProcessInfo.processInfo.systemUptime
    guard hadTabs else { return _ = try? controller.unload(context) }
    Task { // Once those pages are really gone, or WebKit keeps the process for much longer
      try? await Task.sleep(for: .seconds(0.5))
      try? controller.unload(context)
    }
  }

  func toggle(_ plugin: Plugin, in browser: Browser) {
    var plugin = plugin
    plugin.isOn.toggle()
    if !plugin.isOn { unload(plugin) }
    Plugins.put(plugin)
    guard plugin.isOn else { return }
    Task {
      let left = PluginHost.rest - ProcessInfo.processInfo.systemUptime + (stopped[plugin.id] ?? 0)
      if left > 0 { try? await Task.sleep(for: .seconds(left)) }
      guard contexts[plugin.id] == nil, Plugins.all.contains(where: { $0.id == plugin.id && $0.isOn }) else { return } // Switched again meanwhile
      let wasOn = stopped[plugin.id] != nil, isLoaded = await load(plugin)
      if wasOn { browsers.flatMap(\.tabs).forEach { $0.isStale = true } }
      browser.showNote(isLoaded ? "Reload open pages to use \(plugin.name) there" : "Couldn't start \(plugin.name)")
      NotificationCenter.default.post(name: Plugins.changed, object: nil)
    }
  }

  // MARK: Questions

  private func ask(_ title: String, _ text: String, yes: String, isRisky: Bool = false, in browser: Browser) async -> Bool {
    guard browser.window.isVisible, browser.window.attachedSheet == nil else { return false }
    let alert = NSAlert()
    (alert.messageText, alert.informativeText) = (title, text)
    alert.addButton(withTitle: yes).hasDestructiveAction = isRisky
    alert.addButton(withTitle: "Cancel")
    return await alert.beginSheetModal(for: browser.window) == .alertFirstButtonReturn
  }

  /// The name comes from the plugin, so it could be anything.
  private static func short(_ name: String) -> String {
    let line = name.split(whereSeparator: \.isNewline).joined(separator: " ")
    return line.count > 40 ? line.prefix(39) + "…" : line
  }

  private func question(_ plugin: Plugin, _ found: WKWebExtension) -> String {
    var lines = ["It can read and change what you see and type on: \(PluginHost.names(plugin.sites))."]
    let more = PluginHost.meanings.filter { plugin.permissions.contains($0.0) }.map(\.1)
    if !more.isEmpty { lines.append("It can also \(more.formatted(.list(type: .and))).") }
    let wanted = (found.manifest["permissions"] as? [Any] ?? []).compactMap { $0 as? String }.filter { !$0.contains(":") && $0 != "<all_urls>" }
    if !Set(wanted).subtracting(plugin.permissions).isEmpty { lines.append("It asks for something that this browser doesn't have, so a part of it may not work.") }
    return (lines + ["Add only extensions that you trust."]).joined(separator: "\n\n")
  }

  private static let meanings = [("tabs", "see the address and title of every tab"), ("cookies", "use your sign-ins on those sites"), ("webNavigation", "see which pages you open there"),
                                 ("webRequest", "see what those pages load"), ("declarativeNetRequest", "block what pages load"), ("declarativeNetRequestWithHostAccess", "block what those pages load"), ("clipboardWrite", "copy to the clipboard")]

  private static func names(_ sites: [String]) -> String {
    let patterns = sites.compactMap { try? WKWebExtension.MatchPattern(string: $0) }
    if patterns.contains(where: { $0.matchesAllURLs || $0.matchesAllHosts }) { return "all sites" }
    let hosts = Set(patterns.compactMap(\.host)).map { $0.hasPrefix("*.") ? String($0.dropFirst(2)) : $0 }
    let names = Array(Set(hosts)).sorted()
    if names.isEmpty { return "only the page where you click it" }
    return names.count > 4 ? names.prefix(3).joined(separator: ", ") + " and \(names.count - 3) more sites" : names.formatted(.list(type: .and))
  }

  func about(_ plugin: Plugin) -> String {
    let isBroken = contexts[plugin.id]?.errors.contains { ($0 as? WKWebExtensionContext.Error)?.code == .backgroundContentFailedToLoad } == true
    if failed.contains(plugin.id) { return "Couldn't start" }
    if isBroken { return "A part of it couldn't start, so it may not work" }
    let names = PluginHost.names(plugin.sites)
    return "Works on " + names
  }

  // MARK: Buttons

  func faces(for tab: Tab) -> [PluginFace] {
    Plugins.all.compactMap { plugin in
      guard let context = contexts[plugin.id], ["action", "browser_action", "page_action"].contains(where: { context.webExtension.manifest[$0] != nil }), let action = context.action(for: tab) else { return nil }
      return PluginFace(id: plugin.id, label: action.label.isEmpty ? plugin.name : PluginHost.short(action.label), badge: String(action.badgeText.prefix(4)), icon: action.icon(for: NSSize(width: 16, height: 16)), isEnabled: action.isEnabled)
    }
  }

  func press(_ id: String, in browser: Browser) {
    guard let context = contexts[id] else { return }
    let popover = context.action(for: browser.active)?.popupPopover
    if let popover, closed.popover === popover, ProcessInfo.processInfo.systemUptime - closed.at < 0.3 { return } // The click was only to close it
    context.performAction(for: browser.active)
  }

  @objc private func popoverClosed(_ notification: Notification) { closed = (notification.object as? NSPopover, ProcessInfo.processInfo.systemUptime) }

  func webExtensionController(_ controller: WKWebExtensionController, presentActionPopup action: WKWebExtension.Action, for context: WKWebExtensionContext, completionHandler: @escaping ((any Error)?) -> Void) {
    guard let popover = action.popupPopover, let browser = (action.associatedTab as? Tab)?.browser ?? focused else { return completionHandler(CocoaError(.featureUnsupported)) }
    let button = browser.row.pluginButton(context.uniqueIdentifier)
    popover.behavior = .transient
    popover.show(relativeTo: button.bounds, of: button, preferredEdge: .maxY)
    completionHandler(nil)
  }

  func webExtensionController(_ controller: WKWebExtensionController, didUpdate action: WKWebExtension.Action, forExtensionContext context: WKWebExtensionContext) { browsers.forEach { $0.showPlugins() } }

  // MARK: What plugins ask for

  private var browsers: [Browser] { (NSApp.delegate as? AppDelegate)?.browsers ?? [] }
  private var focused: Browser? { browsers.first { $0.window === NSApp.mainWindow } ?? browsers.last }

  func webExtensionController(_ controller: WKWebExtensionController, openWindowsFor context: WKWebExtensionContext) -> [any WKWebExtensionWindow] {
    let focused = focused
    return browsers.filter { $0 === focused } + browsers.filter { $0 !== focused }
  }
  func webExtensionController(_ controller: WKWebExtensionController, focusedWindowFor context: WKWebExtensionContext) -> (any WKWebExtensionWindow)? { focused }

  func webExtensionController(_ controller: WKWebExtensionController, openNewTabUsing configuration: WKWebExtension.TabConfiguration, for context: WKWebExtensionContext, completionHandler: @escaping ((any WKWebExtensionTab)?, (any Error)?) -> Void) {
    guard let browser = configuration.window as? Browser ?? focused, let tab = open(configuration.url, in: browser, inFront: configuration.shouldBeActive, for: context) else { return completionHandler(nil, CocoaError(.featureUnsupported)) }
    completionHandler(tab, nil)
  }

  func webExtensionController(_ controller: WKWebExtensionController, openNewWindowUsing configuration: WKWebExtension.WindowConfiguration, for context: WKWebExtensionContext, completionHandler: @escaping ((any WKWebExtensionWindow)?, (any Error)?) -> Void) {
    guard configuration.tabs.isEmpty, configuration.tabURLs.allSatisfy({ mayOpen($0, for: context) }), let delegate = NSApp.delegate as? AppDelegate else { return completionHandler(nil, CocoaError(.featureUnsupported)) }
    delegate.newWindow(nil)
    guard let browser = delegate.browsers.last else { return completionHandler(nil, CocoaError(.featureUnsupported)) }
    let empty = browser.active!
    for url in configuration.tabURLs { _ = open(url, in: browser, inFront: true, for: context) }
    if browser.tabs.count > 1 { browser.close(empty) }
    completionHandler(browser, nil)
  }

  func webExtensionController(_ controller: WKWebExtensionController, openOptionsPageFor context: WKWebExtensionContext, completionHandler: @escaping ((any Error)?) -> Void) {
    if let focused { openOptions(context.uniqueIdentifier, in: focused) }
    completionHandler(nil)
  }

  func openOptions(_ id: String, in browser: Browser) {
    if let context = contexts[id], let url = context.optionsPageURL { _ = open(url, in: browser, inFront: true, for: context) }
  }

  /// Websites and its own pages, never files or the app's pages.
  private func mayOpen(_ url: URL, for context: WKWebExtensionContext) -> Bool { VideoDownload.isWeb(url) || isOwn(url, of: context) }
  private func isOwn(_ url: URL, of context: WKWebExtensionContext) -> Bool { url.scheme == context.baseURL.scheme && url.host == context.baseURL.host }

  /// A plugin's own pages only open with a configuration of their own.
  private func open(_ url: URL?, in browser: Browser, inFront: Bool, for context: WKWebExtensionContext) -> Tab? {
    guard let url else { return browser.openTab(nil, with: nil, inFront: inFront) }
    guard mayOpen(url, for: context) else { return nil }
    return browser.openTab(url, with: isOwn(url, of: context) ? context.webViewConfiguration : nil, inFront: inFront)
  }

  func webExtensionController(_ controller: WKWebExtensionController, promptForPermissions permissions: Set<WKWebExtension.Permission>, in tab: (any WKWebExtensionTab)?, for context: WKWebExtensionContext, completionHandler: @escaping (Set<WKWebExtension.Permission>, Date?) -> Void) {
    let names = PluginHost.meanings.filter { meaning in permissions.contains { $0.rawValue == meaning.0 } }.map(\.1)
    Task {
      let isFine = await askForMore(names.isEmpty ? "It wants to use: \(permissions.map(\.rawValue).sorted().joined(separator: ", "))." : "It wants to \(names.formatted(.list(type: .and))).", context) { $0.permissions += permissions.map(\.rawValue) }
      completionHandler(isFine ? permissions : [], nil)
    }
  }

  func webExtensionController(_ controller: WKWebExtensionController, promptForPermissionMatchPatterns patterns: Set<WKWebExtension.MatchPattern>, in tab: (any WKWebExtensionTab)?, for context: WKWebExtensionContext, completionHandler: @escaping (Set<WKWebExtension.MatchPattern>, Date?) -> Void) {
    Task {
      let isFine = await askForMore("It wants to read and change what you see and type on: \(PluginHost.names(patterns.map(\.string))).", context) { $0.sites += patterns.map(\.string) }
      completionHandler(isFine ? patterns : [], nil)
    }
  }

  private func askForMore(_ text: String, _ context: WKWebExtensionContext, _ change: (inout Plugin) -> Void) async -> Bool {
    guard let focused, let name = Plugins.all.first(where: { $0.id == context.uniqueIdentifier })?.name, await ask("Allow “\(name)” to do more?", text, yes: "Allow", in: focused),
          var plugin = Plugins.all.first(where: { $0.id == context.uniqueIdentifier }) else { return false }
    change(&plugin)
    Plugins.put(plugin)
    return true
  }
}

@available(macOS 15.4, *)
extension Tab: WKWebExtensionTab {
  func webView(for context: WKWebExtensionContext) -> WKWebView? { page }
  func window(for context: WKWebExtensionContext) -> (any WKWebExtensionWindow)? { browser }
  func indexInWindow(for context: WKWebExtensionContext) -> Int { browser?.tabs.firstIndex { $0 === self } ?? NSNotFound }
  func isSelected(for context: WKWebExtensionContext) -> Bool { browser?.active === self }
  func activate(for context: WKWebExtensionContext, completionHandler: @escaping ((any Error)?) -> Void) {
    browser?.select(self)
    completionHandler(nil)
  }
  func close(for context: WKWebExtensionContext, completionHandler: @escaping ((any Error)?) -> Void) {
    browser?.close(self)
    completionHandler(nil)
  }
  func loadURL(_ url: URL, for context: WKWebExtensionContext, completionHandler: @escaping ((any Error)?) -> Void) {
    guard VideoDownload.isWeb(url) else { return completionHandler(CocoaError(.featureUnsupported)) }
    page.load(URLRequest(url: url))
    completionHandler(nil)
  }
}

@available(macOS 15.4, *)
extension Browser: WKWebExtensionWindow {
  func tabs(for context: WKWebExtensionContext) -> [any WKWebExtensionTab] { tabs }
  func activeTab(for context: WKWebExtensionContext) -> (any WKWebExtensionTab)? { active }
  func windowState(for context: WKWebExtensionContext) -> WKWebExtension.WindowState { window.isMiniaturized ? .minimized : window.styleMask.contains(.fullScreen) ? .fullscreen : .normal }
  func frame(for context: WKWebExtensionContext) -> CGRect { window.frame }
  func screenFrame(for context: WKWebExtensionContext) -> CGRect { window.screen?.frame ?? .null }
  func focus(for context: WKWebExtensionContext, completionHandler: @escaping ((any Error)?) -> Void) {
    window.makeKeyAndOrderFront(nil)
    completionHandler(nil)
  }
  func close(for context: WKWebExtensionContext, completionHandler: @escaping ((any Error)?) -> Void) {
    window.close()
    completionHandler(nil)
  }
}

private final class StoreHandler: NSObject, WKScriptMessageHandler {
  func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
    guard let browser = message.webView?.navigationDelegate as? Browser, let tab = browser.tabs.first(where: { $0.page === message.webView }), let id = message.body as? String else { return }
    if id.isEmpty { Plugins.showStoreButton(in: tab) }
    else if tab === browser.active, id == Plugins.storeID(tab.page.url) { Plugins.addFromStore(in: browser) }
  }
}
