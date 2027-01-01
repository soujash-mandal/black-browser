using System.Diagnostics;
using System.Text;

namespace SimpleBrowser;

/// <summary>The video download of one tab, or of one saved link: finds the qualities, then saves one of them with yt-dlp, a separate program.
/// It carries on when its tab is closed or shows another page.</summary>
sealed class VideoDownload {
  public enum Step { Idle, Looking, Choices, Saving, Finishing, Saved, Failed }
  /// What it is doing, and what belongs to that.
  public sealed record State(Step Step, VideoChoice? Choice = null, double Progress = 0, string File = "", long Size = 0, string Text = "", bool NeedsInstall = false);

  public const string Command = "winget install yt-dlp.yt-dlp; winget install Gyan.FFmpeg";
  private static readonly TimeSpan staysValid = TimeSpan.FromMinutes(10); // After some time, sites no longer accept the addresses that they gave
  private static readonly HashSet<VideoDownload> running = [];
  public static bool IsAnyRunning => running.Count > 0;

  public State Now {
    get;
    private set {
      field = value;
      if (IsRunning) running.Add(this); else running.Remove(this);
      Tell();
    }
  } = new(Step.Idle);
  public string TimeLeft { get; private set { if (field != value) { field = value; Tell(); } } } = ""; // Such as "2 min left"
  public VideoInfo? Info { get; private set; }
  public bool IsSeen { get; set; } = true; // If the panel has shown how it ended
  public Tab? Tab { get; set; }
  public string? Link { get; set; } // The saved link this is for, when it doesn't belong to a tab
  public Browser? Browser { get; set; }
  public Action OnChange { get; set; } = () => { }; // For the card that shows it
  private List<Candidate> pages = []; // The page and the frame with the player
  private Task<List<Candidate>> sources = Task.FromResult<List<Candidate>>([]); // Where the page loaded its video from
  private string? address; // The page that this is about
  private bool hasMoved; // If the tab shows another page by now
  private int turn; // Goes up with every start and stop, so what an earlier one still finds is left out
  private Job? job;

  private void Tell() { Browser?.ShowVideoTools(); OnChange(); }
  public bool IsRunning => Now.Step is Step.Saving or Step.Finishing;
  /// If the panel has nothing about an earlier page to show.
  public bool IsAboutThisPage => !hasMoved;

  // MARK: Steps

  /// Finds the qualities of the video that is on the page now.
  public async void Look() {
    if (IsRunning || (Collections.Shared.Link(Link)?.Link?.Address ?? Tab?.Url) is not { } page) return;
    StopJob();
    var turn = this.turn;
    if (Programs.Find("yt-dlp") == null || Programs.Find("ffmpeg") == null) {
      Now = new(Step.Failed, Text: "Saving videos needs two free programs, yt-dlp and ffmpeg. Run the command in Terminal, then try again.", NeedsInstall: true);
      return;
    }
    pages = [new(page)];
    if (Tab?.Video is { IsTop: false, Page: { } frame }) pages.Add(new(frame));
    sources = Tab == null ? Task.FromResult<List<Candidate>>([]) : Tab.VideoSources(); // Read now, as the tab may show another page by the time they are needed
    address = Place(Tab);
    hasMoved = false;
    Info = null;
    Now = new(Step.Looking);
    var (info, problem) = await LookUp();
    if (turn != this.turn) return;
    if (info == null) { Fail(problem); return; }
    Info = info;
    Now = new(Step.Choices);
  }

  public async void Save(VideoChoice choice) {
    if (Now.Step != Step.Choices || Info is not { } info) return;
    StopJob();
    var turn = this.turn;
    Now = new(Step.Saving, choice);
    if (DateTime.UtcNow - info.Date > staysValid) {
      var (fresh, why) = await LookUp();
      if (turn != this.turn) return;
      if (fresh?.ChoiceLike(choice) is not { } same) { Fail(fresh == null ? why : Problem.Other); return; }
      (info, choice, Info) = (fresh, same, fresh);
      Now = new(Step.Saving, choice);
    }
    var (file, problem) = await Fetch(choice, info, turn);
    if (turn != this.turn) return;
    if (file == null) { Fail(problem); return; }
    IsSeen = Tab != null && Browser?.IsShowing(this) == true;
    var size = new FileInfo(file) is { Exists: true } about ? about.Length : 0;
    if (Collections.Shared.Add(file, pages[0].Address, info.Title, Link).Link is { } link) _ = Pictures.Find(link, []);
    Now = new(Step.Saved, choice, File: file, Size: size);
    if (Tab == null) Browser?.ShowNote($"Saved {Path.GetFileName(file)}");
  }

