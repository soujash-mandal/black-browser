using System.Text.RegularExpressions;

namespace SimpleBrowser;

/// <summary>The app's own pages, such as simple-browser://collections.</summary>
static class OwnPage {
  public const string Scheme = "simple-browser";
  public static readonly string[] All = ["home", "collections", "history", "settings"];

  public static bool Has(Uri? url) => url?.Scheme == Scheme;
  public static Uri Url(string name) => new($"{Scheme}://{name}/");
  public static string Title(string name) => name == "home" ? "New Tab" : char.ToUpperInvariant(name[0]) + name[1..];
  public static string Icon(string name) => name switch { "home" => "home", "collections" => "stack", "history" => "clock", _ => "settings" };

  /// Its name, or nothing if there is no such page.
  public static string? Name(Uri? url) => Has(url) && url!.AbsolutePath is "" or "/" && url!.Query == "" && url.Fragment == "" && url.UserInfo == "" && url.IsDefaultPort && All.Contains(url.Host) ? url.Host : null;
}

/// <summary>Where words typed in the address field go, for the whole app. The id is also the name of the logo's file, and the text goes at the end of the address.</summary>
sealed record SearchEngine(string Id, string Title, string Address) {
  public static readonly SearchEngine[] All = [
    new("duckduckgo", "DuckDuckGo", "https://duckduckgo.com/?q="), new("google", "Google", "https://www.google.com/search?q="),
    new("bing", "Bing", "https://www.bing.com/search?q="), new("brave", "Brave Search", "https://search.brave.com/search?q=")];
  public static SearchEngine Chosen => All.FirstOrDefault(engine => engine.Id == Settings.Shared.SearchEngine) ?? All[0];
}

/// <summary>What is typed in the address field.</summary>
static partial class Address {
  public static bool IsSearch(Uri? url) => url?.AbsoluteUri.StartsWith(SearchEngine.Chosen.Address, StringComparison.Ordinal) ?? true;

  public static Uri? Parse(string? text) => Uri.TryCreate(text, UriKind.Absolute, out var url) ? url : null;
  public static bool IsWeb(Uri? url) => url is { IsAbsoluteUri: true } && (url.Scheme == "http" || url.Scheme == "https");

  /// An address, or else a search. Nothing if it is empty.
  public static Uri? Typed(string text) {
    text = text.Trim();
    return text == "" ? null : From(text) ?? new Uri(SearchEngine.Chosen.Address + Uri.EscapeDataString(text));
  }

  private const string word = @"[\p{L}\p{M}\p{N}_-]+", name = @"(?![\d.]+(?:[:/?#]|$))" + word; // Not a number, such as 3.14 or 24/7
  private const string host = @"\[[0-9a-f:.]+\]|\d{1,3}(?:\.\d{1,3}){3}|localhost|" + name + @"(?:\." + word + @")+\.?|" + name + @"(?=:\d|/)";
  [GeneratedRegex(@"^(?:https?://|" + OwnPage.Scheme + @"://|(?!mailto:)(?:[^\s@/?#]+@)?(?:" + host + @")(?::\d{1,5})?(?:[/?#]|$))", RegexOptions.IgnoreCase | RegexOptions.CultureInvariant)]
  private static partial Regex Form();

  /// A plain word is a search. It is an address with a dot, a port or a slash after it.
  public static Uri? From(string text) => Form().IsMatch(text) ? Url(text) : null;

  [GeneratedRegex("^[a-z][a-z0-9+.-]*://", RegexOptions.IgnoreCase)] private static partial Regex Start();
  [GeneratedRegex(@"^\d+(\.\d+){3}$")] private static partial Regex Numbers();

