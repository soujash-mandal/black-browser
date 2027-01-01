using System.Security.Cryptography;

namespace SimpleBrowser;

/// <summary>A page that was saved. When its video was downloaded, it has a file too.</summary>
sealed class SavedLink {
  public string Id { get; set; } = Guid.NewGuid().ToString("N");
  public required Uri Address { get; set; }
  public string Title { get; set; } = "";
  public string Site { get; set; } = ""; // Such as youtube.com
  public DateTime Date { get; set; } = DateTime.UtcNow;
  public bool HasVideo { get; set; }
  public double? Seconds { get; set; } // How long the video is
  public string? File { get; set; } // Its name in the folder of the site
  public string? Picture { get; set; } // The page's
  public List<string>? Marks { get; set; } // What tells that picture from others, once it was looked for
  public bool? IsGeneric { get; set; } // The picture is not only for this page
  public string? Frame { get; set; } // Of the video itself
}

/// <summary>Sites that belong together. It is only a grouping: the files stay where they are.</summary>
sealed class SiteFolder {
  public string Id { get; set; } = Guid.NewGuid().ToString("N");
  public string Name { get; set; } = "";
  public List<string> Sites { get; set; } = [];
  public bool IsOpen { get; set; } = true;
}

/// <summary>One card: a link, a saved file, or both.</summary>
sealed record CollectionItem(SavedLink? Link, SavedVideo? Video) {
  public string Id => Link?.Id ?? Video?.Name ?? "";
  public string Site => Link?.Site ?? Video?.Site ?? "";
  public string Title => Link?.Title ?? Video?.Title ?? "";
  public DateTime Date => Link?.Date ?? Video?.Date ?? default;
  /// The best picture is the page's own, then a frame of the video, then whatever there is.
  public IEnumerable<string> Pictures => new[] { IsGood ? Link!.Picture : null, Link?.Frame, IsGood ? null : Link?.Picture }.OfType<string>();
  private bool IsGood => Link is { Marks.Count: > 0 } && Link.IsGeneric != true;
}

/// <summary>The saved links and their folders, in one file on this PC. The videos themselves are in VideoLibrary's folder.</summary>
sealed class Collections {
  private sealed class Kept {
    public List<SiteFolder> Folders { get; set; } = [];
    public List<string> Sites { get; set; } = []; // Without a folder, and maybe without a link
    public List<SavedLink> Links { get; set; } = [];
    public string? Last { get; set; } // The site or folder that was looked at
  }

  public static Collections Shared { get; set; } = new();
  private readonly string file = Files.In("collections.json");
  public static string PictureFolder => Files.In("pictures");
  private readonly Kept kept;
  private Dictionary<string, CollectionItem> byKey = [], loose = []; // Those without a link go by their site and title
  public List<CollectionItem> Items { get; private set; } = [];
  public event Action? Changed;
  /// Puts a file away, and returns what brings it back: the place it is at then, or nothing.
  public Func<string, Func<string?>?> Trash { get; set; } = _ => null;
  /// Stops the download that a card has.
  public Action<string>? OnDelete { get; set; }

  public Collections() {
    kept = Files.ReadJson<Kept>(file) ?? new();
    Find();
    DropPictures();
    VideoLibrary.Changed += Refresh;
  }

  private void Change(Action edit) {
    edit();
    Files.WriteJson(file, kept);
    Find();
    Changed?.Invoke();
  }

  /// Looks at the files again.
  public void Refresh() {
    var before = Items;
    Find();
    if (!before.SequenceEqual(Items)) Changed?.Invoke();
  }

  /// The links with their files, and the files without a link. The latest first.
  private void Find() {
    var files = VideoLibrary.All().ToDictionary(video => video.Name, StringComparer.OrdinalIgnoreCase);
    var found = new List<CollectionItem>();
    foreach (var link in kept.Links) {
      SavedVideo? video = null;
      if (link.File != null) files.Remove(link.Site + "/" + link.File, out video);
      found.Add(new(link, video));
    }
    found.AddRange(files.Values.Select(video => new CollectionItem(null, video)));
    Items = [.. found.OrderByDescending(item => item.Date).ThenBy(item => item.Id, StringComparer.Ordinal)];
    (byKey, loose) = ([], []);
    foreach (var item in Items) if (item.Link != null) byKey.TryAdd(Sites.Key(item.Link.Address), item); else loose.TryAdd($"{item.Video!.Site}/{item.Video.Title}", item);
  }

  // MARK: Folders and sites

  public IReadOnlyList<SiteFolder> Folders => kept.Folders;
  public string? Last { get => kept.Last; set { if (value != kept.Last) { kept.Last = value; Files.WriteJson(file, kept); } } }
  private static IEnumerable<string> Sorted(IEnumerable<string> names) => names.Distinct().Order(StringComparer.CurrentCultureIgnoreCase);

