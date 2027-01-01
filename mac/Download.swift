import CoreServices
import WebKit

/// One file being saved to the folder of its site. See VideoLibrary. It carries on when its tab is closed, and never opens the file.
@MainActor final class Download: NSObject, WKDownloadDelegate {
  private static var running: Set<Download> = []
  static var isAnyRunning: Bool { !running.isEmpty }

  private weak var browser: Browser?
  private var page: URL? // The one that started it
  private var file: URL?

  static func start(_ download: WKDownload, from page: URL?, in browser: Browser) {
    let item = Download()
    item.browser = browser
    item.page = page
    download.delegate = item
    running.insert(item)
  }

  func download(_ download: WKDownload, decideDestinationUsing response: URLResponse, suggestedFilename: String, completionHandler: @escaping @MainActor (URL?) -> Void) {
    guard let folder = try? VideoLibrary.folder(for: Download.source(page, response.url)) else {
      completionHandler(nil)
      return end("Couldn't make the folder for \(suggestedFilename)")
    }
    let file = Download.freeName(for: suggestedFilename, in: folder)
    self.file = file
    browser?.showNote("Downloading \(file.lastPathComponent)…", stays: true)
    completionHandler(file)
  }

  /// Its site gives the folder its name: the page, or else the file itself.
  static func source(_ page: URL?, _ file: URL?) -> URL? { [page, file].compactMap { $0 }.first { VideoDownload.isWeb($0) && $0.host?.isEmpty == false } }

  /// A part of a video is no card yet.
  static func isArriving(_ file: URL) -> Bool {
    !running.isEmpty && running.contains { $0.file?.resolvingSymlinksInPath() == file.resolvingSymlinksInPath() }
  }

  /// Adds a number when the name is taken, so nothing is ever replaced.
  static func freeName(for suggested: String, in folder: URL) -> URL {
    var name = (suggested as NSString).lastPathComponent
    while name.hasPrefix(".") { name.removeFirst() } // Those would be hidden
    if name.isEmpty || name == "/" { name = "Download" }
    let base = (name as NSString).deletingPathExtension
    let ending = (name as NSString).pathExtension
    var file = folder.appendingPathComponent(name)
    var number = 2
    while FileManager.default.fileExists(atPath: file.path) || running.contains(where: { $0.file == file }) {
      file = folder.appendingPathComponent("\(base) \(number)" + (ending.isEmpty ? "" : ".\(ending)"))
      number += 1
    }
    return file
  }

  /// So macOS checks the file before it is first opened.
  static func markAsFromWeb(_ file: inout URL) {
    var values = URLResourceValues()
    values.quarantineProperties = [kLSQuarantineAgentNameKey as String: "Simple Browser", kLSQuarantineTypeKey as String: kLSQuarantineTypeWebDownload as String]
    try? file.setResourceValues(values)
  }

  func downloadDidFinish(_ download: WKDownload) {
    guard let file else { return end("Saved the file") }
    Task {
      if VideoLibrary.isMedia(file) { await VideoRepair.check(file, seconds: nil) }
      var marked = file
      Download.markAsFromWeb(&marked)
      end("Saved \(file.lastPathComponent)")
      if let page { Collections.shared.attach(file, to: page) }
      VideoLibrary.tellChanged()
    }
  }

  func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
    if let file { try? FileManager.default.removeItem(at: file) } // Only part of it arrived
    end("Couldn't download \(file?.lastPathComponent ?? "the file")")
  }

  private func end(_ note: String) {
    browser?.showNote(note, ends: true)
    Download.running.remove(self)
  }
}
