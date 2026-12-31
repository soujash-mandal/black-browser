import WebKit

/// Tells when a page starts or stops making sound, in any of its frames. Muted videos don't count.
/// WebKit knows this on the Mac but doesn't list it. If it ever goes away, tabs just show no sound icon for pages.
final class PageSound: NSObject {
  private static let key = "_isPlayingAudio"
  private let page: WKWebView
  private let onChange: @MainActor () -> Void
  private let isKnown: Bool

  init(_ page: WKWebView, onChange: @escaping @MainActor () -> Void) {
    self.page = page
    self.onChange = onChange
    isKnown = page.responds(to: Selector((PageSound.key)))
    super.init()
    if isKnown { page.addObserver(self, forKeyPath: PageSound.key, context: nil) }
  }
  deinit { if isKnown { page.removeObserver(self, forKeyPath: PageSound.key) } }

  var isPlaying: Bool { isKnown && page.value(forKey: PageSound.key) as? Bool == true }

  override func observeValue(forKeyPath keyPath: String?, of object: Any?, change: [NSKeyValueChangeKey: Any]?, context: UnsafeMutableRawPointer?) {
    DispatchQueue.main.async { [onChange] in onChange() }
  }
}
