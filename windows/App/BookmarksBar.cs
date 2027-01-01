using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Media.Animation;

namespace SimpleBrowser;

/// <summary>The bookmarks in one line below the address. They can be dragged into another order.</summary>
sealed class BookmarksBar : Panel {
  public const double Widest = 180;
  private const double side = 24;
  private readonly Border under = new Border().With(Border.BackgroundProperty, "under");
  private readonly IconButton more;
  private List<BookmarkView> items = [];
  private (BookmarkView Item, double Grip, double Start, double? Left)? held; // The one under the mouse, and where its left side is once it drags
  private int fits; // How many are in the bar. The rest are in the menu at its end
  private bool slides; // If they glide to their places the next time
  public Action<Bookmark, bool, bool> OnOpen { get; init; } = (_, _, _) => { }; // If it goes in a new tab, and if that comes in front
  public Action<string, int> OnMove { get; init; } = (_, _) => { };
  public Action<Bookmark, BookmarkView> OnMenu { get; init; } = (_, _) => { };
  public Action<ContextMenu, FrameworkElement> OnMore { get; init; } = (_, _) => { };

  public BookmarksBar() {
    this.With(BackgroundProperty, "front");
    Height = side + Look.Gap;
    ClipToBounds = true;
    System.Windows.Automation.AutomationProperties.SetName(this, "Bookmarks");
    more = new("more-right", "More Bookmarks", OpenMore, 15) { Color = "dim", Height = side, Corner = new(6) };
    Children.Add(more);
    Children.Add(under);
  }

  public IReadOnlyList<BookmarkView> Items => items;
  public int Fits => fits;
  public IconButton More => more;

  public void Show(IReadOnlyList<Bookmark> list) {
    var isDragged = held?.Left != null && items.Select(item => item.Bookmark).ToHashSet().SetEquals(list); // Then its new order isn't saved yet
    if (!isDragged && !items.Select(item => item.Bookmark).SequenceEqual(list)) {
      held = null; // The list changed elsewhere
      var old = items.ToDictionary(item => item.Bookmark.Id);
      items = [.. list.Select(bookmark => { var item = old.GetValueOrDefault(bookmark.Id) ?? new BookmarkView(bookmark); item.Bookmark = bookmark; return item; })];
      foreach (var item in old.Values.Except(items)) Children.Remove(item);
      foreach (var item in items) if (item.Parent == null) Children.Insert(0, item);
      InvalidateMeasure();
    }
    foreach (var item in items) item.ShowIcon();
  }

  // MARK: Places

  protected override Size MeasureOverride(Size room) {
    foreach (UIElement part in Children) part.Measure(new(double.PositiveInfinity, side));
    return new(0, side + Look.Gap);
  }

  /// Long names give way first. With very many, only the icons are left, and then the rest go to the menu.
  protected override Size ArrangeOverride(Size size) {
    const double least = Look.Control;
    double room = size.Width - 2 * Look.Gap, free = room - Look.Tight * Math.Max(0, items.Count - 1), cap = Widest;
    fits = items.Count;
    if (items.Sum(item => item.Natural) > free) {
      var (left, waiting) = (free, items.Count);
      foreach (var width in items.Select(item => item.Natural).Order()) {
        cap = Math.Floor(left / waiting);
        if (width > cap) break;
        left -= width;
        waiting--;
      }
      if (cap < least) (cap, fits) = (least, Math.Max(0, (int)((room - least) / (least + Look.Tight))));
    }
    var x = Look.Gap;
    for (var i = 0; i < items.Count; i++) {
      var (item, width) = (items[i], Math.Min(items[i].Natural, cap));
      Arrange(item, held is { Left: { } at } now && now.Item == item ? at : x, i < fits ? 0 : -1000, width); // Out of sight
      x += width + Look.Tight;
    }
    slides = false;
    more.Arrange(new(size.Width - Look.Gap - least, fits == items.Count ? -1000 : 0, least, side));
    under.Arrange(new(0, size.Height - 1, size.Width, 1));
    return size;
  }

  private void Arrange(BookmarkView item, double x, double y, double width) {
    var old = item.Left + ((item.RenderTransform as TranslateTransform)?.X ?? 0); // Also in the middle of a slide
    item.Arrange(new(x, y, width, side));
    if (held?.Item == item && held?.Left != null || slides && (!SystemParameters.ClientAreaAnimation || double.IsNaN(item.Left))) item.RenderTransform = Transform.Identity;
    else if (slides && x != item.Left) {
      var slide = new TranslateTransform();
      item.RenderTransform = slide;
      slide.BeginAnimation(TranslateTransform.XProperty, new DoubleAnimation(old - x, 0, TimeSpan.FromMilliseconds(150)) { EasingFunction = new QuadraticEase() });
    }
    item.Left = x;
  }

  // MARK: Dragging

  public void Press(BookmarkView item, double x) { LetGo(); held = (item, x - item.Left, x, null); }

  /// It follows the mouse, and the others make room for it. False while it is still a click.
  public bool Drag(double x) {
    if (held is not { } now || items.IndexOf(now.Item) is var from && from < 0) return false;
    if (now.Left == null) {
      if (Math.Abs(x - now.Start) <= 4) return false;
      foreach (var item in items) SetZIndex(item, item == now.Item ? 1 : 0); // Above the others
    }
    var left = x - now.Grip;
    var (to, end) = (0, Look.Gap); // As if it were not there
    foreach (var item in items.Take(fits)) {
      if (item == now.Item) continue;
      if (left > end + item.ActualWidth / 2) to++;
      end += item.ActualWidth + Look.Tight;
    }
    held = now with { Left = Math.Min(Math.Max(Math.Round(left), Look.Gap), end) };
    if (to != from) { items.RemoveAt(from); items.Insert(to, now.Item); slides = true; }
    InvalidateArrange();
    return true;
  }

