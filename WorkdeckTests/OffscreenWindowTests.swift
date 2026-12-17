import AppKit
import Testing

@MainActor
struct OffscreenWindowTests {
    /// A titled window ordered in far off every screen stays there, so tests never draw over the user's windows.
    @Test func aTitledWindowStaysOffEveryScreen() {
        let frame = CGRect(x: -20_000, y: -20_000, width: 1400, height: 900)
        let window = OffscreenWindow(
            contentRect: frame, styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.orderFrontRegardless()
        defer { window.close() }
        #expect(window.frame.origin == frame.origin)
        #expect(NSScreen.screens.allSatisfy { !$0.frame.intersects(window.frame) })
    }

    /// Ordered in without AppKit's window animation, which off every screen never ends and keeps one of GCD's shared
    /// threads for the rest of the run.
    @Test func aWindowOrdersInWithoutAnAnimation() {
        let window = OffscreenWindow(
            contentRect: CGRect(x: -20_000, y: -20_000, width: 200, height: 30), styleMask: [.borderless],
            backing: .buffered, defer: false
        )
        #expect(window.animationBehavior == .none)
    }
}
