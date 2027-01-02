import AppKit

/// The saved links: folders and sites on the left, the cards of what is chosen on the right, and a player over both.
final class CollectionsView: BarView, OwnView, NSTableViewDataSource, NSTableViewDelegate, NSCollectionViewDataSource, NSCollectionViewDelegateFlowLayout, NSTextFieldDelegate {
  private static let sideWidth: CGFloat = 224
  private static let cell = NSUserInterfaceItemIdentifier("card"), header = NSUserInterfaceItemIdentifier("header")
  private static let dragged = NSPasteboard.PasteboardType("local.simple-browser.site")

  /// A folder, a site in it, a site with all that was saved from it, or the line above those.
  struct Row: Equatable {
    var folder: PageFolder?
    var site = ""
    var inside: String? // The id of its folder
    var count = 0
    var id: String { folder?.id ?? (inside.map { $0 + "/" } ?? "") + site }
    var isHeading: Bool { folder == nil && site.isEmpty }
  }
  struct Section: Equatable {
    let folder: String? // The name of the one that is chosen, which is above the first site
    let site: String
    let items: [CollectionItem]
    let folders: [String] // The others that each item is in, as its card shows them
  }

  private weak var browser: Browser?
  private var store: Collections { .shared }
  private let side = HistoryTable()
  private let sideScroll = NSScrollView(), scroll = NSScrollView()
  private let line = BarView(Style.divider)
  private let flow = NSCollectionViewFlowLayout()
  private let grid = CardGrid()
  private let empty = NSTextField(wrappingLabelWithString: "")
  private let heading = NSTextField(labelWithString: "Collections")
  private var newFolder: NewFolderButton! // Always at the bottom, below the list
  private(set) var rows: [Row] = []
  private(set) var sections: [Section] = []
  private(set) var chosen: String? // The id of a row
  private var showsSites = false // Closed again in each new tab, so the sites are not in sight
  private var renaming: String?
  private(set) var player: VideoPlayerPage?

