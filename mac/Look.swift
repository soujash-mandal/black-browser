import AppKit

/// The colour of what is chosen, switched on or under way. Not of the logo, or of signs such as the green tick.
enum Accent: String, CaseIterable {
  case blue, green, orange, pink, graphite

  static var chosen: Accent {
    get { UserDefaults.standard.string(forKey: "accent").flatMap(Accent.init) ?? .blue }
    set {
      UserDefaults.standard.set(newValue.rawValue, forKey: "accent")
      MainActor.assumeIsolated { NSApp.windows.compactMap { $0.contentView?.superview ?? $0.contentView }.forEach(repaint) }
    }
  }

  @MainActor private static func repaint(_ view: NSView) {
    (view as? Painted)?.repaint()
    view.needsDisplay = true
    view.subviews.forEach(repaint)
  }

  var title: String { rawValue.capitalized }

  /// Each can be told from what is behind it, and white can be told from it, by at least 3 to 1.
  var color: NSColor {
    switch self {
    case .blue: Style.blue
    case .green: Style.color(Style.hex(0x2a9d54), Style.hex(0x1f8a46))
    case .orange: Style.color(Style.hex(0xd9701a), Style.hex(0xc25a00))
    case .pink: Style.color(Style.hex(0xe84a80), Style.hex(0xd6336c))
    case .graphite: Style.color(Style.hex(0x8a8a92), Style.hex(0x6b6b72))
    }
  }
}

/// What is behind the logo and the shortcuts in an empty tab.
enum Backdrop: String, CaseIterable {
  case plain, glow, dusk
  static let changed = Notification.Name("BackdropChanged")

  static var chosen: Backdrop {
    get { UserDefaults.standard.string(forKey: "backdrop").flatMap(Backdrop.init) ?? .plain }
    set {
      UserDefaults.standard.set(newValue.rawValue, forKey: "backdrop")
      NotificationCenter.default.post(name: changed, object: nil)
    }
  }

  var title: String { rawValue.capitalized }
  var look: NSAppearance? { self == .dusk ? Style.night : nil } // Dusk is dark in both themes

  private static let duskColors = [0x943f33, 0x6d3a5c, 0x2a2a55, 0x10142e].map(Style.hex)
  var top: NSColor? { self == .dusk ? Backdrop.duskColors.last : nil } // For the bars above it

  /// From the bottom up. The layer must not be in a view that is upside down.
  func paint(_ layer: CAGradientLayer) {
    layer.backgroundColor = Style.ground.cgColor
    switch self {
    case .plain: layer.colors = nil
    case .glow:
      layer.type = .radial
      layer.startPoint = CGPoint(x: 0.5, y: 0)
      layer.endPoint = CGPoint(x: 1.2, y: 0.85)
      layer.locations = [0, 0.5, 1]
      layer.colors = [0.42, 0.14, 0].map { Style.accent.withAlphaComponent($0).cgColor }
    case .dusk:
      layer.type = .axial
      layer.startPoint = CGPoint(x: 0.5, y: 0)
      layer.endPoint = CGPoint(x: 0.5, y: 1)
      layer.locations = [0, 0.28, 0.6, 1]
      layer.colors = Backdrop.duskColors.map(\.cgColor)
    }
  }
}

final class BackdropView: ColorView {
  var backdrop: Backdrop { didSet { repaint() } }

  init(_ backdrop: Backdrop) {
    self.backdrop = backdrop
    super.init()
  }
  required init?(coder: NSCoder) { fatalError() }
  override func makeBackingLayer() -> CALayer { CAGradientLayer() }
  override func paint() { if let layer = layer as? CAGradientLayer { backdrop.paint(layer) } }
  override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

// MARK: Settings

final class AccentButton: OptionButton {
  private let accent: Accent

  init(_ accent: Accent) {
    self.accent = accent
    super.init(accent.title, { accent == .chosen }) { Accent.chosen = accent }
    toolTip = accent.title
    layer?.cornerRadius = Style.control / 2
  }
  required init?(coder: NSCoder) { fatalError() }

  override func paint() {
    super.paint()
    layer?.borderWidth = isChosen ? 2 : focused || hovered ? 1 : 0
    layer?.borderColor = (isChosen ? accent.color : Style.edge).cgColor
  }

  override func draw(_ dirtyRect: NSRect) {
    accent.color.setFill()
    NSBezierPath(ovalIn: bounds.insetBy(dx: 5, dy: 5)).fill()
  }
}

final class AccentRow: BarView {
  private let count: Int
  init(_ buttons: [AccentButton]) {
    count = buttons.count
    super.init()
    for (index, button) in buttons.enumerated() {
      button.frame = NSRect(x: CGFloat(index) * (Style.control + Style.tight), y: 0, width: Style.control, height: Style.control)
      addSubview(button)
    }
    setAccessibilityElement(true)
    setAccessibilityRole(.radioGroup)
    setAccessibilityLabel("Accent colour")
  }
  required init?(coder: NSCoder) { fatalError() }
  override var mouseDownCanMoveWindow: Bool { false }
  override var fittingSize: NSSize { NSSize(width: CGFloat(count) * (Style.control + Style.tight) - Style.tight, height: Style.control) }
}

/// A small empty tab with that background.
final class BackdropButton: OptionButton {
  private let back: BackdropView, logo = NSImageView()

  init(_ backdrop: Backdrop) {
    back = BackdropView(backdrop)
    super.init(backdrop.title, { backdrop == .chosen }) { Backdrop.chosen = backdrop }
    back.appearance = backdrop.look
    back.layer?.cornerRadius = 7
    back.layer?.masksToBounds = true
    logo.appearance = backdrop.look
    logo.image = Style.logo
    logo.imageScaling = .scaleProportionallyUpOrDown
    logo.setAccessibilityElement(false)
    layer?.cornerRadius = 10
    [back, logo].forEach(addSubview)
  }
  required init?(coder: NSCoder) { fatalError() }
  override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : self }

