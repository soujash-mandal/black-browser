import WebKit

/// Finds a site's icon, asking only the site itself, and keeps those of the sites in the history.
@MainActor enum SiteIcon {
  private static let session = URLSession(configuration: .ephemeral) // Keeps no cookies
  private static let globe = NSImage(systemSymbolName: "globe", accessibilityDescription: nil)
  private static let writer = DispatchQueue(label: "icons")
  private static var known: [String: NSImage?] = [:] // By site, also when there is none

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

  // MARK: Kept icons

  /// The site a host belongs to, the same with and without www.
  static func site(of host: String?) -> String {
    let host = host?.lowercased() ?? ""
    return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
  }

  /// The icon if it is known, or a globe. It never asks a site for one.
  static func known(for url: URL?) -> NSImage? {
    let site = site(of: url?.host)
    if known[site] == nil { known[site] = .some(History.shared.has(site) ? read(site) : nil) }
    return known[site]! ?? globe
  }

  private static var letters: [String: NSImage] = [:]
  private static let paints: [NSColor] = [.systemBlue, .systemPink, .systemOrange, .systemGreen, .systemPurple, .systemTeal, .systemIndigo, .systemRed]

  /// For a shortcut: its icon, or the first letter of its name on a colour until the site was visited.
  static func face(of bookmark: Bookmark) -> NSImage? {
    let icon = known(for: bookmark.url)
    guard icon === globe, let letter = bookmark.title.first(where: { $0.isLetter || $0.isNumber })?.uppercased() else { return icon }
    let site = site(of: bookmark.url.host), key = letter + site
    if let image = letters[key] { return image }
    let paint = paints[site.utf8.reduce(0) { ($0 * 31 + Int($1)) % 9973 } % paints.count] // The same one each time
    let image = NSImage(size: NSSize(width: 32, height: 32), flipped: false) { all in
      paint.setFill()
      NSBezierPath(roundedRect: all, xRadius: 7, yRadius: 7).fill()
      let text = NSAttributedString(string: letter, attributes: [.font: NSFont.systemFont(ofSize: 20, weight: .semibold), .foregroundColor: NSColor.white]), size = text.size()
      text.draw(at: NSPoint(x: (all.width - size.width) / 2, y: (all.height - size.height) / 2))
      return true
    }
    letters[key] = image
    return image
  }

  static func remember(_ icon: NSImage, for host: String) {
    let site = site(of: host)
    guard History.shared.has(site) else { return }
    known[site] = icon
    // Drawn anew at one small size, so nothing of the site's own file is kept.
    guard let file = file(site), let small = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 32, pixelsHigh: 32, bitsPerSample: 8, samplesPerPixel: 4,
                                                              hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return }
    small.size = NSSize(width: 16, height: 16)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: small)
    NSGraphicsContext.current?.imageInterpolation = .high
    icon.draw(in: NSRect(x: 0, y: 0, width: 16, height: 16))
    NSGraphicsContext.restoreGraphicsState()
    guard let data = small.representation(using: .png, properties: [:]) else { return }
    writer.async {
      PrivateFile.write(data, to: file)
      trim(file.deletingLastPathComponent())
    }
  }

  static func forget(_ site: String) {
    known[site] = nil
    if let file = file(site) { writer.async { try? FileManager.default.removeItem(at: file) } }
  }

  static func forgetAll() {
    known = [:]
    if let folder { writer.async { try? FileManager.default.removeItem(at: folder) } }
  }

  /// Returns when everything is written, for when the app quits.
  static func finish() { writer.sync {} }

  nonisolated static let limit = 1000
  private static var folder: URL? { History.shared.folder?.appendingPathComponent("icons") }

  /// Past the limit, the icons of the sites that were not visited for longest go.
  nonisolated private static func trim(_ folder: URL) {
    let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
    guard files.count > limit else { return }
    let dated = files.map { ($0, (try? $0.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast) }
    for (file, _) in dated.sorted(by: { $0.1 < $1.1 }).prefix(files.count - limit) { try? FileManager.default.removeItem(at: file) }
  }

  /// Only letters, digits, dots and dashes stay as they are, so a name can't lead to another folder.
  private static func file(_ site: String) -> URL? {
    let plain = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyz0123456789.-")
    guard !site.isEmpty, let name = site.addingPercentEncoding(withAllowedCharacters: plain), name.utf8.count < 250 else { return nil }
    return folder?.appendingPathComponent(name + ".png")
  }

  /// Takes only what `remember` could have written: a small PNG of the right size.
  private static func read(_ site: String) -> NSImage? {
    guard let file = file(site), let about = try? file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
          about.isRegularFile == true, about.fileSize ?? .max < 20_000,
          let data = try? Data(contentsOf: file), data.starts(with: [0x89, 0x50, 0x4E, 0x47]),
          let image = NSBitmapImageRep(data: data), image.pixelsWide == 32, image.pixelsHigh == 32 else { return nil }
    let icon = NSImage(size: NSSize(width: 16, height: 16))
    image.size = icon.size
    icon.addRepresentation(image)
    return icon
  }
}