  init(_ browser: Browser?) {
    self.browser = browser
    super.init(Style.page)
    side.addTableColumn(NSTableColumn(identifier: .init("site")))
    side.headerView = nil
    side.style = .plain
    side.backgroundColor = .clear
    side.intercellSpacing = .zero
    side.rowHeight = 32
    side.dataSource = self
    side.delegate = self
    side.registerForDraggedTypes([CollectionsView.dragged])
    side.setAccessibilityLabel("Folders and Sites")
    side.onKey = { [weak self] in self?.pressedInSide($0) ?? false }

    flow.minimumInteritemSpacing = 2 * Style.gap
    flow.minimumLineSpacing = 2 * Style.gap
    flow.sectionInset = NSEdgeInsets(top: Style.gap, left: 3 * Style.gap, bottom: 2 * Style.gap, right: 3 * Style.gap)
    grid.collectionViewLayout = flow
    grid.backgroundColors = [.clear]
    grid.isSelectable = true
    grid.register(CardItem.self, forItemWithIdentifier: CollectionsView.cell)
    grid.register(SiteHeader.self, forSupplementaryViewOfKind: NSCollectionView.elementKindSectionHeader, withIdentifier: CollectionsView.header)
    grid.dataSource = self
    grid.delegate = self
    grid.setAccessibilityLabel("Links")
    grid.onKey = { [weak self] in self?.pressedInGrid($0) ?? false }

    for (view, content) in [(sideScroll, side), (scroll, grid)] as [(NSScrollView, NSView)] {
      view.documentView = content
      view.drawsBackground = false
      view.hasVerticalScroller = true
      view.scrollerStyle = .overlay
      view.automaticallyAdjustsContentInsets = false
    }
    empty.textColor = Style.dim
    empty.alignment = .center
    heading.font = .systemFont(ofSize: 13, weight: .semibold)
    heading.textColor = Style.dim
    newFolder = NewFolderButton { [weak self] in self?.addFolder() }
    (sideParts + [line, scroll, empty]).forEach(addSubview)
    side.nextKeyView = newFolder.button
    newFolder.button.nextKeyView = grid
    grid.nextKeyView = side
    chosen = store.last.flatMap { store.has($0) ? nil : $0 } // Not a site, as those start out of sight
    let center = NotificationCenter.default
    center.addObserver(self, selector: #selector(show), name: Collections.changed, object: nil)
    center.addObserver(self, selector: #selector(showProgress), name: Collections.progress, object: nil)
    store.refresh()
    show()
  }
  required init?(coder: NSCoder) { fatalError() }

  private var sideParts: [NSView] { [heading, sideScroll, newFolder] }

  override var mouseDownCanMoveWindow: Bool { false }
  override func mouseDown(with event: NSEvent) {} // Nothing gets through to the page below

  override func layout() {
    super.layout()
    let width = min(CollectionsView.sideWidth, (bounds.width * 0.38).rounded())
    let wide = max(0, width - 2 * Style.gap), high = heading.intrinsicContentSize.height
    heading.frame = NSRect(x: 2 * Style.gap - 2, y: Style.gap + (Style.control - high) / 2, width: wide, height: high)
    newFolder.frame = NSRect(x: Style.gap, y: bounds.height - Style.gap - side.rowHeight, width: wide, height: side.rowHeight)
    let top = Style.gap + Style.control + Style.gap / 2
    sideScroll.frame = NSRect(x: Style.gap, y: top, width: wide, height: max(0, newFolder.frame.minY - Style.gap - top))
    side.tableColumns[0].width = sideScroll.frame.width
    line.frame = NSRect(x: width, y: 0, width: 1, height: bounds.height)
    scroll.frame = NSRect(x: width + 1, y: 0, width: max(0, bounds.width - width - 1), height: bounds.height)
    let room = scroll.frame.width - 6 * Style.gap, space = flow.minimumInteritemSpacing
    let count = max(1, floor((room + space) / (260 + space)))
    let card = max(80, floor((room - (count - 1) * space) / count))
    let size = NSSize(width: card, height: Card.height(for: card))
    if flow.itemSize != size {
      flow.itemSize = size
      flow.invalidateLayout()
    }
    let textWidth = max(0, min(440, scroll.frame.width - 4 * Style.gap))
    empty.frame = NSRect(x: scroll.frame.midX - textWidth / 2, y: 14 * Style.gap, width: textWidth, height: 80)
    player?.frame = bounds
  }

  func focus() { window?.makeFirstResponder(player?.target ?? (sections.allSatisfy(\.items.isEmpty) ? side : grid)) }

  // MARK: What is shown

  func refresh() { store.refresh() }

  @objc private func show() {
    if let player, VideoLibrary.video(at: player.video.file) == nil { closePlayer() }
    guard renaming == nil else { return } // Not under someone's hands. It comes after
    let sites = store.sites.map { Row(site: $0, count: store.items(of: $0).count) }
    let new = store.folders.flatMap { folder in
      let items = store.items(in: folder)
      return [Row(folder: folder, count: items.count)] + (folder.isOpen ? store.sites(in: folder).map { site in Row(site: site, inside: folder.id, count: items.filter { $0.site == site }.count) } : [])
    } + (sites.isEmpty ? [] : [Row()]) + sites.filter { showsSites || $0.id == chosen } // Every page is below its site too, in folders or not. One that was asked for shows by itself
    if let now = chosen, !new.contains(where: { $0.id == now }) { chosen = now.split(separator: "/").first.map(String.init) } // The folder, when its site is gone from it or it is closed
    if !new.contains(where: { $0.id == chosen }) { chosen = new.first?.id }
    if new != rows {
      rows = new
      side.reloadData()
    }
    selectRow()
    showCards()
  }

  private func selectRow() {
    let row = rows.firstIndex { $0.id == chosen }
    if side.selectedRow != row ?? -1 { side.selectRowIndexes(row.map { [$0] } ?? [], byExtendingSelection: false) }
  }

  private func showCards() {
    let row = rows.first { $0.id == chosen }, folder = row?.folder, place = shownFolder
    let names = folder.map(store.sites) ?? [row?.site].compactMap { $0 }.filter { !$0.isEmpty }
    let new = names.map { site in
      let items = (place.map(store.items(in:)) ?? store.items).filter { $0.site == site }
      return Section(folder: folder?.name, site: site, items: items, folders: items.map { store.folders(of: $0).filter { $0.id != folder?.id && $0.id != row?.inside }.map(\.name).joined(separator: ", ") })
    }
    if new != sections {
      let selected = item(at: grid.selectionIndexPaths.first)?.id
      sections = new
      grid.reloadData()
      if let place = path(of: selected) { grid.selectItems(at: [place], scrollPosition: []) }
    }
    empty.isHidden = !new.allSatisfy(\.items.isEmpty)
    let how = "Open a page there and click the plus beside the address, or press ⌘D."
    empty.stringValue = if let folder, new.isEmpty { "“\(folder.name)” is empty. When you save a page, tick this folder. For a page that is saved already, choose Folders in its menu." }
      else if row?.isHeading == true { "Click All Sites on the left to see the pages you saved." }
      else if new.count == 1 { "Nothing saved from \(new[0].site) yet. \(how)" }
      else { "Your saved links will be here, sorted by site. To save a page, click the plus beside the address, or press ⌘D." }
    needsLayout = true
  }

  /// The one whose pages are on the right, all or those of one site.
  private var shownFolder: PageFolder? {
    let row = rows.first { $0.id == chosen }
    return row?.folder ?? store.folders.first { $0.id == row?.inside }
  }

  @objc private func showProgress() { for card in cards { card.showProgress() } }
  private var cards: [Card] { grid.visibleItems().compactMap { ($0 as? CardItem)?.card } }

  func toggleSites() {
    showsSites.toggle()
    if showsSites, chosen == Row().id { chosen = store.sites.first } else if !showsSites, let now = chosen, store.has(now) { chosen = nil }
    rows = [] // Draws the heading again
    show()
  }

  func choose(_ id: String) {
    closePlayer()
    chosen = id
    store.last = id
    show()
    if let row = rows.firstIndex(where: { $0.id == id }) { side.scrollRowToVisible(row) }
    grid.scroll(.zero)
  }

  private func path(of id: String?) -> IndexPath? {
    for (index, section) in sections.enumerated() { if let place = section.items.firstIndex(where: { $0.id == id }) { return IndexPath(item: place, section: index) } }
    return nil
  }
  private func item(at path: IndexPath?) -> CollectionItem? {
    guard let path, sections.indices.contains(path.section), sections[path.section].items.indices.contains(path.item) else { return nil }
    return sections[path.section].items[path.item]
  }

  // MARK: Player

  func play(_ video: SavedVideo) {
    closePlayer()
    let page = VideoPlayerPage(video)
    page.onBack = { [weak self] in self?.goBack() }
    page.onSound = { [weak self] in self?.browser?.update() }
    page.onFront = { [weak self] in if let self { browser?.bringToFront(self) } } // The floating video went back to its tab
    page.frame = bounds
    addSubview(page)
    player = page
    for view in [scroll] + sideParts { view.isHidden = true } // So the keyboard can't get to what is behind the player
    window?.makeFirstResponder(page.target)
    page.start()
    browser?.update()
  }

  private func closePlayer() {
    guard let player else { return }
    player.stop()
    player.removeFromSuperview()
    self.player = nil
    for card in cards { card.showPlace() }
    for view in [scroll] + sideParts { view.isHidden = false }
    if !isHidden { window?.makeFirstResponder(grid) } // Not from a tab at the back
    browser?.update()
  }

  /// From the player to the cards.
  func goBack() { closePlayer() }
  func stop() { player?.stop() }
  var hasSound: Bool { player?.hasSound == true }

  // MARK: One card

  /// Plays what is saved, and else opens the page.
  func open(_ item: CollectionItem, asPage: Bool = false) {
    if let video = item.video, !asPage || item.link == nil { play(video) } else { openPage(item) }
  }

  /// In a new tab, so the cards stay.
  private func openPage(_ item: CollectionItem) {
    guard let url = item.link?.address else { return }
    browser?.newTab(nil)
    browser?.open(url)
  }

  func download(_ item: CollectionItem, under view: NSView) {
    guard let link = item.link, let browser else { return }
    browser.openPanel(for: store.download(link, in: browser, picks: item.video == nil), of: item, under: view)
  }

  func stopDownload(_ item: CollectionItem) { item.link.flatMap { store.downloads[$0.id] }?.stop() }

  func delete(_ item: CollectionItem) { browser?.showNote("Deleted", undo: store.delete([item])) }

  private func takeOut(_ items: [CollectionItem], of folder: PageFolder) { browser?.showNote("Removed from “\(folder.name)”", undo: store.take(items, outOf: folder.id)) }

  func menu(for item: CollectionItem, _ card: Card) -> NSMenu {
    let menu = NSMenu()
    let isBusy = item.link.flatMap { store.downloads[$0.id] }?.isRunning == true
    if let video = item.video { menu.addItem(ActionItem("Play") { [weak self] in self?.play(video) }) }
    if let link = item.link {
      menu.addItem(ActionItem("Open in New Tab") { [weak self] in self?.openPage(item) })
      menu.addItem(ActionItem("Copy Link") { [weak self] in
        self?.browser?.clipboard.clearContents()
        self?.browser?.clipboard.setString(link.address.absoluteString, forType: .string)
      })
      if link.hasVideo, !isBusy { menu.addItem(ActionItem(item.video == nil ? "Download…" : "Replace Quality…") { [weak self, weak card] in if let card { self?.download(item, under: card.dots) } }) }
    }
    if let video = item.video { menu.addItem(ActionItem("Show in Finder") { VideoLibrary.showInFinder(video) }) }
    menu.addItem(ActionItem("Folders…") { [weak self, weak card] in if let card { self?.browser?.openPicker(for: item, under: card.dots) } })
    menu.addItem(.separator())
    if let folder = shownFolder { menu.addItem(ActionItem("Remove from “\(folder.name)”") { [weak self] in self?.takeOut([item], of: folder) }) }
    if item.video != nil, item.link != nil {
      menu.addItem(ActionItem("Delete Video, Keep Link") { [weak self] in if let self { browser?.showNote("Video deleted", undo: store.deleteVideo(item)) } })
    }
    menu.addItem(ActionItem("Delete") { [weak self] in self?.delete(item) })
    return menu
  }

  // MARK: Folders and sites

  /// Asks for the name first. Nothing is made before that.
  func addFolder(with items: [CollectionItem] = []) {
    guard let window, window.attachedSheet == nil else { return }
    let (alert, field) = folderAlert()
    alert.beginSheetModal(for: window) { [weak self] in if $0 == .alertFirstButtonReturn { self?.addFolder(named: field.stringValue, with: items) } }
  }

  func folderAlert() -> (NSAlert, NSTextField) {
    let alert = NSAlert(), field = NameField(frame: NSRect(x: 0, y: 0, width: 230, height: 24))
    alert.messageText = "New Folder"
    alert.informativeText = "What should it be called?"
    field.placeholderString = "Name"
    field.setAccessibilityLabel("Name of the folder")
    alert.accessoryView = field
    field.button = alert.addButton(withTitle: "Create")
    alert.addButton(withTitle: "Cancel")
    alert.window.initialFirstResponder = field
    return (alert, field)
  }

  /// One that has this name already is used instead.
  func addFolder(named name: String, with items: [CollectionItem]) {
    let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !name.isEmpty else { return }
    if let old = store.folders.first(where: { $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame }) {
      if items.isEmpty { browser?.showNote("You already have “\(old.name)”") } else { store.put(items, in: old.id) }
      choose(old.id)
    } else {
      choose(store.addFolder(name, with: items))
    }
  }

  /// Its name can be typed at once.
  func rename(_ id: String) {
    guard let row = rows.firstIndex(where: { $0.id == id }) else { return }
    side.scrollRowToVisible(row)
    guard let cell = side.view(atColumn: 0, row: row, makeIfNecessary: true) as? SideCell else { return }
    renaming = id
    cell.isRenaming = true
    cell.name.isEditable = true
    cell.name.delegate = self
    window?.makeFirstResponder(cell.name)
    let editor = cell.name.currentEditor() as? NSTextView // Its own background would lie over the field
    editor?.drawsBackground = false
    (editor?.superview as? NSClipView)?.drawsBackground = false
  }

  func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
    guard selector == #selector(cancelOperation) else { return false }
    control.abortEditing()
    endRenaming(nil)
    return true
  }

  func controlTextDidEndEditing(_ notification: Notification) { endRenaming((notification.object as? NSTextField)?.stringValue) }

  private func endRenaming(_ name: String?) {
    guard let id = renaming else { return }
    renaming = nil
    if let name { store.rename(id, to: name) }
    rows = [] // Also takes away the field
    show()
    if window?.firstResponder === window { window?.makeFirstResponder(side) }
  }

  func menu(for row: Row) -> NSMenu {
    let menu = NSMenu()
    if let folder = row.folder {
      menu.items = [
        ActionItem("Add Site…") { [weak self] in self?.askForSite(folder.id) },
        ActionItem("Rename") { [weak self] in self?.rename(folder.id) },
        .separator(),
        ActionItem("Delete Folder") { [weak self] in if let self { browser?.showNote("Folder deleted. Its pages are still saved", undo: store.deleteFolder(folder.id)) } },
      ]
    } else {
      let site = row.site, folder = store.folders.first { $0.id == row.inside }
      let add = NSMenuItem(title: "Add to Folder", action: nil, keyEquivalent: "")
      add.submenu = folderMenu(for: folder.map(store.items(in:))?.filter { $0.site == site } ?? store.items(of: site))
      menu.items = [ActionItem("Open Site") { [weak self] in if let url = Collections.home(of: site) { self?.browser?.open(url) } }, add, .separator()]
      if let folder {
        menu.addItem(ActionItem("Remove from “\(folder.name)”") { [weak self] in if let self { takeOut(store.items(in: folder).filter { $0.site == site }, of: folder) } })
      } else {
        menu.addItem(ActionItem("Delete Collection…") { [weak self] in self?.askToDelete(site) })
      }
    }
    return menu
  }

  /// A tick is for a folder that has all of them, a line for one that has some.
  private func folderMenu(for items: [CollectionItem]) -> NSMenu {
    let menu = NSMenu()
    for folder in store.folders {
      let count = items.filter(folder.has).count, hasAll = count == items.count && count > 0
      let line = ActionItem(folder.name) { [weak self] in if hasAll { self?.takeOut(items, of: folder) } else { self?.store.put(items, in: folder.id) } }
      line.state = hasAll ? .on : count > 0 ? .mixed : .off
      menu.addItem(line)
    }
    if !menu.items.isEmpty { menu.addItem(.separator()) }
    menu.addItem(ActionItem("New Folder…") { [weak self] in self?.addFolder(with: items) })
    return menu
  }

  /// False if that is not an address.
  @discardableResult func addSite(_ text: String, to folder: String) -> Bool {
    guard let url = Browser.url(from: text.trimmingCharacters(in: .whitespaces)), VideoDownload.isWeb(url), url.host?.contains(".") == true || url.host == "localhost" else { return false }
    let link = store.item(for: url)?.link ?? store.save(url, title: "", hasVideo: Collections.youTubeID(url) != nil)
    if let item = store.link(link.id) { store.put([item], in: folder) }
    choose(folder)
    return true
  }

  private func askForSite(_ folder: String) {
    guard let window else { return }
    let alert = NSAlert(), field = NSTextField(frame: NSRect(x: 0, y: 0, width: 230, height: 24))
    alert.messageText = "Add a site"
    alert.informativeText = "Its address is saved in this folder."
    field.placeholderString = "example.com"
    alert.accessoryView = field
    alert.addButton(withTitle: "Add")
    alert.addButton(withTitle: "Cancel")
    alert.window.initialFirstResponder = field
    alert.beginSheetModal(for: window) { [weak self] answer in
      guard answer == .alertFirstButtonReturn, let self else { return }
      if !addSite(field.stringValue, to: folder) { browser?.showNote("“\(field.stringValue)” is not a web address") }
    }
  }

  private func askToDelete(_ site: String) {
    let items = store.items(of: site), links = items.count, videos = items.filter { $0.video != nil }.count
    let delete = { [weak self] in if let self { browser?.showNote("Deleted", undo: store.deleteSite(site)) } }
    guard links > 0, let window else { return delete() }
    let alert = NSAlert()
    alert.messageText = "Delete the collection of \(site)?"
    alert.informativeText = "\(links) saved \(links == 1 ? "item" : "items") will be deleted." + (videos == 0 ? "" : " \(videos == 1 ? "1 video goes" : "\(videos) videos go") to the Trash.")
    alert.addButton(withTitle: "Delete").hasDestructiveAction = true
    alert.addButton(withTitle: "Cancel")
    alert.beginSheetModal(for: window) { if $0 == .alertFirstButtonReturn { delete() } }
  }

  // MARK: Keys

  private func pressedInGrid(_ event: NSEvent) -> Bool {
    let item = item(at: grid.selectionIndexPaths.first)
    switch event.keyCode {
    case 53: break
    case 36, 76, 49: if let item { open(item, asPage: event.modifierFlags.contains(.command)) }
    case 51, 117: if let item { if let folder = shownFolder { takeOut([item], of: folder) } else { delete(item) } } // As in Photos, only out of the folder that is open
    case 123...126 where item == nil:
      if let first = sections.firstIndex(where: { !$0.items.isEmpty }) { grid.selectItems(at: [IndexPath(item: 0, section: first)], scrollPosition: .nearestHorizontalEdge) }
    default: return false
    }
    return true
  }

  private func pressedInSide(_ event: NSEvent) -> Bool {
    let row = rows.indices.contains(side.selectedRow) ? rows[side.selectedRow] : nil, folder = row?.folder
    switch event.keyCode {
    case 53: break
    case 124 where row?.isHeading == true && !showsSites, 36 where row?.isHeading == true, 76 where row?.isHeading == true: toggleSites()
    case 123 where showsSites && folder == nil && row?.inside == nil: toggleSites()
    case 124 where folder?.isOpen == false: store.setOpen(folder!.id, true)
    case 123 where folder?.isOpen == true: store.setOpen(folder!.id, false)
    case 124, 36, 76: window?.makeFirstResponder(grid) // Right, or Return
    default: return false
    }
    return true
  }

  // MARK: The list

  func numberOfRows(in table: NSTableView) -> Int { rows.count }
  func tableView(_ table: NSTableView, rowViewForRow row: Int) -> NSTableRowView? { SideRow() }

  func tableView(_ table: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
    let row = rows[row]
    if row.isHeading { return SideHeading(isOpen: showsSites) { [weak self] in self?.toggleSites() } }
    return SideCell(row, menu: { [weak self] in self?.menu(for: row) ?? NSMenu() }, onFold: { [weak self] in if let folder = row.folder { self?.store.setOpen(folder.id, !folder.isOpen) } })
  }

  func tableViewSelectionDidChange(_ notification: Notification) {
    guard rows.indices.contains(side.selectedRow), rows[side.selectedRow].id != chosen else { return }
    chosen = rows[side.selectedRow].id
    store.last = chosen
    showCards()
    grid.scroll(.zero)
  }

  func tableView(_ table: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
    guard rows[row].folder == nil, !rows[row].isHeading else { return nil }
    let item = NSPasteboardItem()
    item.setString(rows[row].id, forType: CollectionsView.dragged)
    return item
  }

  /// The folder that a site dropped on this row is added to.
  func folder(at row: Int) -> Int? {
    guard rows.indices.contains(row), rows[row].folder != nil || rows[row].inside != nil else { return nil }
    return rows[...row].lastIndex { $0.folder != nil }
  }

  func tableView(_ table: NSTableView, validateDrop info: NSDraggingInfo, proposedRow row: Int, proposedDropOperation operation: NSTableView.DropOperation) -> NSDragOperation {
    guard info.draggingSource as? NSTableView === table, let row = folder(at: table.row(at: table.convert(info.draggingLocation, from: nil))) else { return [] }
    table.setDropRow(row, dropOperation: .on)
    return .copy // It stays where it was too
  }

  func tableView(_ table: NSTableView, acceptDrop info: NSDraggingInfo, row: Int, dropOperation: NSTableView.DropOperation) -> Bool {
    guard let id = info.draggingPasteboard.string(forType: CollectionsView.dragged), rows.indices.contains(row), let folder = rows[row].folder else { return false }
    return add(id, to: folder.id)
  }

  /// What a row of a site has, to one more folder.
  func add(_ row: String, to folder: String) -> Bool {
    guard let row = rows.first(where: { $0.id == row && $0.folder == nil && !$0.isHeading }) else { return false }
    let place = store.folders.first { $0.id == row.inside }
    store.put((place.map(store.items(in:)) ?? store.items).filter { $0.site == row.site }, in: folder)
    return true
  }

  // MARK: The cards

  func numberOfSections(in grid: NSCollectionView) -> Int { sections.count }
  func collectionView(_ grid: NSCollectionView, numberOfItemsInSection section: Int) -> Int { sections[section].items.count }

  func collectionView(_ grid: NSCollectionView, itemForRepresentedObjectAt path: IndexPath) -> NSCollectionViewItem {
    let item = grid.makeItem(withIdentifier: CollectionsView.cell, for: path)
    (item as? CardItem)?.card.show(sections[path.section].items[path.item], folders: sections[path.section].folders[path.item], in: self)
    return item
  }

  func collectionView(_ grid: NSCollectionView, viewForSupplementaryElementOfKind kind: String, at path: IndexPath) -> NSView {
    let view = grid.makeSupplementaryView(ofKind: kind, withIdentifier: CollectionsView.header, for: path)
    (view as? SiteHeader)?.show(sections[path.section], isFirst: path.section == 0)
    return view
  }

  func collectionView(_ grid: NSCollectionView, layout: NSCollectionViewLayout, referenceSizeForHeaderInSection section: Int) -> NSSize {
    NSSize(width: 0, height: 56 + (section == 0 && sections[section].folder != nil ? SiteHeader.titleHeight : 0))
  }
}

/// A menu item that knows what to do.
final class ActionItem: NSMenuItem {
  private let run: () -> Void
  init(_ title: String, _ run: @escaping () -> Void) {
    self.run = run
    super.init(title: title, action: #selector(clicked), keyEquivalent: "")
    target = self
  }
  required init(coder: NSCoder) { fatalError() }
  @objc private func clicked() { run() }
}

extension NSMenu {
  /// With their right edges in line.
  func open(under view: NSView) {
    update()
    popUp(positioning: nil, at: NSPoint(x: view.bounds.maxX - size.width, y: view.isFlipped ? view.bounds.maxY + Style.gap / 2 : -Style.gap / 2), in: view)
  }
}

@MainActor private func siteIcon(_ site: String) -> NSImage? { SiteIcon.known(for: URL(string: "https://\(site)")) }

// MARK: - The parts of the list

/// Lights up under the mouse, and stays lit when it is chosen.
private final class SideRow: NSTableRowView {
  private var hovered = false {
    didSet {
      needsDisplay = true
      (subviews.first { $0 is SideCell } as? SideCell)?.isHovered = hovered
    }
  }

