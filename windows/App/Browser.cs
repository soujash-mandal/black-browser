using System.Windows;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
using System.Windows.Input;
using System.Windows.Interop;
using System.Windows.Shell;
using Microsoft.Web.WebView2.Core;

namespace SimpleBrowser;

/// <summary>The window, with its tabs.</summary>
sealed class Browser : Window {
  public readonly TabStrip Strip;
  public readonly AddressRow Row;
  public readonly BookmarksBar Marks;
  public readonly Grid Pages = new();
  /// What is below the bars.
  public readonly Grid Space = new() { ClipToBounds = true };
  private readonly DockPanel all = new();
  private readonly TextBlock message = Look.Text(size: 13, color: "dim");
  public readonly HomeView Home; // In an empty tab
  private readonly List<Tab> tabs = [];
  private readonly VideoPanel panel;
  public readonly FolderPicker Picker;
  private readonly Toast toast;
  private readonly SuggestionList suggestions;
  private readonly WindowChrome chrome = new() { CaptionHeight = Look.StripHeight + Look.RowHeight, GlassFrameThickness = new(0), CornerRadius = new(0), ResizeBorderThickness = new(6), UseAeroCaptionButtons = false };
  private ContextMenu? menu;
  private string typing = ""; // What was really typed, without the part that was filled in
  private (string Text, Uri Url)? completion; // The visited page that the filled-in address stands for
  private bool isWriting; // The app changes the field, not someone
  private bool isComposing; // Letters such as Chinese ones are being put together
  private bool isFullScreen, isPageFullScreen, wasFullScreen;
  private (WindowState State, Rect Place) before;

  public IReadOnlyList<Tab> Tabs => tabs;
  public Tab Active { get; private set; } = null!;
  public bool IsClosed { get; private set; }
  public bool IsFullScreen => isFullScreen;
  public long LastUsed { get; private set; }

  public Browser(Window? below = null) {
    Title = "Simple Browser";
    (Width, Height, MinWidth, MinHeight) = (1200, 800, 400, 300);
    FontFamily = Look.Font;
    UseLayoutRounding = true;
    System.Windows.Media.TextOptions.SetTextFormattingMode(this, System.Windows.Media.TextFormattingMode.Display);
    this.With(BackgroundProperty, "strip");
    // Windows keeps the edges, for resizing and the shadow. Only the title bar is the app's own.
    chrome.NonClientFrameEdges = NonClientFrameEdges.Left | NonClientFrameEdges.Right | NonClientFrameEdges.Bottom;
    WindowChrome.SetWindowChrome(this, chrome);
    if (below is { WindowState: WindowState.Normal }) {
      WindowStartupLocation = WindowStartupLocation.Manual;
      (Left, Top, Width, Height) = (below.Left + 30, below.Top + 30, below.Width, below.Height);
    } else WindowStartupLocation = WindowStartupLocation.CenterScreen;

    Strip = new(this) { OnMove = MoveTab };
    Row = new(this);
    Marks = new() {
      OnOpen = (bookmark, isNew, isFront) => { if (isNew) OpenTab(bookmark.Url, Active, isFront); else Open(bookmark.Url); },
      OnMove = Bookmarks.Shared.Move, OnMenu = (bookmark, view) => Open(Menus.ForBookmark(this, bookmark), view, new(0, 0, view.ActualWidth, view.ActualHeight), isLeft: true), OnMore = Open };
    ShowBookmarks();
    Home = new(FocusAddress) {
      OnOpen = (shortcut, isNew, isFront) => { if (isNew) OpenTab(shortcut.Url, Active, isFront); else Open(shortcut.Url); },
      OnAdd = () => AskForShortcut(), OnMenu = (shortcut, view) => Open(Menus.ForShortcut(this, shortcut), view, new(0, 0, view.ActualWidth, view.ActualHeight), isLeft: view is SiteTile) };
    (message.TextWrapping, message.TextAlignment, message.Margin) = (TextWrapping.Wrap, TextAlignment.Center, new(24, 96, 24, 0));
    message.VerticalAlignment = VerticalAlignment.Top;
    Space.With(Panel.BackgroundProperty, "ground");
    foreach (var part in (UIElement[])[Home, message, Pages]) Space.Children.Add(part);
    DockPanel.SetDock(Strip, Dock.Top);
    DockPanel.SetDock(Row, Dock.Top);
    DockPanel.SetDock(Marks, Dock.Top);
    foreach (var part in (UIElement[])[Strip, Row, Marks, Space]) all.Children.Add(part);
    Content = all;

    Listen();
    Show();
    panel = new(this);
    Picker = new(this);
    toast = new(this);
    suggestions = new(this) { OnPick = visit => Open(visit.Url) };
    Collections.Shared.Changed += CollectionsChanged;
    Bookmarks.Shared.Changed += BookmarksChanged;
    Bookmarks.Shortcuts.Changed += ShortcutsChanged;
    CardDownloads.Changed += ShowVideoTools;
    Settings.Shared.AdsChanged += AdsChanged;
    Settings.Shared.SearchChanged += SearchChanged;
    Theme.Changed += Repaint;
    PaintFrame();
    NewTab();
  }

  // MARK: Tabs

  public void NewTab() => Select(AddTab());

  /// For a link that someone wants in a new tab. Behind, the tab on screen stays.
  public void OpenTab(Uri url, Tab from, bool inFront) {
    if (!Address.IsWeb(url) || IsClosed) return;
    if (AdBlocker.IsAd(url, from.Place)) { ShowNote($"Blocked a jump to {url.Host}"); return; }
    var tab = AddTab();
    (tab.Opener, tab.IsAsked) = (from.Place, true);
    if (inFront) Select(tab);
    tab.Load(url, isChosen: false); // An ad site that the link leads on to stays blocked
    if (inFront) FocusPage();
  }

  private Tab AddTab() {
    var tab = new Tab(this);
    tab.View.OnSelect = () => { if (tab != Active) Select(tab); };
    tab.View.OnClose = () => Close(tab);
    tabs.Add(tab);
    Strip.Tabs = [.. tabs.Select(one => one.View)];
    AdBlocker.Update();
    return tab;
  }

