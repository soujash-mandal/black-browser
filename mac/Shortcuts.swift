import AppKit

/// What an empty tab shows: the logo, and below it the sites that someone put there. They can be dragged into another order.
final class HomeView: BarView {
  static let most = 12
  private static let size = NSSize(width: 104, height: 76), above: CGFloat = 28, columns = 6
  let logo = LogoView()
  private let back = BackdropView(.chosen)
  let plus = SiteTile(nil)
  private(set) var tiles: [SiteTile] = []
  private var places: [NSRect] = [] // Of those that fit
  private var held: (tile: SiteTile, grip: NSPoint, start: NSPoint, isMoving: Bool)? // The one under the mouse
  var onOpen: (Bookmark, NSEvent?) -> Void = { _, _ in }
  var onAdd: () -> Void = {}
  var makeMenu: (Bookmark) -> NSMenu? = { _ in nil }

  init() {
    super.init()
    [back, logo, plus].forEach(addSubview)
    NotificationCenter.default.addObserver(self, selector: #selector(showBackdrop), name: Backdrop.changed, object: nil)
    showBackdrop()
  }

  @objc private func showBackdrop() {
    appearance = Backdrop.chosen.look
    back.backdrop = .chosen
    logo.repaint()
    (tiles + [plus]).forEach { $0.glow(false) }
  }
  required init?(coder: NSCoder) { fatalError() }

  func show(_ list: [Bookmark]) {
    if held?.isMoving != true, tiles.compactMap(\.bookmark) != list {
      held = nil
      let old = Dictionary(tiles.compactMap { tile in tile.bookmark.map { ($0.id, tile) } }) { first, _ in first }
      tiles = list.map { bookmark in
        let tile = old[bookmark.id] ?? SiteTile(bookmark)
        tile.bookmark = bookmark
        return tile
      }
      old.values.filter { !tiles.contains($0) }.forEach { $0.removeFromSuperview() }
      (tiles + [plus]).forEach(addSubview) // In order, for VoiceOver
      needsLayout = true
    }
    for tile in tiles {
      let icon = SiteIcon.known(for: tile.bookmark?.url)
      if tile.icon.image !== icon { tile.icon.image = icon }
    }
  }

  /// All of it is in the middle. In a small window, only the tiles that fit are there.
  override func layout() {
    super.layout()
    let wide = HomeView.size.width + Style.gap, high = HomeView.size.height + 2 * Style.gap
    let all = tiles + (tiles.count < HomeView.most ? [plus] : [])
    let columns = min(HomeView.columns, max(1, Int((bounds.width - Style.gap) / wide)))
    let room = Int((bounds.height - LogoView.size.height - HomeView.above) / high)
    let rows = max(0, min(room, (all.count + columns - 1) / columns))
    let below = rows == 0 ? 0 : HomeView.above + CGFloat(rows) * high - 2 * Style.gap
    let top = ((bounds.height - LogoView.size.height - below) / 2).rounded()
    logo.frame = NSRect(origin: NSPoint(x: ((bounds.width - LogoView.size.width) / 2).rounded(), y: top), size: LogoView.size)
    places = (0..<min(all.count, rows * columns)).map { index in
      let row = index / columns, inRow = min(columns, min(all.count, rows * columns) - row * columns)
      let left = (bounds.width - CGFloat(inRow) * wide + Style.gap) / 2
      return NSRect(origin: NSPoint(x: (left + CGFloat(index % columns) * wide).rounded(), y: logo.frame.maxY + HomeView.above + CGFloat(row) * high), size: HomeView.size)
    }
    back.frame = bounds
    logo.cover(bounds.size)
    plus.isHidden = true
    for (index, tile) in all.enumerated() {
      tile.isHidden = index >= places.count
      if !tile.isHidden, held?.isMoving != true || held?.tile !== tile { tile.frame = places[index] }
    }
  }

  // MARK: Dragging

  fileprivate func press(_ tile: SiteTile, _ event: NSEvent) {
    drop() // In case macOS kept the end of the last one to itself
    let at = convert(event.locationInWindow, from: nil)
    held = (tile, NSPoint(x: at.x - tile.frame.minX, y: at.y - tile.frame.minY), at, false)
  }

  /// It follows the mouse, and the others make room for it.
  fileprivate func drag(_ event: NSEvent) {
    guard let held, let from = tiles.firstIndex(of: held.tile) else { return }
    let at = convert(event.locationInWindow, from: nil)
    if !held.isMoving {
      guard hypot(at.x - held.start.x, at.y - held.start.y) > 4 else { return }
      self.held?.isMoving = true
      addSubview(held.tile) // Above the others
    }
    held.tile.setFrameOrigin(NSPoint(x: at.x - held.grip.x, y: at.y - held.grip.y))
    func distance(_ index: Int) -> CGFloat { hypot(places[index].midX - held.tile.frame.midX, places[index].midY - held.tile.frame.midY) }
    guard let to = tiles.indices.prefix(places.count).min(by: { distance($0) < distance($1) }), to != from else { return }
    tiles.insert(tiles.remove(at: from), at: to)
    needsLayout = true
  }

  /// False if it was only a click.
  @discardableResult func drop() -> Bool {
    guard let held else { return true } // It ended already, as when the window was resized
    self.held = nil
    guard held.isMoving else { return false }
    (tiles + [plus]).forEach(addSubview)
    needsLayout = true
    if let id = held.tile.bookmark?.id, let index = tiles.firstIndex(of: held.tile) { Bookmarks.shortcuts.move(id, to: index) }
    show(Bookmarks.shortcuts.all) // It may have changed in another window meanwhile
    return true
  }
}

/// A site's icon on a square, with its name below. It opens like a link. Without a site, it is the one that adds them.
final class SiteTile: BarView {
  private static let side: CGFloat = 44
  var bookmark: Bookmark? { didSet { if bookmark != oldValue { showName() } } }
  let icon = NSImageView()
  let name = NSTextField(labelWithString: "")
  private let plate = ColorView(Style.raised), light = ColorView()
  private(set) var dots: OpenerButton!

