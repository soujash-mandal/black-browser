import AppKit

/// What can be set for the whole app. Each change counts at once, and the page follows those made in the menus.
final class SettingsView: BarView, OwnView {
  private static let width: CGFloat = 640

  private struct State: Equatable {
    var sites: [String] = [] // Where ads are not blocked
    var update: String?
    var hasToWait = false
  }

  private let scroll = NSScrollView()
  private let all = BarView()
  private var groups: [SettingsGroup] = []
  private let theme = ThemeControl()
  private let engine = EngineControl()
  private var state: State?
  private var clock: Timer?

  init() {
    super.init(Style.page)
    scroll.documentView = all
    scroll.drawsBackground = false
    scroll.hasVerticalScroller = true
    scroll.scrollerStyle = .overlay
    scroll.automaticallyAdjustsContentInsets = false
    addSubview(scroll)
    let center = NotificationCenter.default
    for name in [Theme.changed, SearchEngine.changed, AdBlocker.changed, NSApplication.didBecomeActiveNotification] { center.addObserver(self, selector: #selector(refresh), name: name, object: nil) }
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

  private var controls: [NSControl] { groups.flatMap(\.rows).compactMap(\.control) }

  @objc func refresh() {
    if isHidden { return } // In a tab at the back. It catches up when it is shown
    theme.show()
    engine.show()
    let new = State(sites: AdBlocker.sitesWithAds, update: Update.waiting?.name, hasToWait: Update.hasToWait)
    guard new != state else { return }
    state = new
    let place = controls.firstIndex { $0 === window?.firstResponder }
    groups.forEach { $0.removeFromSuperview() }
    groups = makeGroups(new)
    groups.forEach(all.addSubview)
    for (control, next) in zip(controls, controls.dropFirst() + controls.prefix(1)) { control.nextKeyView = next }
    if let place { window?.makeFirstResponder(controls[min(place, controls.count - 1)]) } // The one that took its place
    needsLayout = true
  }

  private func makeGroups(_ state: State) -> [SettingsGroup] {
    let sites = state.sites.map { site in
      SettingsRow(site, "Ads are shown here", TextButton("Block Ads", "Block ads on \(site)") { AdBlocker.block(site) })
    }
    let about: NSControl? = state.update.map { new in
      let button = TextButton("Update to \(new)" + (state.hasToWait ? " After the Download" : "")) { NSApp.sendAction(#selector(AppDelegate.updateApp(_:)), to: nil, from: nil) }
      button.isEnabled = !state.hasToWait
      return button
    }
    return [
      SettingsGroup("Appearance", [SettingsRow("Theme", "", theme)]),
      SettingsGroup("Search", [SettingsRow("Search engine", "Words you type in the address bar go to it when you press Return.", engine)]),
      SettingsGroup("Ads", sites.isEmpty ? [SettingsRow("Ads are blocked on every site.")] : sites,
                    note: "To show ads on a site, open it and turn off Block Ads on This Site in the menu." + (sites.isEmpty ? "" : " Pages that are open change when you reload them.")),
      SettingsGroup("Downloads", [
        SettingsRow("Downloads folder", (VideoLibrary.folder.path as NSString).abbreviatingWithTildeInPath + ", in a folder for each site",
                    TextButton("Show in Finder", "Show downloads in Finder") { VideoLibrary.open() }),
      ]),
      SettingsGroup("Privacy", [
        SettingsRow("History", "Clearing it also forgets where you stopped each video. Your collections and videos stay, and so do cookies, so you stay signed in.",
                    TextButton("Clear History…") { NSApp.sendAction(#selector(AppDelegate.clearHistory(_:)), to: nil, from: nil) }),
      ]),
      SettingsGroup("About", [SettingsRow("Simple Browser", "Version \(Update.running?.name ?? "")" + (state.update == nil ? " (Up to Date)" : ""), about)]),
    ]
  }

  override func layout() {
    super.layout()
    scroll.frame = bounds
    let width = min(SettingsView.width, max(0, bounds.width - 4 * Style.gap)), x = ((bounds.width - width) / 2).rounded()
    var y = 3 * Style.gap
    for group in groups {
      let height = group.fit(width)
      group.frame = NSRect(x: x, y: y, width: width, height: height)
      y += height + 3 * Style.gap
    }
    all.frame = NSRect(x: 0, y: 0, width: bounds.width, height: max(y, bounds.height))
  }
}

/// A name, and below it a rounded box of rows.
private final class SettingsGroup: BarView {
  let rows: [SettingsRow]
  private let name: NSTextField, note: NSTextField
  private let box = BarView(Style.front)
  private let lines: [BarView]

  init(_ title: String, _ rows: [SettingsRow], note text: String = "") {
    self.rows = rows
    name = NSTextField(labelWithString: title)
    note = NSTextField(wrappingLabelWithString: text)
    lines = rows.dropFirst().map { _ in BarView(Style.border) }
    super.init()
    name.font = .systemFont(ofSize: 13, weight: .semibold)
    name.textColor = Style.dim
    note.font = .systemFont(ofSize: 12)
    note.textColor = Style.dim
    note.isSelectable = false
    note.isHidden = text.isEmpty
    box.border = Style.divider
    box.layer?.borderWidth = 1
    box.layer?.cornerRadius = 10
    (rows + lines).forEach(box.addSubview)
    [name, box, note].forEach(addSubview)
    setAccessibilityElement(true)
    setAccessibilityRole(.group)
    setAccessibilityLabel(title)
  }
  required init?(coder: NSCoder) { fatalError() }
  override var mouseDownCanMoveWindow: Bool { false }

  /// Lays it out in this width, and returns its height.
  func fit(_ width: CGFloat) -> CGFloat {
    let inset = 2 * Style.gap
    name.frame = NSRect(x: inset - 2, y: 0, width: width - 2 * inset, height: name.intrinsicContentSize.height)
    var y: CGFloat = 0
    for (index, row) in rows.enumerated() {
      let height = row.fit(width)
      row.frame = NSRect(x: 0, y: y, width: width, height: height)
      if index > 0 { lines[index - 1].frame = NSRect(x: inset, y: y, width: width - inset, height: 1) }
      y += height
    }
    box.frame = NSRect(x: 0, y: name.frame.maxY + Style.gap, width: width, height: y)
    guard !note.isHidden else { return box.frame.maxY }
    let room = NSRect(x: inset - 2, y: box.frame.maxY + Style.gap, width: width - 2 * inset, height: .greatestFiniteMagnitude)
    note.frame = NSRect(origin: room.origin, size: NSSize(width: room.width, height: ceil(note.cell?.cellSize(forBounds: room).height ?? 16)))
    return note.frame.maxY
  }
}

/// A name at the left, maybe with a line about it, and its control at the right.
private final class SettingsRow: BarView {
  let control: NSControl?
  private let name: NSTextField, about: NSTextField

  init(_ title: String, _ text: String = "", _ control: NSControl? = nil) {
    self.control = control
    name = NSTextField(labelWithString: title)
    about = NSTextField(wrappingLabelWithString: text)
    super.init()
    name.font = .systemFont(ofSize: 13)
    name.textColor = Style.text
    name.lineBreakMode = .byTruncatingMiddle
    name.toolTip = title
    about.font = .systemFont(ofSize: 12)
    about.textColor = Style.dim
    about.isSelectable = false
    about.isHidden = text.isEmpty
    ([name, about] + [control].compactMap { $0 }).forEach(addSubview)
  }
  required init?(coder: NSCoder) { fatalError() }
  override var mouseDownCanMoveWindow: Bool { false }

  func fit(_ width: CGFloat) -> CGFloat {
    let inset = 2 * Style.gap, size = control?.fittingSize ?? .zero
    let room = max(0, width - 2 * inset - (control == nil ? 0 : size.width + inset)), high = name.intrinsicContentSize.height
    let more = about.isHidden ? 0 : ceil(about.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: room, height: .greatestFiniteMagnitude)).height ?? 16)
    let text = high + (more > 0 ? more + 2 : 0), height = max(48, text + 20)
    name.frame = NSRect(x: inset - 2, y: ((height - text) / 2).rounded(), width: room, height: high)
    about.frame = NSRect(x: inset - 2, y: name.frame.maxY + 2, width: room, height: more)
    control?.frame = NSRect(x: width - inset - size.width, y: ((height - size.height) / 2).rounded(), width: size.width, height: size.height)
    return height
  }
}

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

/// The search engines, each with its logo.
private final class EngineControl: NSPopUpButton {
  init() {
    super.init(frame: .zero, pullsDown: false)
    for engine in SearchEngine.allCases {
      addItem(withTitle: engine.title)
      lastItem?.image = engine.logo
    }
    target = self
    action = #selector(picked)
    cell?.setAccessibilityLabel("Search engine") // VoiceOver reads the cell, not the button
    show()
  }
  required init?(coder: NSCoder) { fatalError() }

  func show() { selectItem(at: SearchEngine.allCases.firstIndex(of: .chosen) ?? 0) }
  @objc private func picked() { SearchEngine.chosen = SearchEngine.allCases[indexOfSelectedItem] }

  override var acceptsFirstResponder: Bool { true }
  override var canBecomeKeyView: Bool { true }
  override func becomeFirstResponder() -> Bool { scrollToVisible(bounds.insetBy(dx: 0, dy: -60)); return super.becomeFirstResponder() }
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
