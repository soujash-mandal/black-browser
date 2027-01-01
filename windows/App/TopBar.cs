using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Media.Animation;
using System.Windows.Shapes;
using Path = System.Windows.Shapes.Path;
using System.Windows.Shell;

namespace SimpleBrowser;

/// <summary>An arrow that turns while the page loads, when a click stops the load instead.</summary>
sealed class ReloadButton : IconButton {
  private readonly RotateTransform turn = new();
  private bool isTurning;

  public ReloadButton(Action run) : base("again", "Reload", run, 16) {
    if (Content is FrameworkElement icon) Prepare(icon);
  }
  private void Prepare(FrameworkElement icon) { icon.RenderTransformOrigin = new(0.5, 0.5); icon.RenderTransform = turn; }

  public bool IsLoading {
    get;
    set {
      if (field == value) return;
      field = value;
      Label(value ? "Stop loading" : "Reload");
      if (value && !isTurning) Turn();
    }
  }

  /// One turn at a time, so it always finishes the turn it is on and comes to rest upright.
  private void Turn() {
    if (!SystemParameters.ClientAreaAnimation) return;
    isTurning = true;
    var animation = new DoubleAnimation(0, 360, TimeSpan.FromSeconds(0.9));
    animation.Completed += (_, _) => { isTurning = false; turn.BeginAnimation(RotateTransform.AngleProperty, null); if (IsLoading) Turn(); };
    turn.BeginAnimation(RotateTransform.AngleProperty, animation);
  }
}

/// <summary>It also shows how the tab's download is going.</summary>
sealed class DownloadButton : IconButton {
  public enum Mark { None, Progress, Done, Failed }
  private readonly Border track = new() { Width = 18, Height = 2, CornerRadius = new(1), VerticalAlignment = VerticalAlignment.Top, HorizontalAlignment = HorizontalAlignment.Left, Margin = new(5, 24, 0, 0) };
  private readonly Border fill = new() { Height = 2, CornerRadius = new(1), VerticalAlignment = VerticalAlignment.Top, HorizontalAlignment = HorizontalAlignment.Left, Margin = new(5, 24, 0, 0) };
  private readonly Grid dot = new() { VerticalAlignment = VerticalAlignment.Top, HorizontalAlignment = HorizontalAlignment.Left };
  private readonly Ellipse round = new();
  private readonly Path tick = new() { Data = Geometry.Parse("M3.5,6.2 L5.3,8 L8.6,4.3"), Stroke = Brushes.White, StrokeThickness = 1.5, StrokeStartLineCap = PenLineCap.Round, StrokeEndLineCap = PenLineCap.Round, StrokeLineJoin = PenLineJoin.Round };
  public Mark Now { get; private set; }

  public DownloadButton(Action run) : base("download", "Download", run) {
    track.With(Border.BackgroundProperty, "track");
    fill.With(Border.BackgroundProperty, "text");
    round.With(Shape.StrokeProperty, "front").StrokeThickness = 1;
    dot.Children.Add(round);
    dot.Children.Add(tick);
    Set(Mark.None);
  }

  protected override void Draw() {
    base.Draw();
    if (Content is not Viewbox icon || track == null) return;
    (track.Parent as Panel)?.Children.Clear();
    Content = null; // The symbol can only be in one place
    Content = new Grid { Width = Look.Control, Height = Look.Control, Children = { icon, track, fill, dot } };
  }
  protected override void Show() { base.Show(); if (Content is Grid { Children: [Viewbox icon, ..] }) Icons.Color(icon, IsEnabled ? Color : "faint"); else if (track != null) Draw(); }

  public void Set(Mark mark, double progress = 0) {
    Now = mark;
    track.Visibility = fill.Visibility = mark == Mark.Progress ? Visibility.Visible : Visibility.Collapsed;
    fill.Width = 18 * Math.Clamp(progress, 0, 1);
    dot.Visibility = mark is Mark.Done or Mark.Failed ? Visibility.Visible : Visibility.Collapsed;
    tick.Visibility = mark == Mark.Done ? Visibility.Visible : Visibility.Collapsed;
    round.With(Shape.FillProperty, mark == Mark.Done ? "green" : "orange");
    (dot.Width, dot.Height, dot.Margin) = mark == Mark.Done ? (12, 12, new Thickness(15, 15, 0, 0)) : (8, 8, new Thickness(18, 17, 0, 0));
    System.Windows.Automation.AutomationProperties.SetItemStatus(this, mark switch {
      Mark.Progress => $"Downloading, {(int)(progress * 100)}%", Mark.Done => "Video saved", Mark.Failed => "Download failed", _ => "" });
  }
}