  private void Fail(Problem problem) {
    IsSeen = Tab != null && Browser?.IsShowing(this) == true;
    Now = new(Step.Failed, Text: problem.Text(pages.FirstOrDefault()?.Address));
    if (Tab == null && Browser?.IsShowing(this) != true) Browser?.ShowNote(Now.Text);
  }

  /// Back to the qualities.
  public void Stop() {
    if (!IsRunning) return;
    StopJob();
    Now = new(Step.Choices);
  }

  public void ChooseAgain() { if (Info != null && (DateTime.UtcNow - Info.Date < staysValid || hasMoved)) Now = new(Step.Choices); else Look(); }

  private void StopJob() {
    turn++;
    TimeLeft = "";
    job?.Stop();
    job = null;
  }

  // MARK: The page

  /// Without the part after #, which stays on the same page. Not the address of a page that is still on its way.
  private static string? Place(Tab? tab) => tab?.Place?.GetComponents(UriComponents.HttpRequestUrl, UriFormat.UriEscaped);

  /// Call when the tab may show another page. Qualities that nobody has picked from are forgotten.
  public void Follow(Tab tab) {
    if (Now.Step == Step.Idle) return;
    hasMoved = Place(tab) != address;
    if (hasMoved && !IsRunning && IsSeen && (Browser?.IsShowing(this) != true || Now.Step is not (Step.Saved or Step.Failed))) Reset();
  }

  /// When the saved file was deleted, the page's video can be downloaded again.
  public void ForgetLostFile() { if (Now.Step == Step.Saved && !File.Exists(Now.File)) Reset(); }

  private void Reset() {
    StopJob();
    Info = null;
    Now = new(Step.Idle);
  }

  // MARK: Looking

  /// All are tried in turn until one works: the page, the frame with the player, then where the page loaded the video from.
  private async Task<(VideoInfo? Info, Problem Problem)> LookUp() {
    var turn = this.turn;
    var problems = new List<Problem>();
    bool IsOver() => turn != this.turn || problems.Count > 0 && problems[^1].IsFinal();
    async Task<VideoInfo?> Try(IEnumerable<Candidate> candidates) {
      foreach (var candidate in candidates.Where(candidate => Address.IsWeb(candidate.Address))) {
        if (IsOver()) return null;
        var (info, problem) = await AskAbout(candidate);
        if (info != null) return info;
        problems.Add(problem);
      }
      return null;
    }
    if (await Try(pages) is { } found) return (found, default);
    if (!IsOver() && await Try((await sources).Where(source => pages.All(page => page.Address != source.Address))) is { } other) return (other, default);
    return (null, problems.Count == 0 ? Problem.Other : problems.Min());
  }

  private async Task<(VideoInfo?, Problem)> AskAbout(Candidate candidate) {
    var run = job = new Job([.. Options(candidate), "--playlist-items", "1", "--dump-json", "--", candidate.Address.AbsoluteUri]);
    var line = "";
    var output = await run.Run(text => { if (IsError(text)) line = text; });
    if (output != null && VideoInfo.Read(output, candidate) is { } info) {
      if (info.IsLive) return (null, Problem.Live);
      if (info.Choices.Count > 0) return (info, default);
    }
    return (null, Explain(line, candidate, run));
  }

  private static bool IsError(string line) => line.StartsWith("ERROR: ") || line.Contains(": error: ") && line.StartsWith("yt-dlp");

