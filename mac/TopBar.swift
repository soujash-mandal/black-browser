import AppKit

enum Style {
  static let gap: CGFloat = 8 // Every margin, and every space between controls
  static let control: CGFloat = 28
  static let radius: CGFloat = 8
  static let stripHeight: CGFloat = 40 // The height macOS gives a compact title bar
  static let rowHeight = control + 2 * gap
  static let back = NSColor(white: 0.09, alpha: 1)
  static let front = NSColor(white: 0.18, alpha: 1) // The selected tab and the address row, so they read as one piece
  static let text = NSColor(white: 0.93, alpha: 1)
  static let dim = NSColor(white: 0.62, alpha: 1)
}

/// A view that lays out from the top left, and moves the window when it is dragged.
class BarView: NSView {
  override var isFlipped: Bool { true }
  override var mouseDownCanMoveWindow: Bool { true }

  init(_ color: NSColor? = nil) {
    super.init(frame: .zero)
    wantsLayer = true
    layer?.backgroundColor = color?.cgColor
  }
  required init?(coder: NSCoder) { fatalError() }
}

/// A small button with one of Apple's symbols, all at one size and weight.
class IconButton: NSButton {
  private var hovered = false { didSet { showState() } }
  private var pressed = false { didSet { showState() } }
  override var isEnabled: Bool { didSet { showState() } }

  init(_ symbol: String, _ label: String, _ target: AnyObject, _ action: Selector, size: CGFloat = 14) {
    super.init(frame: NSRect(x: 0, y: 0, width: Style.control, height: Style.control))
    image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)?
      .withSymbolConfiguration(.init(pointSize: size, weight: .medium))
    imagePosition = .imageOnly
    isBordered = false
    contentTintColor = Style.text
    toolTip = label
    self.target = target
    self.action = action
    wantsLayer = true
    layer?.cornerRadius = Style.radius
    addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self))
  }
  required init?(coder: NSCoder) { fatalError() }

  override var mouseDownCanMoveWindow: Bool { false }
  override func mouseEntered(with event: NSEvent) { hovered = true }
  override func mouseExited(with event: NSEvent) { hovered = false }
  override func mouseDown(with event: NSEvent) {
    pressed = true
    super.mouseDown(with: event) // Returns when the mouse is let go
    pressed = false
  }

  private func showState() {
    layer?.backgroundColor = isEnabled && (hovered || pressed) ? NSColor(white: 1, alpha: pressed ? 0.2 : 0.1).cgColor : nil
  }
}

/// An arrow that turns while the page loads, when a click stops the load instead.
/// It is drawn here, because Apple's symbol is not centred on its circle and would wobble.
final class ReloadButton: IconButton {
  static var reduceMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
  private let arrow = CAShapeLayer()
  private var began: CFTimeInterval = 0
  private var ends: CFTimeInterval = 0 // macOS can keep a finished animation around, so its presence says little

  var isLoading = false {
    didSet {
      guard isLoading != oldValue else { return }
      toolTip = isLoading ? "Stop loading" : "Reload"
      setAccessibilityLabel(toolTip)
      turn()
    }
  }
  override var isEnabled: Bool { didSet { arrow.opacity = isEnabled ? 1 : 0.35 } }

  init(_ target: AnyObject, _ action: Selector) {
    super.init("arrow.clockwise", "Reload", target, action)
    image = nil
    setAccessibilityLabel("Reload")
    // In points from the middle: most of a circle, then the head of the arrow.
    let shape = CGMutablePath()
    shape.addArc(center: .zero, radius: 5.75, startAngle: 0.3, endAngle: -0.75, clockwise: false)
    shape.addLine(to: CGPoint(x: 6, y: -2.2))
    shape.move(to: CGPoint(x: 6, y: -6.2))
    shape.addLine(to: CGPoint(x: 6, y: -2.2))
    shape.addLine(to: CGPoint(x: 2, y: -2.2))
    arrow.path = shape
    arrow.fillColor = nil
    arrow.strokeColor = Style.text.cgColor
    arrow.lineWidth = 1.5
    arrow.lineCap = .round
    arrow.lineJoin = .round
    arrow.position = CGPoint(x: Style.control / 2, y: Style.control / 2)
    layer?.addSublayer(arrow)
  }
  required init?(coder: NSCoder) { fatalError() }