  init() {
    super.init(frame: .zero)
    addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self))
  }
  required init?(coder: NSCoder) { fatalError() }

  override func mouseEntered(with event: NSEvent) { hovered = subviews.contains { $0 is SideCell } }
  override func mouseExited(with event: NSEvent) { hovered = false }
  override var isSelected: Bool { didSet { needsDisplay = true } }
  private var shape: NSBezierPath { NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: Style.radius, yRadius: Style.radius) }

  override func drawBackground(in dirtyRect: NSRect) {
    guard hovered || isSelected else { return }
    (isSelected ? Style.chosen : Style.hover).setFill()
    shape.fill()
  }
  override func drawSelection(in dirtyRect: NSRect) {}
  override func drawDraggingDestinationFeedback(in dirtyRect: NSRect) {
    Style.accent.setStroke()
    let shape = shape
    shape.lineWidth = 2
    shape.stroke()
  }
}

/// Above the sites. The whole row is a button that shows or hides them.
private final class SideHeading: BarView {
  private let button: PanelButton
  private let arrow = NSImageView(), name = NSTextField(labelWithString: "All Sites")
  init(isOpen: Bool, onFold: @escaping () -> Void) {
    button = PanelButton(isOpen ? "chevron.down" : "chevron.right", isOpen ? "Hide All Sites" : "Show All Sites", size: 9, onFold)
    super.init()
    arrow.image = button.image // Drawn apart, in line with the arrows of the folders
    arrow.contentTintColor = Style.dim
    button.imagePosition = .noImage
    button.title = ""
    name.font = .systemFont(ofSize: 11, weight: .semibold)
    name.textColor = Style.dim
    [button, arrow, name].forEach(addSubview)
  }
  required init?(coder: NSCoder) { fatalError() }
  override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : button }
  override func layout() {
    super.layout()
    button.frame = bounds.insetBy(dx: 1, dy: 1)
    arrow.frame = NSRect(x: Style.gap - 4, y: (bounds.height - 24) / 2, width: 24, height: 24)
    let size = name.intrinsicContentSize
    name.frame = NSRect(x: Style.gap + 16 + Style.gap / 2, y: (bounds.height - size.height) / 2, width: ceil(size.width) + 4, height: size.height)
  }
}

