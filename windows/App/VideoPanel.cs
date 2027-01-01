using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Media.Animation;

namespace SimpleBrowser;

/// <summary>The video tools, or a download with its qualities, under the button for it. A download goes on when this is closed.</summary>
sealed class VideoPanel : Floater {
  /// <summary>What the panel is under: a button, or a place in a page. Cards have a name, as their place can move.</summary>
  public sealed record Anchor(FrameworkElement View, Rect? Place = null, string Name = "") { public bool IsSame(Anchor other) => View == other.View && Name == other.Name; }
  private const double width = 300;

  private readonly Browser browser;
  private readonly TextBlock name = Look.Text(weight: FontWeights.SemiBold);
  private readonly SpeedRow speed;
  private readonly PanelRow floats;
  private readonly StackPanel parts = new(); // The rows about the download
  private string shown = ""; // What they stand for, so they are made again only when that changes
  private ProgressLine? bar;
  private PanelLine? progressLine;
  private bool usesKeys;

  public Tab? ShownTab { get; private set; } // While it has the tools
  public VideoDownload? ShownDownload { get; private set; } // While it has a download
  public CollectionItem? Item { get; set; } // What that is for, if it is saved
  public Anchor? Under { get; private set; }
  public long ClosedAt { get; private set; } // When a click outside closed it
  public bool IsOpen => ShownTab != null || ShownDownload != null;

  public VideoPanel(Browser browser) : base(browser, takesKeys: true) {
    this.browser = browser;
    Title = "Video Tools";
    speed = new(browser);
    floats = new("Float on Top", "float", keys: "Alt+P", run: () => browser.Active.Float());
    name.Margin = new(Look.Gap, 0, Look.Gap, 0);
    var all = new StackPanel { Width = width - 2, Margin = new(0) };
    foreach (var part in (UIElement[])[new Grid { Height = Look.Control, Children = { name } }, speed, floats, parts]) all.Children.Add(part);
    all.Margin = new(Look.Gap - 1);
    all.Width = width - 2 * Look.Gap;
    Back.Child = all;
    Deactivated += (_, _) => { if (IsOpen) { ClosedAt = Environment.TickCount64; Close(); } };
    PreviewKeyDown += (_, e) => e.Handled = Pressed(e.Key == Key.System ? e.SystemKey : e.Key, e.IsRepeat);
  }

  // MARK: Opening

  public void Open(Tab tab, Anchor under) { ShownTab = tab; Title = "Video Tools"; Open(under); }

  public void Open(VideoDownload download, CollectionItem? item, Anchor under, bool withKeys) {
    (ShownDownload, Item, usesKeys, Title) = (download, item, withKeys, "Download");
    Open(under);
    if (withKeys) FocusDownload();
  }

  private void Open(Anchor under) {
    (Under, shown) = (under, "");
    Refresh();
    Show();
    var place = under.Place ?? new(0, 0, under.View.ActualWidth, under.View.ActualHeight);
    Place(under.View, new(place.Right, place.Bottom + Look.Gap), isRight: true);
    Activate();
    Keyboard.Focus(this);
  }

  /// Only out of sight. It is used again.
  public new void Close() {
    if (!IsOpen) return;
    var download = ShownDownload;
    var hadKeys = IsActive;
    (ShownTab, ShownDownload, Item) = (null, null, null);
    parts.Children.Clear();
    Hide();
    if (hadKeys && browser.IsVisible) browser.Activate();
    if (download?.Tab is { } tab) download.Follow(tab);
  }

  // MARK: Rows

  public void Refresh() {
    if (!IsOpen) return;
    var tab = ShownTab ?? ShownDownload?.Tab;
    var title = Item?.Title ?? (ShownDownload?.IsAboutThisPage == false ? ShownDownload.Info?.Title : null) ?? Address.CleanTitle(tab?.Title ?? "");
    name.Text = title != "" ? title : tab?.Url?.Host is { Length: > 0 } host ? host : "Video";
    name.ToolTip = name.Text;
    speed.Visibility = floats.Visibility = ShownTab == null ? Visibility.Collapsed : Visibility.Visible;
    if (ShownDownload != null) { ShowDownload(ShownDownload); return; }
    speed.Show();
    var isFloating = tab?.Video?.IsFloating == true;
    floats.Set(isFloating ? "Put Back" : "Float on Top");
    floats.IsEnabled = tab?.Video != null;
  }

