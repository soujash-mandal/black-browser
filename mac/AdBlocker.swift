import WebKit

/// Keeps ads from loading, with WebKit's own blocker and EasyList. youtube.js takes care of the ads inside YouTube's videos.
@MainActor enum AdBlocker {
  private static let source = URL(string: "https://easylist.to/easylist/easylist.txt")!
  private static let names = ["ads-block-1", "ads-hide-1"] // Raise the number when FilterList changes, so the rules are made again
  private static let store = WKContentRuleListStore.default()!
  private static let settings = UserDefaults.standard

  private static var lists: [WKContentRuleList] = []
  private static var adSites: Set<String> = []
  private static let adSitesFile = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
    .appendingPathComponent(Bundle.main.bundleIdentifier!).appendingPathComponent("ad-sites.txt")
  private static var updating = false
  private static let controllers = NSMapTable<WKUserContentController, NSNumber>.weakToStrongObjects() // And if each is blocking now

  private static let youtube = WKUserScript(
    source: try! String(contentsOf: Bundle.main.url(forResource: "youtube", withExtension: "js")!, encoding: .utf8),
    injectionTime: .atDocumentStart, forMainFrameOnly: false, in: .page)

  // MARK: Pages

  /// Call before a page opens, as sites can be left out.
  static func prepare(_ controller: WKUserContentController, for url: URL?) {
    let on = isOn(for: url), now = controllers.object(forKey: controller)?.boolValue
    if now == nil || (url != nil && now != on) { set(controller, on) } // A tab opened by a page shares that page's controller
    Task { await update() }
  }

  private static func set(_ controller: WKUserContentController, _ on: Bool) {
    controllers.setObject(on as NSNumber, forKey: controller)
    controller.removeAllContentRuleLists()
    controller.removeAllUserScripts()
    controller.addUserScript(Describer.script)
    controller.addUserScript(Media.script)
    guard on else { return }
    lists.forEach(controller.add)
    controller.addUserScript(youtube)
  }

  /// If a page is sending someone to a site that is only there for ads. Opening such a site yourself, and moving around in it, is fine.
  static func isAd(_ url: URL?, from page: URL?) -> Bool {
    guard isOn(for: page), let host = url?.host?.lowercased() else { return false }
    let parts = host.split(separator: ".")
    let names = parts.indices.lazy.map { parts[$0...].joined(separator: ".") }
    guard let site = names.first(where: { adSites.contains($0) || adSites.contains("@" + $0) }), adSites.contains(site) else { return false }
    return !covers(site, page?.host?.lowercased() ?? "")
  }

  // MARK: Sites that may show ads

  private static var allowed: [String] {
    get { settings.stringArray(forKey: "sitesWithAds") ?? [] }
    set { settings.set(newValue, forKey: "sitesWithAds") }
  }

  private static func covers(_ site: String, _ host: String) -> Bool { host == site || host.hasSuffix("." + site) }

  static func isOn(for url: URL?) -> Bool {
    guard let host = url?.host?.lowercased() else { return true }
    return !allowed.contains { covers($0, host) }
  }

  static func toggle(for url: URL) {
    guard let host = url.host?.lowercased() else { return }
    if isOn(for: url) {
      allowed.append(host.hasPrefix("www.") ? String(host.dropFirst(4)) : host)
    } else {
      allowed.removeAll { covers($0, host) }
    }
  }

  // MARK: The list

  /// Gets the rules made earlier, then a new EasyList when the last one is over three days old.
  static func update() async {
    if updating { return }
    updating = true
    defer { updating = false }
    if lists.isEmpty {
      var saved: [WKContentRuleList] = []
      for name in names { if let list = try? await store.contentRuleList(forIdentifier: name) { saved.append(list) } }
      if saved.count == names.count { use(saved) }
      let file = adSitesFile
      adSites = await Task.detached { Set((try? String(contentsOf: file, encoding: .utf8))?.split(separator: "\n").map(String.init) ?? []) }.value
    }
    let last = settings.object(forKey: "adListDate") as? Date ?? .distantPast
    let tried = settings.object(forKey: "adListTried") as? Date ?? .distantPast
    if !lists.isEmpty, !adSites.isEmpty, abs(last.timeIntervalSinceNow) < 3 * 86_400 || abs(tried.timeIntervalSinceNow) < 3_600 { return }
    if abs(tried.timeIntervalSinceNow) < 30 { return }
    settings.set(Date(), forKey: "adListTried")
    do {
      let (data, answer) = try await URLSession(configuration: .ephemeral).data(from: source)
      let text = String(decoding: data, as: UTF8.self)
      guard (answer as? HTTPURLResponse)?.statusCode == 200, text.hasPrefix("[Adblock"), data.count > 500_000 else { return }
      let (rules, sites) = try await Task.detached(priority: .utility) { (try FilterList.convert(text), FilterList.adSites(text)) }.value
      var made: [WKContentRuleList] = []
      for (name, json) in zip(names, [rules.block, rules.hide]) {
        if let list = try await store.compileContentRuleList(forIdentifier: name, encodedContentRuleList: json) { made.append(list) }
      }
      guard made.count == names.count else { return }
      adSites = sites
      try? FileManager.default.createDirectory(at: adSitesFile.deletingLastPathComponent(), withIntermediateDirectories: true)
      try? sites.joined(separator: "\n").write(to: adSitesFile, atomically: true, encoding: .utf8)
      settings.set(Date(), forKey: "adListDate")
      use(made)
    } catch {
      NSLog("The ad list could not be updated: %@", "\(error)") // The one from before stays in use
    }
  }

  private static func use(_ new: [WKContentRuleList]) {
    lists = new
    for controller in controllers.keyEnumerator().allObjects as! [WKUserContentController] {
      set(controller, controllers.object(forKey: controller)?.boolValue ?? true)
    }
  }
}