  public IEnumerable<string> AllSites => Sorted(Items.Select(item => item.Site).Concat(kept.Sites).Concat(kept.Folders.SelectMany(folder => folder.Sites)));
  public IEnumerable<string> LooseSites => AllSites.Where(site => FolderOf(site) == null);
  public static IEnumerable<string> SitesIn(SiteFolder folder) => Sorted(folder.Sites);
  public SiteFolder? FolderOf(string site) => kept.Folders.FirstOrDefault(folder => folder.Sites.Contains(site));
  public bool Has(string site) => Items.Any(item => item.Site == site) || kept.Sites.Contains(site) || FolderOf(site) != null;
  /// The sites with the latest links, for an empty tab, and where each begins.
  public IEnumerable<(string Site, Uri Home)> LatestSites(int most) => Items.Select(item => item.Link).OfType<SavedLink>().Where(link => Address.IsWeb(link.Address)).DistinctBy(link => link.Site).Take(most)
    .Select(link => (link.Site, new Uri(link.Site == "youtube.com" ? "https://www.youtube.com/" : link.Address.GetComponents(UriComponents.SchemeAndServer, UriFormat.UriEscaped) + "/"))); // Its links can be to youtu.be

  public IEnumerable<CollectionItem> Of(string site) => Items.Where(item => item.Site == site);

  public string AddFolder(string name = "New Folder") {
    var folder = new SiteFolder { Name = name };
    Change(() => kept.Folders.Insert(0, folder));
    return folder.Id;
  }

  private void Change(string id, Action<SiteFolder> edit) { if (kept.Folders.FirstOrDefault(folder => folder.Id == id) is { } folder) Change(() => edit(folder)); }
  public void Rename(string id, string name) { name = name.Trim(); if (name != "") Change(id, folder => folder.Name = name[..Math.Min(100, name.Length)]); }
  public void SetOpen(string id, bool isOpen) => Change(id, folder => folder.IsOpen = isOpen);

  /// Its sites stay, without a folder.
  public void DeleteFolder(string id) => Change(id, folder => { kept.Sites.AddRange(folder.Sites); kept.Folders.Remove(folder); });

  /// Also adds a site that is new. It is in one folder at most.
  public void Move(string site, string? id) => Change(() => {
    foreach (var folder in kept.Folders) folder.Sites.Remove(site);
    kept.Sites.RemoveAll(s => s == site);
    if (kept.Folders.FirstOrDefault(folder => folder.Id == id) is { } to) { to.Sites.Add(site); to.IsOpen = true; } else kept.Sites.Add(site);
  });

  // MARK: Links

  public CollectionItem? For(Uri url) => byKey.GetValueOrDefault(Sites.Key(url));
  public CollectionItem? Link(string? id) => id == null ? null : Items.FirstOrDefault(item => item.Link?.Id == id);
  public CollectionItem? Item(string id) => Items.FirstOrDefault(item => item.Id == id);

  /// A file without a link, if its site and title are those of the page.
  private CollectionItem? Loose(Uri url, string title) => title == "" ? null : loose.GetValueOrDefault($"{VideoLibrary.Site(url)}/{VideoChoice.Plain(title)}");

  /// The card of a page whose video is on this PC. Only its sound doesn't count.
  public CollectionItem? Downloaded(Uri url, string title) {
    var item = For(url);
    return item?.Video is { IsSound: false } ? item : item?.Video == null && Loose(url, title) is { Video.IsSound: false } other ? other : null;
  }

  /// Saves a page once. What is known already stays, unless there is something newer.
  public SavedLink Save(Uri url, string title, bool hasVideo, double? seconds = null, string? name = null) {
    var known = For(url);
    title = new string([.. title.Where(c => c is not ((>= '\u202a' and <= '\u202e') or (>= '\u2066' and <= '\u2069') or '\u200e' or '\u200f' or '\u061c'))]); // Those could turn it around
    var link = known?.Link ?? new SavedLink { Address = Sites.Clean(url), Site = VideoLibrary.Site(url) };
    Change(() => {
      link.Title = title != "" ? title : known?.Title ?? Address.Shorten(Sites.Clean(url).AbsoluteUri);
      link.HasVideo |= hasVideo || name != null;
      link.Seconds = seconds ?? link.Seconds;
      if (name != null) link.File = name;
      else if (known?.Video == null) link.File = Loose(url, link.Title)?.Video?.FileName ?? link.File; // Its video may have been saved before the link
      if (!kept.Links.Contains(link)) kept.Links.Add(link);
    });
    return link;
  }

