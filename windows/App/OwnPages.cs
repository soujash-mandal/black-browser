using System.Text.Json;
using System.Text.RegularExpressions;
using System.Windows;
using Microsoft.Web.WebView2.Core;

namespace SimpleBrowser;

/// <summary>The app's own pages, such as simple-browser://collections. They are in Pages, and get what they show from here.</summary>
static partial class OwnPages {
  /// Saved videos come from this name, which nobody else can have. Only the collections page may load them.
  public const string VideoHost = "saved.simple-browser.invalid";
  private const int chunk = 4 << 20;
  private const string csp = "default-src 'none'; script-src simple-browser:; style-src simple-browser:; img-src simple-browser: data: blob:; media-src https://" + VideoHost;
  private static readonly Dictionary<string, string> kinds = new() { [".html"] = "text/html", [".css"] = "text/css", [".js"] = "text/javascript", [".png"] = "image/png", [".mp4"] = "video/mp4", [".m4v"] = "video/mp4", [".mov"] = "video/mp4", [".m4a"] = "audio/mp4", [".mp3"] = "audio/mpeg", [".aac"] = "audio/aac", [".wav"] = "audio/wav", [".flac"] = "audio/flac" };

  // MARK: Files

  public static async void Answer(Tab tab, CoreWebView2WebResourceRequestedEventArgs e, Uri url) {
    var environment = tab.Core!.Environment;
    void Send(byte[]? data, string kind, string headers = "") => e.Response = data == null
      ? environment.CreateWebResourceResponse(null, 404, "Not Found", "Access-Control-Allow-Origin: simple-browser://collections")
      : environment.CreateWebResourceResponse(new MemoryStream(data), 200, "OK", $"Content-Type: {kind}; charset=utf-8\r\nContent-Security-Policy: {csp}\r\nX-Content-Type-Options: nosniff\r\nCache-Control: no-store{headers}");
    if (url.Host == VideoHost) {
      if (OwnPage.Name(tab.Place) != "collections" || Video(Uri.UnescapeDataString(url.AbsolutePath.TrimStart('/'))) is not { } video) { Send(null, ""); return; }
      var wait = e.GetDeferral();
      try {
        var (from, to) = Range(e.Request.Headers.Contains("Range") ? e.Request.Headers.GetHeader("Range") : "", video.Size);
        var data = from > to ? null : await Task.Run(() => {
          using var file = File.OpenRead(video.File);
          file.Position = from;
          var part = new byte[to - from + 1];
          file.ReadExactly(part);
          return part;
        });
        e.Response = data == null ? environment.CreateWebResourceResponse(null, 416, "Range Not Satisfiable", $"Content-Range: bytes */{video.Size}")
          : environment.CreateWebResourceResponse(new MemoryStream(data), 206, "Partial Content", $"Content-Type: {kinds[Path.GetExtension(video.File).ToLowerInvariant()]}\r\nContent-Length: {data.Length}\r\nContent-Range: bytes {from}-{to}/{video.Size}\r\nAccept-Ranges: bytes\r\nAccess-Control-Allow-Origin: simple-browser://collections\r\nCache-Control: no-store");
      } catch (Exception error) when (error is IOException or UnauthorizedAccessException) { Send(null, ""); } finally { wait.Complete(); }
      return;
    }
    var path = url.AbsolutePath;
    if (path is "" or "/") Send(Embedded.Data("page.html") is { } page ? System.Text.Encoding.UTF8.GetBytes(System.Text.Encoding.UTF8.GetString(page).Replace("PAGE", OwnPage.Name(url) ?? "").Replace("PLAYER", OwnPage.Name(url) == "collections" ? "<script src=\"/player.js\"></script>" : "")) : null, "text/html");
    else if (path.StartsWith("/icon/")) Send(SiteIcon.Data(Uri.UnescapeDataString(path[6..])), "image/png");
    else if (path.StartsWith("/picture/")) Send(Picture().IsMatch(path[9..]) && File.Exists(Path.Combine(Collections.PictureFolder, path[9..])) ? File.ReadAllBytes(Path.Combine(Collections.PictureFolder, path[9..])) : null, "image/jpeg");
    else if (path == "/favicon.ico") Send(null, "");
    else if (kinds.TryGetValue(Path.GetExtension(path), out var kind) && Embedded.Data(path[1..]) is { } file) Send(file, kind);
    else if (path == "/icons.js") Send(System.Text.Encoding.UTF8.GetBytes("const icons = " + JsonSerializer.Serialize(Embedded.Text("icons.txt").Split('\n', StringSplitOptions.RemoveEmptyEntries).ToDictionary(line => line[..line.IndexOf(' ')], line => line[(line.IndexOf(' ') + 1)..]))), "text/javascript");
    else Send(null, "");
  }

