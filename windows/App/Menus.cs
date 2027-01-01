using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;

namespace SimpleBrowser;

static class Menus {
  private static MenuItem Item(string title, Action? run = null, string keys = "", bool isOn = true, bool isChecked = false, object? icon = null) {
    var item = new MenuItem { Header = Look.Text(title), InputGestureText = keys, IsEnabled = isOn, IsChecked = isChecked, Icon = icon };
    ((TextBlock)item.Header).With(TextBlock.ForegroundProperty, isOn ? "text" : "faint");
    System.Windows.Automation.AutomationProperties.SetName(item, title);
    if (run != null) item.Click += (_, _) => item.Dispatcher.BeginInvoke(System.Windows.Threading.DispatcherPriority.Background, run); // Once the menu is gone
    return item;
  }
  private static Separator Line() => new();
  private static ContextMenu Menu(params Control[] items) { var menu = new ContextMenu(); foreach (var item in items) menu.Items.Add(item); return menu; }
  private static MenuItem Sub(string title, IEnumerable<Control> items) { var item = Item(title); foreach (var one in items) item.Items.Add(one); return item; }

  /// The menu of the button with three dots.
  public static ContextMenu Everything(Browser browser) {
    var (app, next, wait) = (App.Now, Update.Waiting, Update.HasToWait);
    var latest = History.Shared.Recent().Take(10).Select(visit => {
      var title = visit.Title == "" ? visit.Short : visit.Title;
      var item = Item(title.Length > 60 ? title[..59] + "…" : title, () => { if (!browser.Active.IsEmpty) browser.NewTab(); browser.Open(visit.Url); }, icon: SiteIcon.View(visit.Url));
      item.ToolTip = visit.Url.AbsoluteUri;
      return item;
    });
    var menu = Menu(
      Item("New Tab", browser.NewTab, "Ctrl+T"),
      Item("New Window", () => app.NewWindow(browser), "Ctrl+N"),
      Line(),
      Sub("History", [Item("Show All History", () => browser.Show("history"), "Ctrl+H"), Line(), .. latest]),
      Item("Collections", () => browser.Show("collections"), "Ctrl+J"),
      Item("Save to Collection", browser.SavePage, "Ctrl+D", browser.CanSave),
      Item(browser.IsMarked ? "Remove Bookmark" : "Bookmark This Page", browser.ToggleBookmark, "Ctrl+Shift+D", browser.CanSave),
      Item("Downloads", Explorer.OpenDownloads),
      Item("Clear History…", () => app.ClearHistory(browser)),
      Line(),
      ZoomRow(browser),
      Sub("Theme", Theme.All.Select(theme => Item(theme.Title, () => Theme.Chosen = theme.Id, isChecked: Theme.Chosen == theme.Id))),
      Line(),
      Item("Block Ads on This Site", browser.ToggleAds, isOn: browser.CanToggleAds, isChecked: browser.BlocksAds),
      Line(),
      Item("Copy Page for AI", browser.CopyForAI, "Ctrl+Shift+C", browser.CanCopy),
      Line(),
      Item("Settings…", () => browser.Show("settings"), "Ctrl+,"),
      Item("About Simple Browser", () => app.ShowAbout(browser)),
      Item("Quit Simple Browser", app.Quit),
      Line());
    if (next != null) menu.Items.Add(Item($"Update to {next}" + (wait ? " After the Download" : ""), () => app.UpdateApp(browser), isOn: !wait));
    menu.Items.Add(Item($"Version {Update.Running}" + (next == null ? " (Up to Date)" : ""), isOn: false));
    return menu;
  }

  /// Zoom, and full screen at its end, as in Chrome.
  private static MenuItem ZoomRow(Browser browser) {
    var percent = Look.Text();
    (percent.Width, percent.TextAlignment) = (48, TextAlignment.Center);
    IconButton less = null!, more = null!;
    void Show() {
      (less.IsEnabled, more.IsEnabled, percent.Text) = (browser.CanZoom(-1), browser.CanZoom(1), $"{Math.Round(browser.PageZoom * 100)}%");
      percent.With(TextBlock.ForegroundProperty, browser.HasZoom ? "text" : "faint");
    }
    less = new("minus", "Zoom Out", () => { browser.ZoomBy(-1); Show(); }, 14);
    more = new("plus", "Zoom In", () => { browser.ZoomBy(1); Show(); }, 14);
    var isFull = browser.IsFullScreen;
    var item = new MenuItem { StaysOpenOnClick = true };
    var full = new IconButton(isFull ? "leave-full" : "full", isFull ? "Exit Full Screen (F11)" : "Enter Full Screen (F11)", () => {
      if (ItemsControl.ItemsControlFromItemContainer(item) is ContextMenu menu) menu.IsOpen = false;
      browser.Dispatcher.BeginInvoke(System.Windows.Threading.DispatcherPriority.Background, browser.ToggleFullScreen);
    }, 14) { Margin = new(Look.Gap, 0, 0, 0) };
    var name = Look.Text("Zoom");
    var row = new DockPanel();
    var ends = new StackPanel { Orientation = Orientation.Horizontal, Children = { less, percent, more, full } };
    DockPanel.SetDock(ends, Dock.Right);
    row.Children.Add(ends);
    row.Children.Add(name);
    item.Header = row;
    Grid.SetColumnSpan(row, 3);
    Show();
    return item;
  }

  // MARK: Bookmarks

