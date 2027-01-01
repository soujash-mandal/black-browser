using System.Runtime.InteropServices;
using System.Windows;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using Microsoft.Web.WebView2.Core;

namespace SimpleBrowser;

/// <summary>Keeps ads from loading, with EasyList. A second list only stops jumps to ad sites. youtube.js takes care of the ads inside YouTube's videos.</summary>
static class AdBlocker {
  private static readonly Uri source = new("https://easylist.to/easylist/easylist.txt"), jumpSource = new("https://raw.githubusercontent.com/hagezi/dns-blocklists/main/adblock/popupads.txt");
  private static readonly string listFile = Files.In("ads", "easylist.txt"), jumpFile = Files.In("ads", "jump-sites.txt");
  private static FilterList? list;
  private static HashSet<string> adSites = [], jumpSites = [];
  private static Task? loading;
  public static event Action? Changed; // The lists

  /// What was stored earlier. The first page waits for it, as it would show ads otherwise.
  public static Task Load() => loading ??= Read();

  private static async Task Read() {
    var (rules, ads, jumps) = await Task.Run(() => {
      var text = ReadText(listFile);
      return (text == null ? null : new FilterList(text), text == null ? [] : FilterList.AdSites(text), FilterList.AdSites(ReadText(jumpFile) ?? ""));
    });
    (list, adSites, jumpSites) = (rules, ads, jumps);
  }

  private static string? ReadText(string file) { try { return File.Exists(file) ? File.ReadAllText(file) : null; } catch (Exception error) when (error is IOException or UnauthorizedAccessException) { return null; } }

  // MARK: Pages

  /// If a page may not load this.
  public static bool Blocks(Uri url, Uri? from, Uri? page, CoreWebView2WebResourceContext context) => Settings.Shared.BlocksAds(page) && list?.Blocks(url, from ?? page, context switch {
    CoreWebView2WebResourceContext.Document => Kind.Frame, CoreWebView2WebResourceContext.Stylesheet => Kind.Style, CoreWebView2WebResourceContext.Image => Kind.Image,
    CoreWebView2WebResourceContext.Media => Kind.Media, CoreWebView2WebResourceContext.Font => Kind.Font, CoreWebView2WebResourceContext.Script => Kind.Script,
    CoreWebView2WebResourceContext.XmlHttpRequest or CoreWebView2WebResourceContext.Fetch or CoreWebView2WebResourceContext.EventSource => Kind.Fetch,
    CoreWebView2WebResourceContext.Websocket => Kind.Socket, CoreWebView2WebResourceContext.Ping => Kind.Ping, _ => Kind.Other }) == true;

  /// What hides the rest of the ads in a frame.
  public static string Styles(Uri frame, Uri? page) => Settings.Shared.BlocksAds(page) ? list?.Styles(frame) ?? "" : "";

  /// If a page is sending someone to a site that is only there for ads. Opening such a site yourself, and moving around in it, is fine.
  public static bool IsAd(Uri url, Uri? page) => Settings.Shared.BlocksAds(page) && url.Host != "" && FilterList.IsAdSite(url.Host, page?.Host, adSites, jumpSites);

  // MARK: The lists

  /// Gets a new copy of each list when the last one is over three days old.
  public static async void Update() {
    await Load();
    // Side by side, so one that fails doesn't hold up the other
    await Task.WhenAll(Renew("adList", list == null, source, listFile, text => (new FilterList(text), FilterList.AdSites(text)), made => (list, adSites) = made),
      Renew("jumpList", jumpSites.Count == 0, jumpSource, jumpFile, FilterList.AdSites, made => jumpSites = made));
  }

