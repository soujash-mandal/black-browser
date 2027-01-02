import AppKit
import VideoToolbox
import WebKit

/// What is saved when someone downloads a video.
enum VideoQuality: String, CaseIterable {
  case ask, best, hd, sound

  static var chosen: VideoQuality {
    get { UserDefaults.standard.string(forKey: "videoQuality").flatMap(VideoQuality.init) ?? .ask }
    set { UserDefaults.standard.set(newValue.rawValue, forKey: "videoQuality") }
  }

  var title: String {
    switch self {
    case .ask: "Ask"
    case .best: "Best for Mac"
    case .hd: "1080p"
    case .sound: "Sound Only"
    }
  }
}

/// The video download of one tab, or of one saved link: finds the qualities, then saves one of them with yt-dlp, a separate program.
/// It carries on when its tab is closed or shows another page.
@MainActor final class VideoDownload {
  /// One address to try. Those of the video itself, and not of a page, need the headers that the page would send.
  struct Candidate: Sendable {
    let address: URL
    var headers: [String: String] = [:]
    var title: String?
  }

  enum State {
    case idle, looking, choices
    case saving(VideoChoice, Double) // From 0 to 1
    case finishing(VideoChoice)
    case saved(URL, Int)
    case failed(String, needsInstall: Bool)
  }

  static let programs = ["yt-dlp", "ffmpeg"]
  static let command = "brew install " + programs.joined(separator: " ")
  static var places = ["/opt/homebrew/bin", "/usr/local/bin", NSHomeDirectory() + "/.local/bin"]
  private static let staysValid: TimeInterval = 600 // After some time, sites no longer accept the addresses that they gave

  private(set) var state = State.idle {
    didSet {
      if isRunning { VideoDownload.running.insert(ObjectIdentifier(self)) } else { VideoDownload.running.remove(ObjectIdentifier(self)) }
      browser?.showVideoTools()
      onChange()
    }
  }
  var onChange: () -> Void = {} // For the card that shows it
  private static var running: Set<ObjectIdentifier> = []
  static var isAnyRunning: Bool { !running.isEmpty }
  private(set) var timeLeft = "" { didSet { if timeLeft != oldValue { browser?.showVideoTools(); onChange() } } } // Such as "2 min left"
  private(set) var info: VideoInfo?
  var isSeen = true // If the panel has shown how it ended
  weak var tab: Tab?
  var link: String? // The saved link this is for, when it doesn't belong to a tab
  weak var browser: Browser?
  private var pages: [Candidate] = [] // The page and the frame with the player
  private var sources = Task<[Candidate], Never> { [] } // Where the page loaded its video from
  private var address: URL? // The page that this is about
  private var hasMoved = false // If the tab shows another page by now
  private var turn = 0 // Goes up with every start and stop, so what an earlier one still finds is left out
  private var job: Job?
  private(set) var picks = false // If the quality from the settings is saved as soon as it is found

  static func find(_ program: String) -> String? {
    places.map { "\($0)/\(program)" }.first { FileManager.default.isExecutableFile(atPath: $0) }
  }

  static func isWeb(_ url: URL?) -> Bool { ["http", "https"].contains(url?.scheme?.lowercased()) }

  static func stopAll() { Job.stopAll(); VideoRepair.stop() }

  var isRunning: Bool {
    switch state {
    case .saving, .finishing: true
    default: false
    }
  }

  /// If the panel has nothing about an earlier page to show.
  var isAboutThisPage: Bool { !hasMoved }

  // MARK: Steps

  /// Finds the qualities of the video that is on the page now. With `picks`, it saves the one from the settings without asking, if there is one.
  func look(picks: Bool = false) {
    let saved = link.flatMap(Collections.shared.link)?.link?.address
    guard !isRunning, let page = saved ?? tab?.page.url else { return }
    stopJob()
    let turn = turn
    self.picks = picks && VideoQuality.chosen != .ask
    guard VideoDownload.programs.allSatisfy({ VideoDownload.find($0) != nil }) else {
      return state = .failed("Saving videos needs two free programs, yt-dlp and ffmpeg. Run the command in Terminal, then try again.", needsInstall: true)
    }
    let frame = tab?.video.flatMap { $0.frame.isMainFrame ? nil : $0.frame.request.url }
    pages = [page, frame].compactMap { $0 }.map { Candidate(address: $0) }
    sources = Task { [tab] in if let tab { await Media.sources(in: tab) } else { [] } } // Read now, as the tab may show another page by the time they are needed
    address = tab.flatMap(VideoDownload.place)
    hasMoved = false
    info = nil
    state = .looking
    Task {
      let found = await lookUp()
      guard turn == self.turn else { return }
      switch found {
      case .success(let info):
        self.info = info
        state = .choices
        if self.picks, let choice = pick(from: info) { save(choice, isPicked: true) }
      case .failure(let problem): fail(problem)
      }
    }
  }

