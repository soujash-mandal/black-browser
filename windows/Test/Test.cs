using System.Diagnostics;
using System.Net;
using System.Runtime.CompilerServices;
using System.Runtime.InteropServices;
using System.Text.Json;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using Microsoft.Web.WebView2.Core;

namespace SimpleBrowser;

/// <summary>Uses the app by itself on a real Windows, with real keys and clicks, on pages of its own and a few public sites. It is not in the normal app.
/// Everything it makes goes in the folder of SIMPLE_BROWSER_TEST.</summary>
static partial class Test {
  [LibraryImport("user32.dll")] private static partial void mouse_event(uint what, int x, int y, int data, nint more);
  [LibraryImport("user32.dll")] private static partial void keybd_event(byte key, byte scan, uint what, nint more);
  [LibraryImport("user32.dll")] [return: MarshalAs(UnmanagedType.Bool)] private static partial bool SetCursorPos(int x, int y);

  private static readonly string folder = Environment.GetEnvironmentVariable("SIMPLE_BROWSER_TEST") ?? Path.Combine(Path.GetTempPath(), "simple-browser-test");
  private static int shots;
  private static Browser B => App.Now.Browsers[0];
  private static Tab T => B.Active;
  private const string Home = "http://localhost:8123", Other = "http://other.example.localhost:8123";

  private static void Say(string line) { lock (folder) File.AppendAllText(Path.Combine(folder, "log.txt"), line + "\n"); }
  private static void Check(string name, bool isOk, object? found = null) => Say((isOk ? "ok   " : "FAIL ") + name + (isOk || found == null ? "" : $" [{found}]"));

  [ModuleInitializer] internal static void Begin() {
    Directory.CreateDirectory(folder);
    Trace.Listeners.Add(new TextWriterTraceListener(Path.Combine(folder, "trace.txt")));
    Trace.AutoFlush = true;
    new Thread(() => {
      while (Application.Current is not App { Browsers.Count: > 0 }) Thread.Sleep(100);
      Thread.Sleep(1500);
      Application.Current.Dispatcher.BeginInvoke(async () => {
        Serve();
        (B.Left, B.Top, B.Width, B.Height) = (0, 0, Math.Min(1000, SystemParameters.WorkArea.Width), Math.Min(720, SystemParameters.WorkArea.Height));
        var only = (Environment.GetEnvironmentVariable("SIMPLE_BROWSER_PARTS") ?? "").Split(',', StringSplitOptions.RemoveEmptyEntries);
        foreach (var (name, run) in parts) {
          if (only.Length > 0 && !only.Contains(name)) continue;
          Say("-- " + name);
          try { await run(); } catch (Exception error) { Check(name + " ended early", false, error); }
          foreach (var ask in Application.Current.Windows.OfType<Ask>().ToList()) ask.Close();
        }
        Say("finished");
        App.Now.Quit();
      });
    }) { IsBackground = true }.Start();
  }

  // MARK: The sites

  private static void Serve() {
    var server = new HttpListener();
    server.Prefixes.Add("http://*:8123/");
    server.Start();
    _ = Task.Run(async () => { while (true) { var one = await server.GetContextAsync(); _ = Task.Run(() => { try { Answer(one); } catch (Exception error) when (error is HttpListenerException or IOException) { } }); } });
  }