/// Its button can be clicked once there is a name.
private final class NameField: NSTextField {
  weak var button: NSButton? { didSet { check() } }
  override func textDidChange(_ notification: Notification) {
    super.textDidChange(notification)
    check()
  }
  private func check() { button?.isEnabled = !stringValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
}

/// A filled button as wide as the list.
private final class NewFolderButton: BarView {
  let button: PanelButton
  init(_ onClick: @escaping () -> Void) {
    button = PanelButton("folder", "New Folder", size: 13, onClick)
    super.init(Style.raised) // The button itself only lights up
    layer?.cornerRadius = Style.radius
    button.imagePosition = .imageLeading
    button.imageHugsTitle = true
    button.attributedTitle = NSAttributedString(string: " New Folder", attributes: [.font: NSFont.systemFont(ofSize: 13, weight: .medium), .foregroundColor: Style.text])
    button.contentTintColor = Style.text
    button.toolTip = nil // It would only say the same
    addSubview(button)
  }
  required init?(coder: NSCoder) { fatalError() }
  override func layout() {
    super.layout()
    button.frame = bounds
  }
}

private final class SideCell: BarView {
  private let row: CollectionsView.Row
  private let makeMenu: () -> NSMenu
  private var fold: PanelButton?, dots: PanelButton!
  private let icon = NSImageView()
  let name: NSTextField
  private let count = NSTextField(labelWithString: "")
  private let field = BarView(Style.page) // Behind the name while it is typed
  var isHovered = false { didSet { showEnd() } }
  var isRenaming = false { didSet { field.isHidden = !isRenaming; showEnd() } }
  private func showEnd() {
    dots.isHidden = !isHovered || isRenaming
    count.isHidden = isHovered || isRenaming
  }

