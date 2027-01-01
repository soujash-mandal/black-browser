import AppKit

/// Every visited page, by day.
final class HistoryView: BarView, OwnView, NSTableViewDataSource, NSTableViewDelegate, NSTextFieldDelegate {
  private enum Line { case day(String), visit(Visit) }
  private static let width: CGFloat = 800

  let search = NSTextField()
  let table = HistoryTable()
  private let field = BarView(Style.raised)
  private let clear = NSButton(title: "", target: nil, action: #selector(AppDelegate.clearHistory(_:)))
  private let scroll = NSScrollView()
  private let empty = NSTextField(labelWithString: "")
  private var lines: [Line] = []
  var onOpen: (_ url: URL, _ newTab: Bool) -> Void = { _, _ in }

  init() {
    super.init(Style.page)
    field.layer?.cornerRadius = Style.radius
    search.placeholderAttributedString = Style.hint("Search history")
    search.setAccessibilityLabel("Search history")
    search.font = .systemFont(ofSize: 13)
    search.textColor = Style.text
    search.isBordered = false
    search.drawsBackground = false
    search.focusRingType = .none
    search.cell?.isScrollable = true
    search.delegate = self
    field.addSubview(search)

    clear.isBordered = false
    clear.wantsLayer = true
    clear.layer?.cornerRadius = Style.radius
    clear.attributedTitle = NSAttributedString(string: "Clear History…", attributes: [.font: NSFont.systemFont(ofSize: 13), .foregroundColor: Style.text])

    table.addTableColumn(NSTableColumn(identifier: .init("page")))
    table.headerView = nil
    table.style = .plain
    table.backgroundColor = .clear
    table.intercellSpacing = .zero
    table.rowHeight = 36
    table.dataSource = self
    table.delegate = self
    table.target = self
    table.action = #selector(clicked)
    table.setAccessibilityLabel("History")
    table.onKey = { [weak self] in self?.pressed($0) ?? false }
    scroll.documentView = table
    scroll.drawsBackground = false
    scroll.hasVerticalScroller = true
    scroll.scrollerStyle = .overlay
    scroll.automaticallyAdjustsContentInsets = false
    empty.textColor = Style.dim
    empty.alignment = .center
    [field, clear, scroll, empty].forEach(addSubview)
    NotificationCenter.default.addObserver(self, selector: #selector(refresh), name: History.changed, object: nil)
    repaint()
    refresh()
  }
  required init?(coder: NSCoder) { fatalError() }

  override func paint() {
    super.paint()
    clear.layer?.backgroundColor = Style.raised.cgColor
  }

  override var mouseDownCanMoveWindow: Bool { false }
  override func viewDidUnhide() { super.viewDidUnhide(); refresh() }

  func focus() { window?.makeFirstResponder(search) }
  func stop() {}

  override func layout() {
    super.layout()
    let width = min(HistoryView.width, bounds.width - 4 * Style.gap)
    let x = ((bounds.width - width) / 2).rounded()
    let top = 3 * Style.gap
    let clearWidth = ceil(clear.attributedTitle.size().width) + 3 * Style.gap
    clear.frame = NSRect(x: x + width - clearWidth, y: top, width: clearWidth, height: Style.control)
    field.frame = NSRect(x: x, y: top, width: clear.frame.minX - Style.gap - x, height: Style.control)
    let height = search.intrinsicContentSize.height
    search.frame = NSRect(x: Style.gap, y: (Style.control - height) / 2, width: field.frame.width - 2 * Style.gap, height: height)
    let y = field.frame.maxY + Style.gap
    scroll.frame = NSRect(x: x, y: y, width: width, height: max(0, bounds.height - y))
    table.tableColumns[0].width = width
    empty.frame = NSRect(x: x, y: y + 6 * Style.gap, width: width, height: 20)
  }

  // MARK: Pages

  private static func day(_ date: Date) -> String {
    if Calendar.current.isDateInToday(date) { return "Today" }
    if Calendar.current.isDateInYesterday(date) { return "Yesterday" }
    return date.formatted(.dateTime.weekday(.wide).day().month(.wide).year())
  }

  @objc func refresh() {
    if isHidden { return } // In a tab at the back. It catches up when it is shown
    let chosen = visit(at: table.selectedRow)?.url
    let found = History.shared.search(search.stringValue)
    lines = []
    var last: Date?
    for visit in found {
      if last.map({ !Calendar.current.isDate($0, inSameDayAs: visit.last) }) ?? true { lines.append(.day(HistoryView.day(visit.last))) }
      last = visit.last
      lines.append(.visit(visit))
    }
    empty.stringValue = found.isEmpty ? (search.stringValue.isEmpty ? "Pages you visit will be listed here." : "No pages found.") : ""
    table.reloadData()
    if let chosen, let row = lines.indices.first(where: { visit(at: $0)?.url == chosen }) { table.selectRowIndexes([row], byExtendingSelection: false) }
  }

  private func visit(at row: Int) -> Visit? {
    guard lines.indices.contains(row), case .visit(let visit) = lines[row] else { return nil }
    return visit
  }

  @objc private func clicked() {
    if let visit = visit(at: table.clickedRow) { onOpen(visit.url, NSApp.currentEvent?.modifierFlags.contains(.command) == true) }
  }

  private func remove(_ row: Int) {
    guard let visit = visit(at: row) else { return }
    History.shared.remove(visit.url)
    if let next = [row, row - 1].first(where: { self.visit(at: $0) != nil }) { table.selectRowIndexes([next], byExtendingSelection: false) }
  }

  // MARK: Keys

  func controlTextDidChange(_ notification: Notification) { refresh() }

  private func clearSearch() {
    search.stringValue = ""
    refresh()
  }

  func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
    switch command {
    case #selector(NSResponder.moveDown(_:)):
      guard lines.count > 1 else { return true }
      window?.makeFirstResponder(table)
      table.selectRowIndexes([1], byExtendingSelection: false) // Below the first day
    case #selector(NSResponder.cancelOperation(_:)): clearSearch()
    default: return false
    }
    return true
  }

  private func pressed(_ event: NSEvent) -> Bool {
    switch event.keyCode {
    case 36, 76: if let visit = visit(at: table.selectedRow) { onOpen(visit.url, event.modifierFlags.contains(.command)) }
    case 51, 117: remove(table.selectedRow)
    case 53: clearSearch()
    default: return false
    }
    return true
  }

  // MARK: Table

  func numberOfRows(in table: NSTableView) -> Int { lines.count }
  func tableView(_ table: NSTableView, shouldSelectRow row: Int) -> Bool { visit(at: row) != nil }
  func tableView(_ table: NSTableView, rowViewForRow row: Int) -> NSTableRowView? { HistoryRow() }

  func tableView(_ table: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
    switch lines[row] {
    case .day(let day): DayCell(day)
    case .visit(let visit): VisitCell(visit) { History.shared.remove(visit.url) }
    }
  }
}

final class HistoryTable: NSTableView {
  var onKey: (NSEvent) -> Bool = { _ in false }
  override func keyDown(with event: NSEvent) { if !onKey(event) { super.keyDown(with: event) } }
}

/// Lights up under the mouse, and when it is chosen with the keyboard.
private final class HistoryRow: NSTableRowView {
  private var hovered = false {
    didSet {
      needsDisplay = true
      (subviews.first { $0 is VisitCell } as? VisitCell)?.remove.isHidden = !hovered
    }
  }

