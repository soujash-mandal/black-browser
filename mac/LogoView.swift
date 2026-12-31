import AppKit

/// The app's logo in the middle of an empty tab. The bar opens, then its cursor blinks. A click on it goes to the address field.
final class LogoView: NSView {
  static let size = NSSize(width: 280, height: 98)
  var onClick: () -> Void = {}
  private let bar = CAGradientLayer()
  private let cursor = CALayer()

  init() {
    super.init(frame: NSRect(origin: .zero, size: LogoView.size))
    wantsLayer = true
    let middle = CGPoint(x: LogoView.size.width / 2, y: LogoView.size.height / 2)
    bar.bounds.size = LogoView.size
    bar.position = middle
    bar.cornerRadius = LogoView.size.height / 2
    bar.colors = [NSColor(srgbRed: 0.91, green: 0.91, blue: 0.93, alpha: 1).cgColor, NSColor.white.cgColor] // From the bottom up
    cursor.bounds.size = CGSize(width: 18, height: 58)
    cursor.position = CGPoint(x: 56, y: middle.y)
    cursor.cornerRadius = 9
    cursor.backgroundColor = NSColor(srgbRed: 0.184, green: 0.486, blue: 0.965, alpha: 1).cgColor
    layer?.addSublayer(bar)
    layer?.addSublayer(cursor)
    setAccessibilityElement(false)
  }
  required init?(coder: NSCoder) { fatalError() }

  /// Starts from the beginning. With Reduce Motion on, the logo stands still.
  func play() {
    bar.removeAllAnimations()
    cursor.removeAllAnimations()
    guard window != nil, !isHiddenOrHasHiddenAncestor, !ReloadButton.reduceMotion else { return }
    let open = CASpringAnimation(keyPath: "bounds.size.width")
    open.fromValue = LogoView.size.height // A circle
    open.toValue = LogoView.size.width
    open.stiffness = 170
    open.damping = 20
    open.duration = open.settlingDuration
    bar.add(open, forKey: "open")
    let fade = CABasicAnimation(keyPath: "opacity")
    fade.fromValue = 0
    fade.duration = 0.2
    bar.add(fade, forKey: "fade")
    let blink = CAKeyframeAnimation(keyPath: "opacity")
    blink.values = [0, 1, 1, 0, 0]
    blink.keyTimes = [0, 0.12, 0.55, 0.67, 1]
    blink.duration = 1.2
    blink.repeatCount = .infinity
    blink.beginTime = cursor.convertTime(CACurrentMediaTime(), from: nil) + 0.35 // Once the bar is open
    blink.fillMode = .backwards
    cursor.add(blink, forKey: "blink")
  }

  override func viewDidUnhide() { super.viewDidUnhide(); play() }
  override func viewDidHide() { super.viewDidHide(); play() } // Stops it
  override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); play() } // Going in or out of full screen stops it
  override var mouseDownCanMoveWindow: Bool { false }
  override func mouseDown(with event: NSEvent) { onClick() }
}
