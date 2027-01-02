import AppKit

/// What can be set for the whole app, as a board of tiles that show how it is set now. Each change counts at once, and the page follows those made in the menus.
final class SettingsView: BarView, OwnView {
  private static let width: CGFloat = 980, space: CGFloat = 12

  private struct State: Equatable {
    var theme: Theme
    var engine: SearchEngine
    var sites: [String] // Where ads are not blocked
    var downloads: VideoLibrary.Space?
    var pages: Int
    var days: [Int] // Pages by the day they were last visited, today at the end
    var today: Date
    var listAge: String
    var saved: Int // In the collections
    var folders: Int
    var missing: [String] // Programs that downloads need
    var update: String?
    var hasToWait: Bool
  }

  private weak var browser: Browser?
  private let scroll = NSScrollView()
  private let all = BarView()
  private var tiles: [SettingsTile] = []
  private let theme = ThemeControl()
  private let engines = SearchEngine.allCases.map(EngineButton.init)
  private var controls: [NSControl] = []
  private var state: State?
  private var downloads: VideoLibrary.Space? // None until it is measured
  private var isMeasuring = false
  private var clock: Timer?

  init(_ browser: Browser) {
    self.browser = browser
    super.init(Style.page)
    scroll.documentView = all
    scroll.drawsBackground = false
    scroll.hasVerticalScroller = true
    scroll.scrollerStyle = .overlay
    scroll.automaticallyAdjustsContentInsets = false
    addSubview(scroll)
    let center = NotificationCenter.default
    for name in [Theme.changed, SearchEngine.changed, AdBlocker.changed, History.changed, VideoLibrary.changed, Collections.changed, NSApplication.didBecomeActiveNotification] {
      center.addObserver(self, selector: #selector(refresh), name: name, object: nil)
    }
    refresh()
  }
  required init?(coder: NSCoder) { fatalError() }

  override var mouseDownCanMoveWindow: Bool { false }
  override func mouseDown(with event: NSEvent) {} // Nothing gets through to the page below
  override func viewDidUnhide() { super.viewDidUnhide(); refresh() }
  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    clock?.invalidate()
    guard window != nil else { return }
    clock = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.refresh() } } // Nothing tells when a new version is there
  }

  func focus() { window?.makeFirstResponder(theme) }
  func stop() { clock?.invalidate() }

  @objc func refresh() {
    if isHidden { return } // In a tab at the back. It catches up when it is shown
    measure()
    theme.show()
    engines.forEach { $0.show() }
    let days = History.shared.lastVisits(days: 7)
    let new = State(theme: .chosen, engine: .chosen, sites: AdBlocker.sitesWithAds, downloads: downloads, pages: History.shared.count, days: days.map(\.pages), today: days.last?.day ?? Date(),
                    listAge: SettingsView.age(of: AdBlocker.listDate), saved: Collections.shared.items.filter { $0.link != nil }.count, folders: Collections.shared.folders.count,
                    missing: VideoDownload.programs.filter { VideoDownload.find($0) == nil }, update: Update.waiting?.name, hasToWait: Update.hasToWait)
    guard new != state else { return }
    state = new
    let place = controls.firstIndex { $0 === window?.firstResponder }
    tiles.forEach { $0.removeFromSuperview() }
    tiles = makeTiles(new)
    tiles.forEach(all.addSubview)
    for (control, next) in zip(controls, controls.dropFirst() + controls.prefix(1)) { control.nextKeyView = next }
    if let place { window?.makeFirstResponder(controls[min(place, controls.count - 1)]) } // The one that took its place
    needsLayout = true
  }

  /// Away from the screen's thread, as there can be many files.
  private func measure() {
    guard !isMeasuring else { return }
    isMeasuring = true
    let folder = VideoLibrary.folder
    Task { [weak self] in
      let found = await Task.detached { VideoLibrary.space(in: folder) }.value
      guard let self else { return }
      isMeasuring = false
      if downloads != found { downloads = found; refresh() }
    }
  }

  static func age(of list: Date?, now: Date = Date()) -> String {
    guard let list else { return "The ad list has not been downloaded yet, so most ads still show." }
    let calendar = Calendar.current
    let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: list), to: calendar.startOfDay(for: now)).day ?? 0
    return "Ad list from \(days < 1 ? "today" : days == 1 ? "yesterday" : "\(days) days ago"), renewed every 3 days."
  }

  private func makeTiles(_ state: State) -> [SettingsTile] {
    let blocks = state.sites.map { site in TextButton("Block Ads", "Block ads on \(site)") { AdBlocker.block(site) } }
    let finder = TextButton("Show in Finder", "Show downloads in Finder") { VideoLibrary.open() }
    finder.toolTip = (VideoLibrary.folder.path as NSString).abbreviatingWithTildeInPath
    let clear = TextButton("Clear History…") { NSApp.sendAction(#selector(AppDelegate.clearHistory(_:)), to: nil, from: nil) }
    let update = state.update.map { new in
      let button = TextButton("Update to \(new)" + (state.hasToWait ? " After the Download" : "")) { NSApp.sendAction(#selector(AppDelegate.updateApp(_:)), to: nil, from: nil) }
      button.isEnabled = !state.hasToWait
      return button
    }
    let collections = TextButton("Open Collections") { [weak self] in self?.browser?.openCollections(nil) }
    let command = "brew install " + state.missing.joined(separator: " ")
    let copy = state.missing.isEmpty ? nil : TextButton("Copy Command", "Copy \(command)") { [weak self] in
      self?.browser?.clipboard.clearContents()
      self?.browser?.clipboard.setString(command, forType: .string)
      self?.browser?.showNote("Copied. Paste it in Terminal.")
    }
    controls = [theme] + engines + blocks + [collections] + [copy].compactMap { $0 } + [finder, clear] + [update].compactMap { $0 }

    let count = state.sites.count
    let ads = count == 0 ? "Ads are blocked on every site" : "Ads are blocked everywhere except on \(count) site\(count == 1 ? "" : "s")"
    let size = (state.downloads.map { fileSize($0.bytes) } ?? " ").split(whereSeparator: \.isWhitespace).map(String.init)
    let files = state.downloads.map { "\($0.files.formatted()) file\($0.files == 1 ? "" : "s") in Movies" } ?? " "
    let saved = "saved page\(state.saved == 1 ? "" : "s")" + (state.folders == 0 ? "" : ", \(state.folders) folder\(state.folders == 1 ? "" : "s")")
    return [
      SettingsTile("Theme", "circle.lefthalf.filled", 2, [ThemePicture(state.theme)], end: theme),
      SettingsTile("Search engine", "magnifyingglass", 2, [EngineName(state.engine), label("Words you type in the address bar go here when you press Return.", 12, color: Style.dim)], end: EngineRow(engines)),
      SettingsTile("Ads", "checkmark.shield", 2, [label(ads, 17, .semibold)] + (count == 0 ? [] : [SiteList(Array(zip(state.sites, blocks)))]) + [label(state.listAge, 12, color: Style.dim)],
                   end: label("To show ads on a site, open it and turn off Block Ads on This Site in the menu." + (count == 0 ? "" : " Pages that are open change when you reload them."), 12, color: Style.dim)),
      SettingsTile("Collections", "rectangle.stack", 1, [bigNumber(state.saved.formatted()), label(saved, 12, color: Style.dim)], end: collections),
      SettingsTile("Video tools", "wrench.and.screwdriver", 1, [ToolList(missing: state.missing)] + (copy == nil ? [] : [label(command.replacingOccurrences(of: "-", with: "\u{2011}"), 12, color: Style.dim)]),
                   end: copy ?? label("Downloads of videos use these.", 12, color: Style.dim)),
      SettingsTile("Downloads", "arrow.down.circle", 2, [bigNumber(size.first ?? " ", size.dropFirst().joined(separator: " ")), label(files, 12, color: Style.dim), SpaceBar(state.downloads)], end: finder),
      SettingsTile("History", "clock", 2, [HistoryFacts(state.pages, state.days, until: state.today)], end: clear),
      SettingsTile("", "", 4, [AboutRow(update)]),
    ]
  }

  override func layout() {
    super.layout()
    scroll.frame = bounds
    let isNarrow = bounds.width < 700, margin = (isNarrow ? 2 : 3) * Style.gap, space = SettingsView.space, columns = isNarrow ? 2 : 4
    let width = min(SettingsView.width, max(0, bounds.width - 2 * margin)), left = ((bounds.width - width) / 2).rounded()
    let column = (width - space * CGFloat(columns - 1)) / CGFloat(columns)
    var y = margin, rest = tiles[...]
    while !rest.isEmpty {
      var row: [(tile: SettingsTile, x: CGFloat, width: CGFloat)] = [], used = 0
      while let tile = rest.first, used + min(tile.span, columns) <= columns {
        let span = min(tile.span, columns)
        row.append((tile, left + CGFloat(used) * (column + space), column * CGFloat(span) + space * CGFloat(span - 1)))
        used += span
        rest.removeFirst()
      }
      let height = row.map { $0.tile.height($0.width) }.max() ?? 0
      for (tile, x, width) in row { tile.frame = NSRect(x: x, y: y, width: width, height: height) }
      y += height + space
    }
    all.frame = NSRect(x: 0, y: 0, width: bounds.width, height: max(y - space + margin, bounds.height))
  }
}

// MARK: Tiles

/// A part of a tile whose height depends on its width.
protocol TilePart: NSView { func height(_ width: CGFloat) -> CGFloat }

/// A rounded box with a small title, its parts below each other, and maybe one more at the bottom.
private final class SettingsTile: BarView {
  let span: Int // In columns
  private static let inset = 2 * Style.gap, space: CGFloat = 12
  private let icon = NSImageView(), name: NSTextField
  private let parts: [NSView], end: NSView?

  init(_ title: String, _ symbol: String, _ span: Int, _ parts: [NSView], end: NSView? = nil) {
    self.span = span
    self.parts = parts
    self.end = end
    name = label(title, 13, .semibold, color: Style.dim, wraps: false)
    super.init(Style.front)
    border = Style.divider
    layer?.borderWidth = 1
    layer?.cornerRadius = 14
    icon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?.withSymbolConfiguration(.init(pointSize: 13, weight: .medium))
    icon.contentTintColor = Style.dim
    icon.setAccessibilityElement(false)
    ((title.isEmpty ? [] : [icon, name]) + parts + [end].compactMap { $0 }).forEach(addSubview)
    setAccessibilityElement(true)
    setAccessibilityRole(.group)
    setAccessibilityLabel(title.isEmpty ? "About" : title)
  }
  required init?(coder: NSCoder) { fatalError() }
  override var mouseDownCanMoveWindow: Bool { false }

  private var top: CGFloat { SettingsTile.inset + (name.superview == nil ? 0 : 16 + SettingsTile.space) }

  private func size(_ part: NSView, _ width: CGFloat) -> NSSize {
    if let part = part as? TilePart { return NSSize(width: width, height: part.height(width)) }
    if let text = part as? NSTextField { return NSSize(width: width, height: textHeight(text, width)) }
    return NSSize(width: min(width, part.fittingSize.width), height: part.fittingSize.height)
  }

  func height(_ width: CGFloat) -> CGFloat {
    let room = width - 2 * SettingsTile.inset
    return top + (parts + [end].compactMap { $0 }).map { size($0, room).height }.reduce(-SettingsTile.space) { $0 + $1 + SettingsTile.space } + SettingsTile.inset
  }

  override func layout() {
    super.layout()
    let inset = SettingsTile.inset, room = bounds.width - 2 * inset
    icon.frame = NSRect(x: inset, y: inset, width: 16, height: 16)
    name.frame = NSRect(x: inset + 16 + Style.gap - 2, y: inset, width: room - 16 - Style.gap, height: 16)
    var y = top
    for part in parts {
      // A text field starts 2 points in
      part.frame = NSRect(origin: NSPoint(x: part is NSTextField ? inset - 2 : inset, y: y), size: size(part, room))
      y = part.frame.maxY + SettingsTile.space
    }
    guard let end else { return }
    let last = size(end, room)
    end.frame = NSRect(origin: NSPoint(x: end is NSTextField ? inset - 2 : inset, y: bounds.height - inset - last.height), size: last)
  }
}

@MainActor func label(_ text: String, _ size: CGFloat, _ weight: NSFont.Weight = .regular, color: NSColor = Style.text, wraps: Bool = true) -> NSTextField {
  let label = wraps ? NSTextField(wrappingLabelWithString: text) : NSTextField(labelWithString: text)
  label.font = .systemFont(ofSize: size, weight: weight)
  label.textColor = color
  label.isSelectable = false
  return label
}

@MainActor private func textHeight(_ text: NSTextField, _ width: CGFloat) -> CGFloat {
  ceil(text.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: width, height: .greatestFiniteMagnitude)).height ?? 16)
}

@MainActor func bigNumber(_ number: String, _ unit: String = "") -> NSTextField {
  let text = NSMutableAttributedString(string: number, attributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: 30, weight: .bold), .foregroundColor: Style.text, .kern: -0.6])
  if !unit.isEmpty { text.append(NSAttributedString(string: " " + unit, attributes: [.font: NSFont.systemFont(ofSize: 15, weight: .semibold), .foregroundColor: Style.text])) }
  return NSTextField(labelWithAttributedString: text)
}