  private static void Answer(HttpListenerContext one) {
    var path = one.Request.Url!.AbsolutePath;
    var (kind, data) = ("text/html; charset=utf-8", Array.Empty<byte>());
    string Page(string title, string body) => $"<!doctype html><title>{title}</title><link rel=icon href=/icon.png><body style='font:16px sans-serif;margin:20px'>{body}";
    string? text = path switch {
      "/" => Page("Home page", $"""
        <h1>Home page</h1><p><a id=plain href=/second>Second page</a> <p><a id=blank target=_blank href=/second?blank>In a new tab</a>
        <p><a id=other target=_blank href={Other}/second>Another site</a> <p><button id=pop onclick="window.open('{Other}/popup')">Opens another site</button>
        <p><button id=alert onclick="alert('Hello there')">Alert</button> <button id=confirm onclick="document.title = 'Answer ' + confirm('Sure?')">Confirm</button>
        <p><a id=file href=/file.zip>A file</a> <p><button id=full onclick="document.body.requestFullscreen()">Full screen</button>
        <div class=adsbygoogle id=ad style=height:20px>ad</div><div style=height:3000px></div>
        """),
      "/second" => Page("Second page", "<h1>Second page</h1><a id=back href=/>Home</a>"),
      "/video" => Page("A video page", "<h1>Video</h1><video id=v controls width=640 height=360 src=/video.mp4></video>"),
      "/frame" => Page("A framed video", $"<h1>Frame</h1><iframe width=700 height=420 allow='autoplay; picture-in-picture' src={Other}/video></iframe>"),
      "/popup" => Page("Popup", "popup"),
      _ => null,
    };
    if (text != null) data = System.Text.Encoding.UTF8.GetBytes(text);
    else if (path == "/icon.png") (kind, data) = ("image/png", Embedded.Data("google.png")!);
    else if (path == "/file.zip") { (kind, data) = ("application/zip", new byte[5000]); one.Response.AddHeader("Content-Disposition", "attachment; filename=file.zip"); }
    else if (path == "/secret" && one.Request.Headers["Authorization"] == null) { one.Response.StatusCode = 401; one.Response.AddHeader("WWW-Authenticate", "Basic realm=test"); }
    else if (path == "/secret") data = System.Text.Encoding.UTF8.GetBytes(Page("Secret page", one.Request.Headers["Authorization"]!));
    else if (path == "/video.mp4" && File.Exists(Path.Combine(folder, "video.mp4"))) {
      (kind, data) = ("video/mp4", File.ReadAllBytes(Path.Combine(folder, "video.mp4")));
      one.Response.AddHeader("Accept-Ranges", "bytes");
      if (one.Request.Headers["Range"] is { } range) {
        var (from, to) = OwnPages.Range(range, data.Length);
        one.Response.StatusCode = 206;
        one.Response.AddHeader("Content-Range", $"bytes {from}-{to}/{data.Length}");
        data = data[(int)from..(int)(to + 1)];
      }
    } else one.Response.StatusCode = 404;
    one.Response.ContentType = kind;
    one.Response.ContentLength64 = data.Length;
    if (one.Request.HttpMethod != "HEAD") one.Response.OutputStream.Write(data);
    one.Response.Close();
  }

  // MARK: Hands and eyes

  private static async Task<bool> Until(Func<bool> isSo, double seconds = 10) {
    for (var end = DateTime.UtcNow.AddSeconds(seconds); DateTime.UtcNow < end; await Task.Delay(100)) if (isSo()) return true;
    return isSo();
  }
  private static async Task<string> Js(string script, Tab? tab = null) { try { return await (tab ?? T).Core!.ExecuteScriptAsync(script).WaitAsync(TimeSpan.FromSeconds(8)); } catch (Exception error) { return "error: " + error.Message; } }

  private static async Task Keys(params byte[] keys) {
    foreach (var key in keys) { keybd_event(key, 0, 0, 0); await Task.Delay(20); }
    foreach (var key in keys.Reverse()) { keybd_event(key, 0, 2, 0); await Task.Delay(20); }
    await Task.Delay(300);
  }
  private static async Task Write(string text) {
    foreach (var c in text) await KeysOf(c);
    static async Task KeysOf(char c) {
      byte key = c switch { '.' => 0xBE, '/' => 0xBF, ':' => 0xBA, ' ' => 0x20, _ => (byte)char.ToUpperInvariant(c) };
      if (c == ':') keybd_event(0x10, 0, 0, 0);
      keybd_event(key, 0, 0, 0); keybd_event(key, 0, 2, 0);
      if (c == ':') keybd_event(0x10, 0, 2, 0);
      await Task.Delay(25);
    }
  }
  private const byte Control = 0x11, Shift = 0x10, Alt = 0x12, Enter = 0x0D, Escape = 0x1B;

