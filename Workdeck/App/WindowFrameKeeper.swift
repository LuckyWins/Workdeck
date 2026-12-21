import SwiftUI

/// Keeps a window's frame across launches and installs (the user, 2026-12-21: Control Room, stretched over an external
/// display, came back at its default size). The scenes' restoration is off, so that no window opens by itself at login,
/// and with it SwiftUI keeps no frame. This keeps AppKit's frame descriptor (the frame and its screen's) under `key`
/// and gives it back when the window gets its content, where AppKit fits it to the displays there are now.
///
/// A frame is kept only once the window has been in front: SwiftUI places a window it opens before showing it, and that
/// placement must not replace the one kept. Put it in a scene's content, not in a view tests show: `.standard` is the
/// app's own defaults.
struct WindowFrameKeeper: NSViewRepresentable {
    let key: String
    var defaults: UserDefaults = .standard

    /// The key of a scene's window by its scene ID.
    static func key(forWindow id: String) -> String {
        "windowFrame.\(id)"
    }

    func makeNSView(context: Context) -> KeeperView {
        KeeperView(key: key, defaults: defaults)
    }

    func updateNSView(_ view: KeeperView, context: Context) {}

    final class KeeperView: NSView {
        private let key: String
        private let defaults: UserDefaults
        private var observers: [NSObjectProtocol] = []
        private var keeps = false

        init(key: String, defaults: UserDefaults) {
            self.key = key
            self.defaults = defaults
            super.init(frame: .zero)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            observers.forEach(NotificationCenter.default.removeObserver)
            observers = []
            keeps = false
            guard let window else { return }
            restore(window)
            let center = NotificationCenter.default
            observers.append(center.addObserver(forName: NSWindow.didBecomeKeyNotification, object: window, queue: nil) { [weak self, weak window] _ in
                MainActor.assumeIsolated {
                    guard let self, let window, !self.keeps else { return }
                    // Whatever moved it before it showed gives way to the kept frame; from now on the user's moves count.
                    self.restore(window)
                    self.keeps = true
                }
            })
            for name in [NSWindow.didMoveNotification, NSWindow.didResizeNotification] {
                observers.append(center.addObserver(forName: name, object: window, queue: nil) { [weak self, weak window] _ in
                    MainActor.assumeIsolated {
                        guard let self, let window, self.keeps else { return }
                        self.defaults.set(window.frameDescriptor, forKey: self.key)
                    }
                })
            }
        }

        private func restore(_ window: NSWindow) {
            guard let kept = defaults.string(forKey: key), kept != window.frameDescriptor else { return }
            window.setFrame(from: kept)
        }

        isolated deinit {
            observers.forEach(NotificationCenter.default.removeObserver)
        }
    }
}