  [GeneratedRegex(@"^[0-9a-f]{32}(-frame)?-[0-9a-f]{6}\.jpg$")] private static partial Regex Picture();
  [GeneratedRegex(@"^bytes=(\d*)-(\d*)$")] private static partial Regex Bytes();

  /// The engine asks again for the rest, so a long video is never read all at once.
  public static (long From, long To) Range(string header, long size) {
    var match = Bytes().Match(header);
    long from = 0, to = size - 1;
    if (match.Success && match.Groups[1].Value == "" && long.TryParse(match.Groups[2].Value, out var last)) from = Math.Max(0, size - last);
    else if (match.Success) {
      if (long.TryParse(match.Groups[1].Value, out var start)) from = start;
      if (long.TryParse(match.Groups[2].Value, out var end)) to = Math.Min(to, end);
    }
    return (from, Math.Min(to, from + chunk - 1));
  }

  /// From its name, such as youtube.com/Some title 720p.mp4. Nothing that leads out of the folder.
  private static SavedVideo? Video(string name) => name.Split('/') is [var site, var file] && Path.GetFileName(site) == site && Path.GetFileName(file) == file && !site.StartsWith('.') && site != "" && file != ""
    ? VideoLibrary.At(Path.Combine(VideoLibrary.Folder, site, file)) : null;

  // MARK: To the pages

  private static IEnumerable<Tab> Open(string page) => App.Now.Browsers.SelectMany(browser => browser.Tabs).Where(tab => tab.Core != null && OwnPage.Name(tab.Place) == page);
  private static void Send(Tab tab, object message) { try { tab.Core?.PostWebMessageAsJson(JsonSerializer.Serialize(message, Files.Json)); } catch (Exception error) when (error is InvalidOperationException or System.Runtime.InteropServices.COMException) { } }

  private static readonly HashSet<string> due = [];

  /// Once for many changes at the same moment.
  private static void Later(string what, Action run) {
    if (due.Add(what)) App.Now.Dispatcher.BeginInvoke(System.Windows.Threading.DispatcherPriority.Background, () => { due.Remove(what); run(); });
  }

  public static void Listen() {
    History.Shared.Changed += () => Later("history", () => { foreach (var tab in Open("history")) Send(tab, new { show = "changed" }); });
    Collections.Shared.Changed += () => Later("collections", () => { foreach (var tab in Open("collections")) SendCollections(tab); });
    CardDownloads.Changed += () => Later("progress", () => { foreach (var tab in Open("collections")) Send(tab, new { show = "progress", items = Progress() }); });
    void Settings() => Later("settings", () => { foreach (var tab in Open("settings")) SendSettings(tab); });
    SimpleBrowser.Settings.Shared.AdsChanged += Settings;
    SimpleBrowser.Settings.Shared.SearchChanged += Settings;
    Theme.Changed += Settings;
  }

  private static void SendSettings(Tab tab) => Send(tab, new {
    show = "settings", themes = Theme.All.Select(theme => new { id = theme.Id, title = theme.Title }), theme = Theme.Chosen, engines = SearchEngine.All.Select(engine => new { id = engine.Id, title = engine.Title }), engine = SearchEngine.Chosen.Id, sites = Settings.Shared.SitesWithAds,
    folder = VideoLibrary.Folder, version = Update.Running, update = Update.Waiting, hasToWait = Update.HasToWait });

