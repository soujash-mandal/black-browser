using System.Text.Json;
using System.Windows;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using Microsoft.Web.WebView2.Core;
using Microsoft.Web.WebView2.Wpf;

namespace SimpleBrowser;

/// <summary>The web engine, which is part of Windows. All tabs share one.</summary>
static class Engine {
  private static Task<CoreWebView2Environment>? made;
  public static Task<CoreWebView2Environment> Get() => made is { IsFaulted: false } ? made : made = Make();

  private static Task<CoreWebView2Environment> Make() {
    var own = new CoreWebView2CustomSchemeRegistration(OwnPage.Scheme) { HasAuthorityComponent = true, TreatAsSecure = true }; // No web page may ask for anything of it
    var options = new CoreWebView2EnvironmentOptions(null, null, null, false, [own]) { IsCustomCrashReportingEnabled = true }; // Crash reports stay on this PC
    return CoreWebView2Environment.CreateAsync(null, Files.In("web"), options);
  }

  // Secrets of this launch. Only the app and its script know them.
  private static readonly string mark = Guid.NewGuid().ToString("N"), floatName = "f" + Guid.NewGuid().ToString("N");
  public static readonly string Script = Embedded.Text("page.js").Replace("MARK", mark).Replace("FLOAT", floatName).Replace("/* DESCRIBE */", Embedded.Text("describe.js"));
  public static readonly string YouTube = Embedded.Text("youtube.js");

  /// What the app's script says. Nothing if it is from the page itself.
  public static JsonElement? Read(CoreWebView2WebMessageReceivedEventArgs e) {
    try {
      if (e.TryGetWebMessageAsString() is not { } text || !text.StartsWith(mark, StringComparison.Ordinal)) return null;
      return JsonDocument.Parse(text.AsMemory(mark.Length)).RootElement;
    } catch (Exception error) when (error is ArgumentException or JsonException) { return null; }
  }

  /// Runs in the page as if someone had clicked, which some things need.
  public static string Gesture(string script) => JsonSerializer.Serialize(new { expression = script, userGesture = true, awaitPromise = false });
  public static string FloatScript(string id) {
    var (name, detail) = (JsonSerializer.Serialize(floatName), JsonSerializer.Serialize(id));
    return $"(function tell(w) {{ try {{ w.dispatchEvent(new w.CustomEvent({name}, {{ detail: {detail} }})); for (let i = 0; i < w.length; i++) tell(w[i]); }} catch {{}} }})(window)";
  }
}

/// <summary>The video of one frame, as page.js last described it.</summary>
sealed record Video(string Id, bool IsTop, Uri? Page, double Area, bool IsPlaying, bool IsFloating, Action<string> Send) {
  public double Speed { get; set; }
  public const double Slowest = 0.25, Fastest = 3;
}

/// <summary>What a page says about its video or itself.</summary>
sealed record About(List<Uri> Images, List<string> Icons, double? Seconds, byte[]? Frame);

/// <summary>A tab. Its page is made when there is something to show.</summary>
sealed class Tab {
  private readonly Browser browser;
  private Task? making;
  private bool isClosed;
  private ulong? current; // The navigation that is on its way
  private bool isVisit; // If that one counts for the history
  private bool isPost;
  private string? youtube; // The script against ads on YouTube, while it is there
  private int asked;
  private readonly Dictionary<int, TaskCompletionSource<JsonElement>> answers = [];

  public TabView View { get; } = new();
  public WebView2? Page { get; private set; }
  public CoreWebView2? Core { get; private set; }
  public ImageSource? Icon { get; set; }
  public string IconSite { get; set; } = ""; // The site the icon belongs to
  public (string What, string Url)? Clicked { get; private set; } // The last click, for Copy for AI
  public string Error { get; set; } = "";
  public string Typed { get; set; } = ""; // An address that could not be opened, kept so it can be corrected
  public Uri? Chosen { get; set; } // The address someone asked for, until its page arrives
  public SavedTab? Saved { get; set; } // From before an update, until the tab is first selected
  public Uri? Opener { get; set; } // The page that opened this tab
  public DateTime Opened { get; } = DateTime.UtcNow;
  public bool IsAsked { get; set; } // Someone wanted this tab, or has used it
  public NewTabs.Press? Press { get; private set; } // The last click on this page
  public DateTime TriedTab { get; set; } // When the page last opened a tab, or tried to
  public bool IsFollowing { get; set; } // On its way to what was clicked
  public string Stopped { get; set; } = ""; // The ad site that the page tried to go to
  public Dictionary<string, Video> Videos { get; } = []; // One for each frame that has one
  public VideoDownload Download { get; }
  public double Zoom { get; private set; } = 1;
  public bool IsLoading { get; private set; }
  public Uri? Place { get; private set; } // The page on screen
  public Uri? Pending { get; private set; } // The one on its way
  public Uri? Url => Pending ?? Place;
  public bool IsPlayerOpen { get; set; } // A saved video, in Collections
  public Action? Closing { get; set; } // Answers a question from the page with Cancel

