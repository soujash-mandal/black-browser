import AppKit

/// Asks which folders a saved page is in, under the button that saved it. Each tick counts at once.
final class FolderPicker: NSPanel, NSWindowDelegate, NSTextFieldDelegate {
  static let width: CGFloat = 280, most = 8 // Rows before it scrolls
  private unowned let browser: Browser
  private(set) var shown: String? // The id of the page's card
  private(set) weak var button: NSView? // The one it is under
  private(set) var closedAt = 0.0 // When a click outside closed it
  private var isCard = false
  private var top: CGFloat = 0
  private let back = BarView() // Clear, over the glass
  private let heading = NSTextField(labelWithString: "")
  private let scroll = NSScrollView(), list = BarView()
  private(set) var rows: [(folder: PageFolder, row: PanelRow)] = []
  let field = NSTextField()
  private let box = BarView(Style.hover)
  private var add: PanelButton!
  private(set) var show, remove: PanelRow!

  init(_ browser: Browser) {
    self.browser = browser
    super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
    isReleasedWhenClosed = false
    isOpaque = false
    backgroundColor = .clear
    hasShadow = true
    animationBehavior = .none
    collectionBehavior = [.fullScreenAuxiliary, .transient]
    delegate = self
    setAccessibilityLabel("Folders")
    contentView = glass(around: back)
    heading.font = .systemFont(ofSize: 13, weight: .semibold)
    heading.textColor = .labelColor
    scroll.documentView = list
    scroll.drawsBackground = false
    scroll.hasVerticalScroller = true
    scroll.scrollerStyle = .overlay
    scroll.automaticallyAdjustsContentInsets = false
    box.layer?.cornerRadius = 6
    field.font = .systemFont(ofSize: 13)
    field.textColor = .labelColor
    field.placeholderString = "New folder"
    field.isBordered = false
    field.drawsBackground = false
    field.focusRingType = .none
    field.cell?.isScrollable = true
    field.cell?.sendsActionOnEndEditing = false
    field.delegate = self
    field.target = self
    field.action = #selector(addFolder)
    field.setAccessibilityLabel("New folder")
    add = PanelButton("plus", "Add Folder", size: 12) { [weak self] in self?.addFolder() }
    show = PanelRow("Show in Collections", symbol: "rectangle.stack") { [weak self] in
      guard let self, let item else { return }
      hide()
      self.browser.openCollection(item.site)
    }
    remove = PanelRow("Remove", symbol: "trash") { [weak self] in
      guard let self, let item else { return }
      hide()
      self.browser.showNote(item.video == nil ? "Link removed" : "Deleted", undo: Collections.shared.delete([item]))
    }
    [heading, scroll, box, field, add, show, remove].forEach(back.addSubview)
  }

  override var canBecomeKey: Bool { true }

  private var item: CollectionItem? { Collections.shared.items.first { $0.id == shown } }

  // MARK: Opening

  var isOpen: Bool { shown != nil }

  func open(for item: CollectionItem, isNew: Bool, under button: NSView, isCard: Bool = false) {
    guard let window = button.window else { return }
    shown = item.id
    self.button = button
    self.isCard = isCard
    heading.stringValue = isNew ? "Saved. Which folders?" : "Folders for this page"
    field.stringValue = ""
    let place = window.convertToScreen(button.convert(button.bounds, to: nil))
    let screen = window.screen?.visibleFrame ?? place
    top = place.minY - Style.gap
    setFrame(NSRect(x: max(screen.minX + Style.gap, min(place.maxX, screen.maxX - Style.gap) - FolderPicker.width), y: top, width: FolderPicker.width, height: 0), display: false)
    if parent !== window { parent?.removeChildWindow(self); window.addChildWindow(self, ordered: .above) }
    refresh()
    scroll.contentView.scroll(to: .zero)
    makeKeyAndOrderFront(nil)
    makeFirstResponder(rows.isEmpty ? field : nil)
  }

  func hide() {
    guard isOpen else { return }
    shown = nil
    let window = parent, hadKeys = isKeyWindow
    makeFirstResponder(nil)
    parent?.removeChildWindow(self)
    orderOut(nil)
    if hadKeys { window?.makeKey() }
  }

  func windowDidResignKey(_ notification: Notification) {
    guard isOpen else { return }
    closedAt = ProcessInfo.processInfo.systemUptime
    hide()
  }

  // MARK: Rows

