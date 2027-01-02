import AppKit

/// The video tools, or a download with its qualities, under the button for it. A download goes on when this is closed.
final class VideoPanel: NSPanel, NSWindowDelegate {
  static let width: CGFloat = 300
  private unowned let browser: Browser
  private(set) weak var shownTab: Tab? // While it has the tools
  private(set) var shownDownload: VideoDownload? // While it has a download
  var item: CollectionItem? // What that is for, if it is saved
  private(set) weak var button: NSView? // The one it is under
  private(set) var closedAt = 0.0 // When a click outside closed it
  private var top: CGFloat = 0
  private let back = BarView() // Clear, over the glass
  private let name = NSTextField(labelWithString: "")
  private let speed: SpeedRow
  private var float: PanelRow!
  private var parts: [NSView] = [] // The rows about the download
  private var shown = "" // What they stand for, so they are made again only when that changes
  private var bar: ProgressLine?
  private var progressLine: PanelLine?
  private var usesKeys = false

  init(_ browser: Browser) {
    self.browser = browser
    speed = SpeedRow(browser)
    super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
    isReleasedWhenClosed = false
    isOpaque = false
    backgroundColor = .clear
    hasShadow = true
    animationBehavior = .none
    collectionBehavior = [.fullScreenAuxiliary, .transient]
    delegate = self
    setAccessibilityLabel("Video Tools")
    contentView = glass(around: back)
    name.font = .systemFont(ofSize: 13, weight: .semibold)
    name.textColor = .labelColor
    name.lineBreakMode = .byTruncatingTail
    float = PanelRow("Float on Top", symbol: "pip.enter", keys: "⌥P") { [weak browser] in browser?.floatVideo(nil) }
    [name, speed, float].forEach(back.addSubview)
  }

  override var canBecomeKey: Bool { true }

  // MARK: Opening

  var isOpen: Bool { shownTab != nil || shownDownload != nil }

  func open(for tab: Tab, under button: NSView) {
    shownTab = tab
    setAccessibilityLabel("Video Tools")
    open(under: button)
  }

  func open(_ download: VideoDownload, for item: CollectionItem?, under button: NSView, withKeys: Bool) {
    shownDownload = download
    self.item = item
    usesKeys = withKeys
    setAccessibilityLabel("Download")
    open(under: button)
    if withKeys { focusDownload() }
  }

  private func open(under button: NSView) {
    guard let window = button.window else { return hide() }
    self.button = button
    shown = ""
    let place = window.convertToScreen(button.convert(button.bounds, to: nil))
    let screen = window.screen?.visibleFrame ?? place
    let x = max(screen.minX + Style.gap, min(place.maxX, screen.maxX - Style.gap) - VideoPanel.width)
    top = place.minY - Style.gap
    setFrame(NSRect(x: x, y: top, width: VideoPanel.width, height: 0), display: false)
    refresh()
    if parent !== window { parent?.removeChildWindow(self); window.addChildWindow(self, ordered: .above) }
    makeFirstResponder(nil)
    makeKeyAndOrderFront(nil)
  }

  func hide() {
    guard isOpen else { return }
    let download = shownDownload
    (shownTab, shownDownload, item) = (nil, nil, nil)
    parts.forEach { $0.removeFromSuperview() }
    parts = []
    let window = parent, hadKeys = isKeyWindow
    parent?.removeChildWindow(self)
    orderOut(nil)
    if hadKeys { window?.makeKey() }
    if let download, let tab = download.tab { download.follow(tab) }
  }

  func windowDidResignKey(_ notification: Notification) {
    guard isOpen else { return }
    closedAt = ProcessInfo.processInfo.systemUptime
    hide()
  }

  // MARK: Rows

  func refresh() {
    guard isOpen else { return }
    let tab = shownTab ?? shownDownload?.tab
    let title = item?.title ?? (shownDownload?.isAboutThisPage == false ? shownDownload?.info?.title : nil)
    name.stringValue = title ?? VideoInfo.clean(tab?.page.title ?? "")
    if name.stringValue.isEmpty { name.stringValue = tab?.page.url?.host ?? "Video" }
    name.toolTip = name.stringValue
    speed.isHidden = shownTab == nil
    float.isHidden = shownTab == nil
    if let shownDownload { showDownload(shownDownload) } else { showTools(tab) }
    arrange()
  }