  private static async Task Renew<T>(string name, bool isMissing, Uri source, string file, Func<string, T> read, Action<T> use) {
    // One that is missing is tried again sooner.
    TimeSpan Age(string key) => (DateTime.UtcNow - Settings.Shared.Date(name + key)).Duration();
    if (!isMissing && (Age("Date") < TimeSpan.FromDays(3) || Age("Tried") < TimeSpan.FromHours(1)) || Age("Tried") < TimeSpan.FromSeconds(30)) return;
    Settings.Shared.SetDate(name + "Tried");
    try {
      var (made, sites) = await Task.Run(async () => {
        using var answer = await Web.Plain.GetAsync(source);
        answer.EnsureSuccessStatusCode();
        var data = await answer.Content.ReadAsByteArrayAsync();
        var text = System.Text.Encoding.UTF8.GetString(data);
        if (!text.StartsWith("[Adblock") || data.Length < 500_000) throw new InvalidDataException("Not a whole list");
        var made = read(text);
        Files.Write(file, data);
        return (made, FilterList.AdSites(text).Count);
      });
      if (sites <= 10_000) return;
      use(made);
      Settings.Shared.SetDate(name + "Date");
      Changed?.Invoke();
    } catch (Exception error) when (error is HttpRequestException or TaskCanceledException or IOException) { Files.Log("A list of ads could not be updated", error); } // The one from before stays in use
  }
}

/// <summary>For what the app itself asks from the web. It keeps no cookies and sends none.</summary>
static class Web {
  public static readonly HttpClient Plain = Make();
  private static HttpClient Make() {
    var client = new HttpClient(new SocketsHttpHandler { UseCookies = false, AutomaticDecompression = System.Net.DecompressionMethods.All }) { Timeout = TimeSpan.FromSeconds(60), MaxResponseContentBufferSize = 20_000_000 };
    client.DefaultRequestHeaders.UserAgent.ParseAdd("Mozilla/5.0 (Windows NT 10.0; Win64; x64)");
    return client;
  }
}

/// <summary>The icons of the sites in the history.</summary>
static class SiteIcon {
  public const int Limit = 1000;
  private static string Folder => Files.In("icons");
  private static readonly Dictionary<string, BitmapSource?> known = []; // By site, also when there is none
  private static Task writing = Task.CompletedTask;

  /// The icon if it is known. It never asks a site for one.
  public static ImageSource? Known(Uri? url) {
    var site = Sites.Name(url?.Host);
    if (!known.TryGetValue(site, out var icon)) known[site] = icon = History.Shared.Has(site) ? Read(site) : null;
    return icon;
  }

  /// The icon, or else the name of the symbol for a globe.
  public static object Or(Uri? url) => Known(url) ?? (object)"globe";

  public static FrameworkElement View(Uri url) {
    if (Known(url) is not { } icon) return Icons.Make("globe", 16, "dim");
    var image = new System.Windows.Controls.Image { Source = icon, Width = 16, Height = 16 };
    RenderOptions.SetBitmapScalingMode(image, BitmapScalingMode.HighQuality);
    return image;
  }

  public static BitmapSource? Decode(byte[] data) {
    try {
      var picture = BitmapFrame.Create(new MemoryStream(data), BitmapCreateOptions.IgnoreColorProfile, BitmapCacheOption.OnLoad);
      picture.Freeze();
      return picture;
    } catch (Exception error) when (error is NotSupportedException or FileFormatException or IOException or ArgumentException or OverflowException or COMException) { return null; }
  }

  public static void Remember(BitmapSource icon, string host) {
    var site = Sites.Name(host);
    if (!History.Shared.Has(site) || FileFor(site) is not { } file) return;
    known[site] = icon;
    // Drawn anew at one small size, so nothing of the site's own file is kept.
    var drawing = new DrawingVisual();
    RenderOptions.SetBitmapScalingMode(drawing, BitmapScalingMode.HighQuality);
    using (var context = drawing.RenderOpen()) context.DrawImage(icon, new(0, 0, 32, 32));
    var small = new RenderTargetBitmap(32, 32, 96, 96, PixelFormats.Pbgra32);
    small.Render(drawing);
    var encoder = new PngBitmapEncoder();
    encoder.Frames.Add(BitmapFrame.Create(small));
    var data = new MemoryStream();
    encoder.Save(data);
    Later(() => { Files.Write(file, data.ToArray()); Trim(); });
  }

  /// One site's, or all of them.
  public static void Forget(string? site) {
    if (site == null) { known.Clear(); Later(() => Files.Delete(Folder)); return; }
    known.Remove(site);
    if (FileFor(site) is { } file) Later(() => Files.Delete(file));
  }