  public Tab(Browser browser) {
    this.browser = browser;
    Download = new() { Tab = this, Browser = browser };
  }

  /// At home, or without a page, and without one that is waiting to load.
  public bool IsEmpty => Own == "home" || Url == null && Saved?.Address == null;
  /// Also before the tab has loaded it.
  public string? Own => OwnPage.Name(Saved?.Address ?? Url);
  public bool HasSound => Core?.IsDocumentPlayingAudio == true && !Core.IsMuted;
  public bool CanGoBack => Core?.CanGoBack == true || IsPlayerOpen;
  public bool CanGoForward => Core?.CanGoForward == true;

  public string Title {
    get {
      if (Saved != null) return Saved.Title;
      var title = Core?.DocumentTitle ?? "";
      return Place != null && (title == "about:blank" || Place.AbsoluteUri.TrimEnd('/').EndsWith(title.TrimEnd('/'), StringComparison.OrdinalIgnoreCase)) ? "" : title; // The engine gives the address when there is none
    }
  }

  /// The one the video tools are for.
  public Video? Video => Videos.Values.OrderByDescending(video => video.IsFloating).ThenByDescending(video => video.IsPlaying).ThenByDescending(video => video.Area).FirstOrDefault();

  // MARK: The page

  public Task Ensure() => making is { IsFaulted: false } ? making : making = Make();

  private async Task Make() {
    var page = new WebView2 { Visibility = Visibility.Hidden, Focusable = true };
    Page = page;
    Paint();
    browser.Pages.Children.Add(page);
    await AdBlocker.Load();
    await page.EnsureCoreWebView2Async(await Engine.Get());
    if (isClosed) { page.Dispose(); throw new OperationCanceledException(); }
    Core = page.CoreWebView2;
    Theme_Changed();
    var settings = Core.Settings;
    settings.AreDevToolsEnabled = false;
    settings.AreBrowserAcceleratorKeysEnabled = false; // The app has its own
    settings.AreDefaultScriptDialogsEnabled = false;
    settings.AreHostObjectsAllowed = false;
    settings.IsBuiltInErrorPageEnabled = false;
    settings.IsStatusBarEnabled = false;
    settings.IsPasswordAutosaveEnabled = false;
    settings.IsGeneralAutofillEnabled = false;
    await Core.AddScriptToExecuteOnDocumentCreatedAsync(Engine.Script);
    await FitYouTube();
    Core.AddWebResourceRequestedFilter("*", CoreWebView2WebResourceContext.All, CoreWebView2WebResourceRequestSourceKinds.All);
    Listen(Core, page);
  }