  private static Problem Explain(string line, Candidate candidate, Job job) {
    if (line != "" && !job.IsStopped) Files.Log("Video download failed", line);
    var problem = Problems.Read(line);
    return problem == Problem.Outdated && candidate.Title != null ? Problem.Other : problem; // A new yt-dlp doesn't help with a plain file
  }

  private static IEnumerable<string> Options(Candidate candidate) {
    // The formats come sorted by this, the best one last. H.264 and AAC in MP4 play in every app.
    List<string> options = ["--ignore-config", "--no-playlist", "--encoding", "utf-8", "--format-sort", "vcodec:h264,lang,quality,res,fps,hdr:12,acodec:aac"];
    if (Programs.Find("ffmpeg") is { } ffmpeg) options.AddRange(["--ffmpeg-location", ffmpeg]);
    // yt-dlp needs deno or node to read YouTube's pages, but looks only for deno by itself.
    if (Programs.Find("deno") == null && Programs.Find("node") is { } node) options.AddRange(["--js-runtimes", "node:" + node]);
    foreach (var (name, value) in candidate.Headers.OrderBy(header => header.Key, StringComparer.Ordinal)) options.AddRange(["--add-headers", $"{name}:{value}"]);
    return options;
  }

  // MARK: Saving

  private async Task<(string? File, Problem Problem)> Fetch(VideoChoice choice, VideoInfo info, int turn) {
    const string known = "info.json"; // So that the site isn't asked again
    string[] kind = choice.IsSound ? ["--extract-audio", "--audio-format", "m4a"] : ["--merge-output-format", "mp4", "--remux-video", "mp4"];
    var run = job = new Job([.. Options(info.Candidate), "--format", choice.Format, .. kind,
      "--concurrent-fragments", "8", "--abort-on-unavailable-fragments", "--newline", "--progress", "--no-simulate",
      "--progress-template", "download:PROGRESS %(info.format_id)s %(progress._percent_str)s",
      "--progress-template", "postprocess:FINISHING", "--print", "after_move:FILE %(filepath)s",
      "--output", "video.%(ext)s", "--load-info-json", known], (known, info.Json));
    string? file = null;
    var problem = "";
    var done = new Dictionary<string, double>();
    var clock = new TimeLeft();
    try {
      await run.Run(line => {
        if (line.StartsWith("FILE ")) file = Path.GetFileName(line[5..].Trim());
        else if (IsError(line)) problem = line;
        if (turn != this.turn || !IsRunning) return;
        if (line.StartsWith("FINISHING")) { TimeLeft = ""; Now = new(Step.Finishing, choice, 1); }
        if (line.Split(' ', StringSplitOptions.RemoveEmptyEntries) is not ["PROGRESS", var part, var text] || !double.TryParse(text.TrimEnd('%'), System.Globalization.CultureInfo.InvariantCulture, out var percent)) return;
        done[part] = percent / 100;
        var now = choice.Progress(done);
        if (now >= 1) { TimeLeft = ""; Now = new(Step.Finishing, choice, 1); return; }
        if (Now.Step != Step.Saving) return;
        if ((int)(now * 100) > (int)(Now.Progress * 100)) Now = new(Step.Saving, choice, now); // Never back
        if (choice.Size is { } size) TimeLeft = clock.Update(now * size, size, Environment.TickCount64 / 1000.0);
      });
      if (turn != this.turn) return (null, Problem.Other);
      if (file == null) return (null, Explain(problem, info.Candidate, run));
      var place = Files.FreeName(choice.FileName(info.Title, Path.GetExtension(file)), VideoLibrary.FolderFor(pages[0].Address));
      var from = Path.Combine(run.Folder, file);
      await Task.Run(() => File.Move(from, place)); // The videos can be on another disk
      Files.MarkAsFromWeb(place);
      return (place, default);
    } catch (Exception error) when (error is IOException or UnauthorizedAccessException) {
      Files.Log("Video could not be moved to its folder", error);
      return (null, Problem.Other);
    } finally { run.RemoveFolder(); }
  }

  public static void StopAll() => Job.StopAll();