  private func showTools(_ tab: Tab?) {
    speed.show()
    let floats = tab?.video?.floating == true
    float.set(floats ? "Put Back" : "Float on Top", symbol: floats ? "pip.exit" : "pip.enter")
    float.isEnabled = tab?.video != nil
  }

  private func showDownload(_ download: VideoDownload) {
    var kind: String
    switch download.state {
    case .idle: kind = "idle"
    case .looking: kind = "looking"
    case .choices: kind = "choices \(download.info?.date.timeIntervalSince1970 ?? 0)"
    case .saving(let choice, _): kind = "saving \(choice.name)"
    case .finishing(let choice): kind = "finishing \(choice.name)"
    case .saved(let file, _): kind = "saved \(file.path)"
    case .failed(let text, _): kind = "failed \(text)"
    }
    if isDownloaded(download) { kind = "downloaded \(item?.video?.file.path ?? "")" }
    if kind != shown {
      let hadFocus = usesKeys || parts.contains { ($0 as? PanelLine)?.hasFocus == true || $0 === firstResponder }
      shown = kind
      parts.forEach { $0.removeFromSuperview() }
      (bar, progressLine) = (nil, nil)
      parts = rows(for: download)
      parts.forEach(back.addSubview)
      if hadFocus { focusDownload() }
      if case .looking = download.state {} else { usesKeys = false }
    }
    if case .saving(_, let progress) = download.state {
      bar?.progress = progress
      progressLine?.setDetail(VideoPanel.text(progress, download.timeLeft))
    }
  }

  static func text(_ progress: Double, _ timeLeft: String) -> String { "\(Int(progress * 100))%" + (timeLeft.isEmpty ? "" : " · " + timeLeft) }

  /// The page's video is on this Mac, so there is nothing to download again. Another quality is for its card.
  private func isDownloaded(_ download: VideoDownload) -> Bool {
    download.link == nil && !download.isRunning && download.isAboutThisPage && item?.video?.isSound == false
  }

  private func downloadedRows(_ text: String, _ file: URL, _ size: Int) -> [NSView] {
    let line = PanelLine(text, symbol: "checkmark.circle.fill", color: .systemGreen, detail: sizeText(size))
    line.toolTip = file.lastPathComponent
    return [line, PanelRow("Play", symbol: "play.fill") { [weak browser] in browser?.playSaved(file) },
            PanelRow("Show in Finder", symbol: "folder") { NSWorkspace.shared.activateFileViewerSelecting([file]) }]
  }