/// A small window in the colours of a theme. For Same as Mac, it is half light and half dark.
private final class ThemePicture: BarView, TilePart {
  private let theme: Theme

  init(_ theme: Theme) {
    self.theme = theme
    super.init()
    border = Style.border
    layer?.borderWidth = 1
    layer?.cornerRadius = 10
    layer?.masksToBounds = true
    setAccessibilityElement(false)
  }
  required init?(coder: NSCoder) { fatalError() }
  override var mouseDownCanMoveWindow: Bool { false }
  func height(_ width: CGFloat) -> CGFloat { 112 }

  override func draw(_ dirtyRect: NSRect) {
    if theme != .dark { draw(.aqua, in: bounds) }
    if theme != .light { draw(.darkAqua, in: theme == .dark ? bounds : NSRect(x: bounds.midX, y: 0, width: bounds.width / 2, height: bounds.height)) }
  }

  private func draw(_ look: NSAppearance.Name, in part: NSRect) {
    NSGraphicsContext.saveGraphicsState()
    part.clip()
    NSAppearance(named: look)?.performAsCurrentDrawingAppearance {
      let all = bounds, middle = all.midX
      func fill(_ color: NSColor, _ rect: NSRect, _ radius: CGFloat = 0) {
        color.setFill()
        NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
      }
      fill(Style.ground, all)
      fill(Style.strip, NSRect(x: 0, y: 0, width: all.width, height: 16))
      for (index, color) in [NSColor.systemRed, .systemYellow, .systemGreen].enumerated() { fill(color, NSRect(x: 10 + 9 * CGFloat(index), y: 5.5, width: 5, height: 5), 2.5) }
      fill(Style.front, NSRect(x: 0, y: 16, width: all.width, height: 18))
      fill(Style.field, NSRect(x: all.width * 0.14, y: 20, width: all.width * 0.72, height: 10), 4)
      Style.logo.draw(in: NSRect(x: middle - 13, y: 48, width: 26, height: 26), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
      fill(Style.chosen, NSRect(x: all.width * 0.27, y: 86, width: all.width * 0.46, height: 6), 3)
    }
    NSGraphicsContext.restoreGraphicsState()
  }
}

/// The logo and name of the search engine in use.
private final class EngineName: BarView, TilePart {
  private let logo = NSImageView(), name: NSTextField