  private void ShowDownload(VideoDownload download) {
    var now = download.Now;
    var kind = IsDownloaded(download) ? "downloaded " + Item?.Video?.File : $"{now.Step} {download.Info?.Date.Ticks} {now.Choice?.Name} {now.File} {now.Text}";
    if (kind != shown) {
      var hadFocus = usesKeys || parts.IsKeyboardFocusWithin;
      shown = kind;
      (bar, progressLine) = (null, null);
      parts.Children.Clear();
      foreach (var row in Rows(download)) parts.Children.Add(row);
      if (hadFocus) FocusDownload();
      if (now.Step != VideoDownload.Step.Looking) usesKeys = false;
    }
    if (now.Step != VideoDownload.Step.Saving) return;
    if (bar != null) bar.Progress = now.Progress;
    progressLine?.SetDetail(Text(now.Progress, download.TimeLeft));
  }

  public static string Text(double progress, string timeLeft) => $"{(int)(progress * 100)}%" + (timeLeft == "" ? "" : " · " + timeLeft);

  /// The page's video is on this PC, so there is nothing to download again. Another quality is for its card.
  private bool IsDownloaded(VideoDownload download) => download.Link == null && !download.IsRunning && download.IsAboutThisPage && Item?.Video?.IsSound == false;

  private IEnumerable<UIElement> DownloadedRows(string text, string file, long size) => [
    new PanelLine(text, "done", "green", VideoLibrary.SizeText(size)) { ToolTip = Path.GetFileName(file) },
    new PanelRow("Play", "play", run: () => browser.PlaySaved(file)), new PanelRow("Show in File Explorer", "folder", run: () => Explorer.Show(file))];

  private IEnumerable<UIElement> Rows(VideoDownload download) {
    if (IsDownloaded(download) && Item?.Video is { } video)
      return [.. DownloadedRows(video.DownloadedText, video.File, video.Size), new PanelRow("Replace Quality…", "replace", run: () => { if (Item != null) browser.ReplaceQuality(Item); })];
    var now = download.Now;
    switch (now.Step) {
      case VideoDownload.Step.Idle: return [new PanelRow("Download", "download", keys: "Alt+D", run: download.Look)];
      case VideoDownload.Step.Looking: return [new PanelLine("Looking for qualities…", spins: true)];
      case VideoDownload.Step.Choices:
        return [new PanelLine("Choose a quality", color: "dim", buttons: new PanelButton("again", "Check Again", download.Look, 14)), .. (download.Info?.Choices ?? []).Select(choice => {
          var size = choice.Size is { } bytes ? VideoLibrary.SizeText(bytes) : "";
          var isSaved = Item?.Video is { } old && (old.IsSound ? choice.IsSound : !choice.IsSound && old.Quality == $"{choice.Quality}p");
          var row = new PanelRow(choice.Name, isSaved ? "check" : null, isSaved ? "Saved" : choice.IsBest ? "Best for Windows" : "", size, run: () => {
            if (isSaved || Under?.View is not DownloadButton) Close(); // The card shows the rest
            if (!isSaved) download.Save(choice);
          }) { IsBest = choice.IsBest };
          if (size != "" && !choice.IsExact) row.ToolTip = "About " + size;
          return row;
        })];
      case VideoDownload.Step.Saving or VideoDownload.Step.Finishing:
        var ends = now.Step == VideoDownload.Step.Finishing;
        var line = new PanelLine(now.Choice!.Name, "download", detail: ends ? "Finishing…" : "0%", buttons: new PanelButton("close", "Stop Download", download.Stop, 14));
        bar = new() { Progress = ends ? 1 : 0 };
        progressLine = ends ? null : line;
        return [line, bar];
      case VideoDownload.Step.Saved:
        var saved = VideoLibrary.At(now.File);
        var rows = DownloadedRows(saved?.DownloadedText ?? "Downloaded", now.File, now.Size);
        return saved?.IsSound == true ? [.. rows, new PanelRow("Download the video", "download", run: download.ChooseAgain)] : rows;
      default:
        List<UIElement> all = [new PanelLine(now.Text, "warning", "orange", wraps: true)];
        if (now.NeedsInstall) all.Add(new PanelRow("Copy Command", "copy", run: () => Browser.Copy(VideoDownload.Command)) { ToolTip = VideoDownload.Command });
        all.Add(new PanelRow("Try Again", "again", run: download.Look));
        return all;
    }
  }

  // MARK: Keys

  private List<Plate> Controls { // In the order they are on screen
    get {
      var all = new List<Plate>();
      void Find(DependencyObject view) {
        if (view is Plate { Focusable: true, IsEnabled: true, IsVisible: true } plate) all.Add(plate);
        else for (var i = 0; i < VisualTreeHelper.GetChildrenCount(view); i++) Find(VisualTreeHelper.GetChild(view, i));
      }
      Find(Back);
      return all;
    }
  }

