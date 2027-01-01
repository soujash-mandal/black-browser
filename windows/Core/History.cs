using System.Text.Json.Serialization;

namespace SimpleBrowser;

/// <summary>A page that was visited.</summary>
sealed class Visit {
  public required Uri Url { get; init; }
  public string Title { get; set; } = "";
  public int Count { get; set; }
  public DateTime Last { get; set; }

  [JsonIgnore] public string Short => field ??= Address.Shorten(Url.AbsoluteUri);
  [JsonIgnore] public string Start => field ??= Short.ToLowerInvariant();
  [JsonIgnore] public string Site => field ??= Start.Split('/', '?', '#')[0]; // The first part of that
  [JsonIgnore] public string Words { get { if (words.Title != Title || words.Text == null) words = (Title, $"{Url.AbsoluteUri} {Title}".ToLowerInvariant()); return words.Text!; } } // What a search looks through
  private (string Title, string? Text) words = ("", null);
}

/// <summary>The pages that were visited. It is kept in one file on this PC and never sent anywhere.</summary>
sealed class History {
  public static History Shared { get; set; } = new();
  private const int limit = 10_000;

  private readonly string file = Files.In("history.json");
  private readonly Dictionary<string, Visit> visits = [];
  private List<Visit>? sorted;
  private readonly object writing = new();
  public bool IsSaving { get; private set; }

  public event Action? Changed;
  /// Called once when there is something to save. The app saves a little later.
  public Action? OnDirty { get; set; }
  /// A site's icon goes with its last page. Nothing stands for all sites.
  public Action<string?>? OnForget { get; set; }

  public History() { foreach (var visit in Files.ReadJson<List<Visit>>(file) ?? []) visits.TryAdd(visit.Url.AbsoluteUri, visit); }

  // MARK: Changes

  public void Visit(Uri url, string title) {
    if (Clean(url) is not { } clean) return;
    if (visits.TryGetValue(clean.AbsoluteUri, out var old)) {
      if (title != "") old.Title = title;
      (old.Count, old.Last) = (old.Count + 1, DateTime.UtcNow);
    } else {
      visits[clean.AbsoluteUri] = new() { Url = clean, Title = title, Count = 1, Last = DateTime.UtcNow };
      if (visits.Count > limit) Drop(visits.Values.MinBy(v => v.Last)!.Url.AbsoluteUri);
    }
    Save();
  }

  public void SetTitle(Uri url, string title) {
    if (Clean(url) is not { } clean || !visits.TryGetValue(clean.AbsoluteUri, out var old) || old.Title == title || title == "") return;
    old.Title = title;
    Save();
  }

  public void Remove(string url) { Drop(url); Save(); }

  public void RemoveAll() {
    visits.Clear();
    OnForget?.Invoke(null);
    Save();
    SaveNow(wait: true);
  }

  private void Drop(string url) {
    if (!visits.Remove(url, out var visit)) return;
    var site = Sites.Name(visit.Url.Host);
    if (!Has(site)) OnForget?.Invoke(site);
  }

  /// Whether a page of the site was visited.
  public bool Has(string site) => site != "" && visits.Values.Any(visit => visit.Start.StartsWith(site, StringComparison.Ordinal) && Sites.Name(visit.Url.Host) == site);

  /// Only web pages, and never a name or password that was part of the address.
  private static Uri? Clean(Uri url) => !Address.IsWeb(url) ? null : url.UserInfo == "" ? url : new UriBuilder(url) { UserName = "", Password = "" }.Uri;

  private void Save() {
    sorted = null;
    Changed?.Invoke();
    if (IsSaving) return;
    IsSaving = true;
    OnDirty?.Invoke();
  }

  /// With `wait`, returns when the file is written, for when the app quits.
  public void SaveNow(bool wait = false) {
    if (!IsSaving) { if (wait) lock (writing) { } return; }
    IsSaving = false;
    var all = visits.Values.Select(v => new Visit { Url = v.Url, Title = v.Title, Count = v.Count, Last = v.Last }).ToList();
    void Write() { lock (writing) Files.WriteJson(file, all); }
    if (wait) Write(); else Task.Run(Write);
  }

  // MARK: Questions

  /// The latest first.
  public List<Visit> Recent() => sorted ??= [.. visits.Values.OrderByDescending(v => v.Last)];

  /// Pages whose address or title has every word, the latest first.
  public IEnumerable<Visit> Search(string text) {
    var wanted = text.ToLowerInvariant().Split(' ', StringSplitOptions.RemoveEmptyEntries);
    return Recent().Where(visit => wanted.All(word => visit.Words.Contains(word, StringComparison.Ordinal)));
  }

  /// The best pages for what is being typed: first where the site starts with it, then where the site has it, then the rest.
  public List<Visit> Suggest(string typed, int most = 6) {
    var text = Address.Shorten(typed.Trim()).ToLowerInvariant();
    if (text.Split(' ', StringSplitOptions.RemoveEmptyEntries).FirstOrDefault() is not { } first) return [];
    var now = DateTime.UtcNow;
    return [.. Search(text).OrderByDescending(visit =>
        (visit.Site.StartsWith(first, StringComparison.Ordinal) || visit.Start.StartsWith(text, StringComparison.Ordinal) ? 200 : visit.Site.Contains(first, StringComparison.Ordinal) ? 100 : 0) + Score(visit, now))
      .DistinctBy(visit => visit.Short).Take(most)]; // One line for a page that was visited with and without www, for example
  }

  /// Higher for pages that are visited often and lately.
  private static double Score(Visit visit, DateTime now) => Math.Log2(visit.Count + 1) + 4 / (1 + Math.Max(0, (now - visit.Last).TotalDays));

  /// The rest of a site's address that is being typed.
  public (string Text, Uri Url)? Complete(string typed) {
    var start = Address.Shorten(typed).ToLowerInvariant();
    if (start == "" || typed.EndsWith('/')) return null;
    var now = DateTime.UtcNow;
    if (Recent().Where(visit => visit.Site.StartsWith(start, StringComparison.Ordinal)).MaxBy(visit => Score(visit, now)) is not { } best) return null;
    var text = typed + best.Site[start.Length..];
    return typed.Contains("://") ? Uri.TryCreate(text, UriKind.Absolute, out var url) ? (text, url) : null : (text, new Uri(best.Url, "/"));
  }
}
