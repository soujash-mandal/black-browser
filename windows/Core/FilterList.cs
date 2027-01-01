using System.Collections.Concurrent;
using System.Text;
using System.Text.RegularExpressions;

namespace SimpleBrowser;

/// <summary>What a page wants to load.</summary>
[Flags] enum Kind { Script = 1, Image = 2, Style = 4, Font = 8, Media = 16, Fetch = 32, Socket = 64, Ping = 128, Other = 256, Frame = 512, All = 1023 }

/// <summary>EasyList, a public list of where ads come from: what is not loaded, and what is hidden on a page.</summary>
sealed partial class FilterList {
  /// One line such as `||ads.example^$script,domain=a.com|b.com`.
  private sealed class Rule {
    public required string[] Parts; // What is between the stars
    public bool AtHost, AtStart, AtEnd, MatchesCase;
    public Kind Kinds = Kind.All;
    public bool? IsThird;
    public string[]? OnlyOn, NotOn;

    public bool Fits(string url, string lower, int host, int hostEnd, string from, bool isThird, Kind kind) {
      if ((Kinds & kind) == 0 || IsThird is { } third && third != isThird) return false;
      if (OnlyOn != null && !OnlyOn.Any(site => IsPart(site, from)) || NotOn != null && NotOn.Any(site => IsPart(site, from))) return false;
      var text = MatchesCase ? url : lower;
      if (AtStart) return Continues(text, 0, 0);
      if (AtHost) { // At the start of the host, or after one of its dots
        for (var at = host; at < hostEnd; at++) {
          if (Continues(text, at, 0)) return true;
          at = text.IndexOf('.', at, hostEnd - at);
          if (at < 0) return false;
        }
        return false;
      }
      return Finds(text, 0, 0);
    }

    /// The part is right here, and the others come somewhere after it.
    private bool Continues(string text, int at, int part) {
      var end = Ends(text, at, Parts[part]);
      if (end < 0) return false;
      if (part == Parts.Length - 1) return !AtEnd || end == text.Length;
      return Finds(text, end, part + 1);
    }

    private bool Finds(string text, int from, int part) {
      var wanted = Parts[part];
      if (wanted == "") return true;
      for (var at = from; at <= text.Length; at++) {
        if (wanted[0] != '^') { at = text.IndexOf(wanted[0], at); if (at < 0) return false; }
        if (Continues(text, at, part)) return true;
      }
      return false;
    }

    /// Where the part ends if it is here, or -1. `^` is any sign that separates, or the end.
    private static int Ends(string text, int at, string part) {
      foreach (var c in part) {
        if (c == '^') {
          if (at == text.Length) continue;
          if (!IsSeparator(text[at])) return -1;
        } else if (at >= text.Length || text[at] != c) return -1;
        at++;
      }
      return at;
    }
  }

  private static bool IsSeparator(char c) => !(char.IsAsciiLetterOrDigit(c) || c is '_' or '.' or '%' or '-');
  private static bool IsWord(char c) => char.IsAsciiLetterOrDigit(c) || c == '%';
  private static bool IsPart(string site, string host) => host.Length == site.Length ? host == site : host.Length > site.Length && host[^(site.Length + 1)] == '.' && host.EndsWith(site, StringComparison.Ordinal);

  /// Rules by a word that the address must have, so only a few have to be looked at.
  private sealed class Index {
    private readonly Dictionary<string, List<Rule>> byWord = [];
    private readonly List<Rule> rest = [];

    public void Add(Rule rule) {
      string? best = null;
      for (var i = 0; i < rule.Parts.Length; i++) {
        var part = rule.Parts[i];
        for (var at = 0; at < part.Length;) {
          if (!IsWord(part[at])) { at++; continue; }
          var end = at;
          while (end < part.Length && IsWord(part[end])) end++;
          // A word at the edge of a part can be longer in the address
          var isWhole = (at > 0 || i == 0 && (rule.AtHost || rule.AtStart)) && (end < part.Length || i == rule.Parts.Length - 1 && rule.AtEnd);
          var word = part[at..end];
          if (isWhole && word.Length > (best?.Length ?? 1) && word is not ("https" or "http" or "www" or "com")) best = word;
          at = end;
        }
      }
      if (best == null) { rest.Add(rule); return; }
      best = best.ToLowerInvariant();
      if (!byWord.TryGetValue(best, out var rules)) byWord[best] = rules = [];
      rules.Add(rule);
    }

    public bool Fits(string url, string lower, HashSet<string> words, int host, int hostEnd, string from, bool isThird, Kind kind) {
      foreach (var word in words) if (byWord.TryGetValue(word, out var rules)) foreach (var rule in rules) if (rule.Fits(url, lower, host, hostEnd, from, isThird, kind)) return true;
      foreach (var rule in rest) if (rule.Fits(url, lower, host, hostEnd, from, isThird, kind)) return true;
      return false;
    }
  }

