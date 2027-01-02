import AppKit

struct Bookmark: Codable, Hashable {
  let id: UUID
  var title: String
  var url: URL
  var folder: UUID? // The one it is in, on an empty tab

  /// A folder is in the same list, with an address of its own. So versions of the app that don't know folders still keep every site.
  static func folder(_ title: String) -> Bookmark {
    let id = UUID()
    return Bookmark(id: id, title: title, url: URL(string: "\(OwnPage.scheme)://folder/\(id)")!)
  }
  var isFolder: Bool { url.scheme == OwnPage.scheme && url.host == "folder" }
}

/// One plain list of pages, for the bar or for an empty tab, in the order the person puts them. It is kept in one file on this Mac.
@MainActor final class Bookmarks {
  static var shared = Bookmarks(in: History.shared.folder), shortcuts = Bookmarks(in: History.shared.folder, named: "shortcuts")
  static let changed = Notification.Name("BookmarksChanged")

  /// Cmd+Shift+B hides the bar, in every window.
  static var hidesBar: Bool {
    get { UserDefaults.standard.bool(forKey: "hidesBookmarksBar") }
    set {
      UserDefaults.standard.set(newValue, forKey: "hidesBookmarksBar")
      NotificationCenter.default.post(name: changed, object: nil)
    }
  }
  private let file: URL?
  private(set) var all: [Bookmark] = []

  init(in folder: URL?, named name: String = "bookmarks") {
    file = folder?.appendingPathComponent(name + ".json")
    guard let file, let data = try? Data(contentsOf: file) else { return }
    if let saved = try? JSONDecoder().decode([Bookmark].self, from: data) {
      all = saved
    } else {
      // Not readable: keep it aside rather than write over it.
      try? FileManager.default.moveItem(at: file, to: file.deletingLastPathComponent().appendingPathComponent("\(name)-\(Int(Date().timeIntervalSince1970)).json"))
    }
  }

  private func save() {
    if let file, let data = try? JSONEncoder().encode(all) { PrivateFile.write(data, to: file) }
    NotificationCenter.default.post(name: Bookmarks.changed, object: nil)
  }

  /// The same page with or without https://, www. and a slash at the end.
  func bookmark(for url: URL) -> Bookmark? {
    let short = Visit.shorten(url.absoluteString)
    return all.first { Visit.shorten($0.url.absoluteString) == short }
  }

  func add(_ url: URL, title: String, in folder: UUID? = nil) {
    guard bookmark(for: url) == nil else { return }
    all.append(Bookmark(id: UUID(), title: title.isEmpty ? Visit.shorten(url.absoluteString) : title, url: url, folder: folder))
    save()
  }

  // MARK: Folders

  /// For a new icon.
  func refresh() { NotificationCenter.default.post(name: Bookmarks.changed, object: nil) }

  var folders: [Bookmark] { all.filter(\.isFolder) }
  /// What is in a folder, or beside the folders, with the folders last. What lost its folder is there too.
  func list(in folder: UUID?) -> [Bookmark] {
    let ids = Set(folders.map(\.id))
    let list = all.filter { item in item.folder.flatMap { ids.contains($0) ? $0 : nil } == folder }
    return list.filter { !$0.isFolder } + list.filter(\.isFolder)
  }

  /// With a site, the folder takes its place and has it inside.
  func addFolder(_ title: String, with id: UUID? = nil) {
    let new = Bookmark.folder(title)
    if let index = all.firstIndex(where: { $0.id == id }), all[index].folder == nil { all.insert(new, at: index) } else { all.append(new) }
    if let id { put(id, in: new.id) } else { save() }
  }

  /// At the end of that folder, or of those beside the folders.
  func put(_ id: UUID, in folder: UUID?) {
    guard let index = all.firstIndex(where: { $0.id == id }), !all[index].isFolder else { return }
    var item = all.remove(at: index)
    item.folder = folder
    all.append(item)
    save()
  }

  /// A folder goes with all that is in it. Returns what puts it back in its place.
  @discardableResult func remove(_ id: UUID) -> () -> Void {
    let old = all.enumerated().filter { $0.element.id == id || $0.element.folder == id }
    guard !old.isEmpty else { return {} }
    all.removeAll { $0.id == id || $0.folder == id }
    save()
    return { [self] in
      for (index, item) in old where bookmark(for: item.url) == nil { all.insert(item, at: min(index, all.count)) }
      save()
    }
  }

