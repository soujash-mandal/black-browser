using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Media.Imaging;

namespace SimpleBrowser;

/// <summary>What an empty tab shows: the logo, and below it the sites that someone put there. They can be dragged into another order.</summary>
sealed class HomeView : Panel {
  public const int Most = 12;
  private const double wide = 104, high = 76, above = 28;
  private const int most = 6; // In a row
  public readonly LogoView Logo;
  public readonly SiteTile Plus = new(null);
  private List<SiteTile> tiles = [];
  private Rect[] places = []; // Of those that fit
  private (SiteTile Tile, Vector Grip, Point Start, Point? At)? held; // The one under the mouse, and where it is once it moves
  public Action<Bookmark, bool, bool> OnOpen { get; init; } = (_, _, _) => { }; // If it goes in a new tab, and if that comes in front
  public Action OnAdd { get; init; } = () => { };
  public Action<Bookmark, FrameworkElement> OnMenu { get; init; } = (_, _) => { };
  public IReadOnlyList<SiteTile> Tiles => tiles;

  public HomeView(Action onLogo) {
    Logo = new(onLogo);
    Children.Add(Logo);
    Children.Add(Plus);
  }

  public void Show(IReadOnlyList<Bookmark> list) {
    if (held?.At == null && !tiles.Select(tile => tile.Bookmark).SequenceEqual(list)) {
      held = null;
      var old = tiles.ToDictionary(tile => tile.Bookmark!.Id);
      tiles = [.. list.Select(bookmark => { var tile = old.GetValueOrDefault(bookmark.Id) ?? new SiteTile(bookmark); tile.Bookmark = bookmark; return tile; })];
      foreach (var tile in old.Values.Except(tiles)) Children.Remove(tile);
      foreach (var tile in tiles) if (tile.Parent == null) Children.Add(tile);
      InvalidateMeasure();
      InvalidateArrange();
    }
    foreach (var tile in tiles) tile.ShowIcon();
  }

  protected override Size MeasureOverride(Size room) {
    foreach (UIElement part in Children) part.Measure(part == Logo ? new(LogoView.Side, LogoView.Side) : new(wide, high));
    return new(0, 0);
  }

  /// All of it is in the middle. In a small window, only the tiles that fit are there.
  protected override Size ArrangeOverride(Size size) {
    const double step = wide + Look.Gap, line = high + 2 * Look.Gap;
    List<SiteTile> all = tiles.Count < Most ? [.. tiles, Plus] : tiles;
    var columns = Math.Min(most, Math.Max(1, (int)((size.Width - Look.Gap) / step)));
    var rows = Math.Max(0, Math.Min((int)((size.Height - LogoView.Side - above) / line), (all.Count + columns - 1) / columns));
    var below = rows == 0 ? 0 : above + rows * line - 2 * Look.Gap;
    var top = Math.Round((size.Height - LogoView.Side - below) / 2);
    Logo.Arrange(new(Math.Round((size.Width - LogoView.Side) / 2), top, LogoView.Side, LogoView.Side));
    var count = Math.Min(all.Count, rows * columns);
    places = [.. Enumerable.Range(0, count).Select(index => {
      var row = index / columns;
      var left = (size.Width - Math.Min(columns, count - row * columns) * step + Look.Gap) / 2;
      return new Rect(Math.Round(left + index % columns * step), top + LogoView.Side + above + row * line, wide, high);
    })];
    if (!all.Contains(Plus)) Plus.Arrange(new(0, -1000, wide, high));
    for (var i = 0; i < all.Count; i++)
      all[i].Arrange(held is { At: { } at } now && now.Tile == all[i] ? new(at, new Size(wide, high)) : i < count ? places[i] : new(0, -1000, wide, high)); // Out of sight
    return size;
  }

  // MARK: Dragging

  public void Press(SiteTile tile, Point at) { LetGo(); held = (tile, at - tile.TranslatePoint(new(0, 0), this), at, null); }

  /// It follows the mouse, and the others make room for it.
  public void Drag(Point at) {
    if (held is not { } now || tiles.IndexOf(now.Tile) is var from && from < 0) return;
    if (now.At == null) {
      if ((at - now.Start).Length <= 4) return;
      foreach (var tile in tiles) SetZIndex(tile, tile == now.Tile ? 1 : 0); // Above the others
    }
    var corner = at - now.Grip;
    held = now with { At = corner };
    InvalidateArrange();
    if (Math.Min(tiles.Count, places.Length) is var count && count == 0) return;
    var to = Enumerable.Range(0, count).MinBy(index => (places[index].TopLeft - corner).LengthSquared);
    if (to == from) return;
    tiles.RemoveAt(from);
    tiles.Insert(to, now.Tile);
  }

  /// False if it was only a click.
  public bool LetGo() {
    if (held is not { } now) return true; // It ended already, as when the window was resized
    held = null;
    if (now.At == null) return false;
    InvalidateArrange();
    if (tiles.IndexOf(now.Tile) is var index && index >= 0) Bookmarks.Shortcuts.Move(now.Tile.Bookmark!.Id, index);
    Show(Bookmarks.Shortcuts.All); // It may have changed in another window meanwhile
    return true;
  }
}

