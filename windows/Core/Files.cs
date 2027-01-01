using System.Text.Json;
using System.Text.Json.Serialization;

namespace SimpleBrowser;

/// <summary>Where the app keeps what it knows. Only this Windows user can read it.</summary>
static class Files {
  /// Another folder is for tests only.
  public static string Folder { get; set; } = Environment.GetEnvironmentVariable("SIMPLE_BROWSER_DATA")
    ?? Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Simple Browser");

  public static string In(params string[] parts) => Path.Combine([Folder, .. parts]);

  public static readonly JsonSerializerOptions Json = new() { PropertyNamingPolicy = JsonNamingPolicy.CamelCase, DefaultIgnoreCondition = JsonIgnoreCondition.WhenWritingNull };

  /// Written beside the old file, then put in place in one step.
  public static void Write(string file, byte[] data) {
    try {
      Directory.CreateDirectory(Path.GetDirectoryName(file)!);
      File.WriteAllBytes(file + ".new", data);
      File.Move(file + ".new", file, overwrite: true);
    } catch (Exception error) when (error is IOException or UnauthorizedAccessException) { Log("A file could not be written", error); }
  }

  public static void WriteJson<T>(string file, T value) => Write(file, JsonSerializer.SerializeToUtf8Bytes(value, Json));

  /// Nothing if there is no such file. One that can't be read is kept aside, rather than written over.
  public static T? ReadJson<T>(string file) where T : class {
    try {
      if (File.Exists(file)) return JsonSerializer.Deserialize<T>(File.ReadAllBytes(file), Json);
    } catch (JsonException) {
      try { File.Move(file, Path.ChangeExtension(file, null) + $"-{DateTimeOffset.UtcNow.ToUnixTimeSeconds()}.json"); } catch (IOException) { }
    } catch (Exception error) when (error is IOException or UnauthorizedAccessException) { Log("A file could not be read", error); }
    return null;
  }

  public static void Delete(string path) {
    try {
      if (Directory.Exists(path)) Directory.Delete(path, true); else File.Delete(path);
    } catch (Exception error) when (error is IOException or UnauthorizedAccessException) { }
  }

  public static void Log(string what, object? about = null) => System.Diagnostics.Trace.WriteLine($"{what}: {about}");

  // MARK: Names

  private static readonly HashSet<string> reserved = new(StringComparer.OrdinalIgnoreCase) { "CON", "PRN", "AUX", "NUL",
    "COM1", "COM2", "COM3", "COM4", "COM5", "COM6", "COM7", "COM8", "COM9", "LPT1", "LPT2", "LPT3", "LPT4", "LPT5", "LPT6", "LPT7", "LPT8", "LPT9" };

  /// A name that Windows accepts for a file or folder.
  public static string SafeName(string name, string other) {
    var text = new string([.. name.Select(c => c < 32 || c == 127 || "<>:\"/\\|?*".Contains(c) ? '-' : c)]).TrimEnd(' ', '.').TrimStart(' ', '.');
    if (text.Length == 0) return other;
    return reserved.Contains(text.Split('.')[0].TrimEnd()) ? "_" + text : text;
  }

  /// Adds a number when the name is taken, so nothing is ever replaced.
  public static string FreeName(string suggested, string folder, Func<string, bool>? isTaken = null) {
    var name = SafeName(suggested, "Download");
    var ending = Path.GetExtension(name);
    var start = name[..^ending.Length];
    if (start.Length > 180) start = start[..180].TrimEnd();
    var file = Path.Combine(folder, start + ending);
    for (var number = 2; File.Exists(file) || Directory.Exists(file) || isTaken?.Invoke(file) == true; number++) file = Path.Combine(folder, $"{start} {number}{ending}");
    return file;
  }

  /// So Windows checks the file before it is first opened.
  public static void MarkAsFromWeb(string file) {
    if (!OperatingSystem.IsWindows()) return;
    try { File.WriteAllText(file + ":Zone.Identifier", "[ZoneTransfer]\r\nZoneId=3\r\n"); } catch (Exception) { } // Not every disk can keep it
  }
}

