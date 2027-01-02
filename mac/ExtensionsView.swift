import AppKit

/// The extensions, each on a card with what it is, what it may do, and the switch and buttons for it.
final class ExtensionsView: BarView, OwnView {
  private static let width: CGFloat = 980, space: CGFloat = 12

  private weak var browser: Browser?
  private let scroll = NSScrollView(), all = BarView()
  private let name = label("Extensions", 22, .bold, wraps: false)
  private let empty = label(Plugins.isSupported ? "Extensions you add will be listed here. Find them in the Chrome Web Store, or add one from its folder or ZIP file." : "Extensions need macOS 15.4 or newer.", 13, color: Style.dim)
  private lazy var find = TextButton("Find Extensions", "Find Extensions in the Chrome Web Store") { [weak self] in _ = self?.browser?.openTab(Plugins.store, with: nil, inFront: true) }
  private lazy var add = TextButton("Add From a File…") { [weak self] in if let browser = self?.browser { Plugins.choose(in: browser) } }
  private var cards: [PluginCard] = []
  private var state: [PluginCard.Facts]?

  init(_ browser: Browser) {
    self.browser = browser
    super.init(Style.page)
    scroll.documentView = all
    scroll.drawsBackground = false
    scroll.hasVerticalScroller = true
    scroll.scrollerStyle = .overlay
    scroll.automaticallyAdjustsContentInsets = false
    addSubview(scroll)
    ([name, empty] + (Plugins.isSupported ? [find, add] : [])).forEach(all.addSubview)
    NotificationCenter.default.addObserver(self, selector: #selector(refresh), name: Plugins.changed, object: nil)
    refresh()
  }
  required init?(coder: NSCoder) { fatalError() }

  override var mouseDownCanMoveWindow: Bool { false }
  override func mouseDown(with event: NSEvent) {} // Nothing gets through to the page below
  override func viewDidUnhide() { super.viewDidUnhide(); refresh() }

  func focus() { layoutSubtreeIfNeeded(); scroll.focus(([find, add] + cards.flatMap(\.controls)).first { !$0.visibleRect.isEmpty } ?? find) }
  func stop() {}

  @objc func refresh() {
    guard !isHidden, let browser else { return } // In a tab at the back. It catches up when it is shown
    Plugins.readAll()
    let new = Plugins.all.map(PluginCard.Facts.init)
    guard new != state else { return }
    state = new
    let old = cards.flatMap(\.controls), place = old.firstIndex { $0 === window?.firstResponder }
    cards.forEach { $0.removeFromSuperview() }
    cards = new.map { PluginCard($0, in: browser) }
    cards.forEach(all.addSubview)
    empty.isHidden = !cards.isEmpty
    let controls: [NSControl] = [find, add] + cards.flatMap(\.controls)
    for (control, next) in zip(controls, controls.dropFirst() + controls.prefix(1)) { control.nextKeyView = next }
    needsLayout = true
    guard let place else { return }
    layoutSubtreeIfNeeded()
    scroll.focus(controls[min(place + 2, controls.count - 1)]) // The one that took its place
  }

  override func layout() {
    super.layout()
    scroll.frame = bounds
    let isNarrow = bounds.width < 700, margin = (isNarrow ? 2 : 3) * Style.gap, space = ExtensionsView.space, columns = isNarrow ? 1 : 2
    let width = min(ExtensionsView.width, max(0, bounds.width - 2 * margin)), left = ((bounds.width - width) / 2).rounded()
    let high = name.intrinsicContentSize.height
    name.frame = NSRect(x: left - 2, y: margin + ((Style.control - high) / 2).rounded(), width: name.intrinsicContentSize.width + 4, height: high)
    var right = left + width, y = margin
    let isBeside = name.frame.maxX + add.fittingSize.width + find.fittingSize.width + 3 * Style.gap <= right
    if !isBeside { (right, y) = (left + find.fittingSize.width + Style.gap + add.fittingSize.width, y + Style.control + Style.gap) }
    for button in [add, find] {
      let size = button.fittingSize
      button.frame = NSRect(x: right - size.width, y: y, width: size.width, height: size.height)
      right -= size.width + Style.gap
    }
    y += Style.control + 2 * Style.gap
    empty.frame = NSRect(x: left - 2, y: y, width: width, height: textHeight(empty, width))
    let column = ((width - space * CGFloat(columns - 1)) / CGFloat(columns)).rounded(.down)
    for start in stride(from: 0, to: cards.count, by: columns) {
      let row = cards[start..<min(start + columns, cards.count)], height = row.map { $0.height(column) }.max() ?? 0
      for (index, card) in row.enumerated() { card.frame = NSRect(x: left + CGFloat(index) * (column + space), y: y, width: column, height: height) }
      y += height + space
    }
    all.frame = NSRect(x: 0, y: 0, width: bounds.width, height: max(y - space + margin, bounds.height))
  }
}

private final class PluginCard: BarView {
  struct Facts: Equatable {
    let plugin: Plugin, version: String, summary: String, about: String, hasOptions: Bool, hasIcon: Bool
    @MainActor init(_ plugin: Plugin) {
      self.plugin = plugin
      (version, summary) = Plugins.facts(of: plugin)
      about = plugin.isOn ? Plugins.about(plugin) : "Off"
      hasOptions = Plugins.hasOptions(plugin)
      hasIcon = Plugins.icon(of: plugin) != nil
    }
  }