  init(_ row: CollectionsView.Row, menu: @escaping () -> NSMenu, onFold: @escaping () -> Void) {
    self.row = row
    makeMenu = menu
    name = NSTextField(labelWithString: row.folder?.name ?? row.site)
    super.init()
    if let folder = row.folder {
      fold = PanelButton(folder.isOpen ? "chevron.down" : "chevron.right", folder.isOpen ? "Close Folder" : "Open Folder", size: 9, onFold)
      fold?.contentTintColor = Style.dim
      icon.image = NSImage(systemSymbolName: "folder", accessibilityDescription: nil)
    } else {
      icon.image = siteIcon(row.site)
    }
    count.stringValue = "\(row.count)"
    dots = PanelButton("ellipsis", "More", size: 13) { [weak self] in if let self { makeMenu().open(under: dots) } }
    dots.image = OpenerButton.dots(2.5)
    dots.isHidden = true
    icon.contentTintColor = Style.dim
    icon.imageScaling = .scaleProportionallyDown
    name.font = .systemFont(ofSize: 13, weight: row.folder == nil ? .regular : .semibold)
    name.textColor = Style.text
    name.lineBreakMode = .byTruncatingTail
    name.focusRingType = .none
    count.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
    count.textColor = Style.dim
    toolTip = name.stringValue
    field.border = Style.border
    field.layer?.borderWidth = 1
    field.layer?.cornerRadius = 6
    field.isHidden = true
    ([field, icon, name, count, dots] + [fold].compactMap { $0 }).forEach(addSubview)
  }
  required init?(coder: NSCoder) { fatalError() }