  private static void Later(Action run) => writing = writing.ContinueWith(_ => run(), TaskScheduler.Default);
  /// Returns when everything is written, for when the app quits.
  public static void Finish() => writing.Wait(3000);

  /// Past the limit, the icons of the sites that were not visited for longest go.
  private static void Trim() {
    var files = new DirectoryInfo(Folder) is { Exists: true } folder ? folder.GetFiles() : [];
    foreach (var file in files.OrderBy(file => file.LastWriteTimeUtc).Take(Math.Max(0, files.Length - Limit))) Files.Delete(file.FullName);
  }

  /// Only letters, digits, dots and dashes stay as they are, so a name can't lead to another folder.
  private static string? FileFor(string site) {
    var name = string.Concat(site.Select(c => c is >= 'a' and <= 'z' or >= '0' and <= '9' or '.' or '-' ? c.ToString() : $"%{(int)c:x}"));
    return site == "" || name.Length > 200 ? null : Path.Combine(Folder, name + "_.png"); // The line at the end also keeps a name such as con apart from the ones Windows has for itself
  }

  /// Takes only what `Remember` could have written: a small PNG of the right size.
  private static BitmapSource? Read(string site) => Data(site) is { } data && Decode(data) is { PixelWidth: 32, PixelHeight: 32 } icon ? icon : null;

  public static byte[]? Data(string site) {
    try {
      return FileFor(site) is { } file && new FileInfo(file) is { Exists: true, Length: < 20_000 } && File.ReadAllBytes(file) is [0x89, 0x50, 0x4e, 0x47, ..] data ? data : null;
    } catch (Exception error) when (error is IOException or UnauthorizedAccessException) { return null; }
  }
}

/// <summary>Finds the pictures of the cards in the collections.</summary>
static class Pictures {
  private static readonly HashSet<string> asked = []; // Once for each link while the app runs

  /// What the page says about a link that was just saved from it, or that has no picture of the page yet.
  public static async Task Complete(SavedLink link, Tab tab) {
    if (!asked.Add(link.Id)) return;
    if (await tab.About() is not { } about || tab.Place is not { } url || Collections.Shared.For(url)?.Link != link) { asked.Remove(link.Id); return; } // It went to another page meanwhile
    if (link.HasVideo) {
      if (about.Seconds > 0) Collections.Shared.Edit(link, () => link.Seconds = about.Seconds);
      if (about.Frame is { } frame && link.Frame == null) KeepFrame(frame, link);
    }
    await Find(link, about.Images, about.Icons);
  }

  /// A frame of the video itself.
  public static void KeepFrame(byte[] picture, SavedLink link) {
    if (Small(picture) is { IsBlack: false } small && Collections.Shared.WritePicture(link, small.Jpeg, "-frame") is { } name) Collections.Shared.Edit(link, () => link.Frame = name);
  }

  /// Asked for once. The first picture that is only about this page is the best. Any other is kept for when there is no frame.
  public static async Task Find(SavedLink link, IReadOnlyList<Uri> images, IReadOnlyCollection<string>? icons = null) {
    if (link.Marks != null) return;
    var id = Sites.YouTubeId(link.Address);
    if (id != null) images = [new($"https://i.ytimg.com/vi/{id}/hq720.jpg"), new($"https://i.ytimg.com/vi/{id}/hqdefault.jpg")];
    (byte[] Jpeg, List<string> Marks)? spare = null;
    var hasFailed = false;
    foreach (var url in images.Where(Address.IsWeb)) {
      var address = Collections.Mark(System.Text.Encoding.UTF8.GetBytes(url.AbsoluteUri));
      var isGeneric = Path.GetExtension(url.AbsolutePath).ToLowerInvariant() is ".ico" or ".svg" || icons?.Contains(url.AbsoluteUri) == true;
      if (isGeneric && link.HasVideo) continue;
      if (id == null && Collections.Shared.IsShared(address, link)) isGeneric = true;
      byte[] data;
      try {
        using var limit = new CancellationTokenSource(TimeSpan.FromSeconds(15));
        using var answer = await Web.Plain.GetAsync(url, limit.Token);
        if (answer.StatusCode != System.Net.HttpStatusCode.OK) continue;
        data = await answer.Content.ReadAsByteArrayAsync(limit.Token);
      } catch (Exception error) when (error is HttpRequestException or TaskCanceledException or IOException) { hasFailed = true; continue; }
      if (data.Length >= 10_000_000 || await Task.Run(() => Small(data)) is not { } small) continue;
      List<string> marks = [address, Collections.Mark(data)];
      if (small.Side < 200 || id == null && Collections.Shared.IsShared(marks[1], link)) isGeneric = true;
      if (!isGeneric) { Keep(link, small.Jpeg, marks, null); return; }
      spare ??= (small.Jpeg, marks);
    }
    if (spare is { } kept) Keep(link, kept.Jpeg, kept.Marks, true);
    else if (!hasFailed && (images.Count > 0 || id == null)) Collections.Shared.Edit(link, () => link.Marks = []);
  }

