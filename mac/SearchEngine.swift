import AppKit

/// Where words typed in the address field go, for the whole app.
@MainActor enum SearchEngine: String, CaseIterable {
  case duckDuckGo = "duckduckgo", google, bing, brave // Also the names of the logo files
  static let changed = Notification.Name("SearchEngineChanged")

  static var chosen: SearchEngine {
    get { UserDefaults.standard.string(forKey: "searchEngine").flatMap(SearchEngine.init) ?? .duckDuckGo }
    set {
      UserDefaults.standard.set(newValue.rawValue, forKey: "searchEngine")
      NotificationCenter.default.post(name: changed, object: nil)
    }
  }

  var title: String {
    switch self {
    case .duckDuckGo: return "DuckDuckGo"
    case .google: return "Google"
    case .bing: return "Bing"
    case .brave: return "Brave Search"
    }
  }

  /// The text goes at the end.
  var address: String {
    switch self {
    case .duckDuckGo: return "https://duckduckgo.com/?q="
    case .google: return "https://www.google.com/search?q="
    case .bing: return "https://www.bing.com/search?q="
    case .brave: return "https://search.brave.com/search?q="
    }
  }

  /// They come with the app, so they are there at once and no site is asked for them.
  var logo: NSImage? { SearchEngine.logos[self] }
  private static let logos: [SearchEngine: NSImage] = Dictionary(uniqueKeysWithValues: allCases.compactMap { engine in
    guard let image = Bundle.main.url(forResource: engine.rawValue, withExtension: "png").flatMap(NSImage.init) else { return nil }
    image.size = NSSize(width: 16, height: 16)
    return (engine, image)
  })
}
