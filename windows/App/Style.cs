using System.Windows;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Shapes;
using Path = System.Windows.Shapes.Path;
using Microsoft.Win32;

namespace SimpleBrowser;

/// <summary>Light or dark, for the whole app. Web pages are told too, and those that have both follow.</summary>
static class Theme {
  public static readonly (string Id, string Title)[] All = [("windows", "Same as Windows"), ("light", "Light"), ("dark", "Dark")];
  public static event Action? Changed;

  public static string Chosen {
    get => Settings.Shared.Theme;
    set { Settings.Shared.Theme = value; Use(); }
  }

  public static bool IsDark => Chosen switch {
    "light" => false, "dark" => true,
    _ => Registry.GetValue(@"HKEY_CURRENT_USER\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize", "AppsUseLightTheme", 1) is 0,
  };

  public static void Use() {
    Look.Paint(IsDark);
    Changed?.Invoke();
  }

  /// Follows the setting of Windows while the app is open.
  public static void Follow() => SystemEvents.UserPreferenceChanged += (_, change) => {
    if (change.Category == UserPreferenceCategory.General) Application.Current?.Dispatcher.BeginInvoke(() => { if (Chosen == "windows") Use(); });
  };
}

/// <summary>Sizes and colours. They are those of the Mac app.</summary>
static class Look {
  public const double Gap = 8; // Every margin, and every space between controls
  public const double Tight = 2; // Between buttons that belong together
  public const double Control = 28;
  public const double Radius = 8;
  public const double StripHeight = 40;
  public const double RowHeight = Control + 2 * Gap;
  public static readonly FontFamily Font = new("Segoe UI");

  // Each colour is for dark, then for light.
  private static readonly (string Name, string Dark, string Light)[] colors = [
    ("strip", "#171717", "#e4e4e6"), // Behind the tabs
    ("front", "#2e2e2e", "#fbfbfc"), // The selected tab and the address row, so they read as one piece. Also what comes over a page
    ("field", "#171717", "#ebebed"), // The address
    ("ground", "#171717", "#ffffff"), // An empty tab, and what is behind a web page
    ("raised", "#2e2e2e", "#ebebed"), // What stands out on that
    ("text", "#ededed", "#1f1f21"),
    ("dim", "#9e9e9e", "#616165"),
    ("faint", "#666666", "#a5a5a8"), // What can't be used now
    ("border", "#4d4d4d", "#d3d3d6"),
    ("under", "#00000000", "#d3d3d6"), // Below the address row. In dark, that stands out by itself
    ("hover", "#14ffffff", "#0f000000"), // Under the mouse
    ("chosen", "#24ffffff", "#14000000"),
    ("suggested", "#29ffffff", "#14000000"), // The suggestion that the keyboard is at
    ("buttonHover", "#1affffff", "#0f000000"),
    ("buttonPressed", "#33ffffff", "#24000000"),
    ("edge", "#80ffffff", "#80000000"), // Around what the keyboard is at
    ("track", "#26ffffff", "#26000000"), // Of a progress line
    ("fill", "#d9ffffff", "#bf000000"),
    ("logoTop", "#ffffff", "#4a4a50"),
    ("logoBottom", "#e2e2e7", "#232326"),
    ("blue", "#2f7cf6", "#2f7cf6"), // As in the logo
    ("green", "#32d74b", "#28a745"),
    ("orange", "#ff9f0a", "#e8820c"),
    ("red", "#c42b1c", "#c42b1c"), // The close button of Windows
  ];

  public static Color Color(string name) => ((SolidColorBrush)Application.Current.Resources[name]).Color;

  public static void Paint(bool dark) {
    foreach (var (name, night, day) in colors) {
      var brush = new SolidColorBrush((Color)ColorConverter.ConvertFromString(dark ? night : day));
      brush.Freeze();
      Application.Current.Resources[name] = brush;
    }
    var logo = new LinearGradientBrush(Color("logoTop"), Color("logoBottom"), 90);
    logo.Freeze();
    Application.Current.Resources["logo"] = logo;
  }

