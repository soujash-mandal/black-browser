import AVFoundation
import AppKit
import CoreImage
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
  var picture: String?
}

/// Sites that belong together. It is only a grouping: the files stay where they are.
struct SiteFolder: Codable, Equatable {
  var id = UUID().uuidString
  var name: String
  var sites: [String] = []
  var isOpen = true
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
    var folders: [SiteFolder] = []
    var sites: [String] = [] // Without a folder, and maybe without a link
    var links: [SavedLink] = []
    var last: String? // The site or folder that was looked at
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
    dropPictures()
    let center = NotificationCenter.default
    center.addObserver(self, selector: #selector(refresh), name: VideoLibrary.changed, object: nil)
    center.addObserver(self, selector: #selector(refresh), name: NSApplication.didBecomeActiveNotification, object: nil) // Files may have changed in Finder
  }

  private var file: URL? { folder?.appendingPathComponent("collections.json") }

  private func write() { if let file, let data = try? JSONEncoder().encode(kept) { PrivateFile.write(data, to: file) } }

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

  var folders: [SiteFolder] { kept.folders }
  var last: String? {
    get { kept.last }
    set { if newValue != kept.last { kept.last = newValue; write() } }
  }

  /// All of them, sorted by name.
  var sites: [String] {
    Set(items.map(\.site) + kept.sites + kept.folders.flatMap(\.sites)).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
  }
  var looseSites: [String] { sites.filter { folder(of: $0) == nil } }
  func sites(in folder: SiteFolder) -> [String] { folder.sites.sorted { $0.localizedStandardCompare($1) == .orderedAscending } }
  func folder(of site: String) -> SiteFolder? { kept.folders.first { $0.sites.contains(site) } }
  func has(_ site: String) -> Bool { items.contains { $0.site == site } || kept.sites.contains(site) || folder(of: site) != nil }
  func items(of site: String) -> [CollectionItem] { items.filter { $0.site == site } }

  func addFolder(_ name: String = "New Folder") -> String {
    let new = SiteFolder(name: name)
    change { $0.folders.append(new) }
    return new.id
  }

  func rename(_ id: String, to name: String) {
    let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
    if !name.isEmpty { change(id) { $0.name = String(name.prefix(100)) } }
  }
  func setOpen(_ id: String, _ isOpen: Bool) { change(id) { $0.isOpen = isOpen } }
  private func change(_ id: String, _ edit: (inout SiteFolder) -> Void) {
    change { kept in if let index = kept.folders.firstIndex(where: { $0.id == id }) { edit(&kept.folders[index]) } }
  }

  /// Its sites stay, without a folder.
  func deleteFolder(_ id: String) {
    change { kept in
      kept.sites += kept.folders.first { $0.id == id }?.sites ?? []
      kept.folders.removeAll { $0.id == id }
    }
  }

  /// Also adds a site that is new. It is in one folder at most.
  func move(_ site: String, to id: String?) {
    change { kept in
      for index in kept.folders.indices { kept.folders[index].sites.removeAll { $0 == site } }
      kept.sites.removeAll { $0 == site }
      if let index = kept.folders.firstIndex(where: { $0.id == id }) {
        kept.folders[index].sites.append(site)
        kept.folders[index].isOpen = true
      } else {
        kept.sites.append(site)
      }
    }
  }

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
    change { kept in
      if let index = kept.links.firstIndex(where: { $0.id == link.id }) { kept.links[index] = link } else { kept.links.append(link) }
    }
    return link
  }

