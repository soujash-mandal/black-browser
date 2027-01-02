import WebKit

/// Keeps pages from opening tabs that nobody asked for. A real click on a link that can be seen always works.
/// Anything else that leads to another site waits for Open in a note, whether or not the site is known for ads.
@MainActor enum NewTabs {
  /// What someone last clicked on a page.
  struct Press {
    let link: URL? // Nothing if it wasn't a normal link or form
    let isForm: Bool
    let card: (link: URL, isVideo: Bool)? // For a right-click on a card, next to its link or on what lies over it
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
  static let script = WKUserScript(source: #"""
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

      // The link of a card, found from anywhere on the card.
      const up = (el) => el.assignedSlot ?? el.parentElement ?? el.getRootNode().host;
      const above = (el) => { const all = []; for (; el; el = up(el)) all.push(el); return all; };
      const inside = (el, what) => [el, ...(el.shadowRoot ? [el.shadowRoot] : [])].flatMap((root) => [
        ...root.querySelectorAll(what), ...[...root.querySelectorAll('*')].filter((n) => n.shadowRoot).flatMap((n) => inside(n.shadowRoot, what))]);
      const size = (el) => { const { width, height } = el.getBoundingClientRect(); return width * height; };
      const pictures = 'img, video, canvas';
      const isPicture = (el) => { const { width, height } = el.getBoundingClientRect(); return width >= 80 && height >= 45; };
      const isSmall = (el) => !el.matches('html, body, main') && size(el) < innerWidth * innerHeight / 2; // No more than a card
      const address = (link) => {
        const url = new URL(link.getAttribute('href'), document.baseURI);
        return /^https?:$/.test(url.protocol) && !link.hasAttribute('download') && !(url.hash && url.href.split('#')[0] === location.href.split('#')[0]) ? url.href : '';
      };
      const canUse = (link) => { try { return address(link) && isClear(link); } catch { return false; } };
      const at = (x, y, root = document, seen = new Set()) => {
        seen.add(root);
        return root.elementsFromPoint(x, y).flatMap((el) => el.shadowRoot && !seen.has(el.shadowRoot) ? [...at(x, y, el.shadowRoot, seen), el] : [el]);
      };
      const own = 'button, input, select, textarea, label, summary, dialog, [contenteditable], [aria-modal=true], '
        + ['button', 'menu', 'menuitem', 'dialog', 'listbox', 'option', 'slider', 'switch', 'checkbox', 'tab', 'textbox'].map((role) => `[role=${role}]`).join();
      const findCard = (event, path) => {
        // Not past a button, a field or a menu, which have a use of their own
        const isFree = (link) => { const around = above(link); return !path.some((el) => el.matches(own) && !around.includes(el)); };
        for (const under of at(event.clientX, event.clientY)) {
          const link = under.closest('a[href]');
          if (!link || !canUse(link)) continue;
          const around = above(link), box = path.find((el) => around.includes(el));
          // What lies over it is a part of the card, or a preview of about the same size. Else it hides the link, as a dialog does.
          const isPreview = () => path.slice(0, path.indexOf(box)).some((el) => size(el) > 0 && size(el) < size(link) * 4 && (el.matches(pictures) || inside(el, pictures).some(isPicture)));
          if (!(box && isSmall(box)) && !isPreview()) break;
          return isFree(link) ? { link, box: box && isSmall(box) ? box : link } : null;
        }
        for (const box of path) {
          if (box.matches('html, body, main') || !isSmall(box)) return null;
          const shown = inside(box, pictures).filter(isPicture);
          if (!shown.length) continue;
          const links = inside(box, 'a[href]').filter(canUse);
          const leads = [links.filter((link) => shown.some((el) => above(el).includes(link))), links.filter((link) => link.closest('h1, h2, h3, h4, h5, h6') || link.querySelector('h1, h2, h3, h4, h5, h6')), links].find((some) => some.length);
          if (!leads) continue;
          if (new Set(leads.map(address)).size > 1) return null; // More than one card
          return isFree(leads[0]) ? { link: leads[0], box } : null;
        }
        return null;
      };
      const isVideo = ({ link, box }, path) => path[0].matches('video') || inside(box, 'video').length > 0
        || /\/(watch|videos?|shorts|reels?|clips?)(\/|$)/.test(new URL(address(link)).pathname)
        || inside(box, '*').some((el) => !el.childElementCount && /^\s*\d{1,2}(:\d\d){1,2}\s*$/.test(el.textContent));

      // Cmd+click and middle click. The page doesn't get to see these.
      const openTab = (event, path) => {
        const isMiddle = event.button === 1;
        if (!/click$/.test(event.type) || !(isMiddle || (event.button === 0 && event.metaKey)) || event.ctrlKey || event.altKey) return false;
        let link = path.find((n) => n.matches('a[href], area[href]'));
        if (link && !address(link)) return false;
        if (link && !(link.matches('area') || isClear(link))) link = null;
        if (link) { const inner = path.slice(0, path.indexOf(link)); if (inner.some((el) => el.matches(own))) return false; }
        link ??= event.detail && findCard(event, path)?.link; // Without a place if it was a key
        if (!link) return false;
        event.preventDefault();
        event.stopImmediatePropagation();
        webkit.messageHandlers.press.postMessage({ url: '', isForm: false, tab: address(link), inFront: event.shiftKey });
        return true;
      };
      const look = (event) => {
        if (!event.isTrusted) return; // A script, not the person
        const path = event.composedPath().filter((n) => n instanceof Element);
        if (openTab(event, path)) return;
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
        let card = null;
        try { card = event.type === 'contextmenu' && !link && findCard(event, path); } catch {}
        webkit.messageHandlers.press.postMessage({ url, isForm: !!form, ...(card && { card: address(card.link), isVideo: isVideo(card, path) }) });
      };
      const safely = (event) => { try { look(event); } catch { webkit.messageHandlers.press.postMessage({ url: '', isForm: false }); } };
      for (const type of ['pointerdown', 'click', 'auxclick', 'contextmenu', 'keydown']) addEventListener(type, safely, true);
    })();
    """#, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: world)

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
  static let changed = Notification.Name("SitesThatOpenTabsChanged")

  /// Each has a site, and the one that its pages may open.
  static var pairs: [[String]] { (settings.stringArray(forKey: key) ?? []).map { $0.components(separatedBy: " ") }.filter { $0.count == 2 } }

  static func forget(_ pair: [String]) { set(settings.stringArray(forKey: key)?.filter { $0 != pair.joined(separator: " ") }) }

  private static func set(_ pairs: [String]?) {
    settings.set(pairs, forKey: key) // Nothing takes it away
    NotificationCenter.default.post(name: changed, object: nil)
  }

  private static func isKnown(_ url: URL, from page: URL) -> Bool { settings.stringArray(forKey: key)?.contains(site(of: page) + " " + site(of: url)) == true }

  static func remember(_ url: URL, from page: URL) {
    if !isKnown(url, from: page) { set((settings.stringArray(forKey: key) ?? []) + [site(of: page) + " " + site(of: url)]) }
  }

  /// With the history, as it says where someone has been.
  static func forget() { set(nil) }

  fileprivate static var noted: (host: String, at: Date)? // The note that is up
}

private final class PressHandler: NSObject, WKScriptMessageHandler {
  func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
    guard let press = message.body as? [String: Any], let url = press["url"] as? String, let browser = message.webView?.navigationDelegate as? Browser,
      let tab = browser.tabs.first(where: { $0.page === message.webView }) else { return }
    let card = (press["card"] as? String).flatMap(URL.init).map { (link: $0, isVideo: press["isVideo"] as? Bool == true) }
    tab.press = NewTabs.Press(link: URL(string: url), isForm: press["isForm"] as? Bool == true, card: card)
    tab.isAsked = true // It is in use, so it stays
    if let url = (press["tab"] as? String).flatMap(URL.init) { browser.openTab(url, from: tab, inFront: press["inFront"] as? Bool == true) }
  }
}

extension Browser {
  /// For a right-click. WebKit has an item for a link itself, which would open the tab in front.
  func addTabItem(to menu: NSMenu, of page: WKWebView) {
    guard let tab = tabs.first(where: { $0.page === page }) else { return }
    let find = { (name: String) in menu.items.firstIndex { $0.identifier?.rawValue == "WKMenuItemIdentifier" + name } }
    let item = { (title: String, url: URL) in
      ActionItem(title) { [weak self, weak tab] in if let self, let tab { openTab(url, from: tab, inFront: false) } }
    }
    if let index = find("OpenLinkInNewWindow") {
      let title = "Open Link in New Tab"
      if let link = tab.press?.link, VideoDownload.isWeb(link) {
        menu.removeItem(at: index)
        menu.insertItem(item(title, link), at: index)
      } else {
        menu.items[index].title = title
      }
    } else if let card = tab.press?.card {
      if let index = find("OpenMediaInNewWindow") { menu.removeItem(at: index) } // Only the file, without its page
      menu.insertItem(item(card.isVideo ? "Open Video in New Tab" : "Open Link in New Tab", card.link), at: 0)
      menu.insertItem(.separator(), at: 1)
    }
    let more = Plugins.menuItems(for: tab)
    if !more.isEmpty { menu.items += [.separator()] + more }
  }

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