  private static void SendHistory(Tab tab, string text, int count, int number) {
    var found = History.Shared.Search(text).ToList();
    Send(tab, new {
      show = "history", number, total = found.Count,
      visits = found.Take(count).Select(visit => { var last = visit.Last.ToLocalTime(); return new { url = visit.Url.AbsoluteUri, title = visit.Title, address = visit.Short, site = Sites.Name(visit.Url.Host), day = Day(last), time = last.ToString("t") }; }) });
  }

  private static string Day(DateTime date) => date.Date == DateTime.Today ? "Today" : date.Date == DateTime.Today.AddDays(-1) ? "Yesterday" : date.ToString("D");

  private static Dictionary<string, object> Progress() {
    var all = new Dictionary<string, object>();
    foreach (var item in Collections.Shared.Items) if (CardDownloads.For(item.Link?.Id) is { IsRunning: true } download)
      all[item.Id] = new { text = download.Now.Step == VideoDownload.Step.Finishing ? "Finishing…" : VideoPanel.Text(download.Now.Progress, download.TimeLeft), part = download.Now.Progress };
    return all;
  }

  private static object About(SavedVideo video) => new {
    name = video.Name, url = $"https://{VideoHost}/{Uri.EscapeDataString(video.Site)}/{Uri.EscapeDataString(video.FileName)}?{video.Size}", title = video.Title, site = video.Site, quality = video.Quality, isSound = video.IsSound,
    seconds = Settings.Shared.VideoPlace(video.Name)?[0], volume = Settings.Shared.VideoVolume };

  private static void SendCollections(Tab tab) {
    var store = Collections.Shared;
    object Row(string site) => new { site, count = store.Of(site).Count() };
    bool IsThere(string? id) => id != null && (store.Folders.Any(folder => folder.Id == id) || store.Has(id));
    if (!IsThere(store.Last)) store.Last = store.Folders.Where(folder => folder.IsOpen).SelectMany(Collections.SitesIn).Concat(store.LooseSites).FirstOrDefault() ?? store.Folders.FirstOrDefault()?.Id;
    var folder = store.Folders.FirstOrDefault(folder => folder.Id == store.Last);
    var sites = folder != null ? Collections.SitesIn(folder) : store.Last != null ? [store.Last] : [];
    Send(tab, new {
      show = "collections", chosen = store.Last,
      folders = store.Folders.Select(folder => new { id = folder.Id, name = folder.Name, isOpen = folder.IsOpen, sites = Collections.SitesIn(folder).Select(Row) }),
      loose = store.LooseSites.Select(Row),
      sections = sites.Select(site => new { site, items = store.Of(site).Select(item => new {
        id = item.Id, title = item.Title, site = item.Site, about = item.Video is { } video ? VideoLibrary.SizeText(video.Size) : "Link", hasLink = item.Link != null, hasVideo = item.Link?.HasVideo == true,
        seconds = item.Link?.Seconds, pictures = item.Pictures, isGood = item.Link is { Marks.Count: > 0, IsGeneric: not true, Picture: not null }, needsFrame = item.Link is { Frame: null },
        video = item.Video == null ? null : About(item.Video), kind = item.Video == null ? "" : item.Video.IsSound ? "Sound" : item.Video.Quality, part = item.Video == null ? 0 : Settings.Shared.VideoPlace(item.Video.Name)?[1] ?? 0 }) }),
      progress = Progress() });
  }

  // MARK: What the app asks of the collections page

  private static readonly Dictionary<Tab, List<object>> waiting = []; // Until the page is there
  private static void Tell(Tab tab, object message) {
    tab.Click("0"); // So that a video may start with its sound
    if (isReady.Contains(tab) && OwnPage.Name(tab.Place) == "collections" && !tab.IsLoading) Send(tab, message);
    else if (waiting.TryGetValue(tab, out var all)) all.Add(message); else waiting[tab] = [message];
  }
  private static readonly HashSet<Tab> isReady = [];

