import WebKit

/// The bars take their colour from the top of the page, as in Apple Music, so they blend into it. The tabs at a side are on glass in the site's main colour.
enum BarColor {
  /// The colour itself if the names can be read on it, or else a slightly darker or lighter one. And if the names on it are light or dark. Nothing for the app's own pages, which follow the theme.
  /// On a dark page it stays dark, or it would glare.
  static func fit(_ color: NSColor?, onDark: Bool = false) -> (color: NSColor, look: NSAppearance?) {
    guard let color = color?.usingColorSpace(.sRGB) else { return (Style.ground, nil) }
    for step in 0...20 {
      let part = CGFloat(step) / 20
      if let dark = color.blended(withFraction: part, of: .black), isReadable(0.9, 7.5, on: dark) { return (dark, NSAppearance(named: .darkAqua)) }
      if !onDark, let light = color.blended(withFraction: part, of: .white), isReadable(0.28, 5.5, on: light) { return (light, NSAppearance(named: .aqua)) }
    }
    return (Style.ground, nil)
  }

  /// For names in this grey, as in `Style.onGlass`. Glass takes some of the contrast away, most of all from a dark colour.
  private static func isReadable(_ grey: CGFloat, _ contrast: CGFloat, on back: NSColor) -> Bool {
    func linear(_ part: CGFloat) -> CGFloat { part <= 0.04045 ? part / 12.92 : pow((part + 0.055) / 1.055, 2.4) }
    guard let back = back.usingColorSpace(.sRGB) else { return false }
    let light = 0.2126 * linear(back.redComponent) + 0.7152 * linear(back.greenComponent) + 0.0722 * linear(back.blueComponent), name = linear(grey)
    return (max(light, name) + 0.05) / (min(light, name) + 0.05) >= contrast
  }

  /// The colour at the top of the page, and the site's main colour if it has one.
  @MainActor static func read(_ page: WKWebView, _ answer: @escaping @MainActor (_ top: NSColor, _ main: NSColor?) -> Void) {
    page.evaluateJavaScript(script, in: nil, in: Describer.world) { result in
      guard let found = (try? result.get()) as? [[Double]], let top = color(found.first) else { return }
      answer(top, color(found.last))
    }
  }
  private static func color(_ parts: [Double]?) -> NSColor? {
    guard let parts, parts.count >= 3 else { return nil }
    return NSColor(srgbRed: parts[0] / 255, green: parts[1] / 255, blue: parts[2] / 255, alpha: 1)
  }

  /// A canvas turns every way to write a colour into numbers.
  /// The main colour is the strong one that most of the buttons, borders and areas in view have, so not one from a picture. Without any, it is the page's `theme-color`.
  private static let script = """
    (() => {
      const canvas = document.createElement('canvas').getContext('2d', { willReadFrequently: true })
      canvas.canvas.width = canvas.canvas.height = 1
      const known = new Map()
      const read = text => {
        if (!known.has(text)) {
          canvas.clearRect(0, 0, 1, 1)
          canvas.fillStyle = '#0000'
          canvas.fillStyle = text
          canvas.fillRect(0, 0, 1, 1)
          known.set(text, [...canvas.getImageData(0, 0, 1, 1).data])
        }
        return known.get(text)
      }
      const top = () => {
        const places = [document.body] // Last, as its colour also fills what it doesn't cover itself
        for (let at = document.elementFromPoint(innerWidth / 2, 4); at; at = at.parentElement) places.splice(-1, 0, at)
        for (const at of places.filter(Boolean)) {
          const color = read(getComputedStyle(at).backgroundColor)
          if (color[3] > 200) return color
        }
        if (document.readyState === 'loading') return null
        const isDark = getComputedStyle(document.documentElement).colorScheme.includes('dark') && matchMedia('(prefers-color-scheme: dark)').matches
        return isDark ? [0, 0, 0, 255] : [255, 255, 255, 255]
      }
      const strong = color => {
        const most = Math.max(...color.slice(0, 3)), least = Math.min(...color.slice(0, 3))
        return color[3] > 200 && most > 70 && (most - least) / most > 0.45
      }
      const hue = ([r, g, b]) => Math.atan2(Math.sqrt(3) * (g - b), 2 * r - g - b) * 180 / Math.PI
      const main = () => {
        const seen = new Map(), step = 24
        for (let y = step / 2; y < innerHeight; y += step) for (let x = step / 2; x < innerWidth; x += step) {
          for (let at = document.elementFromPoint(x, y); at; at = at.parentElement) {
            if (/^(img|video|canvas|iframe|picture)$/i.test(at.tagName)) break
            let has = seen.get(at)
            if (!has) {
              const style = getComputedStyle(at), back = read(style.backgroundColor)
              const fills = [back, ...(style.backgroundImage.match(/(rgba?|color|oklch|oklab|lab|lch)\\([^()]*\\)/g) || []).map(read)]
              const edge = parseFloat(style.borderTopWidth) >= 1 ? read(style.borderTopColor) : back
              seen.set(at, has = { hits: 0, colors: new Map([[edge, 0.25], ...fills.map(color => [color, 1])].filter(([color]) => strong(color))), fills: back[3] > 200 || style.backgroundImage !== 'none' })
            }
            has.hits++
            if (has.fills) break
          }
        }
        const found = new Map()
        for (const { hits, colors } of seen.values()) for (const [color, share] of colors) found.set(color, (found.get(color) || 0) + share * Math.min(hits, 20)) // One large area is not everything
        const near = color => {
          let sum = 0
          for (const [other, count] of found) { const turn = Math.abs(hue(color) - hue(other)); if (Math.min(turn, 360 - turn) < 25) sum += count }
          return sum + found.get(color) / 1000
        }
        const best = [...found.keys()].map(color => [near(color), color]).sort((a, b) => b[0] - a[0])[0]
        if (best && best[0] >= 2) return best[1]
        const named = document.querySelector('meta[name="theme-color"]')
        return named && strong(read(named.content)) ? read(named.content) : []
      }
      const first = top()
      return first && [first, main()]
    })()
    """
}
