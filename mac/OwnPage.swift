import WebKit

/// The app's own pages, such as simple-browser://collections. WebKit loads an empty page for each, so its tab, address, Back and Forward
/// work as for any other. The app shows a view of its own over it, or for home the same as in an empty tab.
enum OwnPage: String {
  case home, collections, history, extensions, settings
  static let scheme = "simple-browser"

  init?(_ url: URL?) {
    guard let url, OwnPage.has(url), let parts = URLComponents(url: url, resolvingAgainstBaseURL: false), ["", "/"].contains(parts.path),
          parts.query == nil, parts.fragment == nil, parts.user == nil, parts.port == nil, let name = parts.host?.lowercased(),
          let page = name == "videos" ? OwnPage.collections : OwnPage(rawValue: name) else { return nil } // The old name of that page
    self = page
  }

  static func has(_ url: URL?) -> Bool { url?.scheme?.lowercased() == scheme }

  var url: URL { URL(string: "\(OwnPage.scheme)://\(rawValue)")! }
  var title: String { self == .home ? "New Tab" : rawValue.capitalized }
  var icon: NSImage? { NSImage(systemSymbolName: self == .home ? "house" : self == .collections ? "rectangle.stack" : self == .history ? "clock" : self == .extensions ? "puzzlepiece.extension" : "gearshape", accessibilityDescription: nil) }
}

/// What is shown over one of these pages.
@MainActor protocol OwnView: BarView {
  func focus()
  func refresh()
  func stop() // Before it is taken away
}

final class OwnPageLoader: NSObject, WKURLSchemeHandler {
  static let shared = OwnPageLoader()

  func webView(_ page: WKWebView, start task: WKURLSchemeTask) {
    guard let url = task.request.url, let own = OwnPage(url) else { return task.didFailWithError(URLError(.badURL)) }
    let text = Data("<!doctype html><title>\(own.title)</title><style>body { background: #fff } @media (prefers-color-scheme: dark) { body { background: #171717 } }</style><body>".utf8)
    task.didReceive(URLResponse(url: url, mimeType: "text/html", expectedContentLength: text.count, textEncodingName: "utf-8"))
    task.didReceive(text)
    task.didFinish()
  }
  func webView(_ page: WKWebView, stop task: WKURLSchemeTask) {}
}
