import AppKit
import Carbon.HIToolbox
import SwiftUI

/// How a card is answered: the close card with End Chat (OK on the failure) or Cancel (OK too), any other with its main
/// button or its Cancel.
nonisolated enum ControlRoomCardAnswer: Equatable, Sendable {
    case confirm, cancel

    /// The card's keys (close dialog spec), by key on every layout: Return and the keypad's Enter confirm, Esc cancels;
    /// with ⌘, ⌥ or ⌃ held neither does, and no other key answers.
    static func matching(keyCode: UInt16, modifiers: NSEvent.ModifierFlags) -> ControlRoomCardAnswer? {
        guard modifiers.isDisjoint(with: [.command, .option, .control]) else { return nil }
        switch Int(keyCode) {
        case kVK_Return, kVK_ANSI_KeypadEnter: return .confirm
        case kVK_Escape: return .cancel
        default: return nil
        }
    }

    /// ⌘↩, the main button's key on a card with fields, from any of them, a multi-line one included: ⌘ alone, by key.
    static func isCommandReturn(keyCode: UInt16, modifiers: NSEvent.ModifierFlags) -> Bool {
        [kVK_Return, kVK_ANSI_KeypadEnter].contains(Int(keyCode))
            && modifiers.intersection([.command, .option, .control, .shift]) == .command
    }
}

/// A card's hold on the keyboard, the close card's and every other's, as the picker's field holds it (close dialog spec,
/// dialogs spec §3). The window takes the keyboard as the card comes up (`Holder.hold(in:by:)` with no holder: no view
/// has it then); once the card is drawn its `Holder` is the first responder, or one of the card's own fields is
/// (`isInCard`), and the holder takes the keyboard back whenever anything else takes it while the card shows. So no
/// pane's terminal, the composer or the list has it under the card, and no ⌘V or menu's Paste reaches one; a key that
/// still comes to the holder types nothing (the window's key monitor answers the card's keys before any view sees
/// them). Given back, the keyboard goes to what had it before when that was not a pane (the list, the composer), and
/// only while the card or the window still has it: the panes are the grid controller's to give it back to.
/// The holder is laid out as the card's background, never under the mouse; tests find the card by it.
struct ControlRoomCardKeyboard: NSViewRepresentable {
    let onTakeKeyboard: (ControlRoomPickerKeyboard) -> Void

    final class Holder: NSView {
        var onTakeKeyboard: ((ControlRoomPickerKeyboard) -> Void)?
        /// Let go: it takes the keyboard no more.
        private var isDone = false
        /// Whether it took the keyboard once and handed its hold on.
        private var hasHeld = false
        private var watch: NSKeyValueObservation?

        override var acceptsFirstResponder: Bool {
            true
        }

        /// Types nothing, and no beep.
        override func keyDown(with event: NSEvent) {}

        override func hitTest(_ point: NSPoint) -> NSView? {
            nil
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            watch = nil
            guard let window else { return }
            takeKeyboardSoon()
            watch = window.observe(\.firstResponder, options: [.new]) { [weak self] window, _ in
                MainActor.assumeIsolated {
                    self?.firstResponderChanged(in: window)
                }
            }
        }

        /// Something took the keyboard while the card shows (a list's focus coming back after an update of its own, a
        /// terminal's late focus request): the card takes it back, unless it was one of the card's own fields.
        private func firstResponderChanged(in window: NSWindow) {
            guard !isDone, self.window === window, window.firstResponder !== self else { return }
            takeKeyboardSoon()
        }

        /// After the current update: the picker the card closed lets go of the keyboard in it, and a view the window
        /// is updating is not taken from midway. A field of the card that has the keyboard keeps it.
        private func takeKeyboardSoon() {
            DispatchQueue.main.async { [weak self] in
                guard let self, !self.isDone, let window = self.window, window.firstResponder !== self else { return }
                if !self.hasHeld {
                    self.hasHeld = true
                    self.onTakeKeyboard?(Self.hold(in: window, by: self))
                } else if !Self.isInCard(window.firstResponder, of: window) {
                    window.makeFirstResponder(self)
                }
            }
        }

        /// Takes `window`'s keyboard for the card: `holder` becomes the first responder unless a field of the card is, or,
        /// without a holder, nothing (the window itself) does. The hold lets go, or gives the keyboard back to what had it
        /// (a view that is not a pane's terminal; a field's editor stands for its field) while the card or the window still
        /// has it.
        static func hold(in window: NSWindow, by holder: Holder?) -> ControlRoomPickerKeyboard {
            let isInCard = isInCard(window.firstResponder, of: window)
            let previous = isInCard ? nil : giveBackTarget(window.firstResponder)
            if let holder {
                if !isInCard { window.makeFirstResponder(holder) }
            } else if !holdsKeyboard(window.firstResponder, in: window) {
                window.makeFirstResponder(nil)
            }
            return ControlRoomPickerKeyboard(
                release: { [weak holder] in holder?.isDone = true },
                giveBack: { [weak holder, weak window, weak previous] in
                    holder?.isDone = true
                    guard let window, let previous, previous.window === window,
                          holdsKeyboard(window.firstResponder, in: window) else { return }
                    window.makeFirstResponder(previous)
                }
            )
        }

