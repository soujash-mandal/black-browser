import AVFoundation
import AppKit

/// Small pictures of one video, to show where a jump goes. Only in memory, and only while the video is open.
@MainActor final class SeekPictures {
  struct Picture {
    let seconds: Double
    let image: CGImage
  }

  private static let size = CGSize(width: 400, height: 300) // Twice the largest preview, for sharp screens
  private static let close = 0.25 // Seconds. A picture this near is right
  private static let most = 160

  private let asset: AVAsset, length: Double
  private let maker: AVAssetImageGenerator, spreadMaker: AVAssetImageGenerator
  private var spread: Task<Void, Never>?
  private var added: [Double] = [] // Those that were asked for, oldest first
  private var wanted: Double?
  private var tried: Double? // The place that was asked for last
  private var missing: Double? // A place without a picture
  private var isMaking = false
  private var isStopped = false
  private(set) var all: [Picture] = [] // By time
  private(set) var ratio: CGFloat? // Width to height
  let count: Int // Spread over the video
  var onNew: () -> Void = {}

  init(_ asset: AVAsset, length: Double) {
    self.asset = asset
    self.length = length
    count = min(80, max(1, Int(length)))
    func make() -> AVAssetImageGenerator {
      let maker = AVAssetImageGenerator(asset: asset)
      maker.appliesPreferredTrackTransform = true
      maker.maximumSize = SeekPictures.size
      return maker
    }
    (maker, spreadMaker) = (make(), make())
    let apart = CMTime(seconds: length / Double(count) / 2, preferredTimescale: 600)
    (spreadMaker.requestedTimeToleranceBefore, spreadMaker.requestedTimeToleranceAfter) = (apart, apart) // Lets it take the quickest one
    spread = Task(priority: .utility) { [weak self] in await self?.makeSpread() }
  }

  func stop() {
    isStopped = true
    spread?.cancel()
    maker.cancelAllCGImageGeneration()
    spreadMaker.cancelAllCGImageGeneration()
    onNew = {}
    (all, wanted) = ([], nil)
  }

  /// The best one there is now. A better one is made, and `onNew` tells when it is there.
  func picture(at seconds: Double) -> CGImage? {
    wanted = min(max(0, length - 0.1), max(0, seconds))
    follow()
    guard let wanted, let near = nearest(wanted) else { return nil }
    return missing == wanted && abs(near.seconds - wanted) > max(2, length / Double(count)) ? nil : near.image
  }

  func forget() { wanted = nil }

  private func nearest(_ seconds: Double) -> Picture? { all.min { abs($0.seconds - seconds) < abs($1.seconds - seconds) } }

  /// One at a time, and then the newest place, so old ones never have to be waited for.
  private func follow() {
    guard !isStopped, !isMaking, let place = wanted, place != missing, nearest(place).map({ abs($0.seconds - place) > SeekPictures.close }) != false else { return }
    isMaking = true
    let exactly = tried == place
    tried = place
    let around = exactly ? CMTime.zero : CMTime(seconds: 1, preferredTimescale: 600) // First a quick one, then the right one
    (maker.requestedTimeToleranceBefore, maker.requestedTimeToleranceAfter) = (around, around)
    Task { [weak self, maker] in
      let made = try? await maker.image(at: CMTime(seconds: place, preferredTimescale: 600))
      guard let self, !isStopped else { return }
      isMaking = false
      if let made { add(Picture(seconds: made.actualTime.seconds, image: made.image), isAsked: true) }
      if exactly { missing = nearest(place).map { abs($0.seconds - place) > SeekPictures.close } == false ? nil : place }
      onNew()
      follow()
    }
  }

