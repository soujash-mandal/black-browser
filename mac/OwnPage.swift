import WebKit

/// The app's own pages, such as simple-browser://videos. WebKit loads an empty page for each, so its tab, address, Back and Forward
/// work as for any other. The app shows a view of its own over it.
enum OwnPage: String {
  case videos, history
  static let scheme = "simple-browser"

  init?(_ url: URL?) {
    guard let url, OwnPage.has(url), let parts = URLComponents(url: url, resolvingAgainstBaseURL: false), ["", "/"].contains(parts.path),
          parts.query == nil, parts.fragment == nil, parts.user == nil, parts.port == nil, let page = OwnPage(rawValue: parts.host?.lowercased() ?? "") else { return nil }
    self = page
  }

  static func has(_ url: URL?) -> Bool { url?.scheme?.lowercased() == scheme }

  var url: URL { URL(string: "\(OwnPage.scheme)://\(rawValue)")! }
  var title: String { self == .videos ? "Saved Videos" : "History" }
  var icon: NSImage? { NSImage(systemSymbolName: self == .videos ? "play.rectangle" : "clock", accessibilityDescription: nil) }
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
    let text = Data("<!doctype html><title>\(own.title)</title><body style=\"background: #171717\">".utf8)
    task.didReceive(URLResponse(url: url, mimeType: "text/html", expectedContentLength: text.count, textEncodingName: "utf-8"))
    task.didReceive(text)
    task.didFinish()
  }
  func webView(_ page: WKWebView, stop task: WKURLSchemeTask) {}
}