  public static void Play(Tab tab, SavedVideo video) => Tell(tab, new { show = "play", video = About(video) });
  public static void ClosePlayer(Tab tab) => Send(tab, new { show = "cards" });
  public static void Rename(Tab tab, string id) => Tell(tab, new { show = "rename", id });

  public static void Choose(Tab tab, string id) {
    var store = Collections.Shared;
    if (store.FolderOf(id) is { IsOpen: false } folder) store.SetOpen(folder.Id, true);
    store.Last = id;
    Tell(tab, new { show = "cards" });
    if (isReady.Contains(tab)) SendCollections(tab);
  }

  private static (string Id, string? Site, string? Before)? made; // A new folder that gets its first name

  public static void AddFolder(Tab tab, string? site = null) {
    var store = Collections.Shared;
    var before = site == null ? null : store.FolderOf(site)?.Id;
    var id = store.AddFolder();
    if (site != null) store.Move(site, id);
    made = (id, site, before);
    if (isReady.Contains(tab)) SendCollections(tab);
    Rename(tab, id);
  }

  public static void AskForSite(Tab tab, Browser browser, string folder) {
    if (Ask.Text(browser, "Add a site", "What you save from it goes in this folder, for example example.com.", yes: "Add") is not { } text) return;
    if (Address.Url(text.Trim()) is not { } url || !Address.IsWeb(url) || !(url.Host.Contains('.') || url.Host == "localhost")) { browser.ShowNote($"“{text}” is not a web address"); return; }
    var site = VideoLibrary.Site(url);
    Collections.Shared.Move(site, folder);
    Choose(tab, site);
  }

  public static void AskToDelete(Browser browser, string site) {
    var items = Collections.Shared.Of(site).ToList();
    var videos = items.Count(item => item.Video != null);
    if (items.Count > 0 && !Ask.Yes(browser, $"Delete the collection of {site}?", $"{items.Count} saved {(items.Count == 1 ? "item" : "items")} will be deleted." + (videos == 0 ? "" : $" {(videos == 1 ? "1 video goes" : $"{videos} videos go")} to the Recycle Bin."), "Delete")) return;
    browser.ShowNote("Deleted", undo: Collections.Shared.DeleteSite(site));
  }

  public static void Forget(Tab tab) { waiting.Remove(tab); isReady.Remove(tab); }

  // MARK: From the pages

  /// Never while the engine waits for an answer, as some of it opens a menu or a question.
  public static void Hear(Tab tab, Browser browser, string json) => browser.Dispatcher.BeginInvoke(() => {
    try { if (!browser.IsClosed && browser.Tabs.Contains(tab)) Do(tab, browser, JsonDocument.Parse(json).RootElement); } catch (Exception error) when (error is JsonException or KeyNotFoundException or InvalidOperationException or FormatException) { Files.Log("A page said something odd", error); }
  });