  private void Listen(CoreWebView2 core, WebView2 page) {
    core.WebResourceRequested += (_, e) => Requested(e);
    core.NavigationStarting += (_, e) => Starting(e);
    core.SourceChanged += (_, _) => { Place = Address.Parse(core.Source) is { } url && url.Scheme != "about" ? url : null; browser.Update(); };
    core.ContentLoading += (_, e) => Commit(e);
    core.NavigationCompleted += (_, e) => Completed(e);
    core.HistoryChanged += (_, _) => browser.Update();
    core.DocumentTitleChanged += (_, _) => { if (Place != null && Error == "") History.Shared.SetTitle(Place, Title); browser.Update(); };
    core.IsDocumentPlayingAudioChanged += (_, _) => browser.Update();
    core.FaviconChanged += (_, _) => LoadIcon();
    core.WebMessageReceived += (_, e) => {
      if (OwnPage.Name(Address.Parse(e.Source)) is { } own) { if (own == OwnPage.Name(Place)) OwnPages.Hear(this, browser, e.WebMessageAsJson); }
      else if (Engine.Read(e) is { } message) Hear(message, true, Place, core.PostWebMessageAsJson);
    };
    core.FrameCreated += (_, e) => Watch(e.Frame);
    core.FrameNavigationStarting += (_, e) => StartingFrame(e);
    core.ContextMenuRequested += (_, e) => AddTabItem(e);
    core.NewWindowRequested += (_, e) => browser.OpenWindow(this, e);
    core.WindowCloseRequested += (_, _) => browser.Close(this);
    core.DownloadStarting += (_, e) => {
      SimpleBrowser.Download.Start(e, Place ?? Opener, browser);
      Chosen = null; // It was a file, so the page stays
      if (Place == null && browser.Tabs.Count > 1) browser.Dispatcher.BeginInvoke(() => browser.Close(this)); // Opened only for the download
    };
    core.PermissionRequested += (_, e) => {
      // No camera, microphone, location or notifications.
      if (e.PermissionKind is CoreWebView2PermissionKind.Autoplay or CoreWebView2PermissionKind.MultipleAutomaticDownloads) return;
      (e.State, e.SavesInProfile) = (CoreWebView2PermissionState.Deny, false);
    };
    core.ServerCertificateErrorDetected += (_, e) => { e.Action = CoreWebView2ServerCertificateErrorAction.Cancel; if (Address.Parse(e.RequestUri) is { } bad && bad.Host == going?.Host) hasBadCertificate = true; };
    core.ScriptDialogOpening += (_, e) => Dialogs.Show(this, browser, e);
    core.BasicAuthenticationRequested += (_, e) => Dialogs.SignIn(this, browser, e);
    core.ContainsFullScreenElementChanged += (_, _) => browser.FitPageFullScreen(this, core.ContainsFullScreenElement);
    core.ProcessFailed += (_, e) => Failed(e);
    page.ZoomFactorChanged += (_, _) => { if (OwnPage.Has(Place)) { if (page.ZoomFactor != 1) page.ZoomFactor = 1; } else if (Place != null) Zoom = page.ZoomFactor; };
    page.GotFocus += (_, _) => { if (browser.Active == this && page.Visibility == Visibility.Visible) browser.LeaveAddress(); }; // One that is on its way out can still tell
  }

  public void SetZoom(double zoom) { Zoom = zoom; if (Core != null && !OwnPage.Has(Place)) Page!.ZoomFactor = zoom; }

  private void Theme_Changed() { if (Core != null) Core.Profile.PreferredColorScheme = Theme.IsDark ? CoreWebView2PreferredColorScheme.Dark : CoreWebView2PreferredColorScheme.Light; }

  /// After the theme changed.
  public void Paint() {
    PaintBack();
    Theme_Changed();
  }

  /// A site without a colour of its own counts on white, as its text is black.
  private void PaintBack() {
    var ground = Place == null || OwnPage.Has(Place) ? Look.Color("ground") : Colors.White;
    if (Page != null) Page.DefaultBackgroundColor = System.Drawing.Color.FromArgb(ground.R, ground.G, ground.B);
  }

  /// Only while ads are blocked there.
  public async Task FitYouTube() {
    if (Core == null) return;
    var isOn = Settings.Shared.BlocksAds(new("https://www.youtube.com/"));
    if (isOn && youtube == null) youtube = await Core.AddScriptToExecuteOnDocumentCreatedAsync(Engine.YouTube);
    else if (!isOn && youtube != null) { Core.RemoveScriptToExecuteOnDocumentCreated(youtube); youtube = null; }
  }

  public async void Load(Uri url, bool isChosen = true) {
    (Chosen, Pending, IsLoading, Error, Typed) = (isChosen ? url : null, url, true, "", "");
    browser.Update();
    try {
      await Ensure();
      if (Pending == url) Core!.Navigate(url.AbsoluteUri);
    } catch (OperationCanceledException) {
    } catch (Exception error) {
      if (isClosed) return;
      Files.Log("The page could not be made", error);
      if (Page != null) browser.Pages.Children.Remove(Page);
      (Page, Core, making, Pending, Chosen, IsLoading, Typed) = (null, null, null, null, null, false, url.AbsoluteUri);
      Error = error is WebView2RuntimeNotFoundException
        ? "Simple Browser needs the WebView2 Runtime, which this PC doesn’t have. Get it from Microsoft at go.microsoft.com/fwlink/p/?LinkId=2124703, install it, then reload."
        : $"The page could not be opened. {error.Message}";
      browser.Update();
    }
  }

  public void Stop() {
    if (Pending != null) Typed = Pending.AbsoluteUri; // Keep it, so it can be tried again
    (Chosen, Pending, IsLoading, current) = (null, null, false, null);
    Core?.Stop();
    browser.Update();
  }

  public void Reload() => Core?.Reload();