/// <summary>One tab in the strip.</summary>
sealed class TabView : Panel {
  private readonly Border back = new() { CornerRadius = new(Look.Radius, Look.Radius, 0, 0) };
  private readonly TextBlock title = Look.Text("New Tab", 12);
  private readonly ContentControl icon = new() { Focusable = false, IsHitTestVisible = false };
  private readonly Viewbox sound = Icons.Make("sound", 15, filled: false);
  private readonly IconButton close;
  private readonly Border line = new Border().With(Border.BackgroundProperty, "border"); // Between two tabs that are not selected
  private object? shown;
  private bool isNarrow;
  public double Left { get; set; } = double.NaN; // Its place in the strip
  public Action OnSelect { get; set; } = () => { };
  public Action OnClose { get; set; } = () => { };

  public TabView() {
    close = new("close", "Close Tab", () => OnClose(), 13) { Width = 30, Height = 30, Around = new(5), Corner = new(6) };
    foreach (UIElement part in (UIElement[])[back, icon, title, sound, line, close]) Children.Add(part);
    sound.Visibility = Visibility.Collapsed;
    Background = Brushes.Transparent;
    ClipToBounds = true;
    WindowChrome.SetIsHitTestVisibleInChrome(this, true);
    ToolTipService.SetInitialShowDelay(this, 700);
  }

  /// `picture` is an image, or the name of a symbol. Nothing stands for an empty tab.
  public void Show(string text, object? picture, bool isSelected, bool hasSound, bool hasLine) {
    title.Text = text;
    title.With(TextBlock.ForegroundProperty, isSelected ? "text" : "dim");
    close.Color = isSelected ? "text" : "dim";
    if (picture == null ? shown as string != "" : !picture.Equals(shown)) {
      shown = picture ?? "";
      icon.Content = picture switch {
        null => Look.SmallLogo(), string name => Icons.Make(name, 16, "dim"),
        _ => new Image { Source = (ImageSource)picture, Width = 16, Height = 16 } };
      if (icon.Content is Image image) RenderOptions.SetBitmapScalingMode(image, BitmapScalingMode.HighQuality);
    }
    if (isSelected) back.With(Border.BackgroundProperty, "front"); else back.ClearValue(Border.BackgroundProperty);
    line.Visibility = hasLine ? Visibility.Visible : Visibility.Hidden;
    if (ToolTip as string != text) ToolTip = text;
    System.Windows.Automation.AutomationProperties.SetName(this, hasSound ? text + ", playing sound" : text);
    var wanted = hasSound ? Visibility.Visible : Visibility.Collapsed;
    if (sound.Visibility != wanted) { sound.Visibility = wanted; InvalidateArrange(); }
  }

  protected override Size MeasureOverride(Size room) { foreach (UIElement part in Children) part.Measure(room); return new(0, 0); }

  protected override Size ArrangeOverride(Size size) {
    var middle = (Look.StripHeight - Look.Gap) / 2 + Look.Gap / 4; // In line with the window's buttons
    back.Arrange(new(size));
    close.Arrange(new(Math.Max(0, size.Width - 31), middle - 15, 30, 30));
    var left = Look.Gap + 16 + Look.Gap;
    var right = Math.Max(0, size.Width - 31);
    var hasSound = sound.Visibility == Visibility.Visible;
    isNarrow = right - left < 40; // Then the sound icon takes the place of the site's icon
    icon.Visibility = isNarrow && hasSound ? Visibility.Hidden : Visibility.Visible;
    icon.Arrange(new(Look.Gap, middle - 8, 16, 16));
    if (hasSound) sound.Arrange(isNarrow ? new(Look.Gap, middle - 8, 16, 16) : new(right - 18, middle - 8, 16, 16));
    if (hasSound && !isNarrow) right -= 18 + Look.Gap / 2;
    title.Arrange(new(left, middle - title.DesiredSize.Height / 2, Math.Max(0, right - left), title.DesiredSize.Height));
    line.Arrange(new(Math.Max(0, size.Width - 1), middle - 8, 1, 16));
    return size;
  }