  private static void Keep(SavedLink link, byte[] jpeg, List<string> marks, bool? isGeneric) {
    if (Collections.Shared.WritePicture(link, jpeg, "") is { } name) Collections.Shared.Edit(link, () => (link.Picture, link.Marks, link.IsGeneric) = (name, marks, isGeneric));
  }

  /// Drawn anew, so nothing of the site's own file is kept. Never larger than the site's own.
  public static (byte[] Jpeg, int Side, bool IsBlack)? Small(byte[] data) {
    if (SiteIcon.Decode(data) is not { PixelWidth: > 16 } picture) return null;
    var scale = Math.Min(1, 800.0 / Math.Max(picture.PixelWidth, picture.PixelHeight));
    BitmapSource Scaled(double x, double y, PixelFormat format) => new FormatConvertedBitmap(new TransformedBitmap(picture, new ScaleTransform(x, y)), format, null, 0);
    var small = Scaled(scale, scale, PixelFormats.Bgr24);
    var encoder = new JpegBitmapEncoder { QualityLevel = 80 };
    encoder.Frames.Add(BitmapFrame.Create(small));
    var jpeg = new MemoryStream();
    encoder.Save(jpeg);
    var tiny = Scaled(16.0 / picture.PixelWidth, 9.0 / picture.PixelHeight, PixelFormats.Gray8);
    var pixels = new byte[tiny.PixelWidth * tiny.PixelHeight];
    tiny.CopyPixels(pixels, tiny.PixelWidth, 0);
    return (jpeg.ToArray(), Math.Max(small.PixelWidth, small.PixelHeight), !pixels.Any(pixel => pixel > 24));
  }
}

/// <summary>Files that were deleted in the app. They go to the Recycle Bin a little later, so Undo can bring them back.</summary>
static partial class Trash {
  private static readonly TimeSpan undoTime = TimeSpan.FromSeconds(10); // A little longer than the note with Undo
  private static readonly List<(string From, string To)> waiting = [];
  private static string Folder => Path.Combine(VideoLibrary.Folder, ".deleted");

  /// Returns what brings the file back, and that returns its path. Nothing if it couldn't be moved.
  public static Func<string?>? Put(string file) {
    var place = Path.Combine(Folder, Guid.NewGuid().ToString("N"), Path.GetFileName(Path.GetDirectoryName(file)!), Path.GetFileName(file)); // With the site, for what was left from before
    try {
      Directory.CreateDirectory(Path.GetDirectoryName(place)!);
      File.SetAttributes(Folder, FileAttributes.Hidden | FileAttributes.Directory);
      File.Move(file, place);
    } catch (Exception error) when (error is IOException or UnauthorizedAccessException) { Files.Log("A file could not be deleted", error); return null; }
    var item = (file, place);
    waiting.Add(item);
    _ = Later();
    async Task Later() { await Task.Delay(undoTime); if (waiting.Remove(item)) Recycle(item); }
    return () => {
      if (!waiting.Remove(item)) return null;
      return MoveBack(item);
    };
  }