  public void Select(Tab tab) {
    panel?.Close();
    Picker?.Close();
    menu?.IsOpen = false;
    Active = tab;
    LeaveAddress();
    if (tab.Saved is { } saved) {
      tab.Saved = null;
      tab.SetZoom(saved.Zoom);
      if (saved.Address != null) tab.Load(saved.Address);
    }
    Update();
    if (tab.IsEmpty && tab.Error == "") { FocusAddress(); Home.Logo.Play(); } else FocusPage();
  }

  private void FocusPage() {
    if (Active.Page is { IsVisible: true } page) page.Focus();
    else { FocusManager.SetFocusedElement(this, this); Keyboard.Focus(this); }
  }

  /// Puts back the tabs from before an update. Each page loads when its tab is first selected.
  public void Restore(SavedWindow saved, bool isFront) {
    (Left, Top, Width, Height) = (saved.Frame[0], saved.Frame[1], Math.Max(MinWidth, saved.Frame[2]), Math.Max(MinHeight, saved.Frame[3]));
    if (saved.IsMaximized) WindowState = WindowState.Maximized;
    for (var i = 0; i < saved.Tabs.Count; i++) {
      var tab = i < tabs.Count ? tabs[i] : AddTab();
      tab.Saved = saved.Tabs[i];
      tab.Icon = SiteIcon.Known(saved.Tabs[i].Address);
      tab.IconSite = saved.Tabs[i].Address?.Host ?? "";
    }
    Select(tabs[Math.Clamp(saved.Active, 0, tabs.Count - 1)]);
    if (saved.IsFullScreen && isFront) ToggleFullScreen();
  }

  public SavedWindow Keep() {
    SavedTab KeepTab(Tab tab) {
      if (tab.Saved != null) return tab.Saved;
      var url = tab.Typed == "" ? tab.Url : Address.Url(tab.Typed);
      return new(Address.IsWeb(url) || OwnPage.Name(url) != null ? url : null, tab.Title, tab.Zoom);
    }
    var place = isFullScreen ? before.Place : WindowState == WindowState.Normal ? new Rect(Left, Top, Width, Height) : RestoreBounds;
    return new([place.X, place.Y, place.Width, place.Height], isFullScreen ? before.State == WindowState.Maximized : WindowState == WindowState.Maximized, isFullScreen && !isPageFullScreen, tabs.IndexOf(Active), [.. tabs.Select(KeepTab)]);
  }

  public void Close(Tab tab) {
    var index = tabs.IndexOf(tab);
    if (index < 0) return;
    if (tabs.Count == 1) { Close(); return; }
    if (isPageFullScreen && tab == Active) FitPageFullScreen(tab, false);
    tabs.RemoveAt(index);
    tab.Close();
    Strip.Tabs = [.. tabs.Select(one => one.View)];
    if (tab == Active) Select(tabs[Math.Min(index, tabs.Count - 1)]); else Update();
  }

  private void MoveTab(int from, int to) {
    var tab = tabs[from];
    tabs.RemoveAt(from);
    tabs.Insert(to, tab);
    Strip.Tabs = [.. tabs.Select(one => one.View)];
    Update();
  }

  private void Step(int by) => Select(tabs[(tabs.IndexOf(Active) + by + tabs.Count) % tabs.Count]);

  private bool HasPage => !Active.IsEmpty || Active.Error != "";
  private bool HasSite => HasPage && Active.Own == null;
  /// What the address field has while nobody types.
  private string Shown => Active.Typed != "" ? Active.Typed : Active.IsEmpty ? "" : Active.Url?.AbsoluteUri ?? "";

  public void Update() {
    if (IsClosed || Active == null || toast == null) return;
    for (var i = 0; i < tabs.Count; i++) {
      var tab = tabs[i];
      tab.Download.Follow(tab);
      var own = tab.Own;
      var title = own != null ? OwnPage.Title(own) : tab.Title;
      if (title == "") title = (tab.Saved?.Address ?? tab.Url)?.Host is { Length: > 0 } host ? host : "New Tab";
      object? icon = tab.IsEmpty ? null : own != null ? OwnPage.Icon(own) : tab.Icon ?? (object)"globe";
      tab.View.Show(title, icon, tab == Active, tab.HasSound, tab != Active && i + 1 < tabs.Count && tabs[i + 1] != Active);
      if (tab == Active) Title = title;
      if (tab.Page is not { } page) continue;
      var wasVisible = page.Visibility == Visibility.Visible;
      page.Visibility = tab == Active && tab.Place != null && !tab.IsEmpty && tab.Error == "" ? Visibility.Visible : Visibility.Hidden;
      if (!wasVisible && page.Visibility == Visibility.Visible) Dispatcher.BeginInvoke(() => { if (IsActive && tab == Active && !IsEditing) FocusPage(); }); // It could not take the keys before
    }
    message.Text = Active.Error;
    var wasHome = Home.Visibility == Visibility.Visible;
    var isHome = Active.IsEmpty && Active.Error == "";
    Home.Visibility = isHome ? Visibility.Visible : Visibility.Collapsed;
    if (wasHome && !isHome && IsEditing && Row.Field.Text == "") { FocusManager.SetFocusedElement(this, null); FocusPage(); } // Back or Forward, and nothing was typed
    if (!wasHome && isHome && Active.Own != null) Dispatcher.BeginInvoke(() => { if (IsActive && !IsClosed && Active.IsEmpty && !IsEditing) FocusAddress(); });
    Home.Show(Bookmarks.Shortcuts.All);
    Row.Back.IsEnabled = Active.CanGoBack;
    Row.Forward.IsEnabled = Active.CanGoForward;
    Row.Reload.IsLoading = Active.IsLoading;
    if (!IsEditing) Write(Shown);
    ShowIcon();
    Marks.Show(Bookmarks.Shared.All); // An icon may have arrived
    ShowVideoTools();
  }

  // MARK: The app's own pages

