using System.Runtime.InteropServices;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Documents;
using System.Windows.Input;
using System.Windows.Interop;
using System.Windows.Media;
using System.Windows.Media.Effects;
using System.Windows.Threading;

namespace SimpleBrowser;

static partial class Native {
  [LibraryImport("user32.dll", SetLastError = true)] [return: MarshalAs(UnmanagedType.Bool)]
  public static partial bool SetWindowPos(nint window, nint after, int x, int y, int width, int height, uint flags);
  [LibraryImport("user32.dll", EntryPoint = "GetWindowLongPtrW")] public static partial nint GetWindowLong(nint window, int index);
  [LibraryImport("user32.dll", EntryPoint = "SetWindowLongPtrW")] public static partial nint SetWindowLong(nint window, int index, nint value);
  [LibraryImport("user32.dll")] public static partial nint MonitorFromWindow(nint window, uint flags);
  [LibraryImport("user32.dll", EntryPoint = "GetMonitorInfoW")] [return: MarshalAs(UnmanagedType.Bool)] public static partial bool GetMonitorInfo(nint monitor, ref MonitorInfo info);
  [LibraryImport("user32.dll")] public static partial int GetSystemMetricsForDpi(int index, uint dpi);
  [LibraryImport("user32.dll")] [return: MarshalAs(UnmanagedType.Bool)] public static partial bool SetForegroundWindow(nint window);
  [LibraryImport("user32.dll")] public static partial nint GetFocus();
  [LibraryImport("user32.dll")] public static partial nint SetFocus(nint window);
  [LibraryImport("dwmapi.dll")] public static partial int DwmSetWindowAttribute(nint window, int attribute, in int value, int size);

  public struct Edges { public int Left, Top, Right, Bottom; }
  public struct MonitorInfo { public int Size; public Edges All, Work; public uint Flags; }

  public static MonitorInfo Monitor(nint window) {
    var info = new MonitorInfo { Size = Marshal.SizeOf<MonitorInfo>() };
    GetMonitorInfo(MonitorFromWindow(window, 2), ref info);
    return info;
  }
}

/// <summary>A small window over the browser's, which moves and hides with it. Nothing in a window can lie over a web page, so what does is in one of these.</summary>
class Floater : Window {
  protected const double Shadow = 16; // Room around it
  protected readonly Border Back = new() { CornerRadius = new(Look.Radius), BorderThickness = new(1), Margin = new(Shadow) };
  private readonly bool takesKeys;

  public Floater(Window owner, bool takesKeys = false) {
    this.takesKeys = takesKeys;
    Owner = owner;
    WindowStyle = WindowStyle.None;
    AllowsTransparency = true;
    Background = Brushes.Transparent;
    ResizeMode = ResizeMode.NoResize;
    ShowInTaskbar = false;
    ShowActivated = takesKeys;
    SizeToContent = SizeToContent.WidthAndHeight;
    WindowStartupLocation = WindowStartupLocation.Manual;
    FontFamily = Look.Font;
    UseLayoutRounding = true;
    TextOptions.SetTextFormattingMode(this, TextFormattingMode.Display);
    Back.With(Border.BackgroundProperty, "front").With(Border.BorderBrushProperty, "border");
    Back.Effect = new DropShadowEffect { BlurRadius = 16, ShadowDepth = 4, Direction = 270, Opacity = 0.35 };
    Content = Back;
    SourceInitialized += (_, _) => {
      var window = new WindowInteropHelper(this).Handle;
      Native.SetWindowLong(window, -20, Native.GetWindowLong(window, -20) | 0x80 | (takesKeys ? 0 : 0x08000000)); // Not among the windows of Alt+Tab, and never in use if it takes no keys
    };
  }

  /// Its left or right edge and its top, in the points of a view.
  protected void Place(Visual view, Point corner, bool isRight) {
    var place = view.PointToScreen(corner);
    var scale = VisualTreeHelper.GetDpi(Owner).DpiScaleX;
    var window = new WindowInteropHelper(this).EnsureHandle();
    UpdateLayout();
    int width = (int)Math.Ceiling(ActualWidth * scale), height = (int)Math.Ceiling(ActualHeight * scale), around = (int)(Shadow * scale);
    int x = (int)place.X - around, y = (int)place.Y - around;
    if (isRight) x = (int)place.X - width + around;
    var screen = Native.Monitor(new WindowInteropHelper(Owner).Handle).Work; // Never past the edge of the screen
    x = Math.Max(screen.Left - around, Math.Min(x, screen.Right - width + around));
    y = Math.Max(screen.Top - around, Math.Min(y, screen.Bottom - height + around));
    Native.SetWindowPos(window, 0, x, y, 0, 0, 0x0001 | 0x0004 | 0x0010); // Same size, same order, and not in use
  }

  protected override void OnClosing(System.ComponentModel.CancelEventArgs e) {
    base.OnClosing(e);
    if (Owner is Browser { IsClosed: false }) { e.Cancel = true; Hide(); } // Alt+F4 only puts it away
  }
}