  override func menu(for event: NSEvent) -> NSMenu? { makeMenu() }

  override func layout() {
    super.layout()
    var x = Style.gap
    if let fold { // As wide as an icon, so names line up
      fold.frame = NSRect(x: x - 4, y: (bounds.height - 24) / 2, width: 24, height: 24)
      x += 16 + Style.gap / 2
    } else if row.inside != nil {
      x += 16 + Style.gap / 2
    }
    icon.frame = NSRect(x: x, y: (bounds.height - 16) / 2, width: 16, height: 16)
    dots.frame.origin = NSPoint(x: bounds.width - Style.control - 2, y: (bounds.height - Style.control) / 2)
    let size = count.intrinsicContentSize, width = ceil(size.width) + 4
    count.frame = NSRect(x: bounds.width - Style.gap - width, y: (bounds.height - size.height) / 2, width: width, height: size.height)
    let height = name.intrinsicContentSize.height, left = icon.frame.maxX + Style.gap
    name.frame = NSRect(x: left, y: (bounds.height - height) / 2, width: max(0, dots.frame.minX - left), height: height)
    field.frame = NSRect(x: left - 4, y: 4, width: max(0, bounds.width - 6 - left + 4), height: bounds.height - 8)
  }
}

// MARK: - The parts of the grid

private final class CardGrid: NSCollectionView {
  var onKey: (NSEvent) -> Bool = { _ in false }
  override func keyDown(with event: NSEvent) { if !onKey(event) { super.keyDown(with: event) } }
}

/// The site above its cards, and the chosen folder above the first one.
private final class SiteHeader: NSView, NSCollectionViewElement {
  static let titleHeight: CGFloat = 36
  private let title = NSTextField(labelWithString: "")
  private let icon = NSImageView(), name = NSTextField(labelWithString: ""), count = NSTextField(labelWithString: "")
  override var isFlipped: Bool { true }

  override init(frame: NSRect) {
    super.init(frame: frame)
    title.font = .systemFont(ofSize: 20, weight: .bold)
    title.textColor = Style.text
    title.lineBreakMode = .byTruncatingTail
    name.textColor = Style.text
    name.lineBreakMode = .byTruncatingMiddle
    count.font = .monospacedDigitSystemFont(ofSize: 13, weight: .regular)
    count.textColor = Style.dim
    icon.contentTintColor = Style.dim
    icon.imageScaling = .scaleProportionallyUpOrDown
    [title, icon, name, count].forEach(addSubview)
  }
  required init?(coder: NSCoder) { fatalError() }