  /// In the active tab, so Back leads to the page that was there.
  public void GoHome() {
    if (!Active.IsEmpty || Active.Error != "") Go(OwnPage.Url("home"));
    FocusAddress();
  }

  public void Show(string own) {
    if (tabs.FirstOrDefault(tab => tab.Own == own) is { } tab) { // In the tab that has it already
      if (tab.Error != "") { Select(tab); tab.Load(OwnPage.Url(own)); return; }
      if (tab != Active) Select(tab); else { LeaveAddress(); Update(); FocusPage(); }
      return;
    }
    if (!Active.IsEmpty) NewTab();
    Go(OwnPage.Url(own));
  }

  public void PlaySaved(string file) {
    if (VideoLibrary.At(file) is not { } video) { ShowNote("That file isn't there any more"); return; }
    if (Active.Own == null) Active.Click("document.querySelectorAll('video, audio').forEach((one) => one.pause())"); // Not two sounds at once
    Show("collections");
    OwnPages.Play(Active, video);
  }

  /// What open pages load from now on. What they show already changes with a reload.
  private async void AdsChanged() { foreach (var tab in tabs.ToList()) await tab.FitYouTube(); }

  // MARK: Collections

  /// The web page on screen, unless another one is on its way.
  private Uri? WebPage => Active.Error == "" && Active.Pending == null && Address.IsWeb(Active.Place) ? Active.Place : null;

  /// The page's video, if it is on this PC already.
  private CollectionItem? Downloaded => WebPage is { } url ? Collections.Shared.Downloaded(url, Address.CleanTitle(Active.Title)) : null;

  /// For a saved video whose page's picture isn't known yet. Only while that page is open anyway.
  public void FindPicture(Tab tab) {
    if (tab.Error != "" || tab.IsLoading || tab.Place is not { } url || !Address.IsWeb(url) || Collections.Shared.For(url)?.Link is not { HasVideo: true, Marks: null } link) return;
    _ = Pictures.Complete(link, tab);
  }

  /// Saves at once, and asks for its folders. For a page that is saved already, it only shows them.
  public void SavePage() {
    if (WebPage is not { } url) return;
    Row.UpdateLayout();
    var (store, under) = (Collections.Shared, new VideoPanel.Anchor(Row.IsShown(Row.Save) ? Row.Save : Row.Menu));
    if (ClosesPicker(under)) return;
    if (store.For(url) is { } item) { Picker.Open(item, false, under); return; }
    var link = store.Save(url, Address.CleanTitle(Active.Title), Active.Video != null || Sites.YouTubeId(url) != null);
    if (store.Link(link.Id) is { } saved) Picker.Open(saved, true, under);
    _ = Pictures.Complete(link, Active);
  }

  /// For a card. `place` is where its button is in the page.
  public void OpenPicker(CollectionItem item, Rect place) {
    var under = new VideoPanel.Anchor(Space, place, item.Id);
    if (!ClosesPicker(under)) Picker.Open(item, false, under);
  }

  /// If the click was only to close it.
  private bool ClosesPicker(VideoPanel.Anchor button) {
    suggestions.Hide();
    panel.Close();
    var wasOpen = Picker.IsOpen;
    Picker.Close();
    if (Picker.Under?.IsSame(button) == true && (wasOpen || Environment.TickCount64 - Picker.ClosedAt < 300)) return true;
    Activate();
    return false;
  }

  public void OpenSiteCollection() { if (WebPage is { } url && VideoLibrary.Site(url) is var site && Collections.Shared.Has(site)) OpenCollection(site); else Show("collections"); }

  public void OpenCollection(string site) {
    Show("collections");
    OwnPages.Choose(Active, site);
  }

  private void CollectionsChanged() {
    foreach (var tab in tabs) { tab.Download.ForgetLostFile(); FindPicture(tab); }
    ShowVideoTools();
    Picker.Refresh();
  }

  // MARK: Bookmarks

  /// Without bookmarks there is no bar.
  private void ShowBookmarks() {
    var all = Bookmarks.Shared.All;
    Marks.Show(all);
    Marks.Visibility = all.Count > 0 && !isPageFullScreen ? Visibility.Visible : Visibility.Collapsed;
    Row.HasLine = all.Count == 0;
  }

  private void BookmarksChanged() {
    ShowBookmarks();
    ShowVideoTools();
    Dispatcher.BeginInvoke(() => toast?.Follow()); // The page is a little shorter or taller now
  }

  public bool IsMarked => WebPage is { } url && Bookmarks.Shared.For(url) != null;

  /// For a page that is bookmarked already, it takes the bookmark away.
  public void ToggleBookmark() {
    if (WebPage is not { } url) return;
    if (Bookmarks.Shared.For(url) is { } old) RemoveBookmark(old); else Bookmarks.Shared.Add(url, Address.CleanTitle(Active.Title));
  }

  public void RemoveBookmark(Bookmark bookmark) => ShowNote("Bookmark removed", undo: Bookmarks.Shared.Remove(bookmark.Id));

  public void RenameBookmark(Bookmark bookmark) {
    if (Ask.Text(this, "Rename Bookmark", Address.Shorten(bookmark.Url.AbsoluteUri), bookmark.Title, "Rename") is { } title) Bookmarks.Shared.Rename(bookmark.Id, title);
  }

  // MARK: Shortcuts on an empty tab

  private void ShortcutsChanged() => Home.Show(Bookmarks.Shortcuts.All);

  /// For a new one, or to change one. What was typed stays when it can't be used.
  public void AskForShortcut(Bookmark? old = null) {
    TextBox address = new() { Tag = "Address, such as example.com", Text = old?.Url.AbsoluteUri ?? "" }, name = new() { Tag = "Name (optional)", Text = old?.Title ?? "" };
    for (var problem = ""; ;) {
      if (!Ask.Yes(this, old == null ? "Add Shortcut" : "Edit Shortcut", problem, old == null ? "Add" : "Save", "Cancel", address, name)) return;
      if (SaveShortcut(old, name.Text, address.Text) is not { } wrong) return;
      problem = wrong;
      (address, name) = (new() { Tag = address.Tag, Text = address.Text }, new() { Tag = name.Tag, Text = name.Text });
    }
  }

