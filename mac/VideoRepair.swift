import AVFoundation
import AppKit

/// Some sites send an MP4 in many small parts, and also write the length of the whole video at its start.
/// Apple's player adds the two up, so the video looks twice as long as it is. Written anew by ffmpeg, without a new encoding, the length is right.
@MainActor enum VideoRepair {
  private static var running: [URL: Task<Bool, Never>] = [:]
  private static var last: Task<Bool, Never>? // One file at a time
  private static var failed: Set<String> = [] // Not tried again until the app starts again
  nonisolated(unsafe) private static var process: Process? // Only used on the main thread

  // MARK: Finding

  /// The seconds written at the start of a file that comes in parts. Nil if it has no parts, or no length there. Reads only a few bytes.
  nonisolated static func extraLength(of file: URL) -> Double? {
    guard let handle = try? FileHandle(forReadingFrom: file), let end = try? handle.seekToEnd() else { return nil }
    defer { try? handle.close() }
    func bytes(_ place: UInt64, _ count: Int) -> [UInt8] { (try? handle.seek(toOffset: place)).flatMap { try? handle.read(upToCount: count) }.map { [UInt8]($0) } ?? [] }
    func number(_ bytes: ArraySlice<UInt8>) -> UInt64 { bytes.reduce(0) { $0 << 8 | UInt64($1) } }
    var place: UInt64 = 0, length: Double?
    /// The boxes in a part of the file: their names, where their content starts, and where they end.
    func boxes(_ start: UInt64, _ end: UInt64, _ use: (String, UInt64, UInt64) -> Bool) {
      place = start
      for _ in 0..<1000 where place + 8 <= end {
        let at = place, head = bytes(at, 16)
        guard head.count >= 8 else { return }
        var size = number(head[0..<4]), content = at + 8
        if size == 1, head.count == 16 { size = number(head[8..<16]); content = at + 16 } else if size == 0 { size = end - at }
        guard size >= content - at, size <= end - at, use(String(decoding: head[4..<8], as: UTF8.self), content, at + size) else { return }
        place = at + size
      }
    }
    var hasParts = false
    boxes(0, end) { name, start, stop in
      if name == "moof" { hasParts = true }
      if name == "moov" {
        boxes(start, stop) { name, start, _ in
          guard name == "mvhd" else { return true }
          let head = bytes(start, 32)
          guard head.count == 32 else { return false }
          let (scale, units) = head[0] == 1 ? (number(head[20..<24]), number(head[24..<32])) : (number(head[12..<16]), number(head[16..<20]))
          if scale > 0, units > 0, units != (head[0] == 1 ? .max : 0xFFFF_FFFF) { length = Double(units) / Double(scale) }
          return false
        }
      }
      return !hasParts
    }
    return hasParts ? length : nil
  }

  static func isNeeded(for file: URL) -> Bool { !failed.contains(file.path) && (running[file] != nil || extraLength(of: file) != nil) }

  // MARK: A new download

