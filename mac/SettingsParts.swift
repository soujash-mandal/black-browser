import AppKit

/// What the tiles of the Settings page are made of, besides text and buttons.

func fileSize(_ bytes: Int) -> String { bytes.formatted(.byteCount(style: .file, spellsOutZero: false)) }

/// One bar for everything that was downloaded, split by site, with the names and sizes below it.
final class SpaceBar: BarView, TilePart {
  private static let high: CGFloat = 12, line: CGFloat = 18, colors = [Style.accent, Style.second, Style.third]
  private let parts: [(name: String, bytes: Int)], names: [NSTextField]

  init(_ space: VideoLibrary.Space?) { // None while it is measured
    parts = space?.parts ?? []
    names = parts.map { part in
      let name = label("\(part.name) \(fileSize(part.bytes))", 12, color: Style.dim, wraps: false)
      name.lineBreakMode = .byTruncatingMiddle
      name.toolTip = name.stringValue
      return name
    }
    super.init()
    names.forEach(addSubview)
  }
  required init?(coder: NSCoder) { fatalError() }
  override var mouseDownCanMoveWindow: Bool { false }

  /// Beside each other as long as there is room.
  private func places(_ width: CGFloat) -> [NSRect] {
    var x: CGFloat = 0, y = SpaceBar.high + Style.gap
    return names.map { name in
      let wide = min(width, 12 + ceil(name.intrinsicContentSize.width) + 4)
      if x > 0, x + wide > width { x = 0; y += SpaceBar.line }
      defer { x += wide + 12 }
      return NSRect(x: x, y: y, width: wide, height: SpaceBar.line)
    }
  }
  func height(_ width: CGFloat) -> CGFloat { places(width).last?.maxY ?? SpaceBar.high }

  override func layout() {
    super.layout()
    for (name, place) in zip(names, places(bounds.width)) { name.frame = NSRect(x: place.minX + 10, y: place.minY + 1, width: place.width - 10, height: 16) }
    needsDisplay = true
  }

  override func draw(_ dirtyRect: NSRect) {
    let bar = NSRect(x: 0, y: 0, width: bounds.width, height: SpaceBar.high), space = Style.tight
    for (color, place) in zip(SpaceBar.colors, places(bounds.width)) {
      color.setFill()
      NSBezierPath(roundedRect: NSRect(x: place.minX, y: place.midY - 4, width: 8, height: 8), xRadius: 2, yRadius: 2).fill()
    }
    NSBezierPath(roundedRect: bar, xRadius: 6, yRadius: 6).addClip()
    if parts.isEmpty { Style.track.setFill(); return bar.fill() }
    let least: CGFloat = 4, room = bar.width - space * CGFloat(parts.count - 1) - least * CGFloat(parts.count) // Also the smallest can be seen
    let all = CGFloat(parts.map(\.bytes).reduce(0, +))
    var x: CGFloat = 0
    for (color, part) in zip(SpaceBar.colors, parts) {
      let wide = least + room * CGFloat(part.bytes) / all
      color.setFill()
      NSRect(x: x, y: 0, width: wide, height: bar.height).fill(using: .sourceOver)
      x += wide + space
    }
  }
}

/// How many pages the history has, and beside that a bar for each of the last days.
final class HistoryFacts: BarView, TilePart {
  private let number: NSTextField, text: NSTextField, days: DayBars

  init(_ pages: Int, _ days: [Int], until today: Date) {
    number = bigNumber(pages.formatted())
    text = label(pages == 1 ? "page on this Mac" : "pages on this Mac", 12, color: Style.dim, wraps: false)
    self.days = DayBars(days, until: today)
    super.init()
    [number, text, self.days].forEach(addSubview)
  }
  required init?(coder: NSCoder) { fatalError() }
  override var mouseDownCanMoveWindow: Bool { false }
  func height(_ width: CGFloat) -> CGFloat { 76 }

  override func layout() {
    super.layout()
    let left = ceil(max(number.intrinsicContentSize.width, text.intrinsicContentSize.width)) + 4, high = number.intrinsicContentSize.height
    number.frame = NSRect(x: -2, y: 0, width: left, height: high)
    text.frame = NSRect(x: -2, y: high + 8, width: left, height: 16)
    let wide = min(250, bounds.width - left - 2 * Style.gap)
    days.frame = NSRect(x: bounds.width - wide, y: 0, width: wide, height: bounds.height)
  }
}