        /// Whether `responder` is the card's (a holder, a view of the card, or the window itself with no view first
        /// responder): nothing a key or a menu's command reaches there types into a chat, the composer or the list.
        static func holdsKeyboard(_ responder: NSResponder?, in window: NSWindow) -> Bool {
            responder == nil || responder === window || responder is Holder || isInCard(responder, of: window)
        }

        /// Whether `responder` is a view of the card `window` shows: a field, or a field's editor, which lies in its field.
        /// SwiftUI keeps the card's views beside those under it, in the order they are drawn, so the card's are the ones
        /// between its holder, drawn first, and its front marker, drawn last. Position says nothing: a pane can lie wholly
        /// under a card. Neither does order alone: the list's column comes after the card's. `onTop` leaves out
        /// what the card has something over (`ControlRoomDialogCard.over`): no key and no Tab reaches it.
        static func isInCard(_ responder: NSResponder?, of window: NSWindow, onTop: Bool = false) -> Bool {
            guard let view = responder as? NSView, let content = window.contentView, view.isDescendant(of: content) else { return false }
            var (isInside, isFound) = (false, false)
            func visit(_ current: NSView) {
                if current === view { isFound = isInside }
                if current is Holder { isInside = true }
                if onTop, current is ControlRoomCardCover.Cover { isFound = false }
                if current is ControlRoomCardFront.Marker { isInside = false }
                current.subviews.forEach(visit)
            }
            visit(content)
            return isFound
        }

        /// Whether the card in `window` has something over itself.
        static func isCovered(in window: NSWindow) -> Bool {
            func hasCover(_ view: NSView) -> Bool {
                view is ControlRoomCardCover.Cover || view.subviews.contains(where: hasCover)
            }
            return window.contentView.map(hasCover) ?? false
        }

        /// Whether an input method composes in a field of the card: what it composes is not in the field's text yet.
        static func isComposing(in window: NSWindow) -> Bool {
            hasMarkedText(in: window) && isInCard(window.firstResponder, of: window)
        }

        /// Whether an input method composes where the keyboard is: a field or a pane's terminal.
        static func hasMarkedText(in window: NSWindow) -> Bool {
            (window.firstResponder as? NSTextInputClient)?.hasMarkedText() == true
        }

        /// Tab in a card with fields: the keyboard goes to the next of the card's controls (the one before, with ⇧),
        /// round from the last to the first, in the window's own key view loop with every view outside the card passed
        /// over. From no control of the card, to its first (its last). In a card without any it stays.
        static func moveKeyboard(in window: NSWindow, forward: Bool) {
            let current = window.firstResponder
            let start: NSView? = if isInCard(current, of: window) {
                fieldView(current)
            } else {
                window.contentView.flatMap(holder)
            }
            // The loop is made only when AppKit next needs it: a card that just opened may not be in it yet.
            window.recalculateKeyViewLoop()
            var passed: Set<ObjectIdentifier> = []
            var next = start
            while let view = next, passed.insert(ObjectIdentifier(view)).inserted {
                next = forward ? view.nextValidKeyView : view.previousValidKeyView
                if let next, next !== start, isInCard(next, of: window, onTop: true) {
                    window.makeFirstResponder(next)
                    // Past the fold of a card that scrolls; a multi-line field with the scroll view of its own.
                    let own = next.enclosingScrollView.flatMap { $0.documentView === next ? $0 : nil }
                    let shown = own ?? next
                    shown.scrollToVisible(shown.bounds)
                    return
                }
            }
        }

        private static func holder(in view: NSView) -> Holder? {
            view as? Holder ?? view.subviews.lazy.compactMap(holder).first
        }

        /// The view `responder` stands for: a field for its editor.
        static func fieldView(_ responder: NSResponder?) -> NSView? {
            if let editor = responder as? NSTextView, editor.isFieldEditor {
                return editor.delegate as? NSView
            }
            return responder as? NSView
        }

        /// What the keyboard goes back to: a view that is not a pane's terminal; a field's editor stands for its field.
        static func giveBackTarget(_ responder: NSResponder?) -> NSView? {
            guard let view = fieldView(responder), !(view is ControlRoomTerminal), !(view is Holder) else { return nil }
            return view
        }
    }

    func makeNSView(context: Context) -> Holder {
        let holder = Holder()
        holder.setAccessibilityElement(false)
        return holder
    }

    func updateNSView(_ holder: Holder, context: Context) {
        holder.onTakeKeyboard = onTakeKeyboard
    }
}
