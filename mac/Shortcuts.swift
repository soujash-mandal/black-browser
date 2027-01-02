import AppKit

/// Shortcuts side by side, on an empty tab or in an open folder. They can be dragged into another order, and into a folder or out of it.
class TileBoard: BarView {
  static let most = 12
  static let size = NSSize(width: 104, height: 88), step = NSSize(width: 104 + Style.gap, height: 88 + 2 * Style.gap)
  let plus = SiteTile(nil)
  fileprivate(set) var tiles: [SiteTile] = []
  fileprivate var places: [NSRect] = [] // Of those that fit
  fileprivate var held: (tile: SiteTile, grip: NSPoint, start: NSPoint, isMoving: Bool)? // The one under the mouse
  /// Where the held one goes when it is let go: into a folder, or out of this one. Else it stays here.
  fileprivate enum Target: Equatable { case folder(SiteTile), out }
  fileprivate var target: Target? {
    didSet {
      guard target != oldValue else { return }
      if case .folder(let tile) = oldValue { tile.mark(false) }
      if case .folder(let tile) = target { tile.mark(true) }
      held?.tile.name.isHidden = target != nil // Or it lies over the name below
    }
  }
  var home: HomeView? { nil }
  var folder: UUID? { nil } // The one these are in

  fileprivate var all: [SiteTile] { tiles + (tiles.count < TileBoard.most ? [plus] : []) }

  func show() {
    let list = Bookmarks.shortcuts.list(in: folder)
    if held?.isMoving != true, tiles.compactMap(\.bookmark) != list {
      held = nil
      let old = Dictionary(tiles.compactMap { tile in tile.bookmark.map { ($0.id, tile) } }) { first, _ in first }
      tiles = list.map { bookmark in
        let tile = old[bookmark.id] ?? SiteTile(bookmark)
        tile.bookmark = bookmark
        return tile
      }
      old.values.filter { !tiles.contains($0) }.forEach { $0.removeFromSuperview() }
      (tiles + [plus]).forEach { addSubview($0) } // In order, for VoiceOver
      needsLayout = true
    }
    tiles.forEach { $0.showIcon() }
  }

  /// In rows with their middle there. Those that don't fit in the rows are hidden.
  fileprivate func arrange(columns: Int, rows: Int, middle: CGFloat, top: CGFloat) {
    let all = all, count = min(all.count, rows * columns), step = TileBoard.step
    places = (0..<count).map { index in
      let row = index / columns, inRow = min(columns, count - row * columns)
      let left = middle - (CGFloat(inRow) * step.width - Style.gap) / 2
      return NSRect(origin: NSPoint(x: (left + CGFloat(index % columns) * step.width).rounded(), y: top + CGFloat(row) * step.height), size: TileBoard.size)
    }
    plus.isHidden = true
    for (index, tile) in all.enumerated() {
      tile.isHidden = index >= count
      if !tile.isHidden, held?.isMoving != true || held?.tile !== tile { tile.frame = places[index] }
    }
  }

  // MARK: Dragging

  fileprivate func isOut(_ point: NSPoint) -> Bool { false }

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
    if isOut(at) { return target = .out }
    func distance(_ index: Int) -> CGFloat { hypot(places[index].midX - held.tile.frame.midX, places[index].midY - held.tile.frame.midY) }
    guard let to = tiles.indices.prefix(places.count).min(by: { distance($0) < distance($1) }), to != from else { return target = nil }
    if tiles[to].bookmark?.isFolder == true, held.tile.bookmark?.isFolder == false { // It makes room only once the held one is past it
      let past = (held.tile.frame.midX - places[to].midX) * (to > from ? 1 : -1)
      target = distance(to) < 32 ? .folder(tiles[to]) : nil
      guard target == nil, past > 0 else { return }
    } else { target = nil }
    tiles.insert(tiles.remove(at: from), at: to)
    needsLayout = true
  }

  /// False if it was only a click.
  @discardableResult func drop() -> Bool {
    guard let held else { return true } // It ended already, as when the window was resized
    let target = target
    self.target = nil
    self.held = nil
    guard held.isMoving else { return false }
    (tiles + [plus]).forEach { addSubview($0) }
    needsLayout = true
    if let id = held.tile.bookmark?.id, let index = tiles.firstIndex(of: held.tile) {
      switch target {
      case .folder(let tile): Bookmarks.shortcuts.put(id, in: tile.bookmark?.id)
      case .out: Bookmarks.shortcuts.put(id, in: nil)
      case nil: Bookmarks.shortcuts.move(id, to: index, in: folder)
      }
    }
    show() // It may have changed in another window meanwhile
    if target == .out { home?.open = nil }
    return true
  }
}