  /// Nothing if that one is on this Mac already, so the list shows instead.
  private func pick(from info: VideoInfo) -> VideoChoice? {
    guard let choice = info.choice(for: .chosen) else { return nil }
    let item = link.map(Collections.shared.link) ?? pages.first.flatMap { Collections.shared.item(for: $0.address) }
    return item?.video.map(choice.isQuality) == true ? nil : choice
  }

  func save(_ choice: VideoChoice, isPicked: Bool = false) {
    guard case .choices = state, let info else { return }
    picks = isPicked
    stopJob()
    let turn = turn
    state = .saving(choice, 0)
    Task {
      var info = info, choice = choice
      if -info.date.timeIntervalSinceNow > VideoDownload.staysValid {
        let found = await lookUp()
        guard turn == self.turn else { return }
        guard case .success(let new) = found, let same = new.choice(like: choice) else {
          if case .failure(let problem) = found { fail(problem) } else { fail(.other) }
          return
        }
        (info, choice) = (new, same)
        self.info = new
      }
      let ended = await fetch(choice, of: info, turn)
      guard turn == self.turn else { return }
      switch ended {
      case .success(let file):
        let size = (try? FileManager.default.attributesOfItem(atPath: file.path)[.size] as? Int) ?? 0
        isSeen = tab != nil && browser?.isShowing(self) == true
        Collections.shared.add(file, from: pages.first?.address, title: info.title, link: link)
        state = .saved(file, size)
        if tab == nil { browser?.showNote("Saved \(file.lastPathComponent)") }
      case .failure(let problem): fail(problem)
      }
    }
  }

  private func fail(_ problem: Problem) {
    isSeen = tab != nil && browser?.isShowing(self) == true
    let text = problem.text(for: pages.first?.address)
    state = .failed(text, needsInstall: false)
    if tab == nil, browser?.isShowing(self) != true { browser?.showNote(text) }
  }

  /// Back to the qualities.
  func stop() {
    guard isRunning else { return }
    stopJob()
    state = .choices
  }

  func chooseAgain() {
    if let info, -info.date.timeIntervalSinceNow < VideoDownload.staysValid || hasMoved { state = .choices } else { look() }
  }

  private func stopJob() {
    turn += 1
    timeLeft = ""
    job?.stop()
    job = nil
  }

  // MARK: The page

  /// Without the part after #, which stays on the same page. Not the address of a page that is still on its way.
  private static func place(of tab: Tab) -> URL? {
    guard let url = tab.page.backForwardList.currentItem?.url, var parts = URLComponents(url: url, resolvingAgainstBaseURL: true) else { return nil }
    parts.fragment = nil
    return parts.url
  }

  /// Call when the tab may show another page. Qualities that nobody has picked from are forgotten.
  func follow(_ tab: Tab) {
    if case .idle = state { return }
    hasMoved = VideoDownload.place(of: tab) != address
    if case .looking = state, picks { return } // It is as good as started
    if hasMoved, !isRunning, isSeen, browser?.isShowing(self) != true || !hasEnded { reset() }
  }

  /// When the saved file was deleted, the page's video can be downloaded again.
  func forgetLostFile() { if case .saved(let file, _) = state, !FileManager.default.fileExists(atPath: file.path) { reset() } }

  private var hasEnded: Bool {
    switch state {
    case .saved, .failed: true
    default: false
    }
  }

  private func reset() {
    stopJob()
    info = nil
    state = .idle
  }

  // MARK: Looking

