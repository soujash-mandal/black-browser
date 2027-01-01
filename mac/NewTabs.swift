import WebKit

/// Keeps pages from opening tabs that nobody asked for. A real click on a link that can be seen always works.
/// Anything else that leads to another site waits for Open in a note, whether or not the site is known for ads.
@MainActor enum NewTabs {
  /// What someone last clicked on a page.
  struct Press {
    let link: URL? // Nothing if it wasn't a normal link or form
    let isForm: Bool
  }

  private static let world = WKContentWorld.world(name: "new-tabs") // Pages can't see or change what runs in here
  private static let settings = UserDefaults.standard

  /// These sites need the page that opened them, to sign in or to pay.
  private static let trusted: Set = [
    "accounts.google.com", "appleid.apple.com", "idmsa.apple.com", "login.microsoftonline.com", "login.live.com", "login.microsoft.com", "github.com",
    "gitlab.com", "www.facebook.com", "m.facebook.com", "x.com", "api.x.com", "twitter.com", "api.twitter.com", "www.linkedin.com", "discord.com",
    "slack.com", "id.twitch.tv", "accounts.spotify.com", "login.yahoo.com", "www.paypal.com", "checkout.stripe.com", "hooks.stripe.com",
    "connect.stripe.com", "js.stripe.com", "api.razorpay.com", "checkout.razorpay.com", "pay.google.com", "payments.amazon.com", "secure.payu.in",
  ]

  // MARK: Clicks

  /// Looks at a click before the page can. Links that are invisible, or lie over the page, don't count.
  static let script = WKUserScript(source: """
    (() => {
      let before;
      const isEmpty = (link) => !link.innerText?.trim() && ![link, ...link.querySelectorAll('*')].some((el) =>
        el.matches('img, svg, svg *, video, canvas, input, button, object') || getComputedStyle(el).backgroundImage !== 'none');
      const isClear = (el) => {
        if (!el.checkVisibility({ visibilityProperty: true })) return false;
        let opacity = 1;
        for (let box = el; box; box = box.parentElement) opacity *= getComputedStyle(box).opacity;
        if (opacity < 0.1) return false;
        const box = el.getBoundingClientRect();
        const width = Math.min(box.right, innerWidth) - Math.max(box.left, 0), height = Math.min(box.bottom, innerHeight) - Math.max(box.top, 0);
        const part = Math.max(width, 0) * Math.max(height, 0) / (innerWidth * innerHeight);
        return part < 0.7 && !(isEmpty(el) && (part > 0.2 || el.parentElement === document.body));
      };
      const look = (event) => {
        if (!event.isTrusted) return; // A script, not the person
        const path = event.composedPath().filter((n) => n instanceof Element);
        const link = path.find((n) => n.matches('a[href], area[href]'));
        const button = path.find((n) => n.matches('button, input')), form = !link && button?.type !== 'button' && button?.form;
        let url = '';
        if (link) {
          url = new URL(link.getAttribute('href') ?? '', document.baseURI).href;
          // Changed to another site between pressing and letting go
          const old = before?.link === link && before.url !== url && new URL(before.url).host;
          const isSwapped = old && ![old, location.host].includes(new URL(url).host);
          if (event.type === 'pointerdown') before = { link, url };
          if (isSwapped || !(link.matches('area') || isClear(link))) url = '';
        } else if (form && isClear(button)) {
          url = new URL(button.getAttribute('formaction') ?? form.getAttribute('action') ?? '', document.baseURI).href;
        }
        webkit.messageHandlers.press.postMessage({ url, isForm: !!form });
      };
      const safely = (event) => { try { look(event); } catch { webkit.messageHandlers.press.postMessage({ url: '', isForm: false }); } };
      for (const type of ['pointerdown', 'click', 'auxclick', 'contextmenu', 'keydown']) addEventListener(type, safely, true);
    })();
    """, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: world)

  static func add(to controller: WKUserContentController) { controller.add(PressHandler(), contentWorld: world, name: "press") }

  /// If it is what someone clicked. Without a word from the script, a link is trusted.
  static func isAsked(_ action: WKNavigationAction, in tab: Tab) -> Bool {
    guard let press = tab.press else { return [.linkActivated, .formSubmitted].contains(action.navigationType) }
    guard let link = press.link, let url = action.request.url else { return false }
    return plain(link, press.isForm) == plain(url, press.isForm)
  }

  private static func plain(_ url: URL, _ isForm: Bool) -> String? {
    var parts = URLComponents(url: url, resolvingAgainstBaseURL: true)
    parts?.fragment = nil
    if isForm { parts?.query = nil } // What was filled in
    return parts?.string
  }

  // MARK: Sites

  static func isTrusted(_ url: URL) -> Bool { trusted.contains(url.host?.lowercased() ?? "") }

  /// If a page may send someone there without being asked.
  static func isFine(_ url: URL, from page: URL?) -> Bool {
    guard ["http", "https"].contains(url.scheme?.lowercased()), let page, page.host != nil, AdBlocker.isOn(for: page) else { return true }
    return site(of: url) == site(of: page) || isTrusted(url) || isKnown(url, from: page)
  }

