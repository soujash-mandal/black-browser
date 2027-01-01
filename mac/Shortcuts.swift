import AppKit

/// The sites that were saved to last, below the logo of an empty tab.
final class Shortcuts: ColorView {
  static let size = NSSize(width: 104, height: 76), above: CGFloat = 28, most = 6
  var onOpen: (URL, NSEvent?) -> Void = { _, _ in }
  private var tiles: [SiteTile] = []
  var isEmpty: Bool { tiles.isEmpty }

  func show(_ sites: [(site: String, home: URL)]) {
    let icons = sites.map { SiteIcon.known(for: $0.home) ?? TabView.noIcon }
    if tiles.map(\.home) == sites.map(\.home), zip(tiles, icons).allSatisfy({ $0.icon.image === $1 }) { return }
    tiles.forEach { $0.removeFromSuperview() }
    tiles = zip(sites, icons).map { site, icon in
      let tile = SiteTile(site.site, site.home, icon)
      tile.onOpen = { [weak self] event in self?.onOpen(site.home, event) }
      addSubview(tile)
      return tile
    }
    needsLayout = true
  }

  /// In a narrow window, only those that fit.
  override func layout() {
    super.layout()
    let step = Shortcuts.size.width + Style.gap
    let count = min(tiles.count, max(1, Int((bounds.width - Style.gap) / step)))
    let start = (bounds.width - CGFloat(count) * step + Style.gap) / 2
    for (index, tile) in tiles.enumerated() {
      tile.isHidden = index >= count
      tile.frame = NSRect(x: (start + CGFloat(index) * step).rounded(), y: 0, width: Shortcuts.size.width, height: Shortcuts.size.height)
    }
  }
}

/// A site's icon on a square, with its name below. It opens like a link.
private final class SiteTile: BarView {
  private static let side: CGFloat = 44
  let home: URL
  let icon = NSImageView()
  var onOpen: (NSEvent?) -> Void = { _ in }
  private let plate = ColorView(Style.raised), light = ColorView()
  private let name: NSTextField

  init(_ site: String, _ home: URL, _ image: NSImage?) {
    self.home = home
    name = NSTextField(labelWithString: site)
    super.init()
    icon.image = image
    icon.imageScaling = .scaleProportionallyUpOrDown
    icon.contentTintColor = Style.dim
    name.font = .systemFont(ofSize: 12)
    name.textColor = Style.dim
    name.alignment = .center
    name.lineBreakMode = .byTruncatingMiddle
    for square in [plate, light] { square.layer?.cornerRadius = 11 }
    [plate, light, icon, name].forEach(addSubview)
    toolTip = site
    setAccessibilityElement(true)
    setAccessibilityRole(.button)
    setAccessibilityLabel("Open \(site)")
    addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self))
  }
  required init?(coder: NSCoder) { fatalError() }

  override func layout() {
    super.layout()
    plate.frame = NSRect(x: (bounds.width - SiteTile.side) / 2, y: 0, width: SiteTile.side, height: SiteTile.side)
    light.frame = plate.frame
    icon.frame = plate.frame.insetBy(dx: 11, dy: 11)
    let height = name.intrinsicContentSize.height
    name.frame = NSRect(x: 0, y: bounds.height - height, width: bounds.width, height: height)
  }

  private func glow(_ on: Bool) {
    light.color = on ? Style.buttonHover : nil
    name.textColor = on ? Style.text : Style.dim
  }

  override var mouseDownCanMoveWindow: Bool { false }
  override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : self }
  override func mouseEntered(with event: NSEvent) { glow(true) }
  override func mouseExited(with event: NSEvent) { glow(false) }
  override func viewDidHide() { super.viewDidHide(); glow(false) } // The mouse may be elsewhere when it is back
  override func mouseDown(with event: NSEvent) {}
  override func mouseUp(with event: NSEvent) { open(event) }
  override func otherMouseDown(with event: NSEvent) { if event.buttonNumber != 2 { super.otherMouseDown(with: event) } }
  override func otherMouseUp(with event: NSEvent) { if event.buttonNumber == 2 { open(event) } else { super.otherMouseUp(with: event) } }
  override func accessibilityPerformPress() -> Bool { onOpen(nil); return true }
  private func open(_ event: NSEvent) { if bounds.contains(convert(event.locationInWindow, from: nil)) { onOpen(event) } }
}