  /// First a few over the whole video, then those between. It rests longer than it works, so the video stays smooth.
  private func makeSpread() async {
    if let track = try? await asset.loadTracks(withMediaType: .video).first, let (size, turn) = try? await track.load(.naturalSize, .preferredTransform) {
      let turned = size.applying(turn)
      if turned.height != 0 { ratio = abs(turned.width / turned.height) }
    }
    onNew()
    try? await Task.sleep(for: .seconds(1)) // The video starts first
    var step = 64, done: Set<Int> = []
    while step > 0 {
      for index in stride(from: 0, to: count, by: step) where done.insert(index).inserted {
        while isMaking, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(30)) }
        guard !isStopped, !Task.isCancelled else { return }
        let start = ContinuousClock.now
        let made = try? await spreadMaker.image(at: CMTime(seconds: (Double(index) + 0.5) * length / Double(count), preferredTimescale: 600))
        guard !isStopped else { return }
        if let made { add(Picture(seconds: made.actualTime.seconds, image: made.image), isAsked: false); onNew() }
        try? await Task.sleep(for: max(.milliseconds(40), (ContinuousClock.now - start) * 2))
      }
      step /= 2
    }
  }

  private func add(_ new: Picture, isAsked: Bool) {
    guard !all.contains(where: { $0.seconds == new.seconds }) else { return }
    if all.isEmpty, new.image.height > 0 { ratio = CGFloat(new.image.width) / CGFloat(new.image.height) }
    all.insert(new, at: all.firstIndex { $0.seconds > new.seconds } ?? all.endIndex)
    if isAsked { added.append(new.seconds) }
    if all.count > SeekPictures.most, !added.isEmpty {
      let oldest = added.removeFirst()
      all.removeAll { $0.seconds == oldest }
    }
  }
}

/// What is over the line under the mouse: a picture of that place, if there is one, and its time.
final class SeekPreview: NSView {
  private static let gap: CGFloat = 4, label: CGFloat = 22
  let picture = NSView()
  let time = NSTextField(labelWithString: "")
  private let back = BarView(NSColor(white: 0.1, alpha: 0.9))

  init() {
    super.init(frame: .zero)
    wantsLayer = true
    layer?.masksToBounds = false
    layer?.shadowOpacity = 0.5
    layer?.shadowRadius = 8
    layer?.shadowOffset = .zero
    picture.wantsLayer = true
    picture.layer?.cornerRadius = 8
    picture.layer?.masksToBounds = true
    picture.layer?.borderWidth = 1
    picture.layer?.borderColor = NSColor(white: 1, alpha: 0.35).cgColor
    picture.layer?.backgroundColor = NSColor(white: 0.16, alpha: 1).cgColor // Until the first one is there
    picture.layer?.contentsGravity = .resizeAspect
    time.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
    time.textColor = .white
    time.alignment = .center
    back.layer?.cornerRadius = 5
    back.addSubview(time)
    [picture, back].forEach(addSubview)
    isHidden = true
    setAccessibilityElement(false)
  }
  required init?(coder: NSCoder) { fatalError() }
  override var isFlipped: Bool { true }

  /// A wide video gets the whole width, a tall one more height.
  static func size(_ ratio: CGFloat, in width: CGFloat) -> NSSize {
    let most = ratio < 1 ? NSSize(width: 200, height: 150) : NSSize(width: 200, height: 112), part: CGFloat = width < 600 ? 0.8 : 1
    let height = min(most.height, most.width / ratio) * part
    return NSSize(width: (height * ratio).rounded(), height: height.rounded())
  }

  /// `bottom` is where it ends, and `sides` where it may be.
  func show(_ text: String, _ image: CGImage?, size: NSSize?, at middle: CGFloat, bottom: CGFloat, sides: ClosedRange<CGFloat>) {
    time.stringValue = text
    let words = time.intrinsicContentSize, pill = ceil(words.width) + 12, width = max(pill, size?.width ?? 0)
    let height = (size.map { $0.height + SeekPreview.gap } ?? 0) + SeekPreview.label
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    frame = NSRect(x: min(sides.upperBound - width, max(sides.lowerBound, middle - width / 2)).rounded(), y: bottom - height, width: width, height: height)
    picture.isHidden = size == nil
    picture.frame = size.map { NSRect(x: ((width - $0.width) / 2).rounded(), y: 0, width: $0.width, height: $0.height) } ?? .zero
    picture.layer?.contents = image
    layer?.shadowPath = size == nil ? CGPath(rect: .zero, transform: nil) : CGPath(roundedRect: picture.frame, cornerWidth: 8, cornerHeight: 8, transform: nil)
    back.frame = NSRect(x: ((width - pill) / 2).rounded(), y: height - SeekPreview.label, width: pill, height: SeekPreview.label)
    time.frame = NSRect(x: 0, y: (SeekPreview.label - words.height) / 2, width: pill, height: words.height)
    isHidden = false
    CATransaction.commit()
  }
}