  private void FocusDownload() => Dispatcher.BeginInvoke(System.Windows.Threading.DispatcherPriority.Loaded, () => {
    var rows = parts.Children.OfType<PanelRow>();
    (rows.FirstOrDefault(row => row.IsBest) ?? rows.FirstOrDefault())?.Focus();
  });

  private bool Pressed(Key key, bool isRepeat) {
    var held = Keyboard.Modifiers;
    if ((held & ModifierKeys.Alt) != 0) return UseShortcut(key, held, isRepeat);
    switch (key) {
      case Key.Escape: Close(); return true;
      case Key.Down or Key.Right: Move(1); return true;
      case Key.Up or Key.Left: Move(-1); return true;
      case Key.Tab: Move(held == ModifierKeys.Shift ? -1 : 1); return true;
      default: return false;
    }
  }

  /// The same ones as in the page. See page.js.
  private bool UseShortcut(Key key, ModifierKeys held, bool isRepeat) {
    var changesSpeed = key is Key.OemPeriod or Key.OemComma;
    if (held != ModifierKeys.Alt && !(changesSpeed && held == (ModifierKeys.Alt | ModifierKeys.Shift))) return false;
    if (ShownTab != null ? !(changesSpeed || key is Key.D0 or Key.P) : key != Key.D) return false;
    if (isRepeat && !changesSpeed) return true;
    switch (key) {
      case Key.OemPeriod: browser.ChangeSpeed(0.25); break;
      case Key.OemComma: browser.ChangeSpeed(-0.25); break;
      case Key.D0: browser.ChangeSpeed(0); break;
      case Key.P: if (floats.IsEnabled) browser.Active.Float(); break;
      default:
        if (ShownDownload is { Now.Step: VideoDownload.Step.Idle or VideoDownload.Step.Failed } download && !IsDownloaded(download)) { usesKeys = true; download.Look(); } else FocusDownload();
        break;
    }
    speed.Show();
    return true;
  }

  private void Move(int by) {
    var all = Controls;
    if (all.Count == 0) return;
    var now = all.FindIndex(one => one.IsKeyboardFocused);
    all[((now < 0 && by > 0 ? -1 : Math.Max(0, now)) + by + all.Count) % all.Count].Focus();
  }
}

/// <summary>A whole row to click.</summary>
sealed class PanelRow : Plate {
  private readonly TextBlock name = Look.Text();
  private Viewbox? icon;
  private readonly Grid place = new() { Width = 20, Margin = new(Look.Gap, 0, Look.Gap, 0) };
  public bool IsBest { get; init; }

  public PanelRow(string text, string? icon = null, string tag = "", string detail = "", string keys = "", Action? run = null) {
    (Height, TakesKeys, HorizontalContentAlignment) = (Look.Control, true, HorizontalAlignment.Stretch);
    var row = new DockPanel { LastChildFill = false };
    SetIcon(icon);
    var right = Look.Text(keys != "" ? keys : detail, 12, "dim");
    right.Margin = new(Look.Gap, 0, Look.Gap, 0);
    DockPanel.SetDock(right, Dock.Right);
    var label = Look.Text(tag, 11, "dim");
    label.Margin = new(Look.Gap, 1, 0, 0);
    foreach (var part in (UIElement[])[place, right, name, label]) row.Children.Add(part);
    Content = row;
    Set(text);
    System.Windows.Automation.AutomationProperties.SetName(this, string.Join(", ", new[] { text, tag, detail }.Where(part => part != "")));
    Click += (_, _) => run?.Invoke();
  }

  public void Set(string text) { if (name.Text != text) { name.Text = text; System.Windows.Automation.AutomationProperties.SetName(this, text); } }

  public void SetIcon(string? name, bool filled = false) {
    icon = name == null ? null : Icons.Make(name, 16, filled: filled, weight: filled ? 0 : 2);
    place.Children.Clear();
    if (icon != null) place.Children.Add(icon);
  }

  protected override void Show() {
    base.Show();
    name?.With(TextBlock.ForegroundProperty, IsEnabled ? "text" : "faint");
    Icons.Color(icon, IsEnabled ? "text" : "faint");
  }
}

/// <summary>A small button inside a row, which the keyboard can reach too.</summary>
sealed class PanelButton : IconButton { public PanelButton(string icon, string label, Action run, double size) : base(icon, label, run, size) => TakesKeys = true; }

/// <summary>A row that only says something, with small buttons at its end.</summary>
sealed class PanelLine : DockPanel {
  private readonly TextBlock detail;