  init(_ bookmark: Bookmark?) {
    self.bookmark = bookmark
    super.init()
    icon.imageScaling = .scaleProportionallyUpOrDown
    icon.contentTintColor = Style.dim
    if bookmark == nil { icon.image = NSImage(systemSymbolName: "plus", accessibilityDescription: nil) }
    name.font = .systemFont(ofSize: 12)
    name.textColor = Style.dim
    name.alignment = .center
    name.lineBreakMode = .byTruncatingTail
    for square in [plate, light] { square.layer?.cornerRadius = 11 }
    dots = OpenerButton("ellipsis", "Edit Shortcut", self, #selector(openMenu), size: 11)
    dots.contentTintColor = Style.dim
    dots.isHidden = true
    [plate, light, icon, name, dots].forEach(addSubview)
    setAccessibilityElement(true)
    setAccessibilityRole(.button)
    clipsToBounds = true // Or the mouse is over it anywhere in the window
    addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self))
    showName()
    glow(false)
  }
  required init?(coder: NSCoder) { fatalError() }

  private func showName() {
    name.stringValue = bookmark?.title ?? "Add Shortcut"
    toolTip = bookmark.map { "\($0.title)\n\($0.url.absoluteString)" }
    setAccessibilityLabel(name.stringValue)
  }

  override func layout() {
    super.layout()
    plate.frame = NSRect(x: (bounds.width - SiteTile.side) / 2, y: 0, width: SiteTile.side, height: SiteTile.side)
    light.frame = plate.frame
    icon.frame = plate.frame.insetBy(dx: bookmark == nil ? 14 : 11, dy: bookmark == nil ? 14 : 11)
    dots.frame = NSRect(x: bounds.width - 24, y: 0, width: 24, height: 24)
    let height = name.intrinsicContentSize.height
    name.frame = NSRect(x: 0, y: bounds.height - height, width: bounds.width, height: height)
  }

  fileprivate func glow(_ on: Bool) {
    light.color = on ? Style.buttonHover : nil
    name.textColor = on || Backdrop.chosen != .plain ? Style.text : Style.dim // On a colour, it has to stand out more
    dots.isHidden = !on || bookmark == nil
  }