  private static async Task Click(Point at, uint button = 2) {
    SetCursorPos((int)at.X, (int)at.Y);
    mouse_event(1, 1, 0, 0, 0);
    await Task.Delay(150);
    mouse_event(button, 0, 0, 0, 0);
    await Task.Delay(60);
    mouse_event(button * 2, 0, 0, 0, 0);
    await Task.Delay(700);
  }
  private static Point On(FrameworkElement view) => view.PointToScreen(new(view.ActualWidth / 2, view.ActualHeight / 2));
  private static async Task<Point> In(string id) {
    var place = JsonSerializer.Deserialize<double[]>(await Js($"(() => {{ const el = document.querySelector('{id}'); el.scrollIntoView({{ block: 'nearest' }}); const b = el.getBoundingClientRect(); return [b.x + b.width / 2, b.y + b.height / 2]; }})()"))!;
    return T.Page!.PointToScreen(new(place[0], place[1]));
  }

  private static async Task Shot(string name) {
    await Task.Delay(500);
    var screen = System.Windows.SystemParameters.PrimaryScreenWidth;
    using var process = Process.Start(new ProcessStartInfo("powershell", ["-NoProfile", "-Command", $"Add-Type -AssemblyName System.Drawing; $b = New-Object Drawing.Bitmap {(int)screen}, {(int)SystemParameters.PrimaryScreenHeight}; $g = [Drawing.Graphics]::FromImage($b); $g.CopyFromScreen(0, 0, 0, 0, $b.Size); $b.Save('{Path.Combine(folder, $"{++shots:00}-{name}.png")}')"]) { CreateNoWindow = true })!;
    await process.WaitForExitAsync();
  }

  private static async Task Go(string url, double seconds = 15) {
    B.Open(new Uri(url));
    await Until(() => !T.IsLoading && (T.Place != null || T.Error != ""), seconds);
    await Task.Delay(300);
  }
  private static object? Get(object on, string name) => on.GetType().GetField(name, (System.Reflection.BindingFlags)62)?.GetValue(on) ?? on.GetType().GetProperty(name, (System.Reflection.BindingFlags)62)?.GetValue(on);
  private static string Note => Get(B, "toast") is Toast { IsVisible: true } toast ? ((TextBlock)Get(toast, "text")!).Text : "";
  private static async Task CloseOthers() { while (B.Tabs.Count > 1) { B.Close(B.Tabs[^1]); await Task.Delay(100); } }

  // MARK: What is tried

  private static readonly (string, Func<Task>)[] parts = [
    ("pages", Pages), ("tabs", Tabs), ("bookmarks", Marks), ("home", AtHome), ("own pages", Own), ("ads", Ads), ("questions", Questions), ("files", FilesAndErrors), ("video", Videos), ("window", Windows), ("public sites", Sites_)];