  private readonly Index block = new(), allow = new(), showGeneric = new(), showAll = new();
  private readonly HashSet<string> generic = [];
  private readonly Dictionary<string, HashSet<string>> specific = [], shown = []; // By site; shown has what a site must not hide
  private readonly HashSet<string> notEverywhere = []; // Generic ones that some site must not hide
  private readonly Dictionary<string, HashSet<string>> exceptOn = []; // By site, for generic ones
  private string common = "";
  public int Count { get; private set; }

  // MARK: Reading

  public FilterList(string text) {
    foreach (var raw in text.Split('\n')) {
      var line = raw.Trim();
      if (line == "" || line[0] is '!' or '[' || !Ascii.IsValid(line)) continue;
      if (ReadHiding(line)) continue;
      var isException = line.StartsWith("@@");
      if (Parse(isException ? line[2..] : line) is not { } found) continue;
      Count++;
      if (!isException) block.Add(found.Rule);
      else if (found.Page.Count == 0) allow.Add(found.Rule);
      else {
        if (found.Page.Contains("generichide")) showGeneric.Add(found.Rule);
        if (found.Page.Contains("elemhide")) showAll.Add(found.Rule);
      }
    }
    var css = new StringBuilder();
    foreach (var selector in generic) if (!notEverywhere.Contains(selector)) css.Append(selector).Append(hide);
    common = css.ToString();
  }

  private const string hide = "{display:none!important}\n";
  [GeneratedRegex(@":has\([^()]*:has\(")] private static partial Regex Nested();

  /// Lines such as `example.com##.ad`. False if it isn't one.
  private bool ReadHiding(string line) {
    var hash = line.IndexOf('#');
    if (hash < 0) return false;
    var mark = new[] { "##", "#@#", "#?#", "#$#" }.FirstOrDefault(m => string.CompareOrdinal(line, hash, m, 0, m.Length) == 0);
    if (mark == null) return false;
    string selector = line[(hash + mark.Length)..], domains = line[..hash].ToLowerInvariant();
    if (selector.EndsWith('}') && selector.LastIndexOf('{') is > 0 and var brace) { // Other changes to an element's style are left out
      if (!selector[brace..].Replace(" ", "").StartsWith("{remove:true")) return true;
      selector = selector[..brace].Trim();
    }
    if (mark is not ("##" or "#@#") || domains.Contains('*') || selector.Contains(":-abp-") || selector.StartsWith("+js") || selector.AsSpan().IndexOfAny("{}") >= 0 || selector.Contains("/*") || Nested().IsMatch(selector)) return true;
    var sites = domains.Split(',', StringSplitOptions.RemoveEmptyEntries);
    void Put(Dictionary<string, HashSet<string>> to, string site) { if (!to.TryGetValue(site, out var all)) to[site] = all = []; all.Add(selector); }
    Count++;
    if (mark == "#@#") foreach (var site in sites) { Put(shown, site); notEverywhere.Add(selector); Put(exceptOn, site); }
    else if (sites.All(site => site[0] == '~')) {
      generic.Add(selector);
      foreach (var site in sites) { notEverywhere.Add(selector); Put(exceptOn, site[1..]); }
    } else if (!domains.Contains('~')) foreach (var site in sites) Put(specific, site);
    return true;
  }

  private static (Rule Rule, HashSet<string> Page)? Parse(string line) {
    var pattern = line;
    HashSet<string> page = [];
    Kind only = 0, not = 0;
    bool? third = null;
    var matchesCase = false;
    string[]? onlyOn = null, notOn = null;
    var dollar = line.LastIndexOf('$');
    if (dollar >= 0) {
      pattern = line[..dollar];
      foreach (var option in line[(dollar + 1)..].Split(',')) {
        var off = option.StartsWith('~');
        var name = off ? option[1..] : option;
        Kind? kind = name switch {
          "script" => Kind.Script, "image" => Kind.Image, "stylesheet" => Kind.Style, "font" => Kind.Font, "media" => Kind.Media, "xmlhttprequest" => Kind.Fetch,
          "websocket" => Kind.Socket, "ping" => Kind.Ping, "other" => Kind.Other, "subdocument" => Kind.Frame, _ => null };
        if (kind is { } one) { if (off) not |= one; else only |= one; }
        else if (name == "third-party") third = !off;
        else if (name == "match-case") matchesCase = true;
        else if (name is "generichide" or "elemhide") page.Add(name);
        else if (name.StartsWith("domain=")) {
          var all = name[7..].ToLowerInvariant().Split('|');
          if (all.Any(site => site.Contains('*'))) return null;
          var without = all.Where(site => site.StartsWith('~')).Select(site => site[1..]).ToArray();
          var with = all.Where(site => !site.StartsWith('~')).ToArray();
          (onlyOn, notOn) = (with.Length > 0 ? with : null, without.Length > 0 ? without : null);
        } else if (name is "document" or "popup" && !off) { if (only == 0 && line.EndsWith("$" + name)) return null; } // A whole page is never blocked
        else return null;
      }
      if (only == 0 && page.Count == 0 && PageOnly().IsMatch(line[dollar..])) return null;
    }
    if (pattern.Length > 1 && pattern[0] == '/' && pattern[^1] == '/') return null; // A regular expression
    bool atHost = pattern.StartsWith("||"), atStart = !atHost && pattern.StartsWith('|'), atEnd = false;
    pattern = pattern[(atHost ? 2 : atStart ? 1 : 0)..];
    if (pattern.EndsWith('|')) (pattern, atEnd) = (pattern[..^1], true);
    if (pattern.Contains(' ')) return null;
    if (!atHost && !atStart) pattern = pattern.TrimStart('*');
    if (!atEnd) pattern = pattern.TrimEnd('*');
    if (pattern == "" && onlyOn == null && page.Count == 0) return null;
    if (!matchesCase) pattern = pattern.ToLowerInvariant();
    return (new() {
      Parts = Stars().Split(pattern), AtHost = atHost && pattern != "", AtStart = atStart && pattern != "", AtEnd = atEnd, MatchesCase = matchesCase,
      Kinds = only != 0 ? only : Kind.All & ~not, IsThird = third, OnlyOn = onlyOn, NotOn = notOn,
    }, page);
  }
  [GeneratedRegex(@"\*+")] private static partial Regex Stars();
  [GeneratedRegex(@"[$,](popup|document)(,|$)")] private static partial Regex PageOnly();