  /// Removes them, with their files. Returns what puts them back.
  public Action Delete(IReadOnlyCollection<CollectionItem> gone) {
    foreach (var item in gone) if (item.Link != null) OnDelete?.Invoke(item.Link.Id);
    var back = PutInTrash(gone.Select(item => item.Video).OfType<SavedVideo>());
    var links = gone.Select(item => item.Link).OfType<SavedLink>().ToList();
    Change(() => kept.Links.RemoveAll(links.Contains));
    return () => {
      var names = back();
      Change(() => {
        foreach (var link in links.Where(link => !kept.Links.Contains(link))) {
          if (link.File != null) link.File = names.GetValueOrDefault(link.Site + "/" + link.File) ?? link.File;
          kept.Links.Add(link);
        }
      });
    };
  }

  /// Removes only the file.
  public Action DeleteVideo(CollectionItem item) {
    var back = PutInTrash(item.Video == null ? [] : [item.Video]);
    Refresh();
    return () => {
      var names = back();
      Change(() => { if (item.Link?.File != null) item.Link.File = names.GetValueOrDefault(item.Site + "/" + item.Link.File) ?? item.Link.File; });
    };
  }

  /// Undo returns the names they have then, as another file may have taken one.
  private Func<Dictionary<string, string>> PutInTrash(IEnumerable<SavedVideo> videos) {
    var moved = videos.Select(video => (video.Name, Back: Trash(video.File))).ToList();
    return () => {
      var names = new Dictionary<string, string>();
      foreach (var (name, back) in moved) if (back?.Invoke() is { } place) names[name] = Path.GetFileName(place);
      return names;
    };
  }

  /// Everything of one site, and the site itself.
  public Action DeleteSite(string site) {
    var folder = FolderOf(site)?.Id;
    var back = Delete([.. Of(site)]);
    Change(() => { kept.Sites.RemoveAll(s => s == site); foreach (var one in kept.Folders) one.Sites.Remove(site); });
    return () => { back(); Move(site, folder); };
  }

  // MARK: Downloads

  /// A finished video goes to the link of its page. When it was started from a card, the file it replaces goes to the Recycle Bin only now.
  /// Returns the link, and false if it was deleted meanwhile.
  public (SavedLink? Link, bool IsThere) Add(string path, Uri? page, string title, string? id) {
    var old = Link(id);
    if (id != null && old == null) { VideoLibrary.TellChanged(); return (null, false); }
    var video = VideoLibrary.At(path);
    SavedLink? link = null;
    if ((old?.Link?.Address ?? page) is { } url && (id != null || video?.IsSound != true || For(url)?.Video == null)) // Only the sound doesn't take the video's place
      link = Save(url, old?.Title ?? title, true, name: Path.GetFileName(path));
    if (old?.Video is { } before && before.File != path) {
      if (video != null) Settings.Shared.MoveVideoPlace(before.Name, video.Name);
      Trash(before.File);
    }
    VideoLibrary.TellChanged();
    return (link, true);
  }

  /// For a video that was downloaded as a file from a saved page. One that the link has already stays.
  public void Attach(string path, Uri page) {
    if (VideoLibrary.At(path) is not { IsSound: false } video || For(page) is not { Link: { } link, Video: null } || link.Site != video.Site) return;
    Save(link.Address, link.Title, true, name: video.FileName);
  }

  // MARK: Pictures

  public static string Mark(byte[] data) => Convert.ToHexStringLower(SHA256.HashData(data))[..24];

  /// Whether another link of the site has the same picture. Then it says nothing about either, and both change.
  public bool IsShared(string mark, SavedLink link) {
    var others = kept.Links.Where(other => other != link && other.Site == link.Site && other.Marks?.Contains(mark) == true).ToList();
    if (others.Any(other => other.IsGeneric != true)) Change(() => { foreach (var other in others) other.IsGeneric = true; });
    return others.Count > 0;
  }

  /// Changes what is known about a link, unless it was deleted.
  public void Edit(SavedLink link, Action edit) { if (kept.Links.Contains(link)) Change(edit); }

  public string? WritePicture(SavedLink link, byte[] jpeg, string kind) {
    if (!kept.Links.Contains(link)) return null;
    var name = $"{link.Id}{kind}-{Mark(jpeg)[..6]}.jpg"; // A new one has a new name, so pages don't show the old one
    Files.Write(Path.Combine(PictureFolder, name), jpeg);
    return name;
  }

  /// Those of links that were deleted.
  private void DropPictures() {
    if (!Directory.Exists(PictureFolder)) return;
    var used = kept.Links.SelectMany(link => new[] { link.Picture, link.Frame }).ToHashSet();
    foreach (var path in Directory.EnumerateFiles(PictureFolder)) if (!used.Contains(Path.GetFileName(path))) Files.Delete(path);
  }
}