/// Today is at the end, in blue.
private final class DayBars: BarView {
  private static let text: CGFloat = 18
  private let pages: [Int], days: [Date]
  private var tips: [NSString] = [] // macOS doesn't hold on to them

  init(_ pages: [Int], until today: Date) {
    self.pages = pages
    days = pages.indices.map { Calendar.current.date(byAdding: .day, value: $0 - pages.count + 1, to: today) ?? today }
    super.init()
    setAccessibilityElement(true)
    setAccessibilityRole(.image)
    setAccessibilityLabel("Pages by the day you last visited them. " + pages.indices.map { "\(name($0)): \(pages[$0])" }.joined(separator: ", "))
  }
  required init?(coder: NSCoder) { fatalError() }
  override var mouseDownCanMoveWindow: Bool { false }

  private func name(_ index: Int) -> String { index == pages.count - 1 ? "Today" : days[index].formatted(.dateTime.weekday(.wide)) }
  private var column: CGFloat { bounds.width / CGFloat(pages.count) }

  override func layout() {
    super.layout()
    removeAllToolTips()
    tips = pages.indices.map { "\(name($0)): \(pages[$0].formatted()) page\(pages[$0] == 1 ? "" : "s") last visited that day" as NSString }
    for (index, tip) in tips.enumerated() { addToolTip(NSRect(x: CGFloat(index) * column, y: 0, width: column, height: bounds.height), owner: tip, userData: nil) }
    needsDisplay = true
  }

  override func draw(_ dirtyRect: NSRect) {
    let most = max(1, pages.max() ?? 1), high = bounds.height - DayBars.text
    for (index, count) in pages.enumerated() {
      let isToday = index == pages.count - 1, tall = count == 0 ? 2 : max(4, high * CGFloat(count) / CGFloat(most))
      let place = NSRect(x: CGFloat(index) * column + 3, y: high - tall, width: column - 6, height: tall)
      (isToday ? Style.accent : Style.third).setFill()
      NSBezierPath(roundedRect: place, xRadius: min(3, tall / 2), yRadius: min(3, tall / 2)).fill()
      let day = days[index].formatted(.dateTime.weekday(column < 30 ? .narrow : .abbreviated)) as NSString
      let look: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 11, weight: isToday ? .semibold : .regular), .foregroundColor: isToday ? Style.text : Style.dim]
      day.draw(at: NSPoint(x: place.midX - day.size(withAttributes: look).width / 2, y: high + 3), withAttributes: look)
    }
  }
}

/// The programs that downloads need, and if they are there.
final class ToolList: BarView, TilePart {
  private static let row: CGFloat = 24
  private let rows: [(name: NSTextField, icon: NSImageView, state: NSTextField)]

  init(missing: [String]) {
    rows = VideoDownload.programs.map { program in
      let isThere = !missing.contains(program), icon = NSImageView()
      icon.image = NSImage(systemSymbolName: isThere ? "checkmark.circle.fill" : "exclamationmark.triangle.fill", accessibilityDescription: nil)
      icon.contentTintColor = isThere ? .systemGreen : .systemOrange
      icon.setAccessibilityElement(false)
      return (label(program, 13, wraps: false), icon, label(isThere ? "Ready" : "Missing", 13, wraps: false))
    }
    super.init()
    for row in rows { [row.name, row.icon, row.state].forEach(addSubview) }
  }
  required init?(coder: NSCoder) { fatalError() }
  override var mouseDownCanMoveWindow: Bool { false }
  func height(_ width: CGFloat) -> CGFloat { CGFloat(rows.count) * ToolList.row }

  override func layout() {
    super.layout()
    for (index, row) in rows.enumerated() {
      let y = CGFloat(index) * ToolList.row + 4, wide = ceil(row.state.intrinsicContentSize.width) + 4
      row.state.frame = NSRect(x: bounds.width - wide + 2, y: y, width: wide, height: 16)
      row.icon.frame = NSRect(x: row.state.frame.minX - 17, y: y, width: 16, height: 16)
      row.name.frame = NSRect(x: -2, y: y, width: max(0, row.icon.frame.minX), height: 16)
    }
  }
}

