import WebKit

/// What a page can ask the person: messages, questions, files and a sign-in.
extension Browser {
  /// Shows one sheet at a time, and always calls `done` once: closing the tab or window counts as Cancel.
  private func show(_ alert: NSAlert, for page: WKWebView, done: @escaping @MainActor (Bool) -> Void) {
    guard let tab = present(page) else { return done(false) }
    tab.sheet = alert.window
    alert.beginSheetModal(for: window) { [weak tab] answer in
      tab?.sheet = nil
      done(answer == .alertFirstButtonReturn)
    }
  }

  /// Brings the page's tab forward, unless the window is closed or already showing a sheet.
  private func present(_ page: WKWebView) -> Tab? {
    guard window.isVisible || window.isMiniaturized, window.attachedSheet == nil, let tab = tabs.first(where: { $0.page === page }) else { return nil }
    if tab !== active { select(tab) }
    return tab
  }

  private func alert(from frame: WKFrameInfo, _ message: String, buttons: [String]) -> NSAlert {
    let origin = frame.securityOrigin
    let alert = NSAlert()
    alert.messageText = origin.host.isEmpty ? "This page says" : "\(origin.host)\(origin.port == 0 ? "" : ":\(origin.port)") says"
    alert.informativeText = String(message.prefix(2000))
    buttons.forEach { alert.addButton(withTitle: $0) }
    return alert
  }

  func webView(_ page: WKWebView, runJavaScriptAlertPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping @MainActor () -> Void) {
    show(alert(from: frame, message, buttons: ["OK"]), for: page) { _ in completionHandler() }
  }

  func webView(_ page: WKWebView, runJavaScriptConfirmPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping @MainActor (Bool) -> Void) {
    show(alert(from: frame, message, buttons: ["OK", "Cancel"]), for: page, done: completionHandler)
  }

  func webView(_ page: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String, defaultText: String?, initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping @MainActor (String?) -> Void) {
    let alert = alert(from: frame, prompt, buttons: ["OK", "Cancel"])
    let field = NSTextField(string: defaultText ?? "")
    field.frame.size.width = 260
    alert.accessoryView = field
    alert.window.initialFirstResponder = field
    show(alert, for: page) { completionHandler($0 ? field.stringValue : nil) }
  }

  func webView(_ page: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters, initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping @MainActor ([URL]?) -> Void) {
    guard let tab = present(page) else { return completionHandler(nil) }
    let panel = NSOpenPanel()
    panel.allowsMultipleSelection = parameters.allowsMultipleSelection
    panel.canChooseDirectories = parameters.allowsDirectories
    tab.sheet = panel
    panel.beginSheetModal(for: window) { [weak tab] answer in
      tab?.sheet = nil
      completionHandler(answer == .OK ? panel.urls : nil)
    }
  }

  /// A site's own name and password box. Anything else, such as a bad certificate, is left to macOS, which refuses it.
  func webView(_ page: WKWebView, didReceive challenge: URLAuthenticationChallenge, completionHandler: @escaping @MainActor (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
    let space = challenge.protectionSpace
    guard [NSURLAuthenticationMethodHTTPBasic, NSURLAuthenticationMethodHTTPDigest].contains(space.authenticationMethod) else {
      return completionHandler(.performDefaultHandling, nil)
    }
    let alert = NSAlert()
    alert.messageText = "Sign in to \(space.host):\(space.port)"
    alert.informativeText = (challenge.previousFailureCount > 0 ? "That name or password was not accepted. " : "")
      + (space.receivesCredentialSecurely ? "" : "Your password will be sent without encryption.")
    ["Sign In", "Cancel"].forEach { alert.addButton(withTitle: $0) }
    let name = NSTextField(), password = NSSecureTextField()
    name.placeholderString = "Name"
    password.placeholderString = "Password"
    name.frame = NSRect(x: 0, y: 32, width: 260, height: 24)
    password.frame = NSRect(x: 0, y: 0, width: 260, height: 24)
    name.nextKeyView = password
    let fields = NSView(frame: NSRect(x: 0, y: 0, width: 260, height: 56))
    fields.subviews = [name, password]
    alert.accessoryView = fields
    alert.window.initialFirstResponder = name
    show(alert, for: page) { signIn in
      if signIn { completionHandler(.useCredential, URLCredential(user: name.stringValue, password: password.stringValue, persistence: .forSession)) }
      else { completionHandler(.performDefaultHandling, nil) }
    }
  }
}