/// What an empty tab shows: the logo, and below it the sites and folders that someone put there.
final class HomeView: TileBoard {
  private static let above: CGFloat = 28
  let logo = LogoView()
  private let back = BackdropView(.chosen)
  private weak var tab: AnyObject? // Each tab starts without an open folder
  private(set) var popup: FolderView?
  /// The folder that is open, over all else.
  var open: UUID? {
    didSet {
      guard open != oldValue else { return }
      let old = popup, hadKeys = old != nil && window?.firstResponder === old
      popup = open.map { FolderView($0) }
      old?.removeFromSuperview()
      guard let popup else { if hadKeys { logo.onClick() }; return } // Back to the address
      drop()
      popup.frame = bounds
      popup.autoresizingMask = [.width, .height]
      addSubview(popup)
      popup.show()
      popup.fadeIn()
      window?.makeFirstResponder(popup) // For Escape
    }
  }
  var onOpen: (Bookmark, NSEvent?) -> Void = { _, _ in }
  var onAdd: (_ folder: UUID?) -> Void = { _ in }
  var onAddFolder: () -> Void = {}
  var makeMenu: (Bookmark) -> NSMenu? = { _ in nil }
  override var home: HomeView? { self }

  init() {
    super.init()
    [back, logo, plus].forEach { addSubview($0) }
    NotificationCenter.default.addObserver(self, selector: #selector(showBackdrop), name: Backdrop.changed, object: nil)
    showBackdrop()
  }
  required init?(coder: NSCoder) { fatalError() }

  @objc private func showBackdrop() {
    appearance = Backdrop.chosen.look
    back.backdrop = .chosen
    logo.repaint()
    (tiles + [plus]).forEach { $0.glow(false) }
  }

  override func viewDidHide() { super.viewDidHide(); open = nil }

  func show(for tab: AnyObject?) {
    if tab !== self.tab { self.tab = tab; open = nil }
    if let open, !Bookmarks.shortcuts.folders.contains(where: { $0.id == open }) { self.open = nil } // It was removed
    show()
  }
  override func show() {
    super.show()
    if let popup { addSubview(popup); popup.show() } // Above the tiles
  }
  @discardableResult override func drop() -> Bool { popup?.drop(); return super.drop() }

  /// All of it is in the middle. In a small window, only the tiles that fit are there.
  override func layout() {
    super.layout()
    let high = TileBoard.step.height
    let columns = min(6, max(1, Int((bounds.width - Style.gap) / TileBoard.step.width)))
    let room = Int((bounds.height - LogoView.size.height - HomeView.above) / high)
    let rows = max(0, min(room, (all.count + columns - 1) / columns))
    let below = rows == 0 ? 0 : HomeView.above + CGFloat(rows) * high - 2 * Style.gap
    let top = ((bounds.height - LogoView.size.height - below) / 2).rounded()
    logo.frame = NSRect(origin: NSPoint(x: ((bounds.width - LogoView.size.width) / 2).rounded(), y: top), size: LogoView.size)
    back.frame = bounds
    logo.cover(bounds.size)
    arrange(columns: columns, rows: rows, middle: bounds.width / 2, top: logo.frame.maxY + HomeView.above)
  }
}

/// An open folder: a piece of glass over the empty tab, with the folder's sites on it. A click beside it or Escape closes it, and a site that is dragged off it leaves the folder.
final class FolderView: TileBoard {
  private static let edge: CGFloat = 20, head: CGFloat = 52
  private let id: UUID
  private let shade = BarView(Style.shade), plate = glass(around: NSView(), radius: 26)
  private let title = label("", 17, .semibold, wraps: false)
  override var home: HomeView? { superview as? HomeView }
  override var folder: UUID? { id }
  override fileprivate var target: Target? {
    didSet { for view in subviews where view !== shade { view.alphaValue = target == .out && view !== held?.tile ? 0.3 : 1 } } // What it goes to shows through
  }