  init(_ engine: SearchEngine) {
    name = label(engine.title, 20, .semibold, wraps: false)
    super.init()
    logo.image = engine.logo
    logo.imageScaling = .scaleProportionallyUpOrDown
    logo.setAccessibilityElement(false)
    [logo, name].forEach(addSubview)
  }
  required init?(coder: NSCoder) { fatalError() }
  override var mouseDownCanMoveWindow: Bool { false }
  func height(_ width: CGFloat) -> CGFloat { 44 }

  override func layout() {
    super.layout()
    let high = name.intrinsicContentSize.height
    logo.frame = NSRect(x: 0, y: 0, width: 44, height: 44)
    name.frame = NSRect(x: 56, y: ((44 - high) / 2).rounded(), width: max(0, bounds.width - 56), height: high)
  }
}

private final class EngineRow: BarView, TilePart {
  init(_ buttons: [EngineButton]) {
    super.init()
    for (index, button) in buttons.enumerated() {
      button.frame = NSRect(x: CGFloat(index) * (44 + Style.gap), y: 0, width: 44, height: 44)
      addSubview(button)
    }
    setAccessibilityElement(true)
    setAccessibilityRole(.radioGroup)
    setAccessibilityLabel("Search engine")
  }
  required init?(coder: NSCoder) { fatalError() }
  override var mouseDownCanMoveWindow: Bool { false }
  func height(_ width: CGFloat) -> CGFloat { 44 }
}

/// The sites where ads are shown, each with a button to block them again.
private final class SiteList: BarView, TilePart {
  private static let row: CGFloat = 38
  private let rows: [(icon: NSImageView, name: NSTextField, button: TextButton)]