  /// Turns until the load ends, then finishes the turn it is on, so it always shows and comes to rest upright.
  private func turn() {
    guard window != nil else { return }
    let now = arrow.convertTime(CACurrentMediaTime(), from: nil)
    if now >= ends || arrow.animation(forKey: "turn") == nil {
      guard isLoading else { return }
      began = now
    }
    let animation: CABasicAnimation
    if ReloadButton.reduceMotion {
      animation = CABasicAnimation(keyPath: "opacity") // A gentle fade, out and back
      animation.toValue = 0.4
      animation.duration = 0.6
      animation.autoreverses = true
    } else {
      animation = CABasicAnimation(keyPath: "transform.rotation.z")
      animation.byValue = 2 * Double.pi
      animation.duration = 0.9
    }
    let length = animation.duration * (animation.autoreverses ? 2 : 1)
    animation.beginTime = began // The same start as before, so a change never jumps
    let turns = isLoading ? .infinity : max(1, ceil((now - began) / length))
    animation.repeatCount = Float(turns)
    ends = began + turns * length
    arrow.add(animation, forKey: "turn")
  }

  override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); turn() } // Going in or out of full screen stops it
}

final class TabView: BarView {
  let title = NSTextField(labelWithString: "New Tab")
  let icon = NSImageView()
  let line = BarView(NSColor(white: 0.3, alpha: 1)) // Between two tabs that are not selected
  var onSelect: () -> Void = {}
  var onClose: () -> Void = {}
  private var close: IconButton!
  private var selected = false

  init() {
    super.init()
    clipsToBounds = true
    title.font = .systemFont(ofSize: 12)
    title.lineBreakMode = .byTruncatingTail
    close = IconButton("xmark", "Close Tab", self, #selector(closeClicked), size: 9)
    [icon, title, close, line].forEach(addSubview)
    setAccessibilityElement(true)
    setAccessibilityRole(.radioButton)
  }
  required init?(coder: NSCoder) { fatalError() }

  static let noIcon = NSImage(systemSymbolName: "globe", accessibilityDescription: nil)

  func show(_ text: String, icon image: NSImage?, selected: Bool) {
    icon.image = image ?? TabView.noIcon
    icon.contentTintColor = Style.dim
    title.stringValue = text
    title.textColor = selected ? Style.text : Style.dim
    close.contentTintColor = title.textColor
    self.selected = selected
    needsDisplay = true
    toolTip = text
    setAccessibilityLabel(text)
    setAccessibilityValue(selected)
  }

  override func layout() {
    super.layout()
    let middle = Style.stripHeight / 2 - frame.minY // In line with the window buttons
    close.frame = NSRect(x: bounds.width - Style.control, y: middle - Style.control / 2, width: Style.control, height: Style.control)
    let height = title.intrinsicContentSize.height
    icon.frame = NSRect(x: Style.gap, y: middle - 8, width: 16, height: 16)
    let left = icon.frame.maxX + Style.gap
    title.frame = NSRect(x: left, y: middle - height / 2, width: max(0, close.frame.minX - left), height: height)
    line.frame = NSRect(x: bounds.width - 1, y: middle - 8, width: 1, height: 16)
  }

  override func draw(_ dirtyRect: NSRect) {
    guard selected else { return }
    // Round only at the top: the lower corners fall outside the tab, so it runs straight into the address row.
    var shape = bounds
    shape.size.height += Style.radius
    Style.front.setFill()
    NSBezierPath(roundedRect: shape, xRadius: Style.radius, yRadius: Style.radius).fill()
  }

  override var mouseDownCanMoveWindow: Bool { false }
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
  override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : close.hitTest(convert(point, from: superview)) ?? self }
  override func mouseDown(with event: NSEvent) { onSelect() }
  override func accessibilityPerformPress() -> Bool { onSelect(); return true }
  @objc private func closeClicked() { onClose() }
}

/// The row of tabs. It fills the title bar, behind the red, yellow and green buttons.
final class TabStrip: BarView {
  var tabs: [TabView] = [] { didSet { oldValue.filter { !tabs.contains($0) }.forEach { $0.removeFromSuperview() }; tabs.forEach(addSubview); needsLayout = true } }
  let plus: IconButton
  /// macOS hides a window's own buttons in full screen. These are real ones too, and take their place there.
  let fullScreenButtons: [NSButton]