  init(_ id: UUID) {
    self.id = id
    super.init()
    title.alignment = .center
    [shade, plate, title, plus].forEach { addSubview($0) }
    setAccessibilityElement(true)
    setAccessibilityRole(.group)
  }
  required init?(coder: NSCoder) { fatalError() }

  override func show() {
    title.stringValue = Bookmarks.shortcuts.folders.first { $0.id == id }?.title ?? ""
    setAccessibilityLabel("\(title.stringValue), folder")
    super.show()
  }

  func fadeIn() {
    guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
    alphaValue = 0
    NSAnimationContext.runAnimationGroup { $0.duration = 0.16; animator().alphaValue = 1 }
  }

  override func layout() {
    super.layout()
    let edge = FolderView.edge, head = FolderView.head, step = TileBoard.step
    let columns = max(1, min(4, Int((bounds.width - 2 * edge - 2 * Style.gap) / step.width)))
    let rows = max(1, min((all.count + columns - 1) / columns, Int((bounds.height - head - edge) / step.height)))
    let size = NSSize(width: CGFloat(max(min(columns, 3), min(columns, all.count))) * step.width - Style.gap + 2 * edge, height: head + CGFloat(rows) * step.height - 2 * Style.gap + edge)
    shade.frame = bounds
    plate.frame = NSRect(x: ((bounds.width - size.width) / 2).rounded(), y: max(0, ((bounds.height - size.height) / 2).rounded()), width: size.width, height: size.height)
    title.frame = NSRect(x: plate.frame.minX + edge, y: plate.frame.minY + 16, width: size.width - 2 * edge, height: title.intrinsicContentSize.height)
    arrange(columns: columns, rows: rows, middle: bounds.width / 2, top: plate.frame.minY + head)
  }

  override fileprivate func isOut(_ point: NSPoint) -> Bool { !plate.frame.contains(point) }
  override var mouseDownCanMoveWindow: Bool { false }
  override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point).map { hit in all.contains { hit.isDescendant(of: $0) } ? hit : self } }
  override func mouseDown(with event: NSEvent) { if isOut(convert(event.locationInWindow, from: nil)) { home?.open = nil } }
  override func rightMouseDown(with event: NSEvent) {}
  override var acceptsFirstResponder: Bool { true }
  override func keyDown(with event: NSEvent) { if event.keyCode == 53 { home?.open = nil } else { super.keyDown(with: event) } }
}

/// A site's icon on a square, with its name below. It opens like a link. A folder shows the icons of up to nine of its sites, so they can be seen without opening it. Without either, it is the one that adds them.
final class SiteTile: BarView {
  private static let side: CGFloat = 56
  var bookmark: Bookmark? { didSet { if bookmark != oldValue { showName() } } }
  let icon = NSImageView()
  let name = NSTextField(labelWithString: "")
  private let plate = ColorView(Style.raised), light = ColorView()
  private let small = (0..<9).map { _ in NSImageView() } // In a folder
  private static let folder = NSImage(systemSymbolName: "folder", accessibilityDescription: nil)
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
    for square in [plate, light] { square.layer?.cornerRadius = 14 }
    for icon in small { icon.imageScaling = .scaleProportionallyUpOrDown; icon.contentTintColor = Style.dim; icon.setAccessibilityElement(false) }
    dots = OpenerButton("ellipsis", bookmark?.isFolder == true ? "Edit Folder" : "Edit Shortcut", self, #selector(openMenu), size: 11)
    dots.contentTintColor = Style.dim
    dots.isHidden = true
    ([plate, light, icon] + small + [name, dots]).forEach(addSubview)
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
    setAccessibilityLabel(name.stringValue + (bookmark?.isFolder == true ? ", folder" : ""))
  }

  private var square: NSRect { NSRect(x: (bounds.width - SiteTile.side) / 2, y: 0, width: SiteTile.side, height: SiteTile.side) }

  /// A folder has the icons of what is in it.
  fileprivate func showIcon() {
    guard let bookmark else { return }
    guard bookmark.isFolder else {
      let image = SiteIcon.face(of: bookmark)
      if icon.image !== image { icon.image = image }
      return
    }
    let sites = Bookmarks.shortcuts.list(in: bookmark.id)
    icon.image = sites.isEmpty ? SiteTile.folder : nil
    for (index, view) in small.enumerated() {
      let image = index < sites.count ? SiteIcon.face(of: sites[index]) : nil
      if view.image !== image { view.image = image }
    }
    toolTip = ([name.stringValue] + sites.map(\.title)).joined(separator: "\n")
  }