  private static void Do(Tab tab, Browser browser, JsonElement message) {
    string Text(string key) => message.TryGetProperty(key, out var value) && value.ValueKind == JsonValueKind.String ? value.GetString()! : "";
    double Number(string key) => message.TryGetProperty(key, out var value) && value.ValueKind == JsonValueKind.Number ? value.GetDouble() : 0;
    bool Is(string key) => message.TryGetProperty(key, out var value) && value.ValueKind == JsonValueKind.True;
    Rect Place() { var place = message.GetProperty("place").EnumerateArray().Select(number => number.GetDouble()).ToArray(); return new(place[0], place[1], Math.Max(0, place[2]), Math.Max(0, place[3])); }
    var store = Collections.Shared;
    var item = store.Item(Text("id"));
    switch (Text("do")) {
      // Every page
      case "ready":
        isReady.Add(tab);
        if (tab.Own == "settings") SendSettings(tab);
        if (tab.Own != "collections") break;
        store.Refresh();
        SendCollections(tab);
        if (!waiting.Remove(tab, out var all)) break;
        tab.Click("0"); // So that a video may start with its sound
        foreach (var one in all) Send(tab, one);
        break;
      case "open" when Address.Parse(Text("url")) is { } url && Address.IsWeb(url): if (Is("newTab")) browser.NewTab(); browser.Open(url); break;
      case "clearHistory": App.Now.ClearHistory(browser); break;
      // History
      case "history": SendHistory(tab, Text("text"), (int)Number("count"), (int)Number("number")); break;
      case "forget": History.Shared.Remove(Text("url")); break;
      // Settings
      case "settings": SendSettings(tab); break;
      case "theme" when Theme.All.Any(theme => theme.Id == Text("id")): Theme.Chosen = Text("id"); break;
      case "engine" when SearchEngine.All.Any(engine => engine.Id == Text("id")): Settings.Shared.SearchEngine = Text("id"); break;
      case "blockAds": Settings.Shared.BlockAds(Text("site")); break;
      case "downloads": Explorer.OpenDownloads(); break;
      case "update": App.Now.UpdateApp(browser); break;
      // Collections: the list
      case "choose": store.Last = Text("id"); SendCollections(tab); break;
      case "fold": store.SetOpen(Text("id"), Is("isOpen")); break;
      case "newFolder": AddFolder(tab); break;
      case "rename": made = null; store.Rename(Text("id"), Text("name")); SendCollections(tab); break;
      case "keepName": // Typing its name was cancelled, so a new folder goes again
        if (made is { } folder && folder.Id == Text("id")) { if (folder.Site != null) store.Move(folder.Site, folder.Before); store.DeleteFolder(folder.Id); }
        made = null;
        SendCollections(tab);
        break;
      case "move" when store.Has(Text("site")): store.Move(Text("site"), store.Folders.FirstOrDefault(one => one.Id == Text("to"))?.Id); break;
      case "rowMenu": browser.Open(Menus.ForRow(tab, browser, Text("id")), browser.Space, Place(), isLeft: Is("isLeft")); break;
      // The cards
      case "openItem" when item != null:
        if (item.Video is { } video && (!Is("asPage") || item.Link == null)) Play(tab, video);
        else if (item.Link != null) { browser.NewTab(); browser.Open(item.Link.Address); }
        break;
      case "itemMenu" when item != null: browser.Open(Menus.ForCard(tab, browser, item, Place()), browser.Space, Place(), isLeft: Is("isLeft")); break;
      case "download" when item?.Link != null: browser.OpenPanel(CardDownloads.Start(item.Link, browser), item, Place()); break;
      case "stop" when item?.Link != null: CardDownloads.For(item.Link.Id)?.Stop(); break;
      case "delete" when item != null: browser.ShowNote("Deleted", undo: store.Delete([item])); break;
      case "frame" when item?.Link is { Frame: null } link && Text("data") is { } data && data.StartsWith("data:image/jpeg;base64,") && data.Length < 4_000_000: Pictures.KeepFrame(Convert.FromBase64String(data[23..]), link); break;
      // The player
      case "player": tab.IsPlayerOpen = Is("isOpen"); browser.Update(); if (!Is("isOpen")) SendCollections(tab); break;
      case "place" when Video(Text("name")) is { } played: Settings.Shared.SetVideoPlace(played.Name, Number("seconds"), Number("length")); break;
      case "volume": Settings.Shared.VideoVolume = Number("volume"); break;
      case "front": browser.Present(tab); browser.Activate(); break; // The floating video went back to its tab
      case "playerMenu" when Video(Text("name")) is { } shown: browser.Open(Menus.ForPlayer(browser, shown), browser.Space, Place(), isLeft: true); break;
      case "note": browser.ShowNote(Text("text")); break;
    }
  }
}