  init(_ sites: [(String, TextButton)]) {
    rows = sites.map { site, button in
      let icon = NSImageView(), name = NSTextField(labelWithString: site)
      icon.image = SiteIcon.known(for: URL(string: "https://\(site)"))
      icon.contentTintColor = Style.dim
      icon.setAccessibilityElement(false)
      name.font = .systemFont(ofSize: 13)
      name.textColor = Style.text
      name.lineBreakMode = .byTruncatingMiddle
      name.toolTip = site
      return (icon, name, button)
    }
    super.init()
    for row in rows { [row.icon, row.name, row.button].forEach(addSubview) }
  }
  required init?(coder: NSCoder) { fatalError() }
  override var mouseDownCanMoveWindow: Bool { false }
  func height(_ width: CGFloat) -> CGFloat { CGFloat(rows.count) * SiteList.row }

  override func layout() {
    super.layout()
    for (index, row) in rows.enumerated() {
      let middle = (CGFloat(index) + 0.5) * SiteList.row, size = row.button.fittingSize, high = row.name.intrinsicContentSize.height
      row.icon.frame = NSRect(x: 0, y: middle - 8, width: 16, height: 16)
      row.button.frame = NSRect(x: bounds.width - size.width, y: middle - size.height / 2, width: size.width, height: size.height)
      row.name.frame = NSRect(x: 22, y: (middle - high / 2).rounded(), width: max(0, row.button.frame.minX - 22 - Style.gap), height: high)
    }
  }
}

/// The logo, name and version, and at the right the update if there is one. That goes below when there is no room beside it.
private final class AboutRow: BarView, TilePart {
  private let logo = NSImageView(), name = label("Simple Browser", 13, .semibold, wraps: false), version = label("Version \(Update.running?.name ?? "")", 12, color: Style.dim, wraps: false)
  private let tick = NSImageView(), fine = label("Up to Date", 13, wraps: false), update: TextButton?