  /// All are tried in turn until one works: the page, the frame with the player, then where the page loaded the video from.
  private func lookUp() async -> Result<VideoInfo, Problem> {
    let turn = turn
    var problems: [Problem] = []
    func tryEach(_ candidates: [Candidate]) async -> VideoInfo? {
      for candidate in candidates where VideoDownload.isWeb(candidate.address) {
        if turn != self.turn || problems.last?.isFinal == true { return nil }
        switch await ask(about: candidate) {
        case .success(let info): return info
        case .failure(let problem): problems.append(problem)
        }
      }
      return nil
    }
    if let found = await tryEach(pages) { return .success(found) }
    if turn == self.turn, problems.last?.isFinal != true {
      let known = pages.map(\.address)
      if let found = await tryEach(await sources.value.filter { !known.contains($0.address) }) { return .success(found) }
    }
    return .failure(Problem.allCases.first(where: problems.contains) ?? .other)
  }

  private func ask(about candidate: Candidate) async -> Result<VideoInfo, Problem> {
    let job = Job(options(for: candidate) + ["--playlist-items", "1", "--dump-json", "--", candidate.address.absoluteString])
    self.job = job
    var problem = ""
    let output = await job.run { line in if VideoDownload.isError(line) { problem = line } }
    if let output, let info = VideoInfo(output, candidate) {
      if info.isLive { return .failure(.live) }
      if !info.choices.isEmpty { return .success(info) }
    }
    return .failure(explain(problem, candidate, job))
  }

  private static func isError(_ line: String) -> Bool { line.hasPrefix("ERROR: ") || line.hasPrefix("yt-dlp: error: ") }

  private func explain(_ line: String, _ candidate: Candidate, _ job: Job) -> Problem {
    if !line.isEmpty, !job.isStopped { NSLog("Video download failed: %@", line) }
    let problem = Problem(line)
    return problem == .outdated && candidate.title != nil ? .other : problem // A new yt-dlp doesn't help with a plain file
  }

  private func options(for candidate: Candidate) -> [String] {
    // yt-dlp needs deno or node to read YouTube's pages, but looks only for deno by itself.
    let node = VideoDownload.find("deno") == nil ? VideoDownload.find("node") : nil
    // The formats come sorted by this, the best one last. H.264 and AAC in MP4 play in every Mac app.
    return ["--ignore-config", "--no-playlist", "--format-sort", "vcodec:h264,lang,quality,res,fps,hdr:12,acodec:aac"]
      + (node.map { ["--js-runtimes", "node:\($0)"] } ?? [])
      + candidate.headers.sorted { $0.key < $1.key }.flatMap { ["--add-headers", "\($0.key):\($0.value)"] }
  }

  // MARK: Saving

  private func fetch(_ choice: VideoChoice, of info: VideoInfo, _ turn: Int) async -> Result<URL, Problem> {
    let known = "info.json" // So that the site isn't asked again
    let kind = choice.isSound ? ["--extract-audio", "--audio-format", "m4a"] : ["--merge-output-format", "mp4", "--remux-video", "mp4"]
    let job = Job(options(for: info.candidate) + ["--format", choice.format] + kind + [
      "--concurrent-fragments", "8", "--abort-on-unavailable-fragments", "--newline", "--progress", "--no-simulate",
      "--progress-template", "download:PROGRESS %(info.format_id)s %(progress._percent_str)s",
      "--progress-template", "postprocess:FINISHING", "--print", "after_move:FILE %(filepath)s",
      "--output", "video.%(ext)s", "--load-info-json", known,
    ], files: [known: info.json])
    self.job = job
    defer { job.removeFolder() }
    var file: String?, problem = "", done: [String: Double] = [:], clock = TimeLeft()
    _ = await job.run { [weak self] line in
      if line.hasPrefix("FILE ") { file = (String(line.dropFirst(5)) as NSString).lastPathComponent }
      else if VideoDownload.isError(line) { problem = line }
      guard let self, turn == self.turn, isRunning else { return }
      if line.hasPrefix("FINISHING") { state = .finishing(choice); timeLeft = "" }
      let words = line.split(separator: " ")
      if words.count == 3, words[0] == "PROGRESS", let percent = Double(words[2].dropLast()) {
        done[String(words[1])] = percent / 100
        let now = choice.progress(done)
        if now >= 1 { state = .finishing(choice); timeLeft = ""; return }
        else if case .saving(_, let before) = state, Int(now * 100) > Int(before * 100) { state = .saving(choice, now) } // Never back
        if let size = choice.size, case .saving = state { timeLeft = clock.update(now * Double(size), of: Double(size), at: ProcessInfo.processInfo.systemUptime) }
      }
    }
    guard turn == self.turn else { return .failure(.other) }
    guard let file else { return .failure(explain(problem, info.candidate, job)) }
    await VideoRepair.check(job.folder.appendingPathComponent(file), seconds: info.seconds)
    guard turn == self.turn else { return .failure(.other) }
    do {
      var url = Download.freeName(for: choice.fileName(info.title, (file as NSString).pathExtension), in: try VideoLibrary.folder(for: pages.first?.address))
      try FileManager.default.moveItem(at: job.folder.appendingPathComponent(file), to: url)
      Download.markAsFromWeb(&url)
      return .success(url)
    } catch {
      NSLog("Video could not be moved to its folder: %@", "\(error)")
      return .failure(.other)
    }
  }