  /// Returns what is wrong, if anything.
  public static string? SaveShortcut(Bookmark? old, string title, string address) {
    if (Address.Url(address.Trim()) is not { } url || !Address.IsWeb(url) || !(url.Host.Contains('.') || url.Host == "localhost")) return "That is not a web address.";
    if (Bookmarks.Shortcuts.For(url) is { } other && other.Id != old?.Id) return $"You have that one already, as “{other.Title}”.";
    if (old != null) Bookmarks.Shortcuts.Edit(old.Id, title.Trim(), url); else Bookmarks.Shortcuts.Add(url, title.Trim());
    return null;
  }

  // MARK: Addresses

  private bool IsEditing => Row.Field.IsFocused; // Also while another window is in use

  private void Write(string text) {
    if (Row.Field.Text == text) return;
    isWriting = true;
    Row.Field.Text = text;
    isWriting = false;
  }

  /// The icon at the start of the address field belongs to the address that is in it. An empty field and a search have the search engine's logo.
  private void ShowIcon() {
    var shown = Row.Field.Text;
    if (Active.Url is { } url && shown == url.AbsoluteUri && url.Host == Active.IconSite && Active.Icon != null) Row.SetIcon(Active.Icon);
    else { var typed = TypedUrl(shown); if (Address.IsSearch(typed)) Row.SetSearchIcon(); else Row.SetIcon(OwnPage.Name(typed) is { } own ? OwnPage.Icon(own) : SiteIcon.Or(typed)); }
  }

  private void SearchChanged() { Row.ShowEngine(); ShowIcon(); }

  /// What the address field stands for: an address, or else a search. Nothing if it is empty.
  private Uri? TypedUrl(string text) => completion is { } known && known.Text == text.Trim() ? known.Url : Address.Typed(text);

  public void Open(Uri url) { if (OwnPage.Name(url) is { } own and not "home") Show(own); else Go(url); }

  /// In the active tab.
  private void Go(Uri url) {
    completion = null;
    Active.Load(url);
    LeaveAddress();
    FocusPage();
  }

  public void OpenInNewTab(Uri url) {
    if (OwnPage.Name(url) is null or "home" && !Active.IsEmpty) NewTab(); // The others find a tab themselves
    Open(url);
  }

  public void FocusAddress() {
    Activate();
    Row.Field.Focus();
    Row.Field.SelectAll();
  }

  /// Back to the page's own address.
  public void LeaveAddress() {
    suggestions?.Hide();
    completion = null;
    if (!IsEditing) return;
    FocusManager.SetFocusedElement(this, null);
    Update();
  }

  private void TextChanged(TextChangedEventArgs e) {
    if (isWriting || isComposing) return;
    var text = Row.Field.Text;
    var isLonger = text.Length > typing.Length && text.StartsWith(typing, StringComparison.Ordinal); // Not after deleting, or it would come straight back
    typing = text;
    completion = isLonger && Row.Field.CaretIndex == text.Length ? History.Shared.Complete(text) : null;
    if (completion is { } full && full.Text != text) {
      // A little later, as the field still has to finish its own change
      Dispatcher.BeginInvoke(System.Windows.Threading.DispatcherPriority.Send, () => {
        if (typing != text || completion?.Text != full.Text) return;
        Write(full.Text);
        Row.Field.Select(text.Length, full.Text.Length - text.Length);
      });
    }
    suggestions.Show(History.Shared.Suggest(text), text, Row.Box);
    ShowIcon();
  }

  private bool PressedInField(Key key) {
    switch (key) {
      case Key.Enter:
        if (TypedUrl(Row.Field.Text) is not { } url) return true;
        if ((Keyboard.Modifiers & (ModifierKeys.Control | ModifierKeys.Alt)) != 0) { if (OwnPage.Name(url) is null or "home") NewTab(); }
        Open(url);
        return true;
      case Key.Down or Key.Up:
        if (!suggestions.IsVisible) return false;
        var visit = suggestions.Step(key == Key.Down ? 1 : -1);
        completion = visit == null ? null : (visit.Url.AbsoluteUri, visit.Url);
        Write(visit?.Url.AbsoluteUri ?? typing);
        Row.Field.CaretIndex = Row.Field.Text.Length;
        ShowIcon();
        return true;
      case Key.Escape: // First back to what was typed, then to the page's own address
        completion = null;
        if (suggestions.IsVisible) { suggestions.Hide(); Write(typing); Row.Field.CaretIndex = typing.Length; }
        else { Write(Shown); Row.Field.SelectAll(); }
        ShowIcon();
        return true;
      default: return false;
    }
  }

  public async void CopyForAI() {
    if (!HasSite) return;
    var result = "Couldn't copy";
    if (await Active.Describe() is { } text && Copy(text)) result = $"Copied, about {(text.Length + 39) / 40 * 10} tokens"; // About 4 characters each
    ShowNote(result);
  }

  /// False when another program holds the clipboard.
  public static bool Copy(string text) {
    try { Clipboard.SetDataObject(text, true); return true; } catch (System.Runtime.InteropServices.ExternalException) { return false; }
  }

  // MARK: Menus

  /// The one with three dots.
  public void OpenMenu() => Open(Menus.Everything(this), Row.Menu);

  /// Under a button, with their right edges in line.
  public void Open(ContextMenu menu, FrameworkElement button) => Open(menu, button, new(0, 0, button.ActualWidth, button.ActualHeight));