  func rename(_ id: UUID, to title: String) {
    let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !title.isEmpty, let index = all.firstIndex(where: { $0.id == id }), all[index].title != title else { return }
    all[index].title = title
    save()
  }

  func edit(_ id: UUID, title: String, url: URL) {
    guard let index = all.firstIndex(where: { $0.id == id }) else { return }
    (all[index].title, all[index].url) = (title.isEmpty ? Visit.shorten(url.absoluteString) : title, url)
    save()
  }

  /// The place is among those in the same folder.
  func move(_ id: UUID, to index: Int, in folder: UUID? = nil) {
    let list = list(in: folder)
    guard let from = all.firstIndex(where: { $0.id == id }), list.contains(all[from]), list.indices.contains(index), let to = all.firstIndex(of: list[index]), to != from else { return }
    all.insert(all.remove(at: from), at: to)
    save()
  }
}

/// The bookmarks in one line below the address. They can be dragged into another order.
final class BookmarksBar: BarView {
  static let height = side + Style.gap
  fileprivate static let side: CGFloat = 24, widest: CGFloat = 180
  var onOpen: (Bookmark, NSEvent?) -> Void = { _, _ in }
  var onMove: (UUID, Int) -> Void = { _, _ in }
  var makeMenu: (Bookmark) -> NSMenu? = { _ in nil }
  private(set) var items: [BookmarkView] = []
  private var held: (item: BookmarkView, grip: CGFloat, start: CGFloat, left: CGFloat?)? // The one under the mouse, and where its left side is once it drags
  private var fits = 0 // How many are in the bar. The rest are in the menu at its end
  private(set) var more: OpenerButton!
  private let under = BarView(Style.under)

