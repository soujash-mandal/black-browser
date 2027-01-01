using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Input;

namespace SimpleBrowser;

/// <summary>Asks which folders a saved page is in, under the button that saved it. Each tick counts at once.</summary>
sealed class FolderPicker : Floater {
  private const double width = 280;
  private const int most = 8; // Rows before it scrolls
  private readonly Browser browser;
  private readonly TextBlock heading = Look.Text(weight: FontWeights.SemiBold);
  private readonly StackPanel list = new();
  private readonly ScrollViewer scroll;
  private readonly PanelRow show, remove;
  private readonly TextBlock hint = Look.Text("New folder", color: "dim");
  private bool isCard;
  public readonly TextBox Field = new() { MaxLength = 100 };
  public List<(string Id, PanelRow Row)> Rows { get; private set; } = [];

  public string? Shown { get; private set; } // The id of the page's card
  public VideoPanel.Anchor? Under { get; private set; }
  public long ClosedAt { get; private set; } // When a click outside closed it
  public bool IsOpen => Shown != null;
  private CollectionItem? Item => Shown == null ? null : Collections.Shared.Item(Shown);

  public FolderPicker(Browser browser) : base(browser, takesKeys: true) {
    this.browser = browser;
    Title = "Folders";
    heading.Margin = new(Look.Gap, 0, Look.Gap, 0);
    scroll = new() { Content = list, Focusable = false, VerticalScrollBarVisibility = ScrollBarVisibility.Auto, MaxHeight = (most + 0.5) * Look.Control }; // Half of one tells that there are more
    Field.Style = (Style)Application.Current.FindResource("Bare");
    (Field.FontSize, Field.VerticalContentAlignment) = (13, VerticalAlignment.Center);
    AutomationProperties.SetName(Field, "New folder");
    Field.TextChanged += (_, _) => hint.Visibility = Field.Text == "" ? Visibility.Visible : Visibility.Hidden;
    hint.IsHitTestVisible = false;
    hint.VerticalAlignment = VerticalAlignment.Center;
    var add = new PanelButton("plus", "Add Folder", AddFolder, 14);
    DockPanel.SetDock(add, Dock.Right);
    var box = new Border { Height = Look.Control, CornerRadius = new(6), Padding = new(Look.Gap, 0, 0, 0), Margin = new(0, Look.Gap / 2, 0, Look.Gap / 2),
      Child = new DockPanel { Children = { add, new Grid { Children = { hint, Field } } } } }.With(Border.BackgroundProperty, "hover");
    show = new("Show in Collections", "stack", run: () => { if (Item is { } item) { Close(); browser.OpenCollection(item.Site); } });
    remove = new("Remove from Collections", "trash", run: () => { if (Item is { } item) { Close(); browser.ShowNote(item.Video == null ? "Link removed" : "Deleted", undo: Collections.Shared.Delete([item])); } });
    var all = new StackPanel { Width = width - 2 * Look.Gap, Margin = new(Look.Gap - 1) };
    foreach (var part in (UIElement[])[new Grid { Height = Look.Control, Children = { heading } }, scroll, box, show, remove]) all.Children.Add(part);
    Back.Child = all;
    Deactivated += (_, _) => { if (IsOpen) { ClosedAt = Environment.TickCount64; Close(); } };
    PreviewKeyDown += (_, e) => e.Handled = Pressed(e.Key);
  }

  // MARK: Opening

  public void Open(CollectionItem item, bool isNew, VideoPanel.Anchor under) {
    (Shown, Under, isCard, heading.Text, Field.Text) = (item.Id, under, under.Place != null, isNew ? "Saved. Which folders?" : "Folders for this page", "");
    Refresh();
    scroll.ScrollToTop();
    Show();
    Place();
    Activate();
    if (Rows.Count == 0) Field.Focus(); else Keyboard.Focus(this);
  }

  /// The top edge stays where it is, unless the screen ends below.
  private void Place() {
    if (Under is not { } under) return;
    var place = under.Place ?? new(0, 0, under.View.ActualWidth, under.View.ActualHeight);
    Place(under.View, new(place.Right, place.Bottom + Look.Gap), isRight: true);
  }

  /// Only out of sight. It is used again.
  public new void Close() {
    if (!IsOpen) return;
    var hadKeys = IsActive;
    Shown = null;
    Hide();
    if (hadKeys && browser.IsVisible) browser.Activate();
  }

  // MARK: Rows

  public void Refresh() {
    if (!IsOpen) return;
    if (Item is not { } item) { Close(); return; } // It was deleted meanwhile
    var folders = Collections.Shared.Folders;
    if (!Rows.Select(row => row.Id).SequenceEqual(folders.Select(folder => folder.Id))) {
      Rows = [.. folders.Select(folder => (folder.Id, new PanelRow(folder.Name, run: () => Toggle(folder.Id))))];
      list.Children.Clear();
      foreach (var (_, row) in Rows) list.Children.Add(row);
      if (IsVisible) { UpdateLayout(); Place(); }
    }
    foreach (var (folder, (_, row)) in folders.Zip(Rows)) {
      var isIn = folder.Has(item);
      row.Set(folder.Name);
      row.SetIcon(isIn ? "ticked" : "square", filled: isIn);
      row.ToolTip = folder.Name;
      AutomationProperties.SetItemStatus(row, isIn ? "Ticked" : "Not ticked");
    }
    show.Visibility = remove.Visibility = isCard ? Visibility.Collapsed : Visibility.Visible;
    remove.Set(item.Video == null ? "Remove from Collections" : "Delete Page and Video");
  }

  private void Toggle(string id) {
    if (Item is not { } item || Collections.Shared.Folder(id) is not { } folder) return;
    if (folder.Has(item)) Collections.Shared.Take([item], id); else Collections.Shared.Put([item], id);
  }

  /// With the page in it. One that has this name already is ticked instead.
  private void AddFolder() {
    var name = Field.Text.Trim();
    if (Item is not { } item || name == "") return;
    Field.Text = "";
    if (Collections.Shared.Folders.FirstOrDefault(folder => string.Equals(folder.Name, name, StringComparison.CurrentCultureIgnoreCase)) is { } old) Collections.Shared.Put([item], old.Id);
    else Collections.Shared.AddFolder(name, [item]);
    scroll.ScrollToTop();
  }

  // MARK: Keys

  private bool Pressed(Key key) {
    switch (key) {
      case Key.Escape: Close(); return true;
      case Key.Enter when Field.IsKeyboardFocused: AddFolder(); return true;
      case Key.Down: Move(1); return true;
      case Key.Up: Move(-1); return true;
      case Key.Tab: Move(Keyboard.Modifiers == ModifierKeys.Shift ? -1 : 1); return true;
      default: return false;
    }
  }

  private void Move(int by) {
    List<Control> all = [.. Rows.Select(row => row.Row), Field, .. isCard ? [] : new[] { show, remove }];
    var now = all.FindIndex(one => one.IsKeyboardFocused);
    var next = all[((now < 0 && by > 0 ? -1 : Math.Max(0, now)) + by + all.Count) % all.Count];
    next.Focus();
    next.BringIntoView();
  }
}
