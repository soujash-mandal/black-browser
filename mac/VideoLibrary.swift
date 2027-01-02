import AVFoundation
import AppKit
import VideoToolbox

/// One video or sound that was downloaded.
struct SavedVideo: Equatable, Sendable {
  let file: URL
  let site: String // The name of its folder
  let size: Int
  let date: Date

  /// The quality is at the end of the file's name. See VideoChoice.fileName.
  private var parts: (title: String, quality: String) {
    let name = file.deletingPathExtension().lastPathComponent
    guard !isSound, let place = name.range(of: #" \d{3,4}p(?=( \d+)?$)"#, options: .regularExpression) else { return (name, "") }
    return (name.replacingCharacters(in: place, with: ""), name[place].trimmingCharacters(in: .whitespaces))
  }
  var title: String { parts.title }
  var quality: String { parts.quality }
  var downloadedText: String { quality.isEmpty ? "Downloaded" : "Downloaded · " + quality }
  var isSound: Bool { VideoLibrary.sounds.contains(file.pathExtension.lowercased()) }
}

/// Everything that was downloaded, in one folder for each site. Only videos and sounds are shown in the collections.
/// The folders are all there is to it: files can be moved or removed in Finder too.
@MainActor enum VideoLibrary {
  static var folder = FileManager.default.urls(for: .moviesDirectory, in: .userDomainMask)[0].appendingPathComponent("Simple Browser", isDirectory: true)
  static let changed = Notification.Name("VideosChanged")
  nonisolated static let sounds: Set = ["m4a", "mp3", "aac", "wav", "flac"]
  nonisolated private static let videos: Set = ["mp4", "m4v", "mov"]

  /// Such as youtube.com, for all of its addresses.
  static func site(of page: URL?) -> String {
    if let page, Collections.youTubeID(page) != nil { return "youtube.com" } // Also for youtu.be
    var site = SiteIcon.site(of: page?.host)
    if site.hasPrefix("m."), site.dropFirst(2).contains(".") { site.removeFirst(2) } // For phones
    site = site.replacingOccurrences(of: #"[/:]"#, with: "-", options: .regularExpression).trimmingCharacters(in: CharacterSet(charactersIn: "."))
    return site.isEmpty ? "Other" : site
  }

  /// Made when it is first needed.
  static func folder(for page: URL?) throws -> URL {
    let place = folder.appendingPathComponent(site(of: page), isDirectory: true)
    try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
    return place
  }

  static func open() {
    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    NSWorkspace.shared.open(folder)
  }

  static func isMedia(_ file: URL) -> Bool { videos.union(sounds).contains(file.pathExtension.lowercased()) }

  static func tellChanged() { NotificationCenter.default.post(name: changed, object: nil) }

  /// The latest first.
  static func all() -> [SavedVideo] {
    files(in: folder).flatMap(files).compactMap(video).sorted { $0.date == $1.date ? $0.file.path < $1.file.path : $0.date > $1.date }
  }

  private static func files(in folder: URL) -> [URL] {
    (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? []
  }

  struct Space: Equatable, Sendable {
    var files = 0, bytes = 0
    var folders: [String: Int] = [:] // The bytes in the folder of each site

    /// The largest ones, and the rest as Other at the end.
    var parts: [(name: String, bytes: Int)] {
      let sites = folders.filter { $0.value > 0 && $0.key != "Other" }.sorted { $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value }
      let all = sites.map { (name: $0.key, bytes: $0.value) }, shown = Array(all.prefix(all.count == 3 && all.map(\.bytes).reduce(0, +) == bytes ? 3 : 2))
      let rest = bytes - shown.map(\.bytes).reduce(0, +)
      return shown + (rest > 0 ? [("Other", rest)] : [])
    }
  }

  /// How much is in the folder, with every kind of file.
  nonisolated static func space(in folder: URL) -> Space {
    let keys: Set<URLResourceKey> = [.isRegularFileKey, .fileSizeKey]
    var space = Space(), site = ""
    let all = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: Array(keys), options: .skipsHiddenFiles) ?? .init()
    for case let file as URL in all {
      if all.level == 1 { site = file.lastPathComponent }
      guard let about = try? file.resourceValues(forKeys: keys), about.isRegularFile == true else { continue }
      space.files += 1
      space.bytes += about.fileSize ?? 0
      if all.level > 1 { space.folders[site, default: 0] += about.fileSize ?? 0 }
    }
    return space
  }

  static func video(at file: URL) -> SavedVideo? {
    let ending = file.pathExtension.lowercased()
    guard videos.contains(ending) || sounds.contains(ending), !Download.isArriving(file),
          let about = try? file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .addedToDirectoryDateKey, .creationDateKey]), about.isRegularFile == true else { return nil }
    // Not when it was last changed: for a download, that can be the day the site got it.
    return SavedVideo(file: file, site: file.deletingLastPathComponent().lastPathComponent, size: about.fileSize ?? 0,
                      date: about.addedToDirectoryDate ?? about.creationDate ?? .distantPast)
  }

  static func showInFinder(_ video: SavedVideo) { NSWorkspace.shared.activateFileViewerSelecting([video.file]) }

  /// It can be put back from the Trash, so this doesn't ask first.
  static func moveToTrash(_ video: SavedVideo) {
    _ = try? Collections.trash(video.file)
    tellChanged()
  }

  // MARK: Pictures

  struct Look: Sendable {
    var picture: CGImage?
    var seconds = 0.0
    var length: String {
      guard seconds.isFinite, seconds >= 0.5 else { return "" }
      return clock(seconds.rounded())
    }
  }

  /// Such as 7:06 or 1:02:30.
  nonisolated static func clock(_ seconds: Double) -> String {
    let all = Int(seconds), hours = all / 3600, minutes = all / 60 % 60
    return hours > 0 ? String(format: "%d:%02d:%02d", hours, minutes, all % 60) : String(format: "%d:%02d", minutes, all % 60)
  }

  private static var looks: [String: Look] = [:]

  /// macOS has these, but an app gets them only when it asks.
  static let prepareFormats: Void = {
    VTRegisterSupplementalVideoDecoderIfAvailable(kCMVideoCodecType_VP9)
    VTRegisterSupplementalVideoDecoderIfAvailable(kCMVideoCodecType_AV1)
  }()

  /// A picture from the video, and how long it is.
  static func look(at video: SavedVideo) async -> Look {
    let video = await VideoRepair.repair(video) ? self.video(at: video.file) ?? video : video
    let key = "\(video.file.path) \(video.size)"
    if let known = looks[key] { return known }
    prepareFormats
    let asset = AVURLAsset(url: video.file)
    var look = Look()
    if let length = try? await asset.load(.duration) { look.seconds = length.seconds }
    if !video.isSound {
      let maker = AVAssetImageGenerator(asset: asset)
      maker.appliesPreferredTrackTransform = true
      maker.maximumSize = CGSize(width: 800, height: 800)
      let length = look.seconds.isFinite ? look.seconds : 0
      for time in [min(30, length / 5), length * 0.4, length * 0.7] { // The very start is often black
        look.picture = try? await maker.image(at: CMTime(seconds: time, preferredTimescale: 600)).image
        if let picture = look.picture, !Collections.isBlack(picture) { break }
      }
    }
    if looks.count > 300 { looks = [:] }
    looks[key] = look
    return look
  }
}