/// <summary>A site's icon on a square, with its name below. It opens like a link. Without a site, it is the one that adds them.</summary>
sealed class SiteTile : Panel {
  private const double side = 44;
  private readonly Border plate = new Border { CornerRadius = new(11) }.With(Border.BackgroundProperty, "raised"), light = new() { CornerRadius = new(11) };
  private readonly TextBlock name = Look.Text(size: 12, color: "dim");
  private object? shown;
  public readonly IconButton Dots;
  public Bookmark? Bookmark { get; set { if (field == value) return; field = value; ShowName(); } }

  public SiteTile(Bookmark? bookmark) {
    Background = Brushes.Transparent;
    Dots = new("more", "Edit Shortcut", () => { if (Bookmark is { } one) Home?.OnMenu(one, Dots!); }, 14) { Width = 24, Height = 24, Corner = new(6), Color = "dim", Visibility = Visibility.Hidden };
    foreach (var part in (UIElement[])[plate, light, name, Dots]) Children.Add(part);
    if (bookmark == null) light.Child = Icons.Make("plus", 20, "dim");
    ToolTipService.SetInitialShowDelay(this, 700);
    Bookmark = bookmark;
    ShowName();
  }

  private void ShowName() {
    name.Text = Bookmark?.Title.ReplaceLineEndings(" ") ?? "Add Shortcut";
    ToolTip = Bookmark is { } one ? one.Title + "\n" + one.Url.AbsoluteUri : null;
    System.Windows.Automation.AutomationProperties.SetName(this, name.Text);
  }

  /// It may arrive later.
  public void ShowIcon() {
    if (Bookmark == null || SiteIcon.Or(Bookmark.Url) is var now && now.Equals(shown)) return;
    shown = now;
    FrameworkElement picture = now is ImageSource image ? new Image { Source = image, Width = 22, Height = 22 } : Icons.Make((string)now, 22, "dim");
    RenderOptions.SetBitmapScalingMode(picture, BitmapScalingMode.HighQuality);
    light.Child = picture;
  }

  protected override Size MeasureOverride(Size room) { foreach (UIElement part in Children) part.Measure(room); return new(0, 0); }

  protected override Size ArrangeOverride(Size size) {
    var square = new Rect((size.Width - side) / 2, 0, side, side);
    plate.Arrange(square);
    light.Arrange(square);
    Dots.Arrange(new(size.Width - 24, 0, 24, 24));
    var width = Math.Min(size.Width, name.DesiredSize.Width);
    name.Arrange(new((size.Width - width) / 2, size.Height - name.DesiredSize.Height, width, name.DesiredSize.Height));
    return size;
  }

  private HomeView? Home => VisualParent as HomeView;

  protected override void OnPropertyChanged(DependencyPropertyChangedEventArgs e) {
    base.OnPropertyChanged(e);
    if (e.Property != IsMouseOverProperty || Dots == null) return;
    if (IsMouseOver) light.With(Border.BackgroundProperty, "buttonHover"); else light.ClearValue(Border.BackgroundProperty);
    name.With(TextBlock.ForegroundProperty, IsMouseOver ? "text" : "dim");
    Dots.Visibility = IsMouseOver && Bookmark != null ? Visibility.Visible : Visibility.Hidden;
  }

  protected override void OnMouseDown(MouseButtonEventArgs e) {
    if (e.ChangedButton is not (MouseButton.Left or MouseButton.Middle) || Home is not { } home) return;
    e.Handled = true;
    if (e.ChangedButton == MouseButton.Left) home.Press(this, e.GetPosition(home));
    CaptureMouse();
  }

  protected override void OnMouseMove(MouseEventArgs e) { if (IsMouseCaptured && e.LeftButton == MouseButtonState.Pressed && Home is { } home) home.Drag(e.GetPosition(home)); }

  protected override void OnMouseUp(MouseButtonEventArgs e) {
    if (Home is not { } home) return;
    if (e.ChangedButton == MouseButton.Right && Bookmark is { } one) { e.Handled = true; home.OnMenu(one, this); return; }
    if (!IsMouseCaptured || e.ChangedButton is not (MouseButton.Left or MouseButton.Middle)) return;
    e.Handled = true;
    var wasDragged = e.ChangedButton == MouseButton.Left && home.LetGo();
    ReleaseMouseCapture();
    if (wasDragged || !new Rect(RenderSize).Contains(e.GetPosition(this))) return;
    var keys = Keyboard.Modifiers;
    if (Bookmark is not { } page) Dispatcher.BeginInvoke(home.OnAdd); // Once the mouse is free again
    else home.OnOpen(page, e.ChangedButton == MouseButton.Middle || keys.HasFlag(ModifierKeys.Control), keys.HasFlag(ModifierKeys.Shift));
  }

  /// Also when Windows takes the mouse away.
  protected override void OnLostMouseCapture(MouseEventArgs e) { if (e.OriginalSource == this) Home?.LetGo(); }
}