  init() {
    super.init(frame: .zero)
    addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self))
  }
  required init?(coder: NSCoder) { fatalError() }

  override func mouseEntered(with event: NSEvent) { hovered = subviews.contains { $0 is VisitCell } }
  override func mouseExited(with event: NSEvent) { hovered = false }

  override func drawBackground(in dirtyRect: NSRect) {
    guard hovered || isSelected else { return }
    (isSelected ? Style.chosen : Style.hover).setFill()
    NSBezierPath(roundedRect: bounds, xRadius: Style.radius, yRadius: Style.radius).fill()
  }
  override func drawSelection(in dirtyRect: NSRect) {}
}

private final class DayCell: BarView {
  private let label: NSTextField

  init(_ day: String) {
    label = NSTextField(labelWithString: day)
    super.init()
    label.font = .systemFont(ofSize: 13, weight: .semibold)
    label.textColor = Style.text
    addSubview(label)
  }
  required init?(coder: NSCoder) { fatalError() }

  override func layout() {
    super.layout()
    let height = label.intrinsicContentSize.height
    label.frame = NSRect(x: Style.gap, y: bounds.height - height - Style.gap, width: bounds.width - 2 * Style.gap, height: height)
  }
}

private final class VisitCell: BarView {
  let remove: IconButton
  private let icon = NSImageView()
  private let time: NSTextField
  private let title: NSTextField
  private let address: NSTextField
  private let onRemove: () -> Void

  init(_ visit: Visit, onRemove: @escaping () -> Void) {
    self.onRemove = onRemove
    time = NSTextField(labelWithString: visit.last.formatted(date: .omitted, time: .shortened))
    title = NSTextField(labelWithString: visit.title.isEmpty ? visit.short : visit.title)
    address = NSTextField(labelWithString: visit.title.isEmpty ? "" : visit.short)
    remove = IconButton("xmark", "Remove from history", NSNull(), #selector(removePage), size: 10)
    super.init()
    remove.target = self
    remove.isHidden = true
    icon.image = SiteIcon.known(for: visit.url)
    icon.contentTintColor = Style.dim
    title.textColor = Style.text
    for label in [time, title, address] {
      label.font = .systemFont(ofSize: 13)
      label.lineBreakMode = .byTruncatingTail
      if label !== title { label.textColor = Style.dim }
    }
    time.font = .monospacedDigitSystemFont(ofSize: 13, weight: .regular)
    toolTip = visit.url.absoluteString
    [time, icon, title, address, remove].forEach(addSubview)
  }
  required init?(coder: NSCoder) { fatalError() }

  @objc private func removePage() { onRemove() }

  override func layout() {
    super.layout()
    let height = title.intrinsicContentSize.height
    let y = (bounds.height - height) / 2
    time.frame = NSRect(x: Style.gap, y: y, width: 64, height: height)
    icon.frame = NSRect(x: time.frame.maxX + Style.gap, y: (bounds.height - 16) / 2, width: 16, height: 16)
    remove.frame.origin = NSPoint(x: bounds.width - Style.control - Style.gap / 2, y: (bounds.height - Style.control) / 2)
    let x = icon.frame.maxX + Style.gap
    let room = remove.frame.minX - Style.gap - x
    // The title takes what it needs, but leaves the address at least a third.
    let needed = ceil(title.attributedStringValue.size().width) + 6 // A label keeps a little room at its sides
    let titleWidth = min(needed, address.stringValue.isEmpty ? room : room * 2 / 3)
    title.frame = NSRect(x: x, y: y, width: titleWidth, height: height)
    address.frame = NSRect(x: x + titleWidth + Style.gap, y: y, width: max(0, room - titleWidth - Style.gap), height: height)
  }
}
