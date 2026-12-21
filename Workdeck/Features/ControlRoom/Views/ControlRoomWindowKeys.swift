import AppKit
import Carbon.HIToolbox
import SwiftUI

/// One of the window's ⌥ shortcuts (control room terminals spec §8): ⌥1–6 give pane 1–6 the keyboard, ⌥Z zooms, ⌥N
/// goes to the next pane that needs you.
nonisolated enum ControlRoomWindowKey: Equatable, Sendable {
    case focus(Int)
    case zoom
    case nextNeedingYou

    /// The number row's keys, 1 to 6: digits on every layout (French types & é " ' ( - there, with Shift for digits).
    private static let numberRow: [Int: Int] = [
        kVK_ANSI_1: 0, kVK_ANSI_2: 1, kVK_ANSI_3: 2, kVK_ANSI_4: 3, kVK_ANSI_5: 4, kVK_ANSI_6: 5,
    ]

    /// The shortcut a key press is, on any keyboard layout: Option alone (Caps Lock aside); the number row by its keys;
    /// Z and N by the letters they type, or, where the layout types no Latin letter there (Russian's "я" and "т"), by
    /// the keys US English has them on.
    static func matching(keyCode: UInt16, charactersIgnoringModifiers: String?, modifiers: NSEvent.ModifierFlags) -> ControlRoomWindowKey? {
        let held = modifiers.intersection(.deviceIndependentFlagsMask).subtracting([.capsLock, .function])
        guard held == .option else { return nil }
        let code = Int(keyCode)
        if let slot = numberRow[code] {
            return .focus(slot)
        }
        let typed = (charactersIgnoringModifiers ?? "").lowercased()
        switch typed {
        case "z": return .zoom
        case "n": return .nextNeedingYou
        default: break
        }
        // A Latin letter here is another key's (French has W where US has Z): only a layout without one falls back.
        guard !typed.unicodeScalars.contains(where: { $0.isASCII && $0.properties.isAlphabetic }) else { return nil }
        switch code {
        case kVK_ANSI_Z: return .zoom
        case kVK_ANSI_N: return .nextNeedingYou
        default: return nil
        }
    }
}

/// Takes the window's ⌥ shortcuts before the first responder (a pane's terminal, the picker's field, the list) sees
/// them, so none reaches an agent as Meta or types in a field (R24). AppKit offers a key to the window's key equivalents
/// first only when it carries ⌘ or ⌃: an ⌥ key goes straight to the first responder. So a local key monitor takes them,
/// installed while the window is in use and scoped to it: from when the view is in the window (or the window becomes
/// key again) until it leaves the window or the window closes; one per window. A `keyboardShortcut` matches the typed
/// character and misses them on a layout like Russian's (R16); this matches the key. Any other key goes on, ⌥ ones
/// included (Meta for the agents). While a pane's close card shows, every key of the window is the card's first
/// (close dialog spec): only ⌘ keys go further (the menu's ⌘Q, ⌘W, ⌘H, ⌘,), and only once the card has the keyboard.
struct ControlRoomWindowKeys: NSViewRepresentable {
    /// Handles a shortcut; `true` when it was taken.
    let onKey: (ControlRoomWindowKey) -> Bool
    /// Every key of the window, first: the card's answer it is (`nil` for any other key and for a held key's repeats);
    /// `true` when a card showed.
    var onCardKey: (ControlRoomCloseCardAnswer?) -> Bool = { _ in false }
    /// Hands over the window's take of the keyboard for a close card (`ControlRoomGridController.takeKeyboardForCard`).
    var onCardKeyboard: (@escaping () -> ControlRoomPickerKeyboard?) -> Void = { _ in }

    func makeNSView(context: Context) -> KeyView {
        KeyView()
    }

    func updateNSView(_ view: KeyView, context: Context) {
        view.onKey = onKey
        view.onCardKey = onCardKey
        onCardKeyboard { [weak view] in view?.takeCardKeyboard() }
    }

    final class KeyView: NSView {
        var onKey: ((ControlRoomWindowKey) -> Bool)?
        var onCardKey: ((ControlRoomCloseCardAnswer?) -> Bool)?
        /// The local key monitor, while the window is in use.
        private var monitor: Any?
        /// The window's closing and becoming key, while the view is in it.
        private var observers: [NSObjectProtocol] = []

        /// The monitor is installed: for tests.
        var isMonitoring: Bool {
            monitor != nil
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            observers.forEach(NotificationCenter.default.removeObserver)
            observers = []
            stopMonitoring()
            guard let window else { return }
            startMonitoring()
            let center = NotificationCenter.default
            observers = [
                center.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.stopMonitoring() }
                },
                // A window shown again after it closed keeps its views: the monitor comes back with it.
                center.addObserver(forName: NSWindow.didBecomeKeyNotification, object: window, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.startMonitoring() }
                },
            ]
        }

        /// The monitor's handler: `nil` when `event` is a key of this view's window that a close card took, or one of
        /// the window's shortcuts that was taken; else `event`, which goes on to the menu and the first responder. While
        /// a card shows it takes every key but a ⌘ one, which goes on to the menu (⌘Q, ⌘W) only while the card has the
        /// keyboard: with a pane's terminal or the composer first responder, ⌘V would paste into it and ⌘Return send.
        /// A held key acts once: its auto-repeats are taken without acting (no zoom toggling over and over, no Meta for
        /// the agent, no second answer to a card).
        func take(_ event: NSEvent) -> NSEvent? {
            guard event.type == .keyDown, let window, event.window === window else { return event }
            let answer = event.isARepeat ? nil : ControlRoomCloseCardAnswer.matching(keyCode: event.keyCode, modifiers: event.modifierFlags)
            if let onCardKey, onCardKey(answer) {
                let passes = event.modifierFlags.contains(.command)
                    && ControlRoomCloseCardKeyboard.Holder.holdsKeyboard(window.firstResponder, in: window)
                return passes ? event : nil
            }
            guard let key = ControlRoomWindowKey.matching(
                      keyCode: event.keyCode, charactersIgnoringModifiers: event.charactersIgnoringModifiers,
                      modifiers: event.modifierFlags
                  ),
                  let onKey
            else { return event }
            if event.isARepeat {
                return nil
            }
            return onKey(key) ? nil : event
        }

        /// The window's keyboard for a close card, taken at once: no view of the window keeps it.
        func takeCardKeyboard() -> ControlRoomPickerKeyboard? {
            guard let window else { return nil }
            return ControlRoomCloseCardKeyboard.Holder.hold(in: window, by: nil)
        }

        private func startMonitoring() {
            guard monitor == nil, window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self else { return event }
                return self.take(event)
            }
        }

        private func stopMonitoring() {
            if let monitor {
                NSEvent.removeMonitor(monitor)
            }
            monitor = nil
        }

        /// Never under the mouse.
        override func hitTest(_ point: NSPoint) -> NSView? {
            nil
        }
    }
}