  /// While something held over this folder would go in.
  fileprivate func mark(_ on: Bool) {
    clipsToBounds = !on
    plate.border = on ? Style.accent : nil
    plate.layer?.borderWidth = on ? 2 : 0
    plate.frame = square.insetBy(dx: on ? -4 : 0, dy: on ? -4 : 0) // So it shows around the held one
  }

  override func layout() {
    super.layout()
    plate.frame = square
    light.frame = square
    icon.frame = square.insetBy(dx: bookmark == nil ? 20 : 15, dy: bookmark == nil ? 20 : 15)
    for (index, icon) in small.enumerated() { icon.frame = NSRect(x: square.minX + 7 + CGFloat(index % 3) * 15, y: 7 + CGFloat(index / 3) * 15, width: 12, height: 12) }
    dots.frame = NSRect(x: bounds.width - 24, y: 0, width: 24, height: 24)
    let height = name.intrinsicContentSize.height
    name.frame = NSRect(x: 0, y: bounds.height - height, width: bounds.width, height: height)
  }

  fileprivate func glow(_ on: Bool) {
    light.color = on ? Style.buttonHover : nil
    name.textColor = on || Backdrop.chosen != .plain ? Style.text : board is FolderView ? Style.onGlass : Style.dim // On a colour, it has to stand out more
    dots.isHidden = !on || bookmark == nil
  }

  private var board: TileBoard? { superview as? TileBoard }
  private var home: HomeView? { board?.home }
  private var choices: NSMenu? { bookmark.flatMap { home?.makeMenu($0) } }
  @objc private func openMenu() { choices?.open(under: dots) }
  private func open(_ event: NSEvent?) {
    if let event, !bounds.contains(convert(event.locationInWindow, from: nil)) { return }
    if let bookmark, bookmark.isFolder { home?.open = bookmark.id } else if let bookmark { home?.onOpen(bookmark, event) } else if let home {
      if let folder = board?.folder { return home.onAdd(folder) }
      let menu = NSMenu()
      menu.items = [ActionItem("Add Site…") { home.onAdd(nil) }, ActionItem("New Folder…") { home.onAddFolder() }]
      menu.open(under: self)
    }
  }

  override var mouseDownCanMoveWindow: Bool { false }
  override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : dots.hitTest(convert(point, from: superview)) ?? self }
  override func mouseEntered(with event: NSEvent) { if board === home?.popup ?? home { glow(true) } } // Not through an open folder
  override func mouseExited(with event: NSEvent) { glow(false) }
  override func viewDidMoveToSuperview() { super.viewDidMoveToSuperview(); glow(false) } // In a folder, its name has another colour
  override func viewDidHide() { super.viewDidHide(); glow(false) } // The mouse may be elsewhere when it is back
  override func mouseDown(with event: NSEvent) { board?.press(self, event) }
  override func mouseDragged(with event: NSEvent) { board?.drag(event) }
  override func mouseUp(with event: NSEvent) { if board?.drop() == false { open(event) } }
  override func otherMouseDown(with event: NSEvent) { if event.buttonNumber != 2 { super.otherMouseDown(with: event) } }
  override func otherMouseUp(with event: NSEvent) { if event.buttonNumber == 2 { open(event) } else { super.otherMouseUp(with: event) } }
  override func menu(for event: NSEvent) -> NSMenu? { choices }
  override func accessibilityPerformPress() -> Bool { open(nil); return true }
  override func accessibilityPerformShowMenu() -> Bool { openMenu(); return bookmark != nil }
}