  private TabStrip? Strip => VisualParent as TabStrip;
  private bool IsOnClose(MouseEventArgs e) => new Rect(close.RenderSize).Contains(e.GetPosition(close));

  /// The close button takes up most of a narrow tab, so there it only closes the tab if the mouse doesn't drag it.
  protected override void OnPreviewMouseLeftButtonDown(MouseButtonEventArgs e) {
    if (Strip is not { } strip || IsOnClose(e) && !isNarrow) return;
    e.Handled = true;
    strip.Press(this, e.GetPosition(strip).X);
    close.LooksPressed = IsOnClose(e);
    if (!close.LooksPressed) OnSelect();
    CaptureMouse(); // After that, as it gives the keyboard to the page
  }

  protected override void OnMouseMove(MouseEventArgs e) {
    if (!IsMouseCaptured || Strip is not { } strip || !strip.Drag(e.GetPosition(strip).X) || !close.LooksPressed) return;
    close.LooksPressed = false;
    OnSelect();
  }

  protected override void OnMouseLeftButtonUp(MouseButtonEventArgs e) {
    if (!IsMouseCaptured) return;
    var closes = close.LooksPressed && IsOnClose(e);
    ReleaseMouseCapture();
    e.Handled = true;
    if (closes) OnClose();
  }

  /// Also when Windows takes the mouse away.
  protected override void OnLostMouseCapture(MouseEventArgs e) {
    if (e.OriginalSource != this) return;
    close.LooksPressed = false;
    Strip?.LetGo();
  }

  protected override void OnMouseDown(MouseButtonEventArgs e) {
    if (e.ChangedButton == MouseButton.Middle) OnClose();
    e.Handled = true;
  }
}

/// <summary>Minimize, maximize and close, as Windows draws them.</summary>
sealed class WindowButton : Plate {
  private readonly Path shape = new() { StrokeThickness = 1, SnapsToDevicePixels = true, HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center };
  public const double Side = 46;
  private bool isLit;

  public WindowButton(string kind, string label, Action run) {
    (Width, Height, Corner) = (Side, Look.StripHeight, new(0));
    shape.With(Shape.StrokeProperty, "text");
    Content = shape;
    Kind = kind;
    if (kind == "close") (HoverColor, PressedColor) = ("red", "red");
    System.Windows.Automation.AutomationProperties.SetName(this, label);
    Click += (_, _) => run();
  }

  public string Kind {
    get;
    set {
      field = value;
      shape.Data = Geometry.Parse(value switch {
        "minimize" => "M0,5.5 H10", "maximize" => "M0.5,0.5 H9.5 V9.5 H0.5 Z",
        "restore" => "M0.5,2.5 H7.5 V9.5 H0.5 Z M2.5,2.5 V0.5 H9.5 V7.5 H7.5", _ => "M0.5,0.5 L9.5,9.5 M9.5,0.5 L0.5,9.5" });
    }
  } = "";

  /// Windows keeps the mouse to itself over the maximize button, to offer places for the window. So it says when to light up.
  public bool IsLit { set { if (isLit != value) { isLit = value; Rest = value ? "buttonHover" : ""; Show(); } } }
  public void Press() => OnClick();

  protected override void Show() {
    base.Show();
    if (shape == null) return;
    if (Kind == "close" && (IsMouseOver || IsPressed)) shape.Stroke = Brushes.White; else shape.With(Shape.StrokeProperty, "text");
  }
}

/// <summary>The row of tabs, in the title bar.</summary>
sealed class TabStrip : Panel {
  public readonly WindowButton Minimize, Maximize, Close;
  private readonly IconButton plus;
  private List<TabView> tabs = [];
  private (TabView Tab, double Grip, double Start, double? Mouse)? held; // The tab under the mouse, how far along it that is, and where the mouse is once it drags
  private bool slides; // If the tabs glide to their places the next time
  public Action<int, int> OnMove { get; init; } = (_, _) => { };