  // MARK: Questions

  /// If what a page loads is an ad. `from` is the page or frame that asks for it.
  public bool Blocks(Uri url, Uri? from, Kind kind) => Address.IsWeb(url) || url.Scheme is "ws" or "wss" ? Fits(block, url, from, kind) && !Fits(allow, url, from, kind) : false;

  private static bool Fits(Index index, Uri url, Uri? from, Kind kind) {
    var text = url.AbsoluteUri;
    var lower = text.ToLowerInvariant();
    var host = url.Scheme.Length + 3;
    if (url.UserInfo != "") host += url.UserInfo.Length + 1;
    var page = from?.Host.ToLowerInvariant() ?? "";
    var words = new HashSet<string>();
    for (var at = 0; at < lower.Length;) {
      if (!IsWord(lower[at])) { at++; continue; }
      var end = at;
      while (end < lower.Length && IsWord(lower[end])) end++;
      if (end - at > 1) words.Add(lower[at..end]);
      at = end;
    }
    return index.Fits(text, lower, words, host, Math.Min(lower.Length, host + url.Host.Length), page, page != "" && Sites.Owner(url) != Sites.Owner(page), kind);
  }

  private readonly ConcurrentDictionary<string, string> made = [];

  /// The styles that hide what is left of ads on a page.
  public string Styles(Uri page) {
    if (Fits(showAll, page, page, Kind.All)) return "";
    var isBare = Fits(showGeneric, page, page, Kind.All);
    if (made.Count > 50) made.Clear();
    return made.GetOrAdd(page.Host.ToLowerInvariant() + isBare, _ => {
      var css = new StringBuilder(isBare ? "" : common);
      HashSet<string> keep = [], own = [];
      var parts = page.Host.ToLowerInvariant().Split('.');
      for (var at = 0; at < parts.Length; at++) {
        var site = string.Join('.', parts[at..]);
        if (exceptOn.TryGetValue(site, out var except)) keep.UnionWith(except);
        if (shown.TryGetValue(site, out var visible)) keep.UnionWith(visible);
        if (specific.TryGetValue(site, out var hidden)) own.UnionWith(hidden);
      }
      if (!isBare) foreach (var selector in notEverywhere) if (generic.Contains(selector) && !keep.Contains(selector)) css.Append(selector).Append(hide);
      foreach (var selector in own) if (!keep.Contains(selector)) css.Append(selector).Append(hide);
      return css.ToString();
    });
  }

  // MARK: Sites that are only there for ads

  /// From lines such as `||ads.example^`. One that starts with @ is fine, though the site it is part of is not.
  public static HashSet<string> AdSites(string text) {
    var sites = new HashSet<string>();
    foreach (var raw in text.Split('\n')) {
      var line = raw.Trim();
      var isException = line.StartsWith("@@");
      if (isException) line = line[2..];
      var end = line.IndexOf('^');
      if (!line.StartsWith("||") || end < 0) continue;
      string host = line[2..end].ToLowerInvariant(), rest = line[(end + 1)..];
      if (!host.Contains('.') || host.AsSpan().IndexOfAny("/*:") >= 0) continue;
      if (rest != "" && !(rest[0] == '$' && rest[1..].Split(',').All(option => option is "popup" or "document" or "third-party"))) continue;
      sites.Add((isException ? "@" : "") + host);
    }
    return sites;
  }

  /// If a page is sending someone to such a site. Moving around in it is fine.
  public static bool IsAdSite(string host, string? page, params HashSet<string>[] lists) {
    var parts = host.ToLowerInvariant().Split('.');
    for (var at = 0; at < parts.Length; at++) {
      var site = string.Join('.', parts[at..]);
      var isFine = lists[0].Contains("@" + site) && !lists[0].Contains(site);
      if (!isFine && !lists.Any(list => list.Contains(site))) continue;
      return !isFine && !IsPart(site, page?.ToLowerInvariant() ?? "");
    }
    return false;
  }
}