  public void Close() {
    isClosed = true;
    OwnPages.Forget(this);
    Closing?.Invoke();
    foreach (var answer in answers.Values.ToList()) answer.TrySetCanceled();
    if (Page == null) return;
    browser.Pages.Children.Remove(Page);
    Page.Dispose(); // Also stops its sound
  }

  // MARK: Going to a page

  private void Starting(CoreWebView2NavigationStartingEventArgs e) {
    if (Address.Parse(e.Uri) is not { } url) { e.Cancel = true; return; }
    var isBack = e.NavigationKind == CoreWebView2NavigationKind.BackOrForward;
    if (OwnPage.Has(url)) {
      // Only the app itself opens its own pages, never a link or a script.
      if (OwnPage.Name(url) is not { } own || !(OwnPage.Name(Chosen) == own || isBack || e.NavigationKind == CoreWebView2NavigationKind.Reload && own == OwnPage.Name(Place))) { e.Cancel = true; return; }
    } else if (url.Scheme == "about") {
      // An empty page, for a window that a script opens
    } else if (!Address.IsWeb(url) && url.Scheme is not ("data" or "blob")) { e.Cancel = true; Pending = null; IsLoading = false; browser.Update(); return; } // Nothing opens other apps or files
    else {
      isPost = e.RequestHeaders.Contains("Content-Type");
      if (!isBack && browser.StopsAd(this, url) || browser.Holds(this, url, e.NavigationKind, isPost, e.IsUserInitiated)) {
        e.Cancel = true;
        (Pending, IsLoading) = (null, false);
        browser.Dispatcher.BeginInvoke(browser.Update);
        return;
      }
    }
    (current, going, hasBadCertificate) = (e.NavigationId, url, false);
    isVisit = e.NavigationKind == CoreWebView2NavigationKind.NewDocument;
    Error = "";
    IsLoading = true;
    if (Chosen != null) Pending = url;
    browser.Update();
  }

  private void Commit(CoreWebView2ContentLoadingEventArgs e) {
    if (current != null && e.NavigationId != current) return;
    Place = Address.Parse(Core!.Source) is { } url && url.Scheme != "about" ? url : null;
    (Pending, Typed, Chosen, Stopped, Press, IsFollowing, IsPlayerOpen) = (null, "", null, "", null, false, false);
    Videos.Clear();
    Page!.ZoomFactor = OwnPage.Has(Place) ? 1 : Zoom;
    PaintBack();
    if (e.IsErrorPage) hasErrorPage = true;
    else {
      hasErrorPage = false;
      if (isVisit && Place != null) History.Shared.Visit(Place, "");
    }
    var site = Place?.Host ?? "";
    if (site != IconSite) Icon = SiteIcon.Known(Place); // Keep it within a site, so it doesn't flicker
    IconSite = site;
    browser.Update();
  }
  private bool hasErrorPage, hasBadCertificate; // The engine doesn't tell at the end that it stopped for a certificate
  private Uri? going; // Where the navigation leads by now

  private void Completed(CoreWebView2NavigationCompletedEventArgs e) {
    if (current != null && e.NavigationId != current) return; // Another one has started since
    current = null;
    IsLoading = false;
    if (!e.IsSuccess) Files.Log("A page did not open", e.WebErrorStatus);
    var problem = Problem(hasBadCertificate ? CoreWebView2WebErrorStatus.CertificateIsInvalid : e.WebErrorStatus);
    if (!e.IsSuccess && (hasErrorPage || problem != null)) {
      Error = problem ?? (e.HttpStatusCode >= 400 ? $"The site answered with an error ({e.HttpStatusCode})." : "The page could not be opened. The site may not be answering.");
      Typed = (Pending ?? Place)?.AbsoluteUri ?? "";
    }
    (Pending, Chosen, hasErrorPage) = (null, null, false);
    if (Place != null && Error == "") History.Shared.SetTitle(Place, Title);
    browser.Update();
    if (Error == "") Later();
    async void Later() { await Task.Delay(1000); if (!isClosed) browser.FindPicture(this); } // The video comes a little later than the page
  }

