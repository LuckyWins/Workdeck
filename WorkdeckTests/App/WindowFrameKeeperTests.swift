import AppKit
import SwiftUI
import Testing
@testable import Workdeck

/// `WindowFrameKeeper` on windows that are never ordered in: a restored frame never shows over the user's windows.
@MainActor
struct WindowFrameKeeperTests {
    private let defaults = makeTestDefaults()
    private let key = "windowFrame.test"

    private func window(_ frame: CGRect) -> NSWindow {
        let window = OffscreenWindow(contentRect: frame, styleMask: [.titled, .resizable], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        return window
    }

    /// The keeper in `window`'s content, as a scene's window gets it.
    private func keep(_ window: NSWindow) async {
        let host = NSHostingView(rootView: Color.clear.background(WindowFrameKeeper(key: key, defaults: defaults)))
        // As a scene's window: the content does not size the window.
        host.sizingOptions = []
        window.contentView = host
        await ControlRoomHosting.poll(timeout: .milliseconds(200)) { false }
    }

    @Test func aKeptFrameComesBackWhenTheWindowGetsItsContent() async throws {
        // A frame kept on the main display, in AppKit's descriptor: the frame, then the display's visible frame. The
        // window is never ordered in, so it never shows there.
        let visible = try #require(NSScreen.main?.visibleFrame)
        let kept = CGRect(x: visible.minX + 40, y: visible.minY + 40, width: 900, height: 600)
        let numbers = [kept.minX, kept.minY, kept.width, kept.height, visible.minX, visible.minY, visible.width, visible.height]
        defaults.set(numbers.map { String(Int($0)) }.joined(separator: " ") + " ", forKey: key)
        let opened = window(CGRect(x: -20_000, y: -20_000, width: 500, height: 400))
        await keep(opened)
        #expect(opened.frame == kept, "the window is \(opened.frame)")
        #expect(!opened.isVisible)
    }

    /// Control Room's least height grew by the bar with the Mac's load: a window kept lower than that opens at the new one.
    @Test func aControlRoomKeptTooLowOpensAtItsLeastHeight() async throws {
        let visible = try #require(NSScreen.main?.visibleFrame)
        let opened = window(CGRect(x: -20_000, y: -20_000, width: 1400, height: 900))
        let kept = opened.frameRect(forContentRect: CGRect(x: visible.minX + 40, y: visible.minY + 40, width: 1000, height: 420))
        let numbers = [kept.minX, kept.minY, kept.width, kept.height, visible.minX, visible.minY, visible.width, visible.height]
        defaults.set(numbers.map { String(Int($0)) }.joined(separator: " ") + " ", forKey: key)
        let room = ControlRoomFixture().makeController()
        let host = NSHostingView(rootView: ControlRoomWindow(controller: room, grid: ControlRoomFixture().makeGrid(for: room))
            .environment(\.controlRoomPaneTmux, .testEnding)
            .background(WindowFrameKeeper(key: key, defaults: defaults)))
        host.sizingOptions = [.minSize]
        opened.contentView = host
        await ControlRoomHosting.poll(timeout: .milliseconds(500)) { false }
        let least = opened.contentMinSize.height
        #expect(least == 450 && host.frame.height >= least, "\(least) \(opened.frame) \(host.frame)")
        #expect(opened.frame.minX == kept.minX && opened.frame.width == kept.width)
        #expect(!opened.isVisible)
    }

    @Test func withNothingKeptTheWindowStaysAsItOpened() async {
        let opened = window(CGRect(x: -20_000, y: -20_000, width: 500, height: 400))
        let frame = opened.frame
        await keep(opened)
        #expect(opened.frame == frame)
        #expect(defaults.string(forKey: key) == nil)
    }

    @Test func framesAreKeptOnlyOnceTheWindowWasInFront() async {
        let opened = window(CGRect(x: -20_000, y: -20_000, width: 500, height: 400))
        await keep(opened)
        // Placing the window before it shows (SwiftUI's own placement) keeps nothing.
        opened.setFrame(CGRect(x: -20_000, y: -20_000, width: 700, height: 500), display: false)
        #expect(defaults.string(forKey: key) == nil)
        NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: opened)
        // The user's move or resize from then on is kept.
        opened.setFrame(CGRect(x: -20_000, y: -20_000, width: 1200, height: 800), display: false)
        #expect(defaults.string(forKey: key) == opened.frameDescriptor)
        opened.setFrameOrigin(CGPoint(x: -21_000, y: -20_000))
        #expect(defaults.string(forKey: key) == opened.frameDescriptor)
    }

    @Test func anotherWindowsKeyIsNotTouched() async {
        let opened = window(CGRect(x: -20_000, y: -20_000, width: 500, height: 400))
        await keep(opened)
        NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: window(.init(x: -20_000, y: -20_000, width: 10, height: 10)))
        opened.setFrame(CGRect(x: -20_000, y: -20_000, width: 700, height: 500), display: false)
        #expect(defaults.string(forKey: key) == nil, "another window's becoming key started the keeping")
    }
}