  init(_ update: TextButton?) {
    self.update = update
    super.init()
    logo.image = Style.logo
    logo.imageScaling = .scaleProportionallyUpOrDown
    logo.setAccessibilityElement(false)
    tick.image = NSImage(systemSymbolName: "checkmark.circle.fill", accessibilityDescription: nil)
    tick.contentTintColor = .systemGreen
    tick.setAccessibilityElement(false)
    ([logo, name, version] + (update.map { [$0] } ?? [tick, fine])).forEach(addSubview)
  }
  required init?(coder: NSCoder) { fatalError() }
  override var mouseDownCanMoveWindow: Bool { false }

  private func isBelow(_ width: CGFloat) -> Bool { 44 + name.intrinsicContentSize.width + 2 * Style.gap + (update?.fittingSize.width ?? 0) > width }
  func height(_ width: CGFloat) -> CGFloat { isBelow(width) ? 36 + 12 + Style.control : 36 }

  override func layout() {
    super.layout()
    logo.frame = NSRect(x: 0, y: 2, width: 32, height: 32)
    name.frame = NSRect(x: 42, y: 1, width: name.intrinsicContentSize.width + 4, height: 17) // With some room, or the last letter is cut
    version.frame = NSRect(x: 42, y: 19, width: version.intrinsicContentSize.width + 4, height: 16)
    if let update {
      let size = update.fittingSize
      update.frame = NSRect(x: isBelow(bounds.width) ? 0 : bounds.width - size.width, y: isBelow(bounds.width) ? 48 : 4, width: min(size.width, bounds.width), height: size.height)
    } else {
      let size = fine.intrinsicContentSize
      fine.frame = NSRect(x: bounds.width - size.width - 2, y: 10, width: size.width + 4, height: size.height)
      tick.frame = NSRect(x: fine.frame.minX - 18, y: 10, width: 16, height: 16)
    }
  }
}

// MARK: Controls

/// Same as Mac, light or dark. It changes the same setting as the Theme menu.
private final class ThemeControl: NSSegmentedControl {
  init() {
    super.init(frame: .zero)
    let themes = Theme.allCases
    segmentCount = themes.count
    for (index, theme) in themes.enumerated() { setLabel(theme.title, forSegment: index) }
    trackingMode = .selectOne
    segmentDistribution = .fit
    target = self
    action = #selector(picked)
    setAccessibilityLabel("Theme")
    show()
  }
  required init?(coder: NSCoder) { fatalError() }

  func show() { selectedSegment = Theme.allCases.firstIndex(of: .chosen) ?? 0 }
  @objc private func picked() { Theme.chosen = Theme.allCases[selectedSegment] }