  func refresh() {
    guard isOpen else { return }
    guard let item else { return hide() } // It was deleted meanwhile
    let folders = Collections.shared.folders
    if rows.map(\.folder.id) != folders.map(\.id) {
      rows.forEach { $0.row.removeFromSuperview() }
      rows = folders.map { folder in (folder, PanelRow(folder.name) { [weak self] in self?.toggle(folder.id) }) }
      rows.forEach { list.addSubview($0.row) }
    }
    for (index, folder) in folders.enumerated() {
      let isIn = folder.has(item), row = rows[index].row
      rows[index].folder = folder
      row.set(folder.name, symbol: isIn ? "checkmark.square.fill" : "square")
      row.toolTip = folder.name
      row.setAccessibilityRole(.checkBox)
      row.setAccessibilityValue(isIn ? 1 : 0)
    }
    show.isHidden = isCard
    remove.isHidden = isCard
    remove.set(item.video == nil ? "Remove from Collections" : "Delete Page and Video", symbol: "trash")
    arrange()
  }

  private func toggle(_ id: String) {
    guard let item, let folder = Collections.shared.folders.first(where: { $0.id == id }) else { return }
    if folder.has(item) { Collections.shared.take([item], outOf: id) } else { Collections.shared.put([item], in: id) }
    refresh()
  }

  /// With the page in it. One that has this name already is ticked instead.
  @objc private func addFolder() {
    let name = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
    guard let item, !name.isEmpty else { return }
    field.stringValue = ""
    if let old = Collections.shared.folders.first(where: { $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame }) { Collections.shared.put([item], in: old.id) }
    else { _ = Collections.shared.addFolder(name, with: [item]) }
    refresh()
    scroll.contentView.scroll(to: .zero)
  }

  /// The top edge stays where it is, unless the screen ends below.
  private func arrange() {
    let left = Style.gap, width = FolderPicker.width - 2 * Style.gap
    var y = Style.gap
    let height = heading.intrinsicContentSize.height
    heading.frame = NSRect(x: 2 * Style.gap, y: y + (Style.control - height) / 2, width: width - 2 * Style.gap, height: height)
    y += Style.control
    list.frame = NSRect(x: 0, y: 0, width: width, height: CGFloat(rows.count) * Style.control)
    for (index, row) in rows.enumerated() { row.row.frame = NSRect(x: 0, y: CGFloat(index) * Style.control, width: width, height: Style.control) }
    let shownRows = rows.count > FolderPicker.most ? CGFloat(FolderPicker.most) + 0.5 : CGFloat(rows.count) // Half of one tells that there are more
    scroll.frame = NSRect(x: left, y: y, width: width, height: shownRows * Style.control)
    y = scroll.frame.maxY + Style.gap / 2
    box.frame = NSRect(x: left, y: y, width: width, height: Style.control)
    add.frame.origin = NSPoint(x: box.frame.maxX - Style.control, y: y)
    let text = field.intrinsicContentSize.height
    field.frame = NSRect(x: left + Style.gap - 2, y: y + (Style.control - text) / 2, width: width - Style.control - Style.gap, height: text)
    y += Style.control + Style.gap / 2
    for row in [show!, remove!] where !row.isHidden {
      row.frame = NSRect(x: left, y: y, width: width, height: Style.control)
      y += Style.control
    }
    y += Style.gap / 2
    let lowest = (parent?.screen?.visibleFrame.minY).map { $0 + Style.gap } ?? -.infinity
    setFrame(NSRect(x: frame.minX, y: max(lowest, top - y), width: FolderPicker.width, height: y), display: true)
    invalidateShadow()
  }

  // MARK: Keys

  override func keyDown(with event: NSEvent) {
    switch event.keyCode {
    case 53: hide() // Esc
    case 125: move(1)
    case 126: move(-1)
    case 48: move(event.modifierFlags.contains(.shift) ? -1 : 1)
    default: super.keyDown(with: event)
    }
  }

  func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
    switch selector {
    case #selector(cancelOperation): hide()
    case #selector(NSResponder.moveDown), #selector(NSResponder.insertTab): move(1)
    case #selector(NSResponder.moveUp), #selector(NSResponder.insertBacktab): move(-1)
    default: return false
    }
    return true
  }

  private func move(_ by: Int) {
    let all = rows.map { $0.row as NSView } + [field] + [show, remove].filter { !$0.isHidden }
    let now = all.firstIndex { $0 === firstResponder || $0 === field && field.currentEditor() != nil } ?? (by > 0 ? -1 : 0)
    let next = all[(now + by + all.count) % all.count]
    makeFirstResponder(next)
    if next.superview === list { next.scrollToVisible(next.bounds) }
  }
}