  private var home: HomeView? { superview as? HomeView }
  private var choices: NSMenu? { bookmark.flatMap { home?.makeMenu($0) } }
  @objc private func openMenu() { choices?.open(under: dots) }
  private func open(_ event: NSEvent?) {
    if let event, !bounds.contains(convert(event.locationInWindow, from: nil)) { return }
    if let bookmark { home?.onOpen(bookmark, event) } else { home?.onAdd() }
  }

  override var mouseDownCanMoveWindow: Bool { false }
  override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : dots.hitTest(convert(point, from: superview)) ?? self }
  override func mouseEntered(with event: NSEvent) { glow(true) }
  override func mouseExited(with event: NSEvent) { glow(false) }
  override func viewDidHide() { super.viewDidHide(); glow(false) } // The mouse may be elsewhere when it is back
  override func mouseDown(with event: NSEvent) { home?.press(self, event) }
  override func mouseDragged(with event: NSEvent) { home?.drag(event) }
  override func mouseUp(with event: NSEvent) { if home?.drop() == false { open(event) } }
  override func otherMouseDown(with event: NSEvent) { if event.buttonNumber != 2 { super.otherMouseDown(with: event) } }
  override func otherMouseUp(with event: NSEvent) { if event.buttonNumber == 2 { open(event) } else { super.otherMouseUp(with: event) } }
  override func menu(for event: NSEvent) -> NSMenu? { choices }
  override func accessibilityPerformPress() -> Bool { open(nil); return true }
  override func accessibilityPerformShowMenu() -> Bool { openMenu(); return bookmark != nil }
}

extension Browser {
  func shortcutMenu(_ shortcut: Bookmark) -> NSMenu {
    let menu = NSMenu()
    menu.items = [
      ActionItem("Open in New Tab") { [weak self] in if let self { openTab(shortcut.url, from: active, inFront: false) } },
      .separator(),
      ActionItem("Edit…") { [weak self] in self?.askForShortcut(shortcut) },
      ActionItem("Remove") { [weak self] in self?.showNote("Shortcut removed", undo: Bookmarks.shortcuts.remove(shortcut.id)) },
    ]
    return menu
  }

  /// For a new one, or to change one. What was typed stays when it can't be used.
  func askForShortcut(_ old: Bookmark? = nil, name: String? = nil, address: String? = nil, problem: String = "") {
    guard window.attachedSheet == nil else { return }
    let alert = NSAlert(), fields = NSView(frame: NSRect(x: 0, y: 0, width: 260, height: 56))
    let site = NSTextField(string: address ?? old?.url.absoluteString ?? ""), title = NSTextField(string: name ?? old?.title ?? "")
    alert.messageText = old == nil ? "Add Shortcut" : "Edit Shortcut"
    alert.informativeText = problem
    [old == nil ? "Add" : "Save", "Cancel"].forEach { alert.addButton(withTitle: $0) }
    site.placeholderString = "Address, such as example.com"
    title.placeholderString = "Name (optional)"
    site.frame = NSRect(x: 0, y: 32, width: 260, height: 24)
    title.frame = NSRect(x: 0, y: 0, width: 260, height: 24)
    site.nextKeyView = title
    fields.subviews = [site, title]
    alert.accessoryView = fields
    alert.window.initialFirstResponder = site
    alert.beginSheetModal(for: window) { [weak self] answer in
      guard answer == .alertFirstButtonReturn, let problem = Browser.saveShortcut(old, title.stringValue, site.stringValue) else { return }
      DispatchQueue.main.async { self?.askForShortcut(old, name: title.stringValue, address: site.stringValue, problem: problem) } // Once this sheet is gone
    }
  }

  /// Returns what is wrong, if anything.
  static func saveShortcut(_ old: Bookmark?, _ title: String, _ address: String) -> String? {
    guard let url = url(from: address.trimmingCharacters(in: .whitespacesAndNewlines)), VideoDownload.isWeb(url), url.host?.contains(".") == true || url.host == "localhost" else { return "That is not a web address." }
    if let other = Bookmarks.shortcuts.bookmark(for: url), other.id != old?.id { return "You have that one already, as “\(other.title)”." }
    let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
    if let old { Bookmarks.shortcuts.edit(old.id, title: title, url: url) } else { Bookmarks.shortcuts.add(url, title: title) }
    return nil
  }
}
