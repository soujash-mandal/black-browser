namespace SimpleBrowser;

sealed record Bookmark(string Id, string Title, Uri Url);

/// <summary>One plain list of pages, for the bar or for an empty tab, in the order the person puts them. It is kept in one file on this PC.</summary>
sealed class Bookmarks {
  public static Bookmarks Shared { get; set; } = new("bookmarks.json");
  public static Bookmarks Shortcuts { get; set; } = new("shortcuts.json");
  private readonly string file;
  private readonly List<Bookmark> all;
  public IReadOnlyList<Bookmark> All => all;
  public event Action? Changed;

  public Bookmarks(string name) {
    file = Files.In(name);
    all = Files.ReadJson<List<Bookmark>>(file)?.Where(one => one is { Id: not null, Title: not null } && Address.IsWeb(one.Url)).ToList() ?? [];
  }

  private void Save() { Files.WriteJson(file, all); Changed?.Invoke(); }

  /// The same page with or without https://, www. and a slash at the end.
  public Bookmark? For(Uri url) {
    var key = Address.Shorten(url.AbsoluteUri);
    return all.Find(one => Address.Shorten(one.Url.AbsoluteUri) == key);
  }

  public void Add(Uri url, string title) {
    if (For(url) != null) return;
    all.Add(new(Guid.NewGuid().ToString("N"), title == "" ? Address.Shorten(url.AbsoluteUri) : title, url));
    Save();
  }

  /// Returns what puts it back in its place.
  public Action Remove(string id) {
    var index = all.FindIndex(one => one.Id == id);
    if (index < 0) return () => { };
    var old = all[index];
    all.RemoveAt(index);
    Save();
    return () => {
      if (For(old.Url) != null) return;
      all.Insert(Math.Min(index, all.Count), old);
      Save();
    };
  }

  public void Rename(string id, string title) {
    title = title.Trim();
    var index = all.FindIndex(one => one.Id == id);
    if (title == "" || index < 0 || all[index].Title == title) return;
    all[index] = all[index] with { Title = title };
    Save();
  }

  public void Edit(string id, string title, Uri url) {
    var index = all.FindIndex(one => one.Id == id);
    if (index < 0) return;
    all[index] = new(id, title == "" ? Address.Shorten(url.AbsoluteUri) : title, url);
    Save();
  }

  public void Move(string id, int to) {
    var from = all.FindIndex(one => one.Id == id);
    if (from < 0 || from == to || to < 0 || to >= all.Count) return;
    var one = all[from];
    all.RemoveAt(from);
    all.Insert(to, one);
    Save();
  }
}