  /// Nothing if the text is not an address. It never searches.
  public static Uri? Url(string text) {
    if (text == "" || text.Any(char.IsWhiteSpace)) return null;
    if (Start().IsMatch(text)) {
      if (!Uri.TryCreate(text, UriKind.Absolute, out var url)) return null;
      if (OwnPage.Name(url) is { } own) return OwnPage.Url(own);
      return IsWeb(url) && url.Host != "" ? url : null;
    }
    if (!Uri.TryCreate("http://" + text, UriKind.Absolute, out var plain) || plain.Host == "") return null;
    var isLocal = plain.Host == "localhost" || plain.Host.EndsWith(".localhost") || plain.HostNameType == UriHostNameType.IPv6 || Numbers().IsMatch(plain.Host);
    return isLocal ? plain : Uri.TryCreate("https://" + text, UriKind.Absolute, out var safe) ? safe : null;
  }

  [GeneratedRegex(@"^(?:https://|(?<start>http://))(?<start>[^/?#@]*@)?(?<start>www\.)?(?<name>\[[^\]]+\]|[^/?#:]+)(?<rest>.*)$", RegexOptions.Singleline)] private static partial Regex Whole();

  /// What comes before the site's name, the name, and the rest. Without https://, but one without encryption keeps its http://. Nothing if it is not the address of a website.
  public static (string Start, string Name, string End)? Parts(string address) => Parse(address) is { Host: not "" } && Whole().Match(address) is { Success: true } match
    ? (string.Concat(match.Groups["start"].Captures), match.Groups["name"].Value, match.Groups["rest"].Value) : null;

  /// As people type it: without https:// or www.
  public static string Shorten(string address) {
    foreach (var start in (string[])["https://", "http://", "www."]) if (address.StartsWith(start, StringComparison.OrdinalIgnoreCase)) address = address[start.Length..];
    return address.EndsWith('/') ? address[..^1] : address;
  }

  /// The title of a page without what YouTube adds to it.
  public static string CleanTitle(string title) => Extra().Replace(title, "");
  [GeneratedRegex(@"^\(\d+\+?\) | - YouTube$")] private static partial Regex Extra();
}

/// <summary>Which site an address belongs to.</summary>
static partial class Sites {
  /// The same with and without www.
  public static string Name(string? host) {
    host = host?.ToLowerInvariant() ?? "";
    return host.StartsWith("www.") ? host[4..] : host;
  }

  private static readonly HashSet<string> shared = [ // Each name in front of these belongs to someone else
    "github.io", "gitlab.io", "blogspot.com", "wordpress.com", "vercel.app", "netlify.app", "pages.dev", "workers.dev", "web.app", "firebaseapp.com",
    "herokuapp.com", "onrender.com", "fly.dev", "appspot.com", "cloudfront.net", "amazonaws.com", "azurewebsites.net", "b-cdn.net", "tumblr.com"];
  private static readonly HashSet<string> second = ["co", "com", "net", "org", "gov", "edu", "ac", "or", "ne", "go", "gob", "nic", "firm", "gen", "ind", "res", "mil", "sch", "ltd", "plc", "me"];

  /// The part of a host that one owner has, such as example.co.in for www.example.co.in.
  public static string Owner(string host) {
    host = host.ToLowerInvariant().Trim('.');
    var parts = host.Split('.');
    if (parts.Length <= 2 || host.Contains(':') || int.TryParse(parts[^1], out _)) return host;
    var isLong = shared.Contains(string.Join('.', parts[^2..])) || parts[^1].Length == 2 && second.Contains(parts[^2]);
    return string.Join('.', parts[^(isLong ? 3 : 2)..]);
  }
  public static string Owner(Uri url) => Owner(url.Host);

  [GeneratedRegex("^[A-Za-z0-9_-]{6,20}$")] private static partial Regex VideoId();