/// <summary>A short message over the lower right of the page. It takes no clicks and no keys, except for Undo.</summary>
sealed class Toast : Floater {
  private readonly Browser browser;
  private readonly TextBlock text = Look.Text();
  private readonly Plate button = new() { Height = 24, MinWidth = 52, Rest = "chosen", Corner = new(6), Margin = new(Look.Gap, 0, 0, 0) };
  private readonly TextBlock label = Look.Text(weight: FontWeights.SemiBold);
  private readonly DispatcherTimer clock = new();
  private Action? undo;
  private string? standing; // One that stays, and comes back after a short one

  public Toast(Browser browser) : base(browser) {
    this.browser = browser;
    label.Margin = new(Look.Gap, 0, Look.Gap, 0);
    label.HorizontalAlignment = HorizontalAlignment.Center;
    button.Content = label;
    button.Click += (_, _) => { var run = undo; undo = null; Hide(); run?.Invoke(); };
    var row = new DockPanel { Height = Look.Control + Look.Gap - 2, Margin = new(1.5 * Look.Gap, 0, 0.75 * Look.Gap, 0) };
    DockPanel.SetDock(button, Dock.Right);
    row.Children.Add(button);
    row.Children.Add(text);
    text.Margin = new(0, 0, Look.Gap, 0);
    Back.Child = row;
    clock.Tick += (_, _) => { clock.Stop(); if (standing != null) Show(standing, true, false); else Hide(); };
  }

  public void Show(string message, bool stays = false, bool ends = false, string title = "Undo", Action? undo = null) {
    if (stays) standing = message; else if (ends) standing = null;
    (this.undo, text.Text, label.Text) = (undo, message, title);
    button.Visibility = undo == null ? Visibility.Collapsed : Visibility.Visible;
    Back.MaxWidth = Math.Max(120, Math.Min(360, browser.Space.ActualWidth - 4 * Look.Gap));
    clock.Stop();
    if (browser.WindowState != WindowState.Minimized && browser.IsVisible) { Show(); Follow(); }
    if (stays) return;
    clock.Interval = TimeSpan.FromSeconds(undo == null ? 4 : 8);
    clock.Start();
  }

  /// To where the page is now.
  public void Follow() {
    if (!IsVisible) return;
    UpdateLayout();
    Place(browser.Space, new(browser.Space.ActualWidth - 2 * Look.Gap, browser.Space.ActualHeight - 2 * Look.Gap - Back.ActualHeight), isRight: true);
  }
}

/// <summary>The list under the address field. It never takes the keyboard, so typing carries on.</summary>
sealed class SuggestionList : Floater {
  private readonly StackPanel rows = new() { Margin = new(Look.Gap / 2) };
  private IReadOnlyList<Visit> visits = [];
  private int chosen = -1;
  public Action<Visit> OnPick { get; set; } = _ => { };

  public SuggestionList(Window owner) : base(owner) => Back.Child = rows;

  public void Show(IReadOnlyList<Visit> visits, string typed, FrameworkElement field) {
    if (visits.Count == 0) { Hide(); return; }
    (this.visits, chosen) = (visits, -1);
    rows.Children.Clear();
    foreach (var visit in visits) rows.Children.Add(Row(visit, typed));
    Back.Width = field.ActualWidth;
    Show();
    Place(field, new(0, field.ActualHeight + Look.Gap / 2), isRight: false);
  }

  private Plate Row(Visit visit, string typed) {
    var text = Look.Text();
    var words = Address.Shorten(typed.Trim()).Split(' ', StringSplitOptions.RemoveEmptyEntries);
    Write(text, visit.Title == "" ? visit.Short : visit.Title, "text", words);
    if (visit.Title != "") Write(text, "  " + visit.Short, "dim", words);
    var icon = SiteIcon.View(visit.Url);
    icon.Margin = new(Look.Gap / 2, 0, Look.Gap, 0);
    DockPanel.SetDock(icon, Dock.Left);
    var row = new Plate { Height = 32, Corner = new(Look.Radius - 2), HoverColor = "hover", HorizontalContentAlignment = HorizontalAlignment.Stretch, Content = new DockPanel { Children = { icon, text } } };
    row.Click += (_, _) => OnPick(visit);
    return row;
  }

  /// The part that was typed stands out.
  private static void Write(TextBlock to, string text, string color, string[] words) {
    while (text != "") {
      var found = words.Select(word => (At: text.IndexOf(word, StringComparison.OrdinalIgnoreCase), word.Length)).Where(f => f.At >= 0).OrderBy(f => f.At).FirstOrDefault((At: text.Length, Length: 0));
      void Add(string part, bool isBold) {
        if (part == "") return;
        var run = new Run(part) { FontWeight = isBold ? FontWeights.Bold : FontWeights.Normal };
        run.SetResourceReference(TextElement.ForegroundProperty, isBold ? "text" : color);
        to.Inlines.Add(run);
      }
      Add(text[..found.At], false);
      Add(text.Substring(found.At, found.Length), true);
      text = text[(found.At + found.Length)..];
    }
  }

