using System.Text;
using System.Text.Json;
using System.Text.RegularExpressions;

namespace SimpleBrowser;

/// <summary>One address to try. Those of the video itself, and not of a page, need the headers that the page would send.</summary>
sealed record Candidate(Uri Address, IReadOnlyDictionary<string, string> Headers, string? Title = null) {
  public Candidate(Uri address) : this(address, new Dictionary<string, string>()) { }

  /// Another site gets only the site of the page and not its full address, as with everything a page loads.
  public static Dictionary<string, string> HeadersFor(Uri url, Uri? page, string agent) {
    var headers = new Dictionary<string, string> { ["User-Agent"] = agent };
    if (page == null || page.Scheme == "https" && url.Scheme == "http") return headers;
    var origin = page.GetLeftPart(UriPartial.Scheme) + page.Authority;
    if ((page.Scheme, page.Authority) == (url.Scheme, url.Authority)) headers["Referer"] = new UriBuilder(page) { UserName = "", Password = "", Fragment = "" }.Uri.AbsoluteUri;
    else (headers["Referer"], headers["Origin"]) = (origin + "/", origin);
    return headers;
  }
}

/// <summary>One line to pick from: a quality, or only the sound.</summary>
sealed record VideoChoice(string Name, int Quality = 0, bool IsSound = false, bool IsBest = false, long? Size = null, bool IsExact = false) {
  public sealed record Part(string Id, long? Size);
  public IReadOnlyList<Part> Parts { get; init; } = [];

  public string Format => string.Join('+', Parts.Select(part => $"b*[format_id=\"{Regex.Replace(part.Id, @"[""\\]", @"\$0")}\"]"));

  /// One number for the picture and the sound, by how large each is.
  public double Progress(IReadOnlyDictionary<string, double> done) {
    if (Parts.Count != 2) return done.Count == 0 ? 0 : done.Values.Max();
    var share = Parts[0].Size is { } picture && Parts[1].Size is { } sound && picture + sound > 0 ? (double)picture / (picture + sound) : 0.9;
    return Math.Min(1, share * done.GetValueOrDefault(Parts[0].Id) + (1 - share) * done.GetValueOrDefault(Parts[1].Id) + 1e-9);
  }

  /// A title as it can be the name of a file.
  public static string Plain(string title) {
    title = Files.SafeName(title, "Video");
    while (Encoding.UTF8.GetByteCount(title) > 150) title = title[..^(char.IsLowSurrogate(title[^1]) ? 2 : 1)];
    return Files.SafeName(title, "Video");
  }

  public string FileName(string title, string ending) => Plain(title) + (IsSound || Quality == 0 ? "" : $" {Quality}p") + "." + ending.TrimStart('.');
}

/// <summary>What yt-dlp knows about one video.</summary>
sealed class VideoInfo {
  public required string Json { get; init; }
  public required Candidate Candidate { get; init; }
  public string Title { get; private init; } = "";
  public bool IsLive { get; private init; }
  public double? Seconds { get; private init; } // How long it is, if the site says so
  public IReadOnlyList<VideoChoice> Choices { get; private init; } = [];
  public DateTime Date { get; } = DateTime.UtcNow;

  public static VideoInfo? Read(string json, Candidate candidate) {
    try {
      using var document = JsonDocument.Parse(json);
      var info = document.RootElement;
      if (info.ValueKind != JsonValueKind.Object) return null;
      var seconds = Number(info, "duration");
      var formats = info.TryGetProperty("formats", out var all) && all.ValueKind == JsonValueKind.Array ? all.EnumerateArray().ToList() : [info];
      return new() {
        Json = json, Candidate = candidate, Seconds = seconds,
        Title = Address.CleanTitle(candidate.Title ?? Text(info, "title") ?? ""), // An address of a video has no title of its own
        IsLive = info.TryGetProperty("is_live", out var live) && live.ValueKind == JsonValueKind.True,
        Choices = Choose([.. formats.Select(format => Format.Read(format, seconds)).OfType<Format>()]),
      };
    } catch (JsonException) { return null; }
  }

  public VideoChoice? ChoiceLike(VideoChoice old) {
    var same = Choices.Where(choice => choice.IsSound == old.IsSound).ToList();
    return same.FirstOrDefault(choice => choice.Quality <= old.Quality) ?? same.LastOrDefault();
  }

  private static string? Text(JsonElement info, string key) => info.TryGetProperty(key, out var value) && value.ValueKind == JsonValueKind.String ? value.GetString() : null;
  private static double? Number(JsonElement info, string key) => info.TryGetProperty(key, out var value) && value.ValueKind == JsonValueKind.Number ? value.GetDouble() : null;