  private static string? Problem(CoreWebView2WebErrorStatus status) => status switch {
    CoreWebView2WebErrorStatus.CertificateCommonNameIsIncorrect or CoreWebView2WebErrorStatus.CertificateExpired or CoreWebView2WebErrorStatus.ClientCertificateContainsErrors
      or CoreWebView2WebErrorStatus.CertificateRevoked or CoreWebView2WebErrorStatus.CertificateIsInvalid => "The certificate for this site is not valid. It might be pretending to be the site you want, so the page was not opened.",
    CoreWebView2WebErrorStatus.HostNameNotResolved => "A server with this name could not be found.",
    CoreWebView2WebErrorStatus.Disconnected => "The internet connection appears to be offline.",
    CoreWebView2WebErrorStatus.Timeout => "The site took too long to answer.",
    CoreWebView2WebErrorStatus.CannotConnect or CoreWebView2WebErrorStatus.ServerUnreachable => "Could not connect to the site.",
    CoreWebView2WebErrorStatus.ConnectionReset => "The connection to the site was lost.",
    CoreWebView2WebErrorStatus.RedirectFailed => "The site sends this page on again and again.",
    CoreWebView2WebErrorStatus.ErrorHttpInvalidServerResponse => "The site sent an answer that makes no sense.",
    _ => null,
  };

  private void StartingFrame(CoreWebView2NavigationStartingEventArgs e) {
    if (Address.Parse(e.Uri) is not { } url) return;
    if (OwnPage.Has(url) || Address.IsWeb(url) && AdBlocker.Blocks(url, null, Place, CoreWebView2WebResourceContext.Document)) e.Cancel = true;
  }

  private void Failed(CoreWebView2ProcessFailedEventArgs e) {
    if (e.ProcessFailedKind is not (CoreWebView2ProcessFailedKind.BrowserProcessExited or CoreWebView2ProcessFailedKind.RenderProcessExited) || isClosed) return;
    var url = Url;
    browser.Dispatcher.BeginInvoke(() => {
      if (isClosed) return;
      if (e.ProcessFailedKind == CoreWebView2ProcessFailedKind.BrowserProcessExited) { // All of the engine is gone
        if (Page != null) { browser.Pages.Children.Remove(Page); Page.Dispose(); }
        (Page, Core, making, youtube) = (null, null, null, null);
      }
      (Error, Typed, IsLoading, Pending, Chosen, IsPlayerOpen) = ("The page stopped working. Reload to try again.", url?.AbsoluteUri ?? "", false, null, null, false);
      Videos.Clear();
      browser.Update();
    });
  }

  /// For a right-click. The engine has an item for a link itself, which would open the tab in front.
  private async void AddTabItem(CoreWebView2ContextMenuRequestedEventArgs e) {
    if (Core == null || OwnPage.Has(Place)) return;
    var wait = e.GetDeferral();
    try {
      await Task.Delay(50); // What the page's script says about the click can come a little later
      if (isClosed || Core == null) return;
      CoreWebView2ContextMenuItem Item(string title, Uri url) {
        var item = Core.Environment.CreateContextMenuItem(title, null, CoreWebView2ContextMenuItemKind.Command);
        item.CustomItemSelected += (_, _) => browser.Dispatcher.BeginInvoke(() => browser.OpenTab(url, this, inFront: false));
        return item;
      }
      var index = e.MenuItems.ToList().FindIndex(item => item.Name == "openLinkInNewWindow");
      if (Press?.Link is { } link && Address.IsWeb(link) && e.ContextMenuTarget.HasLinkUri) {
        if (index >= 0) e.MenuItems.RemoveAt(index);
        e.MenuItems.Insert(Math.Max(0, index), Item("Open Link in New Tab", link));
      } else if (index < 0 && Press?.Card is { } card && Address.IsWeb(card)) {
        e.MenuItems.Insert(0, Item(Press.IsVideo ? "Open Video in New Tab" : "Open Link in New Tab", card));
        e.MenuItems.Insert(1, Core.Environment.CreateContextMenuItem("", null, CoreWebView2ContextMenuItemKind.Separator));
      }
    } catch (Exception error) when (error is System.Runtime.InteropServices.COMException or InvalidOperationException or ArgumentException) { Files.Log("The menu could not be changed", error); } finally { wait.Complete(); }
  }

  // MARK: What the page loads

  private void Requested(CoreWebView2WebResourceRequestedEventArgs e) {
    if (Address.Parse(e.Request.Uri) is not { } url) return;
    if (OwnPage.Has(url) || url.Host == OwnPages.VideoHost) { OwnPages.Answer(this, e, url); return; }
    if (e.ResourceContext == CoreWebView2WebResourceContext.Document) return; // See Starting and StartingFrame
    var from = e.Request.Headers.Contains("Referer") ? Address.Parse(e.Request.Headers.GetHeader("Referer")) : null;
    if (AdBlocker.Blocks(url, from, Place, e.ResourceContext)) e.Response = Core!.Environment.CreateWebResourceResponse(null, 403, "Blocked", "");
  }