  private static async Task Pages() {
    await Shot("start");
    B.FocusAddress();
    await Write("localhost:8123/");
    await Keys(Enter);
    Check("opens what is typed", await Until(() => T.Place?.AbsoluteUri == Home + "/" && !T.IsLoading, 40), $"{T.Place} {T.Error}");
    Say("engine " + T.Core?.Environment.BrowserVersionString);
    Check("title", await Until(() => T.Title == "Home page"), T.Title);
    Check("icon", await Until(() => T.Icon != null));
    Check("address shown", B.Row.Field.Text == Home + "/", B.Row.Field.Text);
    Check("history", History.Shared.Has("localhost"));
    await Shot("page");
    await Click(await In("#plain"));
    Check("a click on a link", await Until(() => T.Place?.AbsolutePath == "/second"), T.Place);
    Check("can go back", B.Row.Back.IsEnabled);
    await Click(On(B.Row.Back));
    Check("back", await Until(() => T.Place?.AbsolutePath == "/" && !T.IsLoading), T.Place);
    await Keys(Alt, 0x27);
    Check("Alt+Right is forward", await Until(() => T.Place?.AbsolutePath == "/second" && !T.IsLoading), T.Place);
    B.GoBack(); await Until(() => T.Place?.AbsolutePath == "/" && !T.IsLoading);
    await Js("window.mark = 1"); await Keys(Control, (byte)'R');
    await Until(() => !T.IsLoading); await Task.Delay(500);
    Check("Ctrl+R reloads, from within the page", await Js("window.mark === undefined") == "true");
    await Keys(Control, 0xBB); Check("Ctrl+plus zooms", T.Zoom > 1 && T.Page!.ZoomFactor > 1, T.Zoom); await Keys(Control, (byte)'0'); Check("back to normal size", T.Zoom == 1, T.Zoom);
    await Keys(Control, Shift, (byte)'C');
    await Task.Delay(1000); string copied; try { copied = Clipboard.GetText(); } catch (Exception error) { copied = error.Message; }
    Check("copies for AI", copied.Contains("Page: Home page") && copied.Contains("[Second page"), copied + " / " + Note);
    await Keys(Control, (byte)'D');
    Check("saves the page", await Until(() => Collections.Shared.Items.Any(item => item.Title == "Home page")) && await Until(() => B.Picker.IsOpen && B.Picker.Field.IsKeyboardFocused), Keyboard.FocusedElement);
    await Write("Music"); await Keys(Enter); await Write("Movies"); await Keys(Enter); await Task.Delay(300); await Shot("folders"); Check("in two folders", Collections.Shared.FoldersOf(Collections.Shared.Items[0]).Count() == 2);
    await Click(On(B.Picker.Rows[0].Row)); Check("out of one again", await Until(() => Collections.Shared.FoldersOf(Collections.Shared.Items[0]).Count() == 1) && B.Picker.IsOpen); await Keys(Escape); Check("Esc closes it", await Until(() => !B.Picker.IsOpen && B.IsActive));
    await Shot("saved");
    await Keys(Control, (byte)'L'); Check("Ctrl+L from the page", B.Row.Field.IsFocused);
    await Write("sec"); await Shot("suggestions"); Check("suggests", ((SuggestionList)Get(B, "suggestions")!).IsVisible); await Keys(Escape); await Keys(Escape);
    B.LeaveAddress();
  }

  private static async Task Tabs() {
    await Go(Home + "/");
    var first = T;
    await Click(await In("#blank"));
    Check("a link for a new tab", await Until(() => B.Tabs.Count == 2 && T != first && T.Place?.Query == "?blank"), $"{B.Tabs.Count} {T.Place}"); await CloseOthers();
    await Click(await In("#other"));
    Check("a clicked link to another site", await Until(() => B.Tabs.Count == 2 && T.Place?.Host == new Uri(Other).Host), $"{B.Tabs.Count} {T.Place} {Note}"); await CloseOthers();
    await Click(await In("#pop"));
    Check("a script's tab to another site waits", B.Tabs.Count == 1 && Note.StartsWith("Stopped a new tab"), $"{B.Tabs.Count} {Note}"); await Shot("held");
    await Click(await In("#plain"), 0x20);
    Check("middle click opens behind", await Until(() => B.Tabs.Count == 2) && T == first, B.Tabs.Count); await CloseOthers();
    var at = await In("#plain");
    keybd_event(Control, 0, 0, 0); await Click(at); keybd_event(Control, 0, 2, 0);
    Check("Ctrl+click opens behind", await Until(() => B.Tabs.Count == 2) && T == first && await Until(() => B.Tabs[1].Place?.AbsolutePath == "/second"), B.Tabs.Count); await Shot("behind"); await CloseOthers();
    await Click(await In("#plain"), 8); await Shot("right-click");
    await Keys(0x28); await Keys(Enter);
    Check("right-click has a new tab", await Until(() => B.Tabs.Count == 2, 4) && T == first, B.Tabs.Count); await Keys(Escape); await CloseOthers();
    await Keys(Control, (byte)'T'); Check("Ctrl+T", B.Tabs.Count == 2 && B.Row.Field.IsFocused, $"{B.Tabs.Count} {Keyboard.FocusedElement} active {B.IsActive}"); await Shot("new-tab");
    await Keys(Control, 0x09); Check("Ctrl+Tab", T == first); await Keys(Control, 0x09); await Keys(Control, (byte)'W'); Check("Ctrl+W", B.Tabs.Count == 1, B.Tabs.Count);
  }