extension Browser {
  func shortcutMenu(_ shortcut: Bookmark) -> NSMenu {
    let menu = NSMenu(), all = Bookmarks.shortcuts
    if shortcut.isFolder {
      let sites = all.list(in: shortcut.id)
      let open = ActionItem("Open All in New Tabs") { [weak self] in if let self { for site in sites { openTab(site.url, from: active, inFront: false) } } }
      menu.autoenablesItems = false
      open.isEnabled = !sites.isEmpty
      menu.items = [
        open,
        .separator(),
        ActionItem("Rename…") { [weak self] in self?.askForFolder(shortcut) },
        ActionItem("Remove") { [weak self] in self?.showNote(sites.isEmpty ? "Folder removed" : "Folder and what was in it removed", undo: all.remove(shortcut.id)) },
      ]
      return menu
    }
    let move = NSMenuItem(title: "Move to Folder", action: nil, keyEquivalent: ""), places = NSMenu()
    let isInside = !all.list(in: nil).contains(shortcut)
    places.items = all.folders.filter { $0.id != shortcut.folder }.map { folder in ActionItem(folder.title) { all.put(shortcut.id, in: folder.id) } }
    if !places.items.isEmpty { places.addItem(.separator()) }
    places.addItem(ActionItem("New Folder…") { [weak self] in self?.askForFolder(with: shortcut.id) })
    move.submenu = places
    menu.items = [
      ActionItem("Open in New Tab") { [weak self] in if let self { openTab(shortcut.url, from: active, inFront: false) } },
      .separator(),
      ActionItem("Edit…") { [weak self] in self?.askForShortcut(shortcut) },
      move,
    ] + (isInside ? [ActionItem("Move Out of Folder") { all.put(shortcut.id, in: nil) }] : []) + [
      ActionItem("Remove") { [weak self] in self?.showNote("Shortcut removed", undo: Bookmarks.shortcuts.remove(shortcut.id)) },
    ]
    return menu
  }

  /// For a new one, or to change one. What was typed stays when it can't be used.
  func askForShortcut(_ old: Bookmark? = nil, name: String? = nil, address: String? = nil, problem: String = "", in folder: UUID? = nil) {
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
      guard answer == .alertFirstButtonReturn, let problem = Browser.saveShortcut(old, title.stringValue, site.stringValue, in: folder) else { return }
      DispatchQueue.main.async { self?.askForShortcut(old, name: title.stringValue, address: site.stringValue, problem: problem, in: folder) } // Once this sheet is gone
    }
  }

  /// For a new one, maybe with a site to put in it, or to rename one.
  func askForFolder(_ old: Bookmark? = nil, with site: UUID? = nil, name: String? = nil, problem: String = "") {
    guard window.attachedSheet == nil else { return }
    let alert = NSAlert(), field = NSTextField(string: name ?? old?.title ?? "")
    alert.messageText = old == nil ? "New Folder" : "Rename Folder"
    alert.informativeText = problem
    [old == nil ? "Create" : "Rename", "Cancel"].forEach { alert.addButton(withTitle: $0) }
    field.placeholderString = "Name, such as Social"
    field.frame = NSRect(x: 0, y: 0, width: 260, height: 24)
    alert.accessoryView = field
    alert.window.initialFirstResponder = field
    alert.beginSheetModal(for: window) { [weak self] answer in
      guard answer == .alertFirstButtonReturn, let problem = Browser.saveFolder(old, field.stringValue, with: site) else { return }
      DispatchQueue.main.async { self?.askForFolder(old, with: site, name: field.stringValue, problem: problem) } // Once this sheet is gone
    }
  }

  /// Returns what is wrong, if anything.
  static func saveFolder(_ old: Bookmark?, _ name: String, with site: UUID? = nil) -> String? {
    let name = name.trimmingCharacters(in: .whitespacesAndNewlines), all = Bookmarks.shortcuts
    if name.isEmpty { return "A folder needs a name." }
    if all.folders.contains(where: { $0.id != old?.id && $0.title.localizedCaseInsensitiveCompare(name) == .orderedSame }) { return "You have a folder with that name already." }
    if let old { all.rename(old.id, to: name) } else { all.addFolder(name, with: site) }
    return nil
  }

  /// Returns what is wrong, if anything.
  static func saveShortcut(_ old: Bookmark?, _ title: String, _ address: String, in folder: UUID? = nil) -> String? {
    guard let url = url(from: address.trimmingCharacters(in: .whitespacesAndNewlines)), VideoDownload.isWeb(url), url.host?.contains(".") == true || url.host == "localhost" else { return "That is not a web address." }
    if let other = Bookmarks.shortcuts.bookmark(for: url), other.id != old?.id {
      let place = Bookmarks.shortcuts.folders.first { $0.id == other.folder }.map { " in \($0.title)" } ?? ""
      return "You have that one already, as “\(other.title)”\(place)."
    }
    let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
    if let old { Bookmarks.shortcuts.edit(old.id, title: title, url: url) } else { Bookmarks.shortcuts.add(url, title: title, in: folder) }
    return nil
  }
}