  private func rows(for download: VideoDownload) -> [NSView] {
    if isDownloaded(download), let video = item?.video {
      return downloadedRows(video.downloadedText, video.file, video.size)
        + [PanelRow("Replace Quality…", symbol: "arrow.triangle.2.circlepath") { [weak self] in if let self, let item { browser.replaceQuality(of: item) } }]
    }
    switch download.state {
    case .idle:
      return [PanelRow("Download", symbol: "arrow.down.to.line", keys: "⌥D") { [weak download] in download?.look(picks: true) }]
    case .looking:
      return [PanelLine("Looking for qualities…", spins: true)]
    case .choices:
      return [PanelLine("Choose a quality", isHeading: true, buttons: [PanelButton("arrow.clockwise", "Check Again", size: 12) { [weak download] in download?.look() }])] + (download.info?.choices ?? []).map { choice in
        let size = choice.size.map(sizeText) ?? ""
        let isSaved = item?.video.map(choice.isQuality) == true
        let row = PanelRow(choice.name, symbol: isSaved ? "checkmark" : nil, tag: isSaved ? "Saved" : choice.isBest ? "Best for Mac" : "", isBest: choice.isBest, detail: size) { [weak self, weak download] in
          if isSaved || !(self?.button is DownloadButton) { self?.hide() } // The card shows the rest
          if !isSaved { download?.save(choice) }
        }
        row.toolTip = size.isEmpty || choice.isExact ? nil : "About \(size)"
        return row
      }
    case .saving(let choice, _), .finishing(let choice):
      var ends = false
      if case .finishing = download.state { ends = true }
      let line = PanelLine(choice.name, symbol: "arrow.down.to.line", detail: ends ? "Finishing…" : "0%", buttons: [
        PanelButton("xmark", "Stop Download", size: 11) { [weak download] in download?.stop() },
      ])
      let bar = ProgressLine()
      bar.progress = ends ? 1 : 0
      self.bar = bar
      progressLine = ends ? nil : line
      return [line, bar]
    case .saved(let file, let size):
      let video = VideoLibrary.video(at: file)
      return downloadedRows(video?.downloadedText ?? "Downloaded", file, size)
        + (video?.isSound == true ? [PanelRow("Download the video", symbol: "arrow.down.to.line") { [weak download] in download?.chooseAgain() }] : [])
    case .failed(let text, let needsInstall):
      let line = PanelLine(text, symbol: "exclamationmark.triangle.fill", color: .systemOrange, wraps: true)
      let again = PanelRow("Try Again", symbol: "arrow.clockwise") { [weak download] in download?.look(picks: download?.picks == true) }
      let copy = PanelRow("Copy Command", symbol: "doc.on.doc") { [weak browser] in
        browser?.clipboard.clearContents()
        browser?.clipboard.setString(VideoDownload.command, forType: .string)
      }
      copy.toolTip = VideoDownload.command
      return [line] + (needsInstall ? [copy] : []) + [again]
    }
  }

  /// The top edge stays where it is, unless the screen ends below.
  private func arrange() {
    let left = Style.gap, width = VideoPanel.width - 2 * Style.gap
    var y = Style.gap
    let height = name.intrinsicContentSize.height
    name.frame = NSRect(x: 2 * Style.gap, y: y + (Style.control - height) / 2, width: width - 2 * Style.gap, height: height)
    y += Style.control
    for row in [speed, float] as [NSView] where !row.isHidden {
      row.frame = NSRect(x: left, y: y, width: width, height: Style.control)
      y += Style.control
    }
    for part in parts {
      let height = (part as? PanelLine)?.height(for: width) ?? (part is ProgressLine ? ProgressLine.height : Style.control)
      part.frame = NSRect(x: left, y: y, width: width, height: height)
      y += height
    }
    y += Style.gap
    let lowest = (parent?.screen?.visibleFrame.minY).map { $0 + Style.gap } ?? -.infinity
    setFrame(NSRect(x: frame.minX, y: max(lowest, top - y), width: VideoPanel.width, height: y), display: true)
    invalidateShadow()
  }

  // MARK: Keys

  private var controls: [NSView] { // In the order they are on screen
    ((shownTab == nil ? [] : [speed, float]) + parts).flatMap { view -> [NSView] in view is PanelRow ? [view] : view.subviews.filter { $0 is PanelButton } }
      .filter { ($0 as? NSControl)?.isEnabled == true }
  }

  private func focusDownload() {
    guard let first = parts.lazy.compactMap({ $0 as? PanelRow }).first(where: { $0.isBest }) ?? parts.lazy.compactMap({ $0 as? PanelRow }).first else { return }
    makeFirstResponder(first)
  }

  override func keyDown(with event: NSEvent) {
    if useShortcut(event) { return }
    switch event.keyCode {
    case 53: hide() // Esc
    case 125, 124: move(1)
    case 126, 123: move(-1)
    case 48: move(event.modifierFlags.contains(.shift) ? -1 : 1)
    default: super.keyDown(with: event)
    }
  }

  /// The same ones as in the page. See media.js.
  private func useShortcut(_ event: NSEvent) -> Bool {
    let held = event.modifierFlags.intersection([.option, .command, .control, .shift]), changesSpeed = [43, 47].contains(event.keyCode)
    guard held == .option || changesSpeed && held == [.option, .shift], shownTab != nil ? changesSpeed || [29, 35].contains(event.keyCode) : event.keyCode == 2 else { return false }
    if event.isARepeat, !changesSpeed { return true }
    switch event.keyCode {
    case 47: browser.changeSpeed(by: 0.25) // >
    case 43: browser.changeSpeed(by: -0.25) // <
    case 29: browser.changeSpeed(by: 0)
    case 35: if float.isEnabled { float.performClick(nil) } // P
    default: // D
      let isDone = shownDownload.map(isDownloaded) == true
      switch shownDownload?.state {
      case .idle where !isDone, .failed where !isDone:
        usesKeys = true
        shownDownload?.look(picks: true)
      default: focusDownload()
      }
    }
    speed.show()
    return true
  }