  public PanelLine(string text, string? icon = null, string color = "text", string detail = "", bool spins = false, bool wraps = false, params PanelButton[] buttons) {
    MinHeight = Look.Control;
    var place = new Grid { Width = 20, Height = Look.Control, Margin = new(Look.Gap, 0, Look.Gap, 0), VerticalAlignment = VerticalAlignment.Top };
    if (icon != null) place.Children.Add(Icons.Make(icon, 16, color));
    if (spins) place.Children.Add(Spinner());
    DockPanel.SetDock(place, Dock.Left);
    Children.Add(place);
    foreach (var button in buttons.Reverse()) { DockPanel.SetDock(button, Dock.Right); Children.Add(button); }
    this.detail = Look.Text(detail, 12, "dim");
    this.detail.Margin = new(Look.Gap, 0, buttons.Length == 0 ? Look.Gap : 0, 0);
    DockPanel.SetDock(this.detail, Dock.Right);
    Children.Add(this.detail);
    var name = Look.Text(text, color: icon == null ? color : "text");
    if (wraps) (name.TextWrapping, name.Margin) = (TextWrapping.Wrap, new(0, 6, Look.Gap, 6));
    Children.Add(name);
  }

  public void SetDetail(string text) => detail.Text = text;

  private static Viewbox Spinner() {
    var shape = new System.Windows.Shapes.Path { Data = Geometry.Parse("M8,1.5 A6.5,6.5 0 1 1 1.5,8"), StrokeThickness = 1.5, StrokeStartLineCap = PenLineCap.Round, StrokeEndLineCap = PenLineCap.Round, Width = 16, Height = 16, RenderTransformOrigin = new(0.5, 0.5) }
      .With(System.Windows.Shapes.Shape.StrokeProperty, "dim");
    var turn = new RotateTransform();
    shape.RenderTransform = turn;
    turn.BeginAnimation(RotateTransform.AngleProperty, new DoubleAnimation(0, 360, TimeSpan.FromSeconds(0.9)) { RepeatBehavior = RepeatBehavior.Forever });
    return new() { Width = 16, Height = 16, Child = shape };
  }
}

/// <summary>How far a download is.</summary>
sealed class ProgressLine : Grid {
  private readonly Border fill = new() { CornerRadius = new(2), HorizontalAlignment = HorizontalAlignment.Left };

  public ProgressLine() {
    (Height, Margin) = (4, new(Look.Gap, 4, Look.Gap, 4));
    Children.Add(new Border { CornerRadius = new(2) }.With(Border.BackgroundProperty, "track"));
    Children.Add(fill.With(Border.BackgroundProperty, "fill"));
    SizeChanged += (_, _) => Fit();
  }

  public double Progress { get; set { field = value; Fit(); } }
  private void Fit() => fill.Width = Progress > 0 ? Math.Max(4, ActualWidth * Progress) : 0;
}

/// <summary>The row that sets the speed.</summary>
sealed class SpeedRow : DockPanel {
  private readonly Browser browser;
  private readonly Viewbox icon = Icons.Make("speed", 16);
  private readonly TextBlock name = Look.Text("Speed"), keys = Look.Text("Alt+<  Alt+>", 12, "dim"), speed = Look.Text();
  private readonly PanelButton slower, faster, normal;

  public SpeedRow(Browser browser) {
    this.browser = browser;
    Height = Look.Control;
    slower = new("minus", "Slower (Alt+<)", () => Change(-0.25), 14);
    faster = new("plus", "Faster (Alt+>)", () => Change(0.25), 14);
    normal = new("normal", "Normal Speed (Alt+0)", () => Change(0), 14);
    (speed.Width, speed.TextAlignment) = (40, TextAlignment.Center);
    var place = new Grid { Width = 20, Margin = new(Look.Gap, 0, Look.Gap, 0), Children = { icon } };
    keys.Margin = new(Look.Gap, 0, 0, 0);
    var ends = new StackPanel { Orientation = Orientation.Horizontal, Children = { slower, speed, faster, normal } };
    SetDock(ends, Dock.Right);
    foreach (var part in (UIElement[])[ends, place, name, keys]) Children.Add(part);
  }

  private void Change(double by) { browser.ChangeSpeed(by); Show(); }

  public void Show() {
    var now = browser.Active?.Video?.Speed;
    slower.IsEnabled = now > Video.Slowest;
    faster.IsEnabled = now < Video.Fastest;
    normal.IsEnabled = now != null && now != 1;
    speed.Text = $"{now ?? 1:0.##}×";
    foreach (var text in (TextBlock[])[name, speed]) text.With(TextBlock.ForegroundProperty, now == null ? "faint" : "text");
    Icons.Color(icon, now == null ? "faint" : "text");
  }
}
