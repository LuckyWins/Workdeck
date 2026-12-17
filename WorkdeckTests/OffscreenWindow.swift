import AppKit

/// A test's window, kept where it is put. AppKit moves a titled window onto a screen when it is made (the frame `init`
/// gives it is on the main screen) and again when it is ordered in (`constrainFrameRect(_:to:)`), so a window placed far
/// off every screen would still show over the user's windows while tests run. Every window a test orders in is one of
/// these.
///
/// It orders in and out without AppKit's window animation. Off every screen that animation never ends: each order-in
/// left a thread of GCD's shared pool waiting in `-[NSAnimation _runBlocking]` for the rest of the run, and once some 70
/// were held, no `DispatchQueue.global()` block started for seconds, which failed suites that read a pipe or a socket
/// on a global queue (2026-12-17).
class OffscreenWindow: NSWindow {
    override init(contentRect: NSRect, styleMask: NSWindow.StyleMask, backing: NSWindow.BackingStoreType, defer flag: Bool) {
        super.init(contentRect: contentRect, styleMask: styleMask, backing: backing, defer: flag)
        animationBehavior = .none
        // The frame's bottom-left corner is the content's: a title bar adds to the top.
        setFrameOrigin(contentRect.origin)
    }

    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        frameRect
    }
}