  /// The same video has several addresses there.
  public static string? YouTubeId(Uri url) {
    var host = Name(url.Host);
    var path = url.AbsolutePath.Split('/', StringSplitOptions.RemoveEmptyEntries);
    string? id = null;
    if (host == "youtu.be") id = path.FirstOrDefault();
    else if (host == "youtube.com" || host.EndsWith(".youtube.com")) {
      if (path is ["watch"]) id = Query(url).FirstOrDefault(part => part.Name == "v").Value;
      else if (path is ["shorts" or "embed" or "live", var video]) id = video;
    }
    return id != null && VideoId().IsMatch(id) ? id : null;
  }

  /// The parts after the question mark. What stands for each is as it was written.
  public static IEnumerable<(string Name, string Value, string Whole)> Query(Uri url) =>
    url.Query.TrimStart('?').Split('&', StringSplitOptions.RemoveEmptyEntries).Select(part => {
      var at = part.IndexOf('=');
      return (Uri.UnescapeDataString(at < 0 ? part : part[..at]), at < 0 ? "" : Uri.UnescapeDataString(part[(at + 1)..]), part);
    });

  /// The address without what only tells where someone came from.
  public static Uri Clean(Uri url) {
    var isYouTube = YouTubeId(url) != null;
    var left = Query(url).Where(part => {
      var name = part.Name.ToLowerInvariant();
      return isYouTube ? name == "v" : !name.StartsWith("utm_") && name is not ("fbclid" or "gclid" or "si" or "igsh");
    }).Select(part => part.Whole);
    return new UriBuilder(url) { Fragment = "", UserName = "", Password = "", Query = string.Join('&', left) }.Uri;
  }

  /// The same for every address of one page.
  public static string Key(Uri url) {
    if (YouTubeId(url) is { } id) return "youtube " + id;
    url = Clean(url);
    return Name(url.Host) + (url.IsDefaultPort ? "" : ":" + url.Port) + url.AbsolutePath.TrimEnd('/') + url.Query;
  }
}

/// <summary>Which sites a page may open in a new tab without being asked.</summary>
static class NewTabs {
  /// These sites need the page that opened them, to sign in or to pay.
  private static readonly HashSet<string> trusted = [
    "accounts.google.com", "appleid.apple.com", "idmsa.apple.com", "login.microsoftonline.com", "login.live.com", "login.microsoft.com", "github.com",
    "gitlab.com", "www.facebook.com", "m.facebook.com", "x.com", "api.x.com", "twitter.com", "api.twitter.com", "www.linkedin.com", "discord.com",
    "slack.com", "id.twitch.tv", "accounts.spotify.com", "login.yahoo.com", "www.paypal.com", "checkout.stripe.com", "hooks.stripe.com",
    "connect.stripe.com", "js.stripe.com", "api.razorpay.com", "checkout.razorpay.com", "pay.google.com", "payments.amazon.com", "secure.payu.in"];

  /// What someone last clicked on a page. No link if it wasn't a normal link or form.
  public sealed record Press(Uri? Link, bool IsForm) {
    public Uri? Card { get; init; } // For a right-click on a card, next to its link or on what lies over it
    public bool IsVideo { get; init; } // If that card is about a video
  }

  /// If it is what someone clicked. Without a word from the page's script, the browser's own opinion counts.
  public static bool IsAsked(Uri url, Press? press, bool wasClicked) =>
    press == null ? wasClicked : press.Link != null && Plain(press.Link, press.IsForm) == Plain(url, press.IsForm);

  private static string Plain(Uri url, bool isForm) {
    var text = url.GetComponents(isForm ? UriComponents.SchemeAndServer | UriComponents.Path : UriComponents.HttpRequestUrl, UriFormat.UriEscaped); // Of a form, not what was filled in
    return text;
  }

  public static bool IsFine(Uri url, Uri? page, Settings settings) {
    if (!Address.IsWeb(url) || page == null || page.Host == "" || !settings.BlocksAds(page)) return true;
    string from = Sites.Owner(page), to = Sites.Owner(url);
    return from == to || trusted.Contains(url.Host.ToLowerInvariant()) || settings.MayOpen(from, to);
  }
}