  private static string? MoveBack((string From, string To) item) {
    try {
      Directory.CreateDirectory(Path.GetDirectoryName(item.From)!);
      var back = File.Exists(item.From) ? Files.FreeName(Path.GetFileName(item.From), Path.GetDirectoryName(item.From)!) : item.From;
      File.Move(item.To, back);
      Files.Delete(Path.GetDirectoryName(Path.GetDirectoryName(item.To))!);
      return back;
    } catch (Exception error) when (error is IOException or UnauthorizedAccessException) { Files.Log("A file could not be put back", error); return null; }
  }

  /// From its own folder, so that Restore in the Recycle Bin puts it there.
  private static void Recycle((string From, string To) item) {
    if (MoveBack(item) is not { } file) return;
    VideoLibrary.IsGone.Add(file);
    var work = new Operation { Kind = 3, From = file + "\0\0", Flags = 0x40 | 0x10 | 0x4 | 0x400 }; // Delete, with undo, and without questions
    var failed = SHFileOperation(ref work) != 0 && File.Exists(file);
    VideoLibrary.IsGone.Remove(file);
    if (failed) { Files.Log("A file could not go to the Recycle Bin", file); VideoLibrary.TellChanged(); } // It is back then, rather than lost
  }

  /// Everything that waits, for when the app quits.
  public static void Finish() { foreach (var item in waiting.ToList()) Recycle(item); waiting.Clear(); }

  /// What an earlier run of the app had no time for.
  public static void Tidy() {
    if (!Directory.Exists(Folder)) return;
    foreach (var file in Directory.EnumerateFiles(Folder, "*", SearchOption.AllDirectories).ToList())
      Recycle((Path.Combine(VideoLibrary.Folder, Path.GetFileName(Path.GetDirectoryName(file)!), Path.GetFileName(file)), file));
    try { if (!Directory.EnumerateFiles(Folder, "*", SearchOption.AllDirectories).Any()) Directory.Delete(Folder, true); } catch (Exception error) when (error is IOException or UnauthorizedAccessException) { }
  }

  [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
  private struct Operation {
    public nint Window;
    public uint Kind;
    public string From;
    public string? To;
    public ushort Flags;
    [MarshalAs(UnmanagedType.Bool)] public bool WasStopped;
    public nint Names;
    public string? Title;
  }
#pragma warning disable SYSLIB1054 // The struct has strings in it
  [DllImport("shell32.dll", CharSet = CharSet.Unicode, EntryPoint = "SHFileOperationW")] private static extern int SHFileOperation(ref Operation operation);
#pragma warning restore SYSLIB1054
}

/// <summary>File Explorer.</summary>
static class Explorer {
  public static void Show(string file) => Run($"/select,\"{file}\"");
  public static void OpenDownloads() {
    try { Directory.CreateDirectory(VideoLibrary.Folder); } catch (Exception error) when (error is IOException or UnauthorizedAccessException) { return; }
    Run($"\"{VideoLibrary.Folder}\"");
  }
  private static void Run(string arguments) { try { System.Diagnostics.Process.Start("explorer.exe", arguments)?.Dispose(); } catch (System.ComponentModel.Win32Exception) { } }
}

/// <summary>One file being saved to the folder of its site. See VideoLibrary. It carries on when its tab is closed, and never opens the file.</summary>
static class Download {
  private static readonly HashSet<string> running = new(StringComparer.OrdinalIgnoreCase);
  public static bool IsAnyRunning => running.Count > 0;
  public static bool IsArriving(string file) => running.Contains(file);