  func show(_ section: CollectionsView.Section, isFirst: Bool) {
    title.stringValue = section.folder ?? ""
    title.isHidden = !isFirst || section.folder == nil
    name.font = .systemFont(ofSize: section.folder == nil ? 18 : 14, weight: .semibold)
    icon.image = siteIcon(section.site)
    name.stringValue = section.site
    count.stringValue = "\(section.items.count)"
    needsLayout = true
  }

  override func layout() {
    super.layout()
    let left = 3 * Style.gap, top: CGFloat = 32, middle = title.isHidden ? top : top + SiteHeader.titleHeight
    let high = title.intrinsicContentSize.height
    title.frame = NSRect(x: left - 2, y: top - high / 2, width: max(0, bounds.width - 2 * left), height: high)
    icon.frame = NSRect(x: left, y: middle - 10, width: 20, height: 20)
    let size = name.intrinsicContentSize, small = count.intrinsicContentSize, end = ceil(small.width) + 4
    let width = min(ceil(size.width) + 4, max(0, bounds.width - 2 * left - 28 - end - Style.gap))
    name.frame = NSRect(x: icon.frame.maxX + Style.gap, y: middle - size.height / 2, width: width, height: size.height)
    count.frame = NSRect(x: name.frame.maxX + Style.gap / 2, y: middle - small.height / 2 + 1, width: end, height: small.height)
  }
}

private final class CardItem: NSCollectionViewItem {
  let card = Card()
  override func loadView() { view = card }
  override var isSelected: Bool { didSet { card.isChosen = isSelected } }
}

/// Small text or a symbol on a picture.
private final class Badge: BarView {
  private let label = NSTextField(labelWithString: ""), icon = NSImageView()

  init() {
    super.init(NSColor(white: 0, alpha: 0.7))
    layer?.cornerRadius = 4
    label.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
    label.textColor = .white
    label.alignment = .center
    icon.contentTintColor = .white
    icon.symbolConfiguration = .init(pointSize: 10, weight: .semibold)
    icon.image = NSImage(systemSymbolName: "link", accessibilityDescription: nil)
    [label, icon].forEach(addSubview)
  }
  required init?(coder: NSCoder) { fatalError() }

  func set(_ text: String, isLink: Bool = false) {
    label.stringValue = text
    icon.isHidden = !isLink
    isHidden = text.isEmpty && !isLink
    let size = label.intrinsicContentSize
    frame.size = NSSize(width: isLink ? 24 : ceil(size.width) + 10, height: 18)
    label.frame = NSRect(x: 0, y: (18 - size.height) / 2, width: frame.width, height: size.height)
    icon.frame = bounds
  }
}

/// The light button on the picture of a video that isn't downloaded.
private final class Pill: NSButton {
  init(_ target: AnyObject, _ action: Selector) {
    super.init(frame: NSRect(x: 0, y: 0, width: 98, height: 26))
    isBordered = false
    wantsLayer = true
    layer?.cornerRadius = 13
    layer?.backgroundColor = NSColor(white: 1, alpha: 0.92).cgColor
    image = NSImage(systemSymbolName: "arrow.down.to.line", accessibilityDescription: nil)?.withSymbolConfiguration(.init(pointSize: 11, weight: .semibold))
    imagePosition = .imageLeading
    imageHugsTitle = true
    contentTintColor = .black
    attributedTitle = NSAttributedString(string: " Download", attributes: [.font: NSFont.systemFont(ofSize: 12, weight: .semibold), .foregroundColor: NSColor.black])
    self.target = target
    self.action = action
    setAccessibilityLabel("Download")
  }
  required init?(coder: NSCoder) { fatalError() }
  override var mouseDownCanMoveWindow: Bool { false }
}

/// One link or video: its picture, its name, and what can be done with it.
final class Card: BarView {
  private static let radius: CGFloat = 10, textHeight: CGFloat = 64
  private weak var owner: CollectionsView?
  private(set) var item: CollectionItem?
  private let back = BarView(Style.raised)
  private let picture = NSImageView()
  private let left = Badge(), right = Badge()
  private var pill: Pill!
  private let place = BarView(NSColor(white: 0, alpha: 0.55)), played = BarView(Style.accent) // How far it was played
  private let shade = BarView(NSColor(white: 0, alpha: 0.6)), progressText = NSTextField(labelWithString: ""), bar = ProgressLine()
  private var stop: PanelButton!
  private let name = NSTextField(wrappingLabelWithString: ""), about = NSTextField(labelWithString: "")
  private(set) var dots: OpenerButton!
  private var hovered = false { didSet { showState() } }
  var isChosen = false { didSet { showState() } }

  static func height(for width: CGFloat) -> CGFloat { (width * 9 / 16).rounded() + textHeight }

  init() {
    super.init()
    back.layer?.cornerRadius = Card.radius
    back.layer?.masksToBounds = true
    name.font = .systemFont(ofSize: 13, weight: .medium)
    name.textColor = Style.text
    name.maximumNumberOfLines = 2
    name.isSelectable = false
    name.cell?.truncatesLastVisibleLine = true
    about.font = .systemFont(ofSize: 12)
    about.textColor = Style.dim
    picture.contentTintColor = Style.dim
    picture.symbolConfiguration = .init(pointSize: 32, weight: .regular)
    pill = Pill(self, #selector(download))
    dots = OpenerButton("ellipsis", "More", self, #selector(openMenu)) // Stays lit while its menu is open
    dots.image = OpenerButton.dots(2.5)
    dots.contentTintColor = Style.dim
    dots.setAccessibilityLabel("More")
    stop = PanelButton("xmark", "Stop Download", size: 11) { [weak self] in if let self, let item { owner?.stopDownload(item) } }
    stop.contentTintColor = .white
    progressText.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
    progressText.textColor = .white
    place.addSubview(played)
    shade.appearance = Style.night // It is over a picture
    [progressText, stop, bar].forEach(shade.addSubview)
    [picture, left, right, pill, place, shade].forEach(back.addSubview)
    [back, name, about, dots].forEach(addSubview)
    clipsToBounds = true // Or the mouse is over it anywhere in the window
    addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self))
    setAccessibilityElement(true)
    setAccessibilityRole(.group)
  }
  required init?(coder: NSCoder) { fatalError() }