  // MARK: Problems

  /// Why a video could not be saved, from the last line of yt-dlp. When there are several reasons, the first here is shown.
  enum Problem: CaseIterable, Error {
    case protected, live, robot, hidden, country, account, ffmpeg, outdated, offline, other

    func text(for page: URL?) -> String {
      switch self {
      case .protected: return "This video is copy-protected, so it can't be saved."
      case .live: return "Live videos can't be saved."
      case .robot:
        let host = page?.host?.lowercased() ?? ""
        let site = host == "youtu.be" || host == "youtube.com" || host.hasSuffix(".youtube.com") ? "YouTube" : "This site"
        return "\(site) thinks this connection is a robot. If you use a VPN or Cloudflare WARP, turn it off and try again."
      case .hidden: return "This video is private."
      case .country: return "This video is blocked in your country."
      case .account: return "This video needs a membership or a sign-in."
      case .ffmpeg: return "ffmpeg is missing. Run this in Terminal: brew install ffmpeg"
      case .outdated: return "yt-dlp may be too old for this site. Run this in Terminal: brew upgrade yt-dlp"
      case .offline: return "Couldn't reach the site. Check your connection."
      case .other: return "Couldn't save this video."
      }
    }

    private static let words: [(Problem, String)] = [ // The first that fits counts
      (.robot, #"not a bot|not a robot|anti-bot|captcha|HTTP Error 429|too many requests|rate-limited"#),
      (.hidden, #"\bprivate\b"#),
      (.protected, #"\bDRM\b"#),
      (.country, #"your (country|location|region)\b|geo.?restrict"#),
      (.account, #"\bsign in\b|\blog(ged)?[ -]?in\b|--cookies|members.only|channel's members|registered users|subscribers|requires payment|\bpremium\b|HTTP Error 401"#),
      (.ffmpeg, #"ffmpeg.*not (found|installed)"#),
      (.outdated, #"HTTP Error 403|unable to extract|player response|no such option|requested format is not available|latest version"#),
      (.offline, #"resolve|nodename nor servname|network is unreachable|no route to host|connection (refused|reset|aborted)|timed out|internet connection"#),
    ]

    init(_ line: String) {
      // Without addresses and the video's id, which can have any word in them
      let text = line.replacingOccurrences(of: #"https?://\S+|^ERROR: \[[^\]]+\] \S+: "#, with: "", options: .regularExpression)
      self = Problem.words.first { text.range(of: $0.1, options: [.regularExpression, .caseInsensitive]) != nil }?.0 ?? .other
    }

    /// Another address must not get around these.
    var isFinal: Bool { self == .protected || self == .live }
  }

  // MARK: yt-dlp

  /// One run of yt-dlp, in a private folder of its own.
  @MainActor private final class Job {
    private static var running: [Job] = []
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("video-\(UUID().uuidString)")
    private(set) var isStopped = false
    private let process = Process()
    private let files: [String: Data]

    init(_ arguments: [String], files: [String: Data] = [:]) {
      self.files = files
      process.arguments = arguments
      process.currentDirectoryURL = folder
      var environment = ProcessInfo.processInfo.environment
      environment["PATH"] = (places + ["/usr/bin", "/bin"]).joined(separator: ":") // For ffmpeg. Apps don't get the Terminal's
      environment["PYTHONUNBUFFERED"] = "1"
      environment["PYTHONUTF8"] = "1"
      process.environment = environment
      process.standardInput = FileHandle.nullDevice
    }

    /// Hands over every line, and returns what looks like an answer in JSON.
    func run(_ onLine: @escaping @MainActor (String) -> Void) async -> Data? {
      guard !isStopped, let program = find("yt-dlp") else { return nil }
      let output = Pipe(), errors = Pipe()
      process.executableURL = URL(fileURLWithPath: program)
      process.standardOutput = output
      process.standardError = errors
      Job.running.append(self)
      defer { Job.running.removeAll { $0 === self }; removeFolder(keepResult: true) }
      do {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        for (name, data) in files { try data.write(to: folder.appendingPathComponent(name)) }
        try process.run()
      } catch {
        onLine("ERROR: \(error)")
        return nil
      }
      async let problems: Void = { @MainActor in
        for await line in Job.lines(of: errors) { onLine(line) }
      }()
      var answer: Data?
      for await line in Job.lines(of: output) {
        if line.hasPrefix("{") { answer = answer ?? Data(line.utf8) } else { onLine(line) }
      }
      await problems
      return answer
    }

    /// Not FileHandle's own lines: those wait for one pipe at a time, so a silent one would hold up the other.
    private static func lines(of pipe: Pipe) -> AsyncStream<String> {
      AsyncStream { stream in
        var rest = Data()
        pipe.fileHandleForReading.readabilityHandler = { handle in
          let new = handle.availableData
          rest += new
          var parts = rest.split(separator: 10, omittingEmptySubsequences: false)
          rest = new.isEmpty ? Data() : Data(parts.removeLast()) // The start of a line that is still on its way
          for part in parts where !part.isEmpty { stream.yield(String(decoding: part, as: UTF8.self)) }
          if new.isEmpty {
            handle.readabilityHandler = nil
            stream.finish()
          }
        }
      }
    }

    func stop() {
      isStopped = true
      guard process.isRunning else { return }
      process.interrupt() // As Ctrl+C does, so it also ends ffmpeg
      DispatchQueue.main.asyncAfter(deadline: .now() + 5) { self.end() }
    }

    private func end() {
      guard process.isRunning else { return }
      kill(process.processIdentifier, SIGKILL)
      removeFolder()
    }

    /// A finished video stays until it was moved to its folder.
    func removeFolder(keepResult: Bool = false) {
      if keepResult, !files.isEmpty, !isStopped { return }
      try? FileManager.default.removeItem(at: folder)
    }

    /// For when the app quits. yt-dlp tidies up as it ends, so that gets a moment.
    static func stopAll() {
      running.forEach { $0.stop() }
      let limit = Date().addingTimeInterval(2)
      while running.contains(where: \.process.isRunning), Date() < limit { usleep(20_000) }
      running.forEach { $0.end(); $0.removeFolder() }
    }
  }
}

/// How long the rest of a download takes, from its speed over the last 20 seconds.
struct TimeLeft {
  private var steps: [(time: Double, bytes: Double)] = []
  private var seconds: Double?
  private var least = Double.infinity // Since it last went up
  private var updated = 0.0
  private var text = ""

  /// Empty for the first three seconds. It changes at most once a second.
  mutating func update(_ bytes: Double, of size: Double, at time: Double) -> String {
    if bytes > steps.last?.bytes ?? -1 { steps.append((time, bytes)) } // Several small steps can look the same, as they are rounded
    while steps.count > 2, time - steps[1].time > 20 { steps.removeFirst() }
    guard let first = steps.first, let last = steps.last, last.time - first.time >= 3, time - updated >= 1 else { return text }
    let new = max(0, (size - last.bytes) / ((last.bytes - first.bytes) / (last.time - first.time)) - (time - last.time))
    seconds = seconds.map { ($0 - (time - updated)) * 0.7 + new * 0.3 } ?? new // Follows a new speed little by little
    updated = time
    if seconds! < least || seconds! > least * 1.15 { // It goes up only when it really takes longer, and not back and forth
      least = seconds!
      text = TimeLeft.text(least)
    }
    return text
  }

  static func text(_ seconds: Double) -> String {
    let fives = max(1, Int((seconds / 5).rounded())) * 5
    if fives < 60 { return "\(fives) sec left" }
    let minutes = max(1, Int((seconds / 60).rounded()))
    if minutes < 60 { return "\(minutes) min left" }
    return "\(minutes / 60) hr" + (minutes % 60 == 0 ? "" : " \(minutes % 60) min") + " left"
  }
}

/// One line to pick from: a quality, or only the sound.
struct VideoChoice: Sendable, Equatable {
  struct Part: Sendable, Equatable {
    let id: String
    let size: Int?
  }

  var name = ""
  var quality = 0 // Such as 1080. 0 if not known
  var isSound = false
  var isBest = false // The largest that plays in every Mac app
  var size: Int?
  var isExact = false
  var parts: [Part] = []

  var format: String { parts.map { "b*[format_id=\"\($0.id.replacingOccurrences(of: #"["\\]"#, with: #"\\$0"#, options: .regularExpression))\"]" }.joined(separator: "+") }

  /// If a saved file is the same one.
  func isQuality(of video: SavedVideo) -> Bool { video.isSound ? isSound : !isSound && video.quality == "\(quality)p" }

  /// One number for the picture and the sound, by how large each is.
  func progress(_ done: [String: Double]) -> Double {
    guard parts.count == 2 else { return done.values.max() ?? 0 }
    var share = 0.9
    if let picture = parts[0].size, let sound = parts[1].size, picture + sound > 0 { share = Double(picture) / Double(picture + sound) }
    return min(1, share * (done[parts[0].id] ?? 0) + (1 - share) * (done[parts[1].id] ?? 0) + 1e-9)
  }

  func fileName(_ title: String, _ ending: String) -> String {
    var title = String(title.map { $0 == "/" || $0 == ":" || $0.isNewline || $0.unicodeScalars.contains { $0.properties.generalCategory == .control } ? "-" : $0 })
    while title.utf8.count > 150 { title.removeLast() }
    title = title.trimmingCharacters(in: .whitespaces)
    return (title.isEmpty ? "Video" : title) + (isSound || quality == 0 ? "" : " \(quality)p") + "." + ending
  }
}

/// What yt-dlp knows about one video.
struct VideoInfo: Sendable {
  let json: Data
  let candidate: VideoDownload.Candidate
  let title: String
  let isLive: Bool
  let seconds: Double? // How long it is, if the site says so
  let choices: [VideoChoice]
  let date = Date()

  init?(_ json: Data, _ candidate: VideoDownload.Candidate) {
    guard let info = (try? JSONSerialization.jsonObject(with: json)) as? [String: Any] else { return nil }
    self.json = json
    self.candidate = candidate
    title = VideoInfo.clean(candidate.title ?? info["title"] as? String ?? "") // An address of a video has no title of its own
    isLive = info["is_live"] as? Bool == true
    seconds = (info["duration"] as? NSNumber)?.doubleValue
    choices = VideoInfo.choices(info["formats"] as? [[String: Any]] ?? [info], seconds: seconds)
  }

  /// The title of a page without what YouTube adds to it.
  static func clean(_ title: String) -> String {
    title.replacingOccurrences(of: #"^\(\d+\+?\) | - YouTube$"#, with: "", options: .regularExpression)
  }

  func choice(like old: VideoChoice) -> VideoChoice? {
    let same = choices.filter { $0.isSound == old.isSound }
    return same.first { $0.quality <= old.quality } ?? same.last
  }

  /// The one that the settings ask for, or the nearest. Nothing if someone has to choose.
  func choice(for wanted: VideoQuality) -> VideoChoice? {
    let videos = choices.filter { !$0.isSound }, near = videos.first { $0.quality <= 1080 } ?? videos.last ?? choices.first
    switch wanted {
    case .ask: return nil
    case .best: return videos.first(where: \.isBest) ?? near
    case .hd: return near
    case .sound: return choices.first(where: \.isSound)
    }
  }

  private struct Format {
    let id: String, quality: Int, hasPicture, hasSound: Bool, codec, sound: String, language: Int, size: Int?, isExact: Bool

    init?(_ info: [String: Any], seconds: Double?) {
      func number(_ key: String) -> Double? { (info[key] as? NSNumber)?.doubleValue }
      guard let id = info["format_id"] as? String, info["has_drm"] as? Bool != true else { return nil }
      self.id = id
      let picture = info["vcodec"] as? String, sound = info["acodec"] as? String // Missing if yt-dlp can't tell
      hasPicture = picture != "none" && !["m4a", "mp3", "aac", "ogg", "opus", "wav", "flac", "weba"].contains(info["ext"] as? String ?? "") && info["ext"] as? String != "mhtml"
      hasSound = sound != "none"
      codec = picture ?? ""
      self.sound = sound ?? ""
      language = Int(number("language_preference") ?? -1)
      // A wide film of 1920x800 is also called 1080p, and so is a tall one of 1080x1920.
      let width = number("width") ?? 0, height = number("height") ?? 0
      let real = width > 0 ? max(min(width, height), max(width, height) * 9 / 16) : height
      quality = [2160, 1440, 1080, 720, 480, 360, 240, 144].first { abs(real - $0) <= $0 * 0.06 }.map { Int($0) } ?? Int(real.rounded())
      isExact = (number("filesize") ?? 0) > 0
      let guess = number("filesize_approx") ?? seconds.flatMap { seconds in number("tbr").map { $0 * 125 * seconds } }
      size = (isExact ? number("filesize") : guess).flatMap { $0 >= 1 ? Int($0) : nil }
    }

    var plays: Int { // How many Macs can play it
      if codec.isEmpty || codec.hasPrefix("avc") || codec.hasPrefix("h264") { return 3 }
      if codec.hasPrefix("hvc") || codec.hasPrefix("hev") || codec.hasPrefix("h265") { return 2 }
      if codec.hasPrefix("vp9") || codec.hasPrefix("vp09") { return Format.hasAV1 ? 0 : 1 }
      return codec.hasPrefix("av01") && Format.hasAV1 ? 1 : 0
    }
    private static let hasAV1 = VTIsHardwareDecodeSupported(kCMVideoCodecType_AV1) // Only newer Macs can play it

    var part: VideoChoice.Part { .init(id: id, size: size) }
  }

  /// `all` is sorted, with the best one last.
  private static func choices(_ all: [[String: Any]], seconds: Double?) -> [VideoChoice] {
    let formats = all.compactMap { Format($0, seconds: seconds) }
    let sounds = formats.filter { $0.hasSound && !$0.hasPicture }, pictures = formats.filter(\.hasPicture)
    let own = sounds.filter { $0.language == sounds.last?.language } // Not one in another language
    let sound = own.last { $0.sound.hasPrefix("mp4a") || $0.sound.hasPrefix("aac") } ?? own.last

    func make(_ name: String, _ quality: Int, _ formats: [Format]) -> VideoChoice? {
      func rank(_ format: Format) -> Int { format.plays + (sound == nil && format.hasSound ? 10 : 0) }
      guard let top = formats.map(rank).max(), let picture = formats.last(where: { rank($0) == top }) else { return nil }
      let parts = [picture] + (picture.hasSound ? [] : [sound].compactMap { $0 })
      let sizes = parts.compactMap(\.size)
      return VideoChoice(name: name, quality: quality, isBest: picture.plays > 1, size: sizes.count == parts.count ? sizes.reduce(0, +) : nil,
                         isExact: parts.allSatisfy(\.isExact), parts: parts.map(\.part))
    }

    var qualities = Set(pictures.map(\.quality)).subtracting([0]).sorted(by: >)
    if let largest = qualities.first { qualities = qualities.filter { $0 >= 360 && $0 <= 2160 }; if qualities.isEmpty { qualities = [largest] } }
    if qualities.count > 6 { qualities = qualities.filter { [2160, 1440, 1080, 720, 480, 360].contains($0) } }
    var choices: [VideoChoice]
    if qualities.count > 1 {
      choices = qualities.compactMap { quality in make("\(quality)p" + (quality == 2160 ? " (4K)" : ""), quality, pictures.filter { $0.quality == quality }) }
      let best = choices.firstIndex { $0.isBest && $0.quality <= 1080 }
      for index in choices.indices { choices[index].isBest = index == best }
    } else {
      choices = [make("Video", qualities.first ?? 0, qualities.isEmpty ? pictures : pictures.filter { $0.quality == qualities[0] })].compactMap { $0 }
      for index in choices.indices { choices[index].isBest = false }
    }
    if let only = sound ?? pictures.first(where: { $0.hasSound }) { // Without a separate sound, it is cut out of a small video
      choices.append(VideoChoice(name: "Sound only", isSound: true, size: sound?.size, isExact: sound?.isExact ?? false, parts: [only.part]))
    }
    return choices
  }
}