  /// Before it goes to its folder. `seconds` is the length that the site gave.
  static func check(_ file: URL, seconds: Double?) async {
    let extra = extraLength(of: file), now = await length(of: file)
    let isWrong = seconds.flatMap { seconds in now.map { abs($0 - seconds) > max(3, seconds * 0.05) } } ?? false
    guard extra != nil || isWrong else { return }
    guard let folder = try? FileManager.default.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: file, create: true) else { return }
    defer { try? FileManager.default.removeItem(at: folder) }
    let new = folder.appendingPathComponent(file.lastPathComponent)
    guard await rewrite(file, to: new), let better = await length(of: new), await isSame(file, new) else { return NSLog("The length of a saved video could not be corrected") }
    if extra == nil, let seconds, let now, abs(better - seconds) >= abs(now - seconds) { return } // The site was wrong
    _ = try? FileManager.default.replaceItemAt(file, withItemAt: new)
  }

  // MARK: A saved video from before

  /// The new file takes the place of the old one, which goes to the Trash. Returns if it did.
  @discardableResult static func repair(_ video: SavedVideo) async -> Bool {
    let file = video.file
    if let task = running[file] { return await task.value }
    guard isNeeded(for: file), VideoDownload.find("ffmpeg") != nil else { return false }
    let before = last
    let task = Task {
      _ = await before?.value
      let done = await replace(video)
      if !done { failed.insert(file.path) }
      running[file] = nil
      if done { VideoLibrary.tellChanged() }
      return done
    }
    running[file] = task
    last = task
    return await task.value
  }

  private static func replace(_ video: SavedVideo) async -> Bool {
    let file = video.file, files = FileManager.default
    guard let extra = extraLength(of: file), let old = await length(of: file), old > extra * 1.5 else { return false } // Else it isn't counted twice
    if let free = try? file.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage, free < Int64(video.size) * 2 { return false }
    guard let folder = try? files.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: file, create: true) else { return false } // On the same disk
    defer { try? files.removeItem(at: folder) }
    let new = folder.appendingPathComponent(file.lastPathComponent)
    guard await rewrite(file, to: new), let better = await length(of: new), abs(old - extra - better) <= max(1, better * 0.02), await isSame(file, new),
          VideoLibrary.video(at: file)?.size == video.size else { return false } // It was removed or replaced meanwhile
    keepDetails(from: file, to: new)
    let added = video.date
    do {
      let trashed = try Collections.trash(file)
      do { try files.moveItem(at: new, to: file) } catch {
        if let trashed { try? files.moveItem(at: trashed, to: file) }
        throw error
      }
    } catch {
      NSLog("A repaired video could not take its place: %@", "\(error)")
      return false
    }
    setAdded(added, of: file)
    if let place = VideoPlaces.seconds(of: video) { VideoPlaces.save(place, of: better, for: video) } // Its line shows how much of the video that is
    return true
  }

  /// Where it came from, tags, and when it was made.
  private static func keepDetails(from old: URL, to new: URL) {
    copyfile(old.path, new.path, nil, copyfile_flags_t(COPYFILE_XATTR | COPYFILE_ACL))
    let about = try? FileManager.default.attributesOfItem(atPath: old.path)
    try? FileManager.default.setAttributes((about ?? [:]).filter { [.creationDate, .modificationDate, .posixPermissions].contains($0.key) }, ofItemAtPath: new.path)
  }

  /// When it came to its folder. The saved videos are sorted by this.
  private static func setAdded(_ date: Date, of file: URL) {
    var list = attrlist()
    list.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
    list.commonattr = attrgroup_t(ATTR_CMN_ADDEDTIME)
    let seconds = date.timeIntervalSince1970
    var time = timespec(tv_sec: Int(seconds.rounded(.down)), tv_nsec: Int((seconds - seconds.rounded(.down)) * 1e9))
    setattrlist(file.path, &list, &time, MemoryLayout<timespec>.size, 0)
  }

  // MARK: Steps

  nonisolated private static func length(of file: URL) async -> Double? {
    guard let seconds = try? await AVURLAsset(url: file).load(.duration).seconds, seconds.isFinite, seconds > 0 else { return nil }
    return seconds
  }

  /// The same tracks, and about as large.
  nonisolated private static func isSame(_ old: URL, _ new: URL) async -> Bool {
    func kinds(_ file: URL) async -> [String] {
      let tracks = (try? await AVURLAsset(url: file).load(.tracks)) ?? []
      return tracks.map(\.mediaType).filter { $0 == .video || $0 == .audio }.map(\.rawValue).sorted()
    }
    func size(_ file: URL) -> Double { Double((try? file.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0) }
    let (before, after) = (await kinds(old), await kinds(new))
    return !before.isEmpty && before == after && size(new) > size(old) * 0.9
  }

  private static func rewrite(_ file: URL, to new: URL) async -> Bool {
    guard let program = VideoDownload.find("ffmpeg") else { return false }
    let process = Process()
    process.executableURL = URL(fileURLWithPath: program)
    process.arguments = ["-nostdin", "-loglevel", "error", "-xerror", "-y", "-i", file.path, "-map", "0:v?", "-map", "0:a?", "-c", "copy", "-movflags", "+faststart", new.path]
    process.standardInput = FileHandle.nullDevice
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    process.qualityOfService = .utility
    return await withCheckedContinuation { done in
      process.terminationHandler = { process in
        let isFine = process.terminationReason == .exit && process.terminationStatus == 0
        DispatchQueue.main.async { if self.process === process { self.process = nil }; done.resume(returning: isFine) }
      }
      do { try process.run(); self.process = process } catch { process.terminationHandler = nil; done.resume(returning: false) }
    }
  }

  /// For when the app quits. The old file is still in its place then.
  static func stop() { if let process, process.isRunning { process.terminate() } }
}