// MARK: Controls

/// A circle with its name. The chosen one has a thick ring.
final class RadioButton: OptionButton {
  private let name: NSAttributedString

  override init(_ name: String, _ now: @escaping () -> Bool, _ pick: @escaping () -> Void) {
    self.name = NSAttributedString(string: name, attributes: [.font: NSFont.systemFont(ofSize: 13), .foregroundColor: Style.text])
    super.init(name, now, pick)
    layer?.cornerRadius = 6
  }
  required init?(coder: NSCoder) { fatalError() }
  override var fittingSize: NSSize { NSSize(width: 6 + 14 + 9 + ceil(name.size().width) + 8, height: Style.control) }

  override func paint() {
    super.paint()
    layer?.backgroundColor = hovered ? Style.hover.cgColor : nil
    layer?.borderWidth = focused ? 1 : 0
    layer?.borderColor = Style.edge.cgColor
  }

  override func draw(_ dirtyRect: NSRect) {
    let wide: CGFloat = isChosen ? 4.5 : 1.5
    let ring = NSBezierPath(ovalIn: NSRect(x: 6, y: bounds.midY - 7, width: 14, height: 14).insetBy(dx: wide / 2, dy: wide / 2))
    ring.lineWidth = wide
    (isChosen ? Style.accent : Style.dim).setStroke()
    ring.stroke()
    name.draw(at: NSPoint(x: 29, y: ((bounds.height - name.size().height) / 2).rounded()))
  }
}

final class SwitchButton: OptionButton {
  override init(_ name: String, _ now: @escaping () -> Bool, _ pick: @escaping () -> Void) {
    super.init(name, now, pick)
    setAccessibilityRole(.checkBox)
    setAccessibilitySubrole(.switch)
    layer?.cornerRadius = 12
  }
  required init?(coder: NSCoder) { fatalError() }
  override var fittingSize: NSSize { NSSize(width: 38, height: 24) }

  override func paint() {
    super.paint()
    layer?.borderWidth = focused ? 1 : 0
    layer?.borderColor = Style.edge.cgColor
  }

  override func draw(_ dirtyRect: NSRect) {
    let all = bounds.insetBy(dx: 2, dy: 2)
    (isChosen ? Style.accent : Style.third).setFill()
    NSBezierPath(roundedRect: all, xRadius: all.height / 2, yRadius: all.height / 2).fill()
    NSColor.white.setFill()
    NSBezierPath(ovalIn: NSRect(x: isChosen ? all.maxX - 18 : all.minX + 2, y: all.midY - 8, width: 16, height: 16)).fill()
  }
}

/// Parts beside each other, or below each other when there is no room.
final class PartRow: BarView, TilePart {
  private let parts: [NSView]
  init(_ parts: [NSView]) {
    self.parts = parts
    super.init()
    parts.forEach(addSubview)
  }
  required init?(coder: NSCoder) { fatalError() }
  override var mouseDownCanMoveWindow: Bool { false }

  private func places(_ width: CGFloat) -> [NSRect] {
    let sizes = parts.map(\.fittingSize)
    if sizes.map(\.width).reduce(CGFloat(parts.count - 1) * Style.gap, +) <= width {
      let high = sizes.map(\.height).max() ?? 0
      var x: CGFloat = 0
      return sizes.map { size in
        defer { x += size.width + Style.gap }
        return NSRect(x: x, y: ((high - size.height) / 2).rounded(), width: size.width, height: size.height)
      }
    }
    var y: CGFloat = 0
    return sizes.map { size in
      defer { y += size.height + Style.gap }
      return NSRect(x: 0, y: y, width: min(width, size.width), height: size.height)
    }
  }
  func height(_ width: CGFloat) -> CGFloat { places(width).map(\.maxY).max() ?? 0 }
  override func layout() {
    super.layout()
    for (part, place) in zip(parts, places(bounds.width)) { part.frame = place }
  }
}

