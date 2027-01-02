import AppKit

/// The app's logo in the middle of an empty tab: a globe that pops up, then an S cuts through it. A click on it goes to the address field.
final class LogoView: ColorView {
  static let size = NSSize(width: 104, height: 104)
  var onClick: () -> Void = {}
  private let globe = CAGradientLayer()
  private let cut = CAShapeLayer(), hole = CALayer(), back = CAGradientLayer() // The S shows a copy of what is behind the logo

  /// The line of the S, from the right edge to the left one. `bend` is the radius of its two curves.
  static func path(_ middle: CGPoint, bend: CGFloat, reach: CGFloat) -> CGPath {
    let path = CGMutablePath()
    path.move(to: CGPoint(x: middle.x + reach, y: middle.y + 2 * bend))
    path.addArc(center: CGPoint(x: middle.x - bend, y: middle.y + bend), radius: bend, startAngle: .pi / 2, endAngle: 1.5 * .pi, clockwise: false)
    path.addArc(center: CGPoint(x: middle.x + bend, y: middle.y - bend), radius: bend, startAngle: .pi / 2, endAngle: -.pi / 2, clockwise: true)
    path.addLine(to: CGPoint(x: middle.x - reach, y: middle.y - 2 * bend))
    return path
  }

  init() {
    super.init()
    frame.size = LogoView.size
    let middle = CGPoint(x: LogoView.size.width / 2, y: LogoView.size.height / 2)
    globe.bounds.size = LogoView.size
    globe.position = middle
    globe.cornerRadius = middle.x
    globe.masksToBounds = true
    cut.path = LogoView.path(middle, bend: 11.1, reach: middle.x)
    cut.fillColor = nil
    cut.strokeColor = .black
    cut.lineWidth = 11.4
    cut.frame = CGRect(origin: .zero, size: LogoView.size)
    hole.frame = cut.frame
    hole.mask = cut
    hole.addSublayer(back)
    globe.addSublayer(hole)
    layer?.addSublayer(globe)
    setAccessibilityElement(false)
  }
  required init?(coder: NSCoder) { fatalError() }

  override func paint() {
    globe.colors = [Style.logoBottom.cgColor, Style.logoTop.cgColor] // From the bottom up
    Backdrop.chosen.paint(back)
  }

  /// Puts the copy exactly over what it is a copy of.
  func cover(_ all: NSSize) {
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    back.frame = NSRect(x: -frame.minX, y: frame.maxY - all.height, width: all.width, height: all.height) // The page counts from the top
    CATransaction.commit()
  }

  /// Starts from the beginning. With Reduce Motion on, the logo stands still.
  func play() {
    globe.removeAllAnimations()
    cut.removeAllAnimations()
    guard window != nil, !isHiddenOrHasHiddenAncestor, !ReloadButton.reduceMotion else { return }
    let pop = CASpringAnimation(keyPath: "transform.scale")
    pop.fromValue = 0.6
    pop.toValue = 1
    pop.stiffness = 170
    pop.damping = 18
    pop.duration = pop.settlingDuration
    globe.add(pop, forKey: "pop")
    let fade = CABasicAnimation(keyPath: "opacity")
    fade.fromValue = 0
    fade.duration = 0.2
    globe.add(fade, forKey: "fade")
    let draw = CABasicAnimation(keyPath: "strokeEnd")
    draw.fromValue = 0
    draw.toValue = 1
    draw.duration = 0.9
    draw.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
    draw.beginTime = cut.convertTime(CACurrentMediaTime(), from: nil) + 0.25 // Once the globe is there
    draw.fillMode = .backwards
    cut.add(draw, forKey: "draw")
  }

  override func viewDidChangeBackingProperties() {
    super.viewDidChangeBackingProperties()
    let scale = window?.backingScaleFactor ?? 2
    globe.contentsScale = scale
    cut.contentsScale = scale
  }
  override func viewDidUnhide() { super.viewDidUnhide(); play() }
  override func viewDidHide() { super.viewDidHide(); play() } // Stops it
  override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); play() } // Going in or out of full screen stops it
  override var mouseDownCanMoveWindow: Bool { false }
  override func mouseDown(with event: NSEvent) { onClick() }
}