  init(_ browser: Browser, window: NSWindow) {
    plus = IconButton("plus", "New Tab", browser, #selector(Browser.newTab(_:)))
    let kinds: [NSWindow.ButtonType] = [.closeButton, .miniaturizeButton, .zoomButton]
    fullScreenButtons = kinds.compactMap { NSWindow.standardWindowButton($0, for: window.styleMask) }
    super.init(Style.back)
    addSubview(plus)
    for (kind, button) in zip(kinds, fullScreenButtons) {
      button.target = window
      if let own = window.standardWindowButton(kind) { button.frame = NSRect(x: own.frame.minX, y: (Style.stripHeight - own.frame.height) / 2, width: own.frame.width, height: own.frame.height) }
      button.isHidden = true
      addSubview(button)
    }
    fullScreenButtons[0].action = #selector(NSWindow.performClose(_:))
    fullScreenButtons[1].isEnabled = false // macOS can't minimize a window in full screen
    fullScreenButtons[2].action = #selector(NSWindow.toggleFullScreen(_:))
  }
  required init?(coder: NSCoder) { fatalError() }

  override func layout() {
    super.layout()
    let left = fullScreenButtons[2].frame.maxX + Style.gap
    let room = bounds.width - left - Style.control - 2 * Style.gap
    let width = min(220, floor(room / CGFloat(max(1, tabs.count))))
    for (index, tab) in tabs.enumerated() {
      tab.frame = NSRect(x: left + CGFloat(index) * width, y: Style.gap / 2, width: width, height: Style.stripHeight - Style.gap / 2)
      tab.needsLayout = true
    }
    plus.frame.origin = NSPoint(x: left + CGFloat(tabs.count) * width + Style.gap, y: (Style.stripHeight - Style.control) / 2)
  }
}

/// Back, forward, reload, the address and Copy for AI.
final class AddressRow: BarView {
  let back, forward: IconButton
  let reload: ReloadButton
  let address = NSTextField()
  let copy = NSButton(title: "", target: nil, action: nil)
  let field = BarView(Style.back)
  private let note = NSTextField(labelWithString: "") // How a download is going
  private var notes = 0

  init(_ browser: Browser) {
    back = IconButton("chevron.left", "Back", browser, #selector(Browser.goBack(_:)))
    forward = IconButton("chevron.right", "Forward", browser, #selector(Browser.goForward(_:)))
    reload = ReloadButton(browser, #selector(Browser.reloadOrStop(_:)))
    super.init(Style.front)
    field.layer?.cornerRadius = Style.radius
    address.placeholderString = "Enter a web address"
    address.setAccessibilityLabel("Address")
    address.font = .systemFont(ofSize: 13)
    address.textColor = Style.text
    address.isBordered = false
    address.drawsBackground = false
    address.focusRingType = .none
    address.cell?.isScrollable = true
    address.cell?.sendsActionOnEndEditing = false
    address.delegate = browser
    address.target = browser
    address.action = #selector(Browser.openAddress(_:))
    field.addSubview(address)
    copy.isBordered = false
    copy.wantsLayer = true
    copy.layer?.backgroundColor = Style.back.cgColor
    copy.layer?.cornerRadius = Style.radius
    copy.toolTip = "Copy what this tab shows as text, to paste into an AI chat"
    copy.target = browser
    copy.action = #selector(Browser.copyForAI(_:))
    note.font = .systemFont(ofSize: 13)
    note.textColor = Style.dim
    note.lineBreakMode = .byTruncatingMiddle
    [back, forward, reload, field, note, copy].forEach(addSubview)
    showCopy("Copy for AI")
  }
  required init?(coder: NSCoder) { fatalError() }

  func showNote(_ text: String, stays: Bool = false) {
    note.stringValue = text
    note.toolTip = text
    needsLayout = true
    notes += 1
    let shown = notes
    guard !stays, !text.isEmpty else { return }
    DispatchQueue.main.asyncAfter(deadline: .now() + 5) { if shown == self.notes { self.showNote("") } }
  }

  func showCopy(_ text: String) {
    copy.attributedTitle = NSAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: 13), .foregroundColor: Style.text])
    needsLayout = true
  }

  /// Cmd+Return opens what is typed in a new tab.
  override func performKeyEquivalent(with event: NSEvent) -> Bool {
    if [36, 76].contains(event.keyCode), event.modifierFlags.contains(.command), address.currentEditor() != nil, let browser = address.target as? Browser {
      browser.openAddressInNewTab()
      return true
    }
    return super.performKeyEquivalent(with: event)
  }

  override func layout() {
    super.layout()
    var x = Style.gap
    for button in [back, forward, reload] as [NSButton] {
      button.frame.origin = NSPoint(x: x, y: Style.gap)
      x += Style.control + Style.gap
    }
    let copyWidth = ceil(copy.attributedTitle.size().width) + 3 * Style.gap
    copy.frame = NSRect(x: bounds.width - copyWidth - Style.gap, y: Style.gap, width: copyWidth, height: Style.control)
    let height = address.intrinsicContentSize.height
    let noteWidth = note.stringValue.isEmpty ? 0 : min(ceil(note.intrinsicContentSize.width) + Style.gap, bounds.width / 3)
    let right = copy.frame.minX - Style.gap
    note.frame = NSRect(x: right - noteWidth, y: (Style.rowHeight - height) / 2, width: noteWidth, height: height)
    field.frame = NSRect(x: x, y: Style.gap, width: max(0, right - x - (noteWidth > 0 ? noteWidth + Style.gap : 0)), height: Style.control)
    address.frame = NSRect(x: Style.gap, y: (Style.control - height) / 2, width: max(0, field.frame.width - 2 * Style.gap), height: height)
  }
}