  /// False if it was only a click.
  public bool LetGo() {
    if (held is not { } now) return false;
    held = null;
    if (now.Left == null || items.IndexOf(now.Item) is var index && index < 0) return false;
    slides = true;
    InvalidateArrange();
    OnMove(now.Item.Bookmark.Id, index);
    return true;
  }

  private void OpenMore() => OnMore(Menus.ForMoreBookmarks(items.Skip(fits).Select(item => item.Bookmark), OnOpen), more);
}

/// <summary>A page's icon and name. It opens like a link.</summary>
sealed class BookmarkView : Panel {
  private const double gap = 6;
  private readonly Border back = new() { CornerRadius = new(6) };
  private readonly ContentControl icon = new() { Width = 16, Height = 16, Focusable = false, IsHitTestVisible = false };
  private readonly TextBlock name = Look.Text(size: 12);
  private readonly TextBlock whole = new() { FontSize = 12, Visibility = Visibility.Hidden }; // Only to know how long the name is
  private object? shown;
  public double Left { get; set; } = double.NaN; // Its place in the bar
  public double Natural { get; private set; } // The width it would like

  public Bookmark Bookmark { get; set { if (field == value) return; field = value; ShowName(); } }

  public BookmarkView(Bookmark bookmark) {
    Background = Brushes.Transparent;
    foreach (var part in (UIElement[])[back, icon, name, whole]) Children.Add(part);
    Bookmark = bookmark;
    System.Windows.Shell.WindowChrome.SetIsHitTestVisibleInChrome(this, true);
    ToolTipService.SetInitialShowDelay(this, 700);
  }

  private void ShowName() {
    name.Text = whole.Text = Bookmark.Title.ReplaceLineEndings(" ");
    ToolTip = Bookmark.Title + "\n" + Bookmark.Url.AbsoluteUri;
    System.Windows.Automation.AutomationProperties.SetName(this, Bookmark.Title);
    InvalidateMeasure();
  }

  /// It may arrive later.
  public void ShowIcon() {
    var now = SiteIcon.Or(Bookmark.Url);
    if (now.Equals(shown)) return;
    shown = now;
    icon.Content = SiteIcon.View(Bookmark.Url);
  }

  protected override Size MeasureOverride(Size room) {
    foreach (UIElement part in Children) part.Measure(new(double.PositiveInfinity, double.PositiveInfinity));
    Natural = Math.Min(BookmarksBar.Widest, 3 * gap + 16 + Math.Ceiling(whole.DesiredSize.Width) + 1);
    return new(Natural, room.Height); // So the bar hears of a new name
  }

  protected override Size ArrangeOverride(Size size) {
    back.Arrange(new(size));
    icon.Arrange(new(gap, (size.Height - 16) / 2, 16, 16));
    var (left, height) = (2 * gap + 16, name.DesiredSize.Height);
    var width = Math.Max(0, size.Width - left - gap);
    name.Opacity = width < 12 ? 0 : 1; // Not half a letter
    name.TextTrimming = width < 40 ? TextTrimming.None : TextTrimming.CharacterEllipsis; // Dots would take the room of the few letters
    name.MaxWidth = width < 40 ? double.PositiveInfinity : width; // The dots come only with this
    name.Arrange(new(left, (size.Height - height) / 2, width, height));
    whole.Arrange(new(0, 0, 0, 0));
    return size;
  }

  private BookmarksBar? Bar => VisualParent as BookmarksBar;

  protected override void OnPropertyChanged(DependencyPropertyChangedEventArgs e) {
    base.OnPropertyChanged(e);
    if (e.Property != IsMouseOverProperty || back == null) return;
    if (IsMouseOver) back.With(Border.BackgroundProperty, "hover"); else back.ClearValue(Border.BackgroundProperty);
  }

  protected override void OnMouseDown(MouseButtonEventArgs e) {
    e.Handled = true;
    if (e.ChangedButton is not (MouseButton.Left or MouseButton.Middle) || Bar is not { } bar) return;
    if (e.ChangedButton == MouseButton.Left) bar.Press(this, e.GetPosition(bar).X);
    CaptureMouse();
  }

  protected override void OnMouseMove(MouseEventArgs e) { if (IsMouseCaptured && Bar is { } bar) bar.Drag(e.GetPosition(bar).X); }

  protected override void OnMouseUp(MouseButtonEventArgs e) {
    if (Bar is not { } bar) return;
    e.Handled = true;
    if (e.ChangedButton == MouseButton.Right) { bar.OnMenu(Bookmark, this); return; }
    if (!IsMouseCaptured || e.ChangedButton is not (MouseButton.Left or MouseButton.Middle)) return;
    var wasDragged = bar.LetGo();
    ReleaseMouseCapture();
    var keys = Keyboard.Modifiers;
    if (!wasDragged && new Rect(RenderSize).Contains(e.GetPosition(this))) bar.OnOpen(Bookmark, e.ChangedButton == MouseButton.Middle || keys.HasFlag(ModifierKeys.Control), keys.HasFlag(ModifierKeys.Shift));
  }

  /// Also when Windows takes the mouse away.
  protected override void OnLostMouseCapture(MouseEventArgs e) { if (e.OriginalSource == this) Bar?.LetGo(); }
}