  public static ContextMenu ForBookmark(Browser browser, Bookmark bookmark) => Menu(
    Item("Open in New Tab", () => browser.OpenTab(bookmark.Url, browser.Active, inFront: false)),
    Item("Copy Address", () => Browser.Copy(bookmark.Url.AbsoluteUri)),
    Line(),
    Item("Rename…", () => browser.RenameBookmark(bookmark)),
    Item("Remove", () => browser.RemoveBookmark(bookmark)));

  public static ContextMenu ForShortcut(Browser browser, Bookmark shortcut) => Menu(
    Item("Open in New Tab", () => browser.OpenTab(shortcut.Url, browser.Active, inFront: false)),
    Line(),
    Item("Edit…", () => browser.AskForShortcut(shortcut)),
    Item("Remove", () => browser.ShowNote("Shortcut removed", undo: Bookmarks.Shortcuts.Remove(shortcut.Id))));

  /// Those that don't fit in the bar.
  public static ContextMenu ForMoreBookmarks(IEnumerable<Bookmark> bookmarks, Action<Bookmark, bool, bool> open) => Menu([.. bookmarks.Select(bookmark => {
    var isNew = false; var isFront = false;
    var item = Item(bookmark.Title.Length > 60 ? bookmark.Title[..59] + "…" : bookmark.Title, () => open(bookmark, isNew, isFront), icon: SiteIcon.View(bookmark.Url));
    item.PreviewMouseUp += (_, _) => (isNew, isFront) = (System.Windows.Input.Keyboard.Modifiers.HasFlag(System.Windows.Input.ModifierKeys.Control), System.Windows.Input.Keyboard.Modifiers.HasFlag(System.Windows.Input.ModifierKeys.Shift));
    item.ToolTip = bookmark.Url.AbsoluteUri;
    return item;
  })]);

  // MARK: Collections

  /// A tick is for a folder that has all of them, a line for one that has some.
  private static MenuItem FolderMenu(Tab tab, Browser browser, List<CollectionItem> items) {
    var folders = Collections.Shared.Folders.Select(folder => {
      var count = items.Count(folder.Has);
      var hasAll = count == items.Count && count > 0;
      return Item(folder.Name, () => { if (hasAll) OwnPages.TakeOut(browser, items, folder); else Collections.Shared.Put(items, folder.Id); }, isChecked: hasAll, icon: count > 0 && !hasAll ? Icons.Make("minus", 14) : null);
    }).ToList<Control>();
    if (folders.Count > 0) folders.Add(Line());
    return Sub("Add to Folder", [.. folders, Item("New Folder…", () => OwnPages.AddFolder(tab, items))]);
  }

  /// For a card. `place` is where its dots are.
  public static ContextMenu ForCard(Tab tab, Browser browser, CollectionItem item, Rect place) {
    var store = Collections.Shared;
    var menu = Menu();
    void Add(string title, Action run) => menu.Items.Add(Item(title, run));
    if (item.Video is { } video) Add("Play", () => OwnPages.Play(tab, video));
    if (item.Link is { } link) {
      Add("Open in New Tab", () => { browser.NewTab(); browser.Open(link.Address); });
      Add("Copy Link", () => Browser.Copy(link.Address.AbsoluteUri));
      if (link.HasVideo && CardDownloads.For(link.Id)?.IsRunning != true) Add(item.Video == null ? "Download…" : "Replace Quality…", () => browser.OpenPanel(CardDownloads.Start(link, browser), item, place));
    }
    if (item.Video is { } saved) Add("Show in File Explorer", () => Explorer.Show(saved.File));
    Add("Folders…", () => browser.OpenPicker(item, place));
    menu.Items.Add(Line());
    if (OwnPages.ShownFolder is { } folder) Add($"Remove from “{folder.Name}”", () => OwnPages.TakeOut(browser, [item], folder));
    if (item is { Video: not null, Link: not null }) Add("Delete Video, Keep Link", () => browser.ShowNote("Video deleted", undo: store.DeleteVideo(item)));
    Add("Delete", () => browser.ShowNote("Deleted", undo: store.Delete([item])));
    return menu;
  }

  /// For a folder or a site in the list.
  public static ContextMenu ForRow(Tab tab, Browser browser, string id) {
    var store = Collections.Shared;
    if (store.Folders.FirstOrDefault(folder => folder.Id == id) is { } folder) return Menu(
      Item("Add Site…", () => OwnPages.AskForSite(tab, browser, id)),
      Item("Rename", () => OwnPages.Rename(tab, id)),
      Line(),
      Item("Delete Folder", () => browser.ShowNote("Folder deleted. Its pages are still saved", undo: store.DeleteFolder(id))));
    var (items, place, site) = OwnPages.RowOf(id);
    return Menu(
      Item("Open Site", () => { if (Collections.Home(site) is { } url) browser.Open(url); }),
      FolderMenu(tab, browser, items),
      Line(),
      place != null ? Item($"Remove from “{place.Name}”", () => OwnPages.TakeOut(browser, items, place)) : Item("Delete Collection…", () => OwnPages.AskToDelete(browser, site)));
  }

  /// For the video that plays.
  public static ContextMenu ForPlayer(Browser browser, SavedVideo video) => Menu(
    Item("Show in File Explorer", () => Explorer.Show(video.File)),
    Item("Move to Recycle Bin", () => { if (Collections.Shared.Items.FirstOrDefault(item => item.Video?.File == video.File) is { } item) browser.ShowNote("Video deleted", undo: Collections.Shared.DeleteVideo(item)); }));
}