  private static let inset = 2 * Style.gap, side: CGFloat = 36
  let controls: [NSControl] // From left to right
  private let icon = NSImageView(), name: NSTextField, version: NSTextField, summary: NSTextField, about: NSTextField

  init(_ facts: Facts, in browser: Browser) {
    let plugin = facts.plugin
    let options = facts.hasOptions ? TextButton("Options", "Options of \(plugin.name)") { [weak browser] in if let browser { Plugins.openOptions(plugin, in: browser) } } : nil
    let remove = TextButton("Remove…", "Remove \(plugin.name)") { [weak browser] in if let browser { Plugins.remove(plugin, in: browser) } }
    let button = SwitchButton(plugin.name, { Plugins.all.first { $0.id == plugin.id }?.isOn == true }) { [weak browser] in if let browser { Plugins.toggle(plugin, in: browser) } }
    controls = [options, remove, button].compactMap { $0 }
    name = label(plugin.name, 14, .semibold, wraps: false)
    version = label(facts.version.isEmpty ? "" : "Version \(facts.version)", 12, color: Style.dim, wraps: false)
    summary = label(facts.summary, 13)
    about = label(facts.about, 12, color: Style.dim)
    super.init(Style.front)
    border = Style.divider
    layer?.borderWidth = 1
    layer?.cornerRadius = 14
    for text in [name, version] { text.lineBreakMode = .byTruncatingTail }
    for (text, lines) in [(summary, 3), (about, 2)] {
      text.maximumNumberOfLines = lines
      text.cell?.truncatesLastVisibleLine = true
    }
    for text in [name, summary, about] { text.toolTip = text.stringValue }
    icon.image = Plugins.icon(of: plugin) ?? NSImage(systemSymbolName: "puzzlepiece.extension", accessibilityDescription: nil)
    icon.imageScaling = .scaleProportionallyUpOrDown
    icon.contentTintColor = Style.dim
    icon.setAccessibilityElement(false)
    ([icon, name] + [version, summary, about].filter { !$0.stringValue.isEmpty } + controls).forEach(addSubview)
    setAccessibilityElement(true)
    setAccessibilityRole(.group)
    setAccessibilityLabel(plugin.name)
  }
  required init?(coder: NSCoder) { fatalError() }
  override var mouseDownCanMoveWindow: Bool { false }

  private var texts: [NSTextField] { [summary, about].filter { $0.superview != nil } }

  func height(_ width: CGFloat) -> CGFloat {
    let room = width - 2 * PluginCard.inset
    return PluginCard.inset + PluginCard.side + texts.map { textHeight($0, room) + Style.gap }.reduce(Style.gap / 2, +) + 1.5 * Style.gap + Style.control + PluginCard.inset
  }

  override func layout() {
    super.layout()
    let inset = PluginCard.inset, side = PluginCard.side, room = bounds.width - 2 * inset, beside = inset + side + 12
    icon.frame = NSRect(x: inset, y: inset, width: side, height: side)
    name.frame = NSRect(x: beside - 2, y: version.stringValue.isEmpty ? inset + 9 : inset, width: max(0, bounds.width - inset - beside), height: 18)
    version.frame = NSRect(x: beside - 2, y: inset + 19, width: name.frame.width, height: 16)
    var y = inset + side + Style.gap * 1.5
    for text in texts {
      text.frame = NSRect(x: inset - 2, y: y, width: room, height: textHeight(text, room))
      y = text.frame.maxY + Style.gap
    }
    var x = inset
    for control in controls {
      let size = control.fittingSize, isSwitch = control === controls.last
      control.frame = NSRect(x: isSwitch ? bounds.width - inset - size.width : x, y: bounds.height - inset - ((Style.control + size.height) / 2).rounded(), width: size.width, height: size.height)
      x += size.width + Style.gap
    }
  }
}