  private func move(_ by: Int) {
    let all = controls
    guard !all.isEmpty else { return }
    let now = all.firstIndex { $0 === firstResponder } ?? (by > 0 ? -1 : 0)
    makeFirstResponder(all[(now + by + all.count) % all.count])
  }
}

/// What menus are made of, so macOS also follows the settings for transparency and contrast.
@MainActor func glass(around content: NSView, radius: CGFloat = 13) -> NSView {
  content.autoresizingMask = [.width, .height]
  #if compiler(>=6.2) // Older versions of Xcode don't know it
  if #available(macOS 26, *) {
    let glass = NSGlassEffectView()
    glass.cornerRadius = radius
    glass.contentView = content
    return glass
  }
  #endif
  let back = NSVisualEffectView()
  back.material = .menu
  back.blendingMode = .behindWindow
  back.state = .active
  let radius = Style.radius
  let mask = NSImage(size: NSSize(width: 2 * radius + 1, height: 2 * radius + 1), flipped: false) {
    NSBezierPath(roundedRect: $0, xRadius: radius, yRadius: radius).fill()
    return true
  }
  mask.capInsets = NSEdgeInsets(top: radius, left: radius, bottom: radius, right: radius)
  mask.resizingMode = .stretch
  back.maskImage = mask // Also gives the shadow its shape
  back.addSubview(content)
  return back
}

private func symbol(_ name: String, _ size: CGFloat = 13) -> NSImage? {
  NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(.init(pointSize: size, weight: .medium))
}

/// Such as 84 MB or 1.2 GB.
func sizeText(_ bytes: Int) -> String {
  let megabytes = Double(bytes) / 1_000_000
  if megabytes < 1 { return "\(max(1, Int(megabytes * 1000))) KB" }
  if megabytes < 9.95 { return megabytes.formatted(.number.precision(.fractionLength(0...1))) + " MB" }
  return megabytes < 999.5 ? "\(Int(megabytes.rounded())) MB" : (megabytes / 1000).formatted(.number.precision(.fractionLength(0...1))) + " GB"
}

/// For sizes and shortcuts. In light, macOS's own colour for them is too pale to read well.
@MainActor private func quiet(in view: NSView) -> NSColor { Style.isDark(view.effectiveAppearance) ? .secondaryLabelColor : Style.dim }

/// Where the text of every row starts, after its symbol.
private let textStart = Style.gap + 20 + Style.gap

/// A whole row to click.
final class PanelRow: NSButton, Painted {
  private let icon = NSImageView()
  private let name = NSTextField(labelWithString: "")
  private let tagText = NSTextField(labelWithString: "")
  private let detail = NSTextField(labelWithString: "")
  private let run: () -> Void
  private var hovered = false { didSet { repaint() } }
  private var focused = false { didSet { repaint() } }
  let isBest: Bool
  override var isEnabled: Bool { didSet { repaint() } }

  init(_ text: String, symbol: String? = nil, tag: String = "", isBest: Bool = false, detail: String = "", keys: String = "", _ run: @escaping () -> Void) {
    self.run = run
    self.isBest = isBest
    super.init(frame: .zero)
    title = ""
    isBordered = false
    focusRingType = .none
    wantsLayer = true
    layer?.cornerRadius = Style.radius
    name.font = .systemFont(ofSize: 13)
    name.lineBreakMode = .byTruncatingTail
    tagText.font = .systemFont(ofSize: 11)
    self.detail.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
    tagText.stringValue = tag
    self.detail.stringValue = keys.isEmpty ? detail : keys
    if !keys.isEmpty { self.detail.font = .menuFont(ofSize: 0) } // As in a menu
    [icon, name, tagText, self.detail].forEach(addSubview)
    target = self
    action = #selector(clicked)
    addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    set(text, symbol: symbol)
    setAccessibilityLabel([text, tag, detail].filter { !$0.isEmpty }.joined(separator: ", "))
    repaint()
  }
  required init?(coder: NSCoder) { fatalError() }