  private async void LoadIcon() {
    if (Core == null || OwnPage.Has(Place)) return;
    var site = IconSite;
    try {
      if (Core.FaviconUri == "") return;
      using var stream = await Core.GetFaviconAsync(CoreWebView2FaviconImageFormat.Png);
      var data = new MemoryStream();
      await stream.CopyToAsync(data);
      if (isClosed || IconSite != site || SiteIcon.Decode(data.ToArray()) is not { } icon) return; // The tab may have moved on
      Icon = icon;
      SiteIcon.Remember(icon, site);
      browser.Update();
    } catch (Exception error) when (error is System.Runtime.InteropServices.COMException or InvalidOperationException or IOException or NullReferenceException) { }
  }

  // MARK: What the app's script says

  private void Watch(CoreWebView2Frame frame) {
    frame.WebMessageReceived += (_, e) => {
      if (Engine.Read(e) is { } message) Hear(message, false, Address.Parse(e.Source), json => { if (frame.IsDestroyed() == 0) frame.PostWebMessageAsJson(json); });
    };
    try { frame.FrameCreated += (_, e) => Watch(e.Frame); } catch (Exception error) when (error is NotImplementedException or InvalidCastException) { } // Older versions of the engine don't tell
  }

  private static string Text(JsonElement message, string key) => message.TryGetProperty(key, out var value) && value.ValueKind == JsonValueKind.String ? value.GetString()! : "";
  private static double Number(JsonElement message, string key) => message.TryGetProperty(key, out var value) && value.ValueKind == JsonValueKind.Number ? value.GetDouble() : 0;
  private static bool Is(JsonElement message, string key) => message.TryGetProperty(key, out var value) && value.ValueKind == JsonValueKind.True;

  private void Hear(JsonElement message, bool isTop, Uri? source, Action<string> send) {
    void Send(string json) { try { send(json); } catch (Exception error) when (error is System.Runtime.InteropServices.COMException or InvalidOperationException) { } } // The frame may be gone
    var id = Text(message, "id");
    switch (Text(message, "kind")) {
      case "hide":
        // A frame without an address of its own belongs to the page.
        var page = Address.Parse(Text(message, "page")) is { } url && Address.IsWeb(url) ? url : source ?? Place;
        if (page != null && Address.IsWeb(page) && AdBlocker.Styles(page, isTop ? page : Place ?? page) is not "" and var css) Send(JsonSerializer.Serialize(new { ask = "hide", css }));
        break;
      case "press":
        Press = new(Address.Parse(Text(message, "url")), Is(message, "isForm")) { Card = Address.Parse(Text(message, "card")), IsVideo = Is(message, "isVideo") };
        IsAsked = true; // It is in use, so it stays
        if (Address.Parse(Text(message, "tab")) is { } wanted) browser.Dispatcher.BeginInvoke(() => browser.OpenTab(wanted, this, Is(message, "inFront")));
        break;
      case "moved":
        if (Text(message, "how") == "push" && Place != null) Moved();
        break;
      case "clicked":
        if (message.TryGetProperty("value", out var click) && click.ValueKind == JsonValueKind.Object) Clicked = (Text(click, "what"), Text(click, "url"));
        break;
      case "key": browser.UseVideoKey(Text(message, "key"), this); break;
      case "float": browser.ShowNote("This video can't float"); break;
      case "answer":
        if (answers.Remove((int)Number(message, "number"), out var waiting)) waiting.TrySetResult(message.TryGetProperty("value", out var value) ? value.Clone() : default);
        break;
      case "video":
        Videos.Remove(id, out var old);
        if (message.TryGetProperty("area", out _)) {
          var video = new Video(id, isTop, Address.Parse(Text(message, "page")), Number(message, "area"), Is(message, "playing"), Is(message, "floating"), Send) { Speed = Number(message, "speed") };
          Videos[id] = video;
          Forget(video);
        }
        browser.ShowVideoTools();
        break;
    }

    // A site changed its address without loading a page.
    async void Moved() {
      var url = Address.Parse(Text(message, "url"));
      if (url == null || !Address.IsWeb(url) || Place!.Host != url.Host) return;
      History.Shared.Visit(url, "");
      await Task.Delay(1000); // Its title comes later
      if (Place == url) History.Shared.SetTitle(url, Title);
    }

    // A frame that is taken out of its page can't say so. The others tell every 3 seconds.
    async void Forget(Video video) {
      await Task.Delay(8000);
      if (!ReferenceEquals(Videos.GetValueOrDefault(video.Id), video)) return;
      Videos.Remove(video.Id);
      browser.ShowVideoTools();
    }
  }

