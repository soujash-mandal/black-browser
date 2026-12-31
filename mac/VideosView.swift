import AVKit
import AppKit

/// The saved videos: the sites on the left, the videos of one or all of them on the right, and a player over both.
final class VideosView: BarView, OwnView, NSTableViewDataSource, NSTableViewDelegate, NSCollectionViewDataSource, NSCollectionViewDelegate {
  private static let sideWidth: CGFloat = 208
  private static let cell = NSUserInterfaceItemIdentifier("video")

  private let sites = HistoryTable()
  private let siteScroll = NSScrollView(), scroll = NSScrollView()
  private let line = BarView(Style.front)
  private let flow = NSCollectionViewFlowLayout()
  private let grid = VideoGrid()
  private let empty = NSTextField(wrappingLabelWithString: "Videos you download will be here, sorted by site.")
  private var all: [SavedVideo] = []
  private var names: [String] = [] // Of the sites
  private var site: String? // None for all of them
  private var shown: [SavedVideo] = []
  private(set) var player: VideoPlayerPage?
  var onChange: () -> Void = {} // The player opened or closed

  init() {
    super.init(Style.back)
    sites.addTableColumn(NSTableColumn(identifier: .init("site")))
    sites.headerView = nil
    sites.style = .plain
    sites.backgroundColor = .clear
    sites.intercellSpacing = .zero
    sites.rowHeight = 32
    sites.allowsEmptySelection = false
    sites.dataSource = self
    sites.delegate = self
    sites.setAccessibilityLabel("Sites")
    sites.onKey = { [weak self] event in
      guard let self else { return false }
      switch event.keyCode {
      case 53: break
      case 124, 36, 76: window?.makeFirstResponder(grid) // Right, or Return
      default: return false
      }
      return true
    }

    flow.minimumInteritemSpacing = 2 * Style.gap
    flow.minimumLineSpacing = 3 * Style.gap
    flow.sectionInset = NSEdgeInsets(top: 3 * Style.gap, left: 3 * Style.gap, bottom: 3 * Style.gap, right: 3 * Style.gap)
    grid.collectionViewLayout = flow
    grid.backgroundColors = [.clear]
    grid.isSelectable = true
    grid.register(VideoItem.self, forItemWithIdentifier: VideosView.cell)
    grid.dataSource = self
    grid.delegate = self
    grid.setAccessibilityLabel("Videos")
    grid.onKey = { [weak self] in self?.pressed($0) ?? false }

    for (view, content) in [(siteScroll, sites), (scroll, grid)] as [(NSScrollView, NSView)] {
      view.documentView = content
      view.drawsBackground = false
      view.hasVerticalScroller = true
      view.scrollerStyle = .overlay
      view.automaticallyAdjustsContentInsets = false
    }
    empty.textColor = Style.dim
    empty.alignment = .center
    [siteScroll, line, scroll, empty].forEach(addSubview)
    sites.nextKeyView = grid
    grid.nextKeyView = sites
    let center = NotificationCenter.default
    center.addObserver(self, selector: #selector(refresh), name: VideoLibrary.changed, object: nil)
    center.addObserver(self, selector: #selector(refresh), name: NSApplication.didBecomeActiveNotification, object: nil) // Files may have changed in Finder
    refresh()
  }
  required init?(coder: NSCoder) { fatalError() }

  override var mouseDownCanMoveWindow: Bool { false }
  override func mouseDown(with event: NSEvent) {} // Nothing gets through to the page below

  override func layout() {
    super.layout()
    let side = all.isEmpty ? 0 : min(VideosView.sideWidth, (bounds.width * 0.35).rounded())
    siteScroll.frame = NSRect(x: Style.gap, y: 2 * Style.gap, width: max(0, side - 2 * Style.gap), height: max(0, bounds.height - 2 * Style.gap))
    sites.tableColumns[0].width = siteScroll.frame.width
    line.frame = NSRect(x: side, y: 0, width: 1, height: bounds.height)
    scroll.frame = NSRect(x: side + 1, y: 0, width: max(0, bounds.width - side - 1), height: bounds.height)
    let room = scroll.frame.width - 6 * Style.gap, space = flow.minimumInteritemSpacing
    let count = max(1, floor((room + space) / (240 + space)))
    let width = max(80, floor((room - (count - 1) * space) / count))
    let size = NSSize(width: width, height: VideoCard.height(for: width))
    if flow.itemSize != size { flow.itemSize = size; flow.invalidateLayout() }
    empty.frame = NSRect(x: 2 * Style.gap, y: 12 * Style.gap, width: max(0, bounds.width - 4 * Style.gap), height: 40)
    player?.frame = bounds
  }

  func focus() { window?.makeFirstResponder(player?.target ?? grid) }

  // MARK: Videos

  @objc func refresh() {
    let new = VideoLibrary.all()
    if let player, !new.contains(where: { $0.file == player.video.file }) { closePlayer() }
    guard new != all || names.isEmpty else { return }
    all = new
    names = Set(all.map(\.site)).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    if let site, !names.contains(site) { self.site = nil }
    let row = site.flatMap(names.firstIndex).map { $0 + 1 } ?? 0
    sites.reloadData()
    sites.selectRowIndexes([row], byExtendingSelection: false)
    siteScroll.isHidden = all.isEmpty
    line.isHidden = all.isEmpty
    empty.isHidden = !all.isEmpty
    showVideos()
    needsLayout = true
  }

  private func showVideos() {
    let new = all.filter { site == nil || $0.site == site }
    guard new != shown else { return }
    shown = new
    grid.reloadData()
  }

  func play(_ video: SavedVideo) {
    closePlayer()
    let page = VideoPlayerPage(video)
    page.onBack = { [weak self] in self?.goBack() }
    page.onSound = { [weak self] in self?.onChange() }
    page.frame = bounds
    addSubview(page)
    player = page
    scroll.isHidden = true // So the keyboard can't get to what is behind the player
    siteScroll.isHidden = true
    window?.makeFirstResponder(page.target)
    page.start()
    onChange()
  }

  private func closePlayer() {
    guard let player else { return }
    player.stop()
    player.removeFromSuperview()
    self.player = nil
    scroll.isHidden = false
    siteScroll.isHidden = all.isEmpty
    if !isHidden { window?.makeFirstResponder(grid) } // Not from a tab at the back
    onChange()
  }

  /// From the player to the videos.
  func goBack() { closePlayer() }

  func stop() { player?.stop() }

  var hasSound: Bool { player?.hasSound == true }

  // MARK: Keys

  private func pressed(_ event: NSEvent) -> Bool {
    let chosen = grid.selectionIndexPaths.first.flatMap { shown.indices.contains($0.item) ? shown[$0.item] : nil }
    switch event.keyCode {
    case 53: break
    case 36, 76, 49: if let chosen { play(chosen) }
    case 51 where event.modifierFlags.contains(.command): if let chosen { VideoLibrary.moveToTrash(chosen) } // As in Finder
    case 123...126 where chosen == nil:
      if !shown.isEmpty { grid.selectItems(at: [IndexPath(item: 0, section: 0)], scrollPosition: .nearestHorizontalEdge) }
    default: return false
    }
    return true
  }

  // MARK: Lists

  func numberOfRows(in table: NSTableView) -> Int { all.isEmpty ? 0 : names.count + 1 }
  func tableView(_ table: NSTableView, rowViewForRow row: Int) -> NSTableRowView? { SiteRow() }

  func tableView(_ table: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
    if row == 0 { return SiteCell("All Videos", NSImage(systemSymbolName: "play.rectangle", accessibilityDescription: nil), all.count) }
    let site = names[row - 1]
    return SiteCell(site, SiteIcon.known(for: URL(string: "https://\(site)")), all.filter { $0.site == site }.count)
  }

  func tableViewSelectionDidChange(_ notification: Notification) {
    let row = sites.selectedRow
    guard row >= 0, row <= names.count else { return }
    site = row == 0 ? nil : names[row - 1]
    showVideos()
  }

  func collectionView(_ grid: NSCollectionView, numberOfItemsInSection section: Int) -> Int { shown.count }

  func collectionView(_ grid: NSCollectionView, itemForRepresentedObjectAt path: IndexPath) -> NSCollectionViewItem {
    let item = grid.makeItem(withIdentifier: VideosView.cell, for: path)
    (item as? VideoItem)?.card.show(shown[path.item]) { [weak self] in self?.play($0) }
    return item
  }
}

/// Lights up under the mouse, and stays lit when it is chosen.
private final class SiteRow: NSTableRowView {
  private var hovered = false { didSet { needsDisplay = true } }

  init() {
    super.init(frame: .zero)
    addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self))
  }
  required init?(coder: NSCoder) { fatalError() }