final class RadioList: BarView, TilePart {
  private let buttons: [RadioButton]
  init(_ name: String, _ buttons: [RadioButton]) {
    self.buttons = buttons
    super.init()
    buttons.forEach(addSubview)
    setAccessibilityElement(true)
    setAccessibilityRole(.radioGroup)
    setAccessibilityLabel(name)
  }
  required init?(coder: NSCoder) { fatalError() }
  override var mouseDownCanMoveWindow: Bool { false }
  func height(_ width: CGFloat) -> CGFloat { CGFloat(buttons.count) * Style.control }
  override func layout() {
    super.layout()
    for (index, button) in buttons.enumerated() { button.frame = NSRect(origin: NSPoint(x: -6, y: CGFloat(index) * Style.control), size: button.fittingSize) }
  }
}

/// What a switch is for, with the switch at the right.
final class SwitchRow: BarView, TilePart {
  private let text: NSTextField, button: SwitchButton
  init(_ text: String, _ button: SwitchButton) {
    self.text = label(text, 13, wraps: false)
    self.button = button
    super.init()
    self.text.setAccessibilityElement(false) // The switch says it
    [self.text, button].forEach(addSubview)
  }
  required init?(coder: NSCoder) { fatalError() }
  override var mouseDownCanMoveWindow: Bool { false }
  func height(_ width: CGFloat) -> CGFloat { 24 }
  override func layout() {
    super.layout()
    button.frame = NSRect(x: bounds.width - 36, y: 0, width: 38, height: 24)
    text.frame = NSRect(x: -2, y: 4, width: max(0, button.frame.minX - Style.gap), height: 16)
  }
}

/// A plugin, with what it may do and the switch and buttons for it.
final class PluginRow: BarView, TilePart {
  struct Facts: Equatable {
    let plugin: Plugin, about: String, hasOptions: Bool
    @MainActor init(_ plugin: Plugin) { (self.plugin, about, hasOptions) = (plugin, plugin.isOn ? Plugins.about(plugin) : "Off", Plugins.hasOptions(plugin)) }
  }

  let controls: [NSControl] // From left to right
  private let icon = NSImageView(), name: NSTextField, about: NSTextField

  init(_ facts: Facts, in browser: Browser) {
    let plugin = facts.plugin
    let options = facts.hasOptions ? TextButton("Options", "Options of \(plugin.name)") { [weak browser] in if let browser { Plugins.openOptions(plugin, in: browser) } } : nil
    let remove = TextButton("Remove…", "Remove \(plugin.name)") { [weak browser] in if let browser { Plugins.remove(plugin, in: browser) } }
    let button = SwitchButton(plugin.name, { Plugins.all.first { $0.id == plugin.id }?.isOn == true }) { [weak browser] in if let browser { Plugins.toggle(plugin, in: browser) } }
    controls = [options, remove, button].compactMap { $0 }
    name = label(plugin.name, 13, wraps: false)
    about = label(facts.about, 12, color: Style.dim, wraps: false)
    super.init()
    for text in [name, about] {
      text.lineBreakMode = .byTruncatingTail
      text.toolTip = text.stringValue
    }
    icon.image = Plugins.icon(of: plugin) ?? NSImage(systemSymbolName: "puzzlepiece.extension", accessibilityDescription: nil)
    icon.imageScaling = .scaleProportionallyUpOrDown
    icon.contentTintColor = Style.dim
    icon.setAccessibilityElement(false)
    ([icon, name, about] + controls).forEach(addSubview)
  }
  required init?(coder: NSCoder) { fatalError() }
  override var mouseDownCanMoveWindow: Bool { false }
  func height(_ width: CGFloat) -> CGFloat { 36 }

  override func layout() {
    super.layout()
    var right = bounds.width
    for control in controls.reversed() {
      let size = control.fittingSize
      right -= size.width
      control.frame = NSRect(x: right, y: ((bounds.height - size.height) / 2).rounded(), width: size.width, height: size.height)
      right -= Style.gap
    }
    icon.frame = NSRect(x: 0, y: 6, width: 24, height: 24)
    name.frame = NSRect(x: 32, y: 1, width: max(0, right - 32), height: 17)
    about.frame = NSRect(x: 32, y: 19, width: max(0, right - 32), height: 16)
  }
}
