import AVFoundation
import AppKit
import CoreImage
import CryptoKit
import WebKit

/// A page that was saved. When its video was downloaded, it has a file too.
struct SavedLink: Codable, Equatable {
  var id = UUID().uuidString
  var address: URL
  var title: String
  var site: String // Such as youtube.com
  var date = Date()
  var hasVideo = false
  var seconds: Double? // How long the video is
  var file: String? // Its name in the folder of the site
  var picture: String? // The page's
  var marks: [String]? // What tells that picture from others, once it was looked for
  var isGeneric: Bool? // The picture is not only for this page
  var frame: String? // Of the video itself
}

/// Saved pages that belong together. A page can be in many folders. It is only a grouping: the files stay where they are.
struct PageFolder: Codable, Equatable {
  var id = UUID().uuidString
  var name: String
  var sites: [String] = [] // Before 0.1.36 it had whole sites. Empty since
  var items: Set<String>? = [] // By the ids of their cards. Missing in files from before
  var isOpen = true
  func has(_ item: CollectionItem) -> Bool { items?.contains(item.id) == true }
}

/// One card: a link, a saved file, or both.
struct CollectionItem: Equatable, Sendable {
  var link: SavedLink?
  var video: SavedVideo?
  var id: String { link?.id ?? video?.file.path ?? "" }
  var site: String { link?.site ?? video?.site ?? "" }
  var title: String { link?.title ?? video?.title ?? "" }
  var date: Date { link?.date ?? video?.date ?? .distantPast }
}

/// The saved links and their folders, in one private file on this Mac. The videos themselves are in VideoLibrary's folder.
@MainActor final class Collections {
  static var shared = Collections(in: History.shared.folder)
  static let changed = Notification.Name("CollectionsChanged"), progress = Notification.Name("CollectionsProgress")
  static var trash: (URL) throws -> URL? = { file in
    var place: NSURL?
    try FileManager.default.trashItem(at: file, resultingItemURL: &place)
    return place as URL?
  }

  private struct Kept: Codable {
    var folders: [PageFolder] = []
    var sites: [String] = [] // Without a folder, and maybe without a link
    var links: [SavedLink] = []
    var last: String? // The row that was looked at
  }

  private let folder: URL?
  private var kept = Kept()
  private(set) var items: [CollectionItem] = [] {
    didSet {
      byKey = Dictionary(items.compactMap { item in item.link.map { (Collections.key($0.address), item) } }) { first, _ in first }
      loose = Dictionary(items.compactMap { item in item.link == nil ? item.video.map { ("\($0.site)/\($0.title)", item) } : nil }) { first, _ in first }
    }
  }
  private var byKey: [String: CollectionItem] = [:]
  private var loose: [String: CollectionItem] = [:] // Files without a link, by their site and title
  private(set) var downloads: [String: VideoDownload] = [:] // Those that were started from a card, by its link