  private static let shared: Set = [ // Each name in front of these belongs to someone else
    "github.io", "gitlab.io", "blogspot.com", "wordpress.com", "vercel.app", "netlify.app", "pages.dev", "workers.dev", "web.app", "firebaseapp.com",
    "herokuapp.com", "onrender.com", "fly.dev", "appspot.com", "cloudfront.net", "amazonaws.com", "azurewebsites.net", "b-cdn.net", "tumblr.com",
  ]
  private static let second: Set = ["co", "com", "net", "org", "gov", "edu", "ac", "or", "ne", "go", "gob", "nic", "firm", "gen", "ind", "res", "mil", "sch", "ltd", "plc", "me"]

  /// The part of an address that one owner has, such as example.co.in for www.example.co.in.
  static func site(of url: URL) -> String {
    let host = url.host?.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ".")) ?? ""
    let parts = host.split(separator: ".")
    guard parts.count > 2, !host.contains(":"), Int(parts.last!) == nil else { return host }
    let end = parts.suffix(2).joined(separator: ".")
    let isLong = shared.contains(end) || parts.last!.count == 2 && second.contains(String(parts[parts.count - 2]))
    return parts.suffix(isLong ? 3 : 2).joined(separator: ".")
  }

  // MARK: Sites that someone chose to open

  private static let key = "openedFromSites"

  private static func isKnown(_ url: URL, from page: URL) -> Bool { settings.stringArray(forKey: key)?.contains(site(of: page) + " " + site(of: url)) == true }

  static func remember(_ url: URL, from page: URL) {
    if !isKnown(url, from: page) { settings.set((settings.stringArray(forKey: key) ?? []) + [site(of: page) + " " + site(of: url)], forKey: key) }
  }

  /// With the history, as it says where someone has been.
  static func forget() { settings.removeObject(forKey: key) }

  fileprivate static var noted: (host: String, at: Date)? // The note that is up
}

private final class PressHandler: NSObject, WKScriptMessageHandler {
  func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
    guard let press = message.body as? [String: Any], let url = press["url"] as? String, let browser = message.webView?.navigationDelegate as? Browser,
      let tab = browser.tabs.first(where: { $0.page === message.webView }) else { return }
    tab.press = NewTabs.Press(link: URL(string: url), isForm: press["isForm"] as? Bool == true)
    tab.isAsked = true // It is in use, so it stays
  }
}

extension Browser {
  /// For a page that opens a new tab. Nothing if the tab has to wait.
  func allowsTab(for action: WKNavigationAction, from tab: Tab) -> (opener: URL?, isAsked: Bool)? {
    let page = tab.page.url?.host == nil ? tab.opener : tab.page.url
    tab.triedTab = Date()
    tab.isFollowing = false
    guard let url = action.request.url, let host = url.host else { return (page, false) } // Blank, for now
    if AdBlocker.isAd(url, from: page) {
      if tab.stopped != host { showNote("Blocked a jump to \(host)") }
      tab.stopped = host
      return nil
    }
    let isAsked = NewTabs.isAsked(action, in: tab) || action.request.httpMethod == "POST" // What a form sends would be lost
    guard isAsked || NewTabs.isFine(url, from: page) else {
      hold(url, from: page)
      return nil
    }
    return (page, isAsked || page.map { NewTabs.site(of: $0) != NewTabs.site(of: url) } ?? true)
  }

  /// For a tab that a script opened and now sends to another site, and for the page behind a new tab.
  func holds(_ action: WKNavigationAction, in page: WKWebView) -> Bool {
    guard let tab = tabs.first(where: { $0.page === page }) else { return false }
    if action.targetFrame == nil { // A new tab, which allowsTab looks at. The page can move on before that.
      tab.triedTab = Date()
      tab.isFollowing = false
      return false
    }
    guard tab.chosen == nil, ![.backForward, .reload].contains(action.navigationType), action.request.httpMethod != "POST", let url = action.request.url else { return false }
    if let opener = tab.opener, !tab.isAsked, -tab.opened.timeIntervalSinceNow < 10 {
      if NewTabs.isFine(url, from: opener) {
        if NewTabs.site(of: url) != NewTabs.site(of: opener), url.host != nil { tab.isAsked = true } // Signing in can go through more sites
        return false
      }
      hold(url, from: opener)
      if tabs.count > 1 { DispatchQueue.main.async { self.close(tab) } } // Nobody has used it
      return true
    }
    guard let tried = tab.triedTab, -tried.timeIntervalSinceNow < 3, !tab.isFollowing else { return false }
    if NewTabs.isAsked(action, in: tab) { tab.isFollowing = true } // Also where it leads to
    if tab.isFollowing || NewTabs.isFine(url, from: page.backForwardList.currentItem?.url) { return false }
    hold(url, from: page.backForwardList.currentItem?.url)
    return true
  }

  /// One note, however often the page tries.
  private func hold(_ url: URL, from page: URL?) {
    guard let host = url.host else { return }
    if let noted = NewTabs.noted, noted.host == host, -noted.at.timeIntervalSinceNow < 8 { return }
    NewTabs.noted = (host, Date())
    showNote("Stopped a new tab to \(SiteIcon.site(of: host))", button: "Open") { [weak self] in
      NewTabs.noted = nil
      if let page { NewTabs.remember(url, from: page) }
      self?.newTab(nil)
      self?.open(url)
    }
  }
}
