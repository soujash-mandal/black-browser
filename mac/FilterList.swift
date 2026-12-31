import Foundation

/// Turns EasyList, a public list of where ads come from, into the rules that WebKit's own blocker understands.
/// WebKit refuses a whole list for one rule it can't read, so anything unusual is left out.
enum FilterList {
  private struct Rule: Encodable {
    var trigger: Trigger
    var action: Action
  }

  private struct Trigger: Encodable {
    var filter = ".*"
    var caseSensitive: Bool?
    var types: [String]?
    var load: [String]?
    var context: [String]?
    var ifDomain: [String]?
    var unlessDomain: [String]?
    var ifPage: [String]?

    enum CodingKeys: String, CodingKey {
      case filter = "url-filter", caseSensitive = "url-filter-is-case-sensitive", types = "resource-type", load = "load-type"
      case context = "load-context", ifDomain = "if-domain", unlessDomain = "unless-domain", ifPage = "if-top-url"
    }
  }

  private struct Action: Encodable {
    var type: String
    var selector: String?
    static let block = Action(type: "block"), ignore = Action(type: "ignore-previous-rules")
  }

  /// Two lists: what is not loaded at all, and what is hidden on the page.
  static func convert(_ text: String) throws -> (block: String, hide: String) {
    var block: [Rule] = [], allow: [Rule] = [], showGeneric: [Rule] = [], showAll: [Rule] = []
    var generic: [String] = [], specific: [(domains: String, selector: String)] = [], shown: [String: Set<String>] = [:]

    for line in text.split(whereSeparator: \.isNewline) where line.first != "!" && line.first != "[" && line.utf8.allSatisfy({ $0 < 128 }) {
      if let hash = line.firstIndex(of: "#"), let mark = ["##", "#@#", "#?#", "#$#"].first(where: { line[hash...].hasPrefix($0) }) {
        let domains = line[..<hash].lowercased()
        var selector = String(line[hash...].dropFirst(mark.count))
        if selector.hasSuffix("}"), let brace = selector.lastIndex(of: "{") { // Other changes to an element's style are not possible
          if !selector[brace...].filter({ $0 != " " }).hasPrefix("{remove:true") { continue }
          selector = selector[..<brace].trimmingCharacters(in: .whitespaces)
        }
        if !["##", "#@#"].contains(mark) || domains.contains("*") || selector.contains(":-abp-") || selector.hasPrefix("+js") { continue }
        if selector.range(of: #":has\([^()]*:has\("#, options: .regularExpression) != nil { continue } // Not allowed in CSS
        if mark == "#@#" {
          shown[selector, default: []].formUnion(domains.split(separator: ",").map(String.init))
        } else if domains.isEmpty {
          generic.append(selector)
        } else if !domains.contains("~") {
          specific.append((domains, selector))
        } else if domains.split(separator: ",").allSatisfy({ $0.hasPrefix("~") }) {
          generic.append(selector)
          shown[selector, default: []].formUnion(domains.split(separator: ",").map { String($0.dropFirst()) })
        }
        continue
      }
      let isException = line.hasPrefix("@@")
      guard let (triggers, options) = parse(isException ? line.dropFirst(2) : line) else { continue }
      if !isException {
        block += triggers.map { Rule(trigger: $0, action: .block) }
      } else if options.isEmpty {
        allow += triggers.map { Rule(trigger: $0, action: .ignore) }
      } else {
        // WebKit looks at what to hide again for everything a page loads, so these go by the page's address and not by what is loaded.
        let rules = triggers.map { Rule(trigger: $0.filter == ".*" ? $0 : Trigger(ifPage: [$0.filter]), action: .ignore) }
        if options.contains("generichide") { showGeneric += rules }
        if options.contains("elemhide") { showAll += rules }
      }
    }

    // A page someone chose to open is never blocked, only what it loads.
    allow.append(Rule(trigger: Trigger(types: ["document"], context: ["top-frame"]), action: .ignore))

    // In groups, because WebKit drops the whole group when it can't read one of its selectors.
    let hide = { (selectors: [String]) in Action(type: "css-display-none", selector: selectors.joined(separator: ", ")) }
    let everywhere = generic.filter { shown[$0] == nil }
    var hidden = stride(from: 0, to: everywhere.count, by: 50).map {
      Rule(trigger: Trigger(), action: hide(Array(everywhere[$0..<min($0 + 50, everywhere.count)])))
    }
    hidden += generic.filter { shown[$0] != nil }.map {
      Rule(trigger: Trigger(unlessDomain: shown[$0]!.sorted().map { "*" + $0 }), action: hide([$0]))
    }
    var sites: [String: [String]] = [:]
    for (domains, selector) in specific {
      let left = domains.split(separator: ",").map(String.init).filter { shown[selector]?.contains($0) != true }
      if !left.isEmpty { sites[left.joined(separator: ","), default: []].append(selector) }
    }
    let onSites = sites.sorted { $0.key < $1.key }.map { domains, selectors in
      Rule(trigger: Trigger(ifDomain: domains.split(separator: ",").map { "*" + $0 }), action: hide(selectors))
    }
    return (try json(block + allow), try json(hidden + showGeneric + onSites + showAll))
  }

  /// Sites that are only there for ads, from lines such as `||ads.example^`. One that starts with @ is fine, though the site it is part of is not.
  static func adSites(_ text: String) -> Set<String> {
    let whole: Set<Substring> = ["popup", "document", "third-party"]
    return Set(text.split(whereSeparator: \.isNewline).compactMap { line in
      let isException = line.hasPrefix("@@"), rule = isException ? line.dropFirst(2) : line
      guard rule.hasPrefix("||"), let end = rule.firstIndex(of: "^") else { return nil }
      let host = rule[..<end].dropFirst(2).lowercased(), rest = rule[end...].dropFirst()
      guard host.contains("."), !host.contains(where: { "/*:".contains($0) }) else { return nil }
      guard rest.isEmpty || rest.hasPrefix("$") && rest.dropFirst().split(separator: ",").allSatisfy(whole.contains) else { return nil }
      return (isException ? "@" : "") + host
    })
  }

  private static func json(_ rules: [Rule]) throws -> String { String(decoding: try JSONEncoder().encode(rules), as: UTF8.self) }

  private static let types = [
    "script": "script", "image": "image", "stylesheet": "style-sheet", "font": "font", "media": "media", "xmlhttprequest": "fetch",
    "websocket": "websocket", "ping": "ping", "other": "other", "subdocument": "document", "popup": "popup",
  ]

  /// Reads a line such as `||ads.example^$script,domain=a.com|b.com`. Page options are the ones that only change what is hidden.
  private static func parse(_ line: Substring) -> (triggers: [Trigger], pageOptions: Set<String>)? {
    var pattern = line, trigger = Trigger(), only: Set<String> = [], not: Set<String> = [], pageOptions: Set<String> = []
    if let dollar = line.lastIndex(of: "$") {
      pattern = line[..<dollar]
      for option in line[line.index(after: dollar)...].split(separator: ",") {
        let off = option.hasPrefix("~"), name = String(off ? option.dropFirst() : option)
        if let type = types[name] {
          if off { not.insert(type) } else { only.insert(type) }
        } else if name == "third-party" {
          trigger.load = [off ? "first-party" : "third-party"]
        } else if name == "match-case" {
          trigger.caseSensitive = true
        } else if ["generichide", "elemhide"].contains(name) {
          pageOptions.insert(name)
        } else if name.hasPrefix("domain=") {
          let domains = name.dropFirst(7).lowercased().split(separator: "|")
          let without = domains.filter { $0.hasPrefix("~") }
          if domains.contains(where: { $0.contains("*") }) || (!without.isEmpty && without.count < domains.count) { return nil }
          if without.isEmpty { trigger.ifDomain = domains.map { "*" + $0 } } else { trigger.unlessDomain = without.map { "*" + $0.dropFirst() } }
        } else if name != "document" || off || only.isEmpty && line.hasSuffix("$document") {
          return nil // Not something WebKit can do, or a whole page, which is never blocked
        }
      }
    }
    if !not.isEmpty { only = Set(types.values).subtracting(["popup"]).subtracting(not) }
    if !only.isEmpty { trigger.types = only.sorted() }
    guard let filters = filters(for: pattern) else { return nil }
    if filters == [".*"], trigger.ifDomain == nil { return nil }
    return (filters.map { var copy = trigger; copy.filter = $0; return copy }, pageOptions)
  }

  /// Turns `||`, `|`, `*` and `^` into the small part of regular expressions that WebKit accepts.
  private static func filters(for pattern: Substring) -> [String]? {
    var rest = pattern, start = "", end = ""
    if rest.count > 1, rest.hasPrefix("/"), rest.hasSuffix("/") { return nil } // Already a regular expression, often one WebKit can't read
    if rest.hasPrefix("||") {
      start = "^[^:]+://([^/]+\\.)?"
      rest = rest.dropFirst(2)
    } else if rest.hasPrefix("|") {
      start = "^"
      rest = rest.dropFirst()
    }
    if rest.hasSuffix("|") { end = "$"; rest = rest.dropLast() }
    if start.isEmpty { rest = rest.drop { $0 == "*" } }
    while end.isEmpty, rest.last == "*" { rest = rest.dropLast() }
    if rest.isEmpty { return [".*"] }
    let separator = "[^a-zA-Z0-9_.%-]"
    let endsWithSeparator = end.isEmpty && rest.last == "^"
    if endsWithSeparator { rest = rest.dropLast() }
    var body = ""
    for character in rest {
      switch character {
      case "*": body += ".*"
      case "^": body += separator
      case ".", "+", "?", "$", "(", ")", "[", "]", "{", "}", "|", "\\": body += "\\\(character)"
      case " ": return nil
      default: body.append(character)
      }
    }
    guard endsWithSeparator else { return [start + body + end] }
    if pattern.hasPrefix("||"), !rest.contains("/") { return [start + body + "[/:]"] } // After a site's name there is always one
    return [start + body + separator, start + body + "$"]
  }
}