  /// A colour that changes with the theme.
  public static T With<T>(this T view, DependencyProperty property, string color) where T : FrameworkElement {
    view.SetResourceReference(property, color);
    return view;
  }

  public static TextBlock Text(string text = "", double size = 13, string color = "text", FontWeight? weight = null) => new TextBlock {
    Text = text, FontSize = size, FontWeight = weight ?? FontWeights.Normal, TextTrimming = TextTrimming.CharacterEllipsis, VerticalAlignment = VerticalAlignment.Center,
  }.With(TextBlock.ForegroundProperty, color);

  // MARK: The logo

  /// The line of the S, from the right edge to the left one. `bend` is the radius of its two curves.
  public static Geometry LogoLine(double middle, double bend, double reach) {
    var line = new StreamGeometry();
    using (var pen = line.Open()) {
      var curve = new Size(bend, bend);
      pen.BeginFigure(new(middle + reach, middle - 2 * bend), false, false);
      pen.LineTo(new(middle - bend, middle - 2 * bend), true, true);
      pen.ArcTo(new(middle - bend, middle), curve, 0, true, SweepDirection.Counterclockwise, true, true);
      pen.LineTo(new(middle + bend, middle), true, true);
      pen.ArcTo(new(middle + bend, middle + 2 * bend), curve, 0, true, SweepDirection.Clockwise, true, true);
      pen.LineTo(new(middle - reach, middle + 2 * bend), true, true);
    }
    line.Freeze();
    return line;
  }

  /// Small, for a tab without a page. The S is really cut out, so the tab shows through.
  public static FrameworkElement SmallLogo() {
    var cut = LogoLine(8, 1.65, 9).GetWidenedPathGeometry(new Pen(Brushes.Black, 2.1));
    var shape = Geometry.Combine(new EllipseGeometry(new Point(8, 8), 8, 8), cut, GeometryCombineMode.Exclude, null);
    shape.Freeze();
    return new Path { Data = shape, Width = 16, Height = 16 }.With(Shape.FillProperty, "logo");
  }
}

/// <summary>The app's symbols. See icons.txt.</summary>
static class Icons {
  private static readonly Dictionary<string, Geometry> all = Embedded.Text("icons.txt").Split('\n', StringSplitOptions.RemoveEmptyEntries).ToDictionary(line => line[..line.IndexOf(' ')], line => {
    var shape = Geometry.Parse(line[line.IndexOf(' ')..]);
    shape.Freeze();
    return shape;
  });

  /// `size` is that of the 24 by 24 grid it is drawn on.
  public static Viewbox Make(string name, double size = 16, string color = "text", bool filled = false, double weight = 2) {
    var shape = new Path { Data = all[name], StrokeThickness = weight, StrokeStartLineCap = PenLineCap.Round, StrokeEndLineCap = PenLineCap.Round, StrokeLineJoin = PenLineJoin.Round }.With(Shape.StrokeProperty, color);
    if (filled) shape.With(Shape.FillProperty, color);
    return new() { Width = size, Height = size, IsHitTestVisible = false, Child = new Canvas { Width = 24, Height = 24, Children = { shape } } };
  }

  /// Changes the colour of one that is there.
  public static void Color(FrameworkElement? icon, string color) {
    if (icon is not Viewbox { Child: Canvas { Children: [Path shape] } }) return;
    shape.With(Shape.StrokeProperty, color);
    if (shape.Fill != null) shape.With(Shape.FillProperty, color);
  }
}

/// <summary>Files that are part of the app.</summary>
static class Embedded {
  public static byte[]? Data(string name) {
    using var stream = typeof(Embedded).Assembly.GetManifestResourceStream(name);
    if (stream == null) return null;
    var data = new byte[stream.Length];
    stream.ReadExactly(data);
    return data;
  }
  public static string Text(string name) => System.Text.Encoding.UTF8.GetString(Data(name)!).TrimStart('\ufeff').Replace("\r", "");
}

/// <summary>Lights up under the mouse, and has a line around it when the keyboard is at it.</summary>
class Plate : ButtonBase {
  private static readonly ControlTemplate template = MakeTemplate();
  private readonly Border plate = new() { CornerRadius = new(Look.Radius), BorderThickness = new(1) };

