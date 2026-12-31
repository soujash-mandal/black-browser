import WebKit

/// Finds a site's icon, asking only the site itself.
@MainActor enum SiteIcon {
  private static var known: [String: NSImage] = [:] // By site, for lists, until the app quits
  private static let other = NSImage(systemSymbolName: "globe", accessibilityDescription: nil)

  static func remember(_ icon: NSImage, for site: String) { known[site] = icon }
  static func known(for url: URL) -> NSImage? { known[url.host ?? ""] ?? other }

  private static let session = URLSession(configuration: .ephemeral) // Keeps no cookies

  static func load(for page: WKWebView) async -> NSImage? {
    let find = """
      [...document.querySelectorAll('link[rel~="icon" i]')].map((link) => link.href)
        .concat(/^http/.test(location.protocol) ? [new URL('/favicon.ico', location.href).href] : [])
      """
    guard let links = try? await page.evaluateJavaScript(find, contentWorld: Describer.world) as? [String] else { return nil }
    for link in links {
      guard let url = URL(string: link), ["http", "https", "data"].contains(url.scheme) else { continue }
      let request = URLRequest(url: url, timeoutInterval: 10)
      guard let (data, response) = try? await session.data(for: request), data.count < 300_000,
            (response as? HTTPURLResponse)?.statusCode ?? 200 == 200, let image = NSImage(data: data), image.isValid else { continue }
      image.size = NSSize(width: 16, height: 16)
      return image
    }
    return nil
  }
}