  override func mouseEntered(with event: NSEvent) { hovered = true }
  override func mouseExited(with event: NSEvent) { hovered = false }
  override var isSelected: Bool { didSet { needsDisplay = true } }

  override func drawBackground(in dirtyRect: NSRect) {
    guard hovered || isSelected else { return }
    NSColor(white: 1, alpha: isSelected ? 0.14 : 0.08).setFill()
    NSBezierPath(roundedRect: bounds, xRadius: Style.radius, yRadius: Style.radius).fill()
  }
  override func drawSelection(in dirtyRect: NSRect) {}
}

private final class SiteCell: BarView {
  private let icon = NSImageView()
  private let name: NSTextField, count: NSTextField

  init(_ text: String, _ image: NSImage?, _ number: Int) {
    name = NSTextField(labelWithString: text)
    count = NSTextField(labelWithString: "\(number)")
    super.init()
    icon.image = image
    icon.contentTintColor = Style.dim
    name.font = .systemFont(ofSize: 13)
    name.textColor = Style.text
    name.lineBreakMode = .byTruncatingMiddle
    count.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
    count.textColor = Style.dim
    toolTip = text
    [icon, name, count].forEach(addSubview)
  }
  required init?(coder: NSCoder) { fatalError() }

  override func layout() {
    super.layout()
    icon.frame = NSRect(x: Style.gap, y: (bounds.height - 16) / 2, width: 16, height: 16)
    let size = count.intrinsicContentSize, width = ceil(size.width) + 4
    count.frame = NSRect(x: bounds.width - Style.gap - width, y: (bounds.height - size.height) / 2, width: width, height: size.height)
    let height = name.intrinsicContentSize.height, left = icon.frame.maxX + Style.gap
    name.frame = NSRect(x: left, y: (bounds.height - height) / 2, width: max(0, count.frame.minX - Style.gap - left), height: height)
  }
}