  public static void Start(CoreWebView2DownloadStartingEventArgs e, Uri? page, Browser browser) {
    e.Handled = true; // No list of its own
    var suggested = Path.GetFileName(e.ResultFilePath);
    string file;
    try {
      var source = new[] { page, Address.Parse(e.DownloadOperation.Uri) }.FirstOrDefault(url => Address.IsWeb(url) && url!.Host != ""); // The page, or else the file itself
      file = Files.FreeName(suggested, VideoLibrary.FolderFor(source), running.Contains);
    } catch (Exception error) when (error is IOException or UnauthorizedAccessException) {
      e.Cancel = true;
      browser.ShowNote($"Couldn't make the folder for {suggested}");
      return;
    }
    e.ResultFilePath = file;
    running.Add(file);
    var name = Path.GetFileName(file);
    browser.ShowNote($"Downloading {name}…", stays: true);
    var operation = e.DownloadOperation;
    void Changed(object? sender, object arguments) {
      if (operation.State == CoreWebView2DownloadState.InProgress) return;
      operation.StateChanged -= Changed;
      running.Remove(file);
      if (operation.State == CoreWebView2DownloadState.Interrupted) {
        operation.Cancel(); // Also takes away the part that arrived
        Files.Delete(file);
        browser.ShowNote($"Couldn't download {name}", ends: true);
        return;
      }
      Files.MarkAsFromWeb(file);
      browser.ShowNote($"Saved {name}", ends: true);
      if (page != null) Collections.Shared.Attach(file, page);
      VideoLibrary.TellChanged();
    }
    operation.StateChanged += Changed;
  }
}

/// <summary>Restarts the app into a newer build. That waits in a folder named new, beside the running one.</summary>
static class Update {
  public static readonly string Running = typeof(Update).Assembly.GetName().Version!.ToString(3);
  private static readonly string app = Environment.ProcessPath!;
  private static readonly string next = Path.Combine(AppContext.BaseDirectory, "new", "Simple Browser.exe");

  /// The newer build, if there is one.
  public static string? Waiting {
    get {
      if (!File.Exists(next)) return null;
      var found = System.Diagnostics.FileVersionInfo.GetVersionInfo(next);
      var version = new Version(found.FileMajorPart, found.FileMinorPart, found.FileBuildPart);
      return version > Version.Parse(Running) ? version.ToString() : null;
    }
  }

  /// A restart would lose what is being saved.
  public static bool HasToWait => Download.IsAnyRunning || VideoDownload.IsAnyRunning;

  /// Quits, then opens the new build with the same windows and tabs. False if that can't be done.
  public static bool Restart(IReadOnlyList<Browser> browsers) {
    if (Waiting == null || HasToWait || !SavedWindow.Save(browsers)) return false;
    var old = app + ".old";
    try {
      // Windows lets a program that runs be renamed, but not replaced.
      File.Delete(old);
      File.Move(app, old);
      try { File.Move(next, app); } catch { File.Move(old, app); throw; }
      System.Diagnostics.Process.Start(new System.Diagnostics.ProcessStartInfo(app, ["--after", Environment.ProcessId.ToString()]) { UseShellExecute = false })?.Dispose();
    } catch (Exception error) when (error is IOException or UnauthorizedAccessException or System.ComponentModel.Win32Exception) {
      Files.Log("Couldn't update", error);
      SavedWindow.Take();
      return false;
    }
    return true;
  }

  /// The build from before an update.
  public static void Tidy() { if (File.Exists(app + ".old")) Files.Delete(app + ".old"); }
}

/// <summary>A tab from before an update. The pages to go back and forward to are not kept, as WebView2 can't hand them over.</summary>
sealed record SavedTab(Uri? Address = null, string Title = "", double Zoom = 1);

/// <summary>The windows, kept in a file from the moment the app quits for an update until the new one opens.</summary>
sealed record SavedWindow(double[] Frame, bool IsMaximized, bool IsFullScreen, int Active, List<SavedTab> Tabs) {
  private static string Path => Files.In("windows.json");

  /// The front window comes last.
  public static bool Save(IReadOnlyList<Browser> browsers) {
    Files.WriteJson(Path, browsers.OrderBy(browser => browser.LastUsed).Select(browser => browser.Keep()).ToList());
    return File.Exists(Path);
  }

  /// Removes the file first, so nothing in it can keep the app from opening twice.
  public static List<SavedWindow> Take() {
    var saved = Files.ReadJson<List<SavedWindow>>(Path) ?? [];
    Files.Delete(Path);
    return [.. saved.Where(window => window is { Tabs.Count: > 0, Frame.Length: 4 })];
  }
}