  init() {
    super.init(Style.front)
    more = OpenerButton("chevron.right.2", "More Bookmarks", self, #selector(openMore), size: 11)
    more.contentTintColor = Style.dim
    [more, under].forEach(addSubview)
    setAccessibilityElement(true)
    setAccessibilityRole(.toolbar)
    setAccessibilityLabel("Bookmarks")
  }
  required init?(coder: NSCoder) { fatalError() }

  func show(_ list: [Bookmark]) {
    let isDragged = held?.left != nil && Set(items.map(\.bookmark)) == Set(list) // Then its new order isn't saved yet
    if !isDragged, items.map(\.bookmark) != list {
      held = nil // The list changed elsewhere
      let old = Dictionary(uniqueKeysWithValues: items.map { ($0.bookmark.id, $0) })
      items = list.map { bookmark in
        let item = old[bookmark.id] ?? BookmarkView(bookmark)
        item.bookmark = bookmark
        return item
      }
      old.values.filter { !items.contains($0) }.forEach { $0.removeFromSuperview() }
      items.forEach(addSubview) // In order, for VoiceOver
      needsLayout = true
    }
    for item in items {
      let icon = SiteIcon.known(for: item.bookmark.url)
      if item.icon.image !== icon { item.icon.image = icon }
    }
  }

  // MARK: Places

  /// Long names give way first. With very many, only the icons are left, and then the rest go to the menu.
  private func arrange(slides: Bool = false) {
    let room = bounds.width - 2 * Style.gap, count = CGFloat(items.count), least = Style.control
    let free = room - Style.tight * max(0, count - 1)
    var cap = BookmarksBar.widest
    fits = items.count
    if items.map(\.natural).reduce(0, +) > free {
      var left = free, waiting = count
      for width in items.map(\.natural).sorted() {
        cap = floor(left / waiting)
        if width > cap { break }
        left -= width
        waiting -= 1
      }
      if cap < least {
        cap = least
        fits = max(0, Int((room - least) / (least + Style.tight)))
      }
    }
    var x = Style.gap
    for (index, item) in items.enumerated() {
      item.isHidden = index >= fits
      let old = item.frame.minX, width = min(item.natural, cap)
      item.frame = NSRect(x: held?.item === item ? held?.left ?? x : x, y: 0, width: width, height: BookmarksBar.side)
      if held == nil { item.findMouse() }
      if slides, held?.item !== item { item.slide(from: old) }
      x += width + Style.tight
    }
    more.isHidden = fits == items.count
    more.frame = NSRect(x: bounds.width - Style.gap - least, y: 0, width: least, height: BookmarksBar.side)
  }

  override func layout() {
    super.layout()
    under.frame = NSRect(x: 0, y: bounds.height - 1, width: bounds.width, height: 1)
    arrange()
  }

  // MARK: Dragging

  fileprivate func press(_ item: BookmarkView, _ event: NSEvent) {
    drop() // In case macOS kept the end of the last one to itself
    let x = convert(event.locationInWindow, from: nil).x
    held = (item, x - item.frame.minX, x, nil)
  }

  /// It follows the mouse, and the others make room for it.
  fileprivate func drag(_ event: NSEvent) {
    guard let held, let from = items.firstIndex(of: held.item) else { return }
    let x = convert(event.locationInWindow, from: nil).x
    if held.left == nil {
      guard abs(x - held.start) > 4 else { return }
      addSubview(held.item) // Above the others
    }
    let left = x - held.grip
    var to = 0, end = Style.gap // As if it were not there
    for item in items.prefix(fits) where item !== held.item {
      if left > end + item.frame.width / 2 { to += 1 }
      end += item.frame.width + Style.tight
    }
    self.held?.left = min(max(left.rounded(), Style.gap), end)
    if to != from { items.insert(items.remove(at: from), at: to) }
    arrange(slides: to != from)
  }

  /// False if it was only a click.
  @discardableResult func drop() -> Bool {
    guard let held else { return false }
    self.held = nil
    guard held.left != nil, let index = items.firstIndex(of: held.item) else { return false }
    items.forEach(addSubview)
    arrange(slides: true)
    onMove(held.item.bookmark.id, index)
    return true
  }

  @objc private func openMore() {
    let menu = NSMenu()
    menu.items = items.dropFirst(fits).map { item in
      let bookmark = item.bookmark, title = bookmark.title
      let line = ActionItem(title.count > 60 ? title.prefix(59) + "…" : title) { [weak self] in self?.onOpen(bookmark, NSApp.currentEvent) }
      line.image = item.icon.image
      line.toolTip = bookmark.url.absoluteString
      return line
    }
    menu.open(under: more)
  }
}

/// A page's icon and name. It opens like a link.
final class BookmarkView: BarView {
  private static let side: CGFloat = 6
  var bookmark: Bookmark { didSet { if bookmark != oldValue { showName() } } }
  let icon = NSImageView()
  let name = NSTextField(labelWithString: "")
  private(set) var natural: CGFloat = 0 // The width it would like
  private var hovered = false { didSet { color = hovered ? Style.hover : nil } }

  init(_ bookmark: Bookmark) {
    self.bookmark = bookmark
    super.init()
    layer?.cornerRadius = 6
    icon.contentTintColor = Style.dim
    name.font = .systemFont(ofSize: 12)
    name.textColor = Style.text
    name.lineBreakMode = .byTruncatingTail
    [icon, name].forEach(addSubview)
    setAccessibilityElement(true)
    setAccessibilityRole(.button)
    addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self))
    showName()
  }
  required init?(coder: NSCoder) { fatalError() }

  private func showName() {
    name.stringValue = bookmark.title
    natural = min(BookmarksBar.widest, 3 * BookmarkView.side + 16 + ceil(name.intrinsicContentSize.width) + 4) // Text fields cut off the last letter at their own width
    toolTip = "\(bookmark.title)\n\(bookmark.url.absoluteString)"
    setAccessibilityLabel(bookmark.title)
    superview?.needsLayout = true
  }

  override func setFrameSize(_ size: NSSize) {
    super.setFrameSize(size)
    needsLayout = true
  }

  override func layout() {
    super.layout()
    icon.frame = NSRect(x: BookmarkView.side, y: (bounds.height - 16) / 2, width: 16, height: 16)
    let height = name.intrinsicContentSize.height, left = icon.frame.maxX + BookmarkView.side
    name.frame = NSRect(x: left, y: (bounds.height - height) / 2, width: max(0, bounds.width - left - BookmarkView.side), height: height)
    name.isHidden = name.frame.width < 12 // Not half a letter
    name.lineBreakMode = name.frame.width < 40 ? .byClipping : .byTruncatingTail // Dots would take the room of the few letters
  }

  /// Also after it has moved under a mouse that stands still.
  fileprivate func findMouse() { hovered = NSApp.isActive && !isHidden && window.map { visibleRect.contains(convert($0.mouseLocationOutsideOfEventStream, from: nil)) } ?? false }
  override func mouseEntered(with event: NSEvent) { hovered = true }
  override func mouseExited(with event: NSEvent) { hovered = false }

  private var bar: BookmarksBar? { superview as? BookmarksBar }
  private func isOn(_ event: NSEvent) -> Bool { bounds.contains(convert(event.locationInWindow, from: nil)) }
  override var mouseDownCanMoveWindow: Bool { false }
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
  override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : self }
  override func mouseDown(with event: NSEvent) { bar?.press(self, event) }
  override func mouseDragged(with event: NSEvent) { bar?.drag(event) }
  override func mouseUp(with event: NSEvent) { if bar?.drop() == false, isOn(event) { bar?.onOpen(bookmark, event) } }
  override func otherMouseDown(with event: NSEvent) { if event.buttonNumber != 2 { super.otherMouseDown(with: event) } }
  override func otherMouseUp(with event: NSEvent) { if event.buttonNumber != 2 { super.otherMouseUp(with: event) } else if isOn(event) { bar?.onOpen(bookmark, event) } }
  override func menu(for event: NSEvent) -> NSMenu? { bar?.makeMenu(bookmark) }
  override func accessibilityPerformPress() -> Bool { bar?.onOpen(bookmark, nil); return true }
  override func accessibilityPerformShowMenu() -> Bool { bar?.makeMenu(bookmark)?.open(under: self); return true }
}