  func show(_ item: CollectionItem, folders: String, in owner: CollectionsView) {
    self.item = item
    self.owner = owner
    hovered = false
    name.stringValue = item.title
    about.stringValue = (item.video.map { sizeText($0.size) } ?? "Link") + (folders.isEmpty ? "" : " · " + folders)
    about.lineBreakMode = .byTruncatingTail
    toolTip = item.title + (folders.isEmpty ? "" : "\nIn " + folders)
    let kind = item.video.map { $0.isSound ? "Sound" : $0.quality } ?? ""
    setAccessibilityLabel([item.title, kind, about.stringValue].filter { !$0.isEmpty }.joined(separator: ", "))
    set(Collections.shared.knownPicture(of: item))
    let length = VideoLibrary.Look(seconds: item.link?.seconds ?? 0).length
    left.set(item.video == nil ? length : kind, isLink: item.link?.hasVideo == false && item.video == nil)
    right.set("")
    pill.isHidden = item.video != nil || item.link?.hasVideo != true
    showPlace()
    showProgress()
    Task { [weak self] in
      let image = await Collections.shared.picture(of: item)
      if let self, self.item == item, let image { set(image) } // It may stand for another one by now
      guard let video = item.video else { return }
      let look = await VideoLibrary.look(at: video)
      guard let self, self.item == item else { return }
      right.set(look.length)
      needsLayout = true
    }
    needsLayout = true
  }

  private func set(_ image: NSImage?) {
    picture.imageScaling = image == nil ? .scaleProportionallyDown : .scaleAxesIndependently // Made in this shape
    if let image { picture.image = image }
    else if let video = item?.video { picture.image = NSImage(systemSymbolName: video.isSound ? "music.note" : "play.rectangle", accessibilityDescription: nil) }
    else {
      let icon = siteIcon(item?.site ?? "")?.copy() as? NSImage
      icon?.size = NSSize(width: 32, height: 32)
      picture.image = icon
    }
  }

  func showPlace() {
    let part = item?.video.map(VideoPlaces.part) ?? 0
    place.isHidden = part == 0
    played.frame = NSRect(x: 0, y: 0, width: (back.bounds.width * part).rounded(), height: 3)
  }

  func showProgress() {
    let download = item?.link.flatMap { Collections.shared.downloads[$0.id] }
    var text: String?
    if case .saving(_, let progress) = download?.state {
      text = VideoPanel.text(progress, download?.timeLeft ?? "")
      bar.progress = progress
    } else if case .finishing = download?.state {
      text = "Finishing…"
      bar.progress = 1
    }
    shade.isHidden = text == nil
    progressText.stringValue = text ?? ""
    let isBusy = text != nil
    for badge in [left, right] { badge.alphaValue = isBusy ? 0 : 1 }
    if item?.video == nil, item?.link?.hasVideo == true { pill.isHidden = isBusy }
  }

  private func showState() {
    back.layer?.borderWidth = isChosen ? 3 : hovered ? 2 : 0
    back.border = isChosen ? Style.accent : Style.edge
  }

  override func layout() {
    super.layout()
    back.frame = NSRect(x: 0, y: 0, width: bounds.width, height: max(0, bounds.height - Card.textHeight))
    picture.frame = back.bounds
    place.frame = NSRect(x: 0, y: back.bounds.height - 3, width: back.bounds.width, height: 3)
    showPlace()
    let gap = Style.gap, low = back.bounds.height - gap
    left.frame.origin = NSPoint(x: gap, y: low - left.frame.height)
    right.frame.origin = NSPoint(x: back.bounds.width - gap - right.frame.width, y: low - right.frame.height)
    pill.frame.origin = NSPoint(x: back.bounds.width - gap - pill.frame.width, y: low - pill.frame.height)
    shade.frame = back.bounds
    let line = low - ProgressLine.height, height = progressText.intrinsicContentSize.height
    bar.frame = NSRect(x: 0, y: line, width: shade.bounds.width, height: ProgressLine.height)
    stop.frame.origin = NSPoint(x: shade.bounds.width - Style.control - gap / 2, y: line - Style.control)
    progressText.frame = NSRect(x: gap, y: line - Style.control / 2 - height / 2, width: max(0, stop.frame.minX - gap), height: height)
    dots.frame.origin = NSPoint(x: bounds.width - Style.control, y: back.frame.maxY + 2) // Whole, as the card cuts off what is past its edge. In line with the first line of the name
    let width = max(0, dots.frame.minX - 2)
    let size = name.cell!.cellSize(forBounds: NSRect(x: 0, y: 0, width: width, height: 1000))
    let lines = min(ceil(size.height), 32)
    name.frame = NSRect(x: -2, y: back.frame.maxY + gap, width: width + 2, height: lines)
    about.frame = NSRect(x: -2, y: name.frame.maxY + 2, width: width + 2, height: about.intrinsicContentSize.height)
  }

  // MARK: Clicks

  @objc private func download() { if let item { owner?.download(item, under: pill) } }
  @objc private func openMenu() { if let item { owner?.menu(for: item, self).open(under: dots) } }

  override var mouseDownCanMoveWindow: Bool { false }
  override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point).map { $0 is NSButton ? $0 : self } }
  override func mouseEntered(with event: NSEvent) { hovered = true }
  override func mouseExited(with event: NSEvent) { hovered = false }
  override func mouseDown(with event: NSEvent) {} // Opens when the mouse is let go
  override func mouseUp(with event: NSEvent) {
    if let item, bounds.contains(convert(event.locationInWindow, from: nil)) { owner?.open(item, asPage: event.modifierFlags.contains(.command)) }
  }
  override func accessibilityPerformPress() -> Bool {
    guard let item else { return false }
    owner?.open(item)
    return true
  }
  override func menu(for event: NSEvent) -> NSMenu? { item.flatMap { owner?.menu(for: $0, self) } }
}