  public TabStrip(Browser browser) {
    this.With(BackgroundProperty, "strip");
    Height = Look.StripHeight;
    plus = new("plus", "New Tab (Ctrl+T)", () => browser.NewTab(), 17);
    Minimize = new("minimize", "Minimize", () => browser.WindowState = WindowState.Minimized);
    Maximize = new("maximize", "Maximize", browser.ToggleMaximized);
    Close = new("close", "Close", browser.Close);
    foreach (var part in (UIElement[])[plus, Minimize, Maximize, Close]) Children.Add(part);
  }

  public IReadOnlyList<TabView> Tabs {
    set {
      foreach (var gone in tabs.Except(value)) Children.Remove(gone);
      foreach (var added in value.Except(tabs)) Children.Insert(0, added);
      tabs = [.. value];
      if (held is { } one && !tabs.Contains(one.Tab)) held = null; // It closed while it was dragged
      InvalidateArrange();
    }
  }

  private const double left = Look.Gap;
  // What is left beside the plus moves the window
  private double TabWidth(double all) => Math.Max(0, Math.Min(220, Math.Floor((all - 3 * WindowButton.Side - left - Look.Control - 4 * Look.Gap) / Math.Max(1, tabs.Count))));

  public void Press(TabView tab, double x) {
    LetGo();
    held = (tab, (x - tab.Left) / Math.Max(1, tab.ActualWidth), x, null);
  }

  /// The tab follows the mouse, and the others make room for it. False while it is still a click.
  public bool Drag(double x) {
    if (held is not { } now || tabs.IndexOf(now.Tab) is var from && from < 0) return false;
    if (now.Mouse == null) {
      if (Math.Abs(x - now.Start) <= 4) return false;
      foreach (var tab in tabs) SetZIndex(tab, tab == now.Tab ? 1 : 0); // Above the others
    }
    held = now with { Mouse = x };
    var width = TabWidth(ActualWidth);
    var to = (int)Math.Round((Place(now.Tab, from, width) - left) / Math.Max(1, width), MidpointRounding.AwayFromZero);
    if (to != from) { slides = true; OnMove(from, to); }
    InvalidateArrange();
    return true;
  }

  public void LetGo() {
    var wasDragged = held?.Mouse != null;
    held = null;
    if (!wasDragged) return;
    slides = true;
    InvalidateArrange();
  }

  private double Place(TabView tab, int index, double width) => held is { Mouse: { } mouse } now && now.Tab == tab
    ? Math.Min(Math.Max(Math.Round(mouse - now.Grip * width), left), left + (tabs.Count - 1) * width) : left + index * width;

  private void Arrange(TabView tab, double x, double width) {
    var old = tab.Left + ((tab.RenderTransform as TranslateTransform)?.X ?? 0); // Also in the middle of a slide
    var isHeld = held?.Tab == tab && held?.Mouse != null;
    tab.Arrange(new(x, Look.Gap / 2, width, Look.StripHeight - Look.Gap / 2));
    if (isHeld || slides && (!SystemParameters.ClientAreaAnimation || double.IsNaN(tab.Left))) tab.RenderTransform = Transform.Identity;
    else if (slides && x != tab.Left) {
      var slide = new TranslateTransform();
      tab.RenderTransform = slide;
      slide.BeginAnimation(TranslateTransform.XProperty, new System.Windows.Media.Animation.DoubleAnimation(old - x, 0, TimeSpan.FromMilliseconds(150)) { EasingFunction = new System.Windows.Media.Animation.QuadraticEase() });
    }
    tab.Left = x;
  }

  protected override Size MeasureOverride(Size room) {
    foreach (UIElement part in Children) part.Measure(room);
    return new(double.IsInfinity(room.Width) ? 400 : room.Width, Look.StripHeight);
  }

  protected override Size ArrangeOverride(Size size) {
    var x = size.Width;
    foreach (var button in (WindowButton[])[Close, Maximize, Minimize]) { x -= WindowButton.Side; button.Arrange(new(x, 0, WindowButton.Side, Look.StripHeight)); }
    var width = TabWidth(size.Width);
    for (var i = 0; i < tabs.Count; i++) Arrange(tabs[i], Place(tabs[i], i, width), width);
    slides = false;
    plus.Arrange(new(left + tabs.Count * width + Look.Gap, (Look.StripHeight - Look.Control) / 2, Look.Control, Look.Control));
    return size;
  }
}