extension Browser {
  /// For a page that is bookmarked already, it takes the bookmark away.
  @objc func toggleBookmark(_ sender: Any?) {
    guard let url = webPage else { return }
    if let old = Bookmarks.shared.bookmark(for: url) { return removeBookmark(old) }
    Bookmarks.shared.add(url, title: VideoInfo.clean(active.page.title ?? ""))
    if Bookmarks.hidesBar { showNote("Bookmarked", button: "Show Bar") { Bookmarks.hidesBar = false } }
  }

  @objc func toggleBookmarksBar(_ sender: Any?) {
    if Bookmarks.shared.all.isEmpty { return showNote("No bookmarks yet. Click the bookmark button beside the address to add a page.") }
    Bookmarks.hidesBar.toggle()
  }

  private func removeBookmark(_ bookmark: Bookmark) { showNote("Bookmark removed", undo: Bookmarks.shared.remove(bookmark.id)) }

  func openBookmark(_ bookmark: Bookmark, _ event: NSEvent?) {
    if event?.modifierFlags.contains(.command) == true || event?.type == .otherMouseUp {
      openTab(bookmark.url, from: active, inFront: event?.modifierFlags.contains(.shift) == true)
    } else { open(bookmark.url) }
  }

  func bookmarkMenu(_ bookmark: Bookmark) -> NSMenu {
    let menu = NSMenu()
    menu.items = [
      ActionItem("Open in New Tab") { [weak self] in if let self { openTab(bookmark.url, from: active, inFront: false) } },
      ActionItem("Copy Address") { [weak self] in
        self?.clipboard.clearContents()
        self?.clipboard.setString(bookmark.url.absoluteString, forType: .string)
      },
      .separator(),
      ActionItem("Rename…") { [weak self] in self?.renameBookmark(bookmark) },
      ActionItem("Remove") { [weak self] in self?.removeBookmark(bookmark) },
      .separator(),
      ActionItem("Hide Bookmarks Bar") { Bookmarks.hidesBar = true },
    ]
    return menu
  }

  private func renameBookmark(_ bookmark: Bookmark) {
    guard window.attachedSheet == nil else { return }
    let alert = NSAlert(), field = NSTextField(string: bookmark.title)
    alert.messageText = "Rename Bookmark"
    alert.informativeText = Visit.shorten(bookmark.url.absoluteString)
    ["Rename", "Cancel"].forEach { alert.addButton(withTitle: $0) }
    field.frame.size.width = 260
    alert.accessoryView = field
    alert.window.initialFirstResponder = field
    alert.beginSheetModal(for: window) { if $0 == .alertFirstButtonReturn { Bookmarks.shared.rename(bookmark.id, to: field.stringValue) } }
  }
}