  /// <summary>One run of yt-dlp, in a private folder of its own.</summary>
  private sealed class Job(string[] arguments, (string Name, string Text)? file = null) {
    private static readonly List<Job> all = [];
    public string Folder { get; } = Path.Combine(Path.GetTempPath(), "simple-browser-" + Guid.NewGuid().ToString("N"));
    public bool IsStopped { get; private set; }
    private Process? process;

    /// Hands over every line, and returns what looks like an answer in JSON.
    public async Task<string?> Run(Action<string> onLine) {
      if (IsStopped || Programs.Find("yt-dlp") is not { } program) return null;
      var start = new ProcessStartInfo(program, arguments) {
        WorkingDirectory = Folder, CreateNoWindow = true, UseShellExecute = false, RedirectStandardInput = true, RedirectStandardOutput = true, RedirectStandardError = true,
        StandardOutputEncoding = Encoding.UTF8, StandardErrorEncoding = Encoding.UTF8,
      };
      start.Environment["PATH"] = string.Join(';', Programs.Folders); // As it is now. The app's own may be from before the programs were installed
      start.Environment["PYTHONUNBUFFERED"] = "1";
      start.Environment["PYTHONUTF8"] = "1";
      all.Add(this);
      try {
        Directory.CreateDirectory(Folder);
        if (file is { } given) await File.WriteAllTextAsync(Path.Combine(Folder, given.Name), given.Text);
        if (IsStopped) return null;
        process = Process.Start(start)!;
        process.StandardInput.Close();
        string? answer = null;
        async Task Read(StreamReader from, bool hasAnswer) {
          while (await from.ReadLineAsync() is { } line) if (hasAnswer && line.StartsWith('{')) answer ??= line; else if (line != "") onLine(line);
        }
        await Task.WhenAll(Read(process.StandardOutput, true), Read(process.StandardError, false));
        await process.WaitForExitAsync();
        return answer;
      } catch (Exception error) when (error is System.ComponentModel.Win32Exception or IOException or UnauthorizedAccessException or InvalidOperationException) {
        onLine($"ERROR: {error.Message}");
        return null;
      } finally {
        all.Remove(this);
        if (file == null || IsStopped) RemoveFolder(); // A finished video stays until it was moved to its folder
      }
    }

    /// With ffmpeg, if that is at work.
    public void Stop() {
      IsStopped = true;
      try { process?.Kill(entireProcessTree: true); } catch (Exception error) when (error is InvalidOperationException or System.ComponentModel.Win32Exception or AggregateException or NotSupportedException) { }
    }

    public void RemoveFolder() => Files.Delete(Folder);

    /// For when the app quits.
    public static void StopAll() {
      foreach (var job in all.ToList()) {
        job.Stop();
        try { job.process?.WaitForExit(2000); } catch (InvalidOperationException) { }
        job.RemoveFolder();
      }
    }
  }
}

/// <summary>Finds other programs, also those installed while the app is open.</summary>
static class Programs {
  public static IEnumerable<string> Folders {
    get {
      string Of(Environment.SpecialFolder folder, string path) => Path.Combine(Environment.GetFolderPath(folder), path);
      IEnumerable<string> own = [
        AppContext.BaseDirectory,
        Of(Environment.SpecialFolder.LocalApplicationData, @"Microsoft\WinGet\Links"), Of(Environment.SpecialFolder.ProgramFiles, @"WinGet\Links"),
        Of(Environment.SpecialFolder.UserProfile, @"scoop\shims"), Of(Environment.SpecialFolder.CommonApplicationData, @"chocolatey\bin")];
      var set = new[] { EnvironmentVariableTarget.User, EnvironmentVariableTarget.Machine, EnvironmentVariableTarget.Process }
        .SelectMany(target => (Environment.GetEnvironmentVariable("PATH", target) ?? "").Split(';', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries));
      return own.Concat(set.Select(Environment.ExpandEnvironmentVariables)).Distinct(StringComparer.OrdinalIgnoreCase).Where(Path.IsPathFullyQualified);
    }
  }
  public static string? Find(string program) => Folders.Select(folder => Path.Combine(folder, program + ".exe")).FirstOrDefault(File.Exists);
}