  override func layout() {
    super.layout()
    back.frame = bounds.insetBy(dx: 4, dy: 4)
    logo.frame = NSRect(x: bounds.midX - 11, y: bounds.midY - 11, width: 22, height: 22)
  }

  override func paint() {
    layer?.borderWidth = isChosen ? 2 : 1
    layer?.borderColor = (isChosen ? Style.accent : focused || hovered ? Style.edge : Style.border).cgColor
  }
}

/// A small window with its tabs at that side.
final class TabPositionButton: OptionButton {
  private let position: TabPosition

  init(_ position: TabPosition) {
    self.position = position
    super.init(position.title, { position == .chosen }) { TabPosition.chosen = position }
    layer?.cornerRadius = 10
  }
  required init?(coder: NSCoder) { fatalError() }

  override func paint() {
    super.paint()
    layer?.borderWidth = isChosen ? 2 : 1
    layer?.borderColor = (isChosen ? Style.accent : focused || hovered ? Style.edge : Style.border).cgColor
  }

  override func draw(_ dirtyRect: NSRect) {
    func fill(_ color: NSColor, _ place: NSRect, _ round: CGFloat = 0) { color.setFill(); NSBezierPath(roundedRect: place, xRadius: round, yRadius: round).fill() }
    let all = bounds.insetBy(dx: 4, dy: 4)
    NSBezierPath(roundedRect: all, xRadius: 7, yRadius: 7).addClip()
    let side: CGRectEdge = position == .left ? .minXEdge : position == .right ? .maxXEdge : position == .top ? .minYEdge : .maxYEdge // NSButton lays out from the top
    fill(Style.raised, all)
    let (tabs, page) = all.divided(atDistance: position.isSide ? 44 : 16, from: side)
    fill(Style.ground, page)
    fill(Style.strip, tabs)
    for index in 0..<3 {
      let step = CGFloat(index), color = index == 0 ? Style.accent : Style.third
      if position.isSide { fill(color, NSRect(x: tabs.minX + 7, y: tabs.minY + 10 + step * 14, width: 30, height: 7), 3) }
      else { fill(color, NSRect(x: tabs.minX + 8 + step * 36, y: tabs.midY - 3.5, width: 30, height: 7), 3) }
    }
  }
}

/// Pictures to choose from, each with its name below.
final class PictureRow: BarView, TilePart {
  private static let high: CGFloat = 76
  private let buttons: [OptionButton], names: [NSTextField]

  init(_ title: String, _ choices: [(button: OptionButton, name: String)]) {
    buttons = choices.map(\.button)
    names = choices.map { choice in
      let name = label(choice.name, 12, color: choice.button.isChosen ? Style.text : Style.dim, wraps: false)
      name.alignment = .center
      name.setAccessibilityElement(false) // The button says it
      return name
    }
    super.init()
    (buttons + names).forEach(addSubview)
    setAccessibilityElement(true)
    setAccessibilityRole(.radioGroup)
    setAccessibilityLabel(title)
  }
  required init?(coder: NSCoder) { fatalError() }
  override var mouseDownCanMoveWindow: Bool { false }
  func height(_ width: CGFloat) -> CGFloat { PictureRow.high + 6 + 16 }

  override func layout() {
    super.layout()
    let wide = (bounds.width - CGFloat(buttons.count - 1) * 12) / CGFloat(buttons.count)
    for (index, (button, name)) in zip(buttons, names).enumerated() {
      button.frame = NSRect(x: CGFloat(index) * (wide + 12), y: 0, width: wide, height: PictureRow.high)
      name.frame = NSRect(x: button.frame.minX, y: PictureRow.high + 6, width: wide, height: 16)
    }
  }
}

/// What some shortcuts do, with their keys at the right.
final class KeyList: BarView, TilePart {
  private static let row: CGFloat = 32, cap: CGFloat = 24
  private let rows: [(name: NSTextField, caps: [NSTextField])]

  init(_ keys: [(name: String, caps: String, spoken: String)]) {
    rows = keys.map { key in
      let name = label(key.name, 13, wraps: false)
      name.setAccessibilityLabel("\(key.name): \(key.spoken)")
      return (name, key.caps.map { cap in
        let text = label(String(cap), 13, .medium, wraps: false)
        text.alignment = .center
        text.setAccessibilityElement(false)
        return text
      })
    }
    super.init()
    for row in rows {
      addSubview(row.name)
      for cap in row.caps {
        let plate = BarView(Style.buttonHover)
        plate.border = Style.border
        plate.layer?.borderWidth = 1
        plate.layer?.cornerRadius = 6
        plate.addSubview(cap)
        addSubview(plate)
      }
    }
  }
  required init?(coder: NSCoder) { fatalError() }
  override var mouseDownCanMoveWindow: Bool { false }
  func height(_ width: CGFloat) -> CGFloat { CGFloat(rows.count) * KeyList.row }

  override func layout() {
    super.layout()
    for (index, row) in rows.enumerated() {
      let top = CGFloat(index) * KeyList.row, cap = KeyList.cap
      var left = bounds.width
      for text in row.caps.reversed() {
        left -= cap
        text.superview?.frame = NSRect(x: left, y: top + 4, width: cap, height: cap)
        text.frame = NSRect(x: 0, y: 4, width: cap, height: 16)
        left -= 4
      }
      row.name.frame = NSRect(x: -2, y: top + 8, width: max(0, left - Style.gap), height: 16)
    }
  }
}