  /// Moves through the list, and past either end back to what was typed.
  public Visit? Step(int by) {
    var next = (chosen < 0 && by < 0 ? visits.Count : chosen) + by;
    chosen = next >= 0 && next < visits.Count ? next : -1;
    for (var i = 0; i < rows.Children.Count; i++) { var row = (Plate)rows.Children[i]; row.Rest = i == chosen ? "suggested" : ""; row.HoverColor = i == chosen ? "suggested" : "hover"; Refresh(row); }
    return chosen < 0 ? null : visits[chosen];
  }
  private static void Refresh(Plate row) { row.IsEnabled = false; row.IsEnabled = true; }
}

/// <summary>A question, over the browser's window.</summary>
sealed class Ask : Window {
  private Ask(Window owner, string title, string text, string yes, string? no, params Control[] fields) {
    Owner = owner;
    Title = "Simple Browser";
    WindowStyle = WindowStyle.None;
    AllowsTransparency = true;
    Background = Brushes.Transparent;
    ResizeMode = ResizeMode.NoResize;
    ShowInTaskbar = false;
    SizeToContent = SizeToContent.Height;
    Width = 400;
    WindowStartupLocation = WindowStartupLocation.CenterOwner;
    FontFamily = Look.Font;
    UseLayoutRounding = true;
    TextOptions.SetTextFormattingMode(this, TextFormattingMode.Display);
    var all = new StackPanel { Margin = new(20, 18, 20, 18) };
    var heading = Look.Text(title, 15, weight: FontWeights.SemiBold);
    heading.TextWrapping = TextWrapping.Wrap;
    all.Children.Add(heading);
    if (text != "") {
      var about = Look.Text(text, color: "dim");
      (about.TextWrapping, about.Margin) = (TextWrapping.Wrap, new(0, 6, 0, 0));
      all.Children.Add(new ScrollViewer { MaxHeight = 320, VerticalScrollBarVisibility = ScrollBarVisibility.Auto, Content = about, Focusable = false });
    }
    foreach (var field in fields) {
      field.With(ForegroundProperty, "text").With(BackgroundProperty, "field").With(BorderBrushProperty, "border");
      (field.Padding, field.Margin, field.FontSize) = (new(6, 5, 6, 5), new(0, 10, 0, 0), 13);
      if (field is TextBox box) box.With(TextBox.CaretBrushProperty, "text");
      if (field is PasswordBox password) password.With(PasswordBox.CaretBrushProperty, "text");
      if (field.Tag is string name) { System.Windows.Automation.AutomationProperties.SetName(field, name); var label = Look.Text(name, 12, "dim"); label.Margin = new(0, 10, 0, -6); all.Children.Add(label); }
      all.Children.Add(field);
    }
    var buttons = new StackPanel { Orientation = Orientation.Horizontal, HorizontalAlignment = HorizontalAlignment.Right, Margin = new(0, 18, 0, 0) };
    void Add(string name, bool answer) {
      var label = Look.Text(name, weight: answer ? FontWeights.SemiBold : null);
      (label.HorizontalAlignment, label.Margin) = (HorizontalAlignment.Center, new(16, 0, 16, 0));
      var button = new Plate { Height = 32, MinWidth = 88, Margin = new(Look.Gap, 0, 0, 0), Rest = answer ? "chosen" : "hover", TakesKeys = true, Content = label };
      button.Click += (_, _) => DialogResult = answer;
      buttons.Children.Add(button);
      if (answer && fields.Length == 0) Loaded += (_, _) => button.Focus();
    }
    Add(yes, true);
    if (no != null) Add(no, false);
    all.Children.Add(buttons);
    if (fields.Length > 0) Loaded += (_, _) => { fields[0].Focus(); (fields[0] as TextBox)?.SelectAll(); };
    PreviewKeyDown += (_, e) => {
      if (e.Key == Key.Escape) { DialogResult = false; e.Handled = true; }
      if (e.Key == Key.Enter && e.OriginalSource is not Plate) { DialogResult = true; e.Handled = true; }
    };
    Content = new Border { CornerRadius = new(10), BorderThickness = new(1), Margin = new(20), Child = all, Effect = new DropShadowEffect { BlurRadius = 20, ShadowDepth = 5, Direction = 270, Opacity = 0.4 } }
      .With(Border.BackgroundProperty, "front").With(Border.BorderBrushProperty, "border");
  }

  public static bool Yes(Window owner, string title, string text, string yes = "OK", string? no = "Cancel", params Control[] fields) => new Ask(owner, title, text, yes, no, fields).ShowDialog() == true;

  /// Nothing if it was cancelled.
  public static string? Text(Window owner, string title, string text, string start = "", string yes = "OK") {
    var field = new TextBox { Text = start };
    return Yes(owner, title, text, yes, "Cancel", field) ? field.Text : null;
  }
}