/// <summary>Back, forward, reload, the address, what can be done with the page, and the menu.</summary>
sealed class AddressRow : Panel {
  public readonly IconButton Back, Forward, Video, Save, Collection, Menu;
  public readonly ReloadButton Reload;
  public readonly DownloadButton Download;
  public readonly TextBox Field = new();
  public readonly Border Box = new() { CornerRadius = new(Look.Radius) };
  private readonly TextBlock hint = Look.Text("Search with DuckDuckGo or enter an address", color: "dim");
  private readonly ContentControl icon = new() { Width = 16, Height = 16, Margin = new(Look.Gap, 0, Look.Gap, 0), Focusable = false };
  private readonly Border under = new Border().With(Border.BackgroundProperty, "under");
  private readonly HashSet<IconButton> wanted = []; // Those that the page has a use for

  public AddressRow(Browser browser) {
    this.With(BackgroundProperty, "front");
    Height = Look.RowHeight;
    Back = new("back", "Back (Alt+Left)", browser.GoBack, 20);
    Forward = new("forward", "Forward (Alt+Right)", browser.GoForward, 20);
    Reload = new(browser.ReloadOrStop);
    Video = new("video", "Video Tools", browser.OpenVideoPanel, 18);
    Download = new(() => browser.OpenDownload());
    Save = new("bookmark", "Save to Collection (Ctrl+D)", browser.SavePage, 17);
    Collection = new("stack", "Go to Collection", browser.OpenSiteCollection, 17);
    Menu = new("more", "Menu", browser.OpenMenu, 18);
    ((Viewbox)Menu.Content).RenderTransformOrigin = new(0.5, 0.5);
    ((Viewbox)Menu.Content).RenderTransform = new RotateTransform(90); // One dot above the other
    Field.Style = (System.Windows.Style)Application.Current.Resources["Bare"];
    Field.FontSize = 13;
    System.Windows.Automation.AutomationProperties.SetName(Field, "Search or web address");
    Field.TextChanged += (_, _) => hint.Visibility = Field.Text == "" ? Visibility.Visible : Visibility.Collapsed;
    hint.IsHitTestVisible = false;
    hint.Margin = new(2, 0, 0, 0);
    var inside = new DockPanel { Background = Brushes.Transparent, Cursor = Cursors.IBeam };
    DockPanel.SetDock(icon, Dock.Left);
    inside.Children.Add(icon);
    inside.Children.Add(new Grid { Children = { Field, hint }, Margin = new(0, 0, Look.Gap, 0) });
    inside.MouseLeftButtonDown += (_, e) => { browser.FocusAddress(); e.Handled = true; };
    Box.With(Border.BackgroundProperty, "field").Child = inside;
    WindowChrome.SetIsHitTestVisibleInChrome(Box, true);
    foreach (var part in (UIElement[])[Back, Forward, Reload, Box, Video, Download, Save, Collection, Menu, under]) Children.Add(part);
  }

  /// Comes with the app, so it is there at once and no site is asked for it.
  public static readonly ImageSource? SearchLogo = Embedded.Data("duckduckgo.png") is { } logo ? SiteIcon.Decode(logo) : null;

  /// An image, or the name of a symbol.
  public void SetIcon(object? picture) {
    if (Equals(picture, icon.Tag)) return;
    icon.Tag = picture;
    icon.ToolTip = picture == SearchLogo ? "Searches with DuckDuckGo" : null;
    icon.Content = picture switch { null => null, string name => Icons.Make(name, 16, "dim"), _ => new Image { Source = (ImageSource)picture, Width = 16, Height = 16 } };
    if (icon.Content is Image image) RenderOptions.SetBitmapScalingMode(image, BitmapScalingMode.HighQuality);
  }

