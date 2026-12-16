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

/// Takes the window's ⌥ shortcuts in the window's key equivalent pass, which comes before the first responder (a pane's
/// terminal, the list) sees the key, so none of them reaches an agent as Meta. A `keyboardShortcut` matches the
/// typed character and misses them on a layout like Russian's (R16); this matches the key. Any other key goes on.
struct ControlRoomWindowKeys: NSViewRepresentable {
    /// Handles a shortcut; `true` when it was taken.
    let onKey: (ControlRoomWindowKey) -> Bool

    func makeNSView(context: Context) -> KeyView {
        KeyView()
    }

    func updateNSView(_ view: KeyView, context: Context) {
        view.onKey = onKey
    }

    final class KeyView: NSView {
        var onKey: ((ControlRoomWindowKey) -> Bool)?

        override func performKeyEquivalent(with event: NSEvent) -> Bool {
            guard event.type == .keyDown,
                  let key = ControlRoomWindowKey.matching(
                      keyCode: event.keyCode, charactersIgnoringModifiers: event.charactersIgnoringModifiers,
                      modifiers: event.modifierFlags
                  ),
                  let onKey
            else { return super.performKeyEquivalent(with: event) }
            return onKey(key)
        }

        /// Never under the mouse.
        override func hitTest(_ point: NSPoint) -> NSView? {
            nil
        }
    }
}
