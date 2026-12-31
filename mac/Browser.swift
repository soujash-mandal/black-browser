import AppKit
import WebKit

@MainActor final class Tab {
  let page: WKWebView
  let view = TabView()
  var icon: NSImage?
  var iconSite = "" // The site the icon belongs to
  var clicked: (what: String, url: String)? // The last click, for Copy for AI
  var error = ""
  let visited = NSMapTable<WKBackForwardListItem, NSURL>.weakToStrongObjects() // What was added to the history
  var typed = "" // An address that could not be opened, kept so it can be corrected
  var request: URLRequest? // The last one for the whole page
  var askedAgain = false
  var watching: [NSKeyValueObservation] = []
  weak var sheet: NSWindow? // A question from the page that is waiting for an answer

  /// Answers the page's question with Cancel.
  func dismissSheet() { if let sheet { sheet.sheetParent?.endSheet(sheet, returnCode: .cancel) } }

  init(_ configuration: WKWebViewConfiguration) {
    page = WKWebView(frame: .zero, configuration: configuration)
    page.allowsBackForwardNavigationGestures = true
    page.underPageBackgroundColor = .black
  }
}

/// Lets the menu have Ctrl+Tab and Ctrl+Shift+Tab before the page, which would keep them.
final class BrowserWindow: NSWindow {
  override func performKeyEquivalent(with event: NSEvent) -> Bool {
    if event.keyCode == 48, NSApp.mainMenu?.performKeyEquivalent(with: event) == true { return true }
    return super.performKeyEquivalent(with: event)
  }
}