  private static async Task Marks() {
    await CloseOthers(); await Go(Home + "/");
    var high = T.Page!.ActualHeight;
    await Click(On(B.Row.Star)); Check("the star adds a bookmark", Bookmarks.Shared.All is [{ Title: "Home page" }] && B.Marks.IsVisible, Bookmarks.Shared.All.Count); Check("the page makes room", high - T.Page.ActualHeight == 32, T.Page.ActualHeight - high);
    Bookmarks.Shared.Add(new("https://example.com/"), "Example"); Bookmarks.Shared.Add(new(Home + "/second"), "Second page"); await Shot("bookmarks");
    string Order() => string.Join(" ", Bookmarks.Shared.All.Select(one => one.Title[..1]));
    var (from, to) = (On(B.Marks.Items[0]), On(B.Marks.Items[2]));
    SetCursorPos((int)from.X, (int)from.Y); await Task.Delay(100); mouse_event(2, 0, 0, 0, 0);
    for (var i = 1; i <= 10; i++) { SetCursorPos((int)(from.X + (to.X + 30 - from.X) * i / 10), (int)from.Y + 3); await Task.Delay(40); }
    await Shot("bookmark-drag"); mouse_event(4, 0, 0, 0, 0); await Task.Delay(400);
    Check("drags to the end", Order() == "E S H", Order()); Check("and didn't open it", T.Place?.AbsolutePath == "/" && B.Tabs.Count == 1);
    await Click(On(B.Marks.Items[1])); Check("a click opens it", await Until(() => T.Place?.AbsolutePath == "/second"), T.Place);
    await Click(On(B.Marks.Items[2]), 0x20); Check("middle click opens it behind", await Until(() => B.Tabs.Count == 2) && T == B.Tabs[0], B.Tabs.Count); await CloseOthers();
    await Click(On(B.Marks.Items[0]), 8); await Shot("bookmark-menu"); Say($"keys go to {Keyboard.FocusedElement}, page {await Js("document.hasFocus()")}, {Native.GetFocus()} of {new System.Windows.Interop.WindowInteropHelper(B).Handle}"); for (var i = 0; i < 4; i++) await Keys(0x28); await Keys(Enter); Check("removes one from its menu", await Until(() => Order() == "S H", 4), Order() + Keyboard.FocusedElement); Check("the page has the keyboard again", await Js("document.hasFocus()") == "true", Keyboard.FocusedElement);
    await Keys(Control, Shift, (byte)'D'); Check("Ctrl+Shift+D removes it", Order() == "H" && Note == "Bookmark removed", Order() + Note);
    Bookmarks.Shared.Rename(Bookmarks.Shared.All[0].Id, " A new name "); Check("renames", B.Marks.Items[0].Bookmark.Title == "A new name");
    for (var i = 0; i < 45; i++) Bookmarks.Shared.Add(new($"https://site{i}.example/"), $"Site number {i}");
    await Task.Delay(300); Check("the rest is in a menu", B.Marks.Fits is > 20 and < 46, B.Marks.Fits); await Click(On(B.Marks.More)); await Shot("bookmarks-more"); await Keys(Escape);
    while (Bookmarks.Shared.All.Count > 0) Bookmarks.Shared.Remove(Bookmarks.Shared.All[0].Id);
    await Task.Delay(300); Check("no bookmarks, no bar", !B.Marks.IsVisible && T.Page.ActualHeight == high, T.Page.ActualHeight);
  }