  public void Open(ContextMenu menu, FrameworkElement view, Rect place, bool isLeft = false) {
    suggestions.Hide();
    if (this.menu?.IsOpen == true || Environment.TickCount64 - menuClosed < 200 && menuPlace == (view, place)) { this.menu?.IsOpen = false; return; } // The click was to close it
    Activate();
    this.menu = menu;
    menuPlace = (view, place);
    menu.PlacementTarget = view;
    menu.PlacementRectangle = place;
    menu.Placement = PlacementMode.Custom;
    menu.CustomPopupPlacementCallback = (size, target, _) => {
      var scale = System.Windows.Media.VisualTreeHelper.GetDpi(this).DpiScaleX; // The menu has room around it for its shadow
      var x = isLeft ? -12 * scale : target.Width - size.Width + 12 * scale;
      return [new(new(x, target.Height + (Look.Gap - 4) * scale), PopupPrimaryAxis.Horizontal), new(new(x, -size.Height + 12 * scale), PopupPrimaryAxis.Horizontal)];
    };
    // The page can have Windows's focus while WPF thinks otherwise, and then the arrow keys would go there.
    var window = new WindowInteropHelper(this).Handle;
    var hadPage = Active.Page?.IsKeyboardFocusWithin == true || Native.GetFocus() != window;
    if (hadPage) { FocusManager.SetFocusedElement(this, this); Keyboard.Focus(this); Native.SetFocus(window); }
    menu.Closed += (_, _) => {
      menuClosed = Environment.TickCount64;
      if (hadPage) Dispatcher.BeginInvoke(() => { if (IsActive && !IsClosed && !IsEditing && Keyboard.FocusedElement is null or Browser) FocusPage(); });
    };
    menu.IsOpen = true;
  }
  private long menuClosed;
  private (FrameworkElement, Rect)? menuPlace;

  // MARK: Video tools

  /// The buttons for what the page has. The one for downloads is also there while one runs or has a result that wasn't seen.
  public void ShowVideoTools() {
    if (IsClosed || Active == null || toast == null) return;
    var (item, download) = (Downloaded, PageDownload);
    var now = download.Now;
    var mark = now.Step switch {
      VideoDownload.Step.Saving or VideoDownload.Step.Finishing => DownloadButton.Mark.Progress,
      VideoDownload.Step.Saved when !download.IsSeen => DownloadButton.Mark.Done,
      VideoDownload.Step.Failed when !download.IsSeen => DownloadButton.Mark.Failed,
      _ => item == null ? DownloadButton.Mark.None : DownloadButton.Mark.Done,
    };
    Row.Download.Set(mark, now.Progress);
    Row.Download.Label(now.Step == VideoDownload.Step.Saving ? $"{now.Choice!.Name}: {VideoPanel.Text(now.Progress, download.TimeLeft)}" : item?.Video?.DownloadedText ?? "Download (Alt+D)");
    var page = WebPage;
    var site = page == null ? null : VideoLibrary.Site(page);
    var saved = page == null ? null : Collections.Shared.For(page);
    var hasVideo = Active is { Video: not null, Own: null, Error: "" };
    Row.Show(hasVideo || panel.ShownTab != null, hasVideo || mark != DownloadButton.Mark.None || IsShowing(download), page != null, saved != null, site != null && Collections.Shared.Has(site) ? site : null, page != null && Bookmarks.Shared.For(page) != null);
    if (panel.ShownDownload == Active.Download && download.IsAboutThisPage) panel.Item = item ?? saved;
    panel.Refresh();
  }

  /// The tab's own, or the one that replaces or saves this page's video for its card.
  private VideoDownload PageDownload => !Active.Download.IsRunning && WebPage is { } page && Collections.Shared.For(page)?.Link is { } link && CardDownloads.For(link.Id) is { IsRunning: true } card ? card : Active.Download;

  /// Shows the qualities in place of what the panel has now.
  public void ReplaceQuality(CollectionItem item) {
    if (panel.Under is not { } under) return;
    var link = item.Link ?? (WebPage is { } page ? Collections.Shared.Save(page, item.Title, true) : null);
    if (link == null) return;
    panel.Close();
    panel.Open(CardDownloads.Start(link, this), Collections.Shared.Link(link.Id), under, false);
    ShowVideoTools();
  }

  public bool IsShowing(VideoDownload download) => panel?.ShownDownload == download;

  public void OpenVideoPanel() {
    if (ClosesPanel(new(Row.Video))) return;
    panel.Open(Active, new(Row.Video));
    ShowVideoTools();
  }

  public void OpenDownload(bool withKeys = false) {
    if (ClosesPanel(new(Row.Download))) return;
    var (item, download) = (Downloaded, PageDownload);
    if (download.Now.Step == VideoDownload.Step.Idle && item == null) download.Look();
    download.IsSeen = true;
    ShowVideoTools();
    Row.UpdateLayout();
    panel.Open(download, download.IsAboutThisPage ? item ?? (WebPage is { } page ? Collections.Shared.For(page) : null) : null, new(Row.IsShown(Row.Download) ? Row.Download : Row.Menu), withKeys);
    ShowVideoTools();
  }

  /// For a card. `place` is where its button is in the page.
  public void OpenPanel(VideoDownload download, CollectionItem item, Rect place) {
    var under = new VideoPanel.Anchor(Space, place, item.Id);
    if (!ClosesPanel(under)) panel.Open(download, item, under, false);
  }

  /// If the click was only to close the panel under that button.
  private bool ClosesPanel(VideoPanel.Anchor button) {
    suggestions.Hide();
    var wasOpen = panel.IsOpen;
    panel.Close();
    Picker.Close();
    if (panel.Under?.IsSame(button) == true && (wasOpen || Environment.TickCount64 - panel.ClosedAt < 300)) return true;
    Activate();
    return false;
  }

  /// A short message over the page. `stays` is for something that is still going on, until one with `ends`.
  public void ShowNote(string text, bool stays = false, bool ends = false, string button = "Undo", Action? undo = null) { if (!IsClosed) toast.Show(text, stays, ends, button, undo); }

  public void UseVideoKey(string key, Tab tab) {
    if (tab != Active || tab.Video == null) return;
    switch (key) {
      case "faster": ChangeSpeed(0.25, true); break;
      case "slower": ChangeSpeed(-0.25, true); break;
      case "normal": ChangeSpeed(0, true); break;
      case "float": tab.Float(); break;
      case "download" when !isPageFullScreen && !panel.IsOpen: // The bar is not on screen then
        if (tab.Download.Now.Step == VideoDownload.Step.Failed && Downloaded == null) tab.Download.Look();
        OpenDownload(true);
        break;
    }
  }