private final class VideoGrid: NSCollectionView {
  var onKey: (NSEvent) -> Bool = { _ in false }
  override func keyDown(with event: NSEvent) { if !onKey(event) { super.keyDown(with: event) } }
}

private final class VideoItem: NSCollectionViewItem {
  let card = VideoCard()
  override func loadView() { view = card }
  override var isSelected: Bool { didSet { card.isChosen = isSelected } }
}

/// One video: its picture, its name, and where it is from.
private final class VideoCard: BarView {
  private let back = BarView(Style.front)
  private let picture = NSImageView()
  private let length = NSTextField(labelWithString: ""), lengthBack = BarView(NSColor(white: 0, alpha: 0.7))
  private let name = NSTextField(labelWithString: ""), about = NSTextField(labelWithString: "")
  private var video: SavedVideo?
  private var onOpen: (SavedVideo) -> Void = { _ in }
  private var hovered = false { didSet { showState() } }
  var isChosen = false { didSet { showState() } }

  static func height(for width: CGFloat) -> CGFloat { (width * 9 / 16).rounded() + 48 }

  init() {
    super.init()
    back.layer?.cornerRadius = Style.radius
    back.layer?.masksToBounds = true
    lengthBack.layer?.cornerRadius = 4
    name.font = .systemFont(ofSize: 13, weight: .medium)
    name.textColor = Style.text
    about.font = .systemFont(ofSize: 12)
    about.textColor = Style.dim
    for label in [name, about] { label.lineBreakMode = .byTruncatingTail }
    length.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
    length.textColor = .white
    length.alignment = .center
    picture.contentTintColor = Style.dim
    picture.symbolConfiguration = .init(pointSize: 32, weight: .regular)
    back.addSubview(picture)
    lengthBack.addSubview(length)
    back.addSubview(lengthBack)
    [back, name, about].forEach(addSubview)
    addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self))
    setAccessibilityElement(true)
    setAccessibilityRole(.button)
  }
  required init?(coder: NSCoder) { fatalError() }

  func show(_ video: SavedVideo, onOpen: @escaping (SavedVideo) -> Void) {
    self.video = video
    self.onOpen = onOpen
    hovered = false
    name.stringValue = video.title
    about.stringValue = [video.site, video.isSound ? "Sound" : video.quality, sizeText(video.size)].filter { !$0.isEmpty }.joined(separator: " · ")
    toolTip = video.title
    setAccessibilityLabel("\(video.title), \(about.stringValue)")
    set(nil, "")
    Task { [weak self] in
      let look = await VideoLibrary.look(at: video)
      guard let self, self.video == video else { return } // It may stand for another one by now
      set(look.picture, look.length)
    }
  }

  private func set(_ image: CGImage?, _ text: String) {
    picture.image = image.map { NSImage(cgImage: $0, size: .zero) } ?? NSImage(systemSymbolName: video?.isSound == true ? "music.note" : "play.rectangle", accessibilityDescription: nil)
    picture.imageScaling = image == nil ? .scaleNone : .scaleProportionallyUpOrDown
    length.stringValue = text
    lengthBack.isHidden = text.isEmpty
    needsLayout = true
  }

  private func showState() {
    back.layer?.borderWidth = isChosen || hovered ? 2 : 0
    back.layer?.borderColor = NSColor(white: 1, alpha: isChosen ? 0.9 : 0.4).cgColor
  }

  override func layout() {
    super.layout()
    back.frame = NSRect(x: 0, y: 0, width: bounds.width, height: max(0, bounds.height - 48))
    picture.frame = back.bounds
    let size = length.intrinsicContentSize, width = ceil(size.width) + 10
    lengthBack.frame = NSRect(x: back.bounds.width - width - Style.gap, y: back.bounds.height - 18 - Style.gap, width: width, height: 18)
    length.frame = NSRect(x: 0, y: (18 - size.height) / 2, width: width, height: size.height)
    name.frame = NSRect(x: 0, y: back.frame.maxY + Style.gap, width: bounds.width, height: name.intrinsicContentSize.height)
    about.frame = NSRect(x: 0, y: name.frame.maxY + 2, width: bounds.width, height: about.intrinsicContentSize.height)
  }

  override var mouseDownCanMoveWindow: Bool { false }
  override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : self }
  override func mouseEntered(with event: NSEvent) { hovered = true }
  override func mouseExited(with event: NSEvent) { hovered = false }
  override func mouseDown(with event: NSEvent) {} // Opens when the mouse is let go
  override func mouseUp(with event: NSEvent) {
    if let video, bounds.contains(convert(event.locationInWindow, from: nil)) { onOpen(video) }
  }
  override func accessibilityPerformPress() -> Bool {
    guard let video else { return false }
    onOpen(video)
    return true
  }

  override func menu(for event: NSEvent) -> NSMenu? {
    let menu = NSMenu()
    menu.items = [
      NSMenuItem(title: "Play", action: #selector(playVideo), keyEquivalent: ""),
      NSMenuItem(title: "Show in Finder", action: #selector(showFile), keyEquivalent: ""),
      .separator(),
      NSMenuItem(title: "Move to Trash", action: #selector(trashFile), keyEquivalent: ""),
    ]
    for item in menu.items { item.target = self }
    return menu
  }
  @objc private func playVideo() { if let video { onOpen(video) } }
  @objc private func showFile() { if let video { VideoLibrary.showInFinder(video) } }
  @objc private func trashFile() { if let video { VideoLibrary.moveToTrash(video) } }
}

/// One saved video in Apple's own player, with its name above it.
final class VideoPlayerPage: BarView {
  let video: SavedVideo
  private let screen = VideoScreen()
  private(set) var full: FullScreen? // While the video fills the screen
  private let name: NSTextField, about: NSTextField
  private let message = NSTextField(wrappingLabelWithString: "")
  private var back, whole, finder, trash: PanelButton!
  private var watching: [NSKeyValueObservation] = []
  var onBack: () -> Void = {}
  var onSound: () -> Void = {} // When it may have started or stopped
  var target: NSView { full == nil ? screen : self } // What gets the keys

  init(_ video: SavedVideo) {
    self.video = video
    name = NSTextField(labelWithString: video.title)
    about = NSTextField(labelWithString: [video.site, video.quality].filter { !$0.isEmpty }.joined(separator: " · "))
    super.init(Style.back)
    back = PanelButton("chevron.left", "Back to Videos", size: 14) { [weak self] in self?.onBack() }
    whole = PanelButton("arrow.up.left.and.arrow.down.right", "Full Screen (F)", size: 13) { [weak self] in self?.toggleFull() }
    whole.isHidden = video.isSound
    finder = PanelButton("folder", "Show in Finder", size: 13) { VideoLibrary.showInFinder(video) }
    trash = PanelButton("trash", "Move to Trash", size: 13) { VideoLibrary.moveToTrash(video) }
    name.font = .systemFont(ofSize: 13, weight: .semibold)
    name.textColor = Style.text
    about.font = .systemFont(ofSize: 13)
    about.textColor = Style.dim
    for label in [name, about] { label.lineBreakMode = .byTruncatingTail }
    screen.controlsStyle = .floating
    screen.onKey = { [weak self] in self?.pressed($0) ?? false }
    screen.onDoubleClick = { [weak self] in self?.toggleFull() }
    message.alignment = .center
    message.textColor = Style.dim
    message.isHidden = true
    [back, name, about, whole, finder, trash, screen, message].forEach(addSubview)
  }
  required init?(coder: NSCoder) { fatalError() }

  func start() {
    VideoLibrary.prepareFormats
    let asset = AVURLAsset(url: video.file)
    let player = AVPlayer(playerItem: AVPlayerItem(asset: asset))
    screen.player = player
    let changed: @Sendable () -> Void = { [weak self] in DispatchQueue.main.async { self?.onSound() } }
    watching = [
      player.observe(\.timeControlStatus) { _, _ in changed() },
      player.observe(\.isMuted) { _, _ in changed() },
      player.observe(\.volume) { _, _ in changed() },
    ]
    player.play()
    Task { [weak self] in
      let plays = await VideoPlayerPage.canPlay(asset)
      guard let self, !plays, screen.player === player else { return }
      stop()
      screen.isHidden = true
      whole.isHidden = true
      message.stringValue = "This Mac can't play this format here. Download the video again in the quality marked “Best for Mac”, or open the file in another app."
      message.isHidden = false
    }
  }

  private static func canPlay(_ asset: AVURLAsset) async -> Bool {
    guard (try? await asset.load(.isPlayable)) == true, let tracks = try? await asset.loadTracks(withMediaType: .video) else { return false }
    for track in tracks where (try? await track.load(.isDecodable)) != true { return false } // Else only the sound would play
    return true
  }

  var hasSound: Bool {
    guard let player = screen.player, player.timeControlStatus == .playing, !player.isMuted, player.volume > 0 else { return false }
    return player.currentItem?.tracks.contains { $0.assetTrack?.mediaType == .audio } == true
  }

  func stop() {
    leaveFull()
    watching = []
    screen.player?.pause()
    screen.player = nil
  }

  override var mouseDownCanMoveWindow: Bool { false }
  override func mouseDown(with event: NSEvent) {}
  override func keyDown(with event: NSEvent) { if !pressed(event) { super.keyDown(with: event) } }
  override func cancelOperation(_ sender: Any?) { if full == nil { onBack() } else { leaveFull() } }

  private func pressed(_ event: NSEvent) -> Bool {
    if event.keyCode == 53 { cancelOperation(nil) }
    else if event.charactersIgnoringModifiers?.lowercased() == "f", event.modifierFlags.isDisjoint(with: [.command, .control, .option]) { toggleFull() }
    else { return false }
    return true
  }

  // MARK: Full screen

  private func toggleFull() { if full == nil { enterFull() } else { leaveFull() } }

  /// In a window of our own, as the browser's may be in full screen already.
  private func enterFull() {
    guard let window, let place = window.screen ?? .main, screen.player != nil, !video.isSound else { return }
    let full = FullScreen(place, hidesMenuBar: !window.styleMask.contains(.fullScreen))
    full.onLeave = { [weak self] in self?.leaveFull() }
    self.full = full
    screen.frame = NSRect(origin: .zero, size: place.frame.size)
    screen.autoresizingMask = [.width, .height]
    full.contentView?.addSubview(screen) // The same player, so the video just goes on
    full.makeKeyAndOrderFront(nil)
    full.makeFirstResponder(screen)
    NSCursor.setHiddenUntilMouseMoves(true)
  }

  private func leaveFull() {
    guard let full else { return }
    self.full = nil
    let hadKeys = full.isKeyWindow
    screen.autoresizingMask = []
    addSubview(screen, positioned: .below, relativeTo: message)
    needsLayout = true
    full.end()
    if hadKeys { window?.makeKey() }
    if !isHiddenOrHasHiddenAncestor { window?.makeFirstResponder(screen) }
  }

  override func viewDidHide() { super.viewDidHide(); leaveFull() } // Another tab came to the front

  override func layout() {
    super.layout()
    let bar = Style.rowHeight
    back.frame.origin = NSPoint(x: Style.gap, y: Style.gap)
    trash.frame.origin = NSPoint(x: bounds.width - Style.gap - Style.control, y: Style.gap)
    finder.frame.origin = NSPoint(x: trash.frame.minX - Style.gap - Style.control, y: Style.gap)
    whole.frame.origin = NSPoint(x: finder.frame.minX - Style.gap - Style.control, y: Style.gap)
    let left = back.frame.maxX + Style.gap, room = max(0, (whole.isHidden ? finder : whole).frame.minX - 2 * Style.gap - left)
    let height = name.intrinsicContentSize.height
    let width = min(ceil(name.intrinsicContentSize.width) + 4, room * 0.75)
    name.frame = NSRect(x: left, y: (bar - height) / 2, width: width, height: height)
    about.frame = NSRect(x: left + width + Style.gap, y: name.frame.minY, width: max(0, room - width - Style.gap), height: height)
    if full == nil { screen.frame = NSRect(x: 0, y: bar, width: bounds.width, height: max(0, bounds.height - bar)) }
    message.frame = NSRect(x: (bounds.width - min(420, bounds.width - 32)) / 2, y: bounds.height / 2 - 30, width: min(420, bounds.width - 32), height: 60)
  }
}

/// Apple's player. Its buttons get their clicks and keys first.
final class VideoScreen: AVPlayerView {
  var onKey: (NSEvent) -> Bool = { _ in false }
  var onDoubleClick: () -> Void = {}
  override func keyDown(with event: NSEvent) { if !onKey(event) { super.keyDown(with: event) } }
  override func mouseDown(with event: NSEvent) { if event.clickCount == 2 { onDoubleClick() } else { super.mouseDown(with: event) } }
}

/// A black window over everything on one screen, also over a browser window that is in full screen itself.
final class FullScreen: NSWindow {
  private let before = NSApp.presentationOptions
  private let hidesMenuBar: Bool
  var onLeave: () -> Void = {}

  init(_ place: NSScreen, hidesMenuBar: Bool) {
    self.hidesMenuBar = hidesMenuBar
    super.init(contentRect: place.frame, styleMask: .borderless, backing: .buffered, defer: false)
    isReleasedWhenClosed = false
    backgroundColor = .black
    appearance = NSAppearance(named: .darkAqua)
    collectionBehavior = .fullScreenAuxiliary
    level = .mainMenu + 1
    animationBehavior = .none
    contentView = BarView(.black)
    if hidesMenuBar { NSApp.presentationOptions = [.hideDock, .hideMenuBar] }
    NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(leave), name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
    NotificationCenter.default.addObserver(self, selector: #selector(leave), name: NSApplication.didChangeScreenParametersNotification, object: nil)
  }

  @objc private func leave() { onLeave() }

  override var canBecomeKey: Bool { true }

  /// Another window or app is in use now, unless it is a list that the player opened.
  override func resignKey() {
    super.resignKey()
    DispatchQueue.main.async { [weak self] in
      if let self, !isKeyWindow, NSApp.keyWindow?.parent !== self { onLeave() }
    }
  }

  func end() {
    if hidesMenuBar { NSApp.presentationOptions = before }
    orderOut(nil)
  }
}
