using System.Diagnostics;
using System.IO.Pipes;
using System.Windows;
using System.Windows.Threading;

namespace SimpleBrowser;

sealed class App : Application {
  public static App Now => (App)Current;
  private static readonly string name = "SimpleBrowser-" + Collections.Mark(System.Text.Encoding.UTF8.GetBytes(Files.Folder.ToLowerInvariant())); // One app for each folder of data
  private readonly List<Browser> browsers = []; // One for each window
  public IReadOnlyList<Browser> Browsers => browsers;

  [STAThread] static void Main(string[] arguments) {
    if (arguments is ["--after", var number] && int.TryParse(number, out var old)) try { Process.GetProcessById(old).WaitForExit(15_000); } catch (ArgumentException) { } // The app from before an update
    using var only = new Mutex(true, name, out var isFirst);
    if (!isFirst) { AskOther(); return; }
    var app = new App();
    app.Startup += (_, _) => app.Start();
    app.Exit += (_, _) => app.Finish();
    app.SessionEnding += (_, _) => app.Finish();
    app.Run();
  }

  /// The app is open already, so that one opens a window.
  private static void AskOther() {
    try { using var pipe = new NamedPipeClientStream(".", name, PipeDirection.Out, PipeOptions.CurrentUserOnly); pipe.Connect(3000); pipe.WriteByte(1); } catch (Exception error) when (error is IOException or TimeoutException or UnauthorizedAccessException) { }
  }

  private async void Listen() {
    while (true) {
      try {
        using var pipe = new NamedPipeServerStream(name, PipeDirection.In, 1, PipeTransmissionMode.Byte, PipeOptions.Asynchronous | PipeOptions.CurrentUserOnly);
        await pipe.WaitForConnectionAsync();
        if (await pipe.ReadAsync(new byte[1]) == 1) NewWindow(null);
      } catch (Exception error) when (error is IOException or UnauthorizedAccessException or NotSupportedException or PlatformNotSupportedException) { Files.Log("The app can't hear others", error); await Task.Delay(5000); }
    }
  }

  private void Start() {
    ShutdownMode = ShutdownMode.OnLastWindowClose;
    Resources.MergedDictionaries.Add(new() { Source = new("pack://application:,,,/Simple Browser;component/App/Theme.xaml") });
    Theme.Use();
    Theme.Follow();
    DispatcherUnhandledException += (_, e) => { Files.Log("Something went wrong", e.Exception); Files.Write(Files.In("last-error.txt"), System.Text.Encoding.UTF8.GetBytes(e.Exception.ToString())); e.Handled = true; };

    VideoLibrary.IsArriving = Download.IsArriving;
    Collections.Shared.Trash = Trash.Put;
    Collections.Shared.OnDelete = CardDownloads.Drop;
    History.Shared.OnForget = SiteIcon.Forget;
    var saving = new DispatcherTimer { Interval = TimeSpan.FromSeconds(1) };
    saving.Tick += (_, _) => { saving.Stop(); History.Shared.SaveNow(); };
    History.Shared.OnDirty = saving.Start;
    OwnPages.Listen();
    Trash.Tidy();
    Update.Tidy();

    var saved = SavedWindow.Take();
    if (saved.Count == 0) NewWindow(null);
    for (var i = 0; i < saved.Count; i++) NewWindow(null).Restore(saved[i], isFront: i == saved.Count - 1);
    Listen();
  }

  private bool isFinished;
  private void Finish() {
    if (isFinished) return;
    isFinished = true;
    History.Shared.SaveNow(wait: true);
    SiteIcon.Finish();
    VideoDownload.StopAll();
    Trash.Finish();
  }

  /// A little below and to the right of the current window, so both can be seen.
  public Browser NewWindow(Browser? from) {
    var browser = new Browser(from);
    browser.Closed += (_, _) => browsers.Remove(browser);
    browsers.Add(browser);
    browser.Activate();
    return browser;
  }

  public void Quit() { foreach (var browser in browsers.ToList()) browser.Close(); }

  public void ClearHistory(Browser browser) {
    if (!Ask.Yes(browser, "Clear all history?", "This can't be undone. Saved videos stay, but start from the beginning again. Cookies stay too, so you stay signed in to sites.", "Clear History")) return;
    History.Shared.RemoveAll();
    Settings.Shared.Forget();
    VideoLibrary.TellChanged();
  }

  public void ShowAbout(Browser browser) => Ask.Yes(browser, "Simple Browser", $"Version {Update.Running}\n\nThe web engine is Microsoft Edge WebView2, which is part of Windows. Ads are found with EasyList and HaGeZi’s Pop-Up Ads list.\n\n{Embedded.Text("licence.txt")}", no: null);

  public void UpdateApp(Browser browser) {
    if (Update.Restart(browsers)) Quit(); else browser.ShowNote("Couldn't update. Quit the app and open it again.");
  }
}