  init(in folder: URL?) {
    self.folder = folder
    if let file, let data = try? Data(contentsOf: file) {
      if let saved = try? JSONDecoder().decode(Kept.self, from: data) {
        kept = saved
      } else { // Not readable: keep it aside rather than write over it.
        try? FileManager.default.moveItem(at: file, to: file.deletingLastPathComponent().appendingPathComponent("collections-\(Int(Date().timeIntervalSince1970)).json"))
      }
    }
    items = find()
    if kept.folders.contains(where: { !$0.sites.isEmpty }) { sortIntoFolders() }
    dropPictures()
    let center = NotificationCenter.default
    center.addObserver(self, selector: #selector(refresh), name: VideoLibrary.changed, object: nil)
    center.addObserver(self, selector: #selector(refresh), name: NSApplication.didBecomeActiveNotification, object: nil) // Files may have changed in Finder
  }

  private var file: URL? { folder?.appendingPathComponent("collections.json") }

  private func write() { if let file, let data = try? JSONEncoder().encode(kept) { PrivateFile.write(data, to: file) } }

  /// Folders had whole sites before. What was saved from those is in the same folder now. Nobody is told: this runs while the app starts.
  private func sortIntoFolders() {
    for index in kept.folders.indices {
      for site in kept.folders[index].sites {
        var ids = items.filter { $0.site == site }.map(\.id)
        if ids.isEmpty, let home = Collections.home(of: site) { // It was added before anything was saved from it
          let link = SavedLink(address: home, title: site, site: site)
          kept.links.append(link)
          ids = [link.id]
        }
        kept.folders[index].items = (kept.folders[index].items ?? []).union(ids)
      }
      kept.folders[index].sites = []
    }
    write()
    items = find()
  }

  private func change(_ edit: (inout Kept) -> Void) {
    edit(&kept)
    write()
    items = find()
    tellChanged()
  }

  private func tellChanged() { NotificationCenter.default.post(name: Collections.changed, object: nil) }

  /// Looks at the files again.
  @objc func refresh() {
    let new = find()
    if new != items { items = new; tellChanged() }
  }

  /// The links with their files, and the files without a link. The latest first.
  private func find() -> [CollectionItem] {
    var files = Dictionary(VideoLibrary.all().map { ("\($0.site)/\($0.file.lastPathComponent)", $0) }) { first, _ in first }
    let links = kept.links.map { link in CollectionItem(link: link, video: link.file.flatMap { files.removeValue(forKey: "\(link.site)/\($0)") }) }
    return (links + files.values.map { CollectionItem(video: $0) }).sorted { $0.date == $1.date ? $0.id < $1.id : $0.date > $1.date }
  }

  // MARK: Folders and sites

  var folders: [PageFolder] { kept.folders }
  var last: String? {
    get { kept.last }
    set { if newValue != kept.last { kept.last = newValue; write() } }
  }

  private static func sorted(_ sites: some Sequence<String>) -> [String] { Set(sites).sorted { $0.localizedStandardCompare($1) == .orderedAscending } }
  /// All of them, sorted by name.
  var sites: [String] { Collections.sorted(items.map(\.site) + kept.sites) }
  /// Those that a folder has pages of.
  func sites(in folder: PageFolder) -> [String] { Collections.sorted(items(in: folder).map(\.site)) }
  func has(_ site: String) -> Bool { items.contains { $0.site == site } || kept.sites.contains(site) }
  func items(of site: String) -> [CollectionItem] { items.filter { $0.site == site } }
  func items(in folder: PageFolder) -> [CollectionItem] { items.filter(folder.has) }
  func folders(of item: CollectionItem) -> [PageFolder] { kept.folders.filter { $0.has(item) } }

  func addFolder(_ name: String, with items: [CollectionItem] = []) -> String {
    let new = PageFolder(name: String(name.prefix(100)), items: Set(items.map(\.id)))
    change { $0.folders.insert(new, at: 0) }
    return new.id
  }

  func rename(_ id: String, to name: String) {
    let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
    if !name.isEmpty { change(id) { $0.name = String(name.prefix(100)) } }
  }
  func setOpen(_ id: String, _ isOpen: Bool) { change(id) { $0.isOpen = isOpen } }
  private func change(_ id: String, _ edit: (inout PageFolder) -> Void) {
    change { kept in if let index = kept.folders.firstIndex(where: { $0.id == id }) { edit(&kept.folders[index]) } }
  }

  /// Its pages stay, also in their other folders. Returns what puts it back.
  @discardableResult func deleteFolder(_ id: String) -> () -> Void {
    guard let index = kept.folders.firstIndex(where: { $0.id == id }) else { return {} }
    let old = kept.folders[index]
    change { $0.folders.remove(at: index) }
    return { [weak self] in
      self?.change { kept in if !kept.folders.contains(where: { $0.id == id }) { kept.folders.insert(old, at: min(index, kept.folders.count)) } }
    }
  }

  /// Their other folders stay as they are.
  func put(_ items: [CollectionItem], in id: String) { change(id) { $0.items = ($0.items ?? []).union(items.map(\.id)) } }

  /// Only out of this folder. Returns what puts them back.
  @discardableResult func take(_ items: [CollectionItem], outOf id: String) -> () -> Void {
    let gone = Set(items.map(\.id)).intersection(folders.first { $0.id == id }?.items ?? [])
    change(id) { $0.items?.subtract(gone) }
    return { [weak self] in self?.change(id) { $0.items = ($0.items ?? []).union(gone) } }
  }

  /// Where a site begins.
  static func home(of site: String) -> URL? { URL(string: site == "youtube.com" ? "https://www.youtube.com/" : "https://\(site)/") }

  // MARK: Links

  /// The address without what only tells where someone came from.
  static func clean(_ url: URL) -> URL {
    guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: true) else { return url }
    parts.fragment = nil
    parts.user = nil
    parts.password = nil
    let isYouTube = youTubeID(url) != nil
    let left = (parts.percentEncodedQueryItems ?? []).filter { item in
      let name = item.name.lowercased()
      return isYouTube ? name == "v" : !name.hasPrefix("utm_") && !["fbclid", "gclid", "si", "igsh"].contains(name)
    }
    parts.percentEncodedQueryItems = left.isEmpty ? nil : left
    return parts.url ?? url
  }

  /// The same video has several addresses there.
  static func youTubeID(_ url: URL) -> String? {
    let host = SiteIcon.site(of: url.host), path = url.path.split(separator: "/").map(String.init)
    var id: String?
    if host == "youtu.be" { id = path.first }
    else if host == "youtube.com" || host.hasSuffix(".youtube.com") {
      if path == ["watch"] { id = URLComponents(url: url, resolvingAgainstBaseURL: true)?.queryItems?.first { $0.name == "v" }?.value }
      else if path.count == 2, ["shorts", "embed", "live"].contains(path[0]) { id = path[1] }
    }
    return id.flatMap { $0.range(of: "^[A-Za-z0-9_-]{6,20}$", options: .regularExpression) == nil ? nil : $0 }
  }

  /// The same for every address of one page.
  private static func key(_ url: URL) -> String {
    if let id = youTubeID(url) { return "youtube " + id }
    let url = clean(url), port = url.port.map { ":\($0)" } ?? ""
    let path = url.path(percentEncoded: true)
    return SiteIcon.site(of: url.host) + port + (path.hasSuffix("/") ? String(path.dropLast()) : path) + (url.query(percentEncoded: true).map { "?" + $0 } ?? "")
  }

  func item(for url: URL) -> CollectionItem? { byKey[Collections.key(url)] }

  /// A file that was saved before there were links, if its site and title are those of the page.
  private func looseItem(for url: URL, _ title: String) -> CollectionItem? {
    title.isEmpty ? nil : loose["\(VideoLibrary.site(of: url))/\(VideoChoice().fileName(title, "").dropLast())"]
  }

  /// The card of a page whose video is on this Mac. Only its sound doesn't count.
  func downloaded(_ url: URL, title: String) -> CollectionItem? {
    let item = item(for: url)
    return [item, item?.video == nil ? looseItem(for: url, title) : nil].lazy.compactMap { $0 }.first { $0.video?.isSound == false }
  }

  /// Saves a page once. What is known already stays, unless there is something newer.
  @discardableResult func save(_ url: URL, title: String, hasVideo: Bool, seconds: Double? = nil, file: String? = nil) -> SavedLink {
    let known = item(for: url)
    let title = String(String.UnicodeScalarView(title.unicodeScalars.filter { !$0.properties.isBidiControl })) // Those could turn it around
    let shown = title.isEmpty ? known?.title ?? Visit.shorten(Collections.clean(url).absoluteString) : title
    var link = known?.link ?? SavedLink(address: Collections.clean(url), title: shown, site: VideoLibrary.site(of: url))
    link.title = shown
    link.hasVideo = link.hasVideo || hasVideo || file != nil
    link.seconds = seconds ?? link.seconds
    if let file { link.file = file }
    else if known?.video == nil { // Its video may have been saved before there were links
      link.file = looseItem(for: url, shown)?.video?.file.lastPathComponent ?? link.file
    }
    // A file that had its own card until now brings its folders along.
    let loose = link.file.flatMap { file in items.first { $0.link == nil && $0.site == link.site && $0.video?.file.lastPathComponent == file }?.id }
    change { kept in
      if let index = kept.links.firstIndex(where: { $0.id == link.id }) { kept.links[index] = link } else { kept.links.append(link) }
      if let loose {
        for index in kept.folders.indices where kept.folders[index].items?.remove(loose) != nil { kept.folders[index].items?.insert(link.id) }
      }
    }
    return link
  }

  /// Removes them from everywhere, with their files. Returns what puts them back, also in their folders.
  func delete(_ gone: [CollectionItem]) -> () -> Void {
    let ids = Set(gone.compactMap(\.link?.id))
    for id in ids { downloads.removeValue(forKey: id)?.stop() }
    let back = putInTrash(gone.compactMap(\.video))
    let places = gone.map { item in (item, folders(of: item).map(\.id)) }
    change { kept in
      kept.links.removeAll { ids.contains($0.id) }
      for index in kept.folders.indices { kept.folders[index].items?.subtract(gone.map(\.id)) }
    }
    return { [weak self] in
      let names = back()
      self?.change { kept in
        for var link in gone.compactMap(\.link) where !kept.links.contains(where: { $0.id == link.id }) {
          if let file = link.file { link.file = names["\(link.site)/\(file)"] ?? file }
          kept.links.append(link)
        }
        for (item, folders) in places {
          var id = item.id
          if item.link == nil, let video = item.video, let name = names["\(video.site)/\(video.file.lastPathComponent)"] { id = video.file.deletingLastPathComponent().appendingPathComponent(name).path }
          for index in kept.folders.indices where folders.contains(kept.folders[index].id) { kept.folders[index].items = (kept.folders[index].items ?? []).union([id]) }
        }
      }
    }
  }

  /// Removes only the file.
  func deleteVideo(_ item: CollectionItem) -> () -> Void {
    let back = putInTrash([item.video].compactMap { $0 })
    refresh()
    return { [weak self] in
      let names = back()
      self?.change { kept in
        if let index = kept.links.firstIndex(where: { $0.id == item.link?.id }), let file = item.link?.file { kept.links[index].file = names["\(item.site)/\(file)"] ?? file }
      }
    }
  }

  /// Undo returns the names they have then, as another file may have taken one.
  private func putInTrash(_ videos: [SavedVideo]) -> () -> [String: String] {
    let moved = videos.compactMap { video in (try? Collections.trash(video.file)).flatMap { $0 }.map { (video, $0) } }
    return {
      var names: [String: String] = [:]
      for (video, place) in moved {
        let folder = video.file.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = Download.freeName(for: video.file.lastPathComponent, in: folder)
        if (try? FileManager.default.moveItem(at: place, to: file)) != nil { names["\(video.site)/\(video.file.lastPathComponent)"] = file.lastPathComponent }
      }
      return names
    }
  }

  /// Everything of one site, and the site itself.
  func deleteSite(_ site: String) -> () -> Void {
    let wasKept = kept.sites.contains(site), back = delete(items(of: site))
    change { $0.sites.removeAll { $0 == site } }
    return { [weak self] in
      back()
      if wasKept { self?.change { $0.sites.append(site) } }
    }
  }

  // MARK: Downloads

  /// Looks for the qualities of a link's video, or goes on with what it is doing already.
  func download(_ link: SavedLink, in browser: Browser, picks: Bool = false) -> VideoDownload {
    let download = downloads[link.id] ?? VideoDownload()
    downloads[link.id] = download
    download.browser = browser
    download.link = link.id
    download.onChange = { NotificationCenter.default.post(name: Collections.progress, object: nil) }
    if !download.isRunning { download.look(picks: picks) }
    return download
  }

  func link(_ id: String) -> CollectionItem? { items.first { $0.link?.id == id } }

  /// A finished video goes to the link of its page. When it was started from a card, the file it replaces goes to the Trash only now.
  func add(_ file: URL, from page: URL?, title: String, link id: String?) {
    let old = id.flatMap(link)
    guard id == nil || old != nil else { return VideoLibrary.tellChanged() } // The link was deleted meanwhile
    let new = VideoLibrary.video(at: file)
    if let url = old?.link?.address ?? page, id != nil || new?.isSound != true || item(for: url)?.video == nil { // Only the sound doesn't take the video's place
      let link = save(url, title: old?.title ?? title, hasVideo: true, file: file.lastPathComponent)
      Task {
        if Collections.youTubeID(link.address) != nil, link.marks == nil { await findPicture(for: link, images: []) }
        if let new, let image = await VideoLibrary.look(at: new).picture { keepFrame(image, for: link) } // So it is still there when only the link is left
      }
    }
    if let video = old?.video, video.file != file {
      if let new { VideoPlaces.move(from: video, to: new) }
      _ = try? Collections.trash(video.file)
      refresh()
    }
    VideoLibrary.tellChanged()
  }

  /// For a video that was downloaded as a file from a saved page. One that the link has already stays.
  func attach(_ file: URL, to page: URL) {
    guard let video = VideoLibrary.video(at: file), !video.isSound, let item = item(for: page), let link = item.link, item.video == nil, link.site == video.site else { return }
    save(link.address, title: link.title, hasVideo: true, file: file.lastPathComponent)
  }

  // MARK: Pictures

  private static let session: URLSession = {
    let settings = URLSessionConfiguration.ephemeral
    settings.httpShouldSetCookies = false
    settings.httpCookieAcceptPolicy = .never
    settings.urlCredentialStorage = nil
    return URLSession(configuration: settings)
  }()

  /// What the page says about its video or itself. Some sites change the page without changing this, so then it doesn't count.
  private struct About {
    var images: [URL] = [], icons: [String] = []
    var seconds: Double?
    var frame: CGImage?
  }

  private static func describe(_ page: WKWebView) async -> About {
    let find = """
      (() => {
        const read = (name) => document.querySelector(`meta[property="${name}"], meta[name="${name}"]`)?.content || ''
        const video = [...document.querySelectorAll('video')].sort((a, b) => b.clientWidth * b.clientHeight - a.clientWidth * a.clientHeight)[0]
        const own = read('og:url'), full = (link) => { try { return new URL(link, location.href).href } catch { return '' } }
        const isFresh = !own || new URL(full(own) || location.href).pathname === location.pathname
        const images = [isFresh ? read('og:image') || read('twitter:image') : '', video?.poster || ''].filter(Boolean).map(full)
        const icons = [...document.querySelectorAll('link[rel~="icon" i], link[rel^="apple-touch-icon" i]')].map((link) => link.href)
        let frame = '', area = []
        if (video?.readyState >= 2 && video.videoWidth) {
          try { // The picture itself. Not allowed when the video is from another site
            const canvas = document.createElement('canvas'), scale = Math.min(1, 800 / video.videoWidth)
            canvas.width = video.videoWidth * scale; canvas.height = video.videoHeight * scale
            const context = canvas.getContext('2d')
            context.drawImage(video, 0, 0, canvas.width, canvas.height)
            if (context.getImageData(0, 0, canvas.width, canvas.height).data.some((value, index) => index % 4 < 3 && value > 24)) frame = canvas.toDataURL('image/jpeg', 0.85)
          } catch {}
          if (!frame) {
            const box = video.getBoundingClientRect(), { left, top, width, height, right, bottom } = box
            const isInside = (one) => one === video || one && (({ left: l, top: t, right: r, bottom: b }) => l >= left - 2 && t >= top - 2 && r <= right + 2 && b <= bottom + 2)(one.getBoundingClientRect())
            const points = [[.5, .5], [.1, .1], [.9, .1], [.1, .9], [.9, .9]] // Nothing of the page may lie over it
            if (width >= 200 && left >= 0 && top >= 0 && right <= innerWidth && bottom <= innerHeight && points.every(([x, y]) => isInside(document.elementFromPoint(left + x * width, top + y * height)))) area = [left, top, width, height]
          }
        }
        return { images, icons, frame, area, seconds: Number.isFinite(video?.duration) ? video.duration : 0 }
      })()
      """
    guard let answer = try? await page.evaluateJavaScript(find, contentWorld: Describer.world) as? [String: Any] else { return About() }
    var about = About(images: (answer["images"] as? [String] ?? []).compactMap(URL.init), icons: answer["icons"] as? [String] ?? [])
    if let seconds = answer["seconds"] as? Double, seconds > 0 { about.seconds = seconds }
    if let text = answer["frame"] as? String, let comma = text.firstIndex(of: ","), let data = Data(base64Encoded: String(text[text.index(after: comma)...])) {
      about.frame = NSBitmapImageRep(data: data)?.cgImage
    } else if let area = answer["area"] as? [Double], area.count == 4 {
      let shot = WKSnapshotConfiguration(), zoom = page.pageZoom * page.magnification
      shot.rect = CGRect(x: area[0] * zoom, y: area[1] * zoom, width: area[2] * zoom, height: area[3] * zoom)
      shot.snapshotWidth = 800
      about.frame = try? await page.takeSnapshot(configuration: shot).cgImage(forProposedRect: nil, context: nil, hints: nil)
    }
    if let frame = about.frame, isBlack(frame) { about.frame = nil } // Protected, or not started
    return about
  }

  nonisolated static func isBlack(_ image: CGImage) -> Bool {
    guard let context = CGContext(data: nil, width: 16, height: 9, bitsPerComponent: 8, bytesPerRow: 16, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue), let data = context.data else { return false }
    context.draw(image, in: CGRect(x: 0, y: 0, width: 16, height: 9))
    return !UnsafeRawBufferPointer(start: data, count: 16 * 9).contains { $0 > 24 }
  }

  private var asked: Set<String> = [] // Once for each link while the app runs

  /// What the page says about a link that was just saved from it, or that has no picture of the page yet.
  func complete(_ link: SavedLink, from page: WKWebView) async {
    guard asked.insert(link.id).inserted else { return }
    let about = await Collections.describe(page)
    guard page.url.flatMap(item)?.link?.id == link.id else { asked.remove(link.id); return } // It went to another page meanwhile
    if link.hasVideo {
      if let seconds = about.seconds { change(link) { $0.seconds = seconds } }
      if let frame = about.frame, self.link(link.id)?.link?.frame == nil { keepFrame(frame, for: link) }
    }
    await findPicture(for: link, images: about.images, icons: about.icons)
  }

  private func change(_ link: SavedLink, _ edit: (inout SavedLink) -> Void) {
    guard self.link(link.id) != nil else { return }
    change { kept in if let index = kept.links.firstIndex(where: { $0.id == link.id }) { edit(&kept.links[index]) } }
  }

  private static func mark(_ data: Data) -> String { SHA256.hash(data: data).prefix(12).map { String(format: "%02x", $0) }.joined() }

  /// Whether another link of the site has the same picture. Then it says nothing about either, and both change.
  private func isShared(_ mark: String, _ link: SavedLink) -> Bool {
    let others = kept.links.filter { $0.id != link.id && $0.site == link.site && $0.marks?.contains(mark) == true }
    if others.contains(where: { $0.isGeneric != true }) {
      let ids = Set(others.map(\.id))
      change { kept in for index in kept.links.indices where ids.contains(kept.links[index].id) { kept.links[index].isGeneric = true } }
    }
    return !others.isEmpty
  }

  /// Asked for once. The first picture that is only about this page is the best. Any other is kept for when there is no frame.
  func findPicture(for link: SavedLink, images: [URL], icons: [String] = []) async {
    var images = images, spare: (Data, [String])?, hasFailed = false
    let isYouTube = Collections.youTubeID(link.address) != nil
    if let id = Collections.youTubeID(link.address) { images = ["hq720", "hqdefault"].compactMap { URL(string: "https://i.ytimg.com/vi/\(id)/\($0).jpg") } }
    for url in images where VideoDownload.isWeb(url) {
      let address = Collections.mark(Data(url.absoluteString.utf8))
      var isGeneric = ["ico", "svg"].contains(url.pathExtension.lowercased()) || icons.contains(url.absoluteString)
      if isGeneric, link.hasVideo { continue }
      if !isYouTube, isShared(address, link) { isGeneric = true }
      guard let (data, response) = try? await Collections.session.data(for: URLRequest(url: url, timeoutInterval: 15)) else { hasFailed = true; continue }
      guard data.count < 10_000_000, (response as? HTTPURLResponse)?.statusCode == 200, let (small, side) = Collections.small(data) else { continue }
      let marks = [address, Collections.mark(data)]
      if side < 200 || !isYouTube && isShared(marks[1], link) { isGeneric = true }
      if !isGeneric { return keep(small, marks, isGeneric: false, for: link) }
      if spare == nil { spare = (small, marks) }
    }
    if let spare { keep(spare.0, spare.1, isGeneric: true, for: link) } else if !hasFailed, !images.isEmpty || !isYouTube { change(link) { $0.marks = [] } }
  }

  private func keep(_ picture: Data, _ marks: [String], isGeneric: Bool, for link: SavedLink) {
    guard let name = write(picture, link.id + ".jpg", for: link) else { return }
    change(link) { ($0.picture, $0.marks, $0.isGeneric) = (name, marks, isGeneric ? true : nil) }
  }

  private func keepFrame(_ image: CGImage, for link: SavedLink) {
    guard !Collections.isBlack(image), let data = Collections.jpeg(image), let name = write(data, link.id + "-frame.jpg", for: link) else { return }
    change(link) { $0.frame = name }
  }

  private func write(_ picture: Data, _ name: String, for link: SavedLink) -> String? {
    guard let folder, self.link(link.id) != nil else { return nil }
    PrivateFile.write(picture, to: folder.appendingPathComponent("pictures").appendingPathComponent(name))
    pictures[name] = nil
    return name
  }

  /// Drawn anew, so nothing of the site's own file is kept.
  private static func small(_ data: Data) -> (Data, side: Int)? {
    let options = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: 800] as CFDictionary
    guard let source = CGImageSourceCreateWithData(data as CFData, nil), let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options), image.width > 16, let small = jpeg(image) else { return nil }
    return (small, max(image.width, image.height)) // Never larger than the site's own
  }
  private static func jpeg(_ image: CGImage) -> Data? { NSBitmapImageRep(cgImage: image).representation(using: .jpeg, properties: [.compressionFactor: 0.8]) }

  /// Those of links that were deleted.
  private func dropPictures() {
    guard let place = folder?.appendingPathComponent("pictures"), let names = try? FileManager.default.contentsOfDirectory(atPath: place.path) else { return }
    let used = Set(kept.links.flatMap { [$0.picture, $0.frame].compactMap { $0 } })
    for name in names where !used.contains(name) { try? FileManager.default.removeItem(at: place.appendingPathComponent(name)) }
  }

  private var pictures: [String: NSImage] = [:]
  private enum Source {
    case file(String), video(SavedVideo)
    var key: String {
      switch self {
      case .file(let name): name
      case .video(let video): "\(video.file.path) \(video.size)"
      }
    }
  }

  /// The page's own picture, then a frame of the video, then whatever there is.
  private func sources(of item: CollectionItem) -> [Source] {
    let link = item.link, page = link?.picture.map(Source.file), isGood = link?.marks?.isEmpty == false && link?.isGeneric != true
    let video = item.video.flatMap { $0.isSound ? nil : Source.video($0) }
    return [isGood ? page : nil, video, link?.frame.map(Source.file), page].compactMap { $0 }
  }
  func knownPicture(of item: CollectionItem) -> NSImage? { sources(of: item).first.flatMap { pictures[$0.key] } }

  /// Made to fill a card.
  func picture(of item: CollectionItem) async -> NSImage? {
    for source in sources(of: item) {
      if let known = pictures[source.key] { return known }
      var image: CGImage?
      switch source {
      case .video(let video): image = await VideoLibrary.look(at: video).picture
      case .file(let name):
        if let folder, let data = try? Data(contentsOf: folder.appendingPathComponent("pictures").appendingPathComponent(name)) { image = NSBitmapImageRep(data: data)?.cgImage }
      }
      guard let image, let card = await Task.detached(operation: { Collections.fill(image) }).value else { continue }
      if pictures.count > 300 { pictures = [:] }
      let made = NSImage(cgImage: card, size: NSSize(width: 480, height: 270))
      pictures[source.key] = made
      return made
    }
    return nil
  }

  /// 16:9. A tall picture is whole, over a dark and blurred one of itself.
  nonisolated static func fill(_ image: CGImage) -> CGImage? {
    let all = CGRect(x: 0, y: 0, width: 960, height: 540), width = CGFloat(image.width), height = CGFloat(image.height)
    guard width > 0, height > 0, let context = CGContext(data: nil, width: 960, height: 540, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
    func place(_ scale: CGFloat) -> CGRect { CGRect(x: all.midX - width * scale / 2, y: all.midY - height * scale / 2, width: width * scale, height: height * scale) }
    let most = max(all.width / width, all.height / height), least = min(all.width / width, all.height / height)
    context.interpolationQuality = .high
    if width / height < 1.3 {
      let soft = CIImage(cgImage: image).clampedToExtent().applyingGaussianBlur(sigma: Double(width) / 16)
      if let blurred = CIContext().createCGImage(soft, from: CGRect(x: 0, y: 0, width: width, height: height)) { context.draw(blurred, in: place(most)) }
      context.setFillColor(CGColor(gray: 0, alpha: 0.45))
      context.fill(all)
      context.draw(image, in: place(least))
    } else {
      context.draw(image, in: place(most))
    }
    return context.makeImage()
  }
}