  private static async Task AtHome() {
    await CloseOthers(); await Go(Home + "/second"); await Go(Home + "/");
    await Click(await In("h1")); await Keys(Control, Shift, (byte)'H');
    Check("Ctrl+Shift+H goes home", await Until(() => T.Place?.Host == "home" && !T.IsLoading) && T.IsEmpty && B.Home.IsVisible && !T.Page!.IsVisible, $"{T.Place} {T.IsEmpty}"); await Task.Delay(500);
    Check("ready to type there", B.Row.Field.IsKeyboardFocused && B.Row.Field.Text == "", $"{B.Row.Field.Text} {Keyboard.FocusedElement}"); await Shot("home");
    await Click(On(B.Home.Plus)); await Until(() => Application.Current.Windows.OfType<Ask>().Any()); await Write("localhost:8123/second"); await Keys(0x09); await Write("my page"); await Shot("add-shortcut"); await Keys(Enter);
    Check("adds a shortcut", await Until(() => Bookmarks.Shortcuts.All is [{ Title: "my page" }]), Bookmarks.Shortcuts.All.Count);
    Bookmarks.Shortcuts.Add(new("https://example.com/"), "Example"); await Task.Delay(300);
    await Click(On(B.Home.Tiles[0]), 8); await Shot("shortcut-menu"); await Keys(Escape);
    await Keys(Alt, 0x25); Check("Back returns to the page", await Until(() => T.Place?.AbsolutePath == "/" && T.Place.Host == "localhost" && T.Page!.IsVisible), T.Place); await Task.Delay(300); Check("and gives it the keyboard", await Js("document.hasFocus()") == "true" && B.Row.Field.Text == Home + "/", B.Row.Field.Text);
    await Keys(Alt, 0x27); Check("Forward is home again", await Until(() => T.IsEmpty && B.Home.IsVisible)); await Task.Delay(500);
    await Click(On(B.Home.Tiles[0])); Check("a shortcut opens", await Until(() => T.Place?.AbsolutePath == "/second" && T.Page!.IsVisible), T.Place);
    await Click(On(B.Row.Home)); await Until(() => T.IsEmpty && !T.IsLoading); await Click(On(B.Row.Reload)); await Task.Delay(800); Check("reload works at home", T.IsEmpty && T.Error == "", T.Error);
    await Click(On(B.Row.Collection)); Check("the button for Collections", await Until(() => T.Own == "collections"), T.Place);
    while (Bookmarks.Shortcuts.All.Count > 0) Bookmarks.Shortcuts.Remove(Bookmarks.Shortcuts.All[0].Id);
  }

  private static async Task Own() {
    foreach (var (key, name, word) in new[] { ((byte)'H', "history", "Second page"), ((byte)'J', "collections", "Home page"), ((byte)0xBC, "settings", "Search engine") }) {
      await Keys(Control, key);
      Check($"{name} opens", await Until(() => T.Own == name && !T.IsLoading) && T.Place?.Scheme == "simple-browser", $"{T.Place} {T.Error}");
      await Task.Delay(1000);
      var text = await Js("document.body.innerText"); Check($"{name} shows what it has", text.Contains(word), text); await Shot(name);
    }
    Check("its logos load", await Js("[...document.querySelectorAll('.pick > img')].every((i) => i.naturalWidth > 0)") == "true");
    await Js("window.log = []; for (const t of ['pointerdown', 'pointerup', 'click', 'keydown', 'change', 'toggle', 'blur']) addEventListener(t, (e) => log.push(t + ':' + (e.target.tagName ?? 'window') + (e.key ?? '')), true)");
    var list = await In("select"); Say($"list at {list}, page {T.Page!.PointToScreen(new())} {T.Page.ActualWidth}x{T.Page.ActualHeight}, window {On(B)}, active {B.IsActive}, keys {Keyboard.FocusedElement}"); await Click(list); Say("list open " + await Js("document.querySelector('select').matches(':open') + ' ' + document.activeElement.tagName + ' ' + document.hasFocus()")); await Shot("engines"); await Keys(0x28); await Keys(Enter);
    Check("another search engine", await Until(() => SearchEngine.Chosen.Id == "google", 4), SearchEngine.Chosen.Id + await Js("log.join()")); Settings.Shared.SearchEngine = "duckduckgo";
    Theme.Chosen = "light"; await Task.Delay(800); Check("pages follow the theme", await Js("matchMedia('(prefers-color-scheme: light)').matches") == "true"); await Shot("light"); Theme.Chosen = "dark";
    Check("no web page opens them", await Refused()); await CloseOthers();
    static async Task<bool> Refused() { B.NewTab(); await Go(Home + "/"); await Js("location.href = 'simple-browser://settings/'"); await Task.Delay(1000); return T.Own == null; }
  }