  /// Removes them, with their files. Returns what puts them back.
  func delete(_ gone: [CollectionItem]) -> () -> Void {
    let ids = Set(gone.compactMap(\.link?.id))
    for id in ids { downloads.removeValue(forKey: id)?.stop() }
    let back = putInTrash(gone.compactMap(\.video))
    change { $0.links.removeAll { ids.contains($0.id) } }
    return { [weak self] in
      let names = back()
      self?.change { kept in
        for var link in gone.compactMap(\.link) where !kept.links.contains(where: { $0.id == link.id }) {
          if let file = link.file { link.file = names["\(link.site)/\(file)"] ?? file }
          kept.links.append(link)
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
    let folder = folder(of: site)?.id
    let back = delete(items(of: site))
    change { kept in
      kept.sites.removeAll { $0 == site }
      for index in kept.folders.indices { kept.folders[index].sites.removeAll { $0 == site } }
    }
    return { [weak self] in
      back()
      self?.move(site, to: folder)
    }
  }

  // MARK: Downloads

  /// Looks for the qualities of a link's video, or goes on with what it is doing already.
  func download(_ link: SavedLink, in browser: Browser) -> VideoDownload {
    let download = downloads[link.id] ?? VideoDownload()
    downloads[link.id] = download
    download.browser = browser
    download.link = link.id
    download.onChange = { NotificationCenter.default.post(name: Collections.progress, object: nil) }
    if !download.isRunning { download.look() }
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
      if link.picture == nil { Task { await findPicture(for: link, images: []) } }
    }
    if let video = old?.video, video.file != file {
      if let new { VideoPlaces.move(from: video, to: new) }
      _ = try? Collections.trash(video.file)
      refresh()
    }
    VideoLibrary.tellChanged()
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
  static func describe(_ page: WKWebView) async -> (images: [URL], seconds: Double?) {
    let find = """
      (() => {
        const read = (name) => document.querySelector(`meta[property="${name}"], meta[name="${name}"]`)?.content || ''
        const videos = [...document.querySelectorAll('video')].sort((a, b) => b.clientWidth * b.clientHeight - a.clientWidth * a.clientHeight)
        const own = read('og:url'), full = (link) => { try { return new URL(link, location.href).href } catch { return '' } }
        const isFresh = !own || new URL(full(own) || location.href).pathname === location.pathname
        const images = [isFresh ? read('og:image') || read('twitter:image') : '', videos[0]?.poster || ''].filter(Boolean).map(full)
        return { images, seconds: Number.isFinite(videos[0]?.duration) ? videos[0].duration : 0 }
      })()
      """
    let answer = try? await page.evaluateJavaScript(find, contentWorld: Describer.world) as? [String: Any]
    let seconds = answer?["seconds"] as? Double ?? 0
    return ((answer?["images"] as? [String] ?? []).compactMap(URL.init), seconds > 0 ? seconds : nil)
  }

  /// What the page says about a link that was just saved from it.
  func complete(_ link: SavedLink, from page: WKWebView) async {
    let about = await Collections.describe(page)
    if link.hasVideo, let seconds = about.seconds {
      change { kept in if let index = kept.links.firstIndex(where: { $0.id == link.id }) { kept.links[index].seconds = seconds } }
    }
    await findPicture(for: link, images: about.images)
  }

  /// Asked for once, when a link is saved.
  func findPicture(for link: SavedLink, images: [URL]) async {
    var images = images
    if let id = Collections.youTubeID(link.address) { images = ["hq720", "hqdefault"].compactMap { URL(string: "https://i.ytimg.com/vi/\(id)/\($0).jpg") } }
    for url in images where VideoDownload.isWeb(url) {
      guard let (data, response) = try? await Collections.session.data(for: URLRequest(url: url, timeoutInterval: 15)), data.count < 10_000_000,
            (response as? HTTPURLResponse)?.statusCode == 200, let small = Collections.small(data) else { continue }
      return keep(small, for: link)
    }
    // Or else from the downloaded video, so it is still there when only the link is left.
    if let video = self.link(link.id)?.video, let image = await VideoLibrary.look(at: video).picture, let small = Collections.jpeg(image) { keep(small, for: link) }
  }

  private func keep(_ picture: Data, for link: SavedLink) {
    guard let folder, self.link(link.id) != nil else { return }
    let name = link.id + ".jpg"
    PrivateFile.write(picture, to: folder.appendingPathComponent("pictures").appendingPathComponent(name))
    change { kept in if let index = kept.links.firstIndex(where: { $0.id == link.id }) { kept.links[index].picture = name } }
  }

  /// Drawn anew, so nothing of the site's own file is kept.
  private static func small(_ data: Data) -> Data? {
    let options = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: 800] as CFDictionary
    guard let source = CGImageSourceCreateWithData(data as CFData, nil), let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options), image.width > 16 else { return nil }
    return jpeg(image)
  }
  private static func jpeg(_ image: CGImage) -> Data? { NSBitmapImageRep(cgImage: image).representation(using: .jpeg, properties: [.compressionFactor: 0.8]) }

  /// Those of links that were deleted.
  private func dropPictures() {
    guard let place = folder?.appendingPathComponent("pictures"), let names = try? FileManager.default.contentsOfDirectory(atPath: place.path) else { return }
    let used = Set(kept.links.compactMap(\.picture))
    for name in names where !used.contains(name) { try? FileManager.default.removeItem(at: place.appendingPathComponent(name)) }
  }

  private var pictures: [String: NSImage] = [:]
  private func pictureKey(_ item: CollectionItem) -> String { item.video.map { "\($0.file.path) \($0.size)" } ?? item.link?.picture ?? "" }
  func knownPicture(of item: CollectionItem) -> NSImage? { pictures[pictureKey(item)] }

  /// Made to fill a card: from the video itself, or else the page's.
  func picture(of item: CollectionItem) async -> NSImage? {
    let key = pictureKey(item)
    if let known = pictures[key] { return known }
    var image: CGImage?
    if let video = item.video, !video.isSound { image = await VideoLibrary.look(at: video).picture }
    if image == nil, let name = item.link?.picture, let folder, let data = try? Data(contentsOf: folder.appendingPathComponent("pictures").appendingPathComponent(name)) {
      image = NSBitmapImageRep(data: data)?.cgImage
    }
    guard let image, !key.isEmpty else { return nil }
    guard let card = await Task.detached(operation: { Collections.fill(image) }).value else { return nil }
    if pictures.count > 300 { pictures = [:] }
    let made = NSImage(cgImage: card, size: NSSize(width: 480, height: 270))
    pictures[key] = made
    return made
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
