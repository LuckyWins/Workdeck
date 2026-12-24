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

/// The card over the window, as its keys see it.
struct ControlRoomShownCard {
    /// It may hold fields, as every card but the close card may: ⌘↩ is its main button too, and Tab moves between its
    /// controls.
    let isDialog: Bool
    let answer: (ControlRoomCardAnswer) -> Void
}

/// Takes the window's ⌥ shortcuts before the first responder (a pane's terminal, the picker's field, the list) sees
/// them, so none reaches an agent as Meta or types in a field (R24). AppKit offers a key to the window's key equivalents
/// first only when it carries ⌘ or ⌃: an ⌥ key goes straight to the first responder. So a local key monitor takes them,
/// installed while the window is in use and scoped to it: from when the view is in the window (or the window becomes
/// key again) until it leaves the window or the window closes; one per window. A `keyboardShortcut` matches the typed
/// character and misses them on a layout like Russian's (R16); this matches the key. Any other key goes on, ⌥ ones
/// included (Meta for the agents). While a card shows, every key of the window is the card's first (close dialog spec,
/// dialogs spec §3): what is typed goes further only to a field of the card, and ⌘ keys (the menu's ⌘Q, ⌘W, ⌘H, ⌘,)
/// only once the card or its field has the keyboard.
struct ControlRoomWindowKeys: NSViewRepresentable {
    /// Handles a shortcut; `true` when it was taken.
    let onKey: (ControlRoomWindowKey) -> Bool
    /// The card the window shows now, asked before every key; `nil` while none does.
    var card: () -> ControlRoomShownCard? = { nil }
    /// Esc, asked for when no card shows; `true` when something that needs no keyboard was open and closed by it
    /// (`LoadModel.closeList`).
    var onEscape: () -> Bool = { false }
    /// Hands over the window's take of the keyboard for a card (`ControlRoomGridController.takeKeyboardForCard`).
    var onCardKeyboard: (@escaping () -> ControlRoomPickerKeyboard?) -> Void = { _ in }
    /// Hands over the list's take of a keyboard a card has no one to give back to
    /// (`ControlRoomGridController.giveListKeyboard`).
    var onListKeyboard: (@escaping () -> Void) -> Void = { _ in }
    /// Hands over whether the window has the keyboard (`ControlRoomGridController.isKeyWindow`).
    var onIsKeyWindow: (@escaping () -> Bool) -> Void = { _ in }
    /// Hands over what has the window's keyboard (`ControlRoomGridController.keyboardOwner`).
    var onKeyboardOwner: (@escaping () -> ObjectIdentifier?) -> Void = { _ in }
    /// Hears of every key that goes down in the window, before anything is done with it
    /// (`ControlRoomGridController.keyWasPressed`).
    var onPress: () -> Void = {}

    func makeNSView(context: Context) -> KeyView {
        KeyView()
    }

    func updateNSView(_ view: KeyView, context: Context) {
        view.onKey = onKey
        view.onPress = onPress
        view.card = card
        view.onEscape = onEscape
        onCardKeyboard { [weak view] in view?.takeCardKeyboard() }
        onListKeyboard { [weak view] in view?.giveListKeyboard() }
        onIsKeyWindow { [weak view] in view?.window?.isKeyWindow ?? false }
        onKeyboardOwner { [weak view] in view?.keyboardOwner }
    }

    final class KeyView: NSView {
        var onKey: ((ControlRoomWindowKey) -> Bool)?
        var onPress: (() -> Void)?
        var card: (() -> ControlRoomShownCard?)?
        var onEscape: (() -> Bool)?
        /// The key that answered a card or closed a list last, until the next press of any key: held on, it types nothing under
        /// what it closed.
        private var answeredKey: UInt16?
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