  private static async Task Ads() {
    Check("the lists came", await Until(() => AdBlocker.IsAd(new("https://doubleclick.net/"), new(Home)) || AdBlocker.Styles(new("https://example.org/"), new("https://example.org/")) != "", 60));
    await Go(Home + "/second"); await Go(Home + "/");
    var blocked = 0; var status = new List<string>();
    T.Core!.WebResourceResponseReceived += (_, e) => { if (e.Request.Uri.Contains("doubleclick")) { status.Add($"{e.Response.StatusCode}"); if (e.Response.StatusCode == 403) blocked++; } };
    await Js("for (const u of ['https://securepubads.g.doubleclick.net/tag/js/gpt.js']) { const s = document.createElement('script'); s.src = u; s.onload = () => document.title = 'Ad ran'; s.onerror = () => document.title = 'Ad failed'; document.head.append(s); }");
    Check("an ad's script is blocked", await Until(() => T.Title is "Ad ran" or "Ad failed") && T.Title == "Ad failed", T.Title + " " + string.Join(",", status));
    await Go("https://example.com/"); // The list leaves localhost alone
    var hidden = await Js("(() => { const names = ['ad_banner','AdSense','ad-slot','fine']; return names.filter((n) => { const d = document.createElement('div'); d.className = n; d.textContent = 'x'; document.body.append(d); return getComputedStyle(d).display === 'none'; }).join(); })()");
 Check("hides what is left of ads", hidden == "\"ad_banner,AdSense,ad-slot\"", hidden);
    B.ToggleAds(); await Until(() => !T.IsLoading); await Task.Delay(500); Check("ads can be let through", !B.BlocksAds && await Js("(() => { const d = document.createElement('div'); d.className = 'AdSense ad-slot'; d.textContent = 'x'; document.body.append(d); return getComputedStyle(d).display; })()") == "\"block\""); B.ToggleAds(); await Until(() => !T.IsLoading);
  }

  private static async Task Questions() {
    static Ask? Open() => Application.Current.Windows.OfType<Ask>().FirstOrDefault(ask => ask.IsVisible);
    await Go(Home + "/second"); await Go(Home + "/");
    await Click(await In("#alert")); Check("alert", await Until(() => Open() != null)); await Shot("alert"); await Keys(Enter); Check("alert closes", await Until(() => Open() == null));
    await Click(await In("#confirm")); await Until(() => Open() != null); await Keys(Enter); Check("confirm, OK", await Until(() => T.Title == "Answer true"), T.Title);
    await Click(await In("#confirm")); await Until(() => Open() != null); await Keys(Escape); Check("confirm, Cancel", await Until(() => T.Title == "Answer false"), T.Title);
    B.Open(new Uri(Home + "/secret")); Check("sign-in", await Until(() => Open() != null)); await Write("me"); await Keys(0x09); await Write("pass"); await Shot("sign-in"); await Keys(Enter);
    Check("signs in", await Until(() => T.Title == "Secret page"), T.Title + T.Error);
  }

  private static async Task FilesAndErrors() {
    await Go(Home + "/");
    await Click(await In("#file"));
    Check("downloads a file", await Until(() => Directory.Exists(VideoLibrary.Folder) && Directory.EnumerateFiles(VideoLibrary.Folder, "file*.zip", SearchOption.AllDirectories).Any(f => new FileInfo(f).Length == 5000)), Note); await Shot("download");
    Check("the page stays", T.Place?.AbsolutePath == "/", T.Place);
    await Go("http://no-such-host.invalid/"); Check("no such site", T.Error.Contains("could not be found"), T.Error); await Shot("error");
    await Go("http://localhost:8199/"); Check("nobody answers", T.Error.Contains("answering") || T.Error.Contains("Could not connect"), T.Error);
    await Go("https://expired.badssl.com/"); Check("a bad certificate", T.Error.Contains("certificate"), T.Error + T.Place);
    await Go(Home + "/"); Check("fine again", T.Error == "" && T.Title == "Home page", T.Error + T.Title);
  }

