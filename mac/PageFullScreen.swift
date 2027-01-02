import WebKit

/// Lets a page's video fill the screen in place, as our own player does. WebKit gives it a desktop (Space) of its own, and macOS slides over to that.
/// This is about WebKit's own window, so if a later macOS does it another way, the video just goes full screen with the slide again.
@MainActor enum PageFullScreen {
  private static var grounds: [NSWindow: NSWindow] = [:] // Black, behind each video: WebKit leaves out the strip beside the camera
  private static var before: NSApplication.PresentationOptions?

  static let setUp: Void = {
    let enter = NSSelectorFromString("enterFullScreenMode:"), exit = NSSelectorFromString("exitFullScreenMode:"), out = #selector(NSWindow.orderOut(_:))
    guard let kind = NSClassFromString("WebCoreFullScreenWindow") as? NSWindow.Type, kind.instancesRespond(to: enter), kind.instancesRespond(to: exit),
      let old = class_getMethodImplementation(kind, out) else { return }
    typealias Act = @convention(block) (NSWindow, Any?) -> Void
    let set = { (name: Selector, act: @escaping Act) in _ = class_replaceMethod(kind, name, imp_implementationWithBlock(act), "v@:@") }
    set(enter) { window, _ in
      fill(window)
      DispatchQueue.main.async { window.delegate?.windowDidEnterFullScreen?(Notification(name: NSWindow.didEnterFullScreenNotification, object: window)) }
    }
    set(exit) { window, _ in
      DispatchQueue.main.async { window.delegate?.windowDidExitFullScreen?(Notification(name: NSWindow.didExitFullScreenNotification, object: window)) }
    }
    set(out) { window, sender in // Also when the tab is closed or its page crashes
      leave(window)
      unsafeBitCast(old, to: (@convention(c) (NSWindow, Selector, Any?) -> Void).self)(window, out, sender)
    }
  }()

  private static func fill(_ window: NSWindow) {
    guard grounds[window] == nil, let place = window.screen ?? .main else { return }
    let ground = NSWindow(contentRect: place.frame, styleMask: .borderless, backing: .buffered, defer: false)
    ground.isReleasedWhenClosed = false
    ground.backgroundColor = .black
    for part in [ground, window] {
      part.collectionBehavior = .fullScreenAuxiliary // The browser's window may be in full screen itself
      part.animationBehavior = .none
    }
    grounds[window] = ground
    let frame = window.frame
    window.styleMask.formIntersection(.fullScreen) // Or it has a title bar and round corners. macOS can add that one itself, and taking it away crashes the app.
    window.setFrame(frame, display: true)
    ground.order(.below, relativeTo: window.windowNumber)
    if before == nil, !NSApp.currentSystemPresentationOptions.contains(.fullScreen) {
      before = NSApp.presentationOptions
      NSApp.presentationOptions = [.hideDock, .hideMenuBar] // Only while this app is in front
    }
  }

  private static func leave(_ window: NSWindow) {
    grounds.removeValue(forKey: window)?.orderOut(nil) // The window stays without a title bar, for the next time
    if grounds.isEmpty, let options = before {
      NSApp.presentationOptions = options
      before = nil
    }
  }
}