  /// 0 is back to the normal speed.
  public void ChangeSpeed(double step, bool note = false) {
    if (Active.Video is not { } video) return;
    var speed = step == 0 ? 1 : Math.Clamp(video.Speed + step, Video.Slowest, Video.Fastest);
    video.Speed = speed; // At once, so a second click counts from here
    if (note) ShowNote($"Speed {speed:0.##}×");
    Active.SetSpeed(video, speed);
  }

  // MARK: Zoom

  private static readonly double[] zooms = [0.25, 0.33, 0.5, 0.67, 0.75, 0.8, 0.9, 1, 1.1, 1.25, 1.5, 1.75, 2, 2.5, 3, 4, 5];
  public double PageZoom => Active.Zoom; // Each tab has its own
  public bool HasZoom => Active is { Own: null, Place: not null, Error: "" };
  private double NextZoom(int by) => by > 0 ? zooms.FirstOrDefault(zoom => zoom > PageZoom + 0.001) : zooms.LastOrDefault(zoom => zoom < PageZoom - 0.001);
  public bool CanZoom(int by) => HasZoom && NextZoom(by) != 0;
  /// 0 is back to the normal size.
  public void ZoomBy(int by) { if (by == 0 ? HasZoom : CanZoom(by)) Active.SetZoom(by == 0 ? 1 : NextZoom(by)); }

  // MARK: Back, forward, reload

  public void GoBack() { if (Active.IsPlayerOpen) OwnPages.ClosePlayer(Active); else if (Active.Core?.CanGoBack == true) Active.Core.GoBack(); }
  public void GoForward() { if (Active.CanGoForward) Active.Core!.GoForward(); }

  public void ReloadPage() {
    if ((Active.Pending ?? Address.Url(Active.Typed)) is { } url) Active.Load(url); // Not the page before it
    else if (Active.IsEmpty && Active.Error == "") { Active.Load(OwnPage.Url("home")); Home.Logo.Play(); }
    else if (Active.Own != null) Collections.Shared.Refresh();
    else Active.Reload();
  }

  public void ReloadOrStop() { if (Active.IsLoading) Active.Stop(); else ReloadPage(); }

  /// For a site that doesn't work without its ads.
  public void ToggleAds() {
    if (!HasSite || Active.Url is not { } url) return;
    Settings.Shared.ToggleAds(url);
    ReloadPage();
  }
  public bool CanToggleAds => HasSite;
  public bool BlocksAds => Settings.Shared.BlocksAds(Active.Url);
  public bool CanSave => WebPage != null;
  public bool CanCopy => HasSite;

  // MARK: New tabs and ads
  // Keeps pages from opening tabs that nobody asked for. A real click on a link that can be seen always works.
  // Anything else that leads to another site waits for Open in a note, whether or not the site is known for ads.

  /// Keeps a page from sending someone to an ad site. Addresses they chose themselves always open.
  public bool StopsAd(Tab tab, Uri url) {
    if (!AdBlocker.IsAd(url, tab.Chosen ?? tab.Place ?? tab.Opener)) return false;
    if (tab.Stopped != url.Host) ShowNote($"Blocked a jump to {url.Host}"); // Once, as some pages keep trying
    tab.Stopped = url.Host;
    if (tab.Chosen is { } chosen) { tab.Typed = chosen.AbsoluteUri; tab.Chosen = null; }
    else if (tab.Place == null && tab.Opener != null && tabs.Count > 1) Dispatcher.BeginInvoke(() => Close(tab)); // Opened only for the ad
    return true;
  }

  /// For a page that opens a new tab. Nothing if the tab has to wait.
  private (Uri? Opener, bool IsAsked)? AllowsTab(Tab tab, Uri url, bool wasClicked) {
    var page = tab.Place ?? tab.Opener;
    tab.TriedTab = DateTime.UtcNow;
    tab.IsFollowing = false;
    if (url.Host == "") return (page, false); // Blank, for now
    if (AdBlocker.IsAd(url, page)) {
      if (tab.Stopped != url.Host) ShowNote($"Blocked a jump to {url.Host}");
      tab.Stopped = url.Host;
      return null;
    }
    var isAsked = NewTabs.IsAsked(url, tab.Press, wasClicked);
    if (!isAsked && !NewTabs.IsFine(url, page, Settings.Shared)) { Hold(url, page); return null; }
    return (page, isAsked || page == null || Sites.Owner(page) != Sites.Owner(url));
  }

  /// A link that asks for a new window opens in a new tab.
  public async void OpenWindow(Tab from, CoreWebView2NewWindowRequestedEventArgs e) {
    e.Handled = true;
    var url = e.Uri is "" or "about:blank" ? new Uri("about:blank") : Address.Parse(e.Uri);
    if (url == null || OwnPage.Has(url) || !Address.IsWeb(url) && url.Scheme is not ("about" or "blob" or "data") || AllowsTab(from, url, e.IsUserInitiated) is not { } allowed) return;
    var wait = e.GetDeferral();
    try {
      var tab = AddTab();
      (tab.Opener, tab.IsAsked) = allowed;
      Select(tab);
      await tab.Ensure();
      e.NewWindow = tab.Core;
      FocusPage();
    } catch (Exception error) when (error is OperationCanceledException or InvalidOperationException or ArgumentException or System.Runtime.InteropServices.COMException) { Files.Log("A tab could not be opened", error); } finally { wait.Complete(); }
  }