  private static async Task Videos() {
    await Go(Home + "/video");
    Check("finds the video", await Until(() => T.Video != null)); Check("its buttons show", await Until(() => B.Row.IsShown(B.Row.Video) && B.Row.IsShown(B.Row.Download)));
    T.Click("v.play()"); Check("it plays", await Until(() => T.Video?.IsPlaying == true)); Say("sound on tab: " + await Until(() => T.HasSound, 4));
    await Click(On(B.Row.Video)); await Shot("video-tools"); await Keys(Escape);
    B.ChangeSpeed(0.5); await Task.Delay(500); Check("speed", await Js("v.playbackRate") == "1.5", await Js("v.playbackRate"));
    T.Float(); Check("floats", await Until(() => T.Video?.IsFloating == true, 5), Note); await Shot("float"); T.Float(); Check("comes back", await Until(() => T.Video?.IsFloating == false, 5));
    await Go(Home + "/frame"); Check("finds it in a frame", await Until(() => T.Video is { IsTop: false })); T.Float(); Check("floats from a frame", await Until(() => T.Video?.IsFloating == true, 6), Note); await Shot("float-frame"); T.Float(); await Task.Delay(800);
    await Go(Home + "/video"); await Until(() => T.Video != null); T.Click("v.pause()");
    var tab = T; B.OpenDownload();
    await Until(() => tab.Download.Now.Step is VideoDownload.Step.Choices or VideoDownload.Step.Failed, 60); await Shot("qualities");
    Check("finds qualities", tab.Download.Now.Step == VideoDownload.Step.Choices, tab.Download.Now);
    if (tab.Download.Info is not { } info) return;
    Say("qualities " + string.Join(", ", info.Choices.Select(choice => choice.Name)));
    tab.Download.Save(info.Choices[0]); await Until(() => tab.Download.Now.Step is VideoDownload.Step.Saved or VideoDownload.Step.Failed, 60); await Shot("saved-video");
    Check("saves it", tab.Download.Now.Step == VideoDownload.Step.Saved && File.Exists(tab.Download.Now.File), tab.Download.Now);
    B.PlaySaved(tab.Download.Now.File); await Until(() => T.Own == "collections" && T.IsPlayerOpen, 10); await Task.Delay(2500);
    Say("player " + await Js("(() => { const v = document.querySelector('.player video'); return v && [v.src, v.readyState, v.networkState, v.paused, v.seeking, v.duration, v.error?.message, document.hasFocus(), document.activeElement.className, document.querySelector('.player .message')?.textContent].join(' | '); })()"));
    var at = await Js("document.querySelector('.player video')?.currentTime"); Check("plays the saved one", double.TryParse(at, out var time) && time > 0.5, at + " " + await Js("document.querySelector('.player video')?.error?.message")); await Shot("player");
    await Keys(Escape); await Task.Delay(1000); Check("player closes", !T.IsPlayerOpen); await Shot("collections-video");
  }

  private static async Task Windows() {
    await CloseOthers(); await Go(Home + "/");
    await Click(await In("#full")); Check("a page in full screen", await Until(() => B.IsFullScreen && !B.Row.IsVisible, 4), B.IsFullScreen); await Shot("page-full"); await Keys(Escape); Check("Esc leaves it", await Until(() => !B.IsFullScreen, 4));
    await Keys(0x7A); Check("F11", B.IsFullScreen); await Shot("full"); await Keys(0x7A); Check("F11 again", !B.IsFullScreen);
    B.ToggleMaximized(); await Shot("maximized"); Check("maximized", B.WindowState == WindowState.Maximized); B.ToggleMaximized();
    B.OpenMenu(); await Shot("menu"); await Keys(Escape);
    await Keys(Control, (byte)'N'); Check("Ctrl+N", App.Now.Browsers.Count == 2, App.Now.Browsers.Count); if (App.Now.Browsers.Count == 2) App.Now.Browsers[1].Close(); B.Activate();
  }

  private static async Task Sites_() {
    foreach (var (name, url) in new[] { ("example", "https://example.com/"), ("wikipedia", "https://en.wikipedia.org/wiki/Tide"), ("github", "https://github.com/MicrosoftEdge/WebView2Feedback"), ("youtube", "https://www.youtube.com/watch?v=aqz-KE-bpKQ"), ("search", Address.Typed("how do tides work")!.AbsoluteUri) }) {
      await Go(url, 30); await Until(() => name != "youtube" || T.Video != null, 15); await Task.Delay(2000);
      Check(name, T.Error == "" && T.Title != "", T.Error); Say($"{name}: {T.Title} | {T.Place?.Host} | video {T.Video != null}"); await Shot(name);
    }
  }
}