  /// Gives up after 3 seconds, in case the page is stuck.
  private async Task<JsonElement?> Ask(string what, Action<string> send) {
    var number = ++asked;
    var answer = answers[number] = new(TaskCreationOptions.RunContinuationsAsynchronously);
    try {
      send(JsonSerializer.Serialize(new { ask = what, number }));
      return await answer.Task.WaitAsync(TimeSpan.FromSeconds(3)) is { ValueKind: JsonValueKind.Object } value ? value : null;
    } catch (Exception error) when (error is TimeoutException or OperationCanceledException or InvalidOperationException or System.Runtime.InteropServices.COMException) { return null; } finally { answers.Remove(number); }
  }

  private static List<string> List(JsonElement value, string key) => value.TryGetProperty(key, out var all) && all.ValueKind == JsonValueKind.Array ? [.. all.EnumerateArray().Where(one => one.ValueKind == JsonValueKind.String).Select(one => one.GetString()!)] : [];

  public void SetSpeed(Video video, double speed) => video.Send(JsonSerializer.Serialize(new { ask = "speed", speed }));

  /// The addresses that the page itself loaded its video from, to be asked for in the same way as the page did.
  public async Task<List<Candidate>> VideoSources() {
    if (Video is not { } video) return [];
    var (title, top) = (Title, Place);
    if (await Ask("sources", video.Send) is not { } answer) return [];
    var page = Address.Parse(Text(answer, "page")) is { } own && Address.IsWeb(own) ? own : top; // Some frames have no address
    return [.. List(answer, "urls").Select(Address.Parse).OfType<Uri>().Select(url => new Candidate(url, Candidate.HeadersFor(url, page, Text(answer, "agent")), title))];
  }

  public async Task<About?> About() {
    if (Core == null || await Ask("about", Core.PostWebMessageAsJson) is not { } answer) return null;
    byte[]? frame = null;
    try {
      if (Text(answer, "frame") is { Length: > 0 } text) frame = Convert.FromBase64String(text[(text.IndexOf(',') + 1)..]);
      else if (answer.TryGetProperty("area", out var area) && area.ValueKind == JsonValueKind.Array && area.EnumerateArray().Select(n => n.GetDouble()).ToArray() is [var x, var y, var width, var height] && browser.Active == this) {
        var data = new MemoryStream();
        await Core.CapturePreviewAsync(CoreWebView2CapturePreviewImageFormat.Png, data);
        if (SiteIcon.Decode(data.ToArray()) is { } shot) {
          var part = new CroppedBitmap(shot, new((int)(x * shot.PixelWidth), (int)(y * shot.PixelHeight), Math.Max(1, (int)(width * shot.PixelWidth)), Math.Max(1, (int)(height * shot.PixelHeight))));
          var encoder = new PngBitmapEncoder();
          encoder.Frames.Add(BitmapFrame.Create(part));
          var cut = new MemoryStream();
          encoder.Save(cut);
          frame = cut.ToArray();
        }
      }
    } catch (Exception error) when (error is FormatException or ArgumentException or InvalidOperationException or System.Runtime.InteropServices.COMException or NullReferenceException) { }
    return new([.. List(answer, "images").Select(Address.Parse).OfType<Uri>()], List(answer, "icons"), Number(answer, "seconds") is > 0 and var seconds ? seconds : null, frame);
  }

  /// The page as plain text, so it can be pasted into an AI chat instead of a screenshot. The work is done by describe.js.
  public async Task<string?> Describe() {
    const string intro = "This is what I'm looking at in my web browser, described as text.";
    if (Error != "") return $"{intro}\n\nAddress: {Typed.Split('?', '#')[0]}\n{Error}";
    if (Core == null || await Ask("describe", Core.PostWebMessageAsJson) is not { } info || Text(info, "url") is not { Length: > 0 } address) return null;
    List<string> lines = [intro + " Links are in [brackets].", "", "Page: " + (Text(info, "title") is { Length: > 0 } title ? title : "Untitled"), "Address: " + address];
    if (info.TryGetProperty("scroll", out var scroll) && scroll.ValueKind == JsonValueKind.Number) lines.Add($"Scrolled: {scroll.GetDouble():0}% of the way down");
    if (Clicked is { } click) lines.Add($"Last click: {click.What}" + (click.Url == address ? "" : $" (on {click.Url})"));
    if (Text(info, "selected") is { Length: > 0 } selected) lines.Add($"Selected text: \"{selected}\"");
    lines.AddRange(["", "On screen:", Text(info, "screen") is { Length: > 0 } screen ? screen : "(no text)"]);
    return string.Join('\n', lines);
  }