  func set(_ text: String, symbol name: String?) {
    self.name.stringValue = text
    icon.image = name.flatMap { symbol($0, $0.hasPrefix("pip") ? 11 : 13) } // That one is wider
    setAccessibilityLabel(text)
    needsLayout = true
  }

  @objc private func clicked() { run() }

  override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); repaint() }
  func paint() {
    layer?.backgroundColor = isEnabled && (hovered || focused) ? Style.buttonHover.cgColor : nil
    layer?.borderWidth = focused ? 1 : 0
    layer?.borderColor = Style.edge.cgColor
    name.textColor = isEnabled ? .labelColor : .tertiaryLabelColor
    icon.contentTintColor = name.textColor
    tagText.textColor = quiet(in: self)
    detail.textColor = quiet(in: self)
  }

  override func layout() {
    super.layout()
    func put(_ text: NSTextField, _ x: CGFloat, _ width: CGFloat) {
      let height = text.intrinsicContentSize.height
      text.frame = NSRect(x: x, y: (bounds.height - height) / 2, width: width, height: height)
    }
    icon.frame = NSRect(x: Style.gap, y: (bounds.height - 20) / 2, width: 20, height: 20)
    let right = bounds.width - Style.gap - ceil(detail.intrinsicContentSize.width) - 4 // Text fields cut off the last letter at their own width
    put(detail, right, bounds.width - Style.gap - right + 2)
    let width = min(ceil(name.intrinsicContentSize.width) + 4, right - textStart - Style.gap)
    put(name, textStart, width)
    put(tagText, textStart + width + Style.gap / 2, max(0, right - textStart - width - 2 * Style.gap))
  }

  override var acceptsFirstResponder: Bool { isEnabled }
  override var canBecomeKeyView: Bool { isEnabled }
  override func becomeFirstResponder() -> Bool { focused = true; return true }
  override func resignFirstResponder() -> Bool { focused = false; return true }
  override func keyDown(with event: NSEvent) { if [36, 49, 76].contains(event.keyCode) { performClick(nil) } else { nextResponder?.keyDown(with: event) } }
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
  override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : self }
  override func mouseEntered(with event: NSEvent) { hovered = true }
  override func mouseExited(with event: NSEvent) { hovered = false }
}

/// A small button inside a row, which the keyboard can reach too.
final class PanelButton: IconButton {
  private let run: () -> Void

