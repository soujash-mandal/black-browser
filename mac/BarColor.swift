import WebKit

/// The tabs, the address row and the bookmarks take their colour from the top of the page, as in Apple Music, so they blend into it.
enum BarColor {
  /// A page's own colour if the names can be read on it, or else a darker or lighter one. Nothing for the app's own pages.
  static func fit(_ page: NSColor?) -> NSColor {
    guard let page = page?.usingColorSpace(.sRGB) else { return Style.ground }
    let hue = page.hueComponent, bright = page.brightnessComponent
    let strength = page.saturationComponent * min(1, bright / 0.15) // Almost black has no colour that anyone sees
    return Style.color(
      isReadable(0.78, on: page) ? page : NSColor(hue: hue, saturation: 0.7 * strength, brightness: 0.11 + 0.13 * max(bright, strength), alpha: 1),
      isReadable(0.28, on: page) ? page : NSColor(hue: hue, saturation: 0.15 * strength, brightness: 0.89 + 0.04 * max(bright, strength), alpha: 1))
  }

  /// For names in this grey, as in `Style.onGlass`. Glass takes a little of the contrast away.
  private static func isReadable(_ grey: CGFloat, on page: NSColor) -> Bool {
    func linear(_ part: CGFloat) -> CGFloat { part <= 0.04045 ? part / 12.92 : pow((part + 0.055) / 1.055, 2.4) }
    let back = 0.2126 * linear(page.redComponent) + 0.7152 * linear(page.greenComponent) + 0.0722 * linear(page.blueComponent), name = linear(grey)
    return (max(back, name) + 0.05) / (min(back, name) + 0.05) >= 5.5
  }

  /// The colour at the top of the page. Not its `themeColor`, which can be another one.
  @MainActor static func read(_ page: WKWebView, _ answer: @escaping @MainActor (NSColor) -> Void) {
    page.evaluateJavaScript(top, in: nil, in: Describer.world) { result in
      guard let parts = (try? result.get()) as? [Double], parts.count == 4 else { return }
      answer(NSColor(srgbRed: parts[0] / 255, green: parts[1] / 255, blue: parts[2] / 255, alpha: 1))
    }
  }

  /// A canvas turns every way to write a colour into numbers.
  private static let top = """
    (() => {
      const canvas = document.createElement('canvas').getContext('2d', { willReadFrequently: true })
      canvas.canvas.width = canvas.canvas.height = 1
      const places = [document.body] // Last, as its colour also fills what it doesn't cover itself
      for (let at = document.elementFromPoint(innerWidth / 2, 4); at; at = at.parentElement) places.splice(-1, 0, at)
      for (const at of places.filter(Boolean)) {
        canvas.clearRect(0, 0, 1, 1)
        canvas.fillStyle = getComputedStyle(at).backgroundColor
        canvas.fillRect(0, 0, 1, 1)
        const color = [...canvas.getImageData(0, 0, 1, 1).data]
        if (color[3] > 200) return color
      }
      if (document.readyState === 'loading') return null
      const isDark = getComputedStyle(document.documentElement).colorScheme.includes('dark') && matchMedia('(prefers-color-scheme: dark)').matches
      return isDark ? [0, 0, 0, 255] : [255, 255, 255, 255]
    })()
    """
}