  /// For a tab that a script opened and now sends to another site, and for the page behind a new tab.
  public bool Holds(Tab tab, Uri url, CoreWebView2NavigationKind kind, bool isPost, bool wasClicked) {
    if (tab.Chosen != null || kind != CoreWebView2NavigationKind.NewDocument || isPost) return false;
    if (tab.Opener is { } opener && !tab.IsAsked && DateTime.UtcNow - tab.Opened < TimeSpan.FromSeconds(10)) {
      if (NewTabs.IsFine(url, opener, Settings.Shared)) {
        if (url.Host != "" && Sites.Owner(url) != Sites.Owner(opener)) tab.IsAsked = true; // Signing in can go through more sites
        return false;
      }
      Hold(url, opener);
      if (tabs.Count > 1) Dispatcher.BeginInvoke(() => Close(tab)); // Nobody has used it
      return true;
    }
    if (DateTime.UtcNow - tab.TriedTab > TimeSpan.FromSeconds(3) || tab.IsFollowing) return false;
    if (NewTabs.IsAsked(url, tab.Press, wasClicked)) tab.IsFollowing = true; // Also where it leads to
    if (tab.IsFollowing || NewTabs.IsFine(url, tab.Place, Settings.Shared)) return false;
    Hold(url, tab.Place);
    return true;
  }

  private static (string Host, DateTime At) noted; // The note that is up

  /// One note, however often the page tries.
  private void Hold(Uri url, Uri? page) {
    if (url.Host == "" || noted.Host == url.Host && DateTime.UtcNow - noted.At < TimeSpan.FromSeconds(8)) return;
    noted = (url.Host, DateTime.UtcNow);
    ShowNote($"Stopped a new tab to {Sites.Name(url.Host)}", button: "Open", undo: () => {
      noted = default;
      if (page != null) Settings.Shared.LetOpen(Sites.Owner(page), Sites.Owner(url));
      NewTab();
      Open(url);
    });
  }

  /// Brings the tab of a page with a question forward. False if that can't be.
  public bool Present(Tab tab) {
    if (IsClosed || !tabs.Contains(tab) || OwnedWindows.OfType<Ask>().Any()) return false;
    if (tab != Active) Select(tab);
    return true;
  }

  // MARK: Shortcuts

  private bool Use(Key key, ModifierKeys held, bool isRepeat) {
    const ModifierKeys control = ModifierKeys.Control, shift = ModifierKeys.Shift, alt = ModifierKeys.Alt;
    Action? run = (held, key) switch {
      (control, Key.N) => () => App.Now.NewWindow(this),
      (control, Key.T) => NewTab,
      (control, Key.W) or (control, Key.F4) => () => Close(Active),
      (control | shift, Key.H) => GoHome,
      (control, Key.L) or (ModifierKeys.None, Key.F6) => FocusAddress,
      (control, Key.R) or (ModifierKeys.None, Key.F5) => ReloadPage,
      (control, Key.D) => SavePage,
      (control | shift, Key.D) => ToggleBookmark,
      (control, Key.J) => () => Show("collections"),
      (control, Key.H) or (control, Key.Y) => () => Show("history"),
      (control, Key.OemComma) => () => Show("settings"),
      (control | shift, Key.C) => CopyForAI,
      (control, Key.Tab) or (control, Key.PageDown) => () => Step(1),
      (control | shift, Key.Tab) or (control, Key.PageUp) => () => Step(-1),
      (control, Key.OemPlus) or (control | shift, Key.OemPlus) or (control, Key.Add) => () => ZoomBy(1),
      (control, Key.OemMinus) or (control, Key.Subtract) => () => ZoomBy(-1),
      (control, Key.D0) or (control, Key.NumPad0) => () => ZoomBy(0),
      (alt, Key.Left) or (control, Key.OemOpenBrackets) or (ModifierKeys.None, Key.BrowserBack) => GoBack,
      (alt, Key.Right) or (control, Key.OemCloseBrackets) or (ModifierKeys.None, Key.BrowserForward) => GoForward,
      (ModifierKeys.None, Key.F11) => ToggleFullScreen,
      (control, >= Key.D1 and <= Key.D9) => () => SelectNumber(key - Key.D0),
      (control, >= Key.NumPad1 and <= Key.NumPad9) => () => SelectNumber(key - Key.NumPad0),
      _ => null,
    };
    if (run == null) return false;
    if (!isRepeat || key is Key.Tab or Key.PageDown or Key.PageUp or Key.OemPlus or Key.OemMinus or Key.Add or Key.Subtract) Dispatcher.BeginInvoke(run); // Not while the engine waits for an answer
    return true;
  }

  /// 1 to 8 go to that tab, and 9 to the last one.
  private void SelectNumber(int number) {
    var index = number == 9 ? tabs.Count - 1 : number - 1;
    if (index < tabs.Count && tabs[index] != Active) Select(tabs[index]);
  }

  // MARK: Window

  private void Listen() {
    Row.Field.TextChanged += (_, e) => TextChanged(e);
    Row.Field.GotFocus += (_, _) => typing = "";
    Row.Field.LostFocus += (_, _) => { suggestions?.Hide(); completion = null; Update(); };
    Row.Field.PreviewMouseLeftButtonDown += (_, e) => { if (!Row.Field.IsKeyboardFocused) { FocusAddress(); e.Handled = true; } };
    TextCompositionManager.AddPreviewTextInputStartHandler(Row.Field, (_, _) => isComposing = InputMethod.Current?.ImeState == InputMethodState.On);
    TextCompositionManager.AddPreviewTextInputHandler(Row.Field, (_, _) => isComposing = false);
    PreviewKeyDown += (_, e) => {
      var key = e.Key == Key.System ? e.SystemKey : e.Key;
      var isInField = Row.Field.IsKeyboardFocused;
      e.Handled = isInField && !isComposing && PressedInField(key) || Use(key, Keyboard.Modifiers, e.IsRepeat);
    };
    Activated += (_, _) => { LastUsed = Environment.TickCount64; if (IsEditing && Active?.IsEmpty == false && typing != "" && Row.Field.Text == typing) suggestions.Show(History.Shared.Suggest(typing), typing, Row.Box); };
    Deactivated += (_, _) => suggestions?.Hide();
    LocationChanged += (_, _) => { suggestions?.Hide(); toast?.Follow(); };
    SizeChanged += (_, _) => { Strip.LetGo(); Marks.LetGo(); Home.LetGo(); suggestions?.Hide(); panel?.Close(); Picker?.Close(); Dispatcher.BeginInvoke(() => toast?.Follow()); };
    StateChanged += (_, _) => { FitFrame(); if (WindowState == WindowState.Minimized) { suggestions?.Hide(); panel?.Close(); Picker?.Close(); toast?.Hide(); } };
    Closed += (_, _) => {
      IsClosed = true;
      foreach (var tab in tabs) tab.Close();
      Collections.Shared.Changed -= CollectionsChanged;
      Bookmarks.Shared.Changed -= BookmarksChanged;
      Bookmarks.Shortcuts.Changed -= ShortcutsChanged;
      CardDownloads.Changed -= ShowVideoTools;
      Settings.Shared.AdsChanged -= AdsChanged;
      Settings.Shared.SearchChanged -= SearchChanged;
      Theme.Changed -= Repaint;
    };
    Loaded += (_, _) => HwndSource.FromHwnd(new WindowInteropHelper(this).Handle).AddHook(Hook);
  }

