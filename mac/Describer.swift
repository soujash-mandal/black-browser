import WebKit

/// Describes a tab as plain text, so it can be pasted into an AI chat instead of a screenshot.
/// The work is done by describe.js.
@MainActor enum Describer {
  static let world = WKContentWorld.world(name: "describe") // Pages can't see or change what runs in here

  /// describe.js was written for Electron and expects its way of sending messages, so give it the same thing here.
  private static let script: WKUserScript = {
    let file = Bundle.main.url(forResource: "describe", withExtension: "js")!
    let source = """
      (() => {
        let describe, result;
        const require = () => ({ ipcRenderer: {
          on: (_name, run) => { describe = run; },
          send: (name, value) => { if (name === 'described') result = value; else webkit.messageHandlers.clicked.postMessage(value); },
        } });
        globalThis.describeTab = () => { describe(); return result; };
        \(try! String(contentsOf: file, encoding: .utf8))
      })();
      """
    return WKUserScript(source: source, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: world)
  }()

  static func add(to controller: WKUserContentController) {
    // A tab opened by a page starts with that page's settings, so clear them first.
    controller.removeAllUserScripts()
    controller.removeAllScriptMessageHandlers()
    controller.addUserScript(script)
    controller.add(ClickHandler(), contentWorld: world, name: "clicked")
  }

  static func describe(_ tab: Tab) async -> String? {
    let intro = "This is what I'm looking at in my web browser, described as text."
    if !tab.error.isEmpty {
      return "\(intro)\n\nAddress: \(tab.typed.prefix { $0 != "?" && $0 != "#" })\n\(tab.error)"
    }
    guard let info = await ask(tab.page), let address = info["url"] as? String else { return nil }
    let text = { (key: String) in (info[key] as? String).flatMap { $0.isEmpty ? nil : $0 } }
    var lines = ["\(intro) Links are in [brackets].", "", "Page: \(text("title") ?? "Untitled")", "Address: \(address)"]
    if let scroll = info["scroll"] as? Int { lines.append("Scrolled: \(scroll)% of the way down") }
    if let clicked = tab.clicked { lines.append("Last click: \(clicked.what)" + (clicked.url == address ? "" : " (on \(clicked.url))")) }
    if let selected = text("selected") { lines.append("Selected text: \"\(selected)\"") }
    lines += ["", "On screen:", text("screen") ?? "(no text)"]
    return lines.joined(separator: "\n")
  }

  /// Gives up after 3 seconds, in case the page is stuck.
  private static func ask(_ page: WKWebView) async -> [String: Any]? {
    await withCheckedContinuation { continuation in
      var waiting = true
      let answer = { (info: [String: Any]?) in
        if waiting { waiting = false; continuation.resume(returning: info) }
      }
      page.evaluateJavaScript("describeTab()", in: nil, in: world) { answer((try? $0.get()) as? [String: Any]) }
      DispatchQueue.main.asyncAfter(deadline: .now() + 3) { answer(nil) }
    }
  }
}

private final class ClickHandler: NSObject, WKScriptMessageHandler {
  func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
    guard let click = message.body as? [String: String], let what = click["what"], let url = click["url"],
          let browser = message.webView?.navigationDelegate as? Browser else { return }
    browser.tabs.first { $0.page === message.webView }?.clicked = (what, url)
  }
}