  public void Show(bool video, bool download, bool save, bool isSaved, string? collection) {
    void Want(IconButton button, bool on) { if (on ? wanted.Add(button) : wanted.Remove(button)) InvalidateArrange(); }
    Want(Video, video);
    Want(Download, download);
    Want(Save, save);
    Want(Collection, collection != null);
    Save.Label(isSaved ? "Saved to Collection (Ctrl+D)" : "Save to Collection (Ctrl+D)");
    Save.Set("bookmark", filled: isSaved);
    if (collection != null) Collection.Label($"Go to {collection} in Collections");
  }

  protected override Size MeasureOverride(Size room) {
    foreach (UIElement part in Children) part.Measure(room);
    return new(double.IsInfinity(room.Width) ? 400 : room.Width, Look.RowHeight);
  }

  protected override Size ArrangeOverride(Size size) {
    const double step = Look.Control + Look.Gap;
    Rect At(double x) => new(x, Look.Gap, Look.Control, Look.Control);
    under.Arrange(new(0, size.Height - 1, size.Width, 1));
    var x = Look.Gap;
    foreach (var button in (IconButton[])[Back, Forward, Reload]) { button.Arrange(At(x)); x += step; }
    var right = size.Width - step;
    Menu.Arrange(At(right));
    right -= Look.Gap;
    // In a narrow window the address comes first. All that is left out is in the menu too, except the video tools.
    var count = Math.Max(0, (int)((right - x - 160) / step));
    var shown = ((IconButton[])[Download, Save, Video, Collection]).Where(wanted.Contains).Take(count).ToHashSet();
    foreach (var button in (IconButton[])[Collection, Save, Download, Video]) {
      if (!shown.Contains(button)) { button.Arrange(new(0, -100, 0, 0)); continue; } // Out of sight
      button.Arrange(At(right - Look.Control));
      right -= step;
    }
    Box.Arrange(new(x, Look.Gap, Math.Max(0, right - x), Look.Control));
    return size;
  }

  public bool IsShown(IconButton button) => button.TranslatePoint(new(0, 0), this).Y >= 0 && button.ActualWidth > 0;
}

/// <summary>The app's logo in the middle of an empty tab: a globe that pops up, then an S cuts through it. A click on it goes to the address field.</summary>
sealed class LogoView : Grid {
  private readonly Path line;
  private readonly ScaleTransform scale = new(1, 1);

  public LogoView(Action onClick) {
    Width = Height = 200;
    HorizontalAlignment = HorizontalAlignment.Center;
    VerticalAlignment = VerticalAlignment.Center;
    line = new Path { Data = Look.LogoLine(100, 21.3, 110), StrokeThickness = 22, StrokeLineJoin = PenLineJoin.Round }.With(Shape.StrokeProperty, "ground"); // Like the page behind it
    Children.Add(new Ellipse().With(Shape.FillProperty, "logo"));
    Children.Add(line);
    Clip = new EllipseGeometry(new Point(100, 100), 100.5, 100.5);
    RenderTransformOrigin = new(0.5, 0.5);
    RenderTransform = scale;
    MouseLeftButtonDown += (_, e) => { onClick(); e.Handled = true; };
  }

  /// Starts from the beginning. Where Windows shows no animations, the logo stands still.
  public void Play() {
    const double length = 372; // Of the line, in points
    if (!SystemParameters.ClientAreaAnimation) return;
    var pop = new DoubleAnimation(0.6, 1, TimeSpan.FromSeconds(0.55)) { EasingFunction = new BackEase { Amplitude = 0.35, EasingMode = EasingMode.EaseOut } };
    scale.BeginAnimation(ScaleTransform.ScaleXProperty, pop);
    scale.BeginAnimation(ScaleTransform.ScaleYProperty, pop);
    BeginAnimation(OpacityProperty, new DoubleAnimation(0, 1, TimeSpan.FromSeconds(0.2)));
    line.StrokeDashArray = [length / line.StrokeThickness, 1000];
    var draw = new DoubleAnimation(length / line.StrokeThickness, 0, TimeSpan.FromSeconds(0.9)) { BeginTime = TimeSpan.FromSeconds(0.25), EasingFunction = new SineEase { EasingMode = EasingMode.EaseInOut } };
    draw.Completed += (_, _) => line.StrokeDashArray = null;
    line.StrokeDashOffset = length / line.StrokeThickness;
    line.BeginAnimation(Shape.StrokeDashOffsetProperty, draw);
  }
}