  /// The plate, and the content over it.
  private static ControlTemplate MakeTemplate() {
    var back = new FrameworkElementFactory(typeof(Decorator), "Back");
    var content = new FrameworkElementFactory(typeof(ContentPresenter));
    content.SetValue(ContentPresenter.ContentProperty, new TemplateBindingExtension(ContentProperty));
    var all = new FrameworkElementFactory(typeof(Grid));
    all.AppendChild(back);
    all.AppendChild(content);
    return new(typeof(Plate)) { VisualTree = all };
  }

  public override void OnApplyTemplate() {
    base.OnApplyTemplate();
    if (plate.Parent is Decorator old) old.Child = null;
    ((Decorator)GetTemplateChild("Back")).Child = plate;
  }
  public string Rest { get; set; } = "";
  public string HoverColor { get; set; } = "buttonHover";
  public string PressedColor { get; set; } = "buttonPressed";
  public Thickness Around { set => plate.Margin = value; } // What can be clicked, but doesn't light up
  public CornerRadius Corner { set => plate.CornerRadius = value; }
  /// A click with the mouse leaves the keyboard where it is.
  public bool TakesKeys { init { Focusable = value; } }

  public Plate() {
    FocusVisualStyle = null;
    Focusable = false;
    Background = Brushes.Transparent;
    Template = template;
    SnapsToDevicePixels = true;
    System.Windows.Shell.WindowChrome.SetIsHitTestVisibleInChrome(this, true);
    IsEnabledChanged += (_, _) => Show();
  }

  protected virtual void Show() {
    var color = !IsEnabled ? Rest : IsPressed ? PressedColor : IsMouseOver ? HoverColor : IsKeyboardFocused && Rest == "" ? HoverColor : Rest;
    if (color == "") plate.ClearValue(Border.BackgroundProperty); else plate.With(Border.BackgroundProperty, color);
    if (IsKeyboardFocused) plate.With(Border.BorderBrushProperty, "edge"); else plate.ClearValue(Border.BorderBrushProperty);
  }

  protected override void OnPropertyChanged(DependencyPropertyChangedEventArgs e) {
    base.OnPropertyChanged(e);
    if (plate != null && (e.Property == IsMouseOverProperty || e.Property == IsPressedProperty || e.Property == IsKeyboardFocusedProperty)) Show();
  }

  protected override void OnKeyDown(KeyEventArgs e) {
    base.OnKeyDown(e);
    if (e.Key == Key.Enter && !e.Handled) { OnClick(); e.Handled = true; }
  }

  protected override void OnRender(DrawingContext context) => context.DrawRectangle(Brushes.Transparent, null, new(RenderSize));
}

/// <summary>A small button with one symbol.</summary>
class IconButton : Plate {
  private string name;
  private readonly double size;
  private bool filled;
  public string Color { get; set { field = value; Draw(); } } = "text";

  public IconButton(string icon, string label, Action run, double size = 16) {
    (name, this.size) = (icon, size);
    Width = Height = Look.Control;
    Label(label);
    Draw();
    Click += (_, _) => run();
  }

  public void Label(string label) {
    if (ToolTip as string == label) return;
    ToolTip = label;
    System.Windows.Automation.AutomationProperties.SetName(this, label);
  }

  public void Set(string icon, bool filled = false) {
    if (icon == name && filled == this.filled) return;
    (name, this.filled) = (icon, filled);
    Draw();
  }

  /// For a button that something else watches the mouse for.
  public bool LooksPressed { get => IsPressed; set => IsPressed = value; }

  protected virtual void Draw() {
    var icon = Icons.Make(name, size, IsEnabled ? Color : "faint", filled);
    icon.HorizontalAlignment = HorizontalAlignment.Center;
    icon.VerticalAlignment = VerticalAlignment.Center;
    Content = icon;
  }

  protected override void Show() {
    base.Show();
    if (Content is FrameworkElement icon) Icons.Color(icon, IsEnabled ? Color : "faint");
  }
}