  private sealed record Format(string Id, int Quality, bool HasPicture, bool HasSound, string Codec, string Sound, int Language, long? Size, bool IsExact) {
    public static Format? Read(JsonElement info, double? seconds) {
      if (Text(info, "format_id") is not { } id || info.TryGetProperty("has_drm", out var drm) && drm.ValueKind == JsonValueKind.True) return null;
      string? picture = Text(info, "vcodec"), sound = Text(info, "acodec"), ending = Text(info, "ext"); // Missing if yt-dlp can't tell
      // A wide film of 1920x800 is also called 1080p, and so is a tall one of 1080x1920.
      double width = Number(info, "width") ?? 0, height = Number(info, "height") ?? 0;
      var real = width > 0 ? Math.Max(Math.Min(width, height), Math.Max(width, height) * 9 / 16) : height;
      var quality = new[] { 2160, 1440, 1080, 720, 480, 360, 240, 144 }.FirstOrDefault(q => Math.Abs(real - q) <= q * 0.06, (int)Math.Round(real));
      var exact = Number(info, "filesize") ?? 0;
      var size = exact > 0 ? exact : Number(info, "filesize_approx") ?? Number(info, "tbr") * 125 * seconds;
      return new(id, quality, picture != "none" && ending is not ("m4a" or "mp3" or "aac" or "ogg" or "opus" or "wav" or "flac" or "weba" or "mhtml"), sound != "none",
        picture ?? "", sound ?? "", (int)(Number(info, "language_preference") ?? -1), size >= 1 ? (long)size : null, exact > 0);
    }

    /// How many apps on Windows can play it. The browser's own player can play all but the last kind.
    public int Plays => Codec == "" || Codec.StartsWith("avc") || Codec.StartsWith("h264") ? 3 : Codec.StartsWith("vp9") || Codec.StartsWith("vp09") ? 2 : Codec.StartsWith("av01") ? 1 : 0;
    public VideoChoice.Part Part => new(Id, Size);
  }

  /// `formats` is sorted, with the best one last.
  private static List<VideoChoice> Choose(List<Format> formats) {
    var sounds = formats.Where(f => f.HasSound && !f.HasPicture).ToList();
    var pictures = formats.Where(f => f.HasPicture).ToList();
    var own = sounds.Where(f => f.Language == sounds[^1].Language).ToList(); // Not one in another language
    var sound = own.LastOrDefault(f => f.Sound.StartsWith("mp4a") || f.Sound.StartsWith("aac")) ?? own.LastOrDefault();

    VideoChoice? Make(string name, int quality, List<Format> some) {
      if (some.Count == 0) return null;
      int Rank(Format f) => f.Plays + (sound == null && f.HasSound ? 10 : 0);
      var top = some.Max(Rank);
      var picture = some.Last(f => Rank(f) == top);
      List<Format> parts = picture.HasSound || sound == null ? [picture] : [picture, sound];
      return new(name, quality, IsBest: picture.Plays == 3, Size: parts.All(f => f.Size != null) ? parts.Sum(f => f.Size) : null, IsExact: parts.All(f => f.IsExact)) { Parts = [.. parts.Select(f => f.Part)] };
    }

    var qualities = pictures.Select(f => f.Quality).Where(q => q != 0).Distinct().OrderDescending().ToList();
    if (qualities.Count > 0) {
      var largest = qualities[0];
      qualities = [.. qualities.Where(q => q is >= 360 and <= 2160)];
      if (qualities.Count == 0) qualities = [largest];
    }
    if (qualities.Count > 6) qualities = [.. qualities.Where(q => q is 2160 or 1440 or 1080 or 720 or 480 or 360)];
    List<VideoChoice> choices;
    if (qualities.Count > 1) {
      choices = [.. qualities.Select(q => Make($"{q}p" + (q == 2160 ? " (4K)" : ""), q, [.. pictures.Where(f => f.Quality == q)])).OfType<VideoChoice>()];
      var best = choices.FindIndex(choice => choice.IsBest && choice.Quality <= 1080);
      choices = [.. choices.Select((choice, index) => choice with { IsBest = index == best })];
    } else {
      choices = Make("Video", qualities.FirstOrDefault(), qualities.Count == 0 ? pictures : [.. pictures.Where(f => f.Quality == qualities[0])]) is { } only ? [only with { IsBest = false }] : [];
    }
    // Without a separate sound, it is cut out of a small video
    if ((sound ?? pictures.FirstOrDefault(f => f.HasSound)) is { } source) choices.Add(new("Sound only", IsSound: true, Size: sound?.Size, IsExact: sound?.IsExact ?? false) { Parts = [source.Part] });
    return choices;
  }
}

