using System.Text.RegularExpressions;

namespace SimpleBrowser;

/// <summary>One video or sound that was downloaded.</summary>
sealed partial record SavedVideo(string File, string Site, long Size, DateTime Date) {
  [GeneratedRegex(@" (\d{3,4}p)(?=( \d+)?$)")] private static partial Regex AtEnd();

  /// The quality is at the end of the file's name. See VideoChoice.FileName.
  private Match Place => AtEnd().Match(Path.GetFileNameWithoutExtension(File));
  public string FileName => Path.GetFileName(File);
  public string Name => Site + "/" + FileName;
  public bool IsSound => VideoLibrary.Sounds.Contains(Path.GetExtension(File).ToLowerInvariant());
  public string Title { get { var name = Path.GetFileNameWithoutExtension(File); return !IsSound && Place is { Success: true } place ? name.Remove(place.Index, place.Length) : name; } }
  public string Quality => !IsSound && Place is { Success: true } place ? place.Groups[1].Value : "";
  public string DownloadedText => Quality == "" ? "Downloaded" : "Downloaded · " + Quality;
}

/// <summary>Everything that was downloaded, in one folder for each site. Only videos and sounds are shown in the collections.
/// The folders are all there is to it: files can be moved or removed in File Explorer too.</summary>
static partial class VideoLibrary {
  public static string Folder { get; set; } = Path.Combine(Environment.GetEnvironmentVariable("SIMPLE_BROWSER_VIDEOS")
    ?? Environment.GetFolderPath(Environment.SpecialFolder.MyVideos), "Simple Browser");
  public static readonly HashSet<string> Sounds = [".m4a", ".mp3", ".aac", ".wav", ".flac"];
  private static readonly HashSet<string> videos = [".mp4", ".m4v", ".mov"];
  /// A part of a video is no card yet.
  public static Func<string, bool> IsArriving { get; set; } = _ => false;
  /// On their way to the Recycle Bin.
  public static readonly HashSet<string> IsGone = [];
  public static event Action? Changed;
  public static void TellChanged() => Changed?.Invoke();

  /// Such as youtube.com, for all of its addresses.
  public static string Site(Uri? page) {
    if (page != null && Sites.YouTubeId(page) != null) return "youtube.com"; // Also for youtu.be
    var site = Sites.Name(page?.Host);
    if (site.StartsWith("m.") && site[2..].Contains('.')) site = site[2..]; // For phones
    return Files.SafeName(site.Trim('.'), "Other");
  }

  /// Made when it is first needed.
  public static string FolderFor(Uri? page) => Directory.CreateDirectory(Path.Combine(Folder, Site(page))).FullName;

  public static List<SavedVideo> All() {
    try {
      if (!Directory.Exists(Folder)) return [];
      return [.. new DirectoryInfo(Folder).EnumerateDirectories().Where(folder => !folder.Name.StartsWith('.')).SelectMany(folder => folder.EnumerateFiles()).Select(file => At(file)).OfType<SavedVideo>().OrderByDescending(v => v.Date).ThenBy(v => v.File)];
    } catch (Exception error) when (error is IOException or UnauthorizedAccessException) { return []; }
  }

  public static SavedVideo? At(string file) => At(new FileInfo(file));
  private static SavedVideo? At(FileInfo file) {
    var ending = file.Extension.ToLowerInvariant();
    if (!videos.Contains(ending) && !Sounds.Contains(ending) || !file.Exists || file.Name.StartsWith('.') || IsArriving(file.FullName) || IsGone.Contains(file.FullName)) return null;
    return new(file.FullName, file.Directory!.Name, file.Length, file.CreationTimeUtc);
  }

  /// Such as 84 MB or 1.2 GB.
  public static string SizeText(long bytes) {
    static string One(double number) => number.ToString("0.#", System.Globalization.CultureInfo.CurrentCulture);
    var megabytes = bytes / 1e6;
    if (megabytes < 1) return $"{Math.Max(1, (int)(megabytes * 1000))} KB";
    if (megabytes < 9.95) return One(megabytes) + " MB";
    return megabytes < 999.5 ? $"{(int)Math.Round(megabytes)} MB" : One(megabytes / 1000) + " GB";
  }
}
