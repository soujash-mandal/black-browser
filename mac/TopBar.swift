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
  static let hover = NSColor(white: 1, alpha: 0.08) // Under the mouse
  static let chosen = NSColor(white: 1, alpha: 0.14)
  static let edge = NSColor(white: 1, alpha: 0.5) // Around what the keyboard is at
  static let blue = NSColor(srgbRed: 0.184, green: 0.486, blue: 0.965, alpha: 1) // As in the logo

  /// The app's logo, for a tab without a page. The S is really cut out, so the tab shows through.
  static let logo = NSImage(size: NSSize(width: 16, height: 16), flipped: false) { all in
    guard let context = NSGraphicsContext.current?.cgContext else { return false }
    context.beginTransparencyLayer(auxiliaryInfo: nil) // So that only the logo is cut, not what is behind it
    NSGradient(starting: .white, ending: NSColor(srgbRed: 0.886, green: 0.886, blue: 0.906, alpha: 1))?.draw(in: NSBezierPath(ovalIn: all), angle: -90)
    context.setBlendMode(.destinationOut)
    context.setStrokeColor(.black)
    context.setLineWidth(2.1)
    context.addPath(LogoView.path(CGPoint(x: 8, y: 8), bend: 1.65, reach: 8))
    context.strokePath()
    context.endTransparencyLayer()
    return true
  }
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
  fileprivate var hovered = false { didSet { showState() } }
  fileprivate var pressed = false { didSet { showState() } }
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

/// A button that opens a menu, as soon as the mouse is down.
class OpenerButton: IconButton {
  override func mouseDown(with event: NSEvent) {
    pressed = true
    sendAction(action, to: target) // Returns when the menu closes
    pressed = false
    hovered = window.map { bounds.contains(convert($0.mouseLocationOutsideOfEventStream, from: nil)) } ?? false // The menu kept the mouse to itself
  }
}

/// Three dots, one above the other.
final class MenuButton: OpenerButton {
  init(_ target: AnyObject, _ action: Selector) {
    super.init("ellipsis", "Menu", target, action)
    image = NSImage(size: NSSize(width: 16, height: 16), flipped: false) { _ in
      for y in [3.0, 8, 13] { NSBezierPath(ovalIn: NSRect(x: 6.5, y: y - 1.5, width: 3, height: 3)).fill() }
      return true
    }
    image?.isTemplate = true
    setAccessibilityLabel("Menu")
  }
  required init?(coder: NSCoder) { fatalError() }
}

/// The line of the menu that sets how large the page is. The menu stays open, so it can be clicked again.
final class ZoomRow: BarView {
  private let browser: Browser
  private let name = NSTextField(labelWithString: "Zoom")
  private let percent = NSTextField(labelWithString: "")
  private var less, more, full: IconButton!