/// <summary>Why a video could not be saved. When there are several reasons, the first here is shown.</summary>
enum Problem { Protected, Live, Robot, Hidden, Country, Account, Ffmpeg, Outdated, Offline, Other }

static class Problems {
  private static readonly (Problem, string)[] words = [ // The first that fits counts
    (Problem.Robot, @"not a bot|not a robot|anti-bot|captcha|HTTP Error 429|too many requests|rate-limited"),
    (Problem.Hidden, @"\bprivate\b"),
    (Problem.Protected, @"\bDRM\b"),
    (Problem.Country, @"your (country|location|region)\b|geo.?restrict"),
    (Problem.Account, @"\bsign in\b|\blog(ged)?[ -]?in\b|--cookies|members.only|channel's members|registered users|subscribers|requires payment|\bpremium\b|HTTP Error 401"),
    (Problem.Ffmpeg, @"ffmpeg.*not (found|installed)"),
    (Problem.Outdated, @"HTTP Error 403|unable to extract|player response|no such option|requested format is not available|latest version"),
    (Problem.Offline, @"resolve|getaddrinfo|network is unreachable|no route to host|connection (refused|reset|aborted)|forcibly closed|timed out|internet connection"),
  ];

  /// From the last line of yt-dlp.
  public static Problem Read(string line) {
    var text = Regex.Replace(line, @"https?://\S+|^ERROR: \[[^\]]+\] \S+: ", ""); // Without addresses and the video's id, which can have any word in them
    foreach (var (problem, pattern) in words) if (Regex.IsMatch(text, pattern, RegexOptions.IgnoreCase)) return problem;
    return Problem.Other;
  }

  /// Another address must not get around these.
  public static bool IsFinal(this Problem problem) => problem is Problem.Protected or Problem.Live;

  public static string Text(this Problem problem, Uri? page) => problem switch {
    Problem.Protected => "This video is copy-protected, so it can't be saved.",
    Problem.Live => "Live videos can't be saved.",
    Problem.Robot => $"{(VideoLibrary.Site(page) is "youtube.com" ? "YouTube" : "This site")} thinks this connection is a robot. If you use a VPN or Cloudflare WARP, turn it off and try again.",
    Problem.Hidden => "This video is private.",
    Problem.Country => "This video is blocked in your country.",
    Problem.Account => "This video needs a membership or a sign-in.",
    Problem.Ffmpeg => "ffmpeg is missing. Run this in Terminal: winget install Gyan.FFmpeg",
    Problem.Outdated => "yt-dlp may be too old for this site. Run this in Terminal: winget upgrade yt-dlp.yt-dlp",
    Problem.Offline => "Couldn't reach the site. Check your connection.",
    _ => "Couldn't save this video.",
  };
}

/// <summary>How long the rest of a download takes, from its speed over the last 20 seconds.</summary>
sealed class TimeLeft {
  private readonly List<(double Time, double Bytes)> steps = [];
  private double? seconds;
  private double least = double.PositiveInfinity, updated; // The least since it last went up
  private string text = "";

  /// Empty for the first three seconds. It changes at most once a second.
  public string Update(double bytes, double size, double time) {
    if (steps.Count == 0 || bytes > steps[^1].Bytes) steps.Add((time, bytes)); // Several small steps can look the same, as they are rounded
    while (steps.Count > 2 && time - steps[1].Time > 20) steps.RemoveAt(0);
    var (first, last) = (steps[0], steps[^1]);
    if (last.Time - first.Time < 3 || time - updated < 1) return text;
    var left = Math.Max(0, (size - last.Bytes) / ((last.Bytes - first.Bytes) / (last.Time - first.Time)) - (time - last.Time));
    seconds = seconds is { } before ? (before - (time - updated)) * 0.7 + left * 0.3 : left; // Follows a new speed little by little
    updated = time;
    if (seconds < least || seconds > least * 1.15) { // It goes up only when it really takes longer, and not back and forth
      least = seconds.Value;
      text = Text(least);
    }
    return text;
  }

  public static string Text(double seconds) {
    var fives = Math.Max(1, (int)Math.Round(seconds / 5)) * 5;
    if (fives < 60) return $"{fives} sec left";
    var minutes = Math.Max(1, (int)Math.Round(seconds / 60));
    return minutes < 60 ? $"{minutes} min left" : $"{minutes / 60} hr{(minutes % 60 == 0 ? "" : $" {minutes % 60} min")} left";
  }
}