  // MARK: As if someone had clicked

  public async void Click(string script) { if (Core == null) return; try { await Core.CallDevToolsProtocolMethodAsync("Runtime.evaluate", Engine.Gesture(script)); } catch (Exception error) when (error is System.Runtime.InteropServices.COMException or InvalidOperationException or NullReferenceException) { } }

  /// The page's script says if it can't be done.
  public async void Float() {
    if (Video is not { } video || Core == null) return;
    var script = Engine.FloatScript(video.Id);
    Click(script);
    if (video.IsTop) return;
    try { // Frames of other sites run on their own, so each is asked
      var all = JsonDocument.Parse(await Core.CallDevToolsProtocolMethodAsync("Target.getTargets", "{}")).RootElement.GetProperty("targetInfos");
      foreach (var target in all.EnumerateArray().Where(target => Text(target, "type") == "iframe")) {
        var session = Text(JsonDocument.Parse(await Core.CallDevToolsProtocolMethodAsync("Target.attachToTarget", JsonSerializer.Serialize(new { targetId = Text(target, "targetId"), flatten = true }))).RootElement, "sessionId");
        await Core.CallDevToolsProtocolMethodForSessionAsync(session, "Runtime.evaluate", Engine.Gesture(script));
        await Core.CallDevToolsProtocolMethodAsync("Target.detachFromTarget", JsonSerializer.Serialize(new { sessionId = session }));
      }
    } catch (Exception error) when (error is System.Runtime.InteropServices.COMException or InvalidOperationException or ArgumentException or KeyNotFoundException or NullReferenceException) { Files.Log("A frame could not be asked", error); }
  }
}

/// <summary>What a page can ask the person: messages, questions and a sign-in. Files are left to Windows.</summary>
static class Dialogs {
  public static void Show(Tab tab, Browser browser, CoreWebView2ScriptDialogOpeningEventArgs e) {
    if (e.Kind == CoreWebView2ScriptDialogKind.Beforeunload) { e.Accept(); return; }
    var wait = e.GetDeferral();
    browser.Dispatcher.BeginInvoke(() => {
      try {
        if (!browser.Present(tab)) return; // Counts as Cancel
        var from = Address.Parse(e.Uri) is { Host: not "" } url ? url.Authority + " says" : "This page says";
        var text = e.Message.Length > 2000 ? e.Message[..2000] : e.Message;
        switch (e.Kind) {
          case CoreWebView2ScriptDialogKind.Alert: Ask.Yes(browser, from, text, no: null); e.Accept(); break;
          case CoreWebView2ScriptDialogKind.Confirm: if (Ask.Yes(browser, from, text)) e.Accept(); break;
          case CoreWebView2ScriptDialogKind.Prompt: if (Ask.Text(browser, from, text, e.DefaultText) is { } answer) { e.ResultText = answer; e.Accept(); } break;
        }
      } finally { wait.Complete(); }
    });
  }

  private static readonly Dictionary<Tab, string> tried = []; // Where a name was not accepted

  /// A site's own name and password box.
  public static void SignIn(Tab tab, Browser browser, CoreWebView2BasicAuthenticationRequestedEventArgs e) {
    var wait = e.GetDeferral();
    browser.Dispatcher.BeginInvoke(() => {
      try {
        e.Cancel = true;
        if (!browser.Present(tab) || Address.Parse(e.Uri) is not { } url) return;
        var name = new System.Windows.Controls.TextBox { Tag = "Name" };
        var password = new System.Windows.Controls.PasswordBox { Tag = "Password" };
        var again = tried.Remove(tab, out var before) && before == e.Uri;
        var text = (again ? "That name or password was not accepted. " : "") + (url.Scheme == "https" ? "" : "Your password will be sent without encryption.");
        if (!Ask.Yes(browser, $"Sign in to {url.Host}:{url.Port}", text.Trim(), "Sign In", "Cancel", name, password)) return;
        tried[tab] = e.Uri;
        (e.Response.UserName, e.Response.Password, e.Cancel) = (name.Text, password.Password, false);
      } finally { wait.Complete(); }
    });
  }
}