  init(_ browser: Browser) {
    self.browser = browser
    super.init()
    let on = browser.window.styleMask.contains(.fullScreen)
    less = IconButton("minus", "Zoom Out", self, #selector(zoomOut), size: 12)
    more = IconButton("plus", "Zoom In", self, #selector(zoomIn), size: 12)
    full = IconButton(on ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right", on ? "Exit Full Screen" : "Enter Full Screen", self, #selector(fullScreen), size: 12)
    name.font = .menuFont(ofSize: 0)
    percent.font = .monospacedDigitSystemFont(ofSize: NSFont.menuFont(ofSize: 0).pointSize, weight: .regular)
    percent.alignment = .center
    [name, less, percent, more, full].forEach(addSubview)
    frame.size = NSSize(width: 250, height: Style.control)
    autoresizingMask = .width
    show()
  }
  required init?(coder: NSCoder) { fatalError() }

  private func show() {
    less.isEnabled = browser.canZoom(-1)
    more.isEnabled = browser.canZoom(1)
    percent.stringValue = "\(Int((browser.zoom * 100).rounded()))%"
    percent.textColor = browser.hasZoom ? .labelColor : .disabledControlTextColor
    name.textColor = percent.textColor
  }

  @objc private func zoomIn() { browser.zoomIn(nil); show() }
  @objc private func zoomOut() { browser.zoomOut(nil); show() }
  @objc private func fullScreen() {
    enclosingMenuItem?.menu?.cancelTracking()
    browser.window.perform(#selector(NSWindow.toggleFullScreen(_:)), with: nil, afterDelay: 0) // Once the menu is gone
  }

  override func layout() {
    super.layout()
    var x = bounds.width - Style.gap - Style.control
    full.frame.origin = NSPoint(x: x, y: 0)
    x -= Style.gap + Style.control
    more.frame.origin = NSPoint(x: x, y: 0)
    let height = percent.intrinsicContentSize.height
    x -= 48
    percent.frame = NSRect(x: x, y: (bounds.height - height) / 2, width: 48, height: height)
    less.frame.origin = NSPoint(x: x - Style.control, y: 0)
    let ticked = enclosingMenuItem?.menu?.items.contains { $0.state == .on } == true // Then macOS moves the other names to the right
    let start: CGFloat = ticked ? 28 : 14
    name.frame = NSRect(x: start, y: percent.frame.minY, width: max(0, less.frame.minX - start), height: height)
  }
}

final class TabView: BarView {
  let title = NSTextField(labelWithString: "New Tab")
  let icon = NSImageView()
  let sound = NSImageView() // While the page makes sound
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
    sound.image = NSImage(systemSymbolName: "speaker.wave.2.fill", accessibilityDescription: nil)?.withSymbolConfiguration(.init(pointSize: 11, weight: .medium))
    sound.contentTintColor = Style.text
    sound.isHidden = true
    [icon, title, sound, close, line].forEach(addSubview)
    setAccessibilityElement(true)
    setAccessibilityRole(.radioButton)
  }
  required init?(coder: NSCoder) { fatalError() }

  static let noIcon = NSImage(systemSymbolName: "globe", accessibilityDescription: nil)

  func show(_ text: String, icon image: NSImage?, selected: Bool, hasSound: Bool) {
    icon.image = image ?? TabView.noIcon
    icon.contentTintColor = Style.dim
    title.stringValue = text
    title.textColor = selected ? Style.text : Style.dim
    close.contentTintColor = title.textColor
    self.selected = selected
    needsDisplay = true
    if sound.isHidden == hasSound { sound.isHidden = !hasSound; needsLayout = true }
    toolTip = text
    setAccessibilityLabel(hasSound ? "\(text), playing sound" : text)
    setAccessibilityValue(selected)
  }

  override func layout() {
    super.layout()
    let middle = Style.stripHeight / 2 - frame.minY // In line with the window buttons
    close.frame = NSRect(x: bounds.width - Style.control, y: middle - Style.control / 2, width: Style.control, height: Style.control)
    let height = title.intrinsicContentSize.height
    icon.frame = NSRect(x: Style.gap, y: middle - 8, width: 16, height: 16)
    let left = icon.frame.maxX + Style.gap
    var right = close.frame.minX
    let isNarrow = right - left < 40 // Then the sound icon takes the place of the site's icon
    icon.isHidden = isNarrow && !sound.isHidden
    sound.frame = isNarrow ? icon.frame : NSRect(x: right - 18, y: middle - 9, width: 18, height: 18)
    if !isNarrow, !sound.isHidden { right = sound.frame.minX - Style.gap / 2 }
    title.frame = NSRect(x: left, y: middle - height / 2, width: max(0, right - left), height: height)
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

/// A click on it goes to the address field, instead of moving the window.
private final class FieldIcon: NSImageView {
  override var mouseDownCanMoveWindow: Bool { false }
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
  override func mouseDown(with event: NSEvent) { sendAction(action, to: target) }
}

/// Back, forward, reload, the address, what can be done with the page, and the menu.
final class AddressRow: BarView {
  let back, forward: IconButton
  let reload: ReloadButton
  let address = NSTextField()
  let menuButton: MenuButton
  let video: OpenerButton, download: DownloadButton, save, collection: IconButton
  private var wanted: [IconButton] = [] // Those that the page has a use for
  let field = BarView(Style.back)
  let icon: NSImageView = FieldIcon() // The site's, at the start of the field

  init(_ browser: Browser) {
    back = IconButton("chevron.left", "Back", browser, #selector(Browser.goBack(_:)))
    forward = IconButton("chevron.right", "Forward", browser, #selector(Browser.goForward(_:)))
    reload = ReloadButton(browser, #selector(Browser.reloadOrStop(_:)))
    menuButton = MenuButton(browser, #selector(Browser.openMenu(_:)))
    video = OpenerButton("play.rectangle", "Video Tools", browser, #selector(Browser.openVideoPanel(_:)))
    download = DownloadButton(browser, #selector(Browser.openDownload(_:)))
    save = IconButton("bookmark", "Save to Collection (⌘D)", browser, #selector(Browser.savePage(_:)))
    collection = IconButton("rectangle.stack", "Go to Collection", browser, #selector(Browser.openSiteCollection(_:)))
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
    icon.contentTintColor = Style.dim
    icon.setAccessibilityElement(false)
    icon.target = browser
    icon.action = #selector(Browser.focusAddress(_:))
    [icon, address].forEach(field.addSubview)
    [back, forward, reload, field, video, download, save, collection, menuButton].forEach(addSubview)
  }
  required init?(coder: NSCoder) { fatalError() }

  func show(video: Bool, download: Bool, save: Bool, isSaved: Bool, collection: String?) {
    let new = [(self.video as IconButton, video), (self.download, download), (self.save, save), (self.collection, collection != nil)].filter(\.1).map(\.0)
    if new != wanted { wanted = new; needsLayout = true }
    let label = isSaved ? "Saved to Collection (⌘D)" : "Save to Collection (⌘D)"
    if self.save.toolTip != label {
      self.save.toolTip = label
      self.save.image = NSImage(systemSymbolName: isSaved ? "bookmark.fill" : "bookmark", accessibilityDescription: label)?.withSymbolConfiguration(.init(pointSize: 14, weight: .medium))
      self.save.setAccessibilityLabel(label)
    }
    if let collection { self.collection.toolTip = "Go to \(collection) in Collections" }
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
    menuButton.frame.origin = NSPoint(x: bounds.width - Style.control - Style.gap, y: Style.gap)
    let height = address.intrinsicContentSize.height
    // In a narrow window the address comes first. All that is left out is in the menu too, except the video tools.
    var right = menuButton.frame.minX - Style.gap
    let step = Style.control + Style.gap, count = max(0, Int((right - x - 160) / step))
    let shown = [download, save, video, collection].filter(wanted.contains).prefix(count)
    for button in [collection, save, download, video] {
      button.isHidden = !shown.contains(button)
      if button.isHidden { continue }
      button.frame.origin = NSPoint(x: right - Style.control, y: Style.gap)
      right -= step
    }
    field.frame = NSRect(x: x, y: Style.gap, width: max(0, right - x), height: Style.control)
    icon.frame = NSRect(x: Style.gap, y: (Style.control - 16) / 2, width: 16, height: 16)
    let start = icon.frame.maxX + Style.gap
    address.frame = NSRect(x: start, y: (Style.control - height) / 2, width: max(0, field.frame.width - start - Style.gap), height: height)
  }
}