/// The window, with its tabs.
@MainActor final class Browser: NSObject, NSWindowDelegate, NSMenuItemValidation, WKNavigationDelegate, WKUIDelegate {
  let window = BrowserWindow(contentRect: NSRect(x: 0, y: 0, width: 1200, height: 716), styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
  let content = NSView()
  let message = NSTextField(wrappingLabelWithString: "")
  private(set) var strip: TabStrip!
  private(set) var row: AddressRow!
  private(set) var tabs: [Tab] = []
  private(set) var active: Tab!
  var onClose: () -> Void = {}
  var clipboard = NSPasteboard.general
  static var dataStore = WKWebsiteDataStore.default()
  private var copyShown = 0
  let suggestions = SuggestionList()
  private(set) var history: HistoryView? // While it is shown, over the page
  var typing = "" // What was really typed, without the part that was filled in
  var completion: (text: String, url: URL)? // The visited page that the filled-in address stands for

  init(below other: NSWindow? = nil) {
    super.init()
    window.title = "Simple Browser"
    window.isReleasedWhenClosed = false
    window.delegate = self
    window.minSize = NSSize(width: 400, height: 300)
    window.collectionBehavior = .fullScreenPrimary
    window.appearance = NSAppearance(named: .darkAqua)
    window.backgroundColor = Style.back
    window.titleVisibility = .hidden
    window.titlebarAppearsTransparent = true
    window.titlebarSeparatorStyle = .none
    window.toolbarStyle = .unifiedCompact
    window.toolbar = NSToolbar() // Empty: it keeps the title bar on screen in full screen

    strip = TabStrip(self, window: window)
    row = AddressRow(self)
    // Both rows are part of the title bar, so macOS keeps them together in full screen.
    addToTitleBar(strip, .right, Style.stripHeight)
    addToTitleBar(row, .bottom, Style.rowHeight)

    content.wantsLayer = true
    content.layer?.backgroundColor = .black
    message.alignment = .center
    message.textColor = Style.dim
    message.translatesAutoresizingMaskIntoConstraints = false
    content.addSubview(message)
    window.contentView = content
    NSLayoutConstraint.activate([
      message.centerXAnchor.constraint(equalTo: content.centerXAnchor),
      message.topAnchor.constraint(equalTo: content.topAnchor, constant: 96),
      message.widthAnchor.constraint(lessThanOrEqualTo: content.widthAnchor, constant: -48),
    ])
    if let other, !other.styleMask.contains(.fullScreen) {
      window.setFrame(other.frame.offsetBy(dx: 30, dy: -30), display: false)
    } else {
      window.center()
    }
    suggestions.onPick = { [weak self] in self?.open($0.url) }
    window.makeKeyAndOrderFront(nil)
    newTab(nil)
  }

  private func addToTitleBar(_ view: NSView, _ side: NSLayoutConstraint.Attribute, _ height: CGFloat) {
    let accessory = NSTitlebarAccessoryViewController()
    view.frame.size = NSSize(width: window.frame.width, height: height)
    accessory.automaticallyAdjustsSize = false
    accessory.view = view
    accessory.layoutAttribute = side
    accessory.fullScreenMinHeight = height
    window.addTitlebarAccessoryViewController(accessory)
  }

  // MARK: Tabs

  @objc func newTab(_ sender: Any?) {
    let configuration = WKWebViewConfiguration()
    configuration.websiteDataStore = Browser.dataStore
    addTab(configuration)
  }

  @discardableResult private func addTab(_ configuration: WKWebViewConfiguration) -> Tab {
    Describer.add(to: configuration.userContentController)
    configuration.preferences.isElementFullscreenEnabled = true // For videos
    let tab = Tab(configuration)
    tab.page.navigationDelegate = self
    tab.page.uiDelegate = self
    tab.page.frame = content.bounds
    tab.page.autoresizingMask = [.width, .height]
    content.addSubview(tab.page)
    let changed: @Sendable () -> Void = { [weak self] in MainActor.assumeIsolated { self?.update() } }
    tab.watching = [
      tab.page.observe(\.title) { _, _ in changed() },
      tab.page.observe(\.url) { _, _ in changed() },
      tab.page.observe(\.isLoading) { _, _ in changed() },
      tab.page.observe(\.canGoBack) { _, _ in changed() },
      tab.page.observe(\.canGoForward) { _, _ in changed() },
    ]
    tab.view.onSelect = { [weak self, weak tab] in if let tab { self?.select(tab) } }
    tab.view.onClose = { [weak self, weak tab] in if let tab { self?.close(tab) } }
    tabs.append(tab)
    strip.tabs = tabs.map(\.view)
    select(tab)
    return tab
  }

  func select(_ tab: Tab) {
    active = tab
    suggestions.hide()
    showHistory(false)
    row.address.abortEditing()
    update()
    if tab.page.url == nil { focusAddress(nil) } else { window.makeFirstResponder(tab.page) }
  }

  func close(_ tab: Tab) {
    guard let index = tabs.firstIndex(where: { $0 === tab }) else { return }
    tab.dismissSheet()
    if tabs.count == 1 { return window.close() }
    tabs.remove(at: index)
    tab.watching = []
    tab.page.removeFromSuperview() // The last thing that holds on to the page, so this also stops its sound
    strip.tabs = tabs.map(\.view)
    if tab === active { select(tabs[min(index, tabs.count - 1)]) } else { update() }
  }

  @objc func closeTab(_ sender: Any?) { close(active) }
  @objc func nextTab(_ sender: Any?) { step(1) }
  @objc func previousTab(_ sender: Any?) { step(-1) }

  private func step(_ by: Int) {
    let index = tabs.firstIndex { $0 === active }!
    select(tabs[(index + by + tabs.count) % tabs.count])
  }

  private var canReload: Bool { hasPage || active.page.isLoading || !active.typed.isEmpty }
  private var hasPage: Bool { active.page.url != nil || !active.error.isEmpty }

  /// Adds the tab's page to the history, also when a site changes its address without loading a new page.
  /// Going back, reloading, and a site that keeps changing one page's address don't count as visits.
  private func remember(_ tab: Tab, loaded: Bool = false) {
    guard tab.error.isEmpty, let url = tab.page.url, let item = tab.page.backForwardList.currentItem, item.url == url else { return }
    let title = tab.page.title ?? ""
    let known = tab.visited.object(forKey: item) as URL?
    if known == nil || (loaded && known != url) {
      tab.visited.setObject(url as NSURL, forKey: item)
      History.shared.visit(url, title: title)
    } else if known == url, !title.isEmpty || !tab.page.isLoading {
      History.shared.setTitle(title, for: url)
    }
  }

  func update() {
    guard let active else { return }
    for (index, tab) in tabs.enumerated() {
      remember(tab)
      let title = tab.page.title ?? ""
      tab.view.show(!title.isEmpty ? title : tab.page.url?.host ?? "New Tab", icon: tab.icon, selected: tab === active)
      tab.view.line.isHidden = tab === active || index + 1 == tabs.count || tabs[index + 1] === active
      tab.page.isHidden = tab !== active || tab.page.url == nil || !tab.error.isEmpty
    }
    window.title = active.view.title.stringValue
    message.stringValue = active.error
    row.back.isEnabled = active.page.canGoBack
    row.forward.isEnabled = active.page.canGoForward
    row.reload.isEnabled = canReload
    row.reload.isLoading = active.page.isLoading
    row.copy.isEnabled = hasPage
    if row.address.currentEditor() == nil { // Not while an address is being typed
      row.address.stringValue = active.typed.isEmpty ? active.page.url?.absoluteString ?? "" : active.typed
    }
  }

  // MARK: History

  @objc func toggleHistory(_ sender: Any?) { showHistory(history == nil) }

  func showHistory(_ show: Bool) {
    guard show != (history != nil) else { return }
    if show {
      suggestions.hide()
      row.address.abortEditing()
      let view = HistoryView()
      view.onOpen = { [weak self] url, newTab in
        guard let self else { return }
        if newTab { self.newTab(nil) }
        open(url)
      }
      view.onClose = { [weak self] in self?.showHistory(false) }
      view.frame = content.bounds
      view.autoresizingMask = [.width, .height]
      content.addSubview(view)
      history = view
      window.makeKey()
      window.makeFirstResponder(view.search)
    } else {
      history?.removeFromSuperview()
      history = nil
      window.makeFirstResponder(active.page)
    }
    update()
  }

  // MARK: Addresses

  /// What the address field stands for, if it is an address.
  private func typedURL(_ text: String) -> URL? { completion?.text == text ? completion?.url : Browser.url(from: text) }

  @objc func openAddress(_ sender: Any?) {
    let text = row.address.stringValue.trimmingCharacters(in: .whitespaces)
    guard !text.isEmpty else { return }
    if let url = typedURL(text) { return open(url) }
    suggestions.hide()
    showHistory(false)
    window.makeFirstResponder(active.page)
    row.address.abortEditing()
    active.error = "“\(text)” is not a web address."
    active.typed = text
    update()
  }

  func openAddressInNewTab() {
    let text = row.address.stringValue.trimmingCharacters(in: .whitespaces)
    guard let url = typedURL(text) else { return openAddress(nil) }
    newTab(nil)
    open(url)
  }

  func open(_ url: URL) {
    suggestions.hide()
    showHistory(false)
    row.address.abortEditing()
    window.makeFirstResponder(active.page)
    completion = nil
    active.error = ""
    active.typed = ""
    active.page.load(URLRequest(url: url))
    update()
  }

  /// There is no search engine: the text has to be an address.
  static func url(from text: String) -> URL? {
    guard !text.contains(where: \.isWhitespace) else { return nil }
    if text.contains("://") {
      guard let url = URL(string: text), ["http", "https"].contains(url.scheme?.lowercased()), url.host?.isEmpty == false else { return nil }
      return url
    }
    guard let host = URL(string: "http://" + text)?.host, !host.isEmpty else { return nil }
    let local = host == "localhost" || host.hasSuffix(".localhost") || host.contains(":") || host.range(of: #"^\d+(\.\d+){3}$"#, options: .regularExpression) != nil
    return URL(string: (local ? "http://" : "https://") + text)
  }

  @objc func focusAddress(_ sender: Any?) {
    // In full screen, macOS moves the title bar to a window of its own.
    row.address.window?.makeKey()
    row.address.selectText(nil)
  }

  @objc func copyForAI(_ sender: Any?) {
    let tab = active!
    Task {
      var result = "Couldn't copy"
      if let text = await Describer.describe(tab) {
        clipboard.clearContents()
        clipboard.setString(text, forType: .string)
        result = "Copied, about \((text.utf16.count + 39) / 40 * 10) tokens" // About 4 characters each
      }
      row.showCopy(result)
      copyShown += 1
      let shown = copyShown
      try? await Task.sleep(for: .seconds(2.5))
      if shown == copyShown { row.showCopy("Copy for AI") }
    }
  }

  @objc func goBack(_ sender: Any?) { active.page.goBack() }
  @objc func goForward(_ sender: Any?) { active.page.goForward() }
  /// An address that is still on its way: the page before it is the one on screen.
  private var pending: URL? {
    active.page.isLoading && active.page.url != active.page.backForwardList.currentItem?.url ? active.page.url : nil
  }

  // Not called reload: WKWebView has its own, which would get the menu's Cmd+R first.
  @objc func reloadPage(_ sender: Any?) {
    if let url = pending ?? Browser.url(from: active.typed) { active.page.load(URLRequest(url: url)) } // Not the page before it
    else if active.typed.isEmpty { active.page.reload() }
  }

  @objc func reloadOrStop(_ sender: Any?) {
    guard active.page.isLoading else { return reloadPage(sender) }
    if let pending { active.typed = pending.absoluteString } // Keep it, so it can be tried again
    active.page.stopLoading()
    update()
  }

  func validateMenuItem(_ item: NSMenuItem) -> Bool {
    switch item.action {
    case #selector(goBack): active.page.canGoBack
    case #selector(goForward): active.page.canGoForward
    case #selector(reloadPage): canReload
    case #selector(copyForAI): hasPage
    default: true
    }
  }

  // MARK: Pages

  func webView(_ page: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
    if action.targetFrame?.isMainFrame == true { tabs.first { $0.page === page }?.request = action.request }
    decisionHandler(action.shouldPerformDownload ? .download : .allow)
  }

  /// Saves only what the site sends as a file, or what can't be shown. Everything else is a page.
  func webView(_ page: WKWebView, decidePolicyFor response: WKNavigationResponse, decisionHandler: @escaping @MainActor (WKNavigationResponsePolicy) -> Void) {
    let web = ["http", "https"].contains(response.response.url?.scheme ?? "http")
    let answer = response.response as? HTTPURLResponse
    // When WebKit moves a page to another process, the answer can get there without its status and type.
    if web, answer?.statusCode ?? 0 == 0 {
      decisionHandler(.cancel)
      if response.isForMainFrame, let tab = tabs.first(where: { $0.page === page }) { askAgain(tab) }
      return
    }
    if response.isForMainFrame { tabs.first { $0.page === page }?.askedAgain = false }
    if let answer, [204, 205].contains(answer.statusCode) { return decisionHandler(.cancel) } // Nothing to show, so stay on the page
    let isFile = (answer?.value(forHTTPHeaderField: "Content-Disposition") ?? "").lowercased().hasPrefix("attachment")
    decisionHandler(isFile || !response.canShowMIMEType ? .download : .allow)
  }

  /// Once, and never for a form that was sent, as that could send it twice.
  private func askAgain(_ tab: Tab) {
    guard let request = tab.request else { return }
    if !tab.askedAgain, request.httpMethod ?? "GET" == "GET" {
      tab.askedAgain = true
      tab.page.load(request)
    } else {
      tab.askedAgain = false
      tab.error = "The page didn’t arrive. Reload to try again."
      tab.typed = request.url?.absoluteString ?? ""
      update()
    }
  }

  func webView(_ page: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) { save(download, from: page) }
  func webView(_ page: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) { save(download, from: page) }

  private func save(_ download: WKDownload, from page: WKWebView) {
    Download.start(download, in: self)
    // A tab that was opened only for the download has nothing to show.
    if tabs.count > 1, page.backForwardList.currentItem == nil, let tab = tabs.first(where: { $0.page === page }) { close(tab) }
  }

  func webView(_ page: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
    guard let tab = tabs.first(where: { $0.page === page }) else { return }
    tab.error = ""
    if tab === active { showHistory(false) }
    update()
  }

  func webView(_ page: WKWebView, didCommit navigation: WKNavigation!) {
    guard let tab = tabs.first(where: { $0.page === page }) else { return }
    tab.typed = ""
    remember(tab, loaded: true)
    let site = page.url?.host ?? ""
    if site != tab.iconSite { tab.icon = nil } // Keep it within a site, so it doesn't flicker
    tab.iconSite = site
    update()
  }

  func webView(_ page: WKWebView, didFinish navigation: WKNavigation!) {
    guard let tab = tabs.first(where: { $0.page === page }) else { return }
    Task {
      let site = tab.iconSite
      let icon = await SiteIcon.load(for: page)
      guard tab.iconSite == site, let icon else { return } // The tab may have moved on
      tab.icon = icon
      SiteIcon.remember(icon, for: site)
      update()
    }
  }

  func webView(_ page: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
    let error = error as NSError
    if error.code == NSURLErrorCancelled || (error.domain == "WebKitErrorDomain" && error.code == 102) { return } // Stopped, or not a page
    guard let tab = tabs.first(where: { $0.page === page }) else { return }
    tab.error = error.localizedDescription
    tab.typed = (error.userInfo[NSURLErrorFailingURLErrorKey] as? URL)?.absoluteString ?? ""
    update()
  }

  // A link that asks for a new window opens in a new tab.
  func webView(_ page: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
    addTab(configuration).page
  }

  // No camera or microphone. The app never asks macOS for the location either, so pages can't get that.
  func webView(_ page: WKWebView, requestMediaCapturePermissionFor origin: WKSecurityOrigin, initiatedByFrame frame: WKFrameInfo, type: WKMediaCaptureType, decisionHandler: @escaping @MainActor (WKPermissionDecision) -> Void) { decisionHandler(.deny) }

  func webViewDidClose(_ page: WKWebView) { if let tab = tabs.first(where: { $0.page === page }) { close(tab) } }

  // MARK: Window

  func windowDidMove(_ notification: Notification) { suggestions.hide() }
  func windowDidResignKey(_ notification: Notification) { suggestions.hide() }
  func windowWillEnterFullScreen(_ notification: Notification) { suggestions.hide() }

  func windowDidResize(_ notification: Notification) {
    suggestions.hide()
    fitBars()
  }

  private func fitBars() {
    for bar in [strip, row] as [NSView?] { bar?.frame.size.width = window.frame.width } // Not there yet when the window is first made
  }

  func windowWillClose(_ notification: Notification) {
    suggestions.hide()
    for tab in tabs { tab.dismissSheet(); tab.watching = []; tab.page.removeFromSuperview() }
    onClose()
  }

  func windowDidEnterFullScreen(_ notification: Notification) {
    useFullScreenButtons(true)
    fitBars() // macOS gives them their old width back on the way in
  }

  func windowDidExitFullScreen(_ notification: Notification) { fitBars() }
  func windowWillExitFullScreen(_ notification: Notification) {
    suggestions.hide()
    useFullScreenButtons(false)
  }

  func windowDidFailToExitFullScreen(_ window: NSWindow) { useFullScreenButtons(true) }

  private func useFullScreenButtons(_ on: Bool) {
    for kind in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] { window.standardWindowButton(kind)?.isHidden = on }
    strip.fullScreenButtons.forEach { $0.isHidden = !on }
  }
}
