import CoreServices
import WebKit

/// One file being saved to the Downloads folder. It carries on when its tab is closed, and never opens the file.
@MainActor final class Download: NSObject, WKDownloadDelegate {
  static var folder = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0]
  private static var running: Set<Download> = []
  static var isAnyRunning: Bool { !running.isEmpty }

  private weak var browser: Browser?
  private var file: URL?

  static func start(_ download: WKDownload, in browser: Browser) {
    let item = Download()
    item.browser = browser
    download.delegate = item
    running.insert(item)
  }

  func download(_ download: WKDownload, decideDestinationUsing response: URLResponse, suggestedFilename: String, completionHandler: @escaping @MainActor (URL?) -> Void) {
    let file = Download.freeName(for: suggestedFilename)
    self.file = file
    browser?.showNote("Downloading \(file.lastPathComponent)…", stays: true)
    completionHandler(file)
  }

  /// Adds a number when the name is taken, so nothing is ever replaced.
  static func freeName(for suggested: String, in place: URL? = nil) -> URL {
    let folder = place ?? folder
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
    if var file { Download.markAsFromWeb(&file) }
    end("Saved \(file?.lastPathComponent ?? "file") to Downloads")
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