/// <summary>What was chosen in the app, in one file.</summary>
sealed class Settings {
  private sealed class Kept {
    public string Theme { get; set; } = "windows";
    public string SearchEngine { get; set; } = "duckduckgo";
    public List<string> SitesWithAds { get; set; } = [];
    public HashSet<string> OpenedFromSites { get; set; } = [];
    public Dictionary<string, double[]> VideoPlaces { get; set; } = [];
    public double VideoVolume { get; set; } = 1;
    public Dictionary<string, DateTime> Lists { get; set; } = [];
  }

  public static Settings Shared { get; set; } = new();
  private readonly string file = Files.In("settings.json");
  private readonly Kept kept;

  public Settings() => kept = Files.ReadJson<Kept>(file) ?? new();
  private void Save() => Files.WriteJson(file, kept);

  public string Theme { get => kept.Theme; set { kept.Theme = value; Save(); } }
  public string SearchEngine { get => kept.SearchEngine; set { kept.SearchEngine = value; Save(); SearchChanged?.Invoke(); } }
  public event Action? SearchChanged;
  public double VideoVolume { get => kept.VideoVolume; set { kept.VideoVolume = Math.Clamp(value, 0, 1); Save(); } }

  /// When something was last done with a list of ads.
  public DateTime Date(string key) => kept.Lists.GetValueOrDefault(key);
  public void SetDate(string key) { kept.Lists[key] = DateTime.UtcNow; Save(); }

  // MARK: Sites that may show ads

  public event Action? AdsChanged;
  public IEnumerable<string> SitesWithAds => kept.SitesWithAds.Distinct().Order(StringComparer.OrdinalIgnoreCase);
  private static bool Covers(string site, string host) => host == site || host.EndsWith("." + site);

  public bool BlocksAds(Uri? page) => page == null || !kept.SitesWithAds.Any(site => Covers(site, page.Host.ToLowerInvariant()));

  public void BlockAds(string site) { kept.SitesWithAds.RemoveAll(s => s == site); Save(); AdsChanged?.Invoke(); }

  public void ToggleAds(Uri page) {
    var host = page.Host.ToLowerInvariant();
    if (BlocksAds(page)) kept.SitesWithAds.Add(Sites.Name(host)); else kept.SitesWithAds.RemoveAll(site => Covers(site, host));
    Save();
    AdsChanged?.Invoke();
  }

  // MARK: Sites that someone let open tabs

  public bool MayOpen(string from, string to) => kept.OpenedFromSites.Contains(from + " " + to);
  public void LetOpen(string from, string to) { if (kept.OpenedFromSites.Add(from + " " + to)) Save(); }

  // MARK: Where each video was stopped

  /// The seconds, and which part of the video that is.
  public double[]? VideoPlace(string name) => kept.VideoPlaces.GetValueOrDefault(name);

  /// Not for the first 10 seconds or the last 5%. Those start again.
  public void SetVideoPlace(string name, double seconds, double length) {
    if (!(length > 0)) return;
    foreach (var gone in kept.VideoPlaces.Keys.Where(key => !File.Exists(Path.Combine(VideoLibrary.Folder, key))).ToList()) kept.VideoPlaces.Remove(gone);
    if (seconds < 10 || seconds > length * 0.95) kept.VideoPlaces.Remove(name); else kept.VideoPlaces[name] = [seconds, seconds / length];
    Save();
  }

  /// For the same video in another quality.
  public void MoveVideoPlace(string from, string to) { if (VideoPlace(from) is { } place) { kept.VideoPlaces[to] = place; Save(); } }

  /// With the history, as these say where someone has been.
  public void Forget() {
    kept.VideoPlaces.Clear();
    kept.OpenedFromSites.Clear();
    Save();
  }
}