  init(_ symbol: String, _ label: String, size: CGFloat, _ run: @escaping () -> Void) {
    self.run = run
    super.init(symbol, label, NSNull(), #selector(clicked), size: size)
    target = self
    focusRingType = .none
    contentTintColor = .labelColor
    setAccessibilityLabel(label)
  }
  required init?(coder: NSCoder) { fatalError() }

  @objc private func clicked() { run() }
  override var acceptsFirstResponder: Bool { isEnabled }
  override var canBecomeKeyView: Bool { isEnabled }
  override func becomeFirstResponder() -> Bool { focused = true; return true }
  override func resignFirstResponder() -> Bool { focused = false; return true }
  private var focused = false { didSet { repaint() } }
  override func paint() {
    super.paint()
    layer?.borderWidth = focused ? 1 : 0
    layer?.borderColor = Style.edge.cgColor
  }
  override func keyDown(with event: NSEvent) { if [36, 49, 76].contains(event.keyCode) { performClick(nil) } else { nextResponder?.keyDown(with: event) } }
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// A row that only says something, with small buttons at its end.
final class PanelLine: BarView {
  private let detail = NSTextField(labelWithString: "")
  private let icon = NSImageView()
  private let name: NSTextField
  private let spinner: NSProgressIndicator?
  private let buttons: [PanelButton]
  private let wraps: Bool

  init(_ text: String, symbol name: String? = nil, color: NSColor = .labelColor, detail: String = "", spins: Bool = false, wraps: Bool = false, isHeading: Bool = false, buttons: [PanelButton] = []) {
    self.name = wraps ? NSTextField(wrappingLabelWithString: text) : NSTextField(labelWithString: text)
    self.buttons = buttons
    self.wraps = wraps
    spinner = spins ? NSProgressIndicator() : nil
    super.init()
    icon.image = name.flatMap { symbol($0) }
    icon.contentTintColor = color
    self.name.font = .systemFont(ofSize: 13)
    self.name.textColor = isHeading ? .secondaryLabelColor : .labelColor
    self.name.isSelectable = false
    self.detail.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
    self.detail.alignment = .right
    self.detail.stringValue = detail
    ([icon, self.name, self.detail] + buttons).forEach(addSubview)
    if let spinner {
      spinner.style = .spinning
      spinner.controlSize = .small
      spinner.startAnimation(nil)
      addSubview(spinner)
    }
  }
  required init?(coder: NSCoder) { fatalError() }

  override func paint() {
    super.paint()
    detail.textColor = quiet(in: self)
  }

  func setDetail(_ text: String) {
    guard detail.stringValue != text else { return }
    detail.stringValue = text
    needsLayout = true
  }

  var hasFocus: Bool { buttons.contains { $0 === window?.firstResponder } }

  func height(for width: CGFloat) -> CGFloat {
    guard wraps else { return Style.control }
    return max(Style.control, ceil(textSize(width).height) + 12)
  }

  private func textSize(_ width: CGFloat) -> NSSize {
    name.cell!.cellSize(forBounds: NSRect(x: 0, y: 0, width: width - textStart - Style.gap, height: 1000))
  }

  override func layout() {
    super.layout()
    icon.frame = NSRect(x: Style.gap, y: (Style.control - 20) / 2, width: 20, height: 20)
    spinner?.frame = NSRect(x: Style.gap + 2, y: (Style.control - 16) / 2, width: 16, height: 16)
    var right = bounds.width
    for button in buttons.reversed() {
      right -= Style.control
      button.frame.origin = NSPoint(x: right, y: 0)
    }
    if buttons.isEmpty { right -= Style.gap }
    let height = detail.intrinsicContentSize.height
    let width = detail.stringValue.isEmpty ? 0 : ceil(detail.intrinsicContentSize.width) + 4
    detail.frame = NSRect(x: right - width, y: (Style.control - height) / 2, width: width, height: height)
    let size = wraps ? textSize(bounds.width) : name.intrinsicContentSize
    name.frame = NSRect(x: textStart, y: wraps ? 6 : (Style.control - size.height) / 2, width: max(0, detail.frame.minX - textStart), height: ceil(size.height))
  }
}

/// How far a download is.
final class ProgressLine: BarView {
  static let height: CGFloat = 12
  private let track = BarView(Style.track), fill = BarView(Style.fill)
  var progress = 0.0 { didSet { needsLayout = true; setAccessibilityValue(progress) } }

  init() {
    super.init()
    for view in [track, fill] { view.layer?.cornerRadius = 2; addSubview(view) }
    setAccessibilityElement(true)
    setAccessibilityRole(.progressIndicator)
    setAccessibilityLabel("Download")
    setAccessibilityMinValue(0)
    setAccessibilityMaxValue(1)
  }
  required init?(coder: NSCoder) { fatalError() }

  override func layout() {
    super.layout()
    track.frame = NSRect(x: Style.gap, y: 4, width: bounds.width - 2 * Style.gap, height: 4)
    fill.frame = track.frame
    fill.frame.size.width = progress > 0 ? max(4, track.frame.width * progress) : 0
  }
}

/// The row that sets the speed.
final class SpeedRow: BarView {
  private unowned let browser: Browser
  private let icon = NSImageView()
  private let name = NSTextField(labelWithString: "Speed")
  private let keys = NSTextField(labelWithString: "⌥<  ⌥>")
  private let speed = NSTextField(labelWithString: "")
  private var slower, faster, normal: PanelButton!
  private var isOn = false { didSet { repaint() } }

  init(_ browser: Browser) {
    self.browser = browser
    super.init()
    slower = PanelButton("minus", "Slower (⌥<)", size: 12) { [weak self] in self?.change(-0.25) }
    faster = PanelButton("plus", "Faster (⌥>)", size: 12) { [weak self] in self?.change(0.25) }
    normal = PanelButton("arrow.counterclockwise", "Normal Speed (⌥0)", size: 12) { [weak self] in self?.change(0) }
    icon.image = symbol("gauge.with.dots.needle.67percent")
    name.font = .systemFont(ofSize: 13)
    keys.font = .menuFont(ofSize: 0)
    keys.setAccessibilityElement(false) // The buttons say it
    speed.font = .monospacedDigitSystemFont(ofSize: 13, weight: .regular)
    speed.alignment = .center
    [icon, name, keys, slower, speed, faster, normal].forEach(addSubview)
    show()
  }
  required init?(coder: NSCoder) { fatalError() }

  private func change(_ by: Double) {
    browser.changeSpeed(by: by)
    show()
  }

  func show() {
    let now = browser.active?.video?.speed
    slower.isEnabled = now.map { $0 > Media.speeds.lowerBound } ?? false
    faster.isEnabled = now.map { $0 < Media.speeds.upperBound } ?? false
    normal.isEnabled = now.map { $0 != 1 } ?? false
    speed.stringValue = (now ?? 1).formatted(.number.precision(.fractionLength(0...2))) + "×"
    name.textColor = now == nil ? .tertiaryLabelColor : .labelColor
    speed.textColor = name.textColor
    icon.contentTintColor = name.textColor
    isOn = now != nil
  }

  override func paint() {
    super.paint()
    keys.textColor = isOn ? quiet(in: self) : .tertiaryLabelColor
  }

  override func layout() {
    super.layout()
    icon.frame = NSRect(x: Style.gap, y: (bounds.height - 20) / 2, width: 20, height: 20)
    var x = bounds.width - Style.control
    normal.frame.origin = NSPoint(x: x, y: 0)
    x -= Style.control
    faster.frame.origin = NSPoint(x: x, y: 0)
    let height = speed.intrinsicContentSize.height
    x -= 48
    speed.frame = NSRect(x: x, y: (bounds.height - height) / 2, width: 48, height: height)
    slower.frame.origin = NSPoint(x: x - Style.control, y: 0)
    name.frame = NSRect(x: textStart, y: speed.frame.minY, width: ceil(name.intrinsicContentSize.width) + 4, height: height)
    let size = keys.intrinsicContentSize
    keys.frame = NSRect(x: name.frame.maxX + Style.gap / 2, y: (bounds.height - size.height) / 2, width: ceil(size.width) + 4, height: size.height)
  }
}

/// It also shows how the tab's download is going.
final class DownloadButton: OpenerButton {
  enum Mark: Equatable { case none, progress(Double), done, failed }
  private let track = CALayer(), fill = CALayer(), dot = CALayer()
  private let tick = CAShapeLayer()

  var mark = Mark.none {
    didSet {
      guard mark != oldValue else { return }
      CATransaction.begin()
      CATransaction.setDisableActions(true)
      var progress: Double?
      if case .progress(let now) = mark { progress = now }
      track.isHidden = progress == nil
      fill.isHidden = progress == nil
      fill.frame.size.width = track.frame.width * (progress ?? 0)
      dot.isHidden = mark != .done && mark != .failed
      repaint()
      dot.frame = mark == .done ? CGRect(x: 15, y: 15, width: 12, height: 12) : CGRect(x: 18, y: 17, width: 8, height: 8)
      dot.cornerRadius = dot.frame.width / 2
      tick.isHidden = mark != .done
      CATransaction.commit()
      switch mark {
      case .none: setAccessibilityValue(nil)
      case .progress(let now): setAccessibilityValue("Downloading, \(Int(now * 100))%")
      case .done: setAccessibilityValue("Video saved")
      case .failed: setAccessibilityValue("Download failed")
      }
    }
  }

  init(_ target: AnyObject, _ action: Selector) {
    super.init("arrow.down.to.line", "Download", target, action)
    setAccessibilityLabel("Download")
    track.frame = CGRect(x: 5, y: 24, width: 18, height: 2)
    fill.frame = track.frame
    for bar in [track, fill] { bar.cornerRadius = 1 }
    dot.borderWidth = 1
    let shape = CGMutablePath()
    shape.addLines(between: [CGPoint(x: 3.5, y: 6.2), CGPoint(x: 5.3, y: 8), CGPoint(x: 8.6, y: 4.3)])
    tick.path = shape
    tick.fillColor = nil
    tick.strokeColor = .white
    tick.lineWidth = 1.5
    tick.lineCap = .round
    tick.lineJoin = .round
    dot.addSublayer(tick)
    for part in [track, fill, dot] { part.isHidden = true; layer?.addSublayer(part) }
    repaint()
  }
  required init?(coder: NSCoder) { fatalError() }

  override func paint() {
    super.paint()
    track.backgroundColor = Style.buttonTrack.cgColor
    fill.backgroundColor = Style.text.cgColor
    dot.borderColor = Style.front.cgColor
    dot.backgroundColor = (mark == .done ? NSColor.systemGreen : .systemOrange).cgColor
  }
}

/// A short message over the lower right of the page. It takes no clicks and no keys, except for Undo.
final class Toast: BarView {
  private let text = NSTextField(labelWithString: "")
  private var count = 0
  private var undo: (() -> Void)?
  private lazy var button = NSButton(title: "", target: self, action: #selector(clicked))
  private var standing: String? // One that stays, and comes back after a short one

  init() {
    super.init(Style.front)
    layer?.cornerRadius = Style.radius
    layer?.borderWidth = 1
    border = Style.border
    text.font = .systemFont(ofSize: 13)
    text.textColor = Style.text
    text.lineBreakMode = .byTruncatingMiddle
    addSubview(text)
    button.isBordered = false
    button.wantsLayer = true
    button.layer?.cornerRadius = 6
    addSubview(button)
    repaint()
    autoresizingMask = [.minXMargin, .maxYMargin]
    isHidden = true
  }
  required init?(coder: NSCoder) { fatalError() }

  override func paint() {
    super.paint()
    button.layer?.backgroundColor = Style.chosen.cgColor
  }

  override func hitTest(_ point: NSPoint) -> NSView? { undo != nil && super.hitTest(point) === button ? button : nil }

  @objc private func clicked() {
    let undo = undo
    self.undo = nil
    isHidden = true
    undo?()
  }

  func show(_ message: String, stays: Bool, ends: Bool, button title: String = "Undo", undo: (() -> Void)? = nil, in content: NSView) {
    if stays { standing = message } else if ends { standing = nil }
    count += 1
    let shown = count
    self.undo = undo
    button.isHidden = undo == nil
    button.attributedTitle = NSAttributedString(string: title, attributes: [.font: NSFont.systemFont(ofSize: 13, weight: .semibold), .foregroundColor: Style.text])
    let end = undo == nil ? 0 : 56.0
    text.stringValue = message
    let size = text.intrinsicContentSize
    let width = min(320, content.bounds.width - 4 * Style.gap, ceil(size.width) + 4 + 3 * Style.gap + end)
    frame = NSRect(x: content.bounds.width - width - 2 * Style.gap, y: 2 * Style.gap, width: width, height: Style.control + Style.gap)
    text.frame = NSRect(x: 1.5 * Style.gap, y: (frame.height - size.height) / 2, width: width - 3 * Style.gap - end, height: size.height)
    button.frame = NSRect(x: width - 52 - Style.gap, y: (frame.height - 24) / 2, width: 52, height: 24)
    content.addSubview(self, positioned: .above, relativeTo: nil) // Also above a tab that came later
    isHidden = false
    NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested, userInfo: [.announcement: message, .priority: NSAccessibilityPriorityLevel.medium.rawValue])
    guard !stays else { return }
    DispatchQueue.main.asyncAfter(deadline: .now() + (undo == nil ? 4 : 8)) { [weak self, weak content] in
      guard let self, shown == self.count else { return }
      if let standing, let content { show(standing, stays: true, ends: false, in: content) } else { isHidden = true }
    }
  }
}