  private void Repaint() { PaintFrame(); foreach (var tab in tabs) tab.Paint(); }
  private void PaintFrame() { var isDark = Theme.IsDark ? 1 : 0; try { _ = Native.DwmSetWindowAttribute(new WindowInteropHelper(this).Handle, 20, isDark, 4); } catch (Exception error) when (error is DllNotFoundException or EntryPointNotFoundException) { } } // The thin edge that Windows draws

  /// Windows offers places for the window when the mouse is over the maximize button, if the app says where that is.
  private nint Hook(nint window, int kind, nint a, nint b, ref bool isHandled) {
    const int maximize = 9;
    switch (kind) {
      case 0x0084: // Where is the mouse?
        if (!Strip.IsVisible) break;
        var point = Strip.Maximize.PointFromScreen(new((short)(b & 0xffff), (short)((b >> 16) & 0xffff)));
        if (point.X < 0 || point.Y < 0 || point.X >= Strip.Maximize.ActualWidth || point.Y >= Strip.Maximize.ActualHeight) { Strip.Maximize.IsLit = false; break; }
        isHandled = true;
        return maximize;
      case 0x00a0: Strip.Maximize.IsLit = a == maximize; break; // It moved
      case 0x02a2: Strip.Maximize.IsLit = false; break; // It left
      case 0x00a1 when a == maximize: isHandled = true; break; // Pressed
      case 0x00a2 when a == maximize: isHandled = true; Strip.Maximize.IsLit = false; ToggleMaximized(); break;
    }
    return 0;
  }

  public void ToggleMaximized() {
    if (isFullScreen) ToggleFullScreen(); else WindowState = WindowState == WindowState.Maximized ? WindowState.Normal : WindowState.Maximized;
  }

  /// A maximized window is a little larger than the screen, so its top would be cut off.
  private void FitFrame() {
    Strip.Maximize.Kind = WindowState == WindowState.Maximized || isFullScreen ? "restore" : "maximize";
    var dpi = System.Windows.Media.VisualTreeHelper.GetDpi(this);
    var over = WindowState == WindowState.Maximized && !isFullScreen ? Native.GetSystemMetricsForDpi(33, (uint)dpi.PixelsPerInchY) + Native.GetSystemMetricsForDpi(92, (uint)dpi.PixelsPerInchY) : 0;
    all.Margin = new(0, over / dpi.DpiScaleY, 0, 0);
  }

  public void ToggleFullScreen() {
    suggestions?.Hide();
    panel?.Close();
    Picker?.Close();
    isFullScreen = !isFullScreen;
    if (isFullScreen) {
      before = (WindowState, WindowState == WindowState.Normal ? new(Left, Top, Width, Height) : RestoreBounds);
      chrome.NonClientFrameEdges = NonClientFrameEdges.None;
      chrome.ResizeBorderThickness = new(0);
      WindowState = WindowState.Normal;
      (WindowStyle, ResizeMode) = (WindowStyle.None, ResizeMode.NoResize);
      var window = new WindowInteropHelper(this).Handle;
      var screen = Native.Monitor(window).All;
      Native.SetWindowPos(window, 0, screen.Left, screen.Top, screen.Right - screen.Left, screen.Bottom - screen.Top, 0x0020 | 0x0004);
    } else {
      (WindowStyle, ResizeMode) = (WindowStyle.SingleBorderWindow, ResizeMode.CanResize);
      chrome.NonClientFrameEdges = NonClientFrameEdges.Left | NonClientFrameEdges.Right | NonClientFrameEdges.Bottom;
      chrome.ResizeBorderThickness = new(6);
      (Left, Top, Width, Height) = (before.Place.X, before.Place.Y, before.Place.Width, before.Place.Height);
      WindowState = before.State;
    }
    FitFrame();
  }

  /// A video of the page fills the screen, without the bars.
  public void FitPageFullScreen(Tab tab, bool isOn) {
    if (isOn == isPageFullScreen || isOn && tab != Active) return;
    isPageFullScreen = isOn;
    if (isOn) wasFullScreen = isFullScreen;
    Strip.Visibility = Row.Visibility = isOn ? Visibility.Collapsed : Visibility.Visible;
    ShowBookmarks();
    if (isOn ? !isFullScreen : isFullScreen && !wasFullScreen) ToggleFullScreen();
  }
}

/// <summary>The downloads that were started from a card, by link.</summary>
static class CardDownloads {
  private static readonly Dictionary<string, VideoDownload> all = [];
  public static event Action? Changed;
  public static VideoDownload? For(string? link) => link == null ? null : all.GetValueOrDefault(link);

  /// Looks for its qualities, unless it runs already.
  public static VideoDownload Start(SavedLink link, Browser browser) {
    if (!all.TryGetValue(link.Id, out var download)) all[link.Id] = download = new() { Link = link.Id, OnChange = () => Changed?.Invoke() };
    download.Browser = browser;
    if (!download.IsRunning) download.Look();
    return download;
  }

  /// When its link was deleted.
  public static void Drop(string link) { if (all.Remove(link, out var download)) download.Stop(); }
}