        /// The monitor's handler: `nil` when `event` is a key of this view's window that a card took, or one of the
        /// window's shortcuts that was taken; else `event`, which goes on to the menu and the first responder. A held key
        /// acts once: its auto-repeats are taken without acting (no zoom toggling over and over, no Meta for the agent, no
        /// second answer to a card), also once the card it answered is gone and a pane has the keyboard again, where an Esc
        /// stops the agent and a Return sends what its box holds.
        func take(_ event: NSEvent) -> NSEvent? {
            guard event.type == .keyDown, let window, event.window === window else { return event }
            if !event.isARepeat {
                onPress?()
                answeredKey = nil
            } else if event.keyCode == answeredKey {
                return nil
            }
            if let shown = card?() {
                return take(event, for: shown, in: window)
            }
            if Int(event.keyCode) == kVK_Escape, !event.isARepeat, !event.modifierFlags.contains(.command),
               !ControlRoomCardKeyboard.Holder.hasMarkedText(in: window), onEscape?() == true {
                answeredKey = event.keyCode
                return nil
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

        /// A key while a card shows: one of its answers or, in a card with fields, a Tab, taken; else a key for the field
        /// of the card that has the keyboard, held or not. With no field of the card first responder it takes every key but
        /// a ⌘ one, which goes on to the menu (⌘Q, ⌘W) only while the card has the keyboard: with a pane's terminal or the
        /// composer first responder, ⌘V would paste into it and ⌘Return send.
        private func take(_ event: NSEvent, for card: ControlRoomShownCard, in window: NSWindow) -> NSEvent? {
            typealias Holder = ControlRoomCardKeyboard.Holder
            // An input method composing in the field has Return, Esc and Tab: they confirm, cancel or move in what it
            // composes.
            if Holder.isComposing(in: window) {
                return event
            }
            let field = Holder.isInCard(window.firstResponder, of: window, onTop: true) ? window.firstResponder : nil
            if card.isDialog, Int(event.keyCode) == kVK_Tab, event.modifierFlags.isDisjoint(with: [.command, .option, .control]) {
                Holder.moveKeyboard(in: window, forward: !event.modifierFlags.contains(.shift))
                return nil
            }
            // To a list over the card ⌘↩ is Return, which picks its row: a chat that started with the last pick would surprise.
            // The next press starts it.
            if Holder.isCovered(in: window), ControlRoomCardAnswer.isCommandReturn(keyCode: event.keyCode, modifiers: event.modifierFlags) {
                if !event.isARepeat {
                    answeredKey = event.keyCode
                    field?.doCommand(by: #selector(NSResponder.insertNewline(_:)))
                }
                return nil
            }
            if let answer = answer(to: event, for: card, in: field, of: window) {
                if !event.isARepeat {
                    answeredKey = event.keyCode
                    card.answer(answer)
                }
                return nil
            }
            if field != nil {
                return event
            }
            let passes = event.modifierFlags.contains(.command) && Holder.holdsKeyboard(window.firstResponder, in: window)
            return passes ? event : nil
        }

        /// The card's answer `event` is, typed in `field` (a view of the card, or none). Return in a multi-line field is
        /// its line break: such a field is a text view of its own, while a one-line field's editor is the window's. Return
        /// over a covered card is the pick of the list that covers it, and does nothing until that list has the keyboard.
        private func answer(
            to event: NSEvent, for card: ControlRoomShownCard, in field: NSResponder?, of window: NSWindow
        ) -> ControlRoomCardAnswer? {
            if card.isDialog, ControlRoomCardAnswer.isCommandReturn(keyCode: event.keyCode, modifiers: event.modifierFlags) {
                return .confirm
            }
            let answer = ControlRoomCardAnswer.matching(keyCode: event.keyCode, modifiers: event.modifierFlags)
            if answer == .confirm, ControlRoomCardKeyboard.Holder.isCovered(in: window) || (field as? NSTextView)?.isFieldEditor == false {
                return nil
            }
            return answer
        }

        /// The window's keyboard for a card, taken at once: no view of the window keeps it.
        func takeCardKeyboard() -> ControlRoomPickerKeyboard? {
            guard let window else { return nil }
            return ControlRoomCardKeyboard.Holder.hold(in: window, by: nil)
        }

        /// What has the window's keyboard. The window's one editor is the first responder for any of its fields: the field
        /// stands for it, so another field is another owner.
        var keyboardOwner: ObjectIdentifier? {
            guard let responder = window?.firstResponder else { return nil }
            return ObjectIdentifier(ControlRoomCardKeyboard.Holder.fieldView(responder) ?? responder)
        }

        /// The chat list, the window's one table outside a card, gets the keyboard while the window itself or what is left of
        /// a card has it.
        func giveListKeyboard() {
            typealias Holder = ControlRoomCardKeyboard.Holder
            guard let window, let content = window.contentView, Holder.holdsKeyboard(window.firstResponder, in: window),
                  let list = Self.tables(in: content).first(where: { !Holder.isInCard($0, of: window) }) else { return }
            window.makeFirstResponder(list)
        }

        private static func tables(in view: NSView) -> [NSTableView] {
            (view as? NSTableView).map { [$0] } ?? view.subviews.flatMap(tables)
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
