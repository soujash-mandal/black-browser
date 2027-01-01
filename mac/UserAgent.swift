import Foundation

/// WebKit leaves Safari's version out of what it tells sites, and some, such as Gmail, then take the browser for an old one.
enum UserAgent {
  static let name = "Version/\(safari) Safari/605.1.15"

  private static var safari: String {
    if let version = Bundle(path: "/Applications/Safari.app")?.infoDictionary?["CFBundleShortVersionString"] as? String { return version }
    let system = ProcessInfo.processInfo.operatingSystemVersion.majorVersion
    return "\(system < 26 ? system + 3 : system).0" // Safari 17 came with macOS 14, and since 26 the numbers are the same
  }
}