  override var acceptsFirstResponder: Bool { true }
  override var canBecomeKeyView: Bool { true }
  override func becomeFirstResponder() -> Bool { scrollToVisible(bounds.insetBy(dx: 0, dy: -60)); return super.becomeFirstResponder() }
  override func keyDown(with event: NSEvent) {
    guard event.keyCode == 123 || event.keyCode == 124 else { return super.keyDown(with: event) }
    selectedSegment = min(segmentCount - 1, max(0, selectedSegment + (event.keyCode == 123 ? -1 : 1)))
    picked()
  }
}

/// One of the search engines, as its logo. The one in use has a blue ring.
private final class EngineButton: NSButton, Painted {
  private let engine: SearchEngine
  private var hovered = false { didSet { repaint() } }
  private var focused = false { didSet { repaint() } }

  init(_ engine: SearchEngine) {
    self.engine = engine
    super.init(frame: .zero)
    title = ""
    image = engine.logo?.copy() as? NSImage
    image?.size = NSSize(width: 22, height: 22)
    imagePosition = .imageOnly
    isBordered = false
    focusRingType = .none
    wantsLayer = true
    layer?.cornerRadius = 10
    toolTip = engine.title
    target = self
    action = #selector(picked)
    setAccessibilityRole(.radioButton)
    setAccessibilityLabel(engine.title)
    addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self))
    show()
  }
  required init?(coder: NSCoder) { fatalError() }

  func show() {
    setAccessibilityValue(engine == .chosen ? 1 : 0)
    repaint()
  }
  @objc private func picked() { SearchEngine.chosen = engine }

  func paint() {
    let isChosen = engine == .chosen
    layer?.backgroundColor = (hovered || focused ? Style.buttonPressed : Style.buttonHover).cgColor
    layer?.borderWidth = isChosen ? 2 : focused ? 1 : 0
    layer?.borderColor = (isChosen ? Style.blue : Style.edge).cgColor
  }
  override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); repaint() }
  override var mouseDownCanMoveWindow: Bool { false }
  override func mouseEntered(with event: NSEvent) { hovered = true }
  override func mouseExited(with event: NSEvent) { hovered = false }
  override var acceptsFirstResponder: Bool { true }
  override var canBecomeKeyView: Bool { true }
  override func becomeFirstResponder() -> Bool { focused = true; scrollToVisible(bounds.insetBy(dx: 0, dy: -40)); return true }
  override func resignFirstResponder() -> Bool { focused = false; return true }
  override func keyDown(with event: NSEvent) { if [36, 49, 76].contains(event.keyCode) { performClick(nil) } else { super.keyDown(with: event) } }
}

/// A button with text, for the app's own pages.
final class TextButton: NSButton, Painted {
  private let run: () -> Void
  private var hovered = false { didSet { repaint() } }
  private var pressed = false { didSet { repaint() } }
  private var focused = false { didSet { repaint() } }
  override var isEnabled: Bool { didSet { showText(); repaint() } }

  init(_ text: String, _ label: String? = nil, _ run: @escaping () -> Void) {
    self.run = run
    super.init(frame: .zero)
    title = text
    isBordered = false
    focusRingType = .none
    wantsLayer = true
    layer?.cornerRadius = Style.radius
    target = self
    action = #selector(clicked)
    setAccessibilityLabel(label ?? text)
    addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self))
    showText()
    repaint()
  }
  required init?(coder: NSCoder) { fatalError() }

  private func showText() { attributedTitle = NSAttributedString(string: title, attributes: [.font: NSFont.systemFont(ofSize: 13), .foregroundColor: isEnabled ? Style.text : Style.dim]) }
  override var fittingSize: NSSize { NSSize(width: ceil(attributedTitle.size().width) + 3 * Style.gap, height: Style.control) }
  @objc private func clicked() { run() }

  func paint() {
    layer?.backgroundColor = (isEnabled && (hovered || pressed) ? Style.buttonPressed : Style.buttonHover).cgColor
    layer?.borderWidth = focused ? 1 : 0
    layer?.borderColor = Style.edge.cgColor
  }
  override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); repaint() }
  override var mouseDownCanMoveWindow: Bool { false }
  override func mouseEntered(with event: NSEvent) { hovered = true }
  override func mouseExited(with event: NSEvent) { hovered = false }
  override func mouseDown(with event: NSEvent) { pressed = true; super.mouseDown(with: event); pressed = false }
  override var acceptsFirstResponder: Bool { isEnabled }
  override var canBecomeKeyView: Bool { isEnabled }
  override func becomeFirstResponder() -> Bool { focused = true; scrollToVisible(bounds.insetBy(dx: 0, dy: -40)); return true }
  override func resignFirstResponder() -> Bool { focused = false; return true }
  override func keyDown(with event: NSEvent) { if [36, 49, 76].contains(event.keyCode) { performClick(nil) } else { super.keyDown(with: event) } }
}
